"use strict";

// Runs functions the bytecode compiler compiled and prints their results for
// Hologram.Test.BytecodeRunner. Mocha loads every file in this folder as a test file,
// so this one only exports functions.

import Bitstring from "../../../assets/js/bitstring.mjs";
import CallStack from "../../../assets/js/erts/call_stack.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";

// The prefix of the output lines Hologram.Test.BytecodeRunner parses.
export const RESULT_MARKER = "BYTECODE_RUNNER_RESULT ";

const HEX_DIGITS = new TextEncoder().encode("0123456789abcdef");

// Works on typed arrays, since results can hold tens of MB. It can't use Node's Buffer,
// because stdlib_page.mjs runs this module in Chrome.
function bytesToHex(bytes) {
  const digits = new Uint8Array(bytes.length * 2);

  for (let i = 0; i < bytes.length; i++) {
    digits[2 * i] = HEX_DIGITS[bytes[i] >> 4];
    digits[2 * i + 1] = HEX_DIGITS[bytes[i] & 15];
  }

  return new TextDecoder().decode(digits);
}

// Turns a term into tagged JSON that keeps what the Serializer loses: improper list
// tails, -0.0 and leftover bits. Native records carry their definition besides the
// values, and their inspect text for OTP releases without native records. Pids, ports,
// refs and funs come as their inspect text.
export function encodeTerm(term) {
  switch (Type.typeOf(term)) {
    case "atom":
      return {atom: Type.atomToString(term)};

    case "integer":
      return {integer: Type.integerToBigInt(term).toString()};

    case "float": {
      const bytes = new Uint8Array(8);
      new DataView(bytes.buffer).setFloat64(0, Type.floatToNumber(term));

      return {float: bytesToHex(bytes)};
    }

    case "bitstring":
      return {
        bitstring: bytesToHex(Bitstring.toBytes(term)),
        bitCount: Bitstring.calculateBitCount(term),
      };

    case "list": {
      const items = Type.listToArray(term);

      if (Type.isImproperList(term)) {
        return {
          list: items.slice(0, -1).map(encodeTerm),
          tail: encodeTerm(items[items.length - 1]),
        };
      }

      return {list: items.map(encodeTerm), tail: null};
    }

    case "tuple":
      return {tuple: Type.tupleToArray(term).map(encodeTerm)};

    case "map":
      return {
        map: Type.mapEntries(term).map(([key, value]) => [
          encodeTerm(key),
          encodeTerm(value),
        ]),
      };

    case "native_record": {
      const fieldNames = Type.nativeRecordFieldNames(term);
      const values = Type.nativeRecordValues(term);

      return {
        native_record: {
          module: encodeTerm(Type.nativeRecordModule(term)),
          name: encodeTerm(Type.nativeRecordName(term)),
          isExported: Type.nativeRecordIsExported(term),
          text: Interpreter.inspect(term),
          fields: fieldNames.map((fieldName, index) => [
            encodeTerm(fieldName),
            encodeTerm(values[index]),
          ]),
        },
      };
    }

    case undefined:
      throw new Error(`not a term: ${String(term)}`);

    default:
      return {js_term: Type.typeOf(term), text: Interpreter.inspect(term)};
  }
}

// Thrown by the stubs installMissingImportStubs puts in place of imported functions the client
// lacks, so a call reaching one is reported as missing rather than as a crash.
export class MissingFunction extends Error {
  constructor(module, functionName, arity) {
    super(`${module}:${functionName}/${arity} is missing on the client`);

    this.name = "MissingFunction";
    this.mfa = [module, functionName, arity];
  }
}

// Defines the given [module, function, arity] ports of Erlang modules, which defineRuntimeGlobals()
// puts there as plain functions, as ports that wait for a promise, like a bundle does.
export function defineWaitingPorts(ports) {
  for (const [module, functionName, arity] of ports) {
    const port =
      globalThis[Interpreter.moduleJsName(module)][`${functionName}/${arity}`];

    Interpreter.defineWaitingPort(module, functionName, arity, port);
  }
}

