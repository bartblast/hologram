"use strict";

import Bitstring from "../bitstring.mjs";
import Erlang_Erts_Internal from "../erlang/erts_internal.mjs";
import Erlang_Maps from "../erlang/maps.mjs";
import Erlang_Os from "../erlang/os.mjs";
import Erlang_Zlib from "../erlang/zlib.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

/*
MFAs for sorting:
[
  {:erlang, :*, 2},
  {:erlang, :+, 1},
  {:erlang, :+, 2},
  {:erlang, :++, 2},
  {:erlang, :-, 1},
  {:erlang, :-, 2},
  {:erlang, :--, 2},
  {:erlang, :/, 2},
  {:erlang, :"/=", 2},
  {:erlang, :<, 2},
  {:erlang, :"=/=", 2},
  {:erlang, :"=:=", 2},
  {:erlang, :"=<", 2},
  {:erlang, :==, 2},
  {:erlang, :>, 2},
  {:erlang, :>=, 2}
]
|> Enum.sort()
*/

const Erlang = {
  // Returns the term in the external term format, with the version byte, as a Uint8Array.
  // Start _encode_external_term/2
  "_encode_external_term/2": (
    term,
    {minorVersion = 2, deterministic = false, local = false},
  ) => {
    const VERSION_MAGIC = 131;

    const RECORD_EXT = 67;
    const NEW_FLOAT_EXT = 70;
    const BIT_BINARY_EXT = 77;
    const NEW_PID_EXT = 88;
    const NEWER_REFERENCE_EXT = 90;
    const SMALL_INTEGER_EXT = 97;
    const INTEGER_EXT = 98;
    const FLOAT_EXT = 99;
    const ATOM_EXT = 100;
    const SMALL_TUPLE_EXT = 104;
    const LARGE_TUPLE_EXT = 105;
    const NIL_EXT = 106;
    const STRING_EXT = 107;
    const LIST_EXT = 108;
    const BINARY_EXT = 109;
    const SMALL_BIG_EXT = 110;
    const LARGE_BIG_EXT = 111;
    const NEW_FUN_EXT = 112;
    const EXPORT_EXT = 113;
    const MAP_EXT = 116;
    const ATOM_UTF8_EXT = 118;
    const SMALL_ATOM_UTF8_EXT = 119;
    const V4_PORT_EXT = 120;
    const LOCAL_EXT = 121;

    const FLOAT_TEXT_SIZE = 31;
    const MAX_STRING_LENGTH = 65535;

    // Atoms tend to repeat, like the keys of maps in a list, and encoding a name is slow.
    const atomNames = new Map();

    // Follows the last env term of a local fun, where the fun's size becomes known.
    const FUN_END = Symbol("fun end");

    // Where to write the sizes of the local funs being written, the innermost one last.
    const funSizeOffsets = [];

    let buffer = new Uint8Array(256);
    let dataView = new DataView(buffer.buffer);
    let size = 0;

    // Makes room for the given number of bytes after the ones already written.
    const reserve = (byteCount) => {
      if (size + byteCount <= buffer.length) return;

      const largerBuffer = new Uint8Array(
        Math.max(size + byteCount, 2 * buffer.length),
      );

      largerBuffer.set(buffer);

      buffer = largerBuffer;
      dataView = new DataView(buffer.buffer);
    };

    const writeUint8 = (value) => {
      reserve(1);
      buffer[size++] = value;
    };

    const writeUint16 = (value) => {
      reserve(2);
      dataView.setUint16(size, value);
      size += 2;
    };

    const writeUint32 = (value) => {
      reserve(4);
      dataView.setUint32(size, value);
      size += 4;
    };

    const writeUint64 = (value) => {
      reserve(8);
      dataView.setBigUint64(size, BigInt(value));
      size += 8;
    };

    const writeBytes = (bytes) => {
      reserve(bytes.length);
      buffer.set(bytes, size);
      size += bytes.length;
    };

    const isByte = (item) => Type.isInteger(item) && item >= 0 && item <= 255;

    // Faster than items.every(isByte).
    const areBytes = (items) => {
      for (let i = 0; i < items.length; i++) {
        if (!isByte(items[i])) return false;
      }

      return true;
    };

    const encodeInteger = (integer) => {
      if (isByte(integer)) {
        writeUint8(SMALL_INTEGER_EXT);
        writeUint8(Type.integerToNumber(integer));
      } else if (integer >= -0x80000000 && integer <= 0x7fffffff) {
        writeUint8(INTEGER_EXT);
        writeUint32(Type.integerToNumber(integer));
      } else {
        encodeBigInteger(Type.integerToBigInt(integer));
      }
    };

    // The digits are the lowercase ones BigInt.prototype.toString gives.
    const hexDigitValue = (digits, index) => {
      const code = digits.charCodeAt(index);
      return code < 58 ? code - 48 : code - 87;
    };

    const encodeBigInteger = (value) => {
      const isNegative = value < 0n;

      // Read from hex digits, since shifting a BigInt byte by byte copies it each time.
      const digits = (isNegative ? -value : value).toString(16);
      const byteCount = Math.ceil(digits.length / 2);

      if (byteCount <= 255) {
        writeUint8(SMALL_BIG_EXT);
        writeUint8(byteCount);
      } else {
        writeUint8(LARGE_BIG_EXT);
        writeUint32(byteCount);
      }

      writeUint8(isNegative ? 1 : 0);
      reserve(byteCount);

      // The lowest byte goes first. The highest one has a single digit when the count is odd.
      for (let i = digits.length - 1; i >= 0; i -= 2) {
        const highDigit = i > 0 ? hexDigitValue(digits, i - 1) : 0;
        buffer[size++] = (highDigit << 4) | hexDigitValue(digits, i);
      }
    };

    // Writes the float as text padded with zero bytes, the way the BEAM did before minor version 1.
    const encodeFloatAsText = (float) => {
      const text = Erlang["float_to_binary/2"](float, Type.list());
      const bytes = new Uint8Array(FLOAT_TEXT_SIZE);
      bytes.set(Bitstring.toBytes(text));

      writeUint8(FLOAT_EXT);
      writeBytes(bytes);
    };

    const encodeFloat = (float) => {
      if (minorVersion === 0) {
        encodeFloatAsText(float);
        return;
      }

      writeUint8(NEW_FLOAT_EXT);
      reserve(8);
      dataView.setFloat64(size, Type.floatToNumber(float));
      size += 8;
    };

    const encodeAtomName = (name) => {
      // Before minor version 2, names that fit Latin-1 are written in it.
      if (minorVersion < 2) {
        const codeUnits = Array.from({length: name.length}, (_, i) =>
          name.charCodeAt(i),
        );

        if (codeUnits.every((codeUnit) => codeUnit <= 255)) {
          return {nameBytes: Uint8Array.from(codeUnits), isLatin1: true};
        }
      }

      return {nameBytes: ERTS.utf8Encoder.encode(name), isLatin1: false};
    };

    const encodeAtom = (atom) => {
      let encodedName = atomNames.get(atom);

      if (encodedName === undefined) {
        encodedName = encodeAtomName(Type.atomToString(atom));
        atomNames.set(atom, encodedName);
      }

      const {nameBytes, isLatin1} = encodedName;

      if (isLatin1) {
        writeUint8(ATOM_EXT);
        writeUint16(nameBytes.length);
      } else if (nameBytes.length <= 255) {
        writeUint8(SMALL_ATOM_UTF8_EXT);
        writeUint8(nameBytes.length);
      } else {
        writeUint8(ATOM_UTF8_EXT);
        writeUint16(nameBytes.length);
      }

      writeBytes(nameBytes);
    };

    const encodeBitstring = (bitstring) => {
      const bytes = Bitstring.toBytes(bitstring);
      const leftoverBitCount = Bitstring.leftoverBitCount(bitstring);

      writeUint8(leftoverBitCount === 0 ? BINARY_EXT : BIT_BINARY_EXT);
      writeUint32(bytes.length);

      if (leftoverBitCount !== 0) {
        writeUint8(leftoverBitCount);
      }

      writeBytes(bytes);
    };

    const encodeNode = (node, creation) => {
      // The local form leaves out the name of the browser's own node.
      if (local && node === ERTS.nodeTable.CLIENT_NODE && creation === 0) {
        writeUint8(NIL_EXT);
      } else {
        encodeAtom(Type.atom(node));
      }
    };

    const encodePid = (pid) => {
      const [id, serial, creation] = pid.segments;

      writeUint8(NEW_PID_EXT);
      encodeNode(pid.node, creation);
      writeUint32(id);
      writeUint32(serial);
      writeUint32(creation);
    };

    const encodePort = (port) => {
      const [id, creation] = port.segments;

      writeUint8(V4_PORT_EXT);
      encodeNode(port.node, creation);
      writeUint64(id);
      writeUint32(creation);
    };

    const encodeReference = (reference) => {
      writeUint8(NEWER_REFERENCE_EXT);
      writeUint16(reference.idWords.length);
      encodeNode(reference.node, reference.creation);
      writeUint32(reference.creation);
      reference.idWords.forEach(writeUint32);
    };

    const encodeCapture = (fun) => {
      // Erlang modules are prefixed with ":" (e.g. ":erlang"), Elixir modules are not.
      const module = fun.capturedModule.startsWith(":")
        ? Type.atom(fun.capturedModule.slice(1))
        : Type.alias(fun.capturedModule);

      writeUint8(EXPORT_EXT);
      encodeAtom(module);
      encodeAtom(Type.atom(fun.capturedFunction));
      encodeInteger(Type.integer(fun.arity));
    };

    // The functions below write the start of a term that holds other terms and return those terms,
    // in the order they follow it, or null when nothing follows.

    const startList = (list) => {
      const items = Type.listToArray(list);
      const isProper = Type.isProperList(list);

      if (isProper && items.length <= MAX_STRING_LENGTH && areBytes(items)) {
        writeUint8(STRING_EXT);
        writeUint16(items.length);
        reserve(items.length);

        // Faster than buffer.set() with a plain array.
        for (let i = 0; i < items.length; i++) {
          buffer[size++] = Type.integerToNumber(items[i]);
        }

        return null;
      }

      writeUint8(LIST_EXT);
      writeUint32(isProper ? items.length : items.length - 1);

      // An improper list's tail is already the last item.
      if (isProper) {
        items.push(Type.list());
      }

      return items;
    };

    const startTuple = (tuple) => {
      const elements = Type.tupleToArray(tuple);

      if (elements.length <= 255) {
        writeUint8(SMALL_TUPLE_EXT);
        writeUint8(elements.length);
      } else {
        writeUint8(LARGE_TUPLE_EXT);
        writeUint32(elements.length);
      }

      return elements;
    };

    const startMap = (map) => {
      writeUint8(MAP_EXT);
      writeUint32(Type.mapSize(map));

      if (deterministic) {
        return Type.mapEntries(map)
          .sort(([key1], [key2]) => Interpreter.compareTermsExactly(key1, key2))
          .flat();
      }

      const keys = Type.mapKeys(map);
      const values = Type.mapValues(map);
      const keysAndValues = [];

      for (let i = 0; i < keys.length; i++) {
        keysAndValues.push(keys[i], values[i]);
      }

      return keysAndValues;
    };

    const startLocalFun = (fun) => {
      const {module, index, newUniq, oldUniq, env} =
        Erlang["_fun_identity/1"](fun);

      writeUint8(NEW_FUN_EXT);
      funSizeOffsets.push(size);
      writeUint32(0);

      writeUint8(fun.arity);
      writeBytes(newUniq);
      writeUint32(index);
      writeUint32(env.length);
      encodeAtom(module);

      // The BEAM reads both only as 32-bit integers, and an interpreted fun's can be larger.
      encodeInteger(Type.integer(index | 0));
      encodeInteger(Type.integer(oldUniq | 0));

      encodePid(ERTS.INIT_PID);

      return [...env, FUN_END];
    };

    const endLocalFun = () => {
      const sizeOffset = funSizeOffsets.pop();

      // The size counts its own 4 bytes too.
      dataView.setUint32(sizeOffset, size - sizeOffset);
    };

    const startNativeRecord = (record) => {
      const fieldNames = Type.nativeRecordFieldNames(record);

      writeUint8(RECORD_EXT);
      writeUint32(fieldNames.length);
      writeUint8(Type.nativeRecordIsExported(record) ? 1 : 0);
      encodeAtom(Type.nativeRecordModule(record));
      encodeAtom(Type.nativeRecordName(record));
      fieldNames.forEach(encodeAtom);

      return Type.nativeRecordValues(record);
    };

    // Writes the term, or only its start when it holds other terms, which are then returned.
    // Returns null when the term is complete.
    const encodeTerm = (term) => {
      switch (Type.typeOf(term)) {
        case "anonymous_function":
          if (term.capturedModule !== null) {
            encodeCapture(term);
            return null;
          }

          return startLocalFun(term);

        case "atom":
          encodeAtom(term);
          return null;

        case "bitstring":
          encodeBitstring(term);
          return null;

        case "float":
          encodeFloat(term);
          return null;

        case "integer":
          encodeInteger(term);
          return null;

        case "list":
          if (Type.isEmptyList(term)) {
            writeUint8(NIL_EXT);
            return null;
          }

          return startList(term);

        case "map":
          return startMap(term);

        case "native_record":
          return startNativeRecord(term);

        case "pid":
          encodePid(term);
          return null;

        case "port":
          encodePort(term);
          return null;

        case "reference":
          encodeReference(term);
          return null;

        case "tuple":
          return startTuple(term);

        // A query is a plain object on the client, not a term.
        default:
          throw new HologramInterpreterError(
            `encoding ${Interpreter.inspect(term)} in the external term format is not yet implemented in Hologram`,
          );
      }
    };

    writeUint8(VERSION_MAGIC);

    if (local) {
      writeUint8(LOCAL_EXT);

      // The hash of the bytes that follow, known only at the end.
      writeUint32(0);
    }

    const termOffset = size;

    // The terms being written and the index of the next one. The stack holds the same for each
    // term around them. The BEAM has no nesting limit, so this can't be recursion.
    const stack = [];
    let terms = [term];
    let index = 0;

    while (true) {
      if (index < terms.length) {
        const nextTerm = terms[index++];

        if (nextTerm === FUN_END) {
          endLocalFun();
          continue;
        }

        const innerTerms = encodeTerm(nextTerm);

        if (innerTerms !== null) {
          stack.push({terms, index});
          terms = innerTerms;
          index = 0;
        }
      } else if (stack.length > 0) {
        ({terms, index} = stack.pop());
      } else {
        break;
      }
    }

    const bytes = buffer.slice(0, size);

    if (local) {
      const hash = Erlang["_local_term_hash/1"](bytes.subarray(termOffset));
      new DataView(bytes.buffer).setUint32(termOffset - 4, hash);
    }

    return bytes;
  },
  // End _encode_external_term/2
  // Deps: [:erlang._fun_identity/1, :erlang._local_term_hash/1, :erlang.float_to_binary/2]

  // Returns what identifies a local fun besides its arity: the module as an atom term, index and
  // oldUniq as numbers, newUniq as the 16 bytes of a Uint8Array, and env as an array of terms.
  // The array may be the fun's own storage, so callers must not mutate it.
  // Start _fun_identity/1
  "_fun_identity/1": (fun) => {
    const isCompiled = fun.lambda !== null;

    // An interpreted fun has no index and uniq of its own, so both are derived from fun.uniq, a
    // unique integer for this fun (from ERTS.funSequence). In Erlang, index is a per-module index
    // into the fun table, and uniq is calculated from compiled code.
    // TODO: When hot code reloading is implemented, index should be a per-module index, and
    // uniq should be based on compiled code hash.
    const index = isCompiled ? fun.index : fun.uniq;
    const oldUniq = isCompiled ? fun.oldUniq : fun.uniq;

    // The BEAM's new_uniq is an MD5 of the module's code, which can't be matched here, so it's
    // derived from the fun's identity instead.
    const newUniq = new Uint8Array(16);
    const dataView = new DataView(newUniq.buffer);

    if (isCompiled) {
      dataView.setBigInt64(0, BigInt(index));
    }

    dataView.setBigInt64(8, BigInt(oldUniq));

    let env = fun.env;

    if (!isCompiled) {
      // A fun made in the same expression as a match, like {x = 1, fn -> 2 end}, also holds the
      // runtime's own record of the variables matched so far, which isn't a term.
      const {__matched__: _matched, ...vars} = fun.context.vars;
      env = Object.values(vars);
    }

    return {
      // A fun defined outside of any module has none.
      module: fun.context.module ?? Type.nil(),
      index,
      newUniq,
      oldUniq,
      env,
    };
  },
  // End _fun_identity/1
  // Deps: []

  // Start _is_valid_time_unit/1
  "_is_valid_time_unit/1": (unit) => {
    const validAtomUnits = [
      "nanosecond",
      "nano_seconds",
      "microsecond",
      "micro_seconds",
      "millisecond",
      "milli_seconds",
      "second",
      "seconds",
      "native",
      "perf_counter",
    ];

    return (
      (Type.isAtom(unit) && validAtomUnits.includes(Type.atomToString(unit))) ||
      (Type.isInteger(unit) && Type.integerToBigInt(unit) > 0n)
    );
  },
  // End _is_valid_time_unit/1
  // Deps: []

  // Returns the 32-bit hash, as a number, that the local external term format stores in front of
  // the given bytes of a term. It's seeded per page load, so the bytes another page or a BEAM node
  // made don't match it, as with another node on the BEAM.
  // Start _local_term_hash/1
  "_local_term_hash/1": (bytes) => {
    const seed = ERTS.localTermHashSeed;

    // 32-bit FNV-1a over the seed and the bytes.
    const addByte = (hash, byte) => Math.imul(hash ^ byte, 0x01000193);

    let hash = 0x811c9dc5;

    for (let shift = 24; shift >= 0; shift -= 8) {
      hash = addByte(hash, (seed >>> shift) & 0xff);
    }

    for (let i = 0; i < bytes.length; i++) {
      hash = addByte(hash, bytes[i]);
    }

    return hash >>> 0;
  },
  // End _local_term_hash/1
  // Deps: []

  // Mirrors the ERTS time_to_parts/2 shape check plus the IN_RANGE bounds
  // that univ_to_seconds, univ_to_local and local_to_univ apply. Returns
  // [year, month, day, hour, minute, second] as BigInts, or null when the
  // term is not a valid datetime with a year in minYear..2147483646.
  // Start _parse_datetime/2
  "_parse_datetime/2": (term, minYear) => {
    if (!Type.isTuple(term) || Type.tupleSize(term) !== 2) {
      return null;
    }

    const [date, time] = Type.tupleToArray(term);

    if (
      !Type.isTuple(date) ||
      Type.tupleSize(date) !== 3 ||
      !Type.isTuple(time) ||
      Type.tupleSize(time) !== 3
    ) {
      return null;
    }

    const elems = [...Type.tupleToArray(date), ...Type.tupleToArray(time)];

    if (!elems.every((elem) => Type.isInteger(elem))) {
      return null;
    }

    const [year, month, day, hour, minute, second] = elems.map((elem) =>
      Type.integerToBigInt(elem),
    );

    if (year < BigInt(minYear) || year > 2147483646n) {
      return null;
    }

    if (month < 1n || month > 12n) {
      return null;
    }

    const isLeap =
      (year % 4n === 0n && year % 100n !== 0n) || year % 400n === 0n;

    const daysInMonth = [
      31n,
      isLeap ? 29n : 28n,
      31n,
      30n,
      31n,
      30n,
      31n,
      31n,
      30n,
      31n,
      30n,
      31n,
    ];

    if (day < 1n || day > daysInMonth[Number(month) - 1]) {
      return null;
    }

    if (hour < 0n || hour > 23n || minute < 0n || minute > 59n) {
      return null;
    }

    if (second < 0n || second > 59n) {
      return null;
    }

    return [year, month, day, hour, minute, second];
  },
  // End _parse_datetime/2
  // Deps: []

  // Start */2
  "*/2": (left, right) => {
    if (Type.isInteger(left) && Type.isInteger(right)) {
      return Type.integerMultiply(left, right);
    }

    if (!Type.isNumber(left) || !Type.isNumber(right)) {
      Interpreter.raiseBifError("badarith", "erlang", "*", [left, right]);
    }

    // At least one of the numbers is a float, so the result is a float
    const [, leftValue, rightValue] = Type.maybeNormalizeNumberTerms(
      left,
      right,
    );

    const result =
      Type.floatToNumber(leftValue) * Type.floatToNumber(rightValue);

    // A non-finite operand always gives a non-finite result here.
    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "erlang", "*", [left, right]);
    }

    return Type.float(result);
  },
  // End */2
  // Deps: []

  // Start +/2
  "+/2": (left, right) => {
    if (Type.isInteger(left) && Type.isInteger(right)) {
      return Type.integerAdd(left, right);
    }

    if (!Type.isNumber(left) || !Type.isNumber(right)) {
      Interpreter.raiseBifError("badarith", "erlang", "+", [left, right]);
    }

    // At least one of the numbers is a float, so the result is a float
    const [, leftValue, rightValue] = Type.maybeNormalizeNumberTerms(
      left,
      right,
    );

    const result =
      Type.floatToNumber(leftValue) + Type.floatToNumber(rightValue);

    // A non-finite operand always gives a non-finite result here.
    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "erlang", "+", [left, right]);
    }

    return Type.float(result);
  },
  // End +/2
  // Deps: []

  // Start +/1
  "+/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarith", "erlang", "+", [number]);
    }

    return number;
  },
  // End +/1
  // Deps: []

  // Start ++/2
  "++/2": (left, right) => {
    if (!Type.isProperList(left)) {
      Interpreter.raiseBifError("badarg", "erlang", "++", [left, right]);
    }

    if (Type.isEmptyList(left)) {
      return right;
    }

    if (Type.isEmptyList(right)) {
      return left;
    }

    // Cons left's items onto right, so the result shares right as its tail, like the BEAM.
    const items = Type.listToArray(left);
    let result = right;

    for (let i = items.length - 1; i >= 0; --i) {
      result = Type.cons(items[i], result);
    }

    return result;
  },
  // End ++/2
  // Deps: []

  // Start -/1
  "-/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarith", "erlang", "-", [number]);
    }

    return Type.isFloat(number)
      ? Type.float(-Type.floatToNumber(number))
      : Type.integerNegate(number);
  },
  // End -/1
  // Deps: []

  // Start -/2
  "-/2": (left, right) => {
    if (Type.isInteger(left) && Type.isInteger(right)) {
      return Type.integerSubtract(left, right);
    }

    if (!Type.isNumber(left) || !Type.isNumber(right)) {
      Interpreter.raiseBifError("badarith", "erlang", "-", [left, right]);
    }

    // At least one of the numbers is a float, so the result is a float
    const [, leftValue, rightValue] = Type.maybeNormalizeNumberTerms(
      left,
      right,
    );

    const result =
      Type.floatToNumber(leftValue) - Type.floatToNumber(rightValue);

    // A non-finite operand always gives a non-finite result here.
    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "erlang", "-", [left, right]);
    }

    return Type.float(result);
  },
  // End -/2
  // Deps: []

  // Start --/2
  "--/2": (left, right) => {
    if (!Type.isProperList(left) || !Type.isProperList(right)) {
      Interpreter.raiseBifError("badarg", "erlang", "--", [left, right]);
    }

    // Like the BEAM (erl_bif_lists.c), a short list on either side is scanned linearly,
    // and two long lists turn the right one into a multiset. The BEAM's threshold is 16,
    // but measured in V8 the multiset already wins above 8 items.
    const threshold = 8;
    const leftLength = Type.listLength(left);
    const rightLength = Type.listLength(right);

    if (leftLength === 0 || rightLength === 0) {
      return left;
    }

    if (leftLength <= threshold) {
      // Each right item removes the first left item it matches that no earlier right item removed.
      const leftItems = Type.listToArray(left);
      const removed = new Array(leftLength).fill(false);
      let removedCount = 0;
      let lastRemovedIdx = -1;

      for (const item of Type.listItems(right)) {
        for (let i = 0; i < leftLength; ++i) {
          if (!removed[i] && Interpreter.isStrictlyEqual(leftItems[i], item)) {
            removed[i] = true;
            ++removedCount;
            if (i > lastRemovedIdx) lastRemovedIdx = i;
            break;
          }
        }

        if (removedCount === leftLength) return Type.list();
      }

      // The rest of left after the last removal is shared, not copied.
      let result = Type.listDrop(left, lastRemovedIdx + 1);

      for (let i = lastRemovedIdx; i >= 0; --i) {
        if (!removed[i]) result = Type.cons(leftItems[i], result);
      }

      return result;
    }

    // Dropping each left item that matches a still pending right item removes, for each
    // right item, its first occurrence in left, since =:= is an equivalence.
    const kept = [];
    let rest = left;

    if (rightLength <= threshold) {
      const pending = Type.listToArray(right);

      while (pending.length > 0 && !Type.isEmptyList(rest)) {
        const item = Type.listHead(rest);
        const idx = pending.findIndex((pendingItem) =>
          Interpreter.isStrictlyEqual(pendingItem, item),
        );

        if (idx === -1) {
          kept.push(item);
        } else {
          pending.splice(idx, 1);
        }

        rest = Type.listTail(rest);
      }
    } else {
      // The multiset maps a term's encoded map key to a bucket of [term, count] entries.
      // Strictly equal terms share a key, and a bucket is matched with =:=, so two
      // unequal terms sharing a key can't change the result.
      const pending = new Map();
      let pendingCount = rightLength;

      for (const item of Type.listItems(right)) {
        const key = Type.encodeMapKey(item);
        const bucket = pending.get(key);

        if (bucket === undefined) {
          pending.set(key, [[item, 1]]);
          continue;
        }

        let entry;

        for (const candidate of bucket) {
          if (Interpreter.isStrictlyEqual(candidate[0], item)) {
            entry = candidate;
            break;
          }
        }

        if (entry === undefined) {
          bucket.push([item, 1]);
        } else {
          ++entry[1];
        }
      }

      while (pendingCount > 0 && !Type.isEmptyList(rest)) {
        const item = Type.listHead(rest);
        const bucket = pending.get(Type.encodeMapKey(item));
        let entry;

        if (bucket !== undefined) {
          for (const candidate of bucket) {
            if (
              candidate[1] > 0 &&
              Interpreter.isStrictlyEqual(candidate[0], item)
            ) {
              entry = candidate;
              break;
            }
          }
        }

        if (entry === undefined) {
          kept.push(item);
        } else {
          --entry[1];
          --pendingCount;
        }

        rest = Type.listTail(rest);
      }
    }

    // Once nothing is pending, the rest of left is shared, not copied.
    let result = rest;

    for (let i = kept.length - 1; i >= 0; --i) {
      result = Type.cons(kept[i], result);
    }

    return result;
  },
  // End --/2
  // Deps: []

  // Start //2
  "//2": (left, right) => {
    if (
      !Type.isNumber(left) ||
      !Type.isNumber(right) ||
      (Type.isFloat(right)
        ? Type.floatToNumber(right) === 0
        : Type.integerToBigInt(right) === 0n)
    ) {
      Interpreter.raiseBifError("badarith", "erlang", "/", [left, right]);
    }

    const leftNum = Type.isFloat(left)
      ? Type.floatToNumber(left)
      : Type.integerToNumber(left);

    const rightNum = Type.isFloat(right)
      ? Type.floatToNumber(right)
      : Type.integerToNumber(right);

    const result = leftNum / rightNum;

    // The operands are checked too, since e.g. 1 / Infinity is 0.
    if (
      !Number.isFinite(leftNum) ||
      !Number.isFinite(rightNum) ||
      !Number.isFinite(result)
    ) {
      Interpreter.raiseBifError("badarith", "erlang", "/", [left, right]);
    }

    return Type.float(result);
  },
  // End //2
  // Deps: []

  // Start /=/2
  "/=/2": (left, right) => {
    return Type.boolean(!Interpreter.isEqual(left, right));
  },
  // End /=/2
  // Deps: []

  // Start </2
  "</2": (left, right) => {
    if (Type.isInteger(left) && Type.isInteger(right)) {
      return Type.boolean(Type.numberValue(left) < Type.numberValue(right));
    }

    return Type.boolean(Interpreter.compareTerms(left, right) === -1);
  },
  // End </2
  // Deps: []

  // Start =/=/2
  "=/=/2": (left, right) => {
    return Type.boolean(!Interpreter.isStrictlyEqual(left, right));
  },
  // End =/=/2
  // Deps: []

  // Start =:=/2
  "=:=/2": (left, right) => {
    return Type.boolean(Interpreter.isStrictlyEqual(left, right));
  },
  // End =:=/2
  // Deps: []

  // Start =</2
  "=</2": (left, right) => {
    if (Type.isInteger(left) && Type.isInteger(right)) {
      return Type.boolean(Type.numberValue(left) <= Type.numberValue(right));
    }

    return Type.boolean(Interpreter.compareTerms(left, right) <= 0);
  },
  // End =</2
  // Deps: []

  // Start ==/2
  "==/2": (left, right) => {
    return Type.boolean(Interpreter.isEqual(left, right));
  },
  // End ==/2
  // Deps: []

  // Start >/2
  ">/2": (left, right) => {
    if (Type.isInteger(left) && Type.isInteger(right)) {
      return Type.boolean(Type.numberValue(left) > Type.numberValue(right));
    }

    return Type.boolean(Interpreter.compareTerms(left, right) === 1);
  },
  // End >/2
  // Deps: []

  // Start >=/2
  ">=/2": (left, right) => {
    if (Type.isInteger(left) && Type.isInteger(right)) {
      return Type.boolean(Type.numberValue(left) >= Type.numberValue(right));
    }

    return Type.boolean(Interpreter.compareTerms(left, right) >= 0);
  },
  // End >=/2
  // Deps: []

  // Start abs/1
  "abs/1": (number) => {
    if (Type.isFloat(number)) {
      return Type.float(Math.abs(Type.floatToNumber(number)));
    } else if (Type.isInteger(number)) {
      return Type.integerAbs(number);
    }

    Interpreter.raiseBifError("badarg", "erlang", "abs", [number]);
  },
  // End abs/1
  // Deps: []

  // Start and/2
  "and/2": (left, right) => {
    if (!Type.isBoolean(left) || !Type.isBoolean(right)) {
      Interpreter.raiseBifError("badarg", "erlang", "and", [left, right]);
    }

    return Type.boolean(
      Type.atomToString(left) == "true" && Type.atomToString(right) == "true",
    );
  },
  // End and/2
  // Deps: []

  // Start append_element/2
  "append_element/2": (tuple, term) => {
    if (!Type.isTuple(tuple)) {
      Interpreter.raiseBifError("badarg", "erlang", "append_element", [
        tuple,
        term,
      ]);
    }

    return Type.tuple([...Type.tupleToArray(tuple), term]);
  },
  // End append_element/2
  // Deps: []

  // Start apply/2
  "apply/2": (fun, args) => {
    // The BEAM shows no frame of apply's own once it has called the fun, but
    // keeps the caller's when apply fails, even after a tail call, and with it
    // the frame the caller returns to, like a failed tail fun call.
    if (!Type.isAnonymousFunction(fun)) {
      ERTS.callStack.revealApplyCaller();
      ERTS.callStack.hideErlangFrame("apply");
      Interpreter.raiseFunCallError(fun, []);
    }

    if (!Type.isProperList(args)) {
      ERTS.callStack.revealApplyCaller();
      Interpreter.raiseBifError("badarg", "erlang", "apply", [fun, args]);
    }

    const argsArray = Type.listToArray(args);

    if (argsArray.length !== fun.arity) {
      ERTS.callStack.revealApplyCaller();
      ERTS.callStack.hideErlangFrame("apply");
      Interpreter.raiseFunCallError(fun, argsArray);
    }

    ERTS.callStack.hideErlangFrame("apply");

    return Interpreter.callAnonymousFunctionSync(fun, argsArray);
  },
  // End apply/2
  // Deps: []

  // Start async apply/2
  "apply@async/2": async (fun, args) => {
    if (!Type.isAnonymousFunction(fun)) {
      ERTS.callStack.revealApplyCaller();
      ERTS.callStack.hideErlangFrame("apply");
      Interpreter.raiseFunCallError(fun, []);
    }

    if (!Type.isProperList(args)) {
      ERTS.callStack.revealApplyCaller();
      Interpreter.raiseBifError("badarg", "erlang", "apply", [fun, args]);
    }

    const argsArray = Type.listToArray(args);

    if (argsArray.length !== fun.arity) {
      ERTS.callStack.revealApplyCaller();
      ERTS.callStack.hideErlangFrame("apply");
      Interpreter.raiseFunCallError(fun, argsArray);
    }

    ERTS.callStack.hideErlangFrame("apply");

    return await Interpreter.asyncCallAnonymousFunction(fun, argsArray);
  },
  // End async apply/2

  // :erlang.apply/3 calls are encoded as Interpreter.callNamedFuntion() calls.
  // See: https://github.com/bartblast/hologram/blob/4e832c722af7b0c1a0cca1c8c08287b999ecae78/lib/hologram/compiler/encoder.ex#L559
  // Start apply/3
  "apply/3": (module, fun, args) => {
    // The BEAM shows no frame of apply's own once it has called the function,
    // but keeps the caller's when apply fails, even after a tail call.
    if (!Type.isAtom(module) || !Type.isAtom(fun) || !Type.isProperList(args)) {
      ERTS.callStack.revealApplyCaller();

      Interpreter.raiseBifError("badarg", "erlang", "apply", [
        module,
        fun,
        args,
      ]);
    }

    // The BEAM also keeps the caller when apply/3 calls exit/1, throw/1 or
    // error/1,2,3 (apply/2 calling them as funs doesn't).
    if (Type.atomToString(module) === "erlang") {
      const name = Type.atomToString(fun);
      const arity = Type.listLength(args);

      if (
        ((name === "exit" || name === "throw") && arity === 1) ||
        (name === "error" && arity >= 1 && arity <= 3)
      ) {
        ERTS.callStack.revealApplyCaller();
      }
    }

    ERTS.callStack.hideErlangFrame("apply");

    const context = Interpreter.buildContext({module: Type.nil()});

    return Interpreter.callNamedFunction(module, fun, args, context);
  },
  // End apply/3
  // Deps: []

  // Start atom_to_binary/1
  "atom_to_binary/1": (atom) => {
    try {
      return Erlang["atom_to_binary/2"](atom, Type.atom("utf8"));
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "erlang", "atom_to_binary", [atom]);
      }

      throw error;
    }
  },
  // End atom_to_binary/1
  // Deps: [:erlang.atom_to_binary/2]

  // Start atom_to_binary/2
  "atom_to_binary/2": (atom, encoding) => {
    if (!Type.isAtom(atom)) {
      Interpreter.raiseBifError("badarg", "erlang", "atom_to_binary", [
        atom,
        encoding,
      ]);
    }

    // TODO: implement encoding argument validation

    // TODO: implement other encodings for encoding param
    if (!Interpreter.isStrictlyEqual(encoding, Type.atom("utf8"))) {
      throw new HologramInterpreterError(
        "encodings other than utf8 are not yet implemented in Hologram",
      );
    }

    return Type.bitstring(Type.atomToString(atom));
  },
  // End atom_to_binary/2
  // Deps: []

  // Start atom_to_list/1
  "atom_to_list/1": (atom) => {
    if (!Type.isAtom(atom)) {
      Interpreter.raiseBifError("badarg", "erlang", "atom_to_list", [atom]);
    }

    return Bitstring.toCodepoints(Type.bitstring(Type.atomToString(atom)));
  },
  // End atom_to_list/1
  // Deps: []

  // Start band/2
  "band/2": (integer1, integer2) => {
    if (!Type.isInteger(integer1) || !Type.isInteger(integer2)) {
      Interpreter.raiseBifError("badarith", "erlang", "band", [
        integer1,
        integer2,
      ]);
    }

    return Type.integerBand(integer1, integer2);
  },
  // End band/2
  // Deps: []

  // Start binary_part/3
  "binary_part/3": (subject, start, length) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "binary_part", [
        subject,
        start,
        length,
      ]);
    };

    if (!Type.isBinary(subject)) {
      raiseBadarg();
    }

    if (!Type.isInteger(start)) {
      raiseBadarg();
    }

    if (!Type.isInteger(length)) {
      raiseBadarg();
    }

    const totalBytes = Bitstring.calculateBitCount(subject) / 8;
    const startValue = Type.integerToBigInt(start);
    const lengthValue = Type.integerToBigInt(length);

    if (startValue < 0n || startValue > totalBytes) {
      raiseBadarg();
    }

    const isReverse = lengthValue < 0n;

    const outOfRangeForward =
      !isReverse && startValue + lengthValue > totalBytes;

    const outOfRangeReverse = isReverse && startValue + lengthValue < 0n;

    if (outOfRangeForward || outOfRangeReverse) {
      raiseBadarg();
    }

    const actualStart = isReverse ? startValue + lengthValue : startValue;
    const actualLength = isReverse ? -lengthValue : lengthValue;

    return Bitstring.takeChunk(
      subject,
      Number(actualStart) * 8,
      Number(actualLength) * 8,
    );
  },
  // End binary_part/3
  // Deps: []

  // Start binary_to_atom/1
  "binary_to_atom/1": (binary) => {
    try {
      return Erlang["binary_to_atom/2"](binary, Type.atom("utf8"));
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "erlang", "binary_to_atom", [
          binary,
        ]);
      }

      throw error;
    }
  },
  // End binary_to_atom/1
  // Deps: [:erlang.binary_to_atom/2]

  // Start binary_to_atom/2
  "binary_to_atom/2": (binary, encoding) => {
    if (!Type.isBinary(binary)) {
      Interpreter.raiseBifError("badarg", "erlang", "binary_to_atom", [
        binary,
        encoding,
      ]);
    }

    // TODO: implement encoding argument validation

    // TODO: implement other encodings for encoding param
    if (!Interpreter.isStrictlyEqual(encoding, Type.atom("utf8"))) {
      throw new HologramInterpreterError(
        "encodings other than utf8 are not yet implemented in Hologram",
      );
    }

    return Type.atom(Bitstring.toText(binary));
  },
  // End binary_to_atom/2
  // Deps: []

  // Note: due to practical reasons the behaviour of the client version is inconsistent with the server version.
  // The client version works exactly the same as binary_to_atom/1.
  // Start binary_to_existing_atom/1
  "binary_to_existing_atom/1": (binary) => {
    try {
      return Erlang["binary_to_atom/1"](binary);
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError(
          "badarg",
          "erlang",
          "binary_to_existing_atom",
          [binary],
        );
      }

      throw error;
    }
  },
  // End binary_to_existing_atom/1
  // Deps: [:erlang.binary_to_atom/1]

  // Note: due to practical reasons the behaviour of the client version is inconsistent with the server version.
  // The client version works exactly the same as binary_to_atom/2.
  // Start binary_to_existing_atom/2
  "binary_to_existing_atom/2": (binary, encoding) => {
    try {
      return Erlang["binary_to_atom/2"](binary, encoding);
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError(
          "badarg",
          "erlang",
          "binary_to_existing_atom",
          [binary, encoding],
        );
      }

      throw error;
    }
  },
  // End binary_to_existing_atom/2
  // Deps: [:erlang.binary_to_atom/2]

  // Start binary_to_float/1
  "binary_to_float/1": (binary) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "binary_to_float", [
        binary,
      ]);
    };

    if (!Type.isBinary(binary)) {
      raiseBadarg();
    }

    const text = Bitstring.toText(binary);

    const floatRegex = /^[+-]?\d+\.\d+([eE][+-]?\d+)?$/;

    if (!floatRegex.test(text)) {
      raiseBadarg();
    }

    const value = Number(text);

    if (!Number.isFinite(value)) {
      raiseBadarg();
    }

    return Type.float(value);
  },
  // End binary_to_float/1
  // Deps: []

  // Start binary_to_integer/1
  "binary_to_integer/1": (binary) => {
    try {
      return Erlang["binary_to_integer/2"](binary, Type.integer(10));
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "erlang", "binary_to_integer", [
          binary,
        ]);
      }

      throw error;
    }
  },
  // End binary_to_integer/1
  // Deps: [:erlang.binary_to_integer/2]

  // Start binary_to_integer/2
  "binary_to_integer/2": (binary, base) => {
    const result = Erlang_Erts_Internal["binary_to_integer/2"](binary, base);

    if (Type.isAtom(result)) {
      Interpreter.raiseBifError("badarg", "erlang", "binary_to_integer", [
        binary,
        base,
      ]);
    }

    return result;
  },
  // End binary_to_integer/2
  // Deps: [:erts_internal.binary_to_integer/2]

  // Start binary_to_list/1
  "binary_to_list/1": (binary) => {
    if (!Type.isBinary(binary)) {
      Interpreter.raiseBifError("badarg", "erlang", "binary_to_list", [binary]);
    }

    return Type.list(
      Array.from(Bitstring.toBytes(binary)).map((b) => Type.integer(b)),
    );
  },
  // End binary_to_list/1
  // Deps: []

  // Start binary_to_term/1
  "binary_to_term/1": (binary) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "binary_to_term", [binary]);
    };

    if (!Type.isBinary(binary)) {
      raiseBadarg();
    }

    // ETF version byte (precedes every top-level term).
    const VERSION_MAGIC = 131;

    // ETF tag constants
    const RECORD_EXT = 67;
    const NEW_FLOAT_EXT = 70;
    const BIT_BINARY_EXT = 77;
    const COMPRESSED = 80;
    const NEW_PID_EXT = 88;
    const NEW_PORT_EXT = 89;
    const NEWER_REFERENCE_EXT = 90;
    const SMALL_INTEGER_EXT = 97;
    const INTEGER_EXT = 98;
    const FLOAT_EXT = 99;
    const ATOM_EXT = 100;
    const REFERENCE_EXT = 101;
    const PORT_EXT = 102;
    const PID_EXT = 103;
    const SMALL_TUPLE_EXT = 104;
    const LARGE_TUPLE_EXT = 105;
    const NIL_EXT = 106;
    const STRING_EXT = 107;
    const LIST_EXT = 108;
    const BINARY_EXT = 109;
    const SMALL_BIG_EXT = 110;
    const LARGE_BIG_EXT = 111;
    const EXPORT_EXT = 113;
    const NEW_REFERENCE_EXT = 114;
    const SMALL_ATOM_EXT = 115;
    const MAP_EXT = 116;
    const ATOM_UTF8_EXT = 118;
    const SMALL_ATOM_UTF8_EXT = 119;
    const V4_PORT_EXT = 120;
    const LOCAL_EXT = 121;

    const raiseInvalid = raiseBadarg;

    // Where the hash of the local form being decoded is, or null outside one.
    let localHashOffset = null;

    // Recursive dispatcher. The COMPRESSED tag is intentionally NOT
    // handled here - OTP only allows it at the top level (immediately after
    // the version byte), so a nested tag 80 falls to the default case and
    // raises.
    //
    // TODO: NEW_FUN_EXT (tag 112, anonymous fun encoding) is not implemented
    // and currently falls to the default case, raising. OTP accepts it; we
    // diverge. Filling the gap requires a JS shape for "remote anon fun
    // reference" plus a decision on how Hologram represents funs encoded by
    // a foreign BEAM (the decoded fun cannot actually be invoked without
    // the matching module + Uniq). FUN_EXT (tag 117) is intentionally
    // rejected forever - OTP itself stopped decoding it in OTP 23.
    const decodeTerm = (dataView, bytes, offset) => {
      if (offset >= bytes.length) raiseInvalid();

      const tag = dataView.getUint8(offset);

      switch (tag) {
        case SMALL_INTEGER_EXT:
          return decodeSmallInteger(dataView, offset + 1);

        case INTEGER_EXT:
          return decodeInteger(dataView, offset + 1);

        case SMALL_BIG_EXT:
          return decodeSmallBig(dataView, bytes, offset + 1);

        case LARGE_BIG_EXT:
          return decodeLargeBig(dataView, bytes, offset + 1);

        case ATOM_EXT:
          return decodeAtom(dataView, bytes, offset + 1, false);

        case SMALL_ATOM_EXT:
          return decodeSmallAtom(dataView, bytes, offset + 1, false);

        case ATOM_UTF8_EXT:
          return decodeAtom(dataView, bytes, offset + 1, true);

        case SMALL_ATOM_UTF8_EXT:
          return decodeSmallAtom(dataView, bytes, offset + 1, true);

        case BINARY_EXT:
          return decodeBinary(dataView, bytes, offset + 1);

        case SMALL_TUPLE_EXT:
          return decodeSmallTuple(dataView, bytes, offset + 1);

        case LARGE_TUPLE_EXT:
          return decodeLargeTuple(dataView, bytes, offset + 1);

        case NIL_EXT:
          return {term: Type.list(), newOffset: offset + 1};

        case STRING_EXT:
          return decodeString(dataView, bytes, offset + 1);

        case LIST_EXT:
          return decodeList(dataView, bytes, offset + 1);

        case MAP_EXT:
          return decodeMap(dataView, bytes, offset + 1);

        case NEW_FLOAT_EXT:
          return decodeNewFloat(dataView, offset + 1);

        case FLOAT_EXT:
          return decodeFloatExt(dataView, bytes, offset + 1);

        case BIT_BINARY_EXT:
          return decodeBitBinary(dataView, bytes, offset + 1);

        case REFERENCE_EXT:
          return decodeReference(dataView, bytes, offset + 1);

        case NEW_REFERENCE_EXT:
          return decodeNewReference(dataView, bytes, offset + 1);

        case NEWER_REFERENCE_EXT:
          return decodeNewerReference(dataView, bytes, offset + 1);

        case PID_EXT:
          return decodePid(dataView, bytes, offset + 1);

        case NEW_PID_EXT:
          return decodeNewPid(dataView, bytes, offset + 1);

        case PORT_EXT:
          return decodePort(dataView, bytes, offset + 1);

        case NEW_PORT_EXT:
          return decodeNewPort(dataView, bytes, offset + 1);

        case V4_PORT_EXT:
          return decodeV4Port(dataView, bytes, offset + 1);

        case EXPORT_EXT:
          return decodeExport(dataView, bytes, offset + 1);

        case RECORD_EXT:
          return decodeNativeRecord(dataView, bytes, offset + 1);

        case LOCAL_EXT:
          return decodeLocal(dataView, bytes, offset + 1);

        default:
          raiseInvalid();
      }
    };

    const decodeSmallInteger = (dataView, offset) => {
      const value = dataView.getUint8(offset);

      return {
        term: Type.integer(value),
        newOffset: offset + 1,
      };
    };

    const decodeInteger = (dataView, offset) => {
      const value = dataView.getInt32(offset);

      return {
        term: Type.integer(value),
        newOffset: offset + 4,
      };
    };

    // OTP treats any non-zero Sign byte as negative (not just 1) - so e.g.
    // sign=2, sign=255 all decode to a negative value. The spec says only 0
    // and 1 are emitted, but the decoder is lenient.
    const decodeSmallBig = (dataView, bytes, offset) => {
      const n = dataView.getUint8(offset);
      const sign = dataView.getUint8(offset + 1);

      if (offset + 2 + n > bytes.length) raiseInvalid();

      // Wire format is little-endian; walk high-to-low so each iteration is
      // a single (value << 8n) | byte instead of allocating BigInt(i * 8).
      let value = 0n;
      for (let i = n - 1; i >= 0; i--) {
        value = (value << 8n) | BigInt(bytes[offset + 2 + i]);
      }

      if (sign !== 0) {
        value = -value;
      }

      return {
        term: Type.integer(value),
        newOffset: offset + 2 + n,
      };
    };

    const decodeLargeBig = (dataView, bytes, offset) => {
      const n = dataView.getUint32(offset);
      const sign = dataView.getUint8(offset + 4);

      if (offset + 5 + n > bytes.length) raiseInvalid();

      let value = 0n;
      for (let i = n - 1; i >= 0; i--) {
        value = (value << 8n) | BigInt(bytes[offset + 5 + i]);
      }

      if (sign !== 0) {
        value = -value;
      }

      return {
        term: Type.integer(value),
        newOffset: offset + 5 + n,
      };
    };

    // Decodes atom name bytes. Latin-1 (the deprecated ATOM_EXT/SMALL_ATOM_EXT
    // encoding) maps each byte 0-255 to the same Unicode code point, which is
    // why we use String.fromCharCode in a loop rather than TextDecoder("latin1"):
    // per the WHATWG Encoding Standard, "latin1" is a label for windows-1252,
    // and would mis-decode 0x80-0x9F (e.g. 0x80 -> U+20AC). The loop also
    // avoids String.fromCharCode(...atomBytes), whose argument count is engine-
    // limited (~65k); Erlang atoms are capped at 255 bytes today, but ATOM_EXT's
    // wire-format length field is uint16, so we stay defensive.
    // For UTF-8, invalid bytes throw TypeError from TextDecoder({fatal:true});
    // we convert that to ArgumentError here so the outer wrapper does not have
    // to catch TypeError generically.
    const decodeAtomBytes = (atomBytes, isUtf8) => {
      if (!isUtf8) {
        let result = "";
        for (let i = 0; i < atomBytes.length; i++) {
          result += String.fromCharCode(atomBytes[i]);
        }
        return result;
      }
      try {
        return ERTS.utf8Decoder.decode(atomBytes);
      } catch {
        raiseInvalid();
      }
    };

    const decodeAtom = (dataView, bytes, offset, isUtf8) => {
      const length = dataView.getUint16(offset);

      // OTP caps atom names at 255 characters. For Latin-1 (ATOM_EXT) one
      // byte == one char, so we can early-reject without slicing. The
      // SMALL_* variants use a uint8 length field and are naturally bounded.
      if (!isUtf8 && length > 255) raiseInvalid();

      if (offset + 2 + length > bytes.length) raiseInvalid();

      const atomBytes = bytes.slice(offset + 2, offset + 2 + length);
      const atomString = decodeAtomBytes(atomBytes, isUtf8);

      // For UTF-8 (ATOM_UTF8_EXT) the byte length can be up to 1020 (255 * 4),
      // but the code-point count must be <= 255. for...of iterates by code
      // points (not UTF-16 units), so emoji etc. count as one. Short-circuit
      // at 256 to avoid walking the whole string when we already know it
      // overflows the cap.
      if (isUtf8) {
        let codepoints = 0;
        for (const _ of atomString) {
          if (++codepoints > 255) raiseInvalid();
        }
      }

      return {
        term: Type.atom(atomString),
        newOffset: offset + 2 + length,
      };
    };

    const decodeSmallAtom = (dataView, bytes, offset, isUtf8) => {
      const length = dataView.getUint8(offset);
      if (offset + 1 + length > bytes.length) raiseInvalid();

      const atomBytes = bytes.slice(offset + 1, offset + 1 + length);
      const atomString = decodeAtomBytes(atomBytes, isUtf8);

      return {
        term: Type.atom(atomString),
        newOffset: offset + 1 + length,
      };
    };

    const decodeBinary = (dataView, bytes, offset) => {
      const length = dataView.getUint32(offset);

      if (offset + 4 + length > bytes.length) raiseInvalid();

      // Uint8Array.slice already returns a fresh Uint8Array, so passing it
      // straight into Bitstring.fromBytes avoids the extra copy that
      // `new Uint8Array(binaryBytes)` would do.
      const binaryBytes = bytes.slice(offset + 4, offset + 4 + length);

      return {
        term: Bitstring.fromBytes(binaryBytes),
        newOffset: offset + 4 + length,
      };
    };

    const decodeSmallTuple = (dataView, bytes, offset) => {
      const arity = dataView.getUint8(offset);
      const elements = [];
      let currentOffset = offset + 1;

      for (let i = 0; i < arity; i++) {
        const result = decodeTerm(dataView, bytes, currentOffset);
        elements.push(result.term);
        currentOffset = result.newOffset;
      }

      return {
        term: Type.tuple(elements),
        newOffset: currentOffset,
      };
    };

    const decodeLargeTuple = (dataView, bytes, offset) => {
      const arity = dataView.getUint32(offset);
      const elements = [];
      let currentOffset = offset + 4;

      for (let i = 0; i < arity; i++) {
        const result = decodeTerm(dataView, bytes, currentOffset);
        elements.push(result.term);
        currentOffset = result.newOffset;
      }

      return {
        term: Type.tuple(elements),
        newOffset: currentOffset,
      };
    };

    const decodeString = (dataView, bytes, offset) => {
      const length = dataView.getUint16(offset);
      if (offset + 2 + length > bytes.length) raiseInvalid();
      const elements = [];

      for (let i = 0; i < length; i++) {
        const byte = bytes[offset + 2 + i];
        elements.push(Type.integer(byte));
      }

      return {
        term: Type.list(elements),
        newOffset: offset + 2 + length,
      };
    };

    const decodeList = (dataView, bytes, offset) => {
      const length = dataView.getUint32(offset);
      const elements = [];
      let currentOffset = offset + 4;

      for (let i = 0; i < length; i++) {
        const result = decodeTerm(dataView, bytes, currentOffset);
        elements.push(result.term);
        currentOffset = result.newOffset;
      }

      const tailResult = decodeTerm(dataView, bytes, currentOffset);
      currentOffset = tailResult.newOffset;

      // LIST_EXT with length=0 collapses to its tail. OTP accepts this and
      // returns the tail term as-is (e.g. <<131,108,0,0,0,0,97,1>> decodes
      // to the integer 1). Without this short-circuit, a non-list tail would
      // hit Type.improperList([tail]) below and crash with
      // HologramInterpreterError ("improper list must have at least 2 items").
      if (length === 0) {
        return {term: tailResult.term, newOffset: currentOffset};
      }

      // A list tail gives the BEAM's term by itself: improperList([1, [2]])
      // is the proper list [1, 2].
      elements.push(tailResult.term);

      return {
        term: Type.improperList(elements),
        newOffset: currentOffset,
      };
    };

    const decodeMap = (dataView, bytes, offset) => {
      const arity = dataView.getUint32(offset);
      const entries = [];
      const seenKeys = new Set();
      let currentOffset = offset + 4;

      for (let i = 0; i < arity; i++) {
        const keyResult = decodeTerm(dataView, bytes, currentOffset);
        const valueResult = decodeTerm(dataView, bytes, keyResult.newOffset);

        // Spec: MAP_EXT keys must be unique. OTP raises badarg on duplicates;
        // without this check we'd silently apply Type.map's last-write-wins
        // semantics and diverge from OTP.
        const encodedKey = Type.encodeMapKey(keyResult.term);
        if (seenKeys.has(encodedKey)) raiseInvalid();
        seenKeys.add(encodedKey);

        entries.push([keyResult.term, valueResult.term]);
        currentOffset = valueResult.newOffset;
      }

      return {
        term: Type.map(entries),
        newOffset: currentOffset,
      };
    };

    const decodeNewFloat = (dataView, offset) => {
      const value = dataView.getFloat64(offset);

      // OTP rejects non-finite floats (NaN, +Inf, -Inf): Erlang floats must
      // be finite. Without this check, hand-crafted IEEE 754 bit patterns
      // would produce a Type.float(NaN) / Type.float(Infinity) and diverge.
      if (!Number.isFinite(value)) raiseInvalid();

      return {
        term: Type.float(value),
        newOffset: offset + 8,
      };
    };

    const decodeFloatExt = (dataView, bytes, offset) => {
      // FLOAT_EXT: 31-byte null-terminated string (deprecated format)
      if (offset + 31 > bytes.length) raiseInvalid();

      const floatBytes = bytes.slice(offset, offset + 31);

      // The BEAM reads the text up to the first NUL, ignores the rest, and
      // refuses a field with no NUL
      const nulIndex = floatBytes.indexOf(0);
      if (nulIndex === -1) raiseInvalid();

      const floatString = String.fromCharCode(
        ...floatBytes.subarray(0, nulIndex),
      );

      // The BEAM takes only an optional sign, digits, a point, digits and an
      // optional exponent, with nothing around them
      if (!/^[+-]?\d+\.\d+(?:[eE][+-]?\d+)?$/.test(floatString)) {
        raiseInvalid();
      }

      const value = parseFloat(floatString);

      // Text too large for a float gives Infinity, which OTP rejects
      if (!Number.isFinite(value)) raiseInvalid();

      return {
        term: Type.float(value),
        newOffset: offset + 31,
      };
    };

    const decodeBitBinary = (dataView, bytes, offset) => {
      const length = dataView.getUint32(offset);
      const bits = dataView.getUint8(offset + 4);

      // Reject BIT_BINARY_EXT with Length=0 (no data byte for trailing bits
      // to attach to) or with Bits outside 1..8.
      // Note: OTP also rejects all of these except the specific Length=0,
      // Bits=0 pattern, which crashes the VM with a giant binary alloc
      // (real OTP bug). We deliberately reject that case cleanly here.
      if (length === 0 || bits < 1 || bits > 8) raiseInvalid();

      if (offset + 5 + length > bytes.length) raiseInvalid();

      // bytes.slice already returns a fresh Uint8Array; no need to copy
      // again via `new Uint8Array(...)`.
      const binaryBytes = bytes.slice(offset + 5, offset + 5 + length);

      return {
        term: Bitstring.fromBytes(binaryBytes, bits < 8 ? bits : 0),
        newOffset: offset + 5 + length,
      };
    };

    // Decodes a term in a place where OTP accepts only an atom.
    const decodeAtomTerm = (dataView, bytes, offset) => {
      switch (dataView.getUint8(offset)) {
        case ATOM_EXT:
        case SMALL_ATOM_EXT:
        case ATOM_UTF8_EXT:
        case SMALL_ATOM_UTF8_EXT:
          return decodeTerm(dataView, bytes, offset);

        default:
          raiseInvalid();
      }
    };

    // Format: Hash (uint32 BE) of the bytes of the term | Term.
    const decodeLocal = (dataView, bytes, offset) => {
      const termOffset = offset + 4;

      localHashOffset = offset;
      const result = decodeTerm(dataView, bytes, termOffset);

      // OTP keeps track of one local form at a time. One nested in this term has
      // taken this one's place, and then OTP doesn't check this hash.
      if (localHashOffset === offset) {
        const hash = Erlang["_local_term_hash/1"](
          bytes.subarray(termOffset, result.newOffset),
        );

        if (dataView.getUint32(offset) !== hash) raiseInvalid();

        localHashOffset = null;
      }

      return result;
    };

    // A pid, port or reference names its node with an atom. Gives the atom's
    // name, so a decoded identifier holds its node as a string, as every other
    // one does. In the local form, NIL_EXT stands for the browser's own node.
    const decodeNode = (dataView, bytes, offset) => {
      if (localHashOffset !== null && bytes[offset] === NIL_EXT) {
        return {
          name: ERTS.nodeTable.CLIENT_NODE,
          isOmitted: true,
          newOffset: offset + 1,
        };
      }

      const nodeResult = decodeAtomTerm(dataView, bytes, offset);

      return {
        name: Type.atomToString(nodeResult.term),
        isOmitted: false,
        newOffset: nodeResult.newOffset,
      };
    };

    // The old formats have 1 byte for the creation, of which OTP accepts only 0
    // to 3.
    const decodeOldCreation = (dataView, offset) => {
      const creation = dataView.getUint8(offset);
      if (creation > 3) raiseInvalid();

      return creation;
    };

    // OTP ignores the creation when the node's name is left out.
    const nodeCreation = (node, creation) => (node.isOmitted ? 0 : creation);

    const isOwnNode = (name, creation) =>
      name === ERTS.nodeTable.CLIENT_NODE && creation === 0;

    const decodeReferenceWithOptions = (dataView, bytes, offset, options) => {
      let currentOffset = offset;
      let idWordCount = 1; // Default for REFERENCE_EXT

      if (options.hasLengthPrefix) {
        idWordCount = dataView.getUint16(currentOffset);
        currentOffset += 2;

        // OTP caps both NEW_REFERENCE_EXT and NEWER_REFERENCE_EXT at 5 ID
        // words regardless of what the wire format permits (uint16). Without
        // this check a Len of e.g. 65535 would attempt a 256KB read - caught
        // by the outer wrapper as RangeError, but we lose the early-exit and
        // diverge from OTP for moderately oversized values like Len=6.
        // OTP 29 also refuses a reference without ID words.
        if (idWordCount < 1 || idWordCount > 5) raiseInvalid();
      }

      const nodeResult = decodeNode(dataView, bytes, currentOffset);
      currentOffset = nodeResult.newOffset;

      // For REFERENCE_EXT: read ID words first, then creation
      // For NEW/NEWER_REFERENCE_EXT: read creation first, then ID words
      let creation, idWords;

      if (options.hasLengthPrefix) {
        creation =
          options.creationSize === 4
            ? dataView.getUint32(currentOffset)
            : decodeOldCreation(dataView, currentOffset);

        currentOffset += options.creationSize;

        idWords = [];
        for (let i = 0; i < idWordCount; i++) {
          idWords.push(dataView.getUint32(currentOffset));
          currentOffset += 4;
        }
      } else {
        idWords = [];
        for (let i = 0; i < idWordCount; i++) {
          idWords.push(dataView.getUint32(currentOffset));
          currentOffset += 4;
        }

        creation = decodeOldCreation(dataView, currentOffset);
        currentOffset += 1;
      }

      // OTP limits the first ID word to 18 bits in the old formats.
      if (options.creationSize === 1 && idWords[0] > 0x3ffff) raiseInvalid();

      creation = nodeCreation(nodeResult, creation);

      // OTP gives the node's own references 3 ID words: zeros fill up a shorter
      // one, and the words past the third are dropped.
      const ownIdWords = [0, 1, 2].map((i) => idWords[i] ?? 0);

      return {
        term: Type.reference(
          nodeResult.name,
          creation,
          isOwnNode(nodeResult.name, creation) ? ownIdWords : idWords,
        ),
        newOffset: currentOffset,
      };
    };

    const decodeReference = (dataView, bytes, offset) => {
      return decodeReferenceWithOptions(dataView, bytes, offset, {
        hasLengthPrefix: false,
        creationSize: 1,
      });
    };

    const decodeNewReference = (dataView, bytes, offset) => {
      return decodeReferenceWithOptions(dataView, bytes, offset, {
        hasLengthPrefix: true,
        creationSize: 1,
      });
    };

    const decodeNewerReference = (dataView, bytes, offset) => {
      return decodeReferenceWithOptions(dataView, bytes, offset, {
        hasLengthPrefix: true,
        creationSize: 4,
      });
    };

    // The ETF spec describes "only N bits significant" for several fields
    // (PID_EXT id 15 bits, serial 13 bits; PORT_EXT / NEW_PORT_EXT id 28 bits;
    // NEW_PORT_EXT creation == 0 is "reserved"). Empirically OTP does not
    // validate any of these - it accepts the full 32-bit / 64-bit values as
    // written and accepts creation == 0 - so we deliberately do not validate
    // either. What OTP does validate is the 2-bit creation of the old formats and
    // the size of the node's own ids, see below.

    // OTP limits the ID of the node's own PIDs to 28 bits
    const isValidPidId = (node, id, creation) =>
      !isOwnNode(node, creation) || id <= 0xfffffff;

    // OTP limits the ID of the node's own ports to 60 bits
    const isValidPortId = (node, id, creation) =>
      !isOwnNode(node, creation) || id <= 0xfffffffffffffffn;

    const decodePid = (dataView, bytes, offset) => {
      let currentOffset = offset;

      const nodeResult = decodeNode(dataView, bytes, currentOffset);
      currentOffset = nodeResult.newOffset;

      // Read ID (4 bytes), Serial (4 bytes), Creation (1 byte)
      const id = dataView.getUint32(currentOffset);
      currentOffset += 4;

      const serial = dataView.getUint32(currentOffset);
      currentOffset += 4;

      const creation = nodeCreation(
        nodeResult,
        decodeOldCreation(dataView, currentOffset),
      );

      currentOffset += 1;

      if (!isValidPidId(nodeResult.name, id, creation)) raiseInvalid();

      return {
        term: Type.pid(nodeResult.name, [id, serial, creation]),
        newOffset: currentOffset,
      };
    };

    const decodeNewPid = (dataView, bytes, offset) => {
      let currentOffset = offset;

      const nodeResult = decodeNode(dataView, bytes, currentOffset);
      currentOffset = nodeResult.newOffset;

      // Read ID (4 bytes), Serial (4 bytes), Creation (4 bytes)
      const id = dataView.getUint32(currentOffset);
      currentOffset += 4;

      const serial = dataView.getUint32(currentOffset);
      currentOffset += 4;

      const creation = nodeCreation(
        nodeResult,
        dataView.getUint32(currentOffset),
      );

      currentOffset += 4;

      if (!isValidPidId(nodeResult.name, id, creation)) raiseInvalid();

      return {
        term: Type.pid(nodeResult.name, [id, serial, creation]),
        newOffset: currentOffset,
      };
    };

    const decodePort = (dataView, bytes, offset) => {
      let currentOffset = offset;

      const nodeResult = decodeNode(dataView, bytes, currentOffset);
      currentOffset = nodeResult.newOffset;

      // Read ID (4 bytes), Creation (1 byte)
      const id = dataView.getUint32(currentOffset);
      currentOffset += 4;

      const creation = nodeCreation(
        nodeResult,
        decodeOldCreation(dataView, currentOffset),
      );

      currentOffset += 1;

      return {
        term: Type.port(nodeResult.name, [id, creation]),
        newOffset: currentOffset,
      };
    };

    const decodeNewPort = (dataView, bytes, offset) => {
      let currentOffset = offset;

      const nodeResult = decodeNode(dataView, bytes, currentOffset);
      currentOffset = nodeResult.newOffset;

      // Read ID (4 bytes), Creation (4 bytes)
      const id = dataView.getUint32(currentOffset);
      currentOffset += 4;

      const creation = nodeCreation(
        nodeResult,
        dataView.getUint32(currentOffset),
      );

      currentOffset += 4;

      return {
        term: Type.port(nodeResult.name, [id, creation]),
        newOffset: currentOffset,
      };
    };

    const decodeV4Port = (dataView, bytes, offset) => {
      let currentOffset = offset;

      const nodeResult = decodeNode(dataView, bytes, currentOffset);
      currentOffset = nodeResult.newOffset;

      // Read ID (8 bytes), Creation (4 bytes). The id is a Number, as every
      // other identifier number is, and a BigInt only when a Number can't
      // hold it exactly, so each id has one form.
      const bigId = dataView.getBigUint64(currentOffset);

      const id =
        bigId <= BigInt(Number.MAX_SAFE_INTEGER) ? Number(bigId) : bigId;

      currentOffset += 8;

      const creation = nodeCreation(
        nodeResult,
        dataView.getUint32(currentOffset),
      );

      currentOffset += 4;

      if (!isValidPortId(nodeResult.name, bigId, creation)) raiseInvalid();

      return {
        term: Type.port(nodeResult.name, [id, creation]),
        newOffset: currentOffset,
      };
    };

    const decodeExport = (dataView, bytes, offset) => {
      let currentOffset = offset;

      const moduleResult = decodeAtomTerm(dataView, bytes, currentOffset);
      currentOffset = moduleResult.newOffset;

      const functionResult = decodeAtomTerm(dataView, bytes, currentOffset);
      currentOffset = functionResult.newOffset;

      // OTP reads the arity only as SMALL_INTEGER_EXT or INTEGER_EXT, so a
      // big integer tag is rejected even when it holds a valid arity.
      const arityTag = bytes[currentOffset];

      if (arityTag !== SMALL_INTEGER_EXT && arityTag !== INTEGER_EXT) {
        raiseInvalid();
      }

      const arityResult = decodeTerm(dataView, bytes, currentOffset);
      currentOffset = arityResult.newOffset;

      const arity = Type.integerToNumber(arityResult.term);

      if (arity < 0 || arity > 255) raiseInvalid();

      return {
        term: Interpreter.buildFunctionCapture(
          moduleResult.term,
          functionResult.term,
          arity,
        ),
        newOffset: currentOffset,
      };
    };

    // Format: FieldCount (uint32 BE) | IsExported | Module | Name | field names
    // in declaration order | values in the same order.
    const decodeNativeRecord = (dataView, bytes, offset) => {
      const fieldCount = dataView.getUint32(offset);
      const exportedByte = dataView.getUint8(offset + 4);

      // OTP reserves the other bits of this byte and rejects them when set.
      if (exportedByte > 1) raiseInvalid();

      const moduleResult = decodeAtomTerm(dataView, bytes, offset + 5);

      const nameResult = decodeAtomTerm(
        dataView,
        bytes,
        moduleResult.newOffset,
      );

      let currentOffset = nameResult.newOffset;

      const fieldNames = [];
      const seenFieldNames = new Set();

      for (let i = 0; i < fieldCount; i++) {
        const fieldNameResult = decodeAtomTerm(dataView, bytes, currentOffset);
        const fieldName = Type.atomToString(fieldNameResult.term);

        if (seenFieldNames.has(fieldName)) raiseInvalid();
        seenFieldNames.add(fieldName);

        fieldNames.push(fieldNameResult.term);
        currentOffset = fieldNameResult.newOffset;
      }

      const values = [];

      for (let i = 0; i < fieldCount; i++) {
        const valueResult = decodeTerm(dataView, bytes, currentOffset);
        values.push(valueResult.term);
        currentOffset = valueResult.newOffset;
      }

      const definition = Type.sharedNativeRecordDefinition(
        moduleResult.term,
        nameResult.term,
        exportedByte === 1,
        fieldNames,
      );

      return {
        term: Type.nativeRecord(definition, values),
        newOffset: currentOffset,
      };
    };

    try {
      const bytes = Bitstring.toBytes(binary);

      const dataView = new DataView(
        bytes.buffer,
        bytes.byteOffset,
        bytes.byteLength,
      );

      if (dataView.getUint8(0) !== VERSION_MAGIC) raiseInvalid();

      // COMPRESSED is only valid immediately after the version byte. OTP
      // rejects nested COMPRESSED tags, so it's handled here and not as a
      // case in decodeTerm's switch.
      // Format: 80 | UncompressedSize (uint32 BE) | zlib-compressed payload.
      if (dataView.getUint8(1) === COMPRESSED) {
        if (bytes.length < 6) raiseInvalid();

        const uncompressedSize = dataView.getUint32(2, false);

        const decompressed = Erlang_Zlib["_inflate/2"](
          bytes.subarray(6),
          uncompressedSize,
        );

        const decompressedView = new DataView(
          decompressed.buffer,
          decompressed.byteOffset,
          decompressed.byteLength,
        );

        // Bytes past the first term are ignored here too, as in OTP.
        return decodeTerm(decompressedView, decompressed, 0).term;
      }

      // OTP's binary_to_term/1 silently ignores any bytes past the first
      // term: term_to_binary(42) <> "garbage" decodes to 42.
      return decodeTerm(dataView, bytes, 1).term;
    } catch (err) {
      // RangeError is the only generic signal for malformed input we accept
      // here: DataView.getXxx throws it when reading past the end of the
      // buffer, which any decoder can hit on truncated input, and the
      // inflate port throws it for a bad compressed payload. Everything
      // else - TypeError, HologramInterpreterError, etc. - is treated as a
      // real bug and bubbles up. Decoder helpers that have other legitimate
      // failure modes (e.g. invalid UTF-8 in atom names) raise ArgumentError
      // at the call site instead of relying on this wrapper.
      if (err instanceof RangeError) raiseInvalid();
      throw err;
    }
  },
  // End binary_to_term/1
  // Deps: [:erlang._local_term_hash/1, :zlib._inflate/2]

  // Start bit_size/1
  "bit_size/1": (term) => {
    if (!Type.isBitstring(term)) {
      Interpreter.raiseBifError("badarg", "erlang", "bit_size", [term]);
    }

    return Type.integer(Bitstring.calculateBitCount(term));
  },
  // End bit_size/1
  // Deps: []

  // Start bnot/1
  "bnot/1": (integer) => {
    if (!Type.isInteger(integer)) {
      Interpreter.raiseBifError("badarith", "erlang", "bnot", [integer]);
    }

    return Type.integerBnot(integer);
  },
  // End bnot/1
  // Deps: []

  // Start bor/2
  "bor/2": (integer1, integer2) => {
    if (!Type.isInteger(integer1) || !Type.isInteger(integer2)) {
      Interpreter.raiseBifError("badarith", "erlang", "bor", [
        integer1,
        integer2,
      ]);
    }

    return Type.integerBor(integer1, integer2);
  },
  // End bor/2
  // Deps: []

  // Start bsl/2
  "bsl/2": (integer, shift) => {
    if (!Type.isInteger(integer) || !Type.isInteger(shift)) {
      Interpreter.raiseBifError("badarith", "erlang", "bsl", [integer, shift]);
    }

    // A negative shift shifts the other way, like bsr/2 with the positive shift
    return Type.integerBsl(integer, shift);
  },
  // End bsl/2
  // Deps: []

  // Start bsr/2
  "bsr/2": (integer, shift) => {
    if (!Type.isInteger(integer) || !Type.isInteger(shift)) {
      Interpreter.raiseBifError("badarith", "erlang", "bsr", [integer, shift]);
    }

    // A negative shift shifts the other way, like bsl/2 with the positive shift
    return Type.integerBsr(integer, shift);
  },
  // End bsr/2
  // Deps: []

  // Start bxor/2
  "bxor/2": (integer1, integer2) => {
    if (!Type.isInteger(integer1) || !Type.isInteger(integer2)) {
      Interpreter.raiseBifError("badarith", "erlang", "bxor", [
        integer1,
        integer2,
      ]);
    }

    return Type.integerBxor(integer1, integer2);
  },
  // End bxor/2
  // Deps: []

  // Start byte_size/1
  "byte_size/1": (bitstring) => {
    if (!Type.isBitstring(bitstring)) {
      Interpreter.raiseBifError("badarg", "erlang", "byte_size", [bitstring]);
    }

    return Type.integer(Bitstring.byteCount(bitstring));
  },
  // End byte_size/1
  // Deps: []

  // Start ceil/1
  "ceil/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "erlang", "ceil", [number]);
    }

    if (Type.isInteger(number)) {
      return number;
    }

    return Type.integer(Math.ceil(Type.floatToNumber(number)));
  },
  // End ceil/1
  // Deps: []

  // Start convert_time_unit/3
  // See: docs/erlang_time_functions_porting_strategy.md
  "convert_time_unit/3": (time, fromUnit, toUnit) => {
    // :native and :perf_counter are technically platform-dependent in Erlang/OTP,
    // but in practice they're nanoseconds on all major platforms (Linux, macOS, Windows).
    // We standardize on nanoseconds to match typical Erlang behavior while keeping
    // JS behavior predictable.
    const NATIVE_TIME_UNIT = 1_000_000_000n;
    const PERF_COUNTER_TIME_UNIT = 1_000_000_000n;

    const resolveTimeUnit = (unit) => {
      if (Type.isInteger(unit)) {
        return Type.integerToBigInt(unit);
      }

      switch (Type.atomToString(unit)) {
        case "nanosecond":
        case "nano_seconds":
          return 1_000_000_000n;

        case "microsecond":
        case "micro_seconds":
          return 1_000_000n;

        case "millisecond":
        case "milli_seconds":
          return 1_000n;

        case "second":
        case "seconds":
          return 1n;

        case "native":
          return NATIVE_TIME_UNIT;

        case "perf_counter":
          return PERF_COUNTER_TIME_UNIT;
      }
    };

    if (
      !Type.isInteger(time) ||
      !Erlang["_is_valid_time_unit/1"](fromUnit) ||
      !Erlang["_is_valid_time_unit/1"](toUnit)
    ) {
      Interpreter.raiseBifError("badarg", "erlang", "convert_time_unit", [
        time,
        fromUnit,
        toUnit,
      ]);
    }

    const fromUnitValue = resolveTimeUnit(fromUnit);
    const toUnitValue = resolveTimeUnit(toUnit);
    const timeValue = Type.integerToBigInt(time);
    const numerator = toUnitValue * timeValue;

    const adjustedNumerator =
      timeValue < 0n ? numerator - (fromUnitValue - 1n) : numerator;

    const result = adjustedNumerator / fromUnitValue;

    return Type.integer(result);
  },
  // End convert_time_unit/3
  // Deps: [:erlang._is_valid_time_unit/1]

  // Start date/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "date/0": () => {
    return Type.tupleGet(Erlang["localtime/0"](), 0);
  },
  // End date/0
  // Deps: [:erlang.localtime/0]

  // Start delete_element/2
  "delete_element/2": (index, tuple) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "delete_element", [
        index,
        tuple,
      ]);
    };

    if (!Type.isInteger(index)) {
      raiseBadarg();
    }

    if (!Type.isTuple(tuple)) {
      raiseBadarg();
    }

    const indexValue = Type.integerToBigInt(index);

    if (indexValue > Type.tupleSize(tuple) || indexValue < 1) {
      raiseBadarg();
    }

    const data = Type.tupleToArray(tuple).toSpliced(Number(indexValue) - 1, 1);

    return Type.tuple(data);
  },
  // End delete_element/2
  // Deps: []

  // Start div/2
  "div/2": (integer1, integer2) => {
    if (
      !Type.isInteger(integer1) ||
      !Type.isInteger(integer2) ||
      Type.integerToNumber(integer2) === 0
    ) {
      Interpreter.raiseBifError("badarith", "erlang", "div", [
        integer1,
        integer2,
      ]);
    }

    // Truncates toward zero, like Erlang's div
    return Type.integerDiv(integer1, integer2);
  },
  // End div/2
  // Deps: []

  // Start element/2
  "element/2": (index, tuple) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "element", [index, tuple]);
    };

    if (!Type.isInteger(index)) {
      raiseBadarg();
    }

    if (!Type.isTuple(tuple)) {
      raiseBadarg();
    }

    const indexValue = Type.integerToBigInt(index);

    if (indexValue > Type.tupleSize(tuple) || indexValue < 1) {
      raiseBadarg();
    }

    return Type.tupleGet(tuple, Number(indexValue) - 1);
  },
  // End element/2
  // Deps: []

  // Start error/1
  "error/1": (reason) => {
    Erlang["error/3"](reason, Type.atom("none"), Type.list());
  },
  // End error/1
  // Deps: [:erlang.error/3]

  // Start error/2
  "error/2": (reason, args) => {
    Erlang["error/3"](reason, args, Type.list());
  },
  // End error/2
  // Deps: [:erlang.error/3]

  // Start error/3
  "error/3": (reason, args, options) => {
    // Options that are not a list and options other than {:error_info, map}
    // are ignored, mirroring the BEAM.
    let errorInfo = null;

    if (Type.isList(options)) {
      for (const option of Type.listItems(options)) {
        if (
          Type.isTuple(option) &&
          Type.tupleSize(option) === 2 &&
          Type.isAtom(Type.tupleGet(option, 0)) &&
          Type.atomToString(Type.tupleGet(option, 0)) === "error_info"
        ) {
          errorInfo = Type.tupleGet(option, 1);
        }
      }
    }

    const error = new HologramBoxedError(reason);

    // The constructor snapshot still contains the dispatch frames of
    // :erlang.error itself - the BEAM never shows erlang:error in a trace.
    const frames = error.stacktrace;

    let callerIndex = 0;

    while (
      callerIndex < frames.length &&
      frames[callerIndex].module === "erlang" &&
      frames[callerIndex].function === "error"
    ) {
      ++callerIndex;
    }

    const callerFrame = frames[callerIndex] ?? null;

    // The raising frame is attached unconditionally - message derivation
    // reads args and error_info from it in every environment. It is a copy,
    // because the caller's live frame must not be mutated: the caller may
    // rescue this error and keep executing.
    const raisingFrame = {
      module: callerFrame?.module ?? null,
      moduleIsAtom: callerFrame?.moduleIsAtom ?? false,
      function: callerFrame?.function ?? null,
      // A list (proper or improper) replaces the caller's arity, any other
      // term (including :none) keeps it, mirroring the BEAM.
      arityOrArgs: Type.isList(args)
        ? args
        : (callerFrame?.arityOrArgs ?? null),
      file: callerFrame?.file ?? null,
      line: callerFrame?.line ?? null,
      errorInfo,
    };

    error.stacktrace = [raisingFrame, ...frames.slice(callerIndex + 1)];

    // Message derivation may read args and error_info from the raising
    // frame, so the struct and message re-derive against the fixed trace.
    error.rederive(Type.list(error.stacktrace.map(ERTS.callStack.boxFrame)));

    throw error;
  },
  // End error/3
  // Deps: []

  // Start exit/1
  "exit/1": (reason) => {
    Interpreter.raiseFromCaller("exit", reason);
  },
  // End exit/1
  // Deps: []

  // Start float/1
  "float/1": (number) => {
    if (Type.isInteger(number)) {
      const value = Type.integerToNumber(number);

      if (Number.isFinite(value)) {
        return Type.float(value);
      }
    } else if (Type.isFloat(number)) {
      return number;
    }

    Interpreter.raiseBifError("badarg", "erlang", "float", [number]);
  },
  // End float/1
  // Deps: []

  // Start float_to_list/1
  "float_to_list/1": (float) => {
    if (!Type.isFloat(float)) {
      Interpreter.raiseBifError("badarg", "erlang", "float_to_list", [float]);
    }

    return Bitstring.toCodepoints(
      Erlang["float_to_binary/2"](float, Type.list()),
    );
  },
  // End float_to_list/1
  // Deps: [:erlang.float_to_binary/2]

  // Start float_to_list/2
  "float_to_list/2": (float, opts) => {
    try {
      return Bitstring.toCodepoints(Erlang["float_to_binary/2"](float, opts));
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "erlang", "float_to_list", [
          float,
          opts,
        ]);
      }

      throw error;
    }
  },
  // End float_to_list/2
  // Deps: [:erlang.float_to_binary/2]

  // Start float_to_binary/1
  "float_to_binary/1": (float) => {
    if (!Type.isFloat(float)) {
      Interpreter.raiseBifError("badarg", "erlang", "float_to_binary", [float]);
    }

    return Erlang["float_to_binary/2"](float, Type.list());
  },
  // End float_to_binary/1
  // Deps: [:erlang.float_to_binary/2]

  // Start float_to_binary/2
  "float_to_binary/2": (float, opts) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "float_to_binary", [
        float,
        opts,
      ]);
    };

    if (!Type.isFloat(float)) {
      raiseBadarg();
    }

    if (!Type.isList(opts)) {
      raiseBadarg();
    }

    if (!Type.isProperList(opts)) {
      raiseBadarg();
    }

    const SHORT_EXPONENTIAL_THRESHOLD = 9_007_199_254_740_992.0; // 2^53 - Erlang always uses exponential notation at this boundary
    const JS_PRECISION_LIMIT = 100; // Max precision for toFixed()
    const ERLANG_BUFFER_LIMIT = 256;
    const ERLANG_DEFAULT_SCIENTIFIC = 20;
    const FIXED_PRECISION_FOR_NEGATIVE = 6;

    let decimals = null;
    let scientific = ERLANG_DEFAULT_SCIENTIFIC;
    let isCompact = false;
    let isShort = false;
    let lastOpt = null;

    // Parse options
    for (const opt of Type.listItems(opts)) {
      if (Interpreter.isStrictlyEqual(opt, Type.atom("short"))) {
        isShort = true;
        lastOpt = "short";
        continue;
      }

      if (Interpreter.isStrictlyEqual(opt, Type.atom("compact"))) {
        isCompact = true;
        continue;
      }

      if (!Type.isTuple(opt) || Type.tupleSize(opt) !== 2) {
        raiseBadarg();
      }

      const [key, value] = Type.tupleToArray(opt);

      if (
        Interpreter.isStrictlyEqual(key, Type.atom("decimals")) &&
        Type.isInteger(value) &&
        Type.integerToBigInt(value) >= 0n &&
        Type.integerToBigInt(value) <= 253n
      ) {
        decimals = Type.integerToNumber(value);
        lastOpt = "decimals";
      } else if (
        Interpreter.isStrictlyEqual(key, Type.atom("scientific")) &&
        Type.isInteger(value) &&
        Type.integerToBigInt(value) <= 249n
      ) {
        scientific = Type.integerToNumber(value);
        lastOpt = "scientific";
      } else {
        raiseBadarg();
      }
    }

    // Only keep the last formatting option, reset others to defaults
    if (lastOpt === "short") {
      decimals = null;
      scientific = ERLANG_DEFAULT_SCIENTIFIC;
    } else if (lastOpt === "decimals") {
      isShort = false;
      scientific = ERLANG_DEFAULT_SCIENTIFIC;
    } else if (lastOpt === "scientific") {
      isShort = false;
      decimals = null;
    }

    // Check if we have negative zero (JavaScript preserves signed zero)
    const floatValue = Type.floatToNumber(float);
    const isNegativeZero = Object.is(floatValue, -0);

    let result;

    if (isShort) {
      const absVal = Math.abs(floatValue);

      // Spell an exponential string the way Erlang does: no + sign in the
      // exponent and at least one mantissa decimal digit (e.g., "1e+16" → "1.0e16")
      const toErlangExponential = (str) => {
        const [mantissa, exponent] = str.split("e");
        const erlangMantissa = mantissa.includes(".")
          ? mantissa
          : `${mantissa}.0`;

        return `${erlangMantissa}e${exponent.replace("+", "")}`;
      };

      if (absVal >= SHORT_EXPONENTIAL_THRESHOLD) {
        // For values >= 2^53, always use exponential notation per Erlang spec
        result = toErlangExponential(floatValue.toExponential());
      } else {
        // For values < 2^53, compare character counts of decimal vs exponential
        // and choose the shorter representation (decimal wins ties per Erlang spec)

        let decimalResult = floatValue.toString();

        // Ensure decimal point exists for proper float format
        if (decimalResult === "0") {
          decimalResult = "0.0";
        } else if (decimalResult.includes("e")) {
          // JS toString() gives exponential form below 1e-6, where Erlang's
          // decimal form is always longer, so the exponential form wins
          decimalResult = toErlangExponential(decimalResult);
        } else if (absVal >= 1 && !decimalResult.includes(".")) {
          decimalResult += ".0";
        }

        const expResult = toErlangExponential(floatValue.toExponential());

        // Choose the representation with fewer characters (decimal wins ties)
        result =
          expResult.length < decimalResult.length ? expResult : decimalResult;
      }
    } else if (decimals !== null) {
      // JavaScript's toFixed() has a limit of 100, but Erlang allows up to 253.
      // For values > 100, we use toFixed(100) and manually pad with zeros.
      if (decimals > JS_PRECISION_LIMIT) {
        result = floatValue.toFixed(JS_PRECISION_LIMIT);
        const additionalZeros = decimals - JS_PRECISION_LIMIT;
        result = result + "0".repeat(additionalZeros);
      } else {
        result = floatValue.toFixed(decimals);
      }

      if (isCompact && decimals > 0) {
        result = result.replace(/0+$/, "").replace(/\.$/, ".0");
      }
    } else {
      // For negative scientific, Erlang uses fixed precision of 6 decimal places
      const precision =
        scientific < 0 ? FIXED_PRECISION_FOR_NEGATIVE : scientific;

      // toExponential() can't be used here: it rounds exact ties up, while Erlang
      // rounds them to even, and it's limited to 100 digits, while Erlang allows 249.
      // So the float is expanded to its exact decimal digits and rounded by hand.
      const view = new DataView(new ArrayBuffer(8));
      view.setFloat64(0, Math.abs(floatValue));

      const bits = view.getBigUint64(0);
      const biasedExponent = Number(bits >> 52n);
      const fraction = bits & 0xfffffffffffffn;

      // Subnormals (biased exponent 0) have no implicit leading bit
      const significand =
        biasedExponent === 0 ? fraction : fraction | (1n << 52n);

      const binaryExponent = Math.max(biasedExponent, 1) - 1075;

      // abs(float) = significand * 2^binaryExponent, and 2^-n = 5^n / 10^n,
      // so these are all the decimal digits of the float
      const allDigits = (
        binaryExponent < 0
          ? significand * 5n ** BigInt(-binaryExponent)
          : significand << BigInt(binaryExponent)
      ).toString();

      let decimalExponent =
        floatValue === 0
          ? 0
          : allDigits.length - 1 + Math.min(binaryExponent, 0);

      const digitCount = precision + 1;
      let digits = allDigits.slice(0, digitCount).padEnd(digitCount, "0");
      const rest = allDigits.slice(digitCount);

      const isPastHalf = /^([6-9]|5\d*[1-9])/.test(rest);
      const isHalf = /^50*$/.test(rest);
      const isLastDigitOdd = Number(digits.at(-1)) % 2 === 1;

      if (isPastHalf || (isHalf && isLastDigitOdd)) {
        digits = (BigInt(digits) + 1n).toString();

        // All digits were 9s, e.g. 999 -> 1000
        if (digits.length > digitCount) {
          digits = digits.slice(0, digitCount);
          decimalExponent++;
        }
      }

      const sign = floatValue < 0 ? "-" : "";
      const mantissa =
        precision > 0 ? `${digits[0]}.${digits.slice(1)}` : digits;

      // Erlang format uses zero-padded exponents (e.g., e+00, e-04)
      const exponentSign = decimalExponent < 0 ? "-" : "+";
      const exponentDigits = Math.abs(decimalExponent)
        .toString()
        .padStart(2, "0");

      result = `${sign}${mantissa}e${exponentSign}${exponentDigits}`;
    }

    // Preserve negative zero sign if needed
    // JavaScript's toString/toFixed/toExponential lose the sign of -0, so we restore it
    if (isNegativeZero && !result.startsWith("-")) {
      result = "-" + result;
    }

    // Erlang enforces a 256-byte buffer limit for the result
    if (result.length >= ERLANG_BUFFER_LIMIT) {
      raiseBadarg();
    }

    return Type.bitstring(result);
  },
  // End float_to_binary/2
  // Deps: []

  // Start floor/1
  "floor/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "erlang", "floor", [number]);
    }

    if (Type.isInteger(number)) {
      return number;
    }

    return Type.integer(Math.floor(Type.floatToNumber(number)));
  },
  // End floor/1
  // Deps: []

  // Start fun_info/1
  "fun_info/1": (fun) => {
    if (!Type.isAnonymousFunction(fun)) {
      Interpreter.raiseBifError("badarg", "erlang", "fun_info", [fun]);
    }

    const arity = Type.integer(fun.arity);

    const isExternal = fun.capturedModule !== null;

    if (isExternal) {
      // Erlang modules are prefixed with ":" (e.g. ":erlang"), Elixir modules are not
      const isErlangModule = fun.capturedModule.startsWith(":");

      const module = isErlangModule
        ? Type.atom(fun.capturedModule.slice(1))
        : Type.alias(fun.capturedModule);

      const env = Type.list();
      const name = Type.atom(fun.capturedFunction);
      const type = Type.atom("external");

      return Type.list([
        Type.tuple([Type.atom("module"), module]),
        Type.tuple([Type.atom("name"), name]),
        Type.tuple([Type.atom("arity"), arity]),
        Type.tuple([Type.atom("env"), env]),
        Type.tuple([Type.atom("type"), type]),
      ]);
    }

    const identity = Erlang["_fun_identity/1"](fun);
    const index = Type.integer(identity.index);

    // A fun defined outside of any function definition carries no name.
    const name = Type.atom(fun.name ?? "");

    return Type.list([
      Type.tuple([Type.atom("pid"), ERTS.INIT_PID]),
      Type.tuple([Type.atom("module"), identity.module]),
      Type.tuple([Type.atom("new_index"), index]),
      Type.tuple([
        Type.atom("new_uniq"),
        Bitstring.fromBytes(identity.newUniq),
      ]),
      Type.tuple([Type.atom("index"), index]),
      Type.tuple([Type.atom("uniq"), Type.integer(identity.oldUniq)]),
      Type.tuple([Type.atom("name"), name]),
      Type.tuple([Type.atom("arity"), arity]),
      Type.tuple([Type.atom("env"), Type.list(identity.env)]),
      Type.tuple([Type.atom("type"), Type.atom("local")]),
    ]);
  },
  // End fun_info/1
  // Deps: [:erlang._fun_identity/1]

  // Start fun_info/2
  "fun_info/2": (fun, item) => {
    const validItems = new Set([
      "arity",
      "env",
      "index",
      "module",
      "name",
      "new_index",
      "new_uniq",
      "pid",
      "type",
      "uniq",
    ]);

    // Both raises name the same pair of arguments, and the message blames the
    // first one whenever it isn't a fun - so reading the item first still
    // reports a bad fun the way the BEAM does, without building the info list.
    if (!Type.isAtom(item) || !validItems.has(Type.atomToString(item))) {
      Interpreter.raiseBifError("badarg", "erlang", "fun_info", [fun, item]);
    }

    let info;

    try {
      info = Erlang["fun_info/1"](fun);
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "erlang", "fun_info", [fun, item]);
      }

      throw error;
    }

    const itemName = Type.atomToString(item);

    for (const tuple of Type.listItems(info)) {
      if (Type.atomToString(Type.tupleGet(tuple, 0)) === itemName) {
        return tuple;
      }
    }

    return Type.tuple([item, Type.atom("undefined")]);
  },
  // End fun_info/2
  // Deps: [:erlang.fun_info/1]

  // Start function_exported/3
  "function_exported/3": (module, functionName, arity) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "function_exported", [
        module,
        functionName,
        arity,
      ]);
    };

    if (!Type.isAtom(module)) {
      raiseBadarg();
    }

    if (!Type.isAtom(functionName)) {
      raiseBadarg();
    }

    if (!Type.isInteger(arity)) {
      raiseBadarg();
    }

    const moduleProxy = Interpreter.moduleProxy(module);

    if (typeof moduleProxy === "undefined") {
      return Type.boolean(false);
    }

    const name = Type.atomToString(functionName);
    const arityValue = Type.integerToBigInt(arity);

    // Every loaded BEAM module exports module_info/0 and module_info/1,
    // so they're reported for every module on the client too.
    // Calling them on the client still raises undef.
    if (name === "module_info" && (arityValue === 0n || arityValue === 1n)) {
      return Type.boolean(true);
    }

    return Type.boolean(moduleProxy.__exports__.has(`${name}/${arityValue}`));
  },
  // End function_exported/3
  // Deps: []

  // Start hd/1
  "hd/1": (list) => {
    if (!Type.isList(list) || Type.isEmptyList(list)) {
      Interpreter.raiseBifError("badarg", "erlang", "hd", [list]);
    }

    return Type.listHead(list);
  },
  // End hd/1
  // Deps: []

  // Start insert_element/3
  "insert_element/3": (index, tuple, value) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "insert_element", [
        index,
        tuple,
        value,
      ]);
    };

    if (!Type.isInteger(index)) {
      raiseBadarg();
    }

    if (!Type.isTuple(tuple)) {
      raiseBadarg();
    }

    const indexValue = Type.integerToBigInt(index);

    if (indexValue <= 0n || indexValue > Type.tupleSize(tuple) + 1) {
      raiseBadarg();
    }

    // The tuple index is one-based, so we need to compensate
    const data = Type.tupleToArray(tuple).toSpliced(
      Number(indexValue) - 1,
      0,
      value,
    );
    return Type.tuple(data);
  },
  // End insert_element/3
  // Deps: []

  // Start integer_to_binary/1
  "integer_to_binary/1": (integer) => {
    try {
      return Erlang["integer_to_binary/2"](integer, Type.integer(10));
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "erlang", "integer_to_binary", [
          integer,
        ]);
      }

      throw error;
    }
  },
  // End integer_to_binary/1
  // Deps: [:erlang.integer_to_binary/2]

  // Start integer_to_binary/2
  "integer_to_binary/2": (integer, base) => {
    if (
      !Type.isInteger(integer) ||
      !Type.isInteger(base) ||
      Type.integerToBigInt(base) < 2n ||
      Type.integerToBigInt(base) > 36n
    ) {
      Interpreter.raiseBifError("badarg", "erlang", "integer_to_binary", [
        integer,
        base,
      ]);
    }

    const str = Type.integerToBigInt(integer)
      .toString(Type.integerToNumber(base))
      .toUpperCase();

    return Type.bitstring(str);
  },
  // End integer_to_binary/2
  // Deps: []

  // Start integer_to_list/1
  "integer_to_list/1": (integer) => {
    try {
      return Erlang["integer_to_list/2"](integer, Type.integer(10));
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "erlang", "integer_to_list", [
          integer,
        ]);
      }

      throw error;
    }
  },
  // End integer_to_list/1
  // Deps: [:erlang.integer_to_list/2]

  // Start integer_to_list/2
  "integer_to_list/2": (integer, base) => {
    if (
      !Type.isInteger(integer) ||
      !Type.isInteger(base) ||
      Type.integerToBigInt(base) < 2n ||
      Type.integerToBigInt(base) > 36n
    ) {
      Interpreter.raiseBifError("badarg", "erlang", "integer_to_list", [
        integer,
        base,
      ]);
    }

    const text = Type.integerToBigInt(integer)
      .toString(Type.integerToNumber(base))
      .toUpperCase();

    return Bitstring.toCodepoints(Type.bitstring(text));
  },
  // End integer_to_list/2
  // Deps: []

  // Start iolist_size/1
  "iolist_size/1": (term) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "iolist_size", [term]);
    };

    if (Type.isBinary(term)) {
      return Type.integer(Bitstring.toBytes(term).length);
    }

    if (!Type.isList(term)) {
      raiseBadarg();
    }

    let size = 0;

    // Nested lists wait on a stack instead of a recursive call, so a deeply nested iolist
    // can't overflow the JS call stack. Order doesn't matter for a sum.
    const pending = [term];

    while (pending.length > 0) {
      const list = pending.pop();
      const isProper = Type.isProperList(list);
      let headsLeft = Type.listLength(list) - (isProper ? 0 : 1);

      for (const item of Type.listItems(list)) {
        // An improper tail is never a list, so only a binary is valid there.
        if (headsLeft-- === 0) {
          if (!Type.isBinary(item)) {
            raiseBadarg();
          }

          size += Bitstring.toBytes(item).length;
        } else if (Type.isInteger(item)) {
          const value = Type.integerToBigInt(item);

          if (value < 0n || value > 255n) {
            raiseBadarg();
          }

          size += 1;
        } else if (Type.isBinary(item)) {
          size += Bitstring.toBytes(item).length;
        } else if (Type.isList(item)) {
          pending.push(item);
        } else {
          raiseBadarg();
        }
      }
    }

    return Type.integer(size);
  },
  // End iolist_size/1
  // Deps: []

  // Start iolist_to_binary/1
  "iolist_to_binary/1": (ioListOrBinary) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "iolist_to_binary", [
        ioListOrBinary,
      ]);
    };

    if (Type.isBinary(ioListOrBinary)) {
      return ioListOrBinary;
    }

    if (!Type.isList(ioListOrBinary)) {
      raiseBadarg();
    }

    // :erlang.list_to_binary/1 raises ArgumentError "not an iolist term" on invalid input.
    // Remap to "not an iodata term" to match OTP's iolist_to_binary/1 behavior.
    try {
      return Erlang["list_to_binary/1"](ioListOrBinary);
    } catch {
      raiseBadarg();
    }
  },
  // End iolist_to_binary/1
  // Deps: [:erlang.list_to_binary/1]

  // Start is_atom/1
  "is_atom/1": (term) => {
    return Type.boolean(Type.isAtom(term));
  },
  // End is_atom/1
  // Deps: []

  // Start is_binary/1
  "is_binary/1": (term) => {
    return Type.boolean(Type.isBinary(term));
  },
  // End is_binary/1
  // Deps: []

  // Start is_bitstring/1
  "is_bitstring/1": (term) => {
    return Type.boolean(Type.isBitstring(term));
  },
  // End is_bitstring/1
  // Deps: []

  // Start is_boolean/1
  "is_boolean/1": (term) => {
    return Type.boolean(Type.isBoolean(term));
  },
  // End is_boolean/1
  // Deps: []

  // Start is_float/1
  "is_float/1": (term) => {
    return Type.boolean(Type.isFloat(term));
  },
  // End is_float/1
  // Deps: []

  // Start is_function/1
  "is_function/1": (term) => {
    return Type.boolean(Type.isAnonymousFunction(term));
  },
  // End is_function/1
  // Deps: []

  // Start is_function/2
  "is_function/2": (term, arity) => {
    return Type.boolean(
      Type.isAnonymousFunction(term) &&
        term.arity === Type.integerToNumber(arity),
    );
  },
  // End is_function/2
  // Deps: []

  // Start is_integer/1
  "is_integer/1": (term) => {
    return Type.boolean(Type.isInteger(term));
  },
  // End is_integer/1
  // Deps: []

  // Start is_list/1
  "is_list/1": (term) => {
    return Type.boolean(Type.isList(term));
  },
  // End is_list/1
  // Deps: []

  // Start is_map/1
  "is_map/1": (term) => {
    return Type.boolean(Type.isMap(term));
  },
  // End is_map/1
  // Deps: []

  // Start is_map_key/2
  "is_map_key/2": (key, map) => {
    return Erlang_Maps["is_key/2"](key, map);
  },
  // End is_map_key/2
  // Deps: [:maps.is_key/2]

  // Start is_number/1
  "is_number/1": (term) => {
    return Type.boolean(Type.isNumber(term));
  },
  // End is_number/1
  // Deps: []

  // Start is_pid/1
  "is_pid/1": (term) => {
    return Type.boolean(Type.isPid(term));
  },
  // End is_pid/1
  // Deps: []

  // Start is_port/1
  "is_port/1": (term) => {
    return Type.boolean(Type.isPort(term));
  },
  // End is_port/1
  // Deps: []

  // Start is_record/1
  "is_record/1": (term) => {
    return Type.boolean(Type.isNativeRecord(term));
  },
  // End is_record/1
  // Deps: []

  // Start is_record/2
  "is_record/2": (term, tag) => {
    if (!Type.isAtom(tag)) {
      Interpreter.raiseBifError("badarg", "erlang", "is_record", [term, tag]);
    }

    if (Type.isTuple(term)) {
      return Type.boolean(
        Type.tupleSize(term) >= 1 &&
          Interpreter.isStrictlyEqual(Type.tupleGet(term, 0), tag),
      );
    }

    return Type.boolean(
      Type.isNativeRecord(term) &&
        Type.atomToString(Type.nativeRecordName(term)) ===
          Type.atomToString(tag),
    );
  },
  // End is_record/2
  // Deps: []

  // Start is_record/3
  "is_record/3": (term, moduleOrTag, nameOrSize) => {
    // The BEAM takes only a small integer (60-bit on 64-bit hosts) as the size.
    const size = Type.isInteger(nameOrSize)
      ? Type.integerToBigInt(nameOrSize)
      : null;

    const isSmallInteger =
      size !== null && size >= -(2n ** 59n) && size <= 2n ** 59n - 1n;

    if (
      !Type.isAtom(moduleOrTag) ||
      (!Type.isAtom(nameOrSize) && !isSmallInteger)
    ) {
      Interpreter.raiseBifError("badarg", "erlang", "is_record", [
        term,
        moduleOrTag,
        nameOrSize,
      ]);
    }

    if (Type.isAtom(nameOrSize)) {
      return Type.boolean(
        Interpreter.isNativeRecordOf(
          term,
          Type.atomToString(moduleOrTag),
          Type.atomToString(nameOrSize),
        ),
      );
    }

    return Type.boolean(
      Type.isTuple(term) &&
        Type.tupleSize(term) >= 1 &&
        BigInt(Type.tupleSize(term)) === size &&
        Interpreter.isStrictlyEqual(Type.tupleGet(term, 0), moduleOrTag),
    );
  },
  // End is_record/3
  // Deps: []

  // Start is_reference/1
  "is_reference/1": (term) => {
    return Type.boolean(Type.isReference(term));
  },
  // End is_reference/1
  // Deps: []

  // Start is_tuple/1
  "is_tuple/1": (term) => {
    return Type.boolean(Type.isTuple(term));
  },
  // End is_tuple/1
  // Deps: []

  // Start length/1
  "length/1": (list) => {
    if (!Type.isProperList(list)) {
      Interpreter.raiseBifError("badarg", "erlang", "length", [list]);
    }

    return Type.integer(Type.listLength(list));
  },
  // End length/1
  // Deps: []

  // Start list_to_atom/1
  "list_to_atom/1": (codePoints) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "list_to_atom", [
        codePoints,
      ]);
    };

    if (!Type.isList(codePoints)) {
      raiseBadarg();
    }

    if (!Type.isProperList(codePoints)) {
      raiseBadarg();
    }

    const codePointNumbers = [];

    for (const item of Type.listItems(codePoints)) {
      if (
        !Type.isInteger(item) ||
        !Bitstring.isUnicodeScalarValue(Type.integerToBigInt(item))
      ) {
        raiseBadarg();
      }

      codePointNumbers.push(Type.integerToNumber(item));
    }

    const text = String.fromCodePoint(...codePointNumbers);

    return Type.atom(text);
  },
  // End list_to_atom/1
  // Deps: []

  // Start list_to_binary/1
  "list_to_binary/1": (ioList) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "list_to_binary", [ioList]);
    };

    if (!Type.isList(ioList)) {
      raiseBadarg();
    }

    const chunks = [];

    const collect = (list) => {
      const isProper = Type.isProperList(list);
      let headsLeft = Type.listLength(list) - (isProper ? 0 : 1);

      for (const item of Type.listItems(list)) {
        // An improper list's tail is never a list, so only a binary is allowed there.
        if (headsLeft-- === 0) {
          if (Type.isBinary(item)) {
            chunks.push(item);
          } else {
            raiseBadarg();
          }
        } else if (Type.isInteger(item)) {
          const value = Type.integerToBigInt(item);

          if (value < 0n || value > 255n) {
            raiseBadarg();
          }

          const segment = Type.bitstringSegment(item, {
            type: "integer",
            size: Type.integer(8),
            unit: 1n,
            endianness: "big",
          });

          chunks.push(Bitstring.fromSegmentWithIntegerValue(segment));
        } else if (Type.isBinary(item)) {
          chunks.push(item);
        } else if (Type.isList(item)) {
          collect(item);
        } else {
          raiseBadarg();
        }
      }
    };

    collect(ioList);

    return Bitstring.concat(chunks);
  },
  // End list_to_binary/1
  // Deps: []

  // Note: due to practical reasons the behaviour of the client version is inconsistent with the server version.
  // The client version works exactly the same as list_to_atom/1.
  // Start list_to_existing_atom/1
  "list_to_existing_atom/1": (codePoints) => {
    try {
      return Erlang["list_to_atom/1"](codePoints);
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "erlang", "list_to_existing_atom", [
          codePoints,
        ]);
      }

      throw error;
    }
  },
  // End list_to_existing_atom/1
  // Deps: [:erlang.list_to_atom/1]

  // Start list_to_float/1
  "list_to_float/1": (list) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "list_to_float", [list]);
    };

    if (!Type.isProperList(list)) {
      raiseBadarg();
    }

    const codes = [];

    for (const code of Type.listItems(list)) {
      if (!Type.isInteger(code)) {
        raiseBadarg();
      }

      codes.push(Type.integerToNumber(code));
    }

    const text = String.fromCharCode(...codes);
    const floatRegex = /^[+-]?\d+\.\d+([eE][+-]?\d+)?$/;

    if (!floatRegex.test(text)) {
      raiseBadarg();
    }

    const value = Number(text);

    if (!Number.isFinite(value)) {
      raiseBadarg();
    }

    return Type.float(value);
  },
  // End list_to_float/1
  // Deps: []

  // Start list_to_integer/1
  "list_to_integer/1": (list) => {
    try {
      return Erlang["list_to_integer/2"](list, Type.integer(10n));
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "erlang", "list_to_integer", [
          list,
        ]);
      }

      throw error;
    }
  },
  // End list_to_integer/1
  // Deps: [:erlang.list_to_integer/2]

  // Start list_to_integer/2
  "list_to_integer/2": (list, base) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "list_to_integer", [
        list,
        base,
      ]);
    };

    if (!Type.isList(list)) {
      raiseBadarg();
    }

    if (!Type.isProperList(list)) {
      raiseBadarg();
    }

    if (
      !Type.isInteger(base) ||
      Type.integerToBigInt(base) < 2n ||
      Type.integerToBigInt(base) > 36n
    ) {
      raiseBadarg();
    }

    if (Type.isEmptyList(list)) {
      raiseBadarg();
    }

    const codes = [];

    // TODO: consider - use isCharlist() helper instead when it's implemented
    for (const code of Type.listItems(list)) {
      if (!Type.isInteger(code)) {
        raiseBadarg();
      }

      codes.push(Type.integerToNumber(code));
    }

    const str = String.fromCharCode(...codes);
    const baseNum = Type.integerToNumber(base);
    const strLower = str.toLowerCase();
    let validPattern;

    if (baseNum <= 10) {
      const maxDigit = baseNum - 1;
      validPattern = new RegExp(`^[+-]?[0-${maxDigit}]+$`);
    } else {
      const maxLetter = String.fromCharCode(97 + baseNum - 11);
      validPattern = new RegExp(`^[+-]?[0-9a-${maxLetter}]+$`);
    }

    if (!validPattern.test(strLower)) {
      raiseBadarg();
    }

    // Parse the string to BigInt manually to avoid precision loss with parseInt
    const bigBase = BigInt(baseNum);
    let result = 0n;
    let sign = 1n;
    let startIndex = 0;

    if (strLower[0] === "-") {
      sign = -1n;
      startIndex = 1;
    } else if (strLower[0] === "+") {
      startIndex = 1;
    }

    for (let i = startIndex; i < strLower.length; i++) {
      const char = strLower[i];

      const digitValue =
        char >= "0" && char <= "9"
          ? BigInt(char.charCodeAt(0) - 48) // '0' is 48, so '0' becomes 0
          : BigInt(char.charCodeAt(0) - 87); // 'a' is 97, so 'a' becomes 10

      result = result * bigBase + digitValue;
    }

    return Type.integer(sign * result);
  },
  // End list_to_integer/2
  // Deps: []

  // Start list_to_pid/1
  "list_to_pid/1": (codePoints) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "list_to_pid", [
        codePoints,
      ]);
    };

    if (!Type.isProperList(codePoints)) {
      raiseBadarg();
    }

    // The BEAM reads at most 64 characters: three 64-bit numbers and the punctuation
    if (Type.listLength(codePoints) > 64) {
      raiseBadarg();
    }

    const segments = [];

    for (const item of Type.listItems(codePoints)) {
      if (
        !Type.isInteger(item) ||
        !Bitstring.isUnicodeScalarValue(Type.integerToBigInt(item))
      ) {
        raiseBadarg();
      }

      segments.push(Type.bitstringSegment(item, {type: "utf8"}));
    }

    const regex = /^<([0-9]+)\.([0-9]+)\.([0-9]+)>$/;
    const matches = Bitstring.toText(Type.bitstring(segments)).match(regex);

    if (matches === null) {
      raiseBadarg();
    }

    // The BEAM reads each number into 64 bits, so larger ones wrap around
    const [localIncarnationId, id, serial] = matches
      .slice(1)
      .map((digits) => BigInt.asUintN(64, BigInt(digits)));

    const pidInfo = ERTS.nodeTable.getNodeAndCreation(
      Number(localIncarnationId),
    );

    if (pidInfo === null) {
      raiseBadarg();
    }

    // The BEAM limits only the numbers of its own PIDs: 28 bits for the ID, 32 bits for the serial
    if (
      localIncarnationId === 0n &&
      (id > 0xfffffffn || serial > 0xffffffffn)
    ) {
      raiseBadarg();
    }

    // The numbers of another node's PID are cut to 32 bits instead
    return Type.pid(pidInfo.node, [
      Number(BigInt.asUintN(32, id)),
      Number(BigInt.asUintN(32, serial)),
      pidInfo.creation,
    ]);
  },
  // End list_to_pid/1
  // Deps: []

  // Start list_to_ref/1
  "list_to_ref/1": (codePoints) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "list_to_ref", [
        codePoints,
      ]);
    };

    if (!Type.isProperList(codePoints)) {
      raiseBadarg();
    }

    // The BEAM reads at most 71 characters
    if (Type.listLength(codePoints) > 71) {
      raiseBadarg();
    }

    const segments = [];

    for (const item of Type.listItems(codePoints)) {
      if (
        !Type.isInteger(item) ||
        !Bitstring.isUnicodeScalarValue(Type.integerToBigInt(item))
      ) {
        raiseBadarg();
      }

      segments.push(Type.bitstringSegment(item, {type: "utf8"}));
    }

    // A reference has 1 to 5 ID words.
    const regex = /^#Ref<([0-9]+)((?:\.[0-9]+){1,5})>$/;

    const matches = Bitstring.toText(Type.bitstring(segments)).match(regex);

    if (matches === null) {
      raiseBadarg();
    }

    // The BEAM reads each number into 64 bits, so larger ones wrap around
    const numbers = `${matches[1]}${matches[2]}`
      .split(".")
      .map((digits) => Number(BigInt.asUintN(64, BigInt(digits))));

    // For its own references the BEAM also limits the last number to 18 bits, and the low 16 bits
    // of the one before it to its scheduler count. The browser's own references use all 32 bits of
    // both, so those limits would refuse the text ref_to_list/1 gives for them.
    if (numbers.some((number) => number > 0xffffffff)) {
      raiseBadarg();
    }

    const [localIncarnationId, ...words] = numbers;

    // The idWords in the string representation are in reversed order
    const idWords = words.reverse();

    const refInfo = ERTS.nodeTable.getNodeAndCreation(localIncarnationId);

    if (refInfo === null) {
      raiseBadarg();
    }

    const isOwn =
      refInfo.node === ERTS.nodeTable.CLIENT_NODE && refInfo.creation === 0;

    // The BEAM's own references have 3 ID words. It also reads 5, for aliases, and keeps the
    // first 3 of them when there's no such alias. The browser has no aliases.
    if (isOwn && idWords.length !== 3 && idWords.length !== 5) {
      raiseBadarg();
    }

    return Type.reference(
      refInfo.node,
      refInfo.creation,
      isOwn ? idWords.slice(0, 3) : idWords,
    );
  },
  // End list_to_ref/1
  // Deps: []

  // Start list_to_tuple/1
  "list_to_tuple/1": (list) => {
    if (!Type.isProperList(list)) {
      Interpreter.raiseBifError("badarg", "erlang", "list_to_tuple", [list]);
    }
    return Type.tuple(Type.listToArray(list));
  },
  // End list_to_tuple/1
  // Deps: []

  // Start localtime/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "localtime/0": () => {
    return Erlang["universaltime_to_localtime/1"](Erlang["universaltime/0"]());
  },
  // End localtime/0
  // Deps: [:erlang.universaltime/0, :erlang.universaltime_to_localtime/1]

  // Start localtime_to_universaltime/1
  // See: docs/erlang_time_functions_porting_strategy.md
  "localtime_to_universaltime/1": (datetime) => {
    // Checked here so that the error carries the args of this function, not
    // those of localtime_to_universaltime/2.
    if (Erlang["_parse_datetime/2"](datetime, 1902) === null) {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "localtime_to_universaltime",
        [datetime],
      );
    }

    return Erlang["localtime_to_universaltime/2"](
      datetime,
      Type.atom("undefined"),
    );
  },
  // End localtime_to_universaltime/1
  // Deps: [:erlang._parse_datetime/2, :erlang.localtime_to_universaltime/2]

  // Ports ERTS's local_to_univ, which calls the C function mktime. The search
  // for the DST state follows mktime from glibc 2.37+, since servers usually run
  // Linux.
  //
  // The second argument says how to read the local time:
  // - undefined: as JS Date resolves it, whether that's DST or not
  // - true: as DST, so in winter it's converted with the summer offset
  // - false: as standard time, so in summer it's converted with the winter
  //   offset
  //
  // true and false count only if the time zone has the wanted state within
  // about 7 years 3 months of the given time. Otherwise the flag is ignored and
  // the result is the same as for undefined. E.g. Asia/Tokyo last had DST in
  // 1951, so "noon in DST" makes no sense there in 2026.
  //
  // This differs on purpose from the server in two cases:
  // - When the search finds nothing, glibc guesses that DST is one hour ahead
  //   of standard time. That would give a DST time in a zone that has no DST
  //   around that date.
  // - ERTS reads every time as standard time when the C library says that the
  //   zone has no DST. On Linux that follows the zone's current rule once a
  //   current time has been converted, so in zones without DST today, past DST
  //   dates can come out an hour off, e.g. 2022-07-01 in America/Mexico_City or
  //   2009-07-01 in Europe/Moscow. calendar:local_time_to_universal_time_dst/1
  //   then returns [] for them, as if those local times never existed. Here
  //   they give the true answer, for undefined too.
  //
  // Other known differences from the server:
  // - true and false can be off, usually by an hour, when a zone changed its
  //   standard offset or had DST all year, e.g. Europe/Warsaw in 1941,
  //   Europe/Moscow in 2011, Europe/Istanbul in 2016. Such a change can look like
  //   DST, and the search can land on it from nearby years, so those are affected
  //   too, not only the year of the change.
  // - true and false can be wrong in zones where the tz database treats the
  //   period with the lower offset as DST (Europe/Dublin in winter,
  //   Africa/Casablanca in Ramadan).
  // - A local time skipped by a standard offset change, e.g. 2011-03-27 02:30 in
  //   Europe/Moscow, is converted with the offset from before the change, while
  //   the server can raise badarg.
  // - For a local time that happens twice, undefined gives the earlier instant,
  //   while the server's pick depends on its platform.
  // - The browser and the server can have different time zone data.
  // Start localtime_to_universaltime/2
  // See: docs/erlang_time_functions_porting_strategy.md
  "localtime_to_universaltime/2": (datetime, isDstFlag) => {
    const parts = Erlang["_parse_datetime/2"](datetime, 1902);

    const flag = Type.isAtom(isDstFlag) ? Type.atomToString(isDstFlag) : null;

    if (parts === null || !["true", "false", "undefined"].includes(flag)) {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "localtime_to_universaltime",
        [datetime, isDstFlag],
      );
    }

    const [year, month, day, hour, minute, second] = parts.map(Number);

    // JS Date stops at year 275760, so far years are moved into 9600..9999 by
    // a multiple of 400. The Gregorian calendar repeats every 400 years, down
    // to the weekdays, so the time zone's current rule gives the same offset.
    const yearShift = year >= 10000 ? Math.floor((year - 9600) / 400) * 400 : 0;

    const dateArgs = [year - yearShift, month - 1, day, hour, minute, second];

    // All instants and offsets below are in milliseconds.
    const wallTime = Date.UTC(...dateArgs);

    // JS resolves a local time that happens twice to the earlier instant, and
    // a skipped one with the offset from before the transition.
    const resolvedInstant = new Date(...dateArgs).getTime();

    const offsetAt = (instant) => {
      const date = new Date(instant);

      // getTimezoneOffset() can't be used, since it returns minutes and local
      // mean time offsets have seconds.
      return (
        Date.UTC(
          date.getFullYear(),
          date.getMonth(),
          date.getDate(),
          date.getHours(),
          date.getMinutes(),
          date.getSeconds(),
        ) - instant
      );
    };

    const januaryAndJulyOffsets = (localYear) => [
      offsetAt(new Date(localYear, 0, 1).getTime()),
      offsetAt(new Date(localYear, 6, 1).getTime()),
    ];

    // JS has no DST flag, so it's derived from the offsets: the lower one of
    // January 1 and July 1 is taken as that year's standard offset, and anything
    // above it as DST. Checking both dates covers both hemispheres.
    const isDstAt = (instant) =>
      offsetAt(instant) >
      Math.min(...januaryAndJulyOffsets(new Date(instant).getFullYear()));

    // Looks for the nearest instant with the wanted DST state, the same way as
    // glibc's mktime. Returns null if there is none within the search window.
    const findInstantWithDst = (isDst) => {
      if (isDstAt(resolvedInstant) === isDst) {
        return resolvedInstant;
      }

      // 601200 seconds is the shortest DST period that glibc found in the tz
      // database (America/Recife in 2000), so the steps can't jump over one.
      const stride = 601_200_000;

      // glibc's search window is 457243209 seconds, the longest period in the tz
      // database without a change of the DST state next to a DST difference
      // other than one hour (America/Cambridge_Bay, 1965 to 1980). The search
      // goes both ways, so each way covers half of it, about 7 years 3 months.
      // The extra stride prevents stopping just short of that.
      const maxDelta = 457_243_209_000 / 2 + stride;

      for (let delta = stride; delta < maxDelta; delta += stride) {
        for (const instant of [
          resolvedInstant - delta,
          resolvedInstant + delta,
        ]) {
          if (isDstAt(instant) === isDst) {
            return instant;
          }
        }
      }

      return null;
    };

    const resolveWithDst = (isDst) => {
      const instant = findInstantWithDst(isDst);

      // The zone doesn't have the wanted state around that date, so the flag
      // makes no sense and is ignored.
      if (instant === null) {
        return resolvedInstant;
      }

      // The found instant only provides the offset, the local time stays as
      // given.
      return wallTime - offsetAt(instant);
    };

    const result = new Date(
      flag === "undefined" ? resolvedInstant : resolveWithDst(flag === "true"),
    );

    return Type.tuple([
      Type.tuple([
        Type.integer(result.getUTCFullYear() + yearShift),
        Type.integer(result.getUTCMonth() + 1), // JavaScript months are 0-indexed
        Type.integer(result.getUTCDate()),
      ]),
      Type.tuple([
        Type.integer(result.getUTCHours()),
        Type.integer(result.getUTCMinutes()),
        Type.integer(result.getUTCSeconds()),
      ]),
    ]);
  },
  // End localtime_to_universaltime/2
  // Deps: [:erlang._parse_datetime/2]

  // Start make_fun/3
  "make_fun/3": (module, functionName, arity) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "make_fun", [
        module,
        functionName,
        arity,
      ]);
    };

    if (!Type.isAtom(module)) {
      raiseBadarg();
    }

    if (!Type.isAtom(functionName)) {
      raiseBadarg();
    }

    if (!Type.isInteger(arity)) {
      raiseBadarg();
    }

    const arityBigInt = Type.integerToBigInt(arity);

    if (arityBigInt < 0n) {
      raiseBadarg();
    }

    if (arityBigInt > 255n) {
      raiseBadarg();
    }

    const arityValue = Number(arityBigInt);

    return Interpreter.buildFunctionCapture(module, functionName, arityValue);
  },
  // End make_fun/3
  // Deps: []

  // Start make_ref/0
  "make_ref/0": () => {
    return ERTS.uniqueReference();
  },
  // End make_ref/0
  // Deps: []

  // Start make_tuple/2
  "make_tuple/2": (arity, value) => {
    // The Erlang implementation says that the index is out of range even when it is not an integer
    if (!Type.isInteger(arity) || Type.integerToBigInt(arity) < 0n) {
      Interpreter.raiseBifError("badarg", "erlang", "make_tuple", [
        arity,
        value,
      ]);
    }

    const data = Array(Type.integerToNumber(arity)).fill(value);

    return Type.tuple(data);
  },
  // End make_tuple/2
  // Deps: []

  // Start map_get/2
  "map_get/2": (key, map) => {
    return Erlang_Maps["get/2"](key, map);
  },
  // End map_get/2
  // Deps: [:maps.get/2]

  // Start map_size/1
  "map_size/1": (map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "erlang", "map_size", [map]);
    }

    return Type.integer(Type.mapSize(map));
  },
  // End map_size/1
  // Deps: []

  // Start max/2
  "max/2": (term1, term2) => {
    switch (Interpreter.compareTerms(term1, term2)) {
      case -1:
        return term2;

      case 0:
        return term1;

      case 1:
        return term1;
    }
  },
  // End max/2
  // Deps: []

  // Start min/2
  "min/2": (term1, term2) => {
    switch (Interpreter.compareTerms(term1, term2)) {
      case -1:
        return term1;

      case 0:
        return term1;

      case 1:
        return term2;
    }
  },
  // End min/2
  // Deps: []

  // Start monotonic_time/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "monotonic_time/0": () => {
    // performance.now() returns milliseconds with sub-ms precision.
    // We convert to nanoseconds (multiply by 1_000_000).
    //
    // MAX_SAFE_INTEGER == 9_007_199_254_740_991
    // MAX_SAFE_INTEGER / 1_000_000 ≈ 9_007_199_254 ms ≈ 104 days.
    // Beyond that, ms * 1_000_000 exceeds MAX_SAFE_INTEGER and loses precision.
    //
    // Fast path: direct multiplication when safely within bounds.
    // Safe path: split whole/fractional parts to avoid large float multiplication.
    const ms = performance.now();

    if (ms < 9_007_199_254) {
      return Type.integer(BigInt(Math.round(ms * 1_000_000)));
    }

    const msWhole = Math.trunc(ms);

    return Type.integer(
      BigInt(msWhole) * 1_000_000n +
        BigInt(Math.round((ms - msWhole) * 1_000_000)),
    );
  },
  // End monotonic_time/0
  // Deps: []

  // Start monotonic_time/1
  // See: docs/erlang_time_functions_porting_strategy.md
  "monotonic_time/1": (unit) => {
    // TODO: unit is validated twice - here (for correct arg index in error message)
    // and in convert_time_unit/3. This could be optimized in the future.
    if (!Erlang["_is_valid_time_unit/1"](unit)) {
      Interpreter.raiseBifError("badarg", "erlang", "monotonic_time", [unit]);
    }
    const nativeTime = Erlang["monotonic_time/0"]();

    return Erlang["convert_time_unit/3"](nativeTime, Type.atom("native"), unit);
  },
  // End monotonic_time/1
  // Deps: [:erlang._is_valid_time_unit/1, :erlang.convert_time_unit/3, :erlang.monotonic_time/0]

  // Start node/0
  "node/0": () => {
    return Type.atom(ERTS.nodeTable.CLIENT_NODE);
  },
  // End node/0
  // Deps: []

  // Start not/1
  "not/1": (term) => {
    if (!Type.isBoolean(term)) {
      Interpreter.raiseBifError("badarg", "erlang", "not", [term]);
    }

    return Type.boolean(Type.atomToString(term) == "true" ? false : true);
  },
  // End not/1
  // Deps: []

  // Start or/2
  "or/2": (left, right) => {
    if (!Type.isBoolean(left) || !Type.isBoolean(right)) {
      Interpreter.raiseBifError("badarg", "erlang", "or", [left, right]);
    }

    return Type.boolean(
      Type.atomToString(left) == "true" || Type.atomToString(right) == "true",
    );
  },
  // End or/2
  // Deps: []

  // Start pid_to_list/1
  "pid_to_list/1": (pid) => {
    if (!Type.isPid(pid)) {
      Interpreter.raiseBifError("badarg", "erlang", "pid_to_list", [pid]);
    }

    const [id, serial, creation] = pid.segments;

    const localIncarnationId = ERTS.nodeTable.getLocalIncarnationId(
      pid.node,
      creation,
    );

    const pidText = `<${localIncarnationId}.${id}.${serial}>`;

    return Bitstring.toCodepoints(Type.bitstring(pidText));
  },
  // End pid_to_list/1
  // Deps: []

  // Start posixtime_to_universaltime/1
  "posixtime_to_universaltime/1": (posixtime) => {
    if (!Type.isInteger(posixtime)) {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "posixtime_to_universaltime",
        [posixtime],
      );
    }

    const time = Type.integerToBigInt(posixtime);

    // ERTS takes the argument as a signed 64-bit integer.
    if (time < -(2n ** 63n) || time > 2n ** 63n - 1n) {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "posixtime_to_universaltime",
        [posixtime],
      );
    }

    // ERTS seconds_to_univ/2. BigInt division truncates toward zero like
    // C integer division, so the steps match ERTS for negative values too.
    let days = time / 86400n;
    let secs = time % 86400n;

    if (secs < 0n) {
      days -= 1n;
      secs += 86400n;
    }

    days += 719468n;

    let y = (10000n * days + 14780n) / 3652425n;
    let tmp = days - (365n * y + y / 4n - y / 100n + y / 400n);

    if (tmp < 0n) {
      y -= 1n;
      tmp = days - (365n * y + y / 4n - y / 100n + y / 400n);
    }

    const mi = (100n * tmp + 52n) / 3060n;
    const month = ((mi + 2n) % 12n) + 1n;
    const year = y + (mi + 2n) / 12n;
    const day = tmp - (mi * 306n + 5n) / 10n + 1n;

    const hour = secs / 3600n;
    const minute = (secs % 3600n) / 60n;
    const second = secs % 60n;

    return Type.tuple([
      Type.tuple([Type.integer(year), Type.integer(month), Type.integer(day)]),
      Type.tuple([
        Type.integer(hour),
        Type.integer(minute),
        Type.integer(second),
      ]),
    ]);
  },
  // End posixtime_to_universaltime/1
  // Deps: []

  // Start raise/3
  "raise/3": (kind, reason, stacktrace) => {
    if (
      !Type.isAtom(kind) ||
      !["error", "exit", "throw"].includes(Type.atomToString(kind))
    ) {
      return Type.atom("badarg");
    }

    // A stacktrace entry is either {module, function, arity_or_args, location}
    // with atom module and function, or {fun, arity_or_args, location}. Only
    // these shapes are validated - the arity_or_args slot and the location's
    // content are accepted as given, mirroring the BEAM.
    const isValidEntry = (entry) => {
      if (!Type.isTuple(entry)) {
        return false;
      }

      const elems = Type.tupleToArray(entry);

      if (elems.length === 4) {
        return (
          Type.isAtom(elems[0]) &&
          Type.isAtom(elems[1]) &&
          Type.isList(elems[3])
        );
      }

      if (elems.length === 3) {
        return Type.isAnonymousFunction(elems[0]) && Type.isList(elems[2]);
      }

      return false;
    };

    if (!Type.isProperList(stacktrace)) {
      return Type.atom("badarg");
    }

    for (const entry of Type.listItems(stacktrace)) {
      if (!isValidEntry(entry)) {
        return Type.atom("badarg");
      }
    }

    const error = new HologramBoxedError(reason, kind);

    // The given boxed trace replaces the construction-time snapshot verbatim,
    // matching the BEAM - this is what makes reraise preserve traces. The
    // struct and message re-derive against it, since they may read its top
    // frame and the message shows it.
    error.stacktrace = stacktrace;
    error.rederive(stacktrace);

    throw error;
  },
  // End raise/3
  // Deps: []

  // Start ref_to_list/1
  "ref_to_list/1": (reference) => {
    if (!Type.isReference(reference)) {
      Interpreter.raiseBifError("badarg", "erlang", "ref_to_list", [reference]);
    }

    const localIncarnationId = ERTS.nodeTable.getLocalIncarnationId(
      reference.node,
      reference.creation,
    );

    return Type.charlist(
      `#Ref<${localIncarnationId}.${reference.idWords.toReversed().join(".")}>`,
    );
  },
  // End ref_to_list/1
  // Deps: []

  // Start rem/2
  "rem/2": (integer1, integer2) => {
    if (
      !Type.isInteger(integer1) ||
      !Type.isInteger(integer2) ||
      Type.integerToNumber(integer2) === 0
    ) {
      Interpreter.raiseBifError("badarith", "erlang", "rem", [
        integer1,
        integer2,
      ]);
    }

    // The result has the same sign as the dividend (integer1), like Erlang's rem
    return Type.integerRem(integer1, integer2);
  },
  // End rem/2
  // Deps: []

  // Start round/1
  "round/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "erlang", "round", [number]);
    }

    if (Type.isInteger(number)) {
      return number;
    }

    // Erlang rounds half away from zero (5.5 -> 6, -5.5 -> -6)
    // JavaScript Math.round rounds half toward positive infinity (5.5 -> 6, -5.5 -> -5)
    // Use sign * round(abs) to get correct behavior
    // Adding 0 converts -0 to 0
    const value = Type.floatToNumber(number);
    return Type.integer(Math.sign(value) * Math.round(Math.abs(value)) + 0);
  },
  // End round/1
  // Deps: []

  // Start setelement/3
  "setelement/3": (index, tuple, value) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "setelement", [
        index,
        tuple,
        value,
      ]);
    };

    if (!Type.isInteger(index)) {
      raiseBadarg();
    }

    if (!Type.isTuple(tuple)) {
      raiseBadarg();
    }

    const indexValue = Type.integerToBigInt(index);

    if (indexValue <= 0n || indexValue > Type.tupleSize(tuple)) {
      raiseBadarg();
    }

    // Compiled set_tuple_element changes the result in place, so it must always be a fresh tuple.
    const data = [...Type.tupleToArray(tuple)];
    // The tuple index is one-based, so we need to compensate
    data[Number(indexValue) - 1] = value;

    return Type.tuple(data);
  },
  // End setelement/3
  // Deps: []

  // Start split_binary/2
  "split_binary/2": (binary, position) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "split_binary", [
        binary,
        position,
      ]);
    };

    if (!Type.isBinary(binary)) {
      raiseBadarg();
    }

    if (!Type.isInteger(position)) {
      raiseBadarg();
    }

    if (Type.integerToBigInt(position) < 0n) {
      raiseBadarg();
    }

    const pos = Type.integerToNumber(position);
    const totalBytes = Type.integerToNumber(Erlang["byte_size/1"](binary));

    if (pos > totalBytes) {
      raiseBadarg();
    }

    // If position is 0, first part is empty binary
    if (pos === 0) {
      return Type.tuple([Type.bitstring(""), binary]);
    }

    // If position equals total size, second part is empty binary
    if (pos === totalBytes) {
      return Type.tuple([binary, Type.bitstring("")]);
    }

    // Split the binary using takeChunk
    // First part: from start to position (pos bytes)
    const firstPart = Bitstring.takeChunk(binary, 0, pos * 8);

    // Second part: from position to end
    const secondPart = Bitstring.takeChunk(
      binary,
      pos * 8,
      (totalBytes - pos) * 8,
    );

    return Type.tuple([firstPart, secondPart]);
  },
  // End split_binary/2
  // Deps: [:erlang.byte_size/1]

  // Start system_info/1
  // TODO: support the remaining system info items.
  "system_info/1": (item) => {
    if (Type.isAtom(item)) {
      switch (Type.atomToString(item)) {
        // Byte order of JS typed arrays on all supported platforms
        case "endian":
          return Type.atom("little");

        // The newest Erlang/OTP release the client runtime emulates
        case "otp_release":
          return Type.charlist("29");
      }

      throw new HologramInterpreterError(
        `the ${Interpreter.inspect(item)} system info item is not yet implemented in Hologram`,
      );
    }

    Interpreter.raiseBifError("badarg", "erlang", "system_info", [item]);
  },
  // End system_info/1
  // Deps: []

  // Start system_time/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "system_time/0": () => {
    // Delegates to :os.system_time/0 because in our JS environment there is no
    // Erlang time correction, so OS system time and Erlang system time are identical.
    return Erlang_Os["system_time/0"]();
  },
  // End system_time/0
  // Deps: [:os.system_time/0]

  // Start system_time/1
  // See: docs/erlang_time_functions_porting_strategy.md
  "system_time/1": (unit) => {
    // Delegates to :os.system_time/1 because in our JS environment there is no
    // Erlang time correction, so OS system time and Erlang system time are identical.
    return Erlang_Os["system_time/1"](unit);
  },
  // End system_time/1
  // Deps: [:os.system_time/1]

  // Start term_to_binary/1
  "term_to_binary/1": (term) => {
    return Bitstring.fromBytes(Erlang["_encode_external_term/2"](term, {}));
  },
  // End term_to_binary/1
  // Deps: [:erlang._encode_external_term/2]

  // Start term_to_binary/2
  "term_to_binary/2": (term, opts) => {
    const VERSION_MAGIC = 131;
    const COMPRESSED = 80;

    // The version byte, the COMPRESSED tag and the payload size.
    const COMPRESSED_HEADER_SIZE = 6;

    const DEFAULT_COMPRESSION_LEVEL = 6;
    const MAX_COMPRESSION_LEVEL = 9;
    const MAX_MINOR_VERSION = 2;

    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "term_to_binary", [
        term,
        opts,
      ]);
    };

    const parseNumber = (value, max) => {
      if (!Type.isInteger(value)) {
        raiseBadarg();
      }

      const number = Type.integerToBigInt(value);

      if (number < 0n || number > BigInt(max)) {
        raiseBadarg();
      }

      return Number(number);
    };

    if (!Type.isProperList(opts)) {
      raiseBadarg();
    }

    let level = 0;
    let minorVersion = MAX_MINOR_VERSION;
    let deterministic = false;
    let local = false;

    // A repeated option overrides the earlier one.
    for (const opt of Type.listItems(opts)) {
      if (Interpreter.isStrictlyEqual(opt, Type.atom("compressed"))) {
        level = DEFAULT_COMPRESSION_LEVEL;
      } else if (Interpreter.isStrictlyEqual(opt, Type.atom("deterministic"))) {
        deterministic = true;
      } else if (Interpreter.isStrictlyEqual(opt, Type.atom("local"))) {
        local = true;
      } else if (Type.isTuple(opt) && Type.tupleSize(opt) === 2) {
        const [key, value] = Type.tupleToArray(opt);

        if (Interpreter.isStrictlyEqual(key, Type.atom("compressed"))) {
          level = parseNumber(value, MAX_COMPRESSION_LEVEL);
        } else if (
          Interpreter.isStrictlyEqual(key, Type.atom("minor_version"))
        ) {
          minorVersion = parseNumber(value, MAX_MINOR_VERSION);
        } else {
          raiseBadarg();
        }
      } else {
        raiseBadarg();
      }
    }

    if (deterministic && local) {
      raiseBadarg();
    }

    const encoded = Erlang["_encode_external_term/2"](term, {
      minorVersion,
      deterministic,
      local,
    });

    if (level === 0) {
      return Bitstring.fromBytes(encoded);
    }

    // The shortest zlib stream is 8 bytes: a 2-byte header, an empty block and a 4-byte checksum.
    // A shorter term would only grow, so it isn't compressed at all.
    if (COMPRESSED_HEADER_SIZE + 8 > encoded.length) {
      return Bitstring.fromBytes(encoded);
    }

    const payload = encoded.subarray(1);
    const stream = Erlang_Zlib["_deflate/2"](payload, level);

    // As in OTP, the term stays uncompressed when compressing it would make it larger.
    if (COMPRESSED_HEADER_SIZE + stream.length > encoded.length) {
      return Bitstring.fromBytes(encoded);
    }

    // Format: 131 | 80 | PayloadSize (uint32 BE) | zlib stream.
    const compressed = new Uint8Array(COMPRESSED_HEADER_SIZE + stream.length);
    compressed[0] = VERSION_MAGIC;
    compressed[1] = COMPRESSED;
    new DataView(compressed.buffer).setUint32(2, payload.length);
    compressed.set(stream, COMPRESSED_HEADER_SIZE);

    return Bitstring.fromBytes(compressed);
  },
  // End term_to_binary/2
  // Deps: [:erlang._encode_external_term/2, :zlib._deflate/2]

  // Start throw/1
  "throw/1": (value) => {
    Interpreter.raiseFromCaller("throw", value);
  },
  // End throw/1
  // Deps: []

  // Start time/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "time/0": () => {
    return Type.tupleGet(Erlang["localtime/0"](), 1);
  },
  // End time/0
  // Deps: [:erlang.localtime/0]

  // Start time_offset/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "time_offset/0": () => {
    // Uses :os.system_time/0 directly because in our JS environment there is no
    // Erlang time correction, so OS system time and Erlang system time are identical.
    const systemTime = Erlang_Os["system_time/0"]();

    const monotonicTime = Erlang["monotonic_time/0"]();

    return Type.integer(
      Type.integerToBigInt(systemTime) - Type.integerToBigInt(monotonicTime),
    );
  },
  // End time_offset/0
  // Deps: [:erlang.monotonic_time/0, :os.system_time/0]

  // Start time_offset/1
  // See: docs/erlang_time_functions_porting_strategy.md
  "time_offset/1": (unit) => {
    // TODO: unit is validated twice - here (for correct arg index in error message)
    // and in convert_time_unit/3. This could be optimized in the future.
    if (!Erlang["_is_valid_time_unit/1"](unit)) {
      Interpreter.raiseBifError("badarg", "erlang", "time_offset", [unit]);
    }
    const nativeTime = Erlang["time_offset/0"]();

    return Erlang["convert_time_unit/3"](nativeTime, Type.atom("native"), unit);
  },
  // End time_offset/1
  // Deps: [:erlang._is_valid_time_unit/1, :erlang.convert_time_unit/3, :erlang.time_offset/0]

  // Start timestamp/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "timestamp/0": () => {
    // The OS system time is never negative here, so BigInt division
    // (truncating) equals floor division.
    const microseconds =
      Type.integerToBigInt(Erlang_Os["system_time/0"]()) / 1000n;

    return Type.tuple([
      Type.integer(microseconds / 1_000_000_000_000n),
      Type.integer((microseconds / 1_000_000n) % 1_000_000n),
      Type.integer(microseconds % 1_000_000n),
    ]);
  },
  // End timestamp/0
  // Deps: [:os.system_time/0]

  // Start tl/1
  "tl/1": (list) => {
    if (!Type.isList(list) || Type.isEmptyList(list)) {
      Interpreter.raiseBifError("badarg", "erlang", "tl", [list]);
    }

    return Type.listTail(list);
  },
  // End tl/1
  // Deps: []

  // Start trunc/1
  "trunc/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "erlang", "trunc", [number]);
    }

    if (Type.isFloat(number)) {
      // Erlang :erlang.trunc/1 converts -0 to 0 while JavaScript Math.trunc() does not
      return Type.integer(Math.trunc(Type.floatToNumber(number)) + 0);
    }

    return number;
  },
  // End trunc/1
  // Deps: []

  // Start tuple_size/1
  "tuple_size/1": (tuple) => {
    if (!Type.isTuple(tuple)) {
      Interpreter.raiseBifError("badarg", "erlang", "tuple_size", [tuple]);
    }

    return Type.integer(Type.tupleSize(tuple));
  },
  // End tuple_size/1
  // Deps: []

  // Start tuple_to_list/1
  "tuple_to_list/1": (tuple) => {
    if (!Type.isTuple(tuple)) {
      Interpreter.raiseBifError("badarg", "erlang", "tuple_to_list", [tuple]);
    }

    return Type.list(Type.tupleToArray(tuple));
  },
  // End tuple_to_list/1
  // Deps: []

  // Start unique_integer/0
  "unique_integer/0": () => {
    return Type.integer(ERTS.uniqueIntegerSequence.next());
  },
  // End unique_integer/0
  // Deps: []

  // Start unique_integer/1
  // Simplified: always returns monotonic, positive integers regardless of modifiers.
  "unique_integer/1": (modifierList) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "unique_integer", [
        modifierList,
      ]);
    };

    if (!Type.isList(modifierList)) {
      raiseBadarg();
    }

    if (!Type.isProperList(modifierList)) {
      raiseBadarg();
    }

    const validModifiers = ["monotonic", "positive"];

    for (const modifier of Type.listItems(modifierList)) {
      if (
        !Type.isAtom(modifier) ||
        !validModifiers.includes(Type.atomToString(modifier))
      ) {
        raiseBadarg();
      }
    }

    return Erlang["unique_integer/0"]();
  },
  // End unique_integer/1
  // Deps: [:erlang.unique_integer/0]

  // Start universaltime/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "universaltime/0": () => {
    // The OS system time is never negative here, so BigInt division
    // (truncating) equals floor division.
    const seconds =
      Type.integerToBigInt(Erlang_Os["system_time/0"]()) / 1_000_000_000n;

    return Erlang["posixtime_to_universaltime/1"](Type.integer(seconds));
  },
  // End universaltime/0
  // Deps: [:erlang.posixtime_to_universaltime/1, :os.system_time/0]

  // Start universaltime_to_localtime/1
  // See: docs/erlang_time_functions_porting_strategy.md
  "universaltime_to_localtime/1": (datetime) => {
    const parts = Erlang["_parse_datetime/2"](datetime, 1902);

    if (parts === null) {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "universaltime_to_localtime",
        [datetime],
      );
    }

    const [year, month, day, hour, minute, second] = parts.map(Number);

    // JS Date stops at year 275760, so far years are moved into 9600..9999 by
    // a multiple of 400. The Gregorian calendar repeats every 400 years, down
    // to the weekdays, so the time zone's current rule gives the same offset.
    const yearShift = year >= 10000 ? Math.floor((year - 9600) / 400) * 400 : 0;

    const instant = new Date(
      Date.UTC(year - yearShift, month - 1, day, hour, minute, second),
    );

    return Type.tuple([
      Type.tuple([
        Type.integer(instant.getFullYear() + yearShift),
        Type.integer(instant.getMonth() + 1), // JavaScript months are 0-indexed
        Type.integer(instant.getDate()),
      ]),
      Type.tuple([
        Type.integer(instant.getHours()),
        Type.integer(instant.getMinutes()),
        Type.integer(instant.getSeconds()),
      ]),
    ]);
  },
  // End universaltime_to_localtime/1
  // Deps: [:erlang._parse_datetime/2]

  // Start universaltime_to_posixtime/1
  "universaltime_to_posixtime/1": (datetime) => {
    const parts = Erlang["_parse_datetime/2"](datetime, 1600);

    if (parts === null) {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "universaltime_to_posixtime",
        [datetime],
      );
    }

    const [year, month, day, hour, minute, second] = parts;

    // ERTS gregday/3: days since 1600-01-01, minus the 135140 days
    // between 1600-01-01 and 1970-01-01. Year is at least 1600 here, and the
    // 366 counts the days of the leap year 1600 itself.
    const isLeap =
      (year % 4n === 0n && year % 100n !== 0n) || year % 400n === 0n;

    const daysInMonth = [
      31n,
      isLeap ? 29n : 28n,
      31n,
      30n,
      31n,
      30n,
      31n,
      31n,
      30n,
      31n,
      30n,
      31n,
    ];

    const gyear = year - 1600n;
    let days = 0n;

    if (gyear > 0n) {
      const pyear = gyear - 1n;
      days = pyear / 4n - pyear / 100n + pyear / 400n + pyear * 365n + 366n;
    }

    for (let m = 1n; m < month; m++) {
      days += daysInMonth[Number(m) - 1];
    }

    days += day - 1n - 135140n;

    return Type.integer(days * 86400n + hour * 3600n + minute * 60n + second);
  },
  // End universaltime_to_posixtime/1
  // Deps: [:erlang._parse_datetime/2]

  // Start xor/2
  "xor/2": (left, right) => {
    if (!Type.isBoolean(left) || !Type.isBoolean(right)) {
      Interpreter.raiseBifError("badarg", "erlang", "xor", [left, right]);
    }

    return Type.boolean(Type.atomToString(left) != Type.atomToString(right));
  },
  // End xor/2
  // Deps: []
};

export default Erlang;
