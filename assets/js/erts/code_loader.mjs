"use strict";

// Loads modules at run time: turns BEAM files into the client's code, makes it current, and runs on_load
// functions. What's loaded is kept in the code table (see erts/code_table.mjs).
//
// It's in a script of its own (see Hologram.Compiler.build_code_loader_js/1), which only the pages
// whose code can load a module load. Each of them has the code table's script too. The two can run in any
// order, so install() doesn't read the table: the rest does, once all the page's scripts are defined.
//
// A version is loaded in two steps, as on the BEAM: prepare() turns a BEAM file into prepared code, and
// finishLoading() makes the prepared code of one or more modules current, or of none of them when it
// can't. The code of a module with an on_load function is kept as pending until finishOnLoad() tells
// whether to keep it.
//
// A version's code is defined with an interpreter of its own, which puts the version's marker into the
// functions (see buildVersionInterpreter() here, and the top comment of the code table).
//
// Modules are named by their atom text here.

let ERTS = null;
let HologramBoxedError = null;
let HologramInterpreterError = null;
let Interpreter = null;
let Type = null;

// The prepared code that hasn't been loaded yet: {name, define, onLoad} objects (see prepare()).
const preparedCodes = new WeakSet();

// The marker of the version that each function of one belongs to, by the function's entry block.
const markersByEntry = new WeakMap();

// The processes that stand in for the root process while an on_load function runs (see runOnLoad()).
const rootStandIns = new WeakSet();

function buildError(reason) {
  return Type.tuple([
    Type.atom("error"),
    typeof reason === "string" ? Type.atom(reason) : reason,
  ]);
}

// Returns the interpreter that a version of the given module is defined with: the page's one, except
// that the functions get the version's marker, and that the version's code creates the module's own
// records as the version declares them, also once another version is the current one. Compiled code
// takes the functions it uses from the interpreter while it's defined, so putting these into the page's
// one wouldn't reach code that looks them up later. The version's instance gets the on_load function
// with the given name, if any.
function buildVersionInterpreter(instance, onLoadName) {
  const {marker} = instance;
  const versionInterpreter = Object.create(Interpreter);

  versionInterpreter.createNativeRecord = (module, name, external, ...rest) => {
    if (external) {
      return Interpreter.createNativeRecord(module, name, external, ...rest);
    }

    const nativeRecordEntry = Interpreter.nativeRecordEntry;
    Interpreter.nativeRecordEntry = () => instance.records.get(name);

    try {
      return Interpreter.createNativeRecord(module, name, external, ...rest);
    } finally {
      Interpreter.nativeRecordEntry = nativeRecordEntry;
    }
  };

  versionInterpreter.definePausableFunction = (...args) => {
    const [module, functionName, arity] = args;
    const fun = Interpreter.definePausableFunction(...args);
    const entry = fun.entry;

    fun.entry = (stack) => {
      // Something the on_load function started or gave a fun to can get here after the version was dropped.
      if (instance.isDropped) {
        Interpreter.raiseUndefinedFunctionError(
          Type.atom(module),
          functionName,
          ERTS.scheduler.state.x.slice(0, arity),
        );
      }

      // It's there already when the process started with a fun of the version (see startMarker()).
      if (stack.at(-1) !== marker) {
        stack.push(marker);
      }

      return entry(stack);
    };

    markersByEntry.set(fun.entry, marker);

    if (functionName === onLoadName && arity === 0) {
      instance.onLoad = fun;
    }

    return fun;
  };

  return versionInterpreter;
}

// Defines a version of the given module with the given function, and returns it as an instance. The
// module's current version stays, also when the function throws.
function defineInstance(name, define, onLoadName) {
  const table = ERTS.codeTable;
  const current = table.takeModule(name);

  // The continuation of what a function returns to is below the marker.
  const marker = (stack) => stack.pop();
  table.state.markers.add(marker);

  const instance = {marker};

  try {
    define(buildVersionInterpreter(instance, onLoadName));
  } finally {
    Object.assign(instance, table.takeModule(name), {marker});
    table.putModule(name, current);
  }

  // A version without funs is still loaded, so calling another version's fun raises badfun. Without the
  // map it would raise undef, as for a module that isn't loaded.
  instance.lambdas ??= new Map();

  return instance;
}

// The reason that a process ends with when the given boxed error ends it.
function exitReason(error) {
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const {kind, value} = error;
  const kindName = Type.atomToString(kind);

  if (kindName === "exit") {
    return value;
  }

  return Type.tuple([
    kindName === "throw" ? Type.tuple([Type.atom("nocatch"), value]) : value,
    globalThis.Hologram.config.stacktraces
      ? Interpreter.boxStacktrace(error)
      : Type.list(),
  ]);
}