// Puts a stub throwing MissingFunction in place of each [module, function, arity] import the client
// lacks, making a module proxy when the client lacks the whole module. Checked with `in`, since a
// missing function read from a module proxy is a function raising undef. A stub is exported, so
// apply/3 reaches it too, but function_exported/3 reports it as absent, as on a client without the
// function. A [module, function, arity] import the BEAM lacks too runs the process's error handler, or
// raises undef, as on the BEAM. The runtime does that by itself, except on a plain module object, so
// only those get a function doing it, which stays unexported. Pausable code enters it through its
// entry, as it enters a missing function of a proxy. Checked by reading the function, which a proxy always gives.
export function installMissingImportStubs(stubbedImports, absentImports) {
  // Function/arity keys by module, since a module or function name can hold a colon.
  const stubbedKeys = new Map();

  for (const [module, functionName, arity] of stubbedImports) {
    const key = `${functionName}/${arity}`;
    const moduleJsName = Interpreter.moduleJsName(module);

    Interpreter.maybeInitModuleProxy(module, moduleJsName, "erlang");

    const moduleGlobal = globalThis[moduleJsName];

    if (!(key in moduleGlobal)) {
      moduleGlobal[key] = () => {
        throw new MissingFunction(module, functionName, arity);
      };

      moduleGlobal.__exports__?.add(key);

      if (!stubbedKeys.has(module)) {
        stubbedKeys.set(module, new Set());
      }

      stubbedKeys.get(module).add(key);
    }
  }

  for (const [module, functionName, arity] of absentImports) {
    const key = `${functionName}/${arity}`;
    const moduleGlobal = globalThis[Interpreter.moduleJsName(module)];

    if (moduleGlobal !== undefined && moduleGlobal[key] === undefined) {
      const callFor = (args) =>
        Interpreter.undefinedFunctionCall(
          Type.atom(module),
          functionName,
          args,
        ) ??
        Interpreter.raiseUndefinedFunctionError(
          Type.atom(module),
          functionName,
          args,
        );

      const fun = (...args) => {
        const [handler, handlerArgs] = callFor(args);

        return handler(...handlerArgs);
      };

      fun.entry = () => {
        const scheduler = Interpreter.scheduler();

        return scheduler.enterFunction(
          ...callFor(scheduler.state.x.slice(0, arity)),
          () => `:${module}.${functionName}/${arity}`,
        );
      };

      moduleGlobal[key] = fun;
    }
  }

  if (stubbedKeys.size > 0) {
    hideStubsFromFunctionExported(stubbedKeys);
  }
}

function hideStubsFromFunctionExported(stubbedKeys) {
  const erlang = globalThis[Interpreter.moduleJsName("erlang")];
  const functionExported = erlang["function_exported/3"];

  erlang["function_exported/3"] = (module, functionName, arity) => {
    if (
      Type.isAtom(module) &&
      Type.isAtom(functionName) &&
      Type.isInteger(arity)
    ) {
      const key = `${Type.atomToString(functionName)}/${Type.integerToBigInt(arity)}`;

      if (stubbedKeys.get(Type.atomToString(module))?.has(key)) {
        return Type.boolean(false);
      }
    }

    return functionExported(module, functionName, arity);
  };
}

// Calls the function in the current process and returns {returned: value} or {thrown: error}, both as
// they are. A pausable function runs to its end there too, so it can't wait for a message. A function
// compiled as async, or a waiting copy (named f@async), returns a promise, which is awaited. Any
// other function's result isn't, so a promise it returns is the value.
export async function callRaw(moduleProxy, name, args, isAwaited) {
  try {
    const result = moduleProxy[`${name}/${args.length}`](...args);

    // Nothing awaits a promise the call wasn't expected to return, so its rejection would end the
    // node process. Encoding it crashes the call instead (see encodeOutcome).
    if (!isAwaited && result instanceof Promise) {
      result.catch(() => {});
    }

    return {returned: isAwaited ? await result : result};
  } catch (error) {
    return {thrown: error};
  }
}

// Calls the function and returns its encoded result. A pausable function runs as a process of its own.
async function callResult(moduleProxy, name, args, isAwaited) {
  const key = `${name}/${args.length}`;

  // Asked first, since the proxy gives a stub with an entry for a function it doesn't have.
  const entry = key in moduleProxy ? moduleProxy[key].entry : undefined;

  return encodeOutcome(
    entry === undefined
      ? await callRaw(moduleProxy, name, args, isAwaited)
      : await callInProcess(entry, args),
  );
}

// Calls a pausable function as a process of its own and returns the outcome as callRaw does.
async function callInProcess(entry, args) {
  try {
    return {returned: await processResult(entry, args)};
  } catch (error) {
    return {thrown: error};
  }
}

// Turns what callRaw or callInProcess returns into an encoded result.
export function encodeOutcome(outcome) {
  if ("thrown" in outcome) {
    return thrownResult(outcome.thrown);
  }

  try {
    return {ok: encodeTerm(outcome.returned)};
  } catch (error) {
    return thrownResult(error);
  }
}

// Returns the result of a process that has ended or throws its error, or a ProcessExit when an exit
// signal ended it. Throws for one that hasn't ended too, since the caller has waited for all it can.
export function finishedResult(process) {
  switch (process.status) {
    case "done":
      return process.result;

    case "exited":
      throw new ProcessExit(process.exitReason);

    case "failed":
      throw process.error;

    default:
      throw new Error(
        `the call's process is ${process.status}, with nothing left to run`,
      );
  }
}

