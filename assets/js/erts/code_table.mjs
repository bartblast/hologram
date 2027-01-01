"use strict";

// Keeps the versions of the client's modules that code loading works with: the old code of each
// module, and what the page itself has of a module that a version loaded at run time replaced. The
// functions that load versions are in code_loader.mjs, in a script that fewer pages load, and work with
// the state here.
//
// It's in a script of its own (see Hologram.Compiler.build_code_table_js/1), which only the pages
// whose code can reach it load. So nothing in the runtime names it: the script sets ERTS.codeTable, and
// install() hooks it into the runtime's classes. They're handed over, because a script that imported
// them would carry a second copy of the runtime's state.
//
// A module is loaded when its proxy is a global. Compiled code reads the global on each call, so taking
// the proxy away deletes the module, and code already running in it goes on. takeModule() takes a module
// out with everything else the runtime keeps of its code and returns it as an instance: {proxy, lambdas,
// info, records, clauseHeads, structFields, marker}, each undefined when the module has none.
// putModule() puts an instance back. ERTS.moduleMetadata isn't part of it, since the application that a
// module belongs to doesn't change with its code.
//
// A module that came with the page can't be deleted: deleteModule() leaves it as it is, as if the
// server's next call had already loaded it again. When a version loaded at run time replaces it, the
// page's instance is kept aside. It isn't old code, and comes back when the version is deleted.
//
// Scripts of the page can come later, and define functions of modules that were replaced. These go into
// the page's instances: while a script's functions are defined, the page's instances are in place, and
// the loaded versions after that.
//
// To find the processes that run old code, each function of a version loaded at run time that can
// pause puts the version's marker on the stack of its process below its own entries, as it does with
// the call stack's marker (see frameMarker in scheduler.mjs). It stays there until the function
// returns, ends with an error or makes a tail call, so a process runs the version when its stack has
// the marker, or when it goes on at the marker after a yield. install() puts this into the scheduler,
// and the loader puts it into a version's functions (see buildVersionInterpreter() in
// code_loader.mjs). Scheduler.startDescribed() puts the marker on the stack of a process that starts
// with a fun of the version, and asks the loader for it. The runtime's own code knows nothing else of
// it. A function that can't pause has no marker, since no process waits in it. A tail call of one takes
// the caller's marker away only in code compiled with the :drops_frames? option of
// Hologram.Compiler.Bytecode.compile/3, so the versions loaded at run time need it.
//
// Modules are named by their atom text here.

// Not written inside Type.atom(), which would put the atom on the list that the runtime of every page
// has (see Hologram.Compiler.BodyAtoms.list_literals/1).
const PRELOADED = "preloaded";

let ERTS = null;
let Interpreter = null;
let Type = null;

// The old code of each module that has some, as an instance by the module's name.
const oldModules = new Map();

// What the page has of each module whose current version was loaded at run time, as an instance by the
// module's name. The instance is empty when the page doesn't have the module.
const pageModules = new Map();

// The modules that had a version loaded at run time.
const knownModules = new Set();

// The versions whose on_load function hasn't been accepted yet, as instances by the module's name, with
// the on_load function in onLoad.
const pendingModules = new Map();

// The marker of each module's current version, by the module's name. The page's own versions have none.
const versionMarkers = new Map();

// All the markers, to tell them from the other entries of a stack.
const markers = new WeakSet();

// What was made sticky or not at run time: a boolean by the module's name.
const stickyChanges = new Map();

// The current versions of the modules in pageModules while the page's instances are in place.
const setAsideModules = new Map();

// Takes the marker of the running function off the stack before a tail call. Does nothing when the
// function has none. The marker is below the function's call stack marker, or on top with client
// stacktraces off. The function has nothing else on the stack at a tail call, except in code that runs
// as a call inside another function of its module, which has a return address there. That function goes
// on, so its marker stays.
function dropMarker() {
  const stack = ERTS.scheduler.state.stack;
  const offset = globalThis.Hologram.config.stacktraces ? 2 : 1;
  const index = stack.length - offset;

  if (markers.has(stack[index])) {
    stack.splice(index, 1);
  }
}

// Whether the given process, undefined or null for none, runs the code with the given marker.
function isAt(process, marker) {
  // A process that has ended has no stack. One that yielded in a tail call goes on at the entry that
  // yield took off its stack, which can be the marker.
  return (
    marker !== undefined &&
    (process?.next === marker || process?.stack?.includes(marker) === true)
  );
}