// Answers finish_loading/2. Without isEnsuring, a module that's loaded is replaced.
function finishAll(items, isEnsuring) {
  const table = ERTS.codeTable;

  const codes = Type.listToArray(items)
    .map((item) => {
      const [module, code] = Type.tupleToArray(item);
      return [Type.atomToString(module), ...Type.tupleToArray(code)];
    })
    .filter(([name]) => !(isEnsuring && table.isLoaded(name)));

  const names = codes.map(([name]) => name);

  const buildErrors = (failedNames, reason) =>
    buildError(
      Type.list(
        failedNames.map((name) =>
          Type.tuple([Type.atom(name), Type.atom(reason)]),
        ),
      ),
    );

  const pendingNames = names.filter(CodeLoader.isOnLoadRunning);

  if (pendingNames.length > 0) {
    return buildErrors(pendingNames, "pending_on_load");
  }

  const stickyNames = names.filter(isLocked);

  if (stickyNames.length > 0) {
    return buildErrors(stickyNames, "sticky_directory");
  }

  const problem = CodeLoader.finishLoading(
    preparedCodesOf(
      Type.list(codes.map(([_name, preparedCode]) => preparedCode)),
    ),
  );

  if (problem !== null) {
    const [reason, failedNames] = problem;
    return buildErrors(failedNames, reason);
  }

  for (const [name, _preparedCode, file] of codes) {
    table.files.set(name, file);
  }

  return Type.atom("ok");
}

// Ends the loading of the given module's pending version, like CodeLoader.finishOnLoad(). Returns whether
// there was one. The given ProcessExit of the root process, null for none, is thrown ahead of one that the
// drop throws, since the first signal that ends a process gives its reason.
function finishPending(name, isKept, rootExit) {
  if (!CodeLoader.hasPendingCode(name)) {
    return false;
  }

  try {
    CodeLoader.finishOnLoad(name, isKept);
  } catch (error) {
    throw rootExit ?? error;
  }

  return true;
}

// Returns what erlang:apply/2 calls in a call of the module's function with the args, directly or
// through erlang:apply/3 or a capture of either, or null when the call is of another function. It can
// be any term, since apply/3 is given the terms of its call unchecked.
function funAppliedFirst(module, name, args) {
  let call = [module, name, args];

  // A loop, since a deep nesting of calls would overflow the JS stack.
  while (isApplyCall(...call)) {
    const applyArgs = Type.listToArray(call[2]);

    if (applyArgs.length === 3) {
      call = applyArgs;
    } else if (applyArgs.length === 2 && isApplyCapture(...applyArgs)) {
      call = [call[0], call[1], applyArgs[1]];
    } else {
      return applyArgs.length === 2 ? applyArgs[0] : null;
    }
  }

  return null;
}

// Whether the terms are the ones of a call of a function named erlang:apply, with any number of args.
function isApplyCall(module, name, args) {
  return (
    Type.isAtom(module) &&
    Type.isAtom(name) &&
    Type.isProperList(args) &&
    Type.atomToString(module) === "erlang" &&
    Type.atomToString(name) === "apply"
  );
}

// Whether the term is a capture of a function named erlang:apply that can be called with the args.
function isApplyCapture(term, args) {
  return (
    Type.isAnonymousFunction(term) &&
    term.capturedModule === ":erlang" &&
    term.capturedFunction === "apply" &&
    Type.isProperList(args) &&
    Type.listToArray(args).length === term.arity
  );
}

// Whether the server refuses to replace the given module.
function isLocked(name) {
  return ERTS.codeTable.isSticky(name) && ERTS.codeTable.isLoaded(name);
}

// Makes the prepared code of the given module current, unless isEnsuring is true and the module is
// loaded, and returns the server's answer. OTP also logs why a module couldn't be loaded.
function load(preparedCode, module, file, isEnsuring) {
  const table = ERTS.codeTable;
  const name = Type.atomToString(module);

  // The server would wait for the on_load function that asks.
  if (CodeLoader.isOnLoadRunning(name)) {
    return buildError("deadlock");
  }

  if (!(isEnsuring && table.isLoaded(name))) {
    if (isLocked(name)) {
      return buildError("sticky_directory");
    }

    const problem = CodeLoader.finishLoading(
      preparedCodesOf(Type.list([preparedCode])),
    );

    if (problem !== null) {
      const [reason] = problem;

      if (reason !== "on_load") {
        return buildError(reason);
      }

      return runOnLoad(name, file)
        ? Type.tuple([Type.atom("module"), module])
        : buildError("on_load_failure");
    }

    table.files.set(name, file);
  }

  return Type.tuple([Type.atom("module"), module]);
}

