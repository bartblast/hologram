"use strict";

// Runs functions the bytecode compiler compiled and prints their results for
// Hologram.Test.BytecodeRunner. Mocha loads every file in this folder as a test file,
// so this one only exports functions.

import Bitstring from "../../../assets/js/bitstring.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

// The prefix of the output lines Hologram.Test.BytecodeRunner parses.
export const RESULT_MARKER = "BYTECODE_RUNNER_RESULT ";

function bytesToHex(bytes) {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join(
    "",
  );
}

// Turns a term into tagged JSON that keeps what the Serializer loses: improper list
// tails, -0.0 and leftover bits. Pids, ports, refs and funs come as their inspect text.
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

// Creates a module proxy for each [module, isOnBeam] imported module without a module global, so
// a call to a function the client lacks raises undef rather than ReferenceError. A proxy made for
// a module the BEAM lacks stays hidden from code:ensure_loaded/1, which gives nofile for it as on
// the BEAM. Then puts a stub throwing
// MissingFunction in place of each [module, function, arity] import the module global lacks.
// Checked with `in`, since reading a missing function from a module proxy raises
// UndefinedFunctionError. A stub is exported, so apply/3 reaches it too, but function_exported/3
// reports it as absent, as on a client without the function. Each [module, function, arity,
// isModuleAvailable] import the BEAM lacks too raises undef, as on the BEAM, also on a plain
// module object, and stays unexported.
export function installMissingImportStubs(
  modules,
  stubbedImports,
  absentImports = [],
) {
  // Function/arity keys by module, since a module or function name can hold a colon.
  const stubbedKeys = new Map();

  const modulesOnlyInProxies = new Set();

  for (const [module, isOnBeam] of modules) {
    const moduleJsName = Interpreter.moduleJsName(module);

    if (!isOnBeam && globalThis[moduleJsName] === undefined) {
      modulesOnlyInProxies.add(module);
    }

    Interpreter.maybeInitModuleProxy(module, moduleJsName, "erlang");
  }

  for (const [module, functionName, arity] of stubbedImports) {
    const key = `${functionName}/${arity}`;
    const moduleGlobal = globalThis[Interpreter.moduleJsName(module)];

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

  // A plain module object, unlike a module proxy, has no undef for a key it lacks.
  for (const [
    module,
    functionName,
    arity,
    isModuleAvailable,
  ] of absentImports) {
    const key = `${functionName}/${arity}`;
    const moduleGlobal = globalThis[Interpreter.moduleJsName(module)];

    if (!(key in moduleGlobal)) {
      moduleGlobal[key] = () =>
        Interpreter.raiseUndefinedFunctionError(
          Type.atom(module),
          functionName,
          arity,
          isModuleAvailable,
        );
    }
  }

  if (stubbedKeys.size > 0) {
    hideStubsFromFunctionExported(stubbedKeys);
  }

  if (modulesOnlyInProxies.size > 0) {
    hideProxiesFromEnsureLoaded(modulesOnlyInProxies);
  }
}

function hideProxiesFromEnsureLoaded(modules) {
  const code = globalThis[Interpreter.moduleJsName("code")];
  const ensureLoaded = code["ensure_loaded/1"];

  code["ensure_loaded/1"] = (module) => {
    if (Type.isAtom(module) && modules.has(Type.atomToString(module))) {
      return Type.tuple([Type.atom("error"), Type.atom("nofile")]);
    }

    return ensureLoaded(module);
  };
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

function callResult(moduleProxy, name, args) {
  try {
    return {ok: encodeTerm(moduleProxy[`${name}/${args.length}`](...args))};
  } catch (error) {
    return thrownResult(error);
  }
}

// Checking a thrown value's class can itself throw, like for a revoked proxy, so such a value
// crashes its call only, leaving the later calls running.
function thrownResult(error) {
  try {
    if (error instanceof HologramBoxedError) {
      return boxedErrorResult(error);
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
      },
    };
  } catch (encodeError) {
    return {crash: `unencodable boxed error: ${crashText(encodeError)}`};
  }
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

// Calls each [name, args] function of the module and prints one result line per call: a value,
// a raised boxed error, a missing function the call reached, or a crash for any other exception,
// which leaves the later calls running.
export function runCalls(module, calls) {
  const moduleJsName = Interpreter.moduleJsName(module);

  // A module with no functions but module_info/0,1 defines no module object, so one is made for
  // the calls to raise undef on.
  Interpreter.maybeInitModuleProxy(module, moduleJsName, "erlang");

  const moduleProxy = globalThis[moduleJsName];

  for (const [name, args] of calls) {
    console.log(
      RESULT_MARKER + resultJson(callResult(moduleProxy, name, args)),
    );
  }
}

// A result can hold a value JSON can't serialize, like a BigInt in a malformed term, so such a
// result crashes its call only, leaving the later calls running.
function resultJson(result) {
  try {
    return JSON.stringify(result);
  } catch (error) {
    return JSON.stringify({
      crash: `unserializable result: ${crashText(error)}`,
    });
  }
}