// Runs a pausable function as a process, started at its entry block, because only a process can wait,
// and a call from JS can't. Returns or throws as finishedResult does. While a process waits for a promise,
// like the one of a file read, or a timer is pending, like the one of a receive with a timeout, the
// function's process can still be woken, so it's waited for. A promise that never settles is up to the
// time limit of the node run.
async function processResult(entry, args) {
  const {awaitPromise, awaitTerm} = Scheduler;

  // The scheduler doesn't list its processes, so the ones that waited for a promise are kept here.
  const awaitingProcesses = new Set();

  const track =
    (awaitFun) =>
    (...awaitArgs) => {
      awaitingProcesses.add(Scheduler.state.process);
      return awaitFun(...awaitArgs);
    };

  Scheduler.awaitPromise = track(awaitPromise);
  Scheduler.awaitTerm = track(awaitTerm);

  // A process that was woken can wait again, or have ended, so each turn looks at what it waits for now.
  const isPromisePending = () =>
    [...awaitingProcesses].some(
      (process) => process !== null && process.awaiting !== null,
    );

  try {
    const process = Scheduler.spawn(entry, args);
    Scheduler.run();

    while (
      process.status === "waiting" &&
      (isPromisePending() || hasPendingTimeout())
    ) {
      await nextMacrotask();
    }

    return finishedResult(process);
  } finally {
    Scheduler.awaitPromise = awaitPromise;
    Scheduler.awaitTerm = awaitTerm;
  }
}

function nextMacrotask() {
  return new Promise((resolve) => setTimeout(resolve, 1));
}

// Whether a JS timeout is set, as node sees it. The scheduler doesn't say which timers it has.
function hasPendingTimeout() {
  return globalThis.process.getActiveResourcesInfo().includes("Timeout");
}

// Checking a thrown value's class can itself throw, like for a revoked proxy, so such a value
// crashes its call only, leaving the later calls running.
function thrownResult(error) {
  try {
    if (error instanceof HologramBoxedError) {
      return boxedErrorResult(error);
    }

    if (error instanceof ProcessExit) {
      return processExitResult(error);
    }

    if (error instanceof MissingFunction) {
      return {missing: error.mfa};
    }
  } catch {
    return {crash: "unclassifiable thrown value"};
  }

  return {crash: crashText(error)};
}

// A boxed error's kind and value can hold a value that isn't a term, which encodeTerm throws on,
// so such an error crashes its call only, leaving the later calls running.
function boxedErrorResult(error) {
  try {
    return {
      error: {
        kind: encodeTerm(error.kind),
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        value: encodeTerm(error.value),
        topFrame: encodeTopFrame(error),
      },
    };
  } catch (encodeError) {
    return {crash: `unencodable boxed error: ${crashText(encodeError)}`};
  }
}

// A process an exit signal ended, as Hologram.Test.BytecodeRunner.run_beam gives it: an exit with
// the reason and no stacktrace.
function processExitResult(error) {
  try {
    return {
      error: {
        kind: encodeTerm(Type.atom("exit")),
        value: encodeTerm(error.reason),
        topFrame: null,
      },
    };
  } catch (encodeError) {
    return {crash: `unencodable exit reason: ${crashText(encodeError)}`};
  }
}

// The frame that raised the error, with its error_info map, or null when the error has none. With
// stacktraces off, the frame names no function for the raises the compiler emits itself, like a
// failed match, case or if, a missing map key or a non-finite float result, and for a call to
// erlang:error that isn't in compiled code, such as one through apply: its module, function and
// arityOrArgs are all nil here, even when the raise gave args.
function encodeTopFrame(error) {
  const topFrame = CallStack.unboxTopFrame(Interpreter.boxStacktrace(error));

  if (topFrame === null) {
    return null;
  }

  // A caught error raised again by erlang:raise/3 has no raw frames, only the given trace.
  const isNamed = error.stacktrace[0]?.function !== null;

  return {
    module: encodeTerm(topFrame.module),
    function: encodeTerm(topFrame.function),
    arityOrArgs: encodeTerm(isNamed ? topFrame.arityOrArgs : Type.nil()),
    errorInfo:
      topFrame.errorInfo === null ? null : encodeTerm(topFrame.errorInfo),
  };
}

// Formatting a thrown value can throw too, like String() on an object without a prototype, so a
// fixed text stands in, leaving the later calls running.
function crashText(error) {
  try {
    return error instanceof Error
      ? `${error.name}: ${error.message}`
      : String(error);
  } catch {
    return "unformattable thrown value";
  }
}

// Calls each [name, args, isAwaited] function of the module and prints one result line per call: a
// value, a raised boxed error, a missing function the call reached, or a crash for any other
// exception, which leaves the later calls running.
export async function runCalls(module, calls) {
  // A module with no functions but module_info/0,1 defines no module object, so its calls raise
  // undef like calls to any module the client lacks.
  const moduleProxy =
    globalThis[Interpreter.moduleJsName(module)] ??
    Interpreter.missingModule(module);

  for (const [name, args, isAwaited] of calls) {
    // So a message or a timer an earlier call left doesn't reach this one, and a key it put isn't in
    // the process dictionary.
    Scheduler.reset();

    console.log(
      RESULT_MARKER +
        resultJson(await callResult(moduleProxy, name, args, isAwaited)),
    );
  }

  // So a timer the last call left pending doesn't keep node running.
  Scheduler.reset();
}

// A result can hold a value JSON can't serialize, like a BigInt in a malformed term, so such a
// result crashes its call only, leaving the later calls running.
export function resultJson(result) {
  try {
    return JSON.stringify(result);
  } catch (error) {
    return JSON.stringify({
      crash: `unserializable result: ${crashText(error)}`,
    });
  }
}