// Kills the processes that run the code with the given marker. Returns whether there were any. Throws a
// ProcessExit when the running process is one of them, once the others are killed.
function killProcesses(marker) {
  const processes = processesAt(marker);

  if (processes.length === 0) {
    return false;
  }

  const callerPid = ERTS.scheduler.current().pid;
  let ownExit = null;

  for (const process of processes) {
    // An earlier one can have ended it through a link.
    if (process.exitReason !== null) {
      continue;
    }

    try {
      ERTS.scheduler.exitSignal(callerPid, process, Type.atom("kill"), "exit");
    } catch (error) {
      // Only the exit of the running process gets here, directly or through a link. The first one gives its
      // reason.
      ownExit ??= error;
    }
  }

  if (ownExit !== null) {
    throw ownExit;
  }

  return true;
}

// Returns the live processes that run the code with the given marker.
function processesAt(marker) {
  if (ERTS.scheduler === null || marker === undefined) {
    return [];
  }

  // The scheduler's table doesn't have the root process.
  return [
    ERTS.scheduler.rootProcess(),
    ...ERTS.scheduler.processTable.values(),
  ].filter((process) => isAt(process, marker));
}

// Returns the entry of the lambda with the given key, the arguments of Interpreter.compiledLambda() after
// the module's name, in the versions of the given module that are kept besides the current one, or null
// when none has it. lookup is the interpreter's own compiledLambda(), which reads only the current
// version, so each kept one takes its place for the call.
function keptLambda(lookup, name, key) {
  const [compiledLambdas] = Interpreter.moduleMaps;
  const currentLambdas = compiledLambdas.get(name);

  try {
    for (const instances of [oldModules, pendingModules, pageModules]) {
      const lambdas = instances.get(name)?.lambdas;

      if (lambdas !== undefined) {
        compiledLambdas.set(name, lambdas);
        const entry = lookup(name, ...key);

        if (entry !== null) {
          return entry;
        }
      }
    }
  } finally {
    if (currentLambdas === undefined) {
      compiledLambdas.delete(name);
    } else {
      compiledLambdas.set(name, currentLambdas);
    }
  }

  return null;
}

function putPageModules() {
  for (const [name, instance] of pageModules) {
    setAsideModules.set(name, CodeTable.takeModule(name));
    CodeTable.putModule(name, instance);
  }
}

function putSetAsideModules() {
  for (const [name, instance] of setAsideModules) {
    pageModules.set(name, CodeTable.takeModule(name));
    CodeTable.putModule(name, instance);
  }

  setAsideModules.clear();
}

function putProperty(object, key, value) {
  if (value !== undefined) {
    object[key] = value;
  }
}

// Only Elixir modules have clause heads, under their names without the prefix, which can be an Erlang
// module's name too.
function clauseHeadsKey(name) {
  return name.startsWith("Elixir.") ? name.slice(7) : null;
}

function structFieldsKey(name) {
  return Type.capturedModuleName(Type.atom(name));
}

function takeEntry(map, key) {
  const value = map.get(key);
  map.delete(key);

  return value;
}

function takeProperty(object, key) {
  // A key like "constructor" names an inherited property when the object doesn't have it, and null would
  // be read as "null".
  if (key === null || !Object.hasOwn(object, key)) {
    return undefined;
  }

  const value = object[key];
  delete object[key];

  return value;
}

export default class CodeTable {
  // What only the loader works with, besides the methods here (see code_loader.mjs).
  static state = {
    killProcesses,
    knownModules,
    markers,
    oldModules,
    pageModules,
    pendingModules,
  };

  // The file that each module loaded through the code server came from, as the term the server was given,
  // by the module's name. As on the BEAM, only deleting the module through the server drops it.
  static files = new Map();

  // The names of the modules that erlang:pre_loaded/0 gives on the server, set by the table's script.
  static preLoadedNames = [];

  // The names of the other modules that are sticky on the server, set by the table's script.
  static stickyNames = [];