// Makes the given instance the module's current version. The former one becomes the module's old code,
// or is kept aside when it came with the page.
function makeCurrent(name, instance) {
  const {putModule, state, takeModule} = ERTS.codeTable;
  const {oldModules, pageModules} = state;
  const formerModules = pageModules.has(name) ? oldModules : pageModules;

  formerModules.set(name, takeModule(name));
  putModule(name, instance);
}

// Returns the prepared codes that the given list of references is for. Raises like
// erlang:finish_loading/1 when it can't be given the list.
function preparedCodesOf(references) {
  const codes = Type.isProperList(references)
    ? Type.listToArray(references).map(CodeLoader.preparedCode)
    : [null];

  const raise = (reason) =>
    Interpreter.raiseBifError(reason, "erlang", "finish_loading", [references]);

  if (codes.includes(null)) {
    raise("badarg");
  }

  if (codes.length > 1 && codes.some(({onLoad}) => onLoad !== null)) {
    raise("system_limit");
  }

  return codes;
}

// Runs the on_load function of the given module's pending version, and keeps the version, which came from
// the given file, when it returns ok, or drops it. Returns whether it's kept.
//
// As in OTP's server, the function runs in a process of its own, which ends with the function's result.
// The scheduler doesn't run that process: it stands in for the caller during the function.
// TODO: in #3299, let the scheduler run it, so that the function can wait. Until then what the function
// puts in the process dictionary stays with the caller, and process_info/2 gives the caller's dictionary
// and stacktrace for the function's process. The two also share one slice, so what one of them used can be
// in the reductions of the other. A function called from the root process also stops when it
// ends the root process, and its module isn't loaded, where on the BEAM it goes on and can still load it.
function runOnLoad(name, file) {
  const {scheduler} = ERTS;
  const {state} = scheduler;
  const loader = scheduler.current();
  const {stack: loaderStack, switchIn, switchOut} = loader;
  const formerProcess = state.process;

  // The scheduler's loop skips a process that isn't runnable.
  const process = scheduler.spawn(null, []);
  process.status = "running";

  // The function goes on when a signal ends its process outside the scheduler's loop (see below), so the
  // process keeps its stack. Without it the scheduler couldn't unwind a ProcessExit of the root.
  const {stack} = process;
  Object.defineProperty(process, "stack", {get: () => stack, set: () => {}});

  // Outside the scheduler's loop a ProcessExit is always the root's, also in a load inside another one.
  const isForRoot = formerProcess === null || rootStandIns.has(formerProcess);

  if (isForRoot) {
    rootStandIns.add(process);
  }

  let result = null;
  let isKept = false;
  let wasPending = false;
  let ownExit = null;
  let endReason = null;

  // For when a signal ended the caller, whose code still runs.
  const reviveLoader = () => {
    if (loader.exitReason === null) {
      return;
    }

    endReason = loader.exitReason;

    Object.assign(loader, {
      exitReason: null,
      stack: loaderStack,
      status: "running",
      switchIn,
      switchOut,
      trapExit: false,
    });
  };

  // Calls the function, which sends signals. They can run code of the app, and when the function ended the
  // caller, that code runs in the root process, since an ended process can't get links, monitors and messages.
  const sendSignals = (fun) => {
    state.process = loader.exitReason === null ? formerProcess : null;

    try {
      return fun();
    } finally {
      state.process = formerProcess;
    }
  };

  try {
    state.process = process;

    try {
      result = CodeLoader.callOnLoad(name);
      isKept = Interpreter.isStrictlyEqual(result, Type.atom("ok"));
    } catch (error) {
      if (error instanceof HologramBoxedError) {
        result = exitReason(error);
      } else if (error?.name === "ProcessExit") {
        result = error.reason;

        if (isForRoot) {
          ownExit = error;
        }
      } else if (process.exitReason === null) {
        // A JavaScript error, like one in Hologram's own code.
        result = Type.atom("error");
        throw error;
      }
    } finally {
      try {
        sendSignals(() => {
          // Outside the scheduler's loop a signal ends the process at once, and the function goes on.
          if (process.exitReason !== null) {
            isKept = false;
            scheduler.releaseHeldBy(process.pid);
          } else {
            process.trapExit = false;
            scheduler.exitSignal(process.pid, process, result, "exit");
          }
        });
      } catch (error) {
        // The caller was linked to a process that went down with this one.
        ownExit ??= error;
      }
    }
  } finally {
    try {
      // Dropping the version kills the processes that run it.
      wasPending = sendSignals(() =>
        finishPending(name, isKept, isForRoot ? ownExit : null),
      );
    } finally {
      reviveLoader();
    }
  }

  if (isKept && wasPending) {
    ERTS.codeTable.files.set(name, file);
  }

  if (ownExit !== null) {
    throw ownExit;
  }

  // Now that the caller is the running process again, the signal stops its code.
  if (endReason !== null) {
    scheduler.exitSignal(loader.pid, loader, endReason, "exit");
  }

  // The function finished the loading itself, and the module stays as that left it. On the BEAM this
  // error ends OTP's purger, and the node with it.
  if (!wasPending) {
    Interpreter.raiseBifError("badarg", "erlang", "finish_after_on_load", [
      Type.atom(name),
      Type.boolean(isKept),
    ]);
  }

  return isKept;
}

