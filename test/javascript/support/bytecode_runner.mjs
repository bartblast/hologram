"use strict";

// Runs functions the bytecode compiler compiled and prints their results for
// Hologram.Test.BytecodeRunner. Mocha loads every file in this folder as a test file,
// so this one only exports functions.

import Bitstring from "../../../assets/js/bitstring.mjs";
import CallStack from "../../../assets/js/erts/call_stack.mjs";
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

// Calls each [name, args] function of the module and prints one result line per call.
// A boxed error becomes an error result, with the error_info map of its top stacktrace frame
// (null when there is none); any other exception propagates and fails the run.
export function runCalls(module, calls) {
  const moduleProxy = globalThis[Interpreter.moduleJsName(module)];

  for (const [name, args] of calls) {
    let result;

    try {
      result = {ok: encodeTerm(moduleProxy[`${name}/${args.length}`](...args))};
    } catch (error) {
      if (!(error instanceof HologramBoxedError)) {
        throw error;
      }

      const topFrame = CallStack.unboxTopFrame(
        Interpreter.boxStacktrace(error),
      );

      const errorInfo = topFrame?.errorInfo ?? null;

      result = {
        error: {
          kind: encodeTerm(error.kind),
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          value: encodeTerm(error.value),
          errorInfo: errorInfo === null ? null : encodeTerm(errorInfo),
        },
      };
    }

    console.log(RESULT_MARKER + JSON.stringify(result));
  }
}