  // Deletes the current version of the given module: it becomes the module's old code. A module that
  // came with the page stays. Returns whether the module was ever loaded. The caller checks that the
  // module has no old code.
  static deleteModule(name) {
    if (!pageModules.has(name)) {
      return knownModules.has(name) || CodeTable.isLoaded(name);
    }

    oldModules.set(name, CodeTable.takeModule(name));
    CodeTable.putModule(name, takeEntry(pageModules, name));

    return true;
  }

  static hasOldCode(name) {
    return oldModules.has(name);
  }

  // Hooks the table into the runtime's classes. They have no code for it, so that pages without it
  // don't carry any. Only the first table is hooked in, since the page can run a second copy of the
  // script (see ScriptRegistry.defineLoaded()).
  static install(deps) {
    if (deps.ERTS.codeTable !== undefined) {
      return;
    }

    ERTS = deps.ERTS;
    Interpreter = deps.Interpreter;
    Type = deps.Type;

    let scriptDigest = Interpreter.definingScriptDigest;

    Object.defineProperty(Interpreter, "definingScriptDigest", {
      configurable: true,
      enumerable: true,
      get: () => scriptDigest,
      set: (digest) => {
        const wasDefining = scriptDigest !== null;
        scriptDigest = digest;

        if (!wasDefining && digest !== null) {
          putPageModules();
        } else if (wasDefining && digest === null) {
          putSetAsideModules();
        }
      },
    });

    const lookupLambda = Interpreter.compiledLambda;

    // A fun that was encoded before its module was replaced still works after it's decoded, until the
    // version it's from is purged.
    Interpreter.compiledLambda = (name, ...key) =>
      lookupLambda(name, ...key) ?? keptLambda(lookupLambda, name, key);

    // Null in a build with pausable execution off.
    if (ERTS.scheduler !== null) {
      const resetScheduler = ERTS.scheduler.reset;

      ERTS.scheduler.reset = () => {
        CodeTable.reset();
        resetScheduler.call(ERTS.scheduler);
      };

      // What the blocks call for a tail call.
      for (const functionName of [
        "applyFunLast",
        "applyLast",
        "callFunLast",
        "dropFrame",
      ]) {
        const original = ERTS.scheduler[functionName];

        ERTS.scheduler[functionName] = (...args) => {
          dropMarker();
          return original.apply(ERTS.scheduler, args);
        };
      }
    }

    const mustBeAtom = (term) => (Type.isAtom(term) ? "" : "not_atom");

    for (const functionName of ["check_old_code", "delete_module"]) {
      ERTS.argErrors.set(functionName, (args) =>
        args?.length === 1 ? ["not_atom"] : [],
      );
    }

    ERTS.argErrors.set("purge_module", (args) =>
      args?.length === 1 ? [mustBeAtom(args[0])] : [],
    );

    ERTS.argErrors.set("check_process_code", (args, cause) => {
      if (args?.length !== 2 && args?.length !== 3) {
        return [];
      }

      const [pid, module] = args;
      let pidError = "";

      if (!Type.isPid(pid)) {
        pidError = "not_pid";
      } else if (pid.node !== ERTS.nodeTable.CLIENT_NODE) {
        pidError = "not_local_pid";
      }

      const fragments = [pidError, mustBeAtom(module)];

      if (args.length === 3) {
        const isBadOption =
          Type.isAtom(cause) && Type.atomToString(cause) === "bad_option";

        fragments.push(isBadOption ? "bad_option" : "");
      }

      return fragments;
    });

    ERTS.codeTable = CodeTable;
  }

  // Whether the given process, undefined or null for none, runs the old code of the given module.
  //
  // A process that runs the page's original code of a module that was replaced isn't found, since the
  // page's functions have no marker: marking them would make every page larger. The original code isn't
  // old code here either, so nothing purges it, and the process goes on running it.
  static isInOldCode(process, name) {
    return isAt(process, oldModules.get(name)?.marker);
  }

  static isLoaded(name) {
    return Interpreter.moduleProxy(name) !== undefined;
  }

  // Whether the server refuses to replace the given module, when it's loaded.
  static isSticky(name) {
    return (
      stickyChanges.get(name) ??
      (CodeTable.preLoadedNames.includes(name) ||
        CodeTable.stickyNames.includes(name))
    );
  }