export default class CodeLoader {
  // Answers the requests to the code server that are about loading a module (see code_server:call/1),
  // given as the tag and the number of params, like "load_module/5", and the params. Returns null for
  // any other request, which the function answers itself.
  static answer(kind, params) {
    const [param, module, file, purges, isEnsuring] = params;

    switch (kind) {
      case "finish_loading/2":
        return finishAll(param, Type.isTrue(module));

      // The server would wait for the on_load function that asks.
      case "get_object_code_for_loading/1":
        return Type.isAtom(param) &&
          CodeLoader.isOnLoadRunning(Type.atomToString(param))
          ? buildError("deadlock")
          : null;

      case "load_error/2":
        return Type.atom("ok");

      case "load_module/5": {
        if (!Type.isAtom(module)) {
          return null;
        }

        const name = Type.atomToString(module);
        const answer = () => load(param, module, file, Type.isTrue(isEnsuring));

        if (Type.isTrue(purges) && ERTS.codeTable.isLoaded(name)) {
          try {
            ERTS.codeTable.purge(name);
          } catch (error) {
            // The purge killed the caller. OTP's server still loads the module, so another process does.
            ERTS.scheduler.spawn((stack) => {
              answer();
              return stack.pop();
            }, []);

            throw error;
          }
        }

        return answer();
      }

      // OTP's code sends it once it has read the file that the server found.
      case "load_ok/4":
        return load(param, module, file, true);
    }

    return null;
  }

  // Runs the on_load function of the given module's pending version in the running process, and returns
  // its result. The function can't wait for a message. The caller checks that there is such a version.
  static callOnLoad(name) {
    const instance = ERTS.codeTable.state.pendingModules.get(name);

    // The function can call itself this way.
    const wasRunning = instance.isOnLoadRunning;
    instance.isOnLoadRunning = true;

    try {
      return instance.onLoad();
    } finally {
      instance.isOnLoadRunning = wasRunning;
    }
  }

  // Compiles the given BEAM file, a binary term that the loader accepts, to the client's code. Returns
  // {define, onLoad}: define() is given an interpreter and defines the module's functions with it, and
  // onLoad is the name of the module's on_load function, or null. The code has to be compiled with the
  // :drops_frames? option of Hologram.Compiler.Bytecode.compile/3 and with all its functions pausable
  // (see the top comment of the code table).
  // TODO: compile the file, in #3297.
  static compileModule(_beam) {
    Interpreter.raiseNotYetPortedError(
      "erts_internal",
      "prepare_loading",
      2,
      "BEAM files (see https://github.com/bartblast/hologram/issues/3297)",
    );
  }

  // Makes the given prepared codes current, all of them or none. Returns null when it did, or else
  // [reason, names] with the BEAM's reason and the modules it's for. With the reason on_load the code is
  // pending. The caller checks that only a single one has an on_load function.
  static finishLoading(codes) {
    const {knownModules, oldModules, pageModules, pendingModules} =
      ERTS.codeTable.state;

    const names = codes.map(({name}) => name);

    // The BEAM lists the modules with an error in reverse.
    const duplicated = names
      .filter((name, index) => names.indexOf(name) !== index)
      .reverse();

    if (duplicated.length > 0) {
      return ["duplicated", duplicated];
    }

    const notPurged = names
      .filter((name) => oldModules.has(name) && pageModules.has(name))
      .reverse();

    if (notPurged.length > 0) {
      return ["not_purged", notPurged];
    }

    const instances = codes.map(({name, define, onLoad}) =>
      defineInstance(name, define, onLoad),
    );

    let result = null;

    codes.forEach((code, index) => {
      const {name, onLoad} = code;
      preparedCodes.delete(code);
      knownModules.add(name);

      if (onLoad === null) {
        makeCurrent(name, instances[index]);
      } else {
        pendingModules.set(name, instances[index]);
        result = ["on_load", names];
      }
    });

    return result;
  }

