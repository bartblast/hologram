"use strict";

// Keeps the versions of the client's modules that code loading works with: the old code of each
// module, and what the page itself has of a module that a version loaded at run time replaced.
//
// It's in a script of its own (see Hologram.Compiler.build_code_table_js/1), which only the pages
// whose code can reach it load. So nothing in the runtime names it: the script sets ERTS.codeTable, and
// install() hooks it into the runtime's classes. They're handed over, because a script that imported
// them would carry a second copy of the runtime's state.
//
// A module is loaded when its proxy is a global. Compiled code reads the global on each call, so taking
// the proxy away deletes the module, and code already running in it goes on. takeModule() takes a module
// out with everything else the runtime keeps of its code and returns it as an instance: {proxy, lambdas,
// info, records, clauseHeads, structFields}, each undefined when the module has none. putModule() puts an
// instance back. ERTS.moduleMetadata isn't part of it, since the application that a module belongs to
// doesn't change with its code.
//
// A module that came with the page can't be deleted: deleteModule() leaves it as it is, as if the
// server's next call had already loaded it again. When a version loaded at run time replaces it, the
// page's instance is kept aside. It isn't old code, and comes back when the version is deleted.
//
// Scripts of the page can come later, and define functions of modules that were replaced. These go into
// the page's instances: while a script's functions are defined, the page's instances are in place, and
// the loaded versions after that.
//
// Modules are named by their atom text here.

let ERTS = null;
let Interpreter = null;
let Type = null;

// The old code of each module that has some, as an instance by the module's name.
const oldModules = new Map();

// What the page has of each module whose current version was loaded at run time, as an instance by the
// module's name. The instance is empty when the page doesn't have the module.
const pageModules = new Map();

// The current versions of the modules in pageModules while the page's instances are in place.
const setAsideModules = new Map();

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
  // The names of the modules that erlang:pre_loaded/0 gives on the server, set by the table's script.
  static preLoadedNames = [];

  // Deletes the current version of the given module: it becomes the module's old code. A module that
  // came with the page stays. Returns whether the module was loaded. The caller checks that the module
  // has no old code.
  static deleteModule(name) {
    if (!pageModules.has(name)) {
      return CodeTable.isLoaded(name);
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

    // Null in a build with pausable execution off.
    if (ERTS.scheduler !== null) {
      const resetScheduler = ERTS.scheduler.reset;

      ERTS.scheduler.reset = () => {
        CodeTable.reset();
        resetScheduler.call(ERTS.scheduler);
      };
    }

    for (const functionName of ["check_old_code", "delete_module"]) {
      ERTS.argErrors.set(functionName, (args) =>
        args?.length === 1 ? ["not_atom"] : [],
      );
    }

    ERTS.codeTable = CodeTable;
  }

  static isLoaded(name) {
    return Interpreter.moduleProxy(name) !== undefined;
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

  // Makes the version of the given module that the given function defines the current one. The former
  // one becomes the module's old code, or is kept aside when it came with the page. The caller checks
  // that the module has no old code.
  static loadModule(name, define) {
    const formerModules = pageModules.has(name) ? oldModules : pageModules;
    formerModules.set(name, CodeTable.takeModule(name));

    define();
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
  }

  // Drops everything loaded at run time and puts back the page's own modules.
  static reset() {
    for (const [name, instance] of pageModules) {
      CodeTable.takeModule(name);
      CodeTable.putModule(name, instance);
    }

    oldModules.clear();
    pageModules.clear();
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
    };
  }
}