  // Returns the names of the modules that have current or old code.
  static loadedNames() {
    const names = new Set(oldModules.keys());

    // Only the globals named like a module are read, since reading some of the browser's own ones
    // logs a warning.
    for (const jsName of Object.keys(globalThis)) {
      if (/^(Elixir|Erlang)([_$]|$)/.test(jsName)) {
        const module = globalThis[jsName]?.__exModule__;

        if (module !== undefined) {
          names.add(Type.atomToString(module));
        }
      }
    }

    return [...names];
  }

  // Drops the old code of the given module, whose funs still work, and kills the processes that run it.
  // Returns whether there were any. Throws a ProcessExit when the running process is one of them, once
  // the others are killed.
  static purge(name) {
    const marker = oldModules.get(name)?.marker;
    oldModules.delete(name);

    return killProcesses(marker);
  }

  // Puts back an instance that takeModule() returned. The module must have no current version.
  static putModule(name, instance) {
    const [compiledLambdas, functionClauseHeads, moduleInfos, nativeRecords] =
      Interpreter.moduleMaps;

    putProperty(globalThis, Interpreter.moduleJsName(name), instance.proxy);

    if (instance.lambdas !== undefined) {
      compiledLambdas.set(name, instance.lambdas);
    }

    if (instance.info !== undefined) {
      moduleInfos.set(name, instance.info);
    }

    if (instance.records !== undefined) {
      nativeRecords.set(name, instance.records);
    }

    putProperty(
      functionClauseHeads,
      clauseHeadsKey(name),
      instance.clauseHeads,
    );

    putProperty(
      ERTS.structFields,
      structFieldsKey(name),
      instance.structFields,
    );

    if (instance.marker !== undefined) {
      versionMarkers.set(name, instance.marker);
    }
  }

  // Drops everything loaded at run time and puts back the page's own modules.
  static reset() {
    for (const [name, instance] of pageModules) {
      CodeTable.takeModule(name);
      CodeTable.putModule(name, instance);
    }

    CodeTable.files.clear();
    knownModules.clear();
    oldModules.clear();
    pageModules.clear();
    pendingModules.clear();
    stickyChanges.clear();
  }

  // Returns the file that the code server gives for the given module, or null when it doesn't know the
  // module. A module that came with the page has no file, so it gets what the BEAM gives for one loaded
  // from a binary: an empty name.
  static serverFile(name) {
    // While the page's own version is in use, the file is of a version that's gone.
    if (
      CodeTable.files.has(name) &&
      (pageModules.has(name) || !CodeTable.isLoaded(name))
    ) {
      return CodeTable.files.get(name);
    }

    const pageModule = pageModules.get(name);

    const isPageModule =
      pageModule === undefined
        ? CodeTable.isLoaded(name)
        : pageModule.proxy !== undefined;

    if (!isPageModule) {
      return null;
    }

    return CodeTable.preLoadedNames.includes(name)
      ? Type.atom(PRELOADED)
      : Type.list();
  }

  // Returns the name and the file of each module that the code server knows.
  static serverFiles() {
    const names = new Set([
      ...CodeTable.loadedNames(),
      ...pageModules.keys(),
      ...CodeTable.files.keys(),
    ]);

    return [...names]
      .map((name) => [name, CodeTable.serverFile(name)])
      .filter(([_name, file]) => file !== null);
  }

  // Drops the old code of the given module, unless a process runs it. Returns whether the module has no
  // old code now.
  static softPurge(name) {
    if (processesAt(oldModules.get(name)?.marker).length > 0) {
      return false;
    }

    oldModules.delete(name);

    return true;
  }

  // Makes the given module sticky, or not sticky.
  static stick(name, isSticky) {
    stickyChanges.set(name, isSticky);
  }

  // Takes the current version of the given module out of the runtime and returns it as an instance (see
  // the top comment).
  static takeModule(name) {
    const [compiledLambdas, functionClauseHeads, moduleInfos, nativeRecords] =
      Interpreter.moduleMaps;

    return {
      proxy: takeProperty(globalThis, Interpreter.moduleJsName(name)),
      lambdas: takeEntry(compiledLambdas, name),
      info: takeEntry(moduleInfos, name),
      records: takeEntry(nativeRecords, name),
      clauseHeads: takeProperty(functionClauseHeads, clauseHeadsKey(name)),
      structFields: takeProperty(ERTS.structFields, structFieldsKey(name)),
      marker: takeEntry(versionMarkers, name),
    };
  }
}