  // Does what erlang:finish_loading/1 does with the given list of references to prepared code.
  static finishLoadingTerm(references) {
    const problem = CodeLoader.finishLoading(preparedCodesOf(references));

    if (problem === null) {
      return Type.atom("ok");
    }

    const [reason, names] = problem;

    return Type.tuple([Type.atom(reason), Type.list(names.map(Type.atom))]);
  }

  // Ends the loading of the given module's pending version. It becomes the current one when isKept is
  // true. Otherwise it's dropped, and the processes that run it are killed. The caller checks that there
  // is such a version.
  static finishOnLoad(name, isKept) {
    const {killProcesses, pendingModules} = ERTS.codeTable.state;
    const instance = pendingModules.get(name);
    pendingModules.delete(name);

    if (isKept) {
      makeCurrent(name, instance);
    } else {
      instance.isDropped = true;
      killProcesses(instance.marker);
    }
  }

  // Whether the given module has a version whose on_load function hasn't been accepted yet.
  static hasPendingCode(name) {
    return ERTS.codeTable.state.pendingModules.has(name);
  }

  // Hooks the loader into the runtime's classes, like CodeTable.install(). Only the first loader is
  // hooked in, for the same reason.
  static install(deps) {
    if (deps.ERTS.codeLoader !== undefined) {
      return;
    }

    ({ERTS, HologramBoxedError, HologramInterpreterError, Interpreter, Type} =
      deps);

    const nativeRecordEntry = Interpreter.nativeRecordEntry;

    // Only the page's code of a module creates the module's own records through the page's interpreter
    // (see buildVersionInterpreter()), so its records are the ones that came with the page.
    Interpreter.nativeRecordEntry = (module, name, external) => {
      const pageModule =
        external === false
          ? ERTS.codeTable?.state.pageModules.get(module)
          : undefined;

      return pageModule === undefined
        ? nativeRecordEntry(module, name)
        : pageModule.records.get(name);
    };

    // Null in a build with pausable execution off.
    if (ERTS.scheduler !== null) {
      ERTS.scheduler.startMarker = CodeLoader.startMarker;
    }

    for (const functionName of ["load_module", "prepare_loading"]) {
      ERTS.argErrors.set(functionName, (args) =>
        args?.length === 2
          ? [
              Type.isAtom(args[0]) ? "" : "not_atom",
              Type.isBinary(args[1]) ? "" : "not_binary",
            ]
          : [],
      );
    }

    ERTS.codeLoader = CodeLoader;
  }

  // Whether the code that asks runs inside the on_load function of the given module's pending version.
  static isOnLoadRunning(name) {
    return (
      ERTS.codeTable.state.pendingModules.get(name)?.isOnLoadRunning === true
    );
  }

  // Compiles the given BEAM file of the given module, and returns a reference to the prepared code.
  // Each step of the loading after this one needs the scheduler, so a build without it stops here.
  static prepare(name, beam) {
    if (ERTS.scheduler === null) {
      throw new HologramInterpreterError(
        "loading a module on the client needs pausable execution, which is off",
      );
    }

    const code = {name, ...CodeLoader.compileModule(beam)};
    preparedCodes.add(code);

    return ERTS.registerNativeObject(code);
  }

  // Returns the prepared code that the given term refers to, or null when it's not a reference to code
  // that's still to be loaded.
  static preparedCode(term) {
    const code = Type.isReference(term)
      ? ERTS.nativeObjectRegistry.get(term)
      : null;

    return preparedCodes.has(code) ? code : null;
  }

  // Returns the marker of the version whose fun a process with the given entry (see
  // Scheduler.spawnDescribed()) calls first, or undefined when there's none. spawn_link/1 and the like
  // start a fun with erlang:apply/2, which erlang:apply/3 or a capture can also call. A process that
  // starts in other code and calls the version's fun from there, as with proc_lib:spawn/1, gives
  // undefined, so it isn't seen to run the version before it runs.
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  static startMarker({type, fun, module, name, args}) {
    const startFun = type === "fun" ? fun : funAppliedFirst(module, name, args);

    if (startFun === null || !Type.isAnonymousFunction(startFun)) {
      return undefined;
    }

    // A fun decoded before its module was loaded gets its code only when it's needed.
    Interpreter.resolveCompiledFun(startFun);

    return markersByEntry.get(startFun.lambda?.entry);
  }
}
