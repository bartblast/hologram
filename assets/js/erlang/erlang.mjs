"use strict";

import Bitstring from "../bitstring.mjs";
import Erlang_Erts_Internal from "../erlang/erts_internal.mjs";
import Erlang_Ets from "../erlang/ets.mjs";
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
  // Returns the Adler-32 checksum of the iodata, as an unsigned 32-bit JS number, or JS null when the
  // term isn't iodata. start is the checksum to go on from, also such a number.
  // Start _adler32_iodata/2
  "_adler32_iodata/2": (data, start) => {
    const chunks = Type.isBinary(data)
      ? [data]
      : Erlang["_iolist_chunks/2"](data, Type.isBinary);

    if (chunks === null) {
      return null;
    }

    // The BEAM doesn't call zlib for a list with nothing in it, so the start sum isn't reduced.
    if (chunks.length === 0) {
      return start;
    }

    return Erlang_Zlib["_adler32/2"](
      Bitstring.toBytes(Bitstring.concat(chunks)),
      start,
    );
  },
  // End _adler32_iodata/2
  // Deps: [:erlang._iolist_chunks/2, :zlib._adler32/2]

  // Returns the names of the allocators that the BEAM implements itself, as JS strings, in the order
  // system_info/1 gives them.
  // Start _alloc_util_allocators/0
  "_alloc_util_allocators/0": () => {
    return [
      "temp_alloc",
      "sl_alloc",
      "std_alloc",
      "ll_alloc",
      "eheap_alloc",
      "ets_alloc",
      "fix_alloc",
      "literal_alloc",
      "binary_alloc",
      "driver_alloc",
    ];
  },
  // End _alloc_util_allocators/0
  // Deps: []

  // Returns an [allocator, info] pair for each allocator in the boxed list, in its order, or JS null
  // when the BEAM would refuse the list. The client has only sys_alloc, the allocator of the system, so
  // the info is JS null for the others, as for one that's off on the BEAM. That includes the ones that
  // are always on there: temp_alloc, literal_alloc, mseg_alloc, alloc_util and erts_mmap. With the kind
  // "allocator", a JS string, the info has the options of the allocator. The other kinds ask for sizes,
  // which the client doesn't know.
  // Start _allocator_info/2
  "_allocator_info/2": (kind, allocators) => {
    if (!Type.isProperList(allocators) || Type.isEmptyList(allocators)) {
      return null;
    }

    const unusedNames = new Set([
      "sys_alloc",
      ...Erlang["_alloc_util_allocators/0"](),
      "test_alloc",
      "mseg_alloc",
      "alloc_util",
      "erts_mmap",
    ]);

    const result = [];

    for (const allocator of Type.listItems(allocators)) {
      const name = Type.isAtom(allocator) ? Type.atomToString(allocator) : null;

      // The BEAM refuses a name given twice too.
      if (!unusedNames.delete(name)) {
        return null;
      }

      let info = null;

      if (name === "sys_alloc") {
        info =
          kind === "allocator"
            ? Type.keywordList([
                [
                  Type.atom("options"),
                  Type.keywordList([
                    [Type.atom("e"), Type.boolean(true)],
                    [Type.atom("m"), Type.atom("libc")],
                  ]),
                ],
              ])
            : Type.list();
      }

      result.push([allocator, info]);
    }

    return result;
  },
  // End _allocator_info/2
  // Deps: [:erlang._alloc_util_allocators/0]

  // Mirrors the atom hash of ERTS (atom_hash in atom.c), as an unsigned 32-bit JS number. It runs
  // over the name's UTF-8 bytes, except that a latin1 character counts as its one latin1 byte.
  // Start _atom_hash/1
  "_atom_hash/1": (atom) => {
    const bytes = Bitstring.toBytes(Type.bitstring(Type.atomToString(atom)));
    let hash = 0;

    for (let i = 0; i < bytes.length; ++i) {
      let value = bytes[i];

      // The 2-byte sequences of U+0080..U+00FF start with 0xC2 or 0xC3.
      if ((value & 0xfe) === 0xc2) {
        value = ((value << 6) & 0xff) | (bytes[++i] & 0x3f);
      }

      hash = (hash << 4) + value;

      const highBits = hash & 0xf0000000;
      hash ^= (highBits >>> 24) ^ highBits;
    }

    return hash >>> 0;
  },
  // End _atom_hash/1
  // Deps: []

  // Reads the name of the atom that the binary holds. Returns {name}, a JS string, or {error}, the
  // reason to raise: "badarg" or "system_limit". The callers raise, since the error holds their own
  // name.
  // Start _binary_atom_text/2
  "_binary_atom_text/2": (binary, encoding) => {
    if (!Type.isBinary(binary)) {
      return {error: "badarg"};
    }

    switch (Type.atomText(encoding)) {
      case "latin1": {
        // Each byte is one character
        if (Bitstring.byteCount(binary) > 255) {
          return {error: "system_limit"};
        }

        // TextDecoder("latin1") is windows-1252, which remaps 0x80-0x9F.
        const chars = Array.from(Bitstring.toBytes(binary), (byte) =>
          String.fromCharCode(byte),
        );

        return {name: chars.join("")};
      }

      case "unicode":
      case "utf8": {
        const text = Bitstring.toText(binary);

        if (text === false) {
          // The BEAM refuses a binary over 1020 bytes (255 characters of 4 bytes) without reading
          // it, and stops reading a shorter one after 255 characters when any byte follows them.
          if (Bitstring.byteCount(binary) > 1020) {
            return {error: "system_limit"};
          }

          const firstRun = Bitstring.toUtf8Runs(binary)[0];

          if (
            typeof firstRun === "string" &&
            Array.from(firstRun).length >= 255
          ) {
            return {error: "system_limit"};
          }

          return {error: "badarg"};
        }

        return Type.isAtomTextTooLong(text)
          ? {error: "system_limit"}
          : {name: text};
      }

      default:
        return {error: "badarg"};
    }
  },
  // End _binary_atom_text/2
  // Deps: []

  // Returns the given part of the binary, or null when the arguments are invalid. The callers raise,
  // since the error holds their own arguments.
  // Start _binary_part/3
  "_binary_part/3": (subject, start, length) => {
    if (
      !Type.isBinary(subject) ||
      !Type.isInteger(start) ||
      !Type.isInteger(length)
    ) {
      return null;
    }

    const totalBytes = Bitstring.calculateBitCount(subject) / 8;
    const startValue = Type.integerToBigInt(start);
    const lengthValue = Type.integerToBigInt(length);

    if (startValue < 0n || startValue > totalBytes) {
      return null;
    }

    const isReverse = lengthValue < 0n;

    const outOfRangeForward =
      !isReverse && startValue + lengthValue > totalBytes;

    const outOfRangeReverse = isReverse && startValue + lengthValue < 0n;

    if (outOfRangeForward || outOfRangeReverse) {
      return null;
    }

    const actualStart = isReverse ? startValue + lengthValue : startValue;
    const actualLength = isReverse ? -lengthValue : lengthValue;

    return Bitstring.takeChunk(
      subject,
      Number(actualStart) * 8,
      Number(actualLength) * 8,
    );
  },
  // End _binary_part/3
  // Deps: []

  // Converts a time in native units (nanoseconds) to the given unit, rounding down. The caller
  // checks the unit with _is_valid_time_unit/1 first.
  // See: docs/erlang_time_functions_porting_strategy.md
  // Start _convert_native_time/2
  "_convert_native_time/2": (time, unit) => {
    const NATIVE_TIME_UNIT = 1_000_000_000n;

    const resolveTimeUnit = () => {
      if (Type.isInteger(unit)) {
        return Type.integerToBigInt(unit);
      }

      switch (Type.atomToString(unit)) {
        case "microsecond":
        case "micro_seconds":
          return 1_000_000n;

        case "millisecond":
        case "milli_seconds":
          return 1_000n;

        case "second":
        case "seconds":
          return 1n;

        // nanosecond, nano_seconds, native and perf_counter
        default:
          return NATIVE_TIME_UNIT;
      }
    };

    const timeValue = Type.integerToBigInt(time);
    const numerator = timeValue * resolveTimeUnit();

    // BigInt division truncates toward zero.
    const adjustedNumerator =
      timeValue < 0n ? numerator - (NATIVE_TIME_UNIT - 1n) : numerator;

    return Type.integer(adjustedNumerator / NATIVE_TIME_UNIT);
  },
  // End _convert_native_time/2
  // Deps: []

  // Shared by demonitor/1 and demonitor/2, which gives the options, null for demonitor/1.
  // Start _demonitor/2
  "_demonitor/2": (ref, options) => {
    const scheduler = Interpreter.scheduler();

    // The BEAM gives no cause for any of these errors.
    const raiseBadarg = () => {
      const args = options === null ? [ref] : [ref, options];
      Interpreter.raiseBifError("badarg", "erlang", "demonitor", args);
    };

    let hasFlush = false;
    let hasInfo = false;

    if (options !== null) {
      if (!Type.isProperList(options)) {
        raiseBadarg();
      }

      for (const option of Type.listItems(options)) {
        if (!Type.isAtom(option)) {
          raiseBadarg();
        }

        switch (Type.atomToString(option)) {
          case "flush":
            hasFlush = true;
            break;

          case "info":
            hasInfo = true;
            break;

          default:
            raiseBadarg();
        }
      }
    }

    // A reference of the client's node from another creation is of no monitor, as on the BEAM.
    if (!Type.isReference(ref) || ref.node !== ERTS.nodeTable.CLIENT_NODE) {
      raiseBadarg();
    }

    const current = scheduler.current();
    const wasActive = scheduler.demonitor(current, ref);

    // The BEAM flushes only when the monitor was gone, since the DOWN of an active one can't be in the mailbox.
    // One that is still on its way from another thread is dropped when it arrives.
    // The flush is a receive there too (erts_internal:flush_monitor_messages/3).
    if (hasFlush && !wasActive) {
      scheduler.takeMessage(
        current,
        (message) =>
          Type.isTuple(message) &&
          Type.tupleSize(message) === 5 &&
          Interpreter.isStrictlyEqual(Type.tupleGet(message, 1), ref),
        ref,
      );
    }

    return Type.boolean(!hasInfo || wasActive);
  },
  // End _demonitor/2
  // Deps: []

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

    // The local form leaves out the name of the browser's own node, and has 0 as its creation.
    const isNodeOmitted = (node, creation) =>
      local && ERTS.nodeTable.isLocal(node, creation);

    const encodeNode = (node, creation) => {
      if (isNodeOmitted(node, creation)) {
        writeUint8(NIL_EXT);
      } else {
        encodeAtom(Type.atom(node));
      }
    };

    const encodeCreation = (node, creation) =>
      writeUint32(isNodeOmitted(node, creation) ? 0 : creation);

    const encodePid = (pid) => {
      const [id, serial, creation] = pid.segments;

      writeUint8(NEW_PID_EXT);
      encodeNode(pid.node, creation);
      writeUint32(id);
      writeUint32(serial);
      encodeCreation(pid.node, creation);
    };

    const encodePort = (port) => {
      const [id, creation] = port.segments;

      writeUint8(V4_PORT_EXT);
      encodeNode(port.node, creation);
      writeUint64(id);
      encodeCreation(port.node, creation);
    };

    const encodeReference = (reference) => {
      writeUint8(NEWER_REFERENCE_EXT);
      writeUint16(reference.idWords.length);
      encodeNode(reference.node, reference.creation);
      encodeCreation(reference.node, reference.creation);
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
      const {module, index, oldIndex, newUniq, oldUniq, env} =
        Erlang["_fun_identity/1"](fun);

      writeUint8(NEW_FUN_EXT);
      funSizeOffsets.push(size);
      writeUint32(0);

      writeUint8(fun.arity);
      writeBytes(newUniq);
      writeUint32(index);
      writeUint32(env.length);
      encodeAtom(module);

      // The BEAM reads both only as signed 32-bit integers, and oldUniq is an unsigned one.
      encodeInteger(Type.integer(oldIndex | 0));
      encodeInteger(Type.integer(oldUniq | 0));

      // The page's root process in each thread, so that a fun is encoded the same in all of them.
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
            {isUnported: true},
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

  // Returns the atom with the given name, a JS string, or JS null when the client has none. An atom
  // exists on the client once it's in the atom table, when it's the node of a PID, port or reference
  // seen so far, which holds it as text, or when it's an enum value of the data model the client has,
  // which holds only the types it can use.
  // Start _existing_atom/1
  "_existing_atom/1": (name) => {
    const atom = Type.existingAtom(name);

    if (atom !== null) {
      return atom;
    }

    if (
      name === ERTS.nodeTable.CLIENT_NODE ||
      ERTS.nodeTable.knownNodes.has(name)
    ) {
      return Type.atom(name);
    }

    // The model has a module's name without the prefix, which a label starting with an uppercase
    // letter always stands for (see Model.boxEnumValue()).
    const isAlias = name.startsWith("Elixir.");
    const label = isAlias ? name.slice(7) : name;

    if (/^[A-Z]/.test(label) !== isAlias) {
      return null;
    }

    const isEnumValue = Object.values(
      globalThis.Hologram.sync?.model ?? {},
    ).some(
      ({derived, enumValues}) =>
        Object.values(enumValues ?? {}).some((values) =>
          values.includes(label),
        ) ||
        // Only a derived field of the enum type has values.
        Object.values(derived ?? {}).some(({values}) =>
          values?.includes(label),
        ),
    );

    return isEnumValue ? Type.atom(name) : null;
  },
  // End _existing_atom/1
  // Deps: []

  // Sends an exit signal for the public function with the given name (a JS string). options is a boxed
  // list, or JS null for exit/2 and exit_signal/2. The client has no distribution and no live ports,
  // so a signal to a PID of another node or to a port goes nowhere, as one to a process that has ended
  // or to a reference that is no alias. The priority option puts the 'EXIT' message ahead of the
  // ordinary ones when the signal is sent to an alias made with that option, and else changes nothing.
  // Start _exit/4
  "_exit/4": (functionName, dest, reason, options) => {
    const scheduler = Interpreter.scheduler();

    const raise = (cause) => {
      const args = options === null ? [dest, reason] : [dest, reason, options];

      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        functionName,
        args,
        undefined,
        cause,
      );
    };

    const isPriority = (option) =>
      Type.isAtom(option) && Type.atomToString(option) === "priority";

    if (
      options !== null &&
      !(
        Type.isProperList(options) &&
        Type.listToArray(options).every(isPriority)
      )
    ) {
      raise("badopt");
    }

    if (Type.isPid(dest)) {
      const kind = functionName === "exit" ? "exit" : "signal";
      scheduler.exitPid(dest, reason, kind);
    } else if (Type.isReference(dest)) {
      // Every option is priority.
      const isPrioritySignal =
        options !== null && Type.listToArray(options).length > 0;

      scheduler.exitAlias(dest, reason, isPrioritySignal);
    } else if (!Type.isPort(dest) || dest.node !== ERTS.nodeTable.CLIENT_NODE) {
      raise();
    }

    return Type.boolean(true);
  },
  // End _exit/4
  // Deps: []

  // Parses the boxed options that term_to_binary/2, external_size/2 and term_to_iovec/2 share. Returns
  // the options of _encode_external_term/2 together with the compression level, where 0 means no
  // compression, or JS null when the options are invalid.
  // Start _external_term_options/1
  "_external_term_options/1": (opts) => {
    const DEFAULT_COMPRESSION_LEVEL = 6;
    const MAX_COMPRESSION_LEVEL = 9;
    const MAX_MINOR_VERSION = 2;

    const parseNumber = (value, max) => {
      if (!Type.isInteger(value)) {
        return null;
      }

      const number = Type.integerToBigInt(value);

      return number < 0n || number > BigInt(max) ? null : Number(number);
    };

    if (!Type.isProperList(opts)) {
      return null;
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
          return null;
        }

        if (level === null || minorVersion === null) {
          return null;
        }
      } else {
        return null;
      }
    }

    return deterministic && local
      ? null
      : {level, minorVersion, deterministic, local};
  },
  // End _external_term_options/1
  // Deps: []

  // Returns what identifies a local fun besides its arity: the module as an atom term, index,
  // oldIndex and oldUniq as numbers, newUniq as the 16 bytes of a Uint8Array, and env as an array of
  // terms. oldIndex is the index unless the fun was decoded with another old index.
  // newUniq and env may be the fun's own storage, so callers must not mutate them.
  // Start _fun_identity/1
  "_fun_identity/1": (fun) => {
    // The BEAM's new_uniq is the MD5 of the module, which a compiled fun carries. A fun without one
    // (built by hand) gets one derived from its identity.
    let newUniq;

    if (fun.newUniq !== null) {
      newUniq = Bitstring.toBytes(fun.newUniq);
    } else {
      newUniq = new Uint8Array(16);

      const dataView = new DataView(newUniq.buffer);
      dataView.setBigInt64(0, BigInt(fun.index));
      dataView.setBigInt64(8, BigInt(fun.oldUniq));
    }

    return {
      module: fun.context.module,
      index: fun.index,
      oldIndex: fun.oldIndex ?? fun.index,
      newUniq,
      oldUniq: fun.oldUniq,
      env: fun.env,
    };
  },
  // End _fun_identity/1
  // Deps: []

  // Returns the BEAM's heap sizes in words, as an array of JS numbers, smallest first. They grow like
  // Fibonacci numbers up to the 23rd, then by a fifth.
  // Start _heap_sizes/0
  "_heap_sizes/0": () => {
    const largestHeapSize = 885767171276247;
    const sizes = [12, 38];

    while (sizes.at(-1) < largestHeapSize) {
      const last = sizes.at(-1);

      sizes.push(
        sizes.length < 23
          ? sizes.at(-2) + last + 1
          : last + Math.floor(last / 5),
      );
    }

    return sizes;
  },
  // End _heap_sizes/0
  // Deps: []

  // Shared by the functions that take an iolist apart. Returns the bitstrings the given iolist is made
  // of, in order, as an array, or null when the term isn't an iolist. The bytes between two bitstrings
  // make one chunk, since a bitstring per byte is slow for a long list. isChunk tells which terms count
  // as a bitstring in it, as only list_to_bitstring/1 takes the ones with leftover bits.
  // Start _iolist_chunks/2
  "_iolist_chunks/2": (ioList, isChunk) => {
    if (!Type.isList(ioList)) {
      return null;
    }

    const chunks = [];

    // The bytes that came after the last chunk
    let bytes = [];

    const flushBytes = () => {
      if (bytes.length > 0) {
        chunks.push(Bitstring.fromBytes(bytes));
        bytes = [];
      }
    };

    // What's left of the lists that are still open, the innermost last. The walk
    // doesn't recurse, as an iolist can nest deeper than the JS stack allows.
    const pending = [ioList];

    while (pending.length > 0) {
      let rest = pending.pop();

      while (Type.isList(rest) && !Type.isEmptyList(rest)) {
        const item = Type.listHead(rest);
        rest = Type.listTail(rest);

        if (Type.isInteger(item)) {
          const value = Type.integerToNumber(item);

          if (value < 0 || value > 255) {
            return null;
          }

          bytes.push(value);
        } else if (isChunk(item)) {
          flushBytes();
          chunks.push(item);
        } else if (Type.isList(item)) {
          pending.push(rest);
          rest = item;
        } else {
          return null;
        }
      }

      // An improper list's tail is never a list, so only a bitstring is allowed there.
      if (isChunk(rest)) {
        flushBytes();
        chunks.push(rest);
      } else if (!Type.isList(rest)) {
        return null;
      }
    }

    flushBytes();

    return chunks;
  },
  // End _iolist_chunks/2
  // Deps: []

  // Start _is_valid_node_info_opts/1
  "_is_valid_node_info_opts/1": (opts) =>
    Type.isMap(opts) &&
    Type.mapEntries(opts).every(
      ([key, value]) =>
        Type.isAtom(key) &&
        ["connection_id", "node_type"].includes(Type.atomToString(key)) &&
        Type.isBoolean(value),
    ),
  // End _is_valid_node_info_opts/1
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

  // Shared by link/1 and link/2, which gives the options, JS null for link/1. The client has no
  // distribution, so a link to a process of another node goes down at once, and it has no live ports.
  // The priority option puts the 'EXIT' message the caller gets through the link ahead of the ordinary
  // ones. For a process of another slot, a caller that can wait and doesn't trap exits asks that slot, so
  // noproc is raised as on the BEAM. Any other caller gets an exit signal with that reason later.
  // Start _link/3
  "_link/3": (pidOrPort, options, canWait) => {
    const scheduler = Interpreter.scheduler();

    const raise = (reason, cause) => {
      const args = options === null ? [pidOrPort] : [pidOrPort, options];

      Interpreter.raiseBifError(
        reason,
        "erlang",
        "link",
        args,
        undefined,
        cause,
      );
    };

    const isPriority = (option) =>
      Type.isAtom(option) && Type.atomToString(option) === "priority";

    if (
      options !== null &&
      !(
        Type.isProperList(options) &&
        Type.listToArray(options).every(isPriority)
      )
    ) {
      raise("badarg", "badopt");
    }

    // Every option is priority.
    const isPriorityLink =
      options !== null && Type.listToArray(options).length > 0;

    const isPid = Type.isPid(pidOrPort);

    const isLocalPort =
      Type.isPort(pidOrPort) && pidOrPort.node === ERTS.nodeTable.CLIENT_NODE;

    if (!isPid && !isLocalPort) {
      raise("badarg");
    }

    const current = scheduler.current();

    // A PID of the client's node from another creation goes on to linkPid(), which finds no process
    // for it, so it gets noproc, as on the BEAM.
    if (isPid && pidOrPort.node !== ERTS.nodeTable.CLIENT_NODE) {
      scheduler.exitSignal(
        pidOrPort,
        current,
        Type.atom("noconnection"),
        "link",
        isPriorityLink,
      );

      return Type.boolean(true);
    }

    if (isPid && canWait && !current.trapExit) {
      const ask = scheduler.askToLink(current, pidOrPort, isPriorityLink, () =>
        raise("noproc"),
      );

      if (ask !== null) {
        return ask;
      }
    }

    if (isPid && scheduler.linkPid(current, pidOrPort, isPriorityLink)) {
      return Type.boolean(true);
    }

    if (current.trapExit) {
      scheduler.exitSignal(
        pidOrPort,
        current,
        Type.atom("noproc"),
        "link",
        isPriorityLink,
      );
    } else {
      raise("noproc");
    }

    return Type.boolean(true);
  },
  // End _link/3
  // Deps: []

  // Reads the name of the atom that the list of code points holds. Returns {name}, a JS string, or
  // {error}, the reason to raise: "badarg" or "system_limit". The callers raise, since the error holds
  // their own name.
  // Start _list_atom_text/1
  "_list_atom_text/1": (codePoints) => {
    if (!Type.isList(codePoints)) {
      return {error: "badarg"};
    }

    const isProper = Type.isProperList(codePoints);
    const headCount = Type.listLength(codePoints) - (isProper ? 0 : 1);
    const codePointNumbers = [];

    for (const item of Type.listItems(codePoints)) {
      // What's left is the tail of an improper list
      if (codePointNumbers.length === headCount) {
        break;
      }

      // The BEAM raises at the 256th item, whatever it is
      if (codePointNumbers.length === 255) {
        return {error: "system_limit"};
      }

      if (
        !Type.isInteger(item) ||
        !Bitstring.isUnicodeScalarValue(Type.integerToBigInt(item))
      ) {
        return {error: "badarg"};
      }

      codePointNumbers.push(Type.integerToNumber(item));
    }

    return isProper
      ? {name: String.fromCodePoint(...codePointNumbers)}
      : {error: "badarg"};
  },
  // End _list_atom_text/1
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

  // Mirrors make_hash of ERTS (erl_term_hashing.c), as an unsigned 32-bit JS number.
  //
  // The walk keeps its own stack instead of recursing, so a deeply nested term can't overflow the JS
  // stack. An entry is either a term to mix into the running hash or a function that does a later
  // step of the walk (a term is never a JS function).
  // Start _make_hash/1
  "_make_hash/1": (term) => {
    // FUNNY_NUMBER1 to FUNNY_NUMBER15 of ERTS, at the index of their number
    const PRIMES = [
      0, 268440163, 268439161, 268435459, 268436141, 268438633, 268437017,
      268438039, 268437511, 268439627, 268440479, 268440577, 268440581,
      268440593, 268440611, 268440629,
    ];

    const stack = [term];
    let hash = 0;

    const mix = (primeIndex, value) => {
      hash = (Math.imul(hash, PRIMES[primeIndex]) + value) | 0;
    };

    const mixAtom = (atom) => mix(1, Erlang["_atom_hash/1"](atom));

    // Mixes the 4 bytes of a 32-bit word, the lowest first.
    const mixWord = (primeIndex, word) => {
      mix(primeIndex, word & 0xff);
      mix(primeIndex, (word >>> 8) & 0xff);
      mix(primeIndex, (word >>> 16) & 0xff);
      mix(primeIndex, word >>> 24);
    };

    const mixBitstring = (bitstring) => {
      const bytes = Bitstring.toBytes(bitstring);
      const leftoverBitCount = Bitstring.leftoverBitCount(bitstring);
      const byteCount = bytes.length - (leftoverBitCount > 0 ? 1 : 0);

      for (let i = 0; i < byteCount; ++i) {
        mix(1, bytes[i]);
      }

      if (leftoverBitCount > 0) {
        mix(1, bytes[byteCount] >>> (8 - leftoverBitCount));
        mix(12, leftoverBitCount);
      }

      mix(4, byteCount);
    };

    const mixFloat = (float) => {
      const value = Type.floatToNumber(float);
      const view = new DataView(new ArrayBuffer(8));

      // -0.0 hashes as 0.0
      view.setFloat64(0, value === 0 ? 0 : value);

      mix(6, view.getUint32(0) ^ view.getUint32(4));
    };

    const mixInteger = (integer) => {
      // 32-bit words of the absolute value, the lowest first. Cut from the hex text, since shifting
      // a huge BigInt once per word takes quadratic time.
      const hex = (integer < 0 ? -integer : integer).toString(16);

      for (let end = hex.length; end > 0; end -= 8) {
        mixWord(2, parseInt(hex.slice(Math.max(end - 8, 0), end), 16));
      }

      mix(integer < 0 ? 4 : 3, 0);
    };

    const mixPort = (port) => {
      // A port number takes up to 64 bits, so it can be a BigInt.
      const number = BigInt(port.segments[0]);
      const lowWord = Number(number & 0xffffffffn);
      const highWord = Number(number >> 32n);

      if (highWord !== 0) {
        mixWord(11, highWord);
      }

      mixWord(9, lowWord);
      mix(10, 0);
    };

    const pushReversed = (terms) => {
      for (let i = terms.length - 1; i >= 0; --i) {
        stack.push(terms[i]);
      }
    };

    const walkFun = (fun) => {
      if (fun.capturedModule !== null) {
        // Erlang modules are prefixed with ":" (e.g. ":erlang"), Elixir modules are not
        const module = fun.capturedModule.startsWith(":")
          ? Type.atom(fun.capturedModule.slice(1))
          : Type.alias(fun.capturedModule);

        mix(11, fun.arity);
        mixAtom(module);
        mixAtom(Type.atom(fun.capturedFunction));

        return;
      }

      mix(10, fun.env.length);
      mixAtom(fun.context.module);
      mix(2, fun.index);
      mix(2, fun.oldUniq);
      pushReversed(fun.env);
    };

    const walkList = (list) => {
      let cell = list;

      while (Type.isList(cell) && !Type.isEmptyList(cell)) {
        const item = Type.listHead(cell);
        const tail = Type.listTail(cell);

        if (!Type.isInteger(item) || item < 0 || item > 255) {
          stack.push(() => walkList(tail), item);
          return;
        }

        // A byte takes one step, unlike an integer anywhere else.
        mix(2, item);
        cell = tail;
      }

      // The last step comes once per list, after the tail that ends it.
      stack.push(() => mix(8, 0), cell);
    };

    // The BEAM takes the field names and the values in the order its atom table has the names, which
    // differs from one VM to another. The client can't know that order, so it takes them in
    // declaration order.
    const walkNativeRecord = (record) => {
      const values = Type.nativeRecordValues(record);

      const definition = [
        Type.nativeRecordModule(record),
        Type.nativeRecordName(record),
        Type.boolean(Type.nativeRecordIsExported(record)),
        ...Type.nativeRecordFieldNames(record),
      ];

      const definitionHash = Erlang["_make_hash2/1"](Type.tuple(definition));
      const fieldOrder = values.map((_value, index) => Type.integer(index));

      stack.push(() => mix(15, values.length + 1));
      pushReversed(values);

      stack.push(
        Type.tuple([
          Type.tuple(fieldOrder),
          Type.integer(definitionHash),
          ...definition,
        ]),
      );
    };

    const walkTuple = (tuple) => {
      stack.push(() => mix(9, Type.tupleSize(tuple)));
      pushReversed(Type.tupleToArray(tuple));
    };

    while (stack.length > 0) {
      const entry = stack.pop();

      if (typeof entry === "function") {
        entry();
        continue;
      }

      switch (Type.typeOf(entry)) {
        case "anonymous_function":
          walkFun(entry);
          break;

        case "atom":
          mixAtom(entry);
          break;

        case "bitstring":
          mixBitstring(entry);
          break;

        case "float":
          mixFloat(entry);
          break;

        case "integer":
          mixInteger(entry);
          break;

        case "list":
          if (Type.isEmptyList(entry)) {
            mix(3, 1);
          } else {
            walkList(entry);
          }
          break;

        case "map":
          mix(13, PRIMES[14] + Erlang["_make_hash2/1"](entry));
          break;

        case "native_record":
          walkNativeRecord(entry);
          break;

        case "pid":
          mixWord(5, entry.segments[0]);
          mix(6, 0);
          break;

        case "port":
          mixPort(entry);
          break;

        case "reference":
          mixWord(9, entry.idWords[0]);
          mix(10, 0);
          break;

        case "tuple":
          walkTuple(entry);
          break;
      }
    }

    return hash >>> 0;
  },
  // End _make_hash/1
  // Deps: [:erlang._atom_hash/1, :erlang._make_hash2/1]

  // Mirrors make_hash2 of ERTS (erl_term_hashing.c), as an unsigned 32-bit JS number.
  //
  // The walk keeps its own stack instead of recursing, so a deeply nested term can't overflow the JS
  // stack. An entry is either a term to mix into the running hash or a function from the running
  // hash to the next one (a term is never a JS function).
  // Start _make_hash2/1
  "_make_hash2/1": (term) => {
    const GOLDEN_RATIO = 0x9e3779b9;

    let a, b, c;

    const mix = () => {
      a = (a - b - c) ^ (c >>> 13);
      b = (b - c - a) ^ (a << 8);
      c = (c - a - b) ^ (b >>> 13);
      a = (a - b - c) ^ (c >>> 12);
      b = (b - c - a) ^ (a << 16);
      c = (c - a - b) ^ (b >>> 5);
      a = (a - b - c) ^ (c >>> 3);
      b = (b - c - a) ^ (a << 10);
      c = (c - a - b) ^ (b >>> 15);
    };

    // Mixes two 32-bit words into the hash. The salt is the number ERTS gives the kind of data.
    const mixWords = (hash, word1, word2, salt) => {
      const base = Math.imul(GOLDEN_RATIO, salt);

      a = (base + word1) | 0;
      b = (base + word2) | 0;
      c = hash | 0;
      mix();

      return c >>> 0;
    };

    const mixAtom = (hash, atom) => {
      const atomHash = Erlang["_atom_hash/1"](atom);

      return hash === 0 ? atomHash : mixWords(hash, atomHash, 0, 3);
    };

    const mixBitstring = (hash, bitstring) => {
      const bytes = Bitstring.toBytes(bitstring);
      const leftoverBitCount = Bitstring.leftoverBitCount(bitstring);
      const byteCount = bytes.length - (leftoverBitCount > 0 ? 1 : 0);

      const byteAt = (index) => (index < byteCount ? bytes[index] : 0);

      const wordAt = (index) =>
        byteAt(index) |
        (byteAt(index + 1) << 8) |
        (byteAt(index + 2) << 16) |
        (byteAt(index + 3) << 24);

      a = GOLDEN_RATIO | 0;
      b = GOLDEN_RATIO | 0;
      c = (Math.imul(GOLDEN_RATIO, 13) + hash) | 0;

      if (bytes.length === 0) {
        return c >>> 0;
      }

      let index = 0;

      for (; index + 12 <= byteCount; index += 12) {
        a = (a + wordAt(index)) | 0;
        b = (b + wordAt(index + 4)) | 0;
        c = (c + wordAt(index + 8)) | 0;
        mix();
      }

      // The last 0 to 11 bytes. The lowest byte of the third word is left for the byte count.
      a = (a + wordAt(index)) | 0;
      b = (b + wordAt(index + 4)) | 0;
      c = (c + byteCount + (wordAt(index + 8) << 8)) | 0;
      mix();

      if (leftoverBitCount === 0) {
        return c >>> 0;
      }

      const leftoverBits = bytes[byteCount] >>> (8 - leftoverBitCount);

      return mixWords(c, leftoverBitCount, leftoverBits, 15);
    };

    const mixFloat = (hash, float) => {
      const value = Type.floatToNumber(float);
      const view = new DataView(new ArrayBuffer(8));

      // -0.0 hashes as 0.0
      view.setFloat64(0, value === 0 ? 0 : value);

      return mixWords(hash, view.getUint32(0), view.getUint32(4), 12);
    };

    const mixInteger = (hash, integer) => {
      if (integer >= -0x8000000 && integer < 0x8000000) {
        const signHash = integer < 0 ? mixWords(hash, -integer, 0, 1) : hash;

        return mixWords(signHash, integer, 0, 1);
      }

      const salt = integer < 0 ? 10 : 11;

      if (typeof integer === "number") {
        const absolute = Math.abs(integer);
        const highWord = Math.floor(absolute / 0x100000000);

        return mixWords(hash, absolute >>> 0, highWord, salt);
      }

      // 64-bit chunks of the absolute value, the lowest first. Cut from the hex text, since
      // shifting a huge BigInt once per chunk takes quadratic time.
      const hex = (integer < 0n ? -integer : integer).toString(16);
      const paddedHex = hex.padStart(Math.ceil(hex.length / 16) * 16, "0");

      for (let end = paddedHex.length; end > 0; end -= 16) {
        const lowWord = parseInt(paddedHex.slice(end - 8, end), 16);
        const highWord = parseInt(paddedHex.slice(end - 16, end - 8), 16);

        hash = mixWords(hash, lowWord, highWord, salt);
      }

      return hash;
    };

    const stack = [term];
    let hash = 0;

    const pushReversed = (terms) => {
      for (let i = terms.length - 1; i >= 0; --i) {
        stack.push(terms[i]);
      }
    };

    const walkFun = (fun) => {
      if (fun.capturedModule !== null) {
        // Erlang modules are prefixed with ":" (e.g. ":erlang"), Elixir modules are not
        const module = fun.capturedModule.startsWith(":")
          ? Type.atom(fun.capturedModule.slice(1))
          : Type.alias(fun.capturedModule);

        const moduleHash = Erlang["_atom_hash/1"](module);
        const name = Type.atom(fun.capturedFunction);

        hash = mixWords(hash, fun.arity, moduleHash, 1);
        hash = mixWords(hash, Erlang["_atom_hash/1"](name), 0, 14);

        return;
      }

      const moduleHash = Erlang["_atom_hash/1"](fun.context.module);

      hash = mixWords(hash, fun.env.length, moduleHash, 1);
      hash = mixWords(hash, fun.index, fun.oldUniq, 1);
      pushReversed(fun.env);
    };

    const walkList = (list) => {
      let cell = list;
      let byteCount = 0;
      let word = 0;

      // A run of bytes is packed 4 to a word, like a string.
      while (
        Type.isList(cell) &&
        !Type.isEmptyList(cell) &&
        Type.isInteger(Type.listHead(cell)) &&
        Type.listHead(cell) >= 0 &&
        Type.listHead(cell) <= 255
      ) {
        word = (word << 8) | Type.listHead(cell);
        byteCount += 1;
        cell = Type.listTail(cell);

        if (byteCount === 4) {
          hash = mixWords(hash, word, 0, 4);
          byteCount = 0;
          word = 0;
        }
      }

      if (byteCount > 0) {
        hash = mixWords(hash, word, 0, 4);
      }

      if (!Type.isList(cell)) {
        stack.push(cell);
      } else if (Type.isEmptyList(cell)) {
        hash = hash === 0 ? 3468870702 : mixWords(hash, 2, 0, 2);
      } else {
        stack.push(Type.listTail(cell), Type.listHead(cell));
      }
    };

    // Each entry is hashed from 0 and the results are xored, so the order of the entries doesn't
    // count.
    const walkMap = (map) => {
      hash = mixWords(hash, Type.mapSize(map), 0, 16);

      if (Type.mapSize(map) === 0) {
        return;
      }

      const outerHash = hash;
      let entriesHash = 0;

      const finishEntry = (entryHash) => {
        entriesHash ^= entryHash;
        return 0;
      };

      stack.push(() => mixWords(outerHash, entriesHash, 0, 19));

      for (const [key, value] of Type.mapEntries(map)) {
        stack.push(finishEntry, value, key);
      }

      hash = 0;
    };

    // The BEAM hashes the field names in declaration order, but the values in the order its atom
    // table has the names, which differs from one VM to another. The client can't know that order,
    // so it takes the values in declaration order too.
    const walkNativeRecord = (record) => {
      const values = Type.nativeRecordValues(record);

      const definitionHash = Erlang["_make_hash2/1"](
        Type.tuple([
          Type.nativeRecordModule(record),
          Type.nativeRecordName(record),
          Type.boolean(Type.nativeRecordIsExported(record)),
          ...Type.nativeRecordFieldNames(record),
        ]),
      );

      hash = mixWords(hash, values.length, definitionHash, 23);
      pushReversed(values);
    };

    while (stack.length > 0) {
      const entry = stack.pop();

      if (typeof entry === "function") {
        hash = entry(hash);
        continue;
      }

      switch (Type.typeOf(entry)) {
        case "anonymous_function":
          walkFun(entry);
          break;

        case "atom":
          hash = mixAtom(hash, entry);
          break;

        case "bitstring":
          hash = mixBitstring(hash, entry);
          break;

        case "float":
          hash = mixFloat(hash, entry);
          break;

        case "integer":
          hash = mixInteger(hash, entry);
          break;

        case "list":
          walkList(entry);
          break;

        case "map":
          walkMap(entry);
          break;

        case "native_record":
          walkNativeRecord(entry);
          break;

        case "pid":
          hash = mixWords(hash, entry.segments[0], 0, 5);
          break;

        case "port": {
          // A port number takes up to 64 bits, so it can be a BigInt.
          const number = BigInt(entry.segments[0]);
          const lowWord = Number(number & 0xffffffffn);
          const highWord = Number(number >> 32n);

          hash = mixWords(hash, lowWord, highWord, 6);
          break;
        }

        case "reference":
          hash = mixWords(hash, entry.idWords[0], 0, 7);
          break;

        case "tuple":
          hash = mixWords(hash, Type.tupleSize(entry), 0, 9);
          pushReversed(Type.tupleToArray(entry));
          break;
      }
    }

    return hash;
  },
  // End _make_hash2/1
  // Deps: [:erlang._atom_hash/1]

  // Runs the MD5 block transform (hash_part in OTP's erl_md5.c) over the blocks, a Uint8Array whose
  // length is a multiple of 64, and updates the state in the given context, a 96-byte Uint8Array
  // that nothing else may hold. The tables are built on each call, so pass all blocks at once.
  // Start _md5_hash_blocks/2
  "_md5_hash_blocks/2": (context, blocks) => {
    const shifts = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21];

    // prettier-ignore
    const constants = [
      0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee,
      0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
      0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be,
      0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
      0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa,
      0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
      0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed,
      0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
      0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c,
      0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
      0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05,
      0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
      0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039,
      0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
      0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
      0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
    ];

    const contextView = new DataView(
      context.buffer,
      context.byteOffset,
      context.byteLength,
    );

    const blocksView = new DataView(
      blocks.buffer,
      blocks.byteOffset,
      blocks.byteLength,
    );

    let stateA = contextView.getInt32(0, true);
    let stateB = contextView.getInt32(4, true);
    let stateC = contextView.getInt32(8, true);
    let stateD = contextView.getInt32(12, true);

    for (let offset = 0; offset < blocks.length; offset += 64) {
      let a = stateA;
      let b = stateB;
      let c = stateC;
      let d = stateD;

      for (let i = 0; i < 64; i++) {
        let mix;
        let wordIndex;

        if (i < 16) {
          mix = d ^ (b & (c ^ d));
          wordIndex = i;
        } else if (i < 32) {
          mix = c ^ (d & (b ^ c));
          wordIndex = (5 * i + 1) & 15;
        } else if (i < 48) {
          mix = b ^ c ^ d;
          wordIndex = (3 * i + 5) & 15;
        } else {
          mix = c ^ (b | ~d);
          wordIndex = (7 * i) & 15;
        }

        const word = blocksView.getInt32(offset + 4 * wordIndex, true);
        const sum = (a + mix + constants[i] + word) | 0;
        const shift = shifts[4 * (i >> 4) + (i & 3)];
        const rotated = (sum << shift) | (sum >>> (32 - shift));

        a = d;
        d = c;
        c = b;
        b = (b + rotated) | 0;
      }

      stateA = (stateA + a) | 0;
      stateB = (stateB + b) | 0;
      stateC = (stateC + c) | 0;
      stateD = (stateD + d) | 0;
    }

    contextView.setInt32(0, stateA, true);
    contextView.setInt32(4, stateB, true);
    contextView.setInt32(8, stateC, true);
    contextView.setInt32(12, stateD, true);
  },
  // End _md5_hash_blocks/2
  // Deps: []

  // Shared by monitor/2 and monitor/3, which gives the options, null for monitor/2. The client has
  // no distribution, so a monitor on a process of another node fires at once with noconnection, and
  // it has no live ports, so one on a port fires at once with noproc. The priority option puts the
  // DOWN message ahead of the ordinary ones, also one that is sent at once.
  // Start _monitor/3
  "_monitor/3": (type, item, options) => {
    const scheduler = Interpreter.scheduler();

    const raiseBadarg = (cause) => {
      const args = options === null ? [type, item] : [type, item, options];

      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "monitor",
        args,
        undefined,
        cause,
      );
    };

    const monitorOptions =
      options === null
        ? {tag: null, alias: null, priority: false}
        : Erlang["_monitor_options/1"](options);

    if (monitorOptions === null) {
      raiseBadarg("badopt");
    }

    const typeName = Type.isAtom(type) ? Type.atomToString(type) : null;

    if (!["process", "port", "time_offset"].includes(typeName)) {
      raiseBadarg("badtype");
    }

    const current = scheduler.current();
    const ref = ERTS.uniqueReference();
    const node = Type.atom(ERTS.nodeTable.CLIENT_NODE);

    const sendDown = (downItem, reason) => {
      const {tag, alias, priority} = monitorOptions;

      // The DOWN takes an alias of the other modes away, so there's no need to make it.
      if (alias === "explicit_unalias") {
        scheduler.alias(current, ref, alias, false);
      }

      scheduler.send(
        current.pid,
        Type.tuple([
          tag ?? Type.atom("DOWN"),
          ref,
          type,
          downItem,
          Type.atom(reason),
        ]),
        priority,
      );

      return ref;
    };

    if (typeName === "time_offset") {
      if (!Type.isAtom(item) || Type.atomToString(item) !== "clock_service") {
        raiseBadarg();
      }

      scheduler.monitor(current, null, ref, type, item, monitorOptions);

      return ref;
    }

    if (typeName === "process" && Type.isPid(item)) {
      if (item.node !== ERTS.nodeTable.CLIENT_NODE) {
        return sendDown(item, "noconnection");
      }

      // A PID of the client's node from another creation has no process, as on the BEAM.
      return scheduler.monitorPid(
        current,
        item,
        ref,
        type,
        item,
        monitorOptions,
      )
        ? ref
        : sendDown(item, "noproc");
    }

    // A port of the client's node from another creation counts as a port that has closed, as on
    // the BEAM.
    if (typeName === "port" && Type.isPort(item)) {
      if (item.node !== ERTS.nodeTable.CLIENT_NODE) {
        raiseBadarg();
      }

      return sendDown(item, "noproc");
    }

    let name = null;

    if (Type.isAtom(item)) {
      name = item;
    } else if (
      Type.isTuple(item) &&
      Type.tupleSize(item) === 2 &&
      Type.tupleToArray(item).every(Type.isAtom)
    ) {
      const itemNode = Type.atomToString(Type.tupleGet(item, 1));

      // A node without distribution raises badarg for a name on any other node. This one is different,
      // since OTP code takes it for the own node: rpc:server_call/4 checks for it, and then monitors
      // the name without expecting an error. It's also the node of a server without distribution.
      if (typeName === "process" && itemNode === "nonode@nohost") {
        return sendDown(item, "noconnection");
      }

      if (itemNode !== ERTS.nodeTable.CLIENT_NODE) {
        raiseBadarg();
      }

      name = Type.tupleGet(item, 0);
    } else {
      raiseBadarg();
    }

    const namedItem = Type.tuple([name, node]);

    // No port has a name, since the client has no live ports.
    const pid = typeName === "process" ? scheduler.whereis(name) : null;

    return pid !== null &&
      scheduler.monitorPid(current, pid, ref, type, namedItem, monitorOptions)
      ? ref
      : sendDown(namedItem, "noproc");
  },
  // End _monitor/3
  // Deps: [:erlang._monitor_options/1]

  // Returns the reason monitor_node/2 and monitor_node/3 raise for the given node and flag, or null
  // when they're valid. The client has no distribution, so any other node is an error. The client's
  // own node never goes down, so there's nothing to monitor.
  // Start _monitor_node_error/2
  "_monitor_node_error/2": (node, flag) => {
    if (!Type.isAtom(node)) {
      return "badarg";
    }

    // The BEAM checks the node before the flag.
    if (Type.atomToString(node) !== ERTS.nodeTable.CLIENT_NODE) {
      return "notalive";
    }

    return Type.isBoolean(flag) ? null : "badarg";
  },
  // End _monitor_node_error/2
  // Deps: []

  // Returns what the given boxed list of monitor options says, as {tag, alias, priority}: the term
  // that replaces 'DOWN' or null, the mode of the monitor's alias (a JS string) or null, and
  // whether priority is given. Returns null when the list or an option is bad.
  // Start _monitor_options/1
  "_monitor_options/1": (options) => {
    if (!Type.isProperList(options)) {
      return null;
    }

    let tag = null;
    let alias = null;
    let priority = false;

    for (const option of Type.listItems(options)) {
      if (Type.isAtom(option) && Type.atomToString(option) === "priority") {
        priority = true;
        continue;
      }

      if (!Type.isTuple(option) || Type.tupleSize(option) !== 2) {
        return null;
      }

      const [key, value] = Type.tupleToArray(option);

      switch (Type.isAtom(key) ? Type.atomToString(key) : null) {
        case "alias":
          alias = Type.isAtom(value) ? Type.atomToString(value) : null;

          if (
            !["explicit_unalias", "demonitor", "reply_demonitor"].includes(
              alias,
            )
          ) {
            return null;
          }

          break;

        case "tag":
          tag = value;
          break;

        default:
          return null;
      }
    }

    return {tag, alias, priority};
  },
  // End _monitor_options/1
  // Deps: []

  // Returns the smallest heap size of the BEAM (erts_next_heap_size in erl_gc.c) that is at least the
  // given size, both in words as JS numbers, or null past the largest one.
  // Start _next_heap_size/1
  "_next_heap_size/1": (size) => {
    return (
      Erlang["_heap_sizes/0"]().find((heapSize) => heapSize >= size) ?? null
    );
  },
  // End _next_heap_size/1
  // Deps: [:erlang._heap_sizes/0]

  // Ports packet_get_length in OTP's packet_parser.c. Returns the length of the packet at the start of
  // the bytes, header included, 0 when more bytes are needed to tell it, or -1 when the packet is
  // invalid or too long. The type is a JS string, and a max or truncate length of 0 means no limit.
  // Start _packet_get_length/5
  "_packet_get_length/5": (
    type,
    bytes,
    maxLength,
    truncateLength,
    delimiter,
  ) => {
    const INT_MAX = 0x7fffffff;

    const byteCount = bytes.length;
    const view = new DataView(bytes.buffer, bytes.byteOffset, byteCount);

    const more = () =>
      byteCount >= INT_MAX || (maxLength !== 0 && byteCount >= maxLength)
        ? -1
        : 0;

    // The length limit is for the length without the header.
    const remain = (headerLength, length) =>
      length > INT_MAX - headerLength || (maxLength !== 0 && length > maxLength)
        ? -1
        : headerLength + length;

    const done = (length) => remain(0, length);

    switch (type) {
      case "raw":
        return byteCount === 0 ? more() : done(byteCount);

      case "1":
        return byteCount < 1 ? more() : remain(1, bytes[0]);

      case "2":
        return byteCount < 2 ? more() : remain(2, view.getUint16(0));

      case "4":
        return byteCount < 4 ? more() : remain(4, view.getUint32(0));

      // The top bit marks the last fragment of a record.
      case "sunrm":
        return byteCount < 4
          ? more()
          : remain(4, view.getUint32(0) & 0x7fffffff);

      case "line": {
        const delimiterIndex = bytes.indexOf(delimiter);

        const contentLength =
          delimiterIndex === -1 ? byteCount : delimiterIndex;

        if (contentLength >= INT_MAX) {
          return -1;
        }

        const lineLength = contentLength + 1;

        if (maxLength !== 0 && lineLength > maxLength) {
          return -1;
        }

        if (truncateLength !== 0 && contentLength >= truncateLength) {
          return truncateLength;
        }

        return delimiterIndex === -1 ? 0 : lineLength;
      }

      case "asn1": {
        if (byteCount < 2) {
          return more();
        }

        let offset = 1;

        // Long tag format
        if ((bytes[0] & 0x1f) === 0x1f) {
          while (offset < byteCount && (bytes[offset] & 0x80) !== 0) {
            ++offset;
          }

          // The last byte of the tag and the first one of the length
          if (byteCount - offset < 2) {
            return more();
          }

          ++offset;
        }

        const lengthByte = bytes[offset++];

        if ((lengthByte & 0x80) === 0) {
          return remain(offset, lengthByte);
        }

        // Long length format
        const lengthByteCount = lengthByte & 0x7f;

        if (byteCount - offset < lengthByteCount) {
          return more();
        }

        if (lengthByteCount > 4) {
          return -1;
        }

        let length = 0;

        for (let i = 0; i < lengthByteCount; ++i) {
          length = length * 256 + bytes[offset++];
        }

        return remain(offset, length);
      }

      case "cdr":
        if (byteCount < 12) {
          return more();
        }

        // The magic is "GIOP".
        return view.getUint32(0) === 0x47494f50
          ? remain(12, view.getUint32(8, (bytes[6] & 1) === 1))
          : -1;

      // The length is the one of the content and its padding.
      case "fcgi":
        if (byteCount < 8) {
          return more();
        }

        return bytes[0] === 1 ? remain(8, view.getUint16(4) + bytes[6]) : -1;

      // The length is the one of the first line, with its newline. A header line goes on when the next
      // line starts with a space or a tab.
      case "http":
      case "http_bin":
      case "httph":
      case "httph_bin": {
        if (byteCount === 0) {
          return more();
        }

        // An empty line
        if (
          (byteCount === 1 && bytes[0] === 10) ||
          (byteCount === 2 && bytes[0] === 13 && bytes[1] === 10)
        ) {
          return done(byteCount);
        }

        // OTP keeps this for old code that limits the lines with line_length.
        if (maxLength === 0) {
          maxLength = truncateLength;
        }

        const isHeader = type.startsWith("httph");
        let length = 0;

        while (true) {
          const newlineIndex = bytes.indexOf(10, length);

          if (newlineIndex === -1) {
            return more();
          }

          length = newlineIndex + 1;

          if (!isHeader) {
            return done(length);
          }

          // The next byte tells whether the header goes on.
          if (length === byteCount) {
            return more();
          }

          if (length <= 2 || (bytes[length] !== 32 && bytes[length] !== 9)) {
            return done(length);
          }
        }
      }

      // The length in the header includes the header.
      case "tpkt": {
        if (byteCount < 4) {
          return more();
        }

        const length = view.getUint16(2);

        return bytes[0] === 3 && length >= 4 ? remain(4, length - 4) : -1;
      }

      case "ssl_tls": {
        if (byteCount < 5) {
          return more();
        }

        // SSL v2 client hello, whose length also counts the last 3 bytes of the header
        if ((bytes[0] & 0x80) !== 0 && bytes[2] === 1) {
          const length = view.getUint16(0) & 0x7fff;

          return length < 3 ? -1 : remain(5, length - 3);
        }

        return remain(5, view.getUint16(3));
      }
    }
  },
  // End _packet_get_length/5
  // Deps: []

  // Ports packet_parse_http in OTP's packet_parser.c, along with the functions that build its terms in
  // erl_bif_port.c. Returns the packet term for the HTTP line in the first size bytes of the binary.
  // The type is a JS string.
  // Start _packet_parse_http/3
  "_packet_parse_http/3": (type, bitstring, size) => {
    const MAX_NAME_LENGTH = 50;

    // A header's number in the packet term is its place in the list, starting at 1.
    const HEADER_NAMES = (
      "Cache-Control Connection Date Pragma Transfer-Encoding Upgrade Via Accept Accept-Charset " +
      "Accept-Encoding Accept-Language Authorization From Host If-Modified-Since If-Match " +
      "If-None-Match If-Range If-Unmodified-Since Max-Forwards Proxy-Authorization Range Referer " +
      "User-Agent Age Location Proxy-Authenticate Public Retry-After Server Vary Warning " +
      "Www-Authenticate Allow Content-Base Content-Encoding Content-Language Content-Length " +
      "Content-Location Content-Md5 Content-Range Content-Type Etag Expires Last-Modified " +
      "Accept-Ranges Set-Cookie Set-Cookie2 X-Forwarded-For Cookie Keep-Alive Proxy-Connection"
    ).split(" ");

    const METHODS = "OPTIONS GET HEAD POST PUT DELETE TRACE".split(" ");

    const bytes = Bitstring.toBytes(bitstring);
    const isBinaryType = type.endsWith("_bin");

    let end = size;
    let position = 0;

    // Drop the newline and one CR before it.
    if (size >= 2 && bytes[size - 2] === 13) {
      end -= 2;
    } else if (bytes[size - 1] === 10) {
      --end;
    }

    const isDigit = (byte) => byte >= 48 && byte <= 57;

    const isSpace = (byte) => byte === 32 || byte === 9;

    const isNotSpace = (byte) => !isSpace(byte);

    const isNameByte = (byte) =>
      byte > 32 &&
      byte < 128 &&
      !'()<>@,;:\\"/[]?={}'.includes(String.fromCharCode(byte));

    // Reads the bytes as a number that wraps at 32 bits, like a C int.
    const toInt = (digits) =>
      digits.reduce((value, byte) => (10 * value + byte - 48) | 0, 0);

    // Returns JS text, for short parts only.
    const textAt = (start, length) =>
      String.fromCharCode(
        ...bytes.subarray(start, Math.min(start + length, end)),
      );

    const skipWhile = (predicate) => {
      const start = position;

      while (position < end && predicate(bytes[position])) {
        ++position;
      }

      return position - start;
    };

    // The strings in the packet term are binaries for the _bin types and charlists for the others.
    const buildString = (start, stringEnd) =>
      isBinaryType
        ? Bitstring.takeChunk(bitstring, start * 8, (stringEnd - start) * 8)
        : Type.list(
            Array.from(bytes.subarray(start, stringEnd), (byte) =>
              Type.integer(byte),
            ),
          );

    const buildStringFromText = (text) =>
      isBinaryType ? Type.bitstring(text) : Type.charlist(text);

    // Returns the version term for the version after "HTTP/", or null when there's none.
    const parseVersion = () => {
      const majorStart = position;

      if (skipWhile(isDigit) === 0 || position === end) {
        return null;
      }

      const major = toInt(bytes.subarray(majorStart, position));

      if (bytes[position++] !== 46) {
        return null;
      }

      const minorStart = position;

      if (skipWhile(isDigit) === 0) {
        return null;
      }

      const minor = toInt(bytes.subarray(minorStart, position));

      return Type.tuple([Type.integer(major), Type.integer(minor)]);
    };

    // Ports http_parse_absoluteURI. The start is the one of the host.
    const parseAbsoluteUri = (scheme, start, uriEnd) => {
      const slashIndex = bytes.subarray(start, uriEnd).indexOf(47);
      const hostEnd = slashIndex === -1 ? uriEnd : start + slashIndex;

      const path =
        slashIndex === -1
          ? buildStringFromText("/")
          : buildString(hostEnd, uriEnd);

      const hostBytes = bytes.subarray(start, hostEnd);
      const colonIndex = hostBytes.indexOf(58);
      const bracketIndex = hostBytes[0] === 91 ? hostBytes.indexOf(93) : -1;

      let hostLength = hostBytes.length;
      let portBytes = null;

      if (colonIndex !== -1 && bracketIndex !== -1) {
        // IPv6
        hostLength = bracketIndex + 1;

        if (hostBytes.lastIndexOf(58) === hostLength) {
          portBytes = hostBytes.subarray(hostLength + 1);
        }
      } else if (colonIndex !== -1) {
        hostLength = colonIndex;
        portBytes = hostBytes.subarray(hostLength + 1);
      }

      const port = portBytes?.every(isDigit) ? toInt(portBytes) : 0;

      return Type.tuple([
        Type.atom("absoluteURI"),
        Type.atom(scheme),
        buildString(start, start + hostLength),
        port === 0 ? Type.atom("undefined") : Type.integer(port),
        path,
      ]);
    };

    // Ports http_parse_uri.
    const parseUri = (start, uriEnd) => {
      const length = uriEnd - start;

      if (length === 1 && bytes[start] === 42) {
        return Type.atom("*");
      }

      if (length === 1 || bytes[start] === 47) {
        return Type.tuple([Type.atom("abs_path"), buildString(start, uriEnd)]);
      }

      // A URI has no space, so the text can't match past its end.
      if (textAt(start, 7).toLowerCase() === "http://") {
        return parseAbsoluteUri("http", start + 7, uriEnd);
      }

      if (textAt(start, 8).toLowerCase() === "https://") {
        return parseAbsoluteUri("https", start + 8, uriEnd);
      }

      const colonIndex = bytes.subarray(start, uriEnd).indexOf(58);

      if (colonIndex === -1) {
        return buildString(start, uriEnd);
      }

      return Type.tuple([
        Type.atom("scheme"),
        buildString(start, start + colonIndex),
        buildString(start + colonIndex + 1, uriEnd),
      ]);
    };

    // The parsers below return null when the line is invalid.

    const parseResponse = () => {
      position = 5;

      const version = parseVersion();

      if (version === null || skipWhile(isSpace) === 0) {
        return null;
      }

      const statusStart = position;
      skipWhile(isDigit);
      const status = toInt(bytes.subarray(statusStart, position));

      // The phrase may be empty.
      if (skipWhile(isSpace) === 0 && position < end) {
        return null;
      }

      return Type.tuple([
        Type.atom("http_response"),
        version,
        Type.integer(status),
        buildString(position, end),
      ]);
    };

    const parseRequest = () => {
      const methodLength = skipWhile(isNameByte);

      if (methodLength === 0 || skipWhile(isSpace) === 0) {
        return null;
      }

      const uriStart = position;

      if (skipWhile(isNotSpace) === 0) {
        return null;
      }

      const uriEnd = position;
      skipWhile(isSpace);

      let version;

      if (position === end) {
        version = Type.tuple([Type.integer(0), Type.integer(9)]);
      } else {
        if (textAt(position, 5) !== "HTTP/") {
          return null;
        }

        position += 5;
        version = parseVersion();

        if (version === null) {
          return null;
        }
      }

      // No known method has 8 bytes.
      const methodText = textAt(0, Math.min(methodLength, 8));

      return Type.tuple([
        Type.atom("http_request"),
        METHODS.includes(methodText)
          ? Type.atom(methodText)
          : buildString(0, methodLength),
        parseUri(uriStart, uriEnd),
        version,
      ]);
    };

    const parseHeader = () => {
      if (end === 0) {
        return Type.atom("http_eoh");
      }

      const nameLength = skipWhile(isNameByte);

      if (position === end || bytes[position] !== 58) {
        return null;
      }

      ++position;
      skipWhile(isSpace);

      const originalName = buildString(0, nameLength);

      let headerNumber = 0;
      let name = originalName;

      // OTP leaves a longer name as it is.
      if (nameLength <= MAX_NAME_LENGTH) {
        // A dash right after another one, or at the start, doesn't change the letter that follows.
        const nameText = textAt(0, nameLength)
          .toLowerCase()
          .replace(/(^|-)./g, (match) => match.toUpperCase());

        headerNumber = HEADER_NAMES.indexOf(nameText) + 1;

        name =
          headerNumber === 0
            ? buildStringFromText(nameText)
            : Type.atom(nameText);
      }

      return Type.tuple([
        Type.atom("http_header"),
        Type.integer(headerNumber),
        name,
        originalName,
        buildString(position, end),
      ]);
    };

    let packet;

    if (type.startsWith("httph")) {
      packet = parseHeader();
    } else if (textAt(0, 5) === "HTTP/") {
      packet = parseResponse();
    } else {
      packet = parseRequest();
    }

    return (
      packet ?? Type.tuple([Type.atom("http_error"), buildString(0, size)])
    );
  },
  // End _packet_parse_http/3
  // Deps: []

  // Ports packet_parse_ssl in OTP's packet_parser.c. Returns the packet term for the SSL/TLS record in
  // the first size bytes of the binary. An SSL v2 client hello comes out as the handshake record of a
  // later version.
  // Start _packet_parse_ssl/2
  "_packet_parse_ssl/2": (bitstring, size) => {
    const bytes = Bitstring.toBytes(bitstring);

    let contentType, versionOffset, data;

    if ((bytes[0] & 0x80) !== 0 && bytes[2] === 1) {
      const length = size - 3;
      const dataBytes = new Uint8Array(4 + length);

      new DataView(dataBytes.buffer).setUint32(0, 0x1000000 + length);
      dataBytes.set(bytes.subarray(3, size), 4);

      contentType = 22;
      versionOffset = 3;
      data = Bitstring.fromBytes(dataBytes);
    } else {
      contentType = bytes[0];
      versionOffset = 1;
      data = Bitstring.takeChunk(bitstring, 5 * 8, (size - 5) * 8);
    }

    return Type.tuple([
      Type.atom("ssl_tls"),
      Type.list(),
      Type.integer(contentType),
      Type.tuple([
        Type.integer(bytes[versionOffset]),
        Type.integer(bytes[versionOffset + 1]),
      ]),
      data,
    ]);
  },
  // End _packet_parse_ssl/2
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

  // Checks the value of a process flag, whose name is a JS string, and returns it as the BEAM keeps
  // it: the heap sizes raised to the minimum the system flag gives and rounded up, fullsweep_after cut
  // to its low 16 bits and max_heap_size as the full map, with the system flag's value for a missing
  // option. Returns null when the value is bad, or when the flag isn't one of these. It doesn't
  // compare max_heap_size with min_heap_size, which the callers do.
  // Start _process_flag_value/2
  "_process_flag_value/2": (name, value) => {
    const atomIn = (names) =>
      Type.isAtom(value) && names.includes(Type.atomToString(value))
        ? value
        : null;

    const isIntegerUpTo = (term, max) =>
      Type.isInteger(term) &&
      Type.integerToBigInt(term) >= 0n &&
      Type.integerToBigInt(term) <= max;

    // A size is a non-negative small integer of the BEAM, the largest of which is 2^59 - 1.
    const isSize = (term) => isIntegerUpTo(term, 2n ** 59n - 1n);

    // The BEAM crashes on a size past its largest heap size, so that's a bad value here.
    const heapSize = () => {
      if (!isSize(value)) {
        return null;
      }

      const min = ERTS.systemFlags.processDefault(name);

      const size = Erlang["_next_heap_size/1"](
        Math.max(
          Number(Type.integerToBigInt(value)),
          Number(Type.integerToBigInt(min)),
        ),
      );

      return size === null ? null : Type.integer(size);
    };

    const maxHeapSize = () => {
      const isMap = Type.isMap(value);
      const size = isMap ? Type.mapGet(value, Type.atom("size")) : value;

      if (size === undefined || !isSize(size)) {
        return null;
      }

      const entries = [[Type.atom("size"), size]];
      const defaults = ERTS.systemFlags.processDefault(name);

      for (const key of ["error_logger", "include_shared_binaries", "kill"]) {
        const option =
          (isMap ? Type.mapGet(value, Type.atom(key)) : undefined) ??
          Type.mapGet(defaults, Type.atom(key));

        if (!Type.isBoolean(option)) {
          return null;
        }

        entries.push([Type.atom(key), option]);
      }

      return Type.map(entries);
    };

    switch (name) {
      case "async_dist":
      case "sensitive":
        return Type.isBoolean(value) ? value : null;

      case "error_handler":
        return Type.isAtom(value) ? value : null;

      case "fullsweep_after":
        return isSize(value)
          ? Type.integer(Type.integerToBigInt(value) & 0xffffn)
          : null;

      case "max_heap_size":
        return maxHeapSize();

      case "message_queue_data":
        return atomIn(["off_heap", "on_heap"]);

      case "min_bin_vheap_size":
      case "min_heap_size":
        return heapSize();

      case "priority":
        return atomIn(["low", "normal", "high", "max"]);

      case "save_calls":
        return isIntegerUpTo(value, 10000n) ? value : null;

      // The client runs its processes on one scheduler, so it takes 0 and 1, as a BEAM with one does.
      case "scheduler":
        return isIntegerUpTo(value, 1n) ? value : null;

      default:
        return null;
    }
  },
  // End _process_flag_value/2
  // Deps: [:erlang._next_heap_size/1]

  // What process_info/2 returns for a process of this thread, given args that it has checked, with ported
  // items only. A PID of any other process gives undefined. isAsked is a JS boolean: true when the slot of
  // the process calls this for another slot that asks, see RemoteProcesses.askHandlers.
  // TODO: in #3346, port the other items, and give real values for heap_size and stack_size, which
  // are the same for every process here.
  // TODO: in #2311, give the real reductions, which are 0 for every process here.
  // The links and the monitors, both ways, come in the order they were made, while the BEAM gives them
  // in the order of its own tables.
  // last_calls is false also with the save_calls flag set, which the client only keeps.
  // With client stacktraces off, a waiting process has its functions but no locations, and nothing tells
  // which function of a running one runs, so its current_function is undefined.
  // backtrace is for people to read, so it has only the functions and their locations, in the BEAM's layout
  // without the addresses and the values.
  // binary and magic_ref are always empty, since the browser has no reference-counted binaries to list.
  // Start _process_info/3
  "_process_info/3": (pid, itemOrItems, isAsked) => {
    const scheduler = ERTS.scheduler;

    const lookupProcess = () => {
      if (scheduler !== null) {
        return scheduler.lookup(pid);
      }

      if (!Interpreter.isStrictlyEqual(pid, ERTS.INIT_PID)) {
        return null;
      }

      // Without a scheduler the function answers only for the root process, since the standard
      // output devices have a PID but aren't in a process table then. Nothing can link to the root
      // process, register it, send it a message or set its flags.
      return {
        flags: null,
        groupLeader: ERTS.groupLeader,
        initialCall: ERTS.initCall(),
        links: null,
        mailbox: {length: 0, toArray: () => []},
        monitoredBy: null,
        monitors: null,
        parent: null,
        registeredName: null,
        restingCall: null,
        stack: [],
        status: "running",
        suspending: null,
        trapExit: false,
      };
    };

    const isCurrent = (process) =>
      scheduler === null || process === scheduler.current();

    const dictionaryOf = (process) =>
      isCurrent(process)
        ? ERTS.processDictionary.current()
        : process.dictionary;

    const flagGetter = (name) => (process) =>
      ERTS.systemFlags.processFlag(process, name);

    // The sensitive flag hides the messages and the dictionary, but not the label, which is kept there.
    const isSensitive = (process) =>
      Type.isTrue(ERTS.systemFlags.processFlag(process, "sensitive"));

    const visibleDictionaryOf = (process) =>
      isSensitive(process) ? null : dictionaryOf(process);

    // Innermost first.
    const framesOf = (process) => {
      if (isCurrent(process)) {
        // process_info/2 has hidden its own frame, when this is a call of it.
        ERTS.callStack.hideErlangFrame("_process_info");
      }

      // A standard output device never has frames, since no Erlang code runs in it.
      return ERTS.callStack.snapshot(
        isCurrent(process) ? ERTS.callStack.frames() : (process.frames ?? []),
      );
    };

    // The frames of all the calls the process is known to be in, innermost first, with null for a
    // function that isn't known. Without frames the calls come from the scheduler, with no locations.
    const callsOf = (process) => {
      if (process.restingCall !== null) {
        return [process.restingCall];
      }

      const frames = framesOf(process);

      return frames.length > 0 || scheduler === null
        ? frames
        : scheduler.stackFrames(process);
    };

    // {module, function, arity}, with the location as the fourth element when it's asked for.
    const callTuple = (frame, hasLocation) =>
      Type.tuple(
        Type.tupleToArray(ERTS.callStack.boxFrame(frame)).slice(
          0,
          hasLocation ? 4 : 3,
        ),
      );

    const currentCall = (process, hasLocation) => {
      const frame = callsOf(process)[0] ?? null;

      return frame === null
        ? Type.atom("undefined")
        : callTuple(frame, hasLocation);
    };

    // The BEAM names erlang:hibernate/3 as the current function, but not in the backtrace.
    const backtraceCalls = (process) =>
      process.hibernating && process.restingCall !== null
        ? [null]
        : callsOf(process);

    const backtraceLine = (frame, index) => {
      const label = index === 0 ? "Program counter:" : "Return addr";

      if (frame === null) {
        return `${label} (unknown function)\n`;
      }

      const [module, fun, arity] = Type.tupleToArray(callTuple(frame, false));

      const [moduleText, funText] = [module, fun].map((atom) =>
        ERTS.erlangTermPrinter.printNativeAtom(Type.atomToString(atom)),
      );

      const location =
        frame.file === null ? "" : ` at ${frame.file}:${frame.line}`;

      return `${label} (${moduleText}:${funText}/${Type.integerToNumber(arity)}${location})\n`;
    };

    const getters = {
      async_dist: flagGetter("async_dist"),
      backtrace: (process) =>
        Type.bitstring(
          isSensitive(process)
            ? ""
            : backtraceCalls(process).map(backtraceLine).join("\n"),
        ),
      binary: (_process) => Type.list(),
      // An approximation (see Scheduler.catchLevel()).
      catchlevel: (process) =>
        Type.integer(scheduler === null ? 0 : scheduler.catchLevel(process)),
      current_function: (process) => currentCall(process, false),
      current_location: (process) => currentCall(process, true),
      // Empty with client stacktraces off, since there are no frames then.
      current_stacktrace: (process) =>
        ERTS.callStack.boxFrames(framesOf(process)),
      dictionary: (process) =>
        Type.list(
          ERTS.processDictionary
            .entries(visibleDictionaryOf(process))
            .map((entry) => Type.tuple(entry)),
        ),
      error_handler: flagGetter("error_handler"),
      fullsweep_after: flagGetter("fullsweep_after"),
      garbage_collection: (process) =>
        Type.keywordList([
          ...[
            "max_heap_size",
            "min_bin_vheap_size",
            "min_heap_size",
            "fullsweep_after",
          ].map((name) => [Type.atom(name), flagGetter(name)(process)]),
          // The client can't see the garbage collections.
          [Type.atom("minor_gcs"), Type.integer(0)],
        ]),
      group_leader: (process) => process.groupLeader,
      heap_size: (_process) => Type.integer(0),
      initial_call: (process) => callTuple(process.initialCall, false),
      label: (process) =>
        ERTS.processDictionary.get(
          Type.atom("$process_label"),
          dictionaryOf(process),
        ) ?? Type.atom("undefined"),
      last_calls: (_process) => Type.boolean(false),
      links: (process) =>
        Type.list(
          [...(process.links?.values() ?? [])]
            // One with an unlinkId isn't a link anymore (see erts/process.mjs).
            .filter(({unlinkId}) => unlinkId === null)
            .map(({pid}) => pid),
        ),
      magic_ref: (_process) => Type.list(),
      max_heap_size: flagGetter("max_heap_size"),
      message_queue_data: flagGetter("message_queue_data"),
      // As on the BEAM, the length is that of the hidden messages only when they're asked for too.
      message_queue_len: (process, items) =>
        Type.integer(
          isSensitive(process) && items.some(isMessagesItem)
            ? 0
            : process.mailbox.length,
        ),
      messages: (process) =>
        Type.list(isSensitive(process) ? [] : process.mailbox.toArray()),
      min_bin_vheap_size: flagGetter("min_bin_vheap_size"),
      min_heap_size: flagGetter("min_heap_size"),
      monitored_by: (process) =>
        Type.list(
          // The entry of a monitor from another web worker has only the owner's number.
          [...(process.monitoredBy?.values() ?? [])].map(
            ({owner, ownerNumber}) =>
              owner === null ? scheduler.pidFor(ownerNumber) : owner.pid,
          ),
        ),
      monitors: (process) =>
        Type.list(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          [...(process.monitors?.values() ?? [])].map(({type, item}) =>
            Type.tuple([type, item]),
          ),
        ),
      parent: (process) => process.parent ?? Type.atom("undefined"),
      priority: flagGetter("priority"),
      priority_messages: (process) =>
        Type.boolean(
          scheduler !== null && scheduler.takesPriorityMessages(process),
        ),
      reductions: (_process) => Type.integer(0),
      registered_name: (process) => process.registeredName ?? Type.list(),
      sequential_trace_token: (_process) => Type.list(),
      stack_size: (_process) => Type.integer(0),
      // The root process always has the running status, but it has nothing to run while another
      // process runs. The handler of an ask runs as the root process, which the asker mustn't see. A
      // resident process is idle between turns, which the BEAM has no name for.
      status: (process) => {
        if (isCurrent(process) && !isAsked) {
          return Type.atom("running");
        }

        if (process.suspendedBy !== null) {
          return Type.atom("suspended");
        }

        return Type.atom(
          ["idle", "running"].includes(process.status)
            ? "waiting"
            : process.status,
        );
      },
      // The BEAM gives the count as the last element while the suspend is pending, which it is here
      // until the slot of the other process has confirmed it.
      suspending: (process) =>
        Type.list(
          [...(process.suspending ?? [])].map(
            ([number, {count, isConfirmed}]) =>
              Type.tuple([
                scheduler.pidFor(number),
                Type.integer(isConfirmed ? count : 0),
                Type.integer(isConfirmed ? 0 : count),
              ]),
          ),
        ),
      trace: (_process) => Type.integer(0),
      trap_exit: (process) => Type.boolean(process.trapExit),
    };

    const isMessagesItem = (item) =>
      Type.isAtom(item) && Type.atomToString(item) === "messages";

    // A PID of the client's node from another creation has no process, as on the BEAM.
    const process = lookupProcess();

    if (process === null) {
      return Type.atom("undefined");
    }

    const isList = Type.isList(itemOrItems);
    const items = isList ? Type.listToArray(itemOrItems) : [itemOrItems];

    const infoOf = (item) => {
      // {dictionary, Key}, with any term as the key.
      if (Type.isTuple(item)) {
        const value = ERTS.processDictionary.get(
          Type.tupleGet(item, 1),
          visibleDictionaryOf(process),
        );

        return Type.tuple([item, value ?? Type.atom("undefined")]);
      }

      return Type.tuple([
        item,
        getters[Type.atomToString(item)](process, items),
      ]);
    };

    if (isList) {
      return Type.list(items.map(infoOf));
    }

    // Only without a list, a process with no name gives [] instead of {registered_name, []}.
    return Type.isAtom(itemOrItems) &&
      Type.atomToString(itemOrItems) === "registered_name" &&
      process.registeredName === null
      ? Type.list()
      : infoOf(itemOrItems);
  },
  // End _process_info/3
  // Deps: []

  // Returns the names of the nodes of the given type or list of types, without duplicates and with
  // the client's own node last, or null when the term is neither. The client never connects to other
  // nodes, so there are no visible, hidden or connected ones.
  // Start _select_nodes/1
  "_select_nodes/1": (nodeTypes) => {
    if (!Type.isAtom(nodeTypes) && !Type.isProperList(nodeTypes)) {
      return null;
    }

    const types = Type.isAtom(nodeTypes)
      ? [nodeTypes]
      : Type.listToArray(nodeTypes);

    const validNames = ["connected", "hidden", "known", "this", "visible"];
    const names = new Set();

    for (const type of types) {
      const name = Type.isAtom(type) ? Type.atomToString(type) : null;

      if (!validNames.includes(name)) {
        return null;
      }

      names.add(name);
    }

    const nodes = names.has("known") ? ERTS.nodeTable.getKnownNodes() : [];

    if (names.has("known") || names.has("this")) {
      nodes.push(ERTS.nodeTable.CLIENT_NODE);
    }

    return nodes;
  },
  // End _select_nodes/1
  // Deps: []

  // Sends the message for send/2 and send/3, which gives the options, JS null for send/2. Returns a JS
  // string: ok or noconnect, or badopt for bad options and badarg for a bad destination. The callers
  // raise the errors, so that the stacktrace has no frame of this port. The client isn't connected
  // to other nodes, so a message to one of them is dropped, and noconnect is returned when that
  // option is given. A send never suspends the process here, so nosuspend changes nothing. The
  // priority option is for an alias made with that option, and else changes nothing.
  // Start _send/3
  "_send/3": (dest, message, options) => {
    const scheduler = Interpreter.scheduler();
    let isNoconnect = false;
    let isPriority = false;

    if (options !== null) {
      if (!Type.isProperList(options)) {
        return "badopt";
      }

      for (const option of Type.listItems(options)) {
        switch (Type.isAtom(option) ? Type.atomToString(option) : null) {
          case "noconnect":
            isNoconnect = true;
            break;

          case "nosuspend":
            break;

          case "priority":
            isPriority = true;
            break;

          default:
            return "badopt";
        }
      }
    }

    const clientNode = ERTS.nodeTable.CLIENT_NODE;
    let node = clientNode;

    if (Type.isPid(dest)) {
      node = dest.node;
      scheduler.send(dest, message);
    } else if (Type.isReference(dest)) {
      node = dest.node;
      scheduler.sendToAlias(dest, message, isPriority);
    } else if (Type.isAtom(dest)) {
      if (!scheduler.sendToName(dest, message)) {
        return "badarg";
      }
    } else if (
      Type.isTuple(dest) &&
      Type.tupleSize(dest) === 2 &&
      Type.tupleToArray(dest).every(Type.isAtom)
    ) {
      node = Type.atomToString(Type.tupleGet(dest, 1));

      // The BEAM drops a message to a name nobody has here.
      if (node === clientNode) {
        scheduler.sendToName(Type.tupleGet(dest, 0), message);
      }
    } else if (!Type.isPort(dest) || dest.node !== clientNode) {
      // The client has no live ports, and the BEAM drops a message sent to a dead one of its node.
      return "badarg";
    }

    return isNoconnect && node !== clientNode ? "noconnect" : "ok";
  },
  // End _send/3
  // Deps: []

  // Reads a boxed list of spawn_opt options and returns what it says, or null when the list isn't
  // proper. The whole list is always read, also past a bad option:
  // - isValid: false when an option is bad, or when max_heap_size is below min_heap_size, with the
  //   system flag's value for the one that isn't given. Only reply and replyTag can be relied on then.
  // - isLink, isPriorityLink: whether to link, and whether the link has priority.
  // - monitorOptions: what _monitor_options/1 returns, {} for a plain monitor, null for no monitor.
  // - flags: a map from the names of the process flags to their values, or null when no flag is given.
  //   It's empty when min_bin_vheap_size is the only one and gets dropped.
  // - reply, replyTag: when to send the reply of a spawn request (a JS string) and the reply's first
  //   element. Their options are known only when isRequest is true.
  // Start _spawn_options/2
  "_spawn_options/2": (options, isRequest) => {
    if (!Type.isProperList(options)) {
      return null;
    }

    const isAtomIn = (term, names) =>
      Type.isAtom(term) && names.includes(Type.atomToString(term));

    let isValid = true;
    let isLink = false;
    let isPriorityLink = false;
    let monitorOptions = null;
    let flags = null;
    let reply = "yes";
    let replyTag = Type.atom("spawn_reply");

    for (const option of Type.listItems(options)) {
      if (isAtomIn(option, ["link"])) {
        isLink = true;
        continue;
      }

      if (isAtomIn(option, ["monitor"])) {
        monitorOptions = {};
        continue;
      }

      if (!Type.isTuple(option) || Type.tupleSize(option) !== 2) {
        isValid = false;
        continue;
      }

      const [key, value] = Type.tupleToArray(option);
      let isValidOption;

      switch (Type.isAtom(key) ? Type.atomToString(key) : null) {
        // The last link option with a list says whether the link has priority. A plain link leaves
        // that as it is.
        case "link":
          isValidOption =
            Type.isProperList(value) &&
            Type.listToArray(value).every((item) =>
              isAtomIn(item, ["priority"]),
            );

          if (isValidOption) {
            isLink = true;
            isPriorityLink = Type.listToArray(value).length > 0;
          }

          break;

        // The last monitor option replaces an earlier one whole.
        case "monitor":
          monitorOptions = Erlang["_monitor_options/1"](value);
          isValidOption = monitorOptions !== null;
          break;

        case "async_dist":
        case "fullsweep_after":
        case "max_heap_size":
        case "message_queue_data":
        case "min_bin_vheap_size":
        case "min_heap_size":
        case "priority":
        case "scheduler": {
          const name = Type.atomToString(key);
          const flagValue = Erlang["_process_flag_value/2"](name, value);
          isValidOption = flagValue !== null;

          if (isValidOption) {
            flags ??= new Map();
            flags.set(name, flagValue);
          }

          break;
        }

        // A bad value leaves the setting as it was.
        case "reply":
          isValidOption =
            isRequest &&
            isAtomIn(value, ["yes", "no", "error_only", "success_only"]);

          if (isValidOption) {
            reply = Type.atomToString(value);
          }

          break;

        case "reply_tag":
          isValidOption = isRequest;

          if (isValidOption) {
            replyTag = value;
          }

          break;

        default:
          isValidOption = false;
      }

      if (!isValidOption) {
        isValid = false;
      }
    }

    // The BEAM keeps min_bin_vheap_size only next to one of these options, whatever their values.
    if (
      flags?.has("min_bin_vheap_size") &&
      ![
        "fullsweep_after",
        "max_heap_size",
        "min_heap_size",
        "priority",
        "scheduler",
      ].some((name) => flags.has(name))
    ) {
      flags.delete("min_bin_vheap_size");
    }

    const flagValue = (name) =>
      flags?.get(name) ?? ERTS.systemFlags.processDefault(name);

    // Compared once all the options are read, so their order doesn't matter. The system flags alone can
    // fail this too, since min_heap_size can be set above max_heap_size.
    const maxSize = Type.integerToBigInt(
      Type.mapGet(flagValue("max_heap_size"), Type.atom("size")),
    );

    if (
      maxSize !== 0n &&
      maxSize < Type.integerToBigInt(flagValue("min_heap_size"))
    ) {
      isValid = false;
    }

    return {
      isValid,
      isLink,
      isPriorityLink,
      monitorOptions,
      flags,
      reply,
      replyTag,
    };
  },
  // End _spawn_options/2
  // Deps: [:erlang._monitor_options/1, :erlang._process_flag_value/2]

  // Spawns a process that applies module:fun to args, for the public function with the given name
  // (a JS string), and returns its PID, or {Pid, Ref} with the monitor option. options is a boxed
  // list of spawn_opt options, or JS null for spawn_link, which links and takes none.
  // Start _spawn_with_options/5
  "_spawn_with_options/5": (functionName, module, fun, args, options) => {
    // First, so that a build without the scheduler raises for bad arguments too.
    Interpreter.scheduler();

    const raiseBadarg = (cause) => {
      const errorArgs = [module, fun, args];

      if (options !== null) {
        errorArgs.push(options);
      }

      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        functionName,
        errorArgs,
        undefined,
        cause,
      );
    };

    const spawnOptions =
      options === null
        ? {
            isValid: true,
            isLink: true,
            isPriorityLink: false,
            monitorOptions: null,
            flags: null,
          }
        : Erlang["_spawn_options/2"](options, false);

    if (!spawnOptions?.isValid) {
      raiseBadarg("badopt");
    }

    if (!Type.isAtom(module) || !Type.isAtom(fun) || !Type.isProperList(args)) {
      raiseBadarg();
    }

    const ref =
      spawnOptions.monitorOptions === null ? null : ERTS.uniqueReference();

    const pid = Erlang["_start_with_options/5"](
      module,
      fun,
      args,
      spawnOptions,
      ref,
    );

    return ref === null ? pid : Type.tuple([pid, ref]);
  },
  // End _spawn_with_options/5
  // Deps: [:erlang._spawn_options/2, :erlang._start_with_options/5]

  // Sets a timer that sends the message to dest, for the public function with the given name (a JS
  // string), and returns the timer's reference. start_timer sends {timeout, Ref, Message} instead of
  // the message itself. options is a boxed term, or JS null when the public function takes none.
  // Start _start_timer/5
  "_start_timer/5": (functionName, time, dest, message, options) => {
    const scheduler = Interpreter.scheduler();

    const raiseBadarg = (cause) => {
      const args = [time, dest, message];

      if (options !== null) {
        args.push(options);
      }

      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        functionName,
        args,
        undefined,
        cause,
      );
    };

    let isAbsolute = false;

    if (options !== null) {
      if (!Type.isProperList(options)) {
        raiseBadarg("badopt");
      }

      for (const option of Type.listItems(options)) {
        if (!Type.isTuple(option) || Type.tupleSize(option) !== 2) {
          raiseBadarg("badopt");
        }

        const [key, value] = Type.tupleToArray(option);

        if (
          !Type.isAtom(key) ||
          Type.atomToString(key) !== "abs" ||
          !Type.isBoolean(value)
        ) {
          raiseBadarg("badopt");
        }

        isAbsolute = Type.isTrue(value);
      }
    }

    // The milliseconds between the start_time and the end_time of the BEAM's clock, which is just
    // under 2^63 ns. The client's clock starts at 0. An absolute time is Erlang monotonic time, which
    // is performance.now() plus ERTS.clockOffset here. It can be ahead of that sum for a while, and the
    // offset can go up later (see ERTS.monotonicTime()). The timer is late by that much then, never early.
    const endTime = 9_223_372_035_000;

    if (!Type.isInteger(time)) {
      raiseBadarg("time");
    }

    const timeValue = Type.integerToBigInt(time);

    // Checked before the time is turned into a number, which loses precision for a large one.
    if (timeValue < 0n || timeValue > BigInt(endTime)) {
      raiseBadarg("time");
    }

    // The scheduler's deadlines are in performance.now() milliseconds.
    const deadline =
      (isAbsolute ? -ERTS.clockOffset : performance.now()) + Number(timeValue);

    if (deadline + ERTS.clockOffset > endTime) {
      raiseBadarg("time");
    }

    // The BEAM gives no cause for a bad destination.
    if (
      !Type.isAtom(dest) &&
      !(Type.isPid(dest) && scheduler.isLocalPid(dest))
    ) {
      raiseBadarg();
    }

    const ref = ERTS.uniqueReference();

    const sentMessage =
      functionName === "start_timer"
        ? Type.tuple([Type.atom("timeout"), ref, message])
        : message;

    scheduler.startTimer(ref, dest, sentMessage, deadline);

    return ref;
  },
  // End _start_timer/5
  // Deps: []

  // Starts a process that applies module:fun to args, and returns its PID. options is what
  // _spawn_options/2 returns for valid options, and ref becomes the reference of the monitor, if they
  // ask for one. The options that aren't about the link or the monitor become flags of the new process,
  // over the defaults that the system flags give it. It inherits none from its parent, and like the
  // flags the options change nothing else (see process_flag/2).
  // Start _start_with_options/5
  "_start_with_options/5": (module, fun, args, options, ref) => {
    const {flags, isLink, isPriorityLink, monitorOptions} = options;

    return Interpreter.scheduler().spawnDescribed(
      {type: "apply", module: module, name: fun, args: args},
      {
        flags: flags,
        link: isLink ? {isPriority: isPriorityLink} : null,
        monitor:
          monitorOptions === null ? null : {ref: ref, options: monitorOptions},
      },
    );
  },
  // End _start_with_options/5
  // Deps: []

  // Stops or reads the timer with the given reference, for the public function with the given name
  // (the JS string "cancel_timer" or "read_timer"), and returns the milliseconds it has left, or
  // false if the reference has no active timer. options is a boxed term, or JS null when the public
  // function takes none. With {async, true} the result is sent to the caller as a message, and with
  // {info, false}, which only cancel_timer takes, it's left out. Both return ok.
  // canWait is the JS boolean that the public function gets (see Interpreter.defineAskingPort()), since
  // the slot in the reference has the timer. That slot sends the message of {async, true} itself, so the
  // caller needn't wait then.
  // Start _stop_or_read_timer/4
  "_stop_or_read_timer/4": (functionName, ref, options, canWait) => {
    const scheduler = Interpreter.scheduler();
    const isCancel = functionName === "cancel_timer";

    // The BEAM gives no cause for any of these errors.
    const raiseBadarg = () => {
      const args = options === null ? [ref] : [ref, options];
      Interpreter.raiseBifError("badarg", "erlang", functionName, args);
    };

    let isAsync = false;
    let hasInfo = true;

    if (options !== null) {
      if (!Type.isProperList(options)) {
        raiseBadarg();
      }

      for (const option of Type.listItems(options)) {
        if (!Type.isTuple(option) || Type.tupleSize(option) !== 2) {
          raiseBadarg();
        }

        const [key, value] = Type.tupleToArray(option);

        if (!Type.isAtom(key) || !Type.isBoolean(value)) {
          raiseBadarg();
        }

        switch (Type.atomToString(key)) {
          case "async":
            isAsync = Type.isTrue(value);
            break;

          case "info":
            if (!isCancel) {
              raiseBadarg();
            }

            hasInfo = Type.isTrue(value);
            break;

          default:
            raiseBadarg();
        }
      }
    }

    if (!Type.isReference(ref)) {
      raiseBadarg();
    }

    const slot = scheduler.remoteSlotOfReference(ref);

    // A slot that can't have a process has made no reference, so there is no such timer.
    if (slot !== null && ERTS.threads.canHaveProcess(slot)) {
      if (isAsync) {
        scheduler.requestTimer(slot, ref, isCancel, hasInfo);
        return Type.atom("ok");
      }

      if (!canWait) {
        Interpreter.raisePortCantWaitError(
          "erlang",
          functionName,
          options === null ? 1 : 2,
        );
      }

      return scheduler.remoteAsk(
        slot,
        isCancel ? "cancelTimer" : "readTimer",
        [ref],
        (result) => (hasInfo ? result : Type.atom("ok")),
      );
    }

    const timeLeft = isCancel
      ? scheduler.cancelTimer(ref)
      : scheduler.readTimer(ref);

    if (!hasInfo) {
      return Type.atom("ok");
    }

    // 0 is the time left of a timer that is still active.
    const result =
      timeLeft === null ? Type.boolean(false) : Type.integer(timeLeft);

    if (!isAsync) {
      return result;
    }

    scheduler.send(
      scheduler.current().pid,
      Type.tuple([Type.atom(functionName), ref, result]),
    );

    return Type.atom("ok");
  },
  // End _stop_or_read_timer/4
  // Deps: []

  // The text that system_info/1 gives for the dist, info, loaded and procs items, in the BEAM's format.
  // The reports are for people to read, so they don't have all of the BEAM's lines: info has only the
  // atom, module and registered name tables, and procs only the state, name, initial call, message queue
  // length, link list and reductions of each process.
  //
  // It doesn't need the code table, whose script would come with each page that reaches system_info/1,
  // so it names only the modules with current code when the page has no table.
  // Start _system_info_report/1
  "_system_info_report/1": (name) => {
    const {codeTable, erlangTermPrinter, scheduler, standardDevices} = ERTS;

    const moduleNames = () =>
      codeTable?.loadedNames() ?? Interpreter.loadedModuleNames();

    const reports = {
      dist: () => [
        `=node:${erlangTermPrinter.printNativeAtom(ERTS.nodeTable.CLIENT_NODE)}`,
        "=no_distribution",
      ],

      info: () => {
        const hashTable = (table, count) => [
          `=hash_table:${table}`,
          `size: ${count}`,
          `used: ${count}`,
          `objs: ${count}`,
          "depth: 1",
        ];

        const indexedTable = (table, count, limit) => [
          ...hashTable(table, count),
          `=index_table:${table}`,
          `size: ${count}`,
          `limit: ${limit}`,
          `entries: ${count}`,
        ];

        return [
          ...indexedTable("atom_tab", Type.atomCount(), 1_048_576),
          ...indexedTable("module_code", moduleNames().length, 65_536),
          ...hashTable(
            "process_reg",
            (scheduler ?? standardDevices).registeredNames().length,
          ),
        ];
      },

      // The client can't measure any code, so each size is 0.
      loaded: () => [
        "Current code: 0",
        "Old code: 0",
        ...moduleNames().map(
          (moduleName) =>
            `${erlangTermPrinter.printNativeAtom(moduleName)} 0` +
            (codeTable?.hasOldCode(moduleName) ? " (0 old)" : ""),
        ),
      ],

      procs: () => {
        // What a monitor watches is a PID, a {name, node} tuple or the name of a clock.
        const itemText = (item) => {
          if (Type.isTuple(item)) {
            return `{${Type.tupleToArray(item).map(itemText).join(",")}}`;
          }

          return Type.isAtom(item)
            ? erlangTermPrinter.printNativeAtom(Type.atomToString(item))
            : erlangTermPrinter.print(item);
        };

        const monitorText = (direction, item, ref) =>
          `{${direction},${itemText(item)},${itemText(ref)}}`;

        const callText = (frame) =>
          `${erlangTermPrinter.printNativeAtom(frame.module)}:` +
          `${erlangTermPrinter.printNativeAtom(frame.function)}/${frame.arityOrArgs}`;

        const stateText = (process) => {
          if (process === scheduler.current()) return "Running";
          if (process.suspendedBy !== null) return "Suspended";

          return process.status === "runnable" ? "Scheduled" : "Waiting";
        };

        // links is null for a process whose entry has no list of them.
        const processLines = (
          pid,
          state,
          registeredName,
          initialCall,
          messageCount,
          links,
        ) => [
          `=proc:${itemText(pid)}`,
          `State: ${state}`,
          ...(registeredName === null
            ? []
            : [`Name: ${itemText(registeredName)}`]),
          `Spawned as: ${callText(initialCall)}`,
          `Message queue length: ${messageCount}`,
          ...(links === null ? [] : [`Link list: [${links.join(", ")}]`]),
          "Reductions: 0",
        ];

        // Without a scheduler there are only the root process, which runs, and the standard output
        // devices.
        if (scheduler === null) {
          const deviceLines = (pid, deviceName) =>
            processLines(
              pid,
              "Waiting",
              Type.atom(deviceName),
              ERTS.callStack.newFrame("erlang", "apply", 2),
              0,
              null,
            );

          return [
            ...processLines(
              ERTS.INIT_PID,
              "Running",
              null,
              ERTS.initCall(),
              0,
              null,
            ),
            ...deviceLines(standardDevices.userPid, "user"),
            ...deviceLines(standardDevices.standardErrorPid, "standard_error"),
          ];
        }

        return scheduler.processes().flatMap((process) => {
          const links = [
            // One with an unlinkId isn't a link anymore (see erts/process.mjs).
            ...[...(process.links?.values() ?? [])]
              .filter(({unlinkId}) => unlinkId === null)
              .map(({pid}) => itemText(pid)),
            ...[...(process.monitors?.values() ?? [])].map(({item, ref}) =>
              monitorText("to", item, ref),
            ),
            // The entry of a monitor from another web worker has only the owner's number and the key.
            ...[...(process.monitoredBy?.values() ?? [])].map(
              ({key, owner, ownerNumber, ref}) =>
                owner === null
                  ? monitorText(
                      "from",
                      scheduler.pidFor(ownerNumber),
                      ERTS.referenceOfKey(key),
                    )
                  : monitorText("from", owner.pid, ref),
            ),
          ];

          // The BEAM keeps aliases, suspends and the monitor_nodes flag with the monitors. It doesn't
          // print them, but a process that has only those gets an empty list. The flag's counters stay
          // at 0 when it's turned off.
          const hasLinkList =
            links.length > 0 ||
            process.aliases?.size > 0 ||
            process.suspending?.size > 0 ||
            process.suspendedBy !== null ||
            [...(process.flags ?? [])].some(
              ([flagName, value]) =>
                flagName.startsWith("monitor_nodes") &&
                Type.integerToBigInt(value) > 0n,
            );

          return processLines(
            process.pid,
            stateText(process),
            process.registeredName,
            process.initialCall,
            process.mailbox.length,
            hasLinkList ? links : null,
          );
        });
      },
    };

    return Type.bitstring(reports[name]().join("\n") + "\n");
  },
  // End _system_info_report/1
  // Deps: []

  // Converts the text of a float, given as a Uint8Array, to a boxed float, or gives JS null if it isn't the text of
  // a finite float.
  // Start _text_to_float/1
  "_text_to_float/1": (bytes) => {
    // The BEAM reads the text only up to the first NUL. The bytes are cut before they're decoded, since the ones after
    // the NUL don't have to be valid UTF-8.
    const nulIndex = bytes.indexOf(0);

    const text = Bitstring.toText(
      Bitstring.fromBytes(
        nulIndex === -1 ? bytes : bytes.subarray(0, nulIndex),
      ),
    );

    // The BEAM takes a comma as the decimal point too.
    const floatRegex = /^[+-]?\d+[.,]\d+([eE][+-]?\d+)?$/;

    if (!floatRegex.test(text)) {
      return null;
    }

    const value = Number(text.replace(",", "."));

    // Text too large for a float gives Infinity, which the BEAM refuses.
    return Number.isFinite(value) ? Type.float(value) : null;
  },
  // End _text_to_float/1
  // Deps: []

  // Returns the term as a JS number when it's an integer that fits in 32 bits without a sign, or JS
  // null otherwise.
  // Start _uint32/1
  "_uint32/1": (term) => {
    if (!Type.isInteger(term)) {
      return null;
    }

    const value = Type.integerToBigInt(term);

    return value >= 0n && value < 2n ** 32n ? Number(value) : null;
  },
  // End _uint32/1
  // Deps: []

  // Start */2
  "*/2": (left, right) => {
    if (Type.isInteger(left) && Type.isInteger(right)) {
      const result = Type.integerMultiply(left, right);

      // The result is past the BEAM's integer size limit
      if (result === null) {
        Interpreter.raiseBifError("system_limit", "erlang", "*", [left, right]);
      }

      return result;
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
      const result = Type.integerAdd(left, right);

      // The result is past the BEAM's integer size limit
      if (result === null) {
        Interpreter.raiseBifError("system_limit", "erlang", "+", [left, right]);
      }

      return result;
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
      const result = Type.integerSubtract(left, right);

      // The result is past the BEAM's integer size limit
      if (result === null) {
        Interpreter.raiseBifError("system_limit", "erlang", "-", [left, right]);
      }

      return result;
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

  // When the bad part of the data comes after 40,000 bytes or more, the BEAM raises from a later step of
  // its own work, as adler32/2 with the sum so far and what's left of the data. Here the error is always
  // the one of the call as written.
  // Start adler32/1
  "adler32/1": (data) => {
    const checksum = Erlang["_adler32_iodata/2"](data, 1);

    if (checksum === null) {
      Interpreter.raiseBifError("badarg", "erlang", "adler32", [data]);
    }

    return Type.integer(checksum);
  },
  // End adler32/1
  // Deps: [:erlang._adler32_iodata/2]

  // A start sum with a half of 65521 or more, which no data gives, is reduced with a plain modulo.
  // The BEAM can give another result only for data made of nothing but 1-byte pieces, when the high half
  // is that large. There the result depends on the zlib it's linked against: stock zlib subtracts 65521
  // only once for such a piece, and zlib-ng reduces fully, like here.
  //
  // The error for bad data can have other arguments on the BEAM (see adler32/1).
  // Start adler32/2
  "adler32/2": (start, data) => {
    const startSum = Erlang["_uint32/1"](start);

    const checksum =
      startSum === null ? null : Erlang["_adler32_iodata/2"](data, startSum);

    if (checksum === null) {
      Interpreter.raiseBifError("badarg", "erlang", "adler32", [start, data]);
    }

    return Type.integer(checksum);
  },
  // End adler32/2
  // Deps: [:erlang._adler32_iodata/2, :erlang._uint32/1]

  // Start adler32_combine/3
  "adler32_combine/3": (first, second, secondSize) => {
    const args = [first, second, secondSize];
    const numbers = args.map((arg) => Erlang["_uint32/1"](arg));

    if (numbers.includes(null)) {
      Interpreter.raiseBifError("badarg", "erlang", "adler32_combine", args);
    }

    // The BEAM doesn't call zlib for an empty second piece.
    if (numbers[2] === 0) {
      return first;
    }

    return Type.integer(Erlang_Zlib["_adler32_combine/3"](...numbers));
  },
  // End adler32_combine/3
  // Deps: [:erlang._uint32/1, :zlib._adler32_combine/3]

  // Start alias/1
  "alias/1": (options) => {
    const scheduler = Interpreter.scheduler();

    // The BEAM gives no cause for a bad option.
    const raiseBadarg = () =>
      Interpreter.raiseBifError("badarg", "erlang", "alias", [options]);

    if (!Type.isProperList(options)) {
      raiseBadarg();
    }

    let mode = "explicit_unalias";
    let priority = false;

    for (const option of Type.listItems(options)) {
      const name = Type.isAtom(option) ? Type.atomToString(option) : null;

      switch (name) {
        case "explicit_unalias":
        case "reply":
          mode = name;
          break;

        case "priority":
          priority = true;
          break;

        default:
          raiseBadarg();
      }
    }

    const ref = ERTS.uniqueReference();
    scheduler.alias(scheduler.current(), ref, mode, priority);

    return ref;
  },
  // End alias/1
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
    // The max tuple size on the BEAM
    const MAX_ARITY = 16_777_215;

    if (!Type.isTuple(tuple) || Type.tupleSize(tuple) >= MAX_ARITY) {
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
    const errorReason = Interpreter.applyArgsError(
      args,
      Interpreter.MAX_APPLY2_ARGS,
    );

    if (errorReason !== null) {
      ERTS.callStack.revealApplyCaller(true);
      Interpreter.raiseBifError(errorReason, "erlang", "apply", [fun, args]);
    }

    if (!Type.isAnonymousFunction(fun)) {
      ERTS.callStack.revealApplyCaller();
      ERTS.callStack.hideErlangFrame("apply");
      Interpreter.raiseFunCallError(fun, []);
    }

    const argsArray = Type.listToArray(args);

    if (!Interpreter.canCallFun(fun, argsArray)) {
      ERTS.callStack.revealApplyCaller();
      ERTS.callStack.hideErlangFrame("apply");
      Interpreter.raiseFunCallError(fun, argsArray);
    }

    ERTS.callStack.hideErlangFrame("apply");

    return Interpreter.callAnonymousFunctionSync(fun, argsArray);
  },
  // End apply/2
  // Deps: []

  // Compiled code calls it through Interpreter.applySync().
  // Start apply/3
  "apply/3": (module, fun, args) => {
    Interpreter.prepareApply(module, fun, args);

    const context = Interpreter.buildContext({module: Type.nil()});

    return Interpreter.callNamedFunction(module, fun, args, context);
  },
  // End apply/3
  // Deps: []

  // Start atom_to_binary/2
  "atom_to_binary/2": (atom, encoding) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "atom_to_binary", [
        atom,
        encoding,
      ]);
    };

    if (!Type.isAtom(atom)) {
      raiseBadarg();
    }

    const text = Type.atomToString(atom);

    switch (Type.atomText(encoding)) {
      case "latin1": {
        const bytes = new Uint8Array(text.length);

        for (let i = 0; i < text.length; ++i) {
          const charCode = text.charCodeAt(i);

          if (charCode > 255) {
            raiseBadarg();
          }

          bytes[i] = charCode;
        }

        return Bitstring.fromBytes(bytes);
      }

      case "unicode":
      case "utf8":
        return Type.bitstring(text);

      default:
        raiseBadarg();
    }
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

    const result = Type.integerBand(integer1, integer2);

    // The result is past the BEAM's integer size limit, which takes two negative integers. The BEAM
    // doesn't raise here, it returns a broken term that isn't an integer and fails guards. The
    // client has no such term, so it raises like the other operators.
    if (result === null) {
      Interpreter.raiseBifError("system_limit", "erlang", "band", [
        integer1,
        integer2,
      ]);
    }

    return result;
  },
  // End band/2
  // Deps: []

  // Private in OTP. The functions that turn a text into an integer call it when erts_internal returns
  // big. Compiling the OTP code would add about 2 KB gzipped to every page that turns a text into an
  // integer.
  // Start big_binary_to_int/2
  "big_binary_to_int/2": (binary, base) => {
    return Erlang_Erts_Internal["_parse_integer/2"](binary, base);
  },
  // End big_binary_to_int/2
  // Deps: [:erts_internal._parse_integer/2]

  // Start binary_part/2
  "binary_part/2": (subject, range) => {
    const result =
      Type.isTuple(range) && Type.tupleSize(range) === 2
        ? Erlang["_binary_part/3"](
            subject,
            Type.tupleGet(range, 0),
            Type.tupleGet(range, 1),
          )
        : null;

    if (result === null) {
      Interpreter.raiseBifError("badarg", "erlang", "binary_part", [
        subject,
        range,
      ]);
    }

    return result;
  },
  // End binary_part/2
  // Deps: [:erlang._binary_part/3]

  // Start binary_part/3
  "binary_part/3": (subject, start, length) => {
    const result = Erlang["_binary_part/3"](subject, start, length);

    if (result === null) {
      Interpreter.raiseBifError("badarg", "erlang", "binary_part", [
        subject,
        start,
        length,
      ]);
    }

    return result;
  },
  // End binary_part/3
  // Deps: [:erlang._binary_part/3]

  // Start binary_to_atom/2
  "binary_to_atom/2": (binary, encoding) => {
    const {name, error} = Erlang["_binary_atom_text/2"](binary, encoding);

    if (error !== undefined) {
      Interpreter.raiseBifError(error, "erlang", "binary_to_atom", [
        binary,
        encoding,
      ]);
    }

    return Type.atom(name);
  },
  // End binary_to_atom/2
  // Deps: [:erlang._binary_atom_text/2]

  // Start binary_to_existing_atom/2
  "binary_to_existing_atom/2": (binary, encoding) => {
    const {name, error} = Erlang["_binary_atom_text/2"](binary, encoding);

    const atom = error === undefined ? Erlang["_existing_atom/1"](name) : null;

    if (atom === null) {
      // The BEAM raises badarg for a name over the limit too, since no atom can have it.
      Interpreter.raiseBifError("badarg", "erlang", "binary_to_existing_atom", [
        binary,
        encoding,
      ]);
    }

    return atom;
  },
  // End binary_to_existing_atom/2
  // Deps: [:erlang._binary_atom_text/2, :erlang._existing_atom/1]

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

    const float = Erlang["_text_to_float/1"](Bitstring.toBytes(binary));

    if (float === null) {
      raiseBadarg();
    }

    return float;
  },
  // End binary_to_float/1
  // Deps: [:erlang._text_to_float/1]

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

  // Start binary_to_list/3
  "binary_to_list/3": (binary, start, stop) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "binary_to_list", [
        binary,
        start,
        stop,
      ]);
    };

    if (
      !Type.isBinary(binary) ||
      !Type.isInteger(start) ||
      !Type.isInteger(stop)
    ) {
      raiseBadarg();
    }

    // Positions are 1-based and both ends are included.
    const firstPosition = Type.integerToNumber(start);
    const lastPosition = Type.integerToNumber(stop);

    if (
      firstPosition < 1 ||
      firstPosition > lastPosition ||
      lastPosition > Bitstring.byteCount(binary)
    ) {
      raiseBadarg();
    }

    const bytes = Bitstring.toBytes(binary).subarray(
      firstPosition - 1,
      lastPosition,
    );

    return Type.list(Array.from(bytes, (byte) => Type.integer(byte)));
  },
  // End binary_to_list/3
  // Deps: []

  // Start binary_to_term/1
  "binary_to_term/1": (binary) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "binary_to_term", [binary]);
    };

    return Erlang["_decode_external_term/3"](binary, Type.atom, raiseBadarg)
      .term;
  },
  // End binary_to_term/1
  // Deps: [:erlang._decode_external_term/3]

  // Start binary_to_term/2
  "binary_to_term/2": (binary, opts) => {
    const raiseBadarg = (cause = null) => {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "binary_to_term",
        [binary, opts],
        "erl_erts_errors",
        cause,
      );
    };

    if (!Type.isProperList(opts)) {
      raiseBadarg("badopt");
    }

    let isSafe = false;
    let returnsUsed = false;

    for (const opt of Type.listItems(opts)) {
      if (Interpreter.isStrictlyEqual(opt, Type.atom("used"))) {
        returnsUsed = true;
      } else if (Interpreter.isStrictlyEqual(opt, Type.atom("safe"))) {
        isSafe = true;
      } else {
        raiseBadarg("badopt");
      }
    }

    const {term, usedBytes} = Erlang["_decode_external_term/3"](
      binary,
      isSafe ? Erlang["_existing_atom/1"] : Type.atom,
      raiseBadarg,
    );

    return returnsUsed ? Type.tuple([term, Type.integer(usedBytes)]) : term;
  },
  // End binary_to_term/2
  // Deps: [:erlang._decode_external_term/3, :erlang._existing_atom/1]

  // Decodes the term that the binary holds. Returns {term, usedBytes}, with the number of the bytes
  // read as a JS number. buildAtom takes an atom's name, a JS string, and returns the atom, or JS null
  // to refuse it. raiseBadarg raises, since the error holds the caller's own arguments.
  // Start _decode_external_term/3
  "_decode_external_term/3": (binary, buildAtom, raiseBadarg) => {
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
    const NEW_FUN_EXT = 112;
    const EXPORT_EXT = 113;
    const NEW_REFERENCE_EXT = 114;
    const SMALL_ATOM_EXT = 115;
    const MAP_EXT = 116;
    const ATOM_UTF8_EXT = 118;
    const SMALL_ATOM_UTF8_EXT = 119;
    const V4_PORT_EXT = 120;
    const LOCAL_EXT = 121;

    const raiseInvalid = raiseBadarg;

    const buildAtomOrRaise = (name) => {
      const atom = buildAtom(name);
      if (atom === null) raiseInvalid();

      return atom;
    };

    // Where the hash of the local form being decoded is, or null outside one.
    let localHashOffset = null;

    // Decodes the term at the offset, with the containers it's inside kept on a
    // stack of our own, so a term can nest deeper than the JS stack allows. The
    // terms are read in the order they're written in.
    const decodeTerm = (dataView, bytes, offset) => {
      const outerContainers = [];
      let container = null;
      let currentOffset = offset;

      while (true) {
        const decoded = decodeLeafOrOpenContainer(
          dataView,
          bytes,
          currentOffset,
        );

        currentOffset = decoded.newOffset;
        let term = decoded.term;

        if (term === null) {
          outerContainers.push(container);
          container = decoded;

          if (container.itemsLeft > 0) continue;

          // An empty tuple, map, record or fun

          term = closeContainer(container, bytes, currentOffset);
          container = outerContainers.pop();
        }

        // The term can be the last item of its container, and that container the
        // last item of the one around it
        while (container !== null) {
          addToContainer(container, term);

          if (container.itemsLeft > 0) break;

          term = closeContainer(container, bytes, currentOffset);
          container = outerContainers.pop();
        }

        if (container === null) return {term, newOffset: currentOffset};
      }
    };

    // A container whose items are still being decoded, told from a decoded leaf
    // by its null term. The items array grows as they come, as the count is the
    // input's word and can be far more than the input holds. A map's items are
    // only the key that waits for its value, the pairs before it are in the map.
    const openContainer = (kind, itemCount, newOffset) => ({
      term: null,
      newOffset,
      kind,
      items: [],
      itemsLeft: itemCount,
      map: kind === "map" ? Type.emptyMapFor(itemCount / 2) : null,
      // A record's definition, set by the record decoder
      definition: null,
      // A fun's fields other than its free vars, set by the fun decoder
      funFields: null,
      // A local form's hash and where it is, set by the local form decoder
      hash: null,
      hashOffset: null,
    });

    const addToContainer = (container, term) => {
      --container.itemsLeft;

      if (container.map !== null && container.items.length === 1) {
        putPair(container, container.items.pop(), term);
      } else {
        container.items.push(term);
      }
    };

    const putPair = (container, key, value) => {
      const map = Type.mapPut(container.map, key, value);

      // Spec: MAP_EXT keys must be unique. OTP raises badarg on duplicates;
      // without this check we'd silently apply Type.mapPut's last-write-wins
      // semantics and diverge from OTP.
      if (Type.mapSize(map) === Type.mapSize(container.map)) raiseInvalid();

      container.map = map;
    };

    const closeContainer = (container, bytes, endOffset) => {
      const {definition, funFields, items, kind, map} = container;

      switch (kind) {
        case "fun":
          return closeNewFun(funFields, items);

        case "list":
          // LIST_EXT with length=0 collapses to its tail. OTP accepts this and
          // returns the tail term as-is (e.g. <<131,108,0,0,0,0,97,1>> decodes
          // to the integer 1). Without this short-circuit, Type.improperList([tail])
          // below would crash with HologramInterpreterError ("improper list must
          // have at least 2 items").
          if (items.length === 1) return items[0];

          // A list tail gives the BEAM's term by itself: improperList([1, [2]])
          // is the proper list [1, 2].
          return Type.improperList(items);

        case "map":
          return map;

        case "local":
          return closeLocal(container, bytes, endOffset);

        case "record":
          return Type.nativeRecord(definition, items);

        case "tuple":
          return Type.tuple(items);
      }
    };

    // Sync dispatcher. The COMPRESSED tag is intentionally NOT handled here -
    // OTP only allows it at the top level (immediately after the version byte),
    // so a nested tag 80 falls to the default case and raises. Keeping this
    // function sync avoids a Promise allocation per term, which matters for
    // deeply nested / large terms. FUN_EXT (tag 117) is intentionally
    // rejected forever - OTP itself stopped decoding it in OTP 23.
    const decodeLeafOrOpenContainer = (dataView, bytes, offset) => {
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
          return openContainer(
            "tuple",
            dataView.getUint8(offset + 1),
            offset + 2,
          );

        case LARGE_TUPLE_EXT:
          return openContainer(
            "tuple",
            dataView.getUint32(offset + 1),
            offset + 5,
          );

        case NIL_EXT:
          return {term: Type.list(), newOffset: offset + 1};

        case STRING_EXT:
          return decodeString(dataView, bytes, offset + 1);

        case LIST_EXT:
          // The tail comes after the items the length counts
          return openContainer(
            "list",
            dataView.getUint32(offset + 1) + 1,
            offset + 5,
          );

        case MAP_EXT:
          return openContainer(
            "map",
            dataView.getUint32(offset + 1) * 2,
            offset + 5,
          );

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

        case NEW_FUN_EXT:
          return decodeNewFun(dataView, bytes, offset + 1);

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

      // The BEAM's integers have at most 524280 bytes. It counts the bytes, not
      // the value, so zero bytes at the top are refused too.
      if (n > 524_280 || offset + 5 + n > bytes.length) raiseInvalid();

      // Shifting byte by byte would be quadratic in the byte count.
      let value = Type.integerToBigInt(
        Bitstring.toInteger(
          Bitstring.fromBytes(bytes.subarray(offset + 5, offset + 5 + n)),
          "unsigned",
          "little",
        ),
      );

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
        term: buildAtomOrRaise(atomString),
        newOffset: offset + 2 + length,
      };
    };

    const decodeSmallAtom = (dataView, bytes, offset, isUtf8) => {
      const length = dataView.getUint8(offset);
      if (offset + 1 + length > bytes.length) raiseInvalid();

      const atomBytes = bytes.slice(offset + 1, offset + 1 + length);
      const atomString = decodeAtomBytes(atomBytes, isUtf8);

      return {
        term: buildAtomOrRaise(atomString),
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

      // The BEAM refuses a field with no NUL
      if (!floatBytes.includes(0)) raiseInvalid();

      const float = Erlang["_text_to_float/1"](floatBytes);
      if (float === null) raiseInvalid();

      return {
        term: float,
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
    // The term is the container's one item, so local forms nest like tuples.
    const decodeLocal = (dataView, bytes, offset) => {
      const container = openContainer("local", 1, offset + 4);
      container.hash = dataView.getUint32(offset);
      container.hashOffset = offset;

      localHashOffset = offset;

      return container;
    };

    // Checks the hash of a local form once its term is decoded.
    const closeLocal = (
      {hash, hashOffset, items, newOffset},
      bytes,
      endOffset,
    ) => {
      // OTP keeps track of one local form at a time. One nested in this term has
      // taken this one's place, and then OTP doesn't check this hash.
      if (localHashOffset === hashOffset) {
        const termHash = Erlang["_local_term_hash/1"](
          bytes.subarray(newOffset, endOffset),
        );

        if (hash !== termHash) raiseInvalid();

        localHashOffset = null;
      }

      return items[0];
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

    // OTP ignores the creation when the node's name is left out, and takes the node's own.
    const nodeCreation = (node, creation) =>
      node.isOmitted ? ERTS.nodeTable.clientCreation : creation;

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

      const isOwn = ERTS.nodeTable.isLocal(nodeResult.name, creation);

      // OTP limits the first ID word of the node's own references to 18 bits in every format.
      if (isOwn && idWords[0] > 0x3ffff) raiseInvalid();

      // OTP gives the node's own references 3 ID words: zeros fill up a shorter
      // one, and the words past the third are dropped.
      const ownIdWords = [0, 1, 2].map((i) => idWords[i] ?? 0);

      return {
        term: ERTS.copiedReference(
          nodeResult.name,
          creation,
          isOwn ? ownIdWords : idWords,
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
    // either. What OTP does validate is the 2-bit creation of the old formats, the
    // first ID word of a reference, see above, and the size of the node's own ids,
    // see below.

    // OTP limits the ID of the node's own PIDs to 28 bits
    const isValidPidId = (node, id, creation) =>
      !ERTS.nodeTable.isLocal(node, creation) || id <= 0xfffffff;

    // OTP limits the ID of the node's own ports to 60 bits
    const isValidPortId = (node, id, creation) =>
      !ERTS.nodeTable.isLocal(node, creation) || id <= 0xfffffffffffffffn;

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

    // OTP reads the old index and the old uniq of a fun only as
    // SMALL_INTEGER_EXT or INTEGER_EXT (OTP 28 also takes a big integer that
    // fits, OTP 29 doesn't).
    const decodeFunInteger = (dataView, bytes, offset) => {
      const tag = bytes[offset];

      if (tag !== SMALL_INTEGER_EXT && tag !== INTEGER_EXT) raiseInvalid();

      const result = decodeTerm(dataView, bytes, offset);

      return {
        number: Type.integerToNumber(result.term),
        newOffset: result.newOffset,
      };
    };

    // Format: Size (uint32 BE) | Arity | NewUniq (16 bytes) | NewIndex (int32
    // BE) | NumFree (uint32 BE) | Module | OldIndex | OldUniq | Pid | free
    // vars. OTP ignores Size and decodes by structure, and keeps no pid. The
    // fun is found by its module, new uniq and new index once the page holds
    // its code, as on the BEAM with its module loaded. Without that code it
    // still decodes, and a call raises.
    const decodeNewFun = (dataView, bytes, offset) => {
      const arity = dataView.getUint8(offset + 4);

      if (offset + 21 > bytes.length) raiseInvalid();

      const newUniq = Bitstring.fromBytes(bytes.slice(offset + 5, offset + 21));

      const index = dataView.getInt32(offset + 21);
      const numFree = dataView.getUint32(offset + 25);

      if (numFree > 255) raiseInvalid();

      const moduleResult = decodeAtomTerm(dataView, bytes, offset + 29);

      const oldIndexResult = decodeFunInteger(
        dataView,
        bytes,
        moduleResult.newOffset,
      );

      const oldUniqResult = decodeFunInteger(
        dataView,
        bytes,
        oldIndexResult.newOffset,
      );

      let currentOffset = oldUniqResult.newOffset;

      switch (bytes[currentOffset]) {
        case PID_EXT:
          currentOffset = decodePid(
            dataView,
            bytes,
            currentOffset + 1,
          ).newOffset;
          break;

        case NEW_PID_EXT:
          currentOffset = decodeNewPid(
            dataView,
            bytes,
            currentOffset + 1,
          ).newOffset;
          break;

        default:
          raiseInvalid();
      }

      // The free vars are the container's items, so they nest like a tuple's
      const container = openContainer("fun", numFree, currentOffset);

      container.funFields = {
        arity,
        index,
        module: moduleResult.term,
        newUniq,
        oldIndex: oldIndexResult.number,
        oldUniq: oldUniqResult.number,
      };

      return container;
    };

    const closeNewFun = (fields, env) => {
      const fun = Type.compiledFunction(
        fields.module,
        null,
        fields.arity,
        fields.index,
        fields.oldUniq,
        env,
        Interpreter.PENDING_LAMBDA,
        fields.newUniq,
        fields.oldIndex,
      );

      const entry = Interpreter.resolveCompiledFun(fun);

      // When the page already holds the fun's code, the fun takes that code's old index and old
      // uniq, as on the BEAM when the module was loaded before the decode. A fun resolved later
      // keeps the ones it was decoded with, as on the BEAM when the decode came first.
      if (entry !== null) {
        fun.oldIndex = null;
        fun.oldUniq = entry.oldUniq;
      }

      return fun;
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

      const definition = Type.sharedNativeRecordDefinition(
        moduleResult.term,
        nameResult.term,
        exportedByte === 1,
        fieldNames,
      );

      // The values are the container's items, so they nest like a tuple's
      const container = openContainer("record", fieldCount, currentOffset);
      container.definition = definition;

      return container;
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
      // case in the tag switch.
      // Format: 80 | UncompressedSize (uint32 BE) | zlib-compressed payload.
      if (dataView.getUint8(1) === COMPRESSED) {
        if (bytes.length < 6) raiseInvalid();

        const uncompressedSize = dataView.getUint32(2, false);

        const {output: decompressed, bytesRead} = Erlang_Zlib["_inflate/2"](
          bytes.subarray(6),
          uncompressedSize,
        );

        const decompressedView = new DataView(
          decompressed.buffer,
          decompressed.byteOffset,
          decompressed.byteLength,
        );

        const {term} = decodeTerm(decompressedView, decompressed, 0);

        // Bytes past the first term are ignored here too, as in OTP, and the
        // used size counts the whole compressed payload.
        return {term, usedBytes: 6 + bytesRead};
      }

      // OTP silently ignores any bytes past the first term:
      // term_to_binary(42) <> "garbage" decodes to 42.
      const {term, newOffset} = decodeTerm(dataView, bytes, 1);

      return {term, usedBytes: newOffset};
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
  // End _decode_external_term/3
  // Deps: [:erlang._local_term_hash/1, :erlang._text_to_float/1, :zlib._inflate/2]

  // Start bit_size/1
  "bit_size/1": (term) => {
    if (!Type.isBitstring(term)) {
      Interpreter.raiseBifError("badarg", "erlang", "bit_size", [term]);
    }

    return Type.integer(Bitstring.calculateBitCount(term));
  },
  // End bit_size/1
  // Deps: []

  // Start bitstring_to_list/1
  "bitstring_to_list/1": (bitstring) => {
    if (!Type.isBitstring(bitstring)) {
      Interpreter.raiseBifError("badarg", "erlang", "bitstring_to_list", [
        bitstring,
      ]);
    }

    const bitCount = Bitstring.calculateBitCount(bitstring);
    const leftoverBitCount = bitCount % 8;
    const wholeByteCount = (bitCount - leftoverBitCount) / 8;

    const items = Array.from(
      Bitstring.toBytes(bitstring).subarray(0, wholeByteCount),
      (byte) => Type.integer(byte),
    );

    if (leftoverBitCount !== 0) {
      items.push(
        Bitstring.takeChunk(bitstring, 8 * wholeByteCount, leftoverBitCount),
      );
    }

    return Type.list(items);
  },
  // End bitstring_to_list/1
  // Deps: []

  // Start bnot/1
  "bnot/1": (integer) => {
    if (!Type.isInteger(integer)) {
      Interpreter.raiseBifError("badarith", "erlang", "bnot", [integer]);
    }

    const result = Type.integerBnot(integer);

    // The result is past the BEAM's integer size limit
    if (result === null) {
      Interpreter.raiseBifError("system_limit", "erlang", "bnot", [integer]);
    }

    return result;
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
    const result = Type.integerBsl(integer, shift);

    // The result is past the BEAM's integer size limit
    if (result === null) {
      Interpreter.raiseBifError("system_limit", "erlang", "bsl", [
        integer,
        shift,
      ]);
    }

    return result;
  },
  // End bsl/2
  // Deps: []

  // Start bsr/2
  "bsr/2": (integer, shift) => {
    if (!Type.isInteger(integer) || !Type.isInteger(shift)) {
      Interpreter.raiseBifError("badarith", "erlang", "bsr", [integer, shift]);
    }

    // A negative shift shifts the other way, like bsl/2 with the positive shift
    const result = Type.integerBsr(integer, shift);

    // The result is past the BEAM's integer size limit
    if (result === null) {
      Interpreter.raiseBifError("system_limit", "erlang", "bsr", [
        integer,
        shift,
      ]);
    }

    return result;
  },
  // End bsr/2
  // Deps: []

  // TODO: in #2311, make this use up the given number of the calling process's reductions. Until then
  // it's a placeholder that checks its argument and counts nothing.
  // Start bump_reductions/1
  "bump_reductions/1": (reductions) => {
    // The BEAM takes only small integers.
    if (
      !Type.isInteger(reductions) ||
      reductions < 0 ||
      reductions >= 2n ** 59n
    ) {
      Interpreter.raiseBifError("badarg", "erlang", "bump_reductions", [
        reductions,
      ]);
    }

    return Type.boolean(true);
  },
  // End bump_reductions/1
  // Deps: []

  // Start bxor/2
  "bxor/2": (integer1, integer2) => {
    if (!Type.isInteger(integer1) || !Type.isInteger(integer2)) {
      Interpreter.raiseBifError("badarith", "erlang", "bxor", [
        integer1,
        integer2,
      ]);
    }

    const result = Type.integerBxor(integer1, integer2);

    // The result is past the BEAM's integer size limit
    if (result === null) {
      Interpreter.raiseBifError("system_limit", "erlang", "bxor", [
        integer1,
        integer2,
      ]);
    }

    return result;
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

  // Start cancel_timer/1
  "cancel_timer/1": (ref, canWait = false) => {
    return Erlang["_stop_or_read_timer/4"]("cancel_timer", ref, null, canWait);
  },
  // End cancel_timer/1
  // Deps: [:erlang._stop_or_read_timer/4]

  // Start cancel_timer/2
  "cancel_timer/2": (ref, options, canWait = false) => {
    return Erlang["_stop_or_read_timer/4"](
      "cancel_timer",
      ref,
      options,
      canWait,
    );
  },
  // End cancel_timer/2
  // Deps: [:erlang._stop_or_read_timer/4]

  // Runs the on_load function of a module whose loading waits for it, and returns its result.
  // Start call_on_load_function/1
  "call_on_load_function/1": (module) => {
    const name = Type.isAtom(module) ? Type.atomToString(module) : null;

    if (name === null || !ERTS.codeLoader.hasPendingCode(name)) {
      Interpreter.raiseBifError("badarg", "erlang", "call_on_load_function", [
        module,
      ]);
    }

    return ERTS.codeLoader.callOnLoad(name);
  },
  // End call_on_load_function/1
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

  // Start check_old_code/1
  "check_old_code/1": (module) => {
    if (!Type.isAtom(module)) {
      Interpreter.raiseBifError("badarg", "erlang", "check_old_code", [module]);
    }

    return Type.boolean(ERTS.codeTable.hasOldCode(Type.atomToString(module)));
  },
  // End check_old_code/1
  // Deps: []

  // The error for bad data can have other arguments on the BEAM (see adler32/1).
  // Start crc32/1
  "crc32/1": (data) => {
    let binary;

    try {
      binary = Erlang["iolist_to_binary/1"](data);
    } catch (error) {
      // Re-raise with this function's own identity - the BEAM reports the
      // called function's frame, not the delegate's.
      if (error instanceof HologramBoxedError) {
        Interpreter.raiseBifError("badarg", "erlang", "crc32", [data]);
      }

      // A JavaScript failure, like one to allocate the result, is passed on
      throw error;
    }

    return Type.integer(Erlang_Zlib["_crc32/2"](Bitstring.toBytes(binary), 0));
  },
  // End crc32/1
  // Deps: [:erlang.iolist_to_binary/1, :zlib._crc32/2]

  // The error for bad data can have other arguments on the BEAM (see adler32/1).
  // Start crc32/2
  "crc32/2": (start, data) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "crc32", [start, data]);
    };

    const startSum = Erlang["_uint32/1"](start);

    if (startSum === null) {
      raiseBadarg();
    }

    let binary;

    try {
      binary = Erlang["iolist_to_binary/1"](data);
    } catch (error) {
      // Re-raise with this function's own identity - the BEAM reports the
      // called function's frame, not the delegate's.
      if (error instanceof HologramBoxedError) {
        raiseBadarg();
      }

      // A JavaScript failure, like one to allocate the result, is passed on
      throw error;
    }

    return Type.integer(
      Erlang_Zlib["_crc32/2"](Bitstring.toBytes(binary), startSum),
    );
  },
  // End crc32/2
  // Deps: [:erlang._uint32/1, :erlang.iolist_to_binary/1, :zlib._crc32/2]

  // Start crc32_combine/3
  "crc32_combine/3": (first, second, secondSize) => {
    const args = [first, second, secondSize];
    const numbers = args.map((arg) => Erlang["_uint32/1"](arg));

    if (numbers.includes(null)) {
      Interpreter.raiseBifError("badarg", "erlang", "crc32_combine", args);
    }

    return Type.integer(Erlang_Zlib["_crc32_combine/3"](...numbers));
  },
  // End crc32_combine/3
  // Deps: [:erlang._uint32/1, :zlib._crc32_combine/3]

  // Start date/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "date/0": () => {
    return Type.tupleGet(Erlang["localtime/0"](), 0);
  },
  // End date/0
  // Deps: [:erlang.localtime/0]

  // Start decode_packet/3
  "decode_packet/3": (type, bitstring, options) => {
    const MAX_UINT = 0xffffffff;

    const raiseBadarg = (cause) => {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "decode_packet",
        [type, bitstring, options],
        undefined,
        cause,
      );
    };

    let typeName;

    if (type === 0) {
      typeName = "raw";
    } else if (type === 1 || type === 2 || type === 4) {
      typeName = String(type);
    } else if (
      Type.isAtom(type) &&
      [
        "raw",
        "asn1",
        "sunrm",
        "cdr",
        "fcgi",
        "line",
        "tpkt",
        "ssl_tls",
        "http",
        "httph",
        "http_bin",
        "httph_bin",
      ].includes(Type.atomToString(type))
    ) {
      typeName = Type.atomToString(type);
    } else {
      raiseBadarg("badopt");
    }

    if (!Type.isBinary(bitstring) || !Type.isProperList(options)) {
      raiseBadarg();
    }

    // 0 means no limit.
    let maxLength = 0;
    let truncateLength = 0;
    let delimiter = 10;

    // A repeated option overrides the earlier one.
    for (const option of Type.listItems(options)) {
      if (!Type.isTupleOfSize(option, 2)) {
        raiseBadarg();
      }

      const [key, value] = Type.tupleToArray(option);

      if (
        !Type.isAtom(key) ||
        !Type.isInteger(value) ||
        value < 0 ||
        value > MAX_UINT
      ) {
        raiseBadarg();
      }

      const keyName = Type.atomToString(key);

      if (keyName === "packet_size") {
        maxLength = value;
      } else if (keyName === "line_length") {
        truncateLength = value;
      } else if (
        keyName === "line_delimiter" &&
        typeName === "line" &&
        value <= 255
      ) {
        delimiter = value;
      } else {
        raiseBadarg();
      }
    }

    const bytes = Bitstring.toBytes(bitstring);

    const size = Erlang["_packet_get_length/5"](
      typeName,
      bytes,
      maxLength,
      truncateLength,
      delimiter,
    );

    if (size < 0) {
      return Type.tuple([Type.atom("error"), Type.atom("invalid")]);
    }

    if (size === 0 || size > bytes.length) {
      return Type.tuple([
        Type.atom("more"),
        size === 0 ? Type.atom("undefined") : Type.integer(size),
      ]);
    }

    let packet;

    if (typeName === "ssl_tls") {
      packet = Erlang["_packet_parse_ssl/2"](bitstring, size);
    } else if (typeName.startsWith("http")) {
      packet = Erlang["_packet_parse_http/3"](typeName, bitstring, size);
    } else {
      // The body as packet_get_body in OTP's packet_parser.h picks it. The other types keep
      // their header.
      const bodyStart = Type.isInteger(type) ? type : 0;
      const bodyEnd = typeName === "fcgi" ? size - bytes[6] : size;

      packet = Bitstring.takeChunk(
        bitstring,
        bodyStart * 8,
        (bodyEnd - bodyStart) * 8,
      );
    }

    const rest = Bitstring.takeChunk(
      bitstring,
      size * 8,
      (bytes.length - size) * 8,
    );

    return Type.tuple([Type.atom("ok"), packet, rest]);
  },
  // End decode_packet/3
  // Deps: [:erlang._packet_get_length/5, :erlang._packet_parse_http/3, :erlang._packet_parse_ssl/2]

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

  // Deleting a module that came with the page gives true and changes nothing, since calls to it have to
  // keep working, as on the server, where the code server loads it again. So it has no old code, and
  // deleting it again gives true too. So does deleting a module once its code was deleted and purged.
  // Start delete_module/1
  "delete_module/1": (module) => {
    const name = Type.isAtom(module) ? Type.atomToString(module) : null;

    if (name === null || ERTS.codeTable.hasOldCode(name)) {
      Interpreter.raiseBifError("badarg", "erlang", "delete_module", [module]);
    }

    return Type.atom(ERTS.codeTable.deleteModule(name) ? "true" : "undefined");
  },
  // End delete_module/1
  // Deps: []

  // Start demonitor/1
  "demonitor/1": (ref) => {
    return Erlang["_demonitor/2"](ref, null);
  },
  // End demonitor/1
  // Deps: [:erlang._demonitor/2]

  // Start demonitor/2
  "demonitor/2": (ref, options) => {
    return Erlang["_demonitor/2"](ref, options);
  },
  // End demonitor/2
  // Deps: [:erlang._demonitor/2]

  // The term is laid out as io_lib's ~p does it. The BEAM uses a C printer for debugging here, which
  // never breaks a line and writes some terms in another way, like 1.5 as 1.500000e+00.
  // Start display/1
  "display/1": (term) => {
    ERTS.standardDevices.display(term);
    return Type.boolean(true);
  },
  // End display/1
  // Deps: []

  // display_string/1, which prints to stderr, is Erlang code that calls this function, so it's
  // compiled.
  // Start display_string/2
  "display_string/2": (device, string) => {
    const raiseBadarg = (cause = null) =>
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "display_string",
        [device, string],
        "erl_erts_errors",
        cause,
      );

    const deviceName = Type.isAtom(device) ? Type.atomToString(device) : null;

    // On the BEAM, stdin stands for the terminal the OS process runs in. A browser has none, and
    // this is the error the BEAM gives without one, before it looks at the string.
    if (deviceName === "stdin") {
      raiseBadarg("enxio");
    }

    if (deviceName !== "stdout" && deviceName !== "stderr") {
      raiseBadarg();
    }

    let text = "";

    if (Type.isBinary(string)) {
      // The BEAM writes the bytes as they are, and a terminal shows the invalid ones as U+FFFD. Each
      // call is decoded on its own here, so a character split between two calls prints as U+FFFD
      // too, where a terminal would show the character.
      text = Bitstring.toDisplayText(string);
    } else if (Type.isProperList(string)) {
      for (const codePoint of Type.listItems(string)) {
        if (
          !Type.isInteger(codePoint) ||
          !Bitstring.isUnicodeScalarValue(Type.integerToNumber(codePoint))
        ) {
          raiseBadarg();
        }

        text += String.fromCodePoint(Type.integerToNumber(codePoint));
      }
    } else {
      raiseBadarg();
    }

    ERTS.standardDevices.write(
      deviceName === "stdout" ? "user" : "standard_error",
      text,
    );

    return Type.boolean(true);
  },
  // End display_string/2
  // Deps: []

  // The client never has distribution started, so there's nothing for this function to act on.
  // Start dist_ctrl_get_data/1
  "dist_ctrl_get_data/1": (handle) => {
    Interpreter.raiseBifError("notsup", "erlang", "dist_ctrl_get_data", [
      handle,
    ]);
  },
  // End dist_ctrl_get_data/1
  // Deps: []

  // The client never has distribution started, so there's nothing for this function to act on.
  // Start dist_ctrl_get_data_notification/1
  "dist_ctrl_get_data_notification/1": (handle) => {
    Interpreter.raiseBifError(
      "notsup",
      "erlang",
      "dist_ctrl_get_data_notification",
      [handle],
    );
  },
  // End dist_ctrl_get_data_notification/1
  // Deps: []

  // The client never has distribution started, so there's nothing for this function to act on.
  // Start dist_ctrl_get_opt/2
  "dist_ctrl_get_opt/2": (handle, opt) => {
    Interpreter.raiseBifError("notsup", "erlang", "dist_ctrl_get_opt", [
      handle,
      opt,
    ]);
  },
  // End dist_ctrl_get_opt/2
  // Deps: []

  // The client never has distribution started, so there's nothing for this function to act on.
  // Start dist_ctrl_input_handler/2
  "dist_ctrl_input_handler/2": (handle, pid) => {
    Interpreter.raiseBifError("notsup", "erlang", "dist_ctrl_input_handler", [
      handle,
      pid,
    ]);
  },
  // End dist_ctrl_input_handler/2
  // Deps: []

  // The client never has distribution started, so there's nothing for this function to act on.
  // Start dist_ctrl_put_data/2
  "dist_ctrl_put_data/2": (handle, data) => {
    Interpreter.raiseBifError("badarg", "erlang", "dist_ctrl_put_data", [
      handle,
      data,
    ]);
  },
  // End dist_ctrl_put_data/2
  // Deps: []

  // The client never has distribution started, so there's nothing for this function to act on.
  // Start dist_ctrl_set_opt/3
  "dist_ctrl_set_opt/3": (handle, opt, value) => {
    Interpreter.raiseBifError("notsup", "erlang", "dist_ctrl_set_opt", [
      handle,
      opt,
      value,
    ]);
  },
  // End dist_ctrl_set_opt/3
  // Deps: []

  // The client never has distribution started, so there's nothing for this function to act on.
  // Start dist_get_stat/1
  "dist_get_stat/1": (handle) => {
    Interpreter.raiseBifError("badarg", "erlang", "dist_get_stat", [handle]);
  },
  // End dist_get_stat/1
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

  // Start erase/0
  "erase/0": () => {
    const entries = Type.list(
      ERTS.processDictionary.entries().map((entry) => Type.tuple(entry)),
    );

    ERTS.processDictionary.clear();

    return entries;
  },
  // End erase/0
  // Deps: []

  // Start erase/1
  "erase/1": (key) => {
    return ERTS.processDictionary.delete(key) ?? Type.atom("undefined");
  },
  // End erase/1
  // Deps: []

  // Start error/1
  "error/1": (reason, raiser = null) => {
    Erlang["error/3"](reason, Type.atom("none"), Type.list(), raiser);
  },
  // End error/1
  // Deps: [:erlang.error/3]

  // Start error/2
  "error/2": (reason, args, raiser = null) => {
    Erlang["error/3"](reason, args, Type.list(), raiser);
  },
  // End error/2
  // Deps: [:erlang.error/3]

  // Compiled code passes the function that raises as raiser, a
  // [module, function, arity] array with the atom texts of the module and the
  // function. It names the raising frame when there is no caller frame, which is
  // the case with stacktraces off.
  // Start error/3
  "error/3": (reason, args, options, raiser = null) => {
    // The options count only when they are a proper list of {:error_info, map}
    // tuples, and the last one wins. Otherwise all of them are ignored,
    // mirroring the BEAM.
    let errorInfo = null;

    if (Type.isProperList(options)) {
      for (const option of Type.listItems(options)) {
        if (
          !Type.isRecordTuple(option, "error_info", 2) ||
          !Type.isMap(Type.tupleGet(option, 1))
        ) {
          errorInfo = null;
          break;
        }

        errorInfo = Type.tupleGet(option, 1);
      }
    }

    const error = HologramBoxedError.underived(reason);

    // The snapshot the error took still contains the dispatch frames of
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

    // A caller frame wins over the raiser, as it also has the file and line.
    const callerFrame =
      frames[callerIndex] ??
      (raiser === null
        ? null
        : {
            module: raiser[0],
            moduleIsAtom: true,
            function: raiser[1],
            arityOrArgs: raiser[2],
          });

    // The raising frame is attached unconditionally - message derivation
    // reads args and error_info from it in every environment. It is a copy,
    // because the caller's live frame must not be mutated: the caller may
    // rescue this error and keep executing.
    const raisingFrame = {
      module: callerFrame?.module ?? null,
      moduleIsAtom: callerFrame?.moduleIsAtom ?? false,
      function: callerFrame?.function ?? null,
      // A list (proper or improper) replaces the caller's arity, any other
      // term (including :none) keeps it, mirroring the BEAM. With no caller
      // frame and no raiser the arity is 0, as Elixir's message derivation
      // takes the length of anything that isn't an integer.
      arityOrArgs: Type.isList(args) ? args : (callerFrame?.arityOrArgs ?? 0),
      file: callerFrame?.file ?? null,
      line: callerFrame?.line ?? null,
      errorInfo,
      site: callerFrame?.site ?? 0,
    };

    error.stacktrace = [raisingFrame, ...frames.slice(callerIndex + 1)];

    // Message derivation may read args and error_info from the raising
    // frame, so the struct and message derive against the fixed trace.
    error.rederive();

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

  // Start exit/2
  "exit/2": (dest, reason) => {
    return Erlang["_exit/4"]("exit", dest, reason, null);
  },
  // End exit/2
  // Deps: [:erlang._exit/4]

  // Start exit/3
  "exit/3": (dest, reason, options) => {
    return Erlang["_exit/4"]("exit", dest, reason, options);
  },
  // End exit/3
  // Deps: [:erlang._exit/4]

  // Start exit_signal/2
  "exit_signal/2": (dest, reason) => {
    return Erlang["_exit/4"]("exit_signal", dest, reason, null);
  },
  // End exit_signal/2
  // Deps: [:erlang._exit/4]

  // Start exit_signal/3
  "exit_signal/3": (dest, reason, options) => {
    return Erlang["_exit/4"]("exit_signal", dest, reason, options);
  },
  // End exit_signal/3
  // Deps: [:erlang._exit/4]

  // Start external_size/1
  "external_size/1": (term) => {
    return Type.integer(Erlang["_encode_external_term/2"](term, {}).length);
  },
  // End external_size/1
  // Deps: [:erlang._encode_external_term/2]

  // As in OTP, the size is that of the uncompressed form, also with the compressed option.
  // Start external_size/2
  "external_size/2": (term, opts) => {
    const options = Erlang["_external_term_options/1"](opts);

    if (options === null) {
      Interpreter.raiseBifError("badarg", "erlang", "external_size", [
        term,
        opts,
      ]);
    }

    return Type.integer(
      Erlang["_encode_external_term/2"](term, options).length,
    );
  },
  // End external_size/2
  // Deps: [:erlang._encode_external_term/2, :erlang._external_term_options/1]

  // Given false, it leaves the code as it is: erts_code_purger:finish_after_on_load/2 drops it.
  // Start finish_after_on_load/2
  "finish_after_on_load/2": (module, isKept) => {
    const name = Type.isAtom(module) ? Type.atomToString(module) : null;

    if (
      name === null ||
      !Type.isBoolean(isKept) ||
      !ERTS.codeLoader.hasPendingCode(name)
    ) {
      Interpreter.raiseBifError("badarg", "erlang", "finish_after_on_load", [
        module,
        isKept,
      ]);
    }

    if (Type.isTrue(isKept)) {
      ERTS.codeLoader.finishOnLoad(name, true);
    }

    return Type.boolean(true);
  },
  // End finish_after_on_load/2
  // Deps: []

  // Start finish_loading/1
  "finish_loading/1": (preparedCodes) =>
    ERTS.codeLoader.finishLoadingTerm(preparedCodes),
  // End finish_loading/1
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
      if (HologramBoxedError.isError(error)) {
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
      // JavaScript's toFixed() can't be used here: it rounds the exact value, switches to
      // exponential notation from 1e21 and has a limit of 100 decimals. The BEAM has two paths:
      // its own conversion, which rounds the fraction scaled in float arithmetic, for values
      // up to 2^53 with at most 18 decimals, and C printf for everything else.
      const absVal = Math.abs(floatValue);
      const isPrintfPath = absVal > 2 ** 53 || decimals > 18;
      const scale = 10n ** BigInt(decimals);

      // All digits of the result, the last `decimals` of them after the decimal point
      let digits;

      if (isPrintfPath) {
        // printf rounds the exact value, ties to even, so the value is taken apart into
        // an integer significand and a power of 2
        const view = new DataView(new ArrayBuffer(8));
        view.setFloat64(0, absVal);
        const bits = view.getBigUint64(0);

        const exponentBits = Number(bits >> 52n);
        const fractionBits = bits & 0xfffffffffffffn;

        // Subnormals have no implicit leading bit
        const significand =
          exponentBits === 0 ? fractionBits : fractionBits | (1n << 52n);

        const binaryExponent = Math.max(exponentBits, 1) - 1075;
        const scaled = significand * scale;

        if (binaryExponent >= 0) {
          digits = scaled << BigInt(binaryExponent);
        } else {
          const shift = BigInt(-binaryExponent);
          const half = 1n << (shift - 1n);

          digits = scaled >> shift;
          const remainder = scaled - (digits << shift);

          if (remainder > half || (remainder === half && digits % 2n === 1n)) {
            digits += 1n;
          }
        }
      } else {
        const whole = Math.floor(absVal);

        // The BEAM rounds half away from zero, same as Math.round() for non-negative values
        const fraction = Math.round((absVal - whole) * Number(scale));

        // A fraction rounded up to the scale carries into the whole part
        digits = BigInt(whole) * scale + BigInt(fraction);
      }

      result = digits.toString().padStart(decimals + 1, "0");

      if (decimals > 0) {
        result = `${result.slice(0, -decimals)}.${result.slice(-decimals)}`;
      }

      if (floatValue < 0 || isNegativeZero) {
        result = "-" + result;
      }

      // The BEAM checks the buffer limit before it compacts the result
      if (result.length >= ERLANG_BUFFER_LIMIT) {
        raiseBadarg();
      }

      // With 0 decimals the BEAM's own conversion skips compacting, but the printf path
      // strips the trailing zeros of the whole part (e.g. 1.0e22 gives "1")
      if (isCompact && (decimals > 0 || isPrintfPath)) {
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
    // JavaScript's toString/toExponential lose the sign of -0, so we restore it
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
      "refc",
      "type",
      "uniq",
    ]);

    if (
      !Type.isAnonymousFunction(fun) ||
      !Type.isAtom(item) ||
      !validItems.has(Type.atomToString(item))
    ) {
      Interpreter.raiseBifError("badarg", "erlang", "fun_info", [fun, item]);
    }

    const itemName = Type.atomToString(item);
    const arity = Type.integer(fun.arity);
    const isExternal = fun.capturedModule !== null;

    if (isExternal) {
      // Erlang modules are prefixed with ":" (e.g. ":erlang"), Elixir modules are not
      const isErlangModule = fun.capturedModule.startsWith(":");

      const info = {
        module: isErlangModule
          ? Type.atom(fun.capturedModule.slice(1))
          : Type.alias(fun.capturedModule),
        name: Type.atom(fun.capturedFunction),
        arity,
        env: Type.list(),
        type: Type.atom("external"),
      };

      // The other items are known only for local funs.
      return Type.tuple([item, info[itemName] ?? Type.atom("undefined")]);
    }

    // A compiled fun made before its code was known gets its name once the code is there.
    Interpreter.resolveCompiledFun(fun);

    const identity = Erlang["_fun_identity/1"](fun);

    // A fun whose code the page doesn't hold has no name, as on the BEAM with its module unloaded.
    const name = fun.name === null ? Type.list() : Type.atom(fun.name);

    const info = {
      // The page's root process in each thread, so that a fun has the same info in all of them.
      pid: ERTS.INIT_PID,
      module: identity.module,
      new_index: Type.integer(identity.index),
      new_uniq: Bitstring.fromBytes(identity.newUniq),
      index: Type.integer(identity.oldIndex),
      uniq: Type.integer(identity.oldUniq),
      name,
      arity,
      env: Type.list(identity.env),
      // References to a fun aren't counted, so it's always the count of a fun just made.
      refc: Type.integer(1),
      type: Type.atom("local"),
    };

    return Type.tuple([item, info[itemName]]);
  },
  // End fun_info/2
  // Deps: [:erlang._fun_identity/1]

  // Start fun_info_mfa/1
  "fun_info_mfa/1": (fun) => {
    if (!Type.isAnonymousFunction(fun)) {
      Interpreter.raiseBifError("badarg", "erlang", "fun_info_mfa", [fun]);
    }

    return Type.tuple(
      ["module", "name", "arity"].map((item) =>
        Type.tupleGet(Erlang["fun_info/2"](fun, Type.atom(item)), 1),
      ),
    );
  },
  // End fun_info_mfa/1
  // Deps: [:erlang.fun_info/2]

  // Start fun_to_list/1
  "fun_to_list/1": (fun) => {
    if (!Type.isAnonymousFunction(fun)) {
      Interpreter.raiseBifError("badarg", "erlang", "fun_to_list", [fun]);
    }

    // The text has one char for each UTF-8 byte, and so does the list.
    const bytes = Array.from(ERTS.erlangTermPrinter.writeFun(fun), (char) =>
      Type.integer(char.charCodeAt(0)),
    );

    return Type.list(bytes);
  },
  // End fun_to_list/1
  // Deps: []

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

    const arityValue = Type.integerToBigInt(arity);

    // The BEAM takes only small integers (60-bit).
    if (arityValue < -(2n ** 59n) || arityValue >= 2n ** 59n) {
      raiseBadarg();
    }

    const moduleProxy = Interpreter.moduleProxy(module);

    if (typeof moduleProxy === "undefined") {
      return Type.boolean(false);
    }

    const name = Type.atomToString(functionName);

    // Every loaded BEAM module exports module_info/0 and module_info/1,
    // so they're reported for every module on the client too.
    if (name === "module_info" && (arityValue === 0n || arityValue === 1n)) {
      return Type.boolean(true);
    }

    return Type.boolean(moduleProxy.__exports__.has(`${name}/${arityValue}`));
  },
  // End function_exported/3
  // Deps: []

  // Start get/0
  "get/0": () => {
    return Type.list(
      ERTS.processDictionary.entries().map((entry) => Type.tuple(entry)),
    );
  },
  // End get/0
  // Deps: []

  // Start get/1
  "get/1": (key) => {
    return ERTS.processDictionary.get(key) ?? Type.atom("undefined");
  },
  // End get/1
  // Deps: []

  // Start get_keys/0
  "get_keys/0": () => {
    return Type.list(ERTS.processDictionary.entries().map(([key]) => key));
  },
  // End get_keys/0
  // Deps: []

  // Start get_keys/1
  "get_keys/1": (value) => {
    const keys = ERTS.processDictionary
      .entries()
      .filter(([_key, entryValue]) =>
        Interpreter.isStrictlyEqual(entryValue, value),
      )
      .map(([key]) => key);

    return Type.list(keys);
  },
  // End get_keys/1
  // Deps: []

  // The client can have a module without its info, which ships only with the module's module_info/0
  // or module_info/1. Then it raises undef for that function, like a call to any function that isn't
  // in the bundle.
  // Start get_module_info/1
  "get_module_info/1": (module) => {
    if (
      !Type.isAtom(module) ||
      typeof Interpreter.moduleProxy(module) === "undefined"
    ) {
      Interpreter.raiseBifError("badarg", "erlang", "get_module_info", [
        module,
      ]);
    }

    const info = Interpreter.moduleInfo(Type.atomToString(module));

    if (info === undefined) {
      Interpreter.raiseUndefinedFunctionError(module, "module_info", []);
    }

    return Type.keywordList([
      [Type.atom("module"), module],
      ...["exports", "attributes", "compile", "md5"].map((itemName) => [
        Type.atom(itemName),
        info[itemName],
      ]),
    ]);
  },
  // End get_module_info/1
  // Deps: []

  // Start get_module_info/2
  "get_module_info/2": (module, item) => {
    const validItems = new Set([
      "attributes",
      "compile",
      "exports",
      "functions",
      "md5",
      "module",
      "native",
      "native_addresses",
      "nifs",
    ]);

    if (
      !Type.isAtom(module) ||
      typeof Interpreter.moduleProxy(module) === "undefined" ||
      !Type.isAtom(item) ||
      !validItems.has(Type.atomToString(item))
    ) {
      Interpreter.raiseBifError("badarg", "erlang", "get_module_info", [
        module,
        item,
      ]);
    }

    const itemName = Type.atomToString(item);

    // These are the same for every module, so they need no info from the bundle.
    switch (itemName) {
      case "module":
        return module;

      case "native":
        return Type.boolean(false);

      case "native_addresses":
        return Type.list();
    }

    const info = Interpreter.moduleInfo(Type.atomToString(module));

    if (info === undefined) {
      Interpreter.raiseUndefinedFunctionError(module, "module_info", [item]);
    }

    return info[itemName];
  },
  // End get_module_info/2
  // Deps: []

  // Start group_leader/0
  "group_leader/0": () => {
    return ERTS.groupLeader;
  },
  // End group_leader/0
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

  // Start has_prepared_code_on_load/1
  "has_prepared_code_on_load/1": (preparedCode) => {
    const code = ERTS.codeLoader.preparedCode(preparedCode);

    if (code === null) {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "has_prepared_code_on_load",
        [preparedCode],
      );
    }

    return Type.boolean(code.onLoad !== null);
  },
  // End has_prepared_code_on_load/1
  // Deps: []

  // Start hibernate/3
  // For code that can't pause, where the process can't sleep. It raises also when a message is
  // waiting, since the port can't drop the JS calls above it, as running the function would need.
  "hibernate/3": (module, fun, args) => {
    const raise = (reason) =>
      Interpreter.raiseBifError(reason, "erlang", "hibernate", [
        module,
        fun,
        args,
      ]);

    if (!Type.isAtom(module) || !Type.isAtom(fun)) {
      raise("badarg");
    }

    // The BEAM counts the args as it walks the list, so a list that is too long raises this also
    // when it's improper.
    if (Interpreter.hasTooManyArgs(args, Interpreter.MAX_HIBERNATE_ARGS)) {
      raise("system_limit");
    }

    if (!Type.isProperList(args)) {
      raise("badarg");
    }

    Interpreter.raiseCantWaitHereError(
      "make the process sleep with :erlang.hibernate/3",
    );
  },
  // End hibernate/3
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
      if (HologramBoxedError.isError(error)) {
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
      if (HologramBoxedError.isError(error)) {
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
    } catch (error) {
      // A JavaScript failure, like one to allocate the result, is passed on
      if (error instanceof HologramBoxedError) {
        raiseBadarg();
      }

      throw error;
    }
  },
  // End iolist_to_binary/1
  // Deps: [:erlang.list_to_binary/1]

  // The BEAM splits the bytes into several binaries to avoid copying the large ones. How it splits
  // them isn't part of its docs' promise, so here it's always one binary, or none for no bytes.
  // Start iolist_to_iovec/1
  "iolist_to_iovec/1": (ioListOrBinary) => {
    let binary;

    try {
      binary = Erlang["iolist_to_binary/1"](ioListOrBinary);
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "erlang", "iolist_to_iovec", [
          ioListOrBinary,
        ]);
      }

      throw error;
    }

    return Type.list(Bitstring.isEmpty(binary) ? [] : [binary]);
  },
  // End iolist_to_iovec/1
  // Deps: [:erlang.iolist_to_binary/1]

  // OTP's version is Erlang code that gives the same when compiled, but it reaches
  // erts_internal:dynamic_node_name/0 and persistent_term, which a constant answer doesn't need.
  // Start is_alive/0
  "is_alive/0": () => {
    return Type.boolean(false);
  },
  // End is_alive/0
  // Deps: []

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
    if (!Type.isInteger(arity) || Type.integerToBigInt(arity) < 0n) {
      Interpreter.raiseBifError("badarg", "erlang", "is_function", [
        term,
        arity,
      ]);
    }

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

  // Start is_integer/3
  "is_integer/3": (term, lower, upper) => {
    if (!Type.isInteger(lower) || !Type.isInteger(upper)) {
      Interpreter.raiseBifError("badarg", "erlang", "is_integer", [
        term,
        lower,
        upper,
      ]);
    }

    // Integers are numbers or BigInts, and <= compares the two exactly, mixed too.
    return Type.boolean(Type.isInteger(term) && lower <= term && term <= upper);
  },
  // End is_integer/3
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
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "erlang", "is_map_key", [
        key,
        map,
      ]);
    }

    return Type.boolean(Type.mapHas(map, key));
  },
  // End is_map_key/2
  // Deps: []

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

  // Start is_process_alive/1
  "is_process_alive/1": (pid, canWait = false) => {
    // A PID of the client's node from another creation is fine, its process has ended.
    if (!Type.isPid(pid) || pid.node !== ERTS.nodeTable.CLIENT_NODE) {
      Interpreter.raiseBifError("badarg", "erlang", "is_process_alive", [pid]);
    }

    // Without a scheduler the root process is the only one that lives.
    if (ERTS.scheduler === null) {
      return Type.boolean(Interpreter.isStrictlyEqual(pid, ERTS.INIT_PID));
    }

    const slot = ERTS.scheduler.remoteSlotOf(pid);

    if (slot === null) {
      return Type.boolean(ERTS.scheduler.lookup(pid) !== null);
    }

    // No process can have the PID, so nobody is asked.
    if (!ERTS.threads.canHaveProcess(slot)) {
      return Type.boolean(false);
    }

    if (!canWait) {
      return Type.boolean(ERTS.scheduler.isKnownAlive(pid));
    }

    return ERTS.scheduler.remoteAsk(slot, "isAlive", [pid]);
  },
  // End is_process_alive/1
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

  // Start link/1
  "link/1": (pidOrPort, canWait = false) => {
    return Erlang["_link/3"](pidOrPort, null, canWait);
  },
  // End link/1
  // Deps: [:erlang._link/3]

  // Start link/2
  "link/2": (pidOrPort, options, canWait = false) => {
    return Erlang["_link/3"](pidOrPort, options, canWait);
  },
  // End link/2
  // Deps: [:erlang._link/3]

  // Start list_to_atom/1
  "list_to_atom/1": (codePoints) => {
    const {name, error} = Erlang["_list_atom_text/1"](codePoints);

    if (error !== undefined) {
      Interpreter.raiseBifError(error, "erlang", "list_to_atom", [codePoints]);
    }

    return Type.atom(name);
  },
  // End list_to_atom/1
  // Deps: [:erlang._list_atom_text/1]

  // Start list_to_binary/1
  "list_to_binary/1": (ioList) => {
    const chunks = Erlang["_iolist_chunks/2"](ioList, Type.isBinary);

    if (chunks === null) {
      Interpreter.raiseBifError("badarg", "erlang", "list_to_binary", [ioList]);
    }

    return Bitstring.concat(chunks);
  },
  // End list_to_binary/1
  // Deps: [:erlang._iolist_chunks/2]

  // Start list_to_bitstring/1
  "list_to_bitstring/1": (ioList) => {
    const chunks = Erlang["_iolist_chunks/2"](ioList, Type.isBitstring);

    if (chunks === null) {
      Interpreter.raiseBifError("badarg", "erlang", "list_to_bitstring", [
        ioList,
      ]);
    }

    return Bitstring.concat(chunks);
  },
  // End list_to_bitstring/1
  // Deps: [:erlang._iolist_chunks/2]

  // Start list_to_existing_atom/1
  "list_to_existing_atom/1": (codePoints) => {
    const {name, error} = Erlang["_list_atom_text/1"](codePoints);

    const atom = error === undefined ? Erlang["_existing_atom/1"](name) : null;

    if (atom === null) {
      // The BEAM raises badarg for a name over the limit too, since no atom can have it.
      Interpreter.raiseBifError("badarg", "erlang", "list_to_existing_atom", [
        codePoints,
      ]);
    }

    return atom;
  },
  // End list_to_existing_atom/1
  // Deps: [:erlang._existing_atom/1, :erlang._list_atom_text/1]

  // Start list_to_float/1
  "list_to_float/1": (list) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "list_to_float", [list]);
    };

    if (!Type.isProperList(list)) {
      raiseBadarg();
    }

    const codes = [];

    // The BEAM checks every code, also the ones after the first NUL, where the text ends.
    for (const code of Type.listItems(list)) {
      if (!Type.isInteger(code)) {
        raiseBadarg();
      }

      const codeNumber = Type.integerToNumber(code);

      if (codeNumber < 0 || codeNumber > 255) {
        raiseBadarg();
      }

      codes.push(codeNumber);
    }

    const float = Erlang["_text_to_float/1"](Uint8Array.from(codes));

    if (float === null) {
      raiseBadarg();
    }

    return float;
  },
  // End list_to_float/1
  // Deps: [:erlang._text_to_float/1]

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

  // Start list_to_port/1
  "list_to_port/1": (codePoints) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "list_to_port", [
        codePoints,
      ]);
    };

    if (!Type.isProperList(codePoints)) {
      raiseBadarg();
    }

    // The BEAM reads at most 38 characters
    if (Type.listLength(codePoints) > 38) {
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

    const regex = /^#Port<([0-9]+)\.([0-9]+)>$/;
    const matches = Bitstring.toText(Type.bitstring(segments)).match(regex);

    if (matches === null) {
      raiseBadarg();
    }

    // The BEAM reads the node number into 32 bits and the ID into 64, so larger ones wrap around
    const localIncarnationId = Number(BigInt.asUintN(32, BigInt(matches[1])));
    const id = BigInt.asUintN(64, BigInt(matches[2]));

    const portInfo = ERTS.nodeTable.getNodeAndCreation(localIncarnationId);

    if (portInfo === null) {
      raiseBadarg();
    }

    // The BEAM limits only the IDs of its own ports, to 60 bits
    if (localIncarnationId === 0 && id > 0xfffffffffffffffn) {
      raiseBadarg();
    }

    // A port ID is a Number, or a BigInt when a Number can't hold it exactly
    const number = Number(id);

    return Type.port(portInfo.node, [
      Number.isSafeInteger(number) ? number : id,
      portInfo.creation,
    ]);
  },
  // End list_to_port/1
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

    const isOwn = localIncarnationId === 0;

    // The BEAM's own references have 3 ID words. It also reads 5, for aliases, and keeps the
    // first 3 of them when there's no such alias. The client's aliases have 3 words, like its other
    // references.
    if (isOwn && idWords.length !== 3 && idWords.length !== 5) {
      raiseBadarg();
    }

    // The BEAM limits the first ID word of its own references to 18 bits, and the low 16 bits of the
    // second one, a scheduler ID, to its scheduler count. On the client that's the highest slot a web
    // worker can have, or 1 without the worker pool.
    const schedulerCount = ERTS.workerPool?.maxSize ?? 1;

    if (
      isOwn &&
      (idWords[0] > 0x3ffff || (idWords[1] & 0xffff) > schedulerCount)
    ) {
      raiseBadarg();
    }

    return ERTS.copiedReference(
      refInfo.node,
      refInfo.creation,
      isOwn ? idWords.slice(0, 3) : idWords,
    );
  },
  // End list_to_ref/1
  // Deps: []

  // Start list_to_tuple/1
  "list_to_tuple/1": (list) => {
    // The max tuple size on the BEAM
    const MAX_ARITY = 16_777_215;

    if (!Type.isProperList(list) || Type.listLength(list) > MAX_ARITY) {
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

  // Start loaded/0
  "loaded/0": () => {
    return Type.list(ERTS.codeTable.loadedNames().map(Type.atom));
  },
  // End loaded/0
  // Deps: []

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
    // The max tuple size on the BEAM
    const MAX_ARITY = 16_777_215n;

    // The Erlang implementation says that the index is out of range even when it is not an integer
    if (
      !Type.isInteger(arity) ||
      Type.integerToBigInt(arity) < 0n ||
      Type.integerToBigInt(arity) > MAX_ARITY
    ) {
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

  // Start make_tuple/3
  "make_tuple/3": (arity, defaultValue, initList) => {
    // The max tuple size on the BEAM
    const MAX_ARITY = 16_777_215n;

    const raiseBadarg = () =>
      Interpreter.raiseBifError("badarg", "erlang", "make_tuple", [
        arity,
        defaultValue,
        initList,
      ]);

    if (
      !Type.isInteger(arity) ||
      Type.integerToBigInt(arity) < 0n ||
      Type.integerToBigInt(arity) > MAX_ARITY ||
      !Type.isProperList(initList)
    ) {
      raiseBadarg();
    }

    const size = Type.integerToNumber(arity);
    const data = Array(size).fill(defaultValue);

    for (const item of Type.listItems(initList)) {
      if (!Type.isTupleOfSize(item, 2)) {
        raiseBadarg();
      }

      const position = Type.tupleGet(item, 0);

      if (
        !Type.isInteger(position) ||
        Type.integerToBigInt(position) < 1n ||
        Type.integerToBigInt(position) > BigInt(size)
      ) {
        raiseBadarg();
      }

      // The position is one-based, so we need to compensate
      data[Type.integerToNumber(position) - 1] = Type.tupleGet(item, 1);
    }

    return Type.tuple(data);
  },
  // End make_tuple/3
  // Deps: []

  // Start map_get/2
  "map_get/2": (key, map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "erlang", "map_get", [
        key,
        map,
      ]);
    }

    const value = Type.mapGet(map, key);

    if (value !== undefined) {
      return value;
    }

    Interpreter.raiseBifError(["badkey", key], "erlang", "map_get", [key, map]);
  },
  // End map_get/2
  // Deps: []

  // Start map_size/1
  "map_size/1": (map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "erlang", "map_size", [map]);
    }

    return Type.integer(Type.mapSize(map));
  },
  // End map_size/1
  // Deps: []

  // Start match_spec_test/3
  "match_spec_test/3": (term, spec, type) => {
    const raiseBadarg = () =>
      Interpreter.raiseBifError("badarg", "erlang", "match_spec_test", [
        term,
        spec,
        type,
      ]);

    if (Type.isAtom(type) && Type.atomToString(type) === "trace") {
      if (!Type.isList(term)) {
        raiseBadarg();
      }

      throw new HologramInterpreterError(
        "erlang:match_spec_test/3 with the trace dialect is not yet implemented in Hologram",
        {isUnported: true},
      );
    }

    if (!Type.isAtom(type) || Type.atomToString(type) !== "table") {
      raiseBadarg();
    }

    const compiled = Erlang_Ets["_ms_compile/1"](spec);

    if (compiled.errors) {
      const errors = compiled.errors.map((bytes) =>
        Type.tuple([
          Type.atom("error"),
          Type.list(bytes.map((byte) => Type.integer(byte))),
        ]),
      );

      return Type.tuple([Type.atom("error"), Type.list(errors)]);
    }

    const result = compiled.program.run(term);

    return Type.tuple([
      Type.atom("ok"),
      result === undefined ? Type.boolean(false) : result,
      Type.list(),
      Type.list(),
    ]);
  },
  // End match_spec_test/3
  // Deps: [:ets._ms_compile/1]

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

  // Start md5/1
  "md5/1": (data) => {
    let binary;

    try {
      binary = Erlang["iolist_to_binary/1"](data);
    } catch {
      // Re-raise with this function's own identity - the BEAM reports the
      // called function's frame, not the delegate's.
      Interpreter.raiseBifError("badarg", "erlang", "md5", [data]);
    }

    return Erlang["md5_final/1"](
      Erlang["md5_update/2"](Erlang["md5_init/0"](), binary),
    );
  },
  // End md5/1
  // Deps: [:erlang.iolist_to_binary/1, :erlang.md5_final/1, :erlang.md5_init/0, :erlang.md5_update/2]

  // Start md5_final/1
  "md5_final/1": (context) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "md5_final", [context]);
    };

    if (!Type.isBinary(context) || Bitstring.byteCount(context) !== 96) {
      raiseBadarg();
    }

    // A copy, since toBytes() returns the term's own storage.
    const contextBytes = new Uint8Array(Bitstring.toBytes(context));
    const contextView = new DataView(contextBytes.buffer);

    const hashedCount = contextView.getBigUint64(16, true);
    const pendingCount = Number(contextView.getBigUint64(24, true));

    // No MD5 function makes such a context, and the BEAM goes out of bounds on it.
    if (pendingCount > 64) {
      raiseBadarg();
    }

    // The pending bytes, a 0x80 byte, zeros, and the bit count in the last 8 bytes.
    const padded = new Uint8Array(64 * Math.ceil((pendingCount + 9) / 64));
    padded.set(contextBytes.subarray(32, 32 + pendingCount));
    padded[pendingCount] = 0x80;

    // setBigUint64() wraps at 2^64, like the BEAM's counts do.
    new DataView(padded.buffer).setBigUint64(
      padded.length - 8,
      (hashedCount + BigInt(pendingCount)) * 8n,
      true,
    );

    Erlang["_md5_hash_blocks/2"](contextBytes, padded);

    return Bitstring.fromBytes(contextBytes.slice(0, 16));
  },
  // End md5_final/1
  // Deps: [:erlang._md5_hash_blocks/2]

  // The context has the layout of OTP 29: the state as four 32-bit integers, the count of hashed
  // bytes and the count of pending bytes as 64-bit integers (all little-endian), and the 64-byte
  // buffer with the pending bytes.
  // Start md5_init/0
  "md5_init/0": () => {
    const context = new Uint8Array(96);

    // The initial state words: 0x67452301, 0xefcdab89, 0x98badcfe and 0x10325476.
    context.set([
      0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0xfe, 0xdc, 0xba, 0x98,
      0x76, 0x54, 0x32, 0x10,
    ]);

    return Bitstring.fromBytes(context);
  },
  // End md5_init/0
  // Deps: []

  // Start md5_update/2
  "md5_update/2": (context, data) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "erlang", "md5_update", [
        context,
        data,
      ]);
    };

    if (!Type.isBinary(context) || Bitstring.byteCount(context) !== 96) {
      raiseBadarg();
    }

    let binary;

    try {
      binary = Erlang["iolist_to_binary/1"](data);
    } catch {
      raiseBadarg();
    }

    const dataBytes = Bitstring.toBytes(binary);

    // A copy, since toBytes() returns the term's own storage.
    const contextBytes = new Uint8Array(Bitstring.toBytes(context));
    const contextView = new DataView(contextBytes.buffer);

    let hashedCount = contextView.getBigUint64(16, true);
    let pendingCount = Number(contextView.getBigUint64(24, true));

    // No MD5 function makes such a context, and the BEAM goes out of bounds on it.
    if (pendingCount > 64) {
      raiseBadarg();
    }

    let offset = 0;

    if (pendingCount > 0) {
      const freeCount = 64 - pendingCount;
      const filler = dataBytes.subarray(0, freeCount);

      contextBytes.set(filler, 32 + pendingCount);

      // A full buffer is hashed only when more data follows.
      if (dataBytes.length <= freeCount) {
        contextView.setBigUint64(
          24,
          BigInt(pendingCount + dataBytes.length),
          true,
        );

        return Bitstring.fromBytes(contextBytes);
      }

      Erlang["_md5_hash_blocks/2"](contextBytes, contextBytes.subarray(32));

      hashedCount += 64n;
      offset = freeCount;
    }

    pendingCount = (dataBytes.length - offset) % 64;

    const pendingOffset = dataBytes.length - pendingCount;
    const blocks = dataBytes.subarray(offset, pendingOffset);

    Erlang["_md5_hash_blocks/2"](contextBytes, blocks);

    hashedCount += BigInt(blocks.length);

    // The rest of the buffer keeps its old bytes, like in OTP's erts_md5_update.
    contextBytes.set(dataBytes.subarray(pendingOffset), 32);

    // setBigUint64() wraps at 2^64, like the BEAM's counts do.
    contextView.setBigUint64(16, hashedCount, true);
    contextView.setBigUint64(24, BigInt(pendingCount), true);

    return Bitstring.fromBytes(contextBytes);
  },
  // End md5_update/2
  // Deps: [:erlang._md5_hash_blocks/2, :erlang.iolist_to_binary/1]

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

  // Start module_loaded/1
  "module_loaded/1": (module) => {
    if (!Type.isAtom(module)) {
      ERTS.argErrors.set("module_loaded", (args) =>
        args?.length === 1 ? ["not_atom"] : [],
      );

      Interpreter.raiseBifError("badarg", "erlang", "module_loaded", [module]);
    }

    return Type.boolean(Interpreter.moduleProxy(module) !== undefined);
  },
  // End module_loaded/1
  // Deps: []

  // Start monitor/2
  "monitor/2": (type, item) => {
    return Erlang["_monitor/3"](type, item, null);
  },
  // End monitor/2
  // Deps: [:erlang._monitor/3]

  // Start monitor/3
  "monitor/3": (type, item, options) => {
    return Erlang["_monitor/3"](type, item, options);
  },
  // End monitor/3
  // Deps: [:erlang._monitor/3]

  // Start monitor_node/2
  "monitor_node/2": (node, flag) => {
    const errorReason = Erlang["_monitor_node_error/2"](node, flag);

    if (errorReason !== null) {
      Interpreter.raiseBifError(errorReason, "erlang", "monitor_node", [
        node,
        flag,
      ]);
    }

    return Type.boolean(true);
  },
  // End monitor_node/2
  // Deps: [:erlang._monitor_node_error/2]

  // Start monitor_node/3
  "monitor_node/3": (node, flag, opts) => {
    const args = [node, flag, opts];

    // The BEAM checks the options before the node and the flag.
    const areOptsValid =
      Type.isProperList(opts) &&
      Type.listToArray(opts).every(
        (opt) =>
          Type.isAtom(opt) &&
          Type.atomToString(opt) === "allow_passive_connect",
      );

    if (!areOptsValid) {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "monitor_node",
        args,
        "erl_erts_errors",
        "badopt",
      );
    }

    const errorReason = Erlang["_monitor_node_error/2"](node, flag);

    if (errorReason !== null) {
      Interpreter.raiseBifError(errorReason, "erlang", "monitor_node", args);
    }

    return Type.boolean(true);
  },
  // End monitor_node/3
  // Deps: [:erlang._monitor_node_error/2]

  // Start monotonic_time/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "monotonic_time/0": () => {
    // The time is in milliseconds with sub-ms precision.
    // We convert to nanoseconds (multiply by 1_000_000).
    //
    // MAX_SAFE_INTEGER == 9_007_199_254_740_991
    // MAX_SAFE_INTEGER / 1_000_000 ≈ 9_007_199_254 ms ≈ 104 days.
    // Beyond that, ms * 1_000_000 exceeds MAX_SAFE_INTEGER and loses precision.
    //
    // Fast path: direct multiplication when safely within bounds.
    // Safe path: split whole/fractional parts to avoid large float multiplication.
    const ms = ERTS.monotonicTime();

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
    if (!Erlang["_is_valid_time_unit/1"](unit)) {
      Interpreter.raiseBifError("badarg", "erlang", "monotonic_time", [unit]);
    }
    const nativeTime = Erlang["monotonic_time/0"]();

    return Erlang["_convert_native_time/2"](nativeTime, unit);
  },
  // End monotonic_time/1
  // Deps: [:erlang._convert_native_time/2, :erlang._is_valid_time_unit/1, :erlang.monotonic_time/0]

  // Start node/0
  "node/0": () => {
    return Type.atom(ERTS.nodeTable.CLIENT_NODE);
  },
  // End node/0
  // Deps: []

  // Start node/1
  "node/1": (term) => {
    if (!Type.isPid(term) && !Type.isPort(term) && !Type.isReference(term)) {
      Interpreter.raiseBifError("badarg", "erlang", "node", [term]);
    }

    return Type.atom(term.node);
  },
  // End node/1
  // Deps: []

  // The client never connects to other nodes.
  // Start nodes/0
  "nodes/0": () => {
    return Type.list();
  },
  // End nodes/0
  // Deps: []

  // Start nodes/1
  "nodes/1": (nodeTypes) => {
    const nodes = Erlang["_select_nodes/1"](nodeTypes);

    if (nodes === null) {
      Interpreter.raiseBifError("badarg", "erlang", "nodes", [nodeTypes]);
    }

    return Type.list(nodes.map((node) => Type.atom(node)));
  },
  // End nodes/1
  // Deps: [:erlang._select_nodes/1]

  // The client never connects to other nodes, so no node has a connection ID.
  // Start nodes/2
  "nodes/2": (nodeTypes, opts) => {
    const nodes = Erlang["_select_nodes/1"](nodeTypes);

    if (nodes === null || !Erlang["_is_valid_node_info_opts/1"](opts)) {
      Interpreter.raiseBifError("badarg", "erlang", "nodes", [nodeTypes, opts]);
    }

    const isRequested = (key) => {
      const value = Type.mapGet(opts, Type.atom(key));
      return value !== undefined && Type.isTrue(value);
    };

    const hasConnectionId = isRequested("connection_id");
    const hasNodeType = isRequested("node_type");

    return Type.list(
      nodes.map((node) => {
        const info = [];

        if (hasConnectionId) {
          info.push([Type.atom("connection_id"), Type.atom("undefined")]);
        }

        if (hasNodeType) {
          const nodeType =
            node === ERTS.nodeTable.CLIENT_NODE ? "this" : "known";

          info.push([Type.atom("node_type"), Type.atom(nodeType)]);
        }

        return Type.tuple([Type.atom(node), Type.map(info)]);
      }),
    );
  },
  // End nodes/2
  // Deps: [:erlang._is_valid_node_info_opts/1, :erlang._select_nodes/1]

  // Start not/1
  "not/1": (term) => {
    if (!Type.isBoolean(term)) {
      Interpreter.raiseBifError("badarg", "erlang", "not", [term]);
    }

    return Type.boolean(Type.atomToString(term) == "true" ? false : true);
  },
  // End not/1
  // Deps: []

  // Start now/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "now/0": () => {
    // The OS system time is never negative here, so BigInt division
    // (truncating) equals floor division.
    const systemMicroseconds =
      Type.integerToBigInt(Erlang_Os["system_time/0"]()) / 1000n;

    // With the worker pool on, each thread only gives values that leave its own slot when divided by the
    // number of slots, so that no two threads give the same one.
    const threads = ERTS.threads;
    const step = threads === null ? 1n : BigInt(threads.SLOT_COUNT);
    const slot = threads === null ? 0n : BigInt(threads.ownSlot);

    const inStep = (value) => value - (value % step) + slot;

    let microseconds = inStep(systemMicroseconds);

    // Each value must be above the one before, also when the clock stands still or goes back.
    if (microseconds <= ERTS.lastNowMicroseconds) {
      microseconds = inStep(ERTS.lastNowMicroseconds);

      if (microseconds <= ERTS.lastNowMicroseconds) {
        microseconds += step;
      }
    }

    ERTS.lastNowMicroseconds = microseconds;

    return Type.tuple([
      Type.integer(microseconds / 1_000_000_000_000n),
      Type.integer((microseconds / 1_000_000n) % 1_000_000n),
      Type.integer(microseconds % 1_000_000n),
    ]);
  },
  // End now/0
  // Deps: [:os.system_time/0]

  // OTP's Erlang code waits for the new port with a receive. The client can't open a port, so there's
  // never one to wait for.
  // Start open_port/2
  "open_port/2": (name, opts) => {
    const reason = Type.atomToString(
      Erlang_Erts_Internal["open_port/2"](name, opts),
    );

    if (reason === "badopt") {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "open_port",
        [name, opts],
        "erl_erts_errors",
        "badopt",
      );
    }

    Interpreter.raiseBifError(reason, "erlang", "open_port", [name, opts]);
  },
  // End open_port/2
  // Deps: [:erts_internal.open_port/2]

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

  // Start phash/2
  "phash/2": (term, range) => {
    // The range goes up to 2^32
    if (!Type.isInteger(range) || range < 1 || range > 0x100000000) {
      Interpreter.raiseBifError("badarg", "erlang", "phash", [term, range]);
    }

    return Type.integer(1 + (Erlang["_make_hash/1"](term) % range));
  },
  // End phash/2
  // Deps: [:erlang._make_hash/1]

  // Start phash2/1
  "phash2/1": (term) => {
    return Type.integer(Erlang["_make_hash2/1"](term) & 0x7ffffff);
  },
  // End phash2/1
  // Deps: [:erlang._make_hash2/1]

  // Start phash2/2
  "phash2/2": (term, range) => {
    // The range goes up to 2^32
    if (!Type.isInteger(range) || range < 1 || range > 0x100000000) {
      Interpreter.raiseBifError("badarg", "erlang", "phash2", [term, range]);
    }

    return Type.integer(Erlang["_make_hash2/1"](term) % range);
  },
  // End phash2/2
  // Deps: [:erlang._make_hash2/1]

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

  // OTP's Erlang code of port_call/2,3, port_close/1, port_command/2,3, port_connect/2, port_control/3
  // and port_info/1,2 waits for the port's reply with a receive. The client never has an open port, so
  // there's never a reply to wait for.
  // Start port_call/2
  "port_call/2": (port, data) => {
    const reason = Type.atomToString(
      Erlang_Erts_Internal["port_call/3"](port, Type.integer(0), data),
    );

    Interpreter.raiseBifError(reason, "erlang", "port_call", [port, data]);
  },
  // End port_call/2
  // Deps: [:erts_internal.port_call/3]

  // Start port_call/3
  "port_call/3": (port, operation, data) => {
    const reason = Type.atomToString(
      Erlang_Erts_Internal["port_call/3"](port, operation, data),
    );

    Interpreter.raiseBifError(reason, "erlang", "port_call", [
      port,
      operation,
      data,
    ]);
  },
  // End port_call/3
  // Deps: [:erts_internal.port_call/3]

  // Start port_close/1
  "port_close/1": (port) => {
    const reason = Type.atomToString(
      Erlang_Erts_Internal["port_close/1"](port),
    );

    Interpreter.raiseBifError(reason, "erlang", "port_close", [port]);
  },
  // End port_close/1
  // Deps: [:erts_internal.port_close/1]

  // Start port_command/2
  "port_command/2": (port, data) => {
    const reason = Type.atomToString(
      Erlang_Erts_Internal["port_command/3"](port, data, Type.list()),
    );

    Interpreter.raiseBifError(reason, "erlang", "port_command", [port, data]);
  },
  // End port_command/2
  // Deps: [:erts_internal.port_command/3]

  // Start port_command/3
  "port_command/3": (port, data, opts) => {
    const reason = Type.atomToString(
      Erlang_Erts_Internal["port_command/3"](port, data, opts),
    );

    if (reason === "badopt") {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "port_command",
        [port, data, opts],
        "erl_erts_errors",
        "badopt",
      );
    }

    Interpreter.raiseBifError(reason, "erlang", "port_command", [
      port,
      data,
      opts,
    ]);
  },
  // End port_command/3
  // Deps: [:erts_internal.port_command/3]

  // Start port_connect/2
  "port_connect/2": (port, pid) => {
    const reason = Type.atomToString(
      Erlang_Erts_Internal["port_connect/2"](port, pid),
    );

    Interpreter.raiseBifError(reason, "erlang", "port_connect", [port, pid]);
  },
  // End port_connect/2
  // Deps: [:erts_internal.port_connect/2]

  // Start port_control/3
  "port_control/3": (port, operation, data) => {
    const reason = Type.atomToString(
      Erlang_Erts_Internal["port_control/3"](port, operation, data),
    );

    Interpreter.raiseBifError(reason, "erlang", "port_control", [
      port,
      operation,
      data,
    ]);
  },
  // End port_control/3
  // Deps: [:erts_internal.port_control/3]

  // The client never has an open port.
  // Start port_get_data/1
  "port_get_data/1": (port) => {
    Interpreter.raiseBifError("badarg", "erlang", "port_get_data", [port]);
  },
  // End port_get_data/1
  // Deps: []

  // Start port_info/1
  "port_info/1": (port) => {
    const result = Erlang_Erts_Internal["port_info/1"](port);

    if (Type.atomToString(result) === "badarg") {
      Interpreter.raiseBifError("badarg", "erlang", "port_info", [port]);
    }

    return result;
  },
  // End port_info/1
  // Deps: [:erts_internal.port_info/1]

  // Start port_info/2
  "port_info/2": (port, item) => {
    const result = Erlang_Erts_Internal["port_info/2"](port, item);

    if (Type.atomToString(result) === "badtype") {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "port_info",
        [port, item],
        "erl_erts_errors",
        "badtype",
      );
    }

    return result;
  },
  // End port_info/2
  // Deps: [:erts_internal.port_info/2]

  // The client never has an open port.
  // Start port_set_data/2
  "port_set_data/2": (port, data) => {
    Interpreter.raiseBifError("badarg", "erlang", "port_set_data", [
      port,
      data,
    ]);
  },
  // End port_set_data/2
  // Deps: []

  // Start port_to_list/1
  "port_to_list/1": (port) => {
    if (!Type.isPort(port)) {
      Interpreter.raiseBifError("badarg", "erlang", "port_to_list", [port]);
    }

    const [id, creation] = port.segments;

    const localIncarnationId = ERTS.nodeTable.getLocalIncarnationId(
      port.node,
      creation,
    );

    return Type.charlist(`#Port<${localIncarnationId}.${id}>`);
  },
  // End port_to_list/1
  // Deps: []

  // The client never has an open port.
  // Start ports/0
  "ports/0": () => {
    return Type.list();
  },
  // End ports/0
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

  // The client has only some of the server's preloaded modules.
  // Start pre_loaded/0
  "pre_loaded/0": () => {
    const names = ERTS.codeTable.preLoadedNames.filter((name) =>
      ERTS.codeTable.isLoaded(name),
    );

    return Type.list(names.map(Type.atom));
  },
  // End pre_loaded/0
  // Deps: []

  // The flags other than trap_exit and error_handler (see Interpreter.undefinedFunctionCall()) are only
  // stored: the client has no heaps, no tracing and one scheduler, never connects to other nodes, and
  // runs processes in the order they became runnable, whatever their priority.
  // Start process_flag/2
  "process_flag/2": (flag, value) => {
    const process = Interpreter.scheduler().current();

    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "process_flag",
        [flag, value],
        undefined,
        cause,
      );

    // Returns the name that the counter for the given options of the monitor_nodes flag is kept under,
    // or null when the options are bad. An empty list is the same as the plain flag, and an empty map
    // isn't. An option that is false is the same as one that isn't there.
    const monitorNodesName = (options) => {
      if (Type.isEmptyList(options)) {
        return "monitor_nodes";
      }

      if (!Type.isMap(options)) {
        return null;
      }

      const allowedValues = {
        connection_id: ["false", "true"],
        node_type: ["all", "hidden", "visible"],
        nodedown_reason: ["false", "true"],
      };

      const parts = [];

      for (const key of Type.mapKeys(options)) {
        const option = Type.mapGet(options, key);

        if (!Type.isAtom(key) || !Type.isAtom(option)) {
          return null;
        }

        const optionName = Type.atomToString(key);
        const optionValue = Type.atomToString(option);

        if (
          !Object.hasOwn(allowedValues, optionName) ||
          !allowedValues[optionName].includes(optionValue)
        ) {
          return null;
        }

        if (optionValue !== "false") {
          parts.push(`${optionName}=${optionValue}`);
        }
      }

      return `monitor_nodes/${parts.sort().join("/")}`;
    };

    const name = Type.isAtom(flag) ? Type.atomToString(flag) : null;

    if (name === "trap_exit") {
      if (!Type.isBoolean(value)) {
        raiseBadarg();
      }

      const oldValue = process.trapExit;
      process.trapExit = Type.isTrue(value);

      return Type.boolean(oldValue);
    }

    const isMonitorNodes =
      name === "monitor_nodes" ||
      (Type.isTuple(flag) &&
        Type.tupleSize(flag) === 2 &&
        Type.isAtom(Type.tupleGet(flag, 0)) &&
        Type.atomToString(Type.tupleGet(flag, 0)) === "monitor_nodes");

    // This flag counts how many times it was turned on, for each set of options, and turning it off
    // sets the count back to 0.
    if (isMonitorNodes) {
      const counterName =
        name === "monitor_nodes"
          ? name
          : monitorNodesName(Type.tupleGet(flag, 1));

      if (counterName === null || !Type.isBoolean(value)) {
        raiseBadarg();
      }

      const oldCount = process.flags?.get(counterName) ?? Type.integer(0);

      process.flags ??= new Map();

      process.flags.set(
        counterName,
        Type.isTrue(value)
          ? Type.integer(Type.integerToBigInt(oldCount) + 1n)
          : Type.integer(0),
      );

      return oldCount;
    }

    const oldValue = ERTS.systemFlags.processFlag(process, name);

    if (oldValue === null) {
      raiseBadarg("badopt");
    }

    const newValue = Erlang["_process_flag_value/2"](name, value);

    if (newValue === null) {
      raiseBadarg(name === "save_calls" ? "none" : undefined);
    }

    // A limit has to leave room for the smallest heap. Only this flag checks it: min_heap_size can go
    // above the limit later.
    if (name === "max_heap_size") {
      const size = Type.integerToBigInt(
        Type.mapGet(newValue, Type.atom("size")),
      );

      const minSize = Type.integerToBigInt(
        ERTS.systemFlags.processFlag(process, "min_heap_size"),
      );

      if (size !== 0n && size < minSize) {
        raiseBadarg();
      }
    }

    process.flags ??= new Map();
    process.flags.set(name, newValue);

    return oldValue;
  },
  // End process_flag/2
  // Deps: [:erlang._process_flag_value/2]

  // Start process_info/2
  "process_info/2": (pid, itemOrItems, canWait = false) => {
    const scheduler = ERTS.scheduler;

    const raiseBadarg = () =>
      Interpreter.raiseBifError("badarg", "erlang", "process_info", [
        pid,
        itemOrItems,
      ]);

    // The ones that _process_info/3 has a getter for.
    const portedItems = [
      "async_dist",
      "backtrace",
      "binary",
      "catchlevel",
      "current_function",
      "current_location",
      "current_stacktrace",
      "dictionary",
      "error_handler",
      "fullsweep_after",
      "garbage_collection",
      "group_leader",
      "heap_size",
      "initial_call",
      "label",
      "last_calls",
      "links",
      "magic_ref",
      "max_heap_size",
      "message_queue_data",
      "message_queue_len",
      "messages",
      "min_bin_vheap_size",
      "min_heap_size",
      "monitored_by",
      "monitors",
      "parent",
      "priority",
      "priority_messages",
      "reductions",
      "registered_name",
      "sequential_trace_token",
      "stack_size",
      "status",
      "suspending",
      "trace",
      "trap_exit",
    ];

    // Valid on the BEAM, but not ported.
    const otherItems = ["garbage_collection_info", "memory", "total_heap_size"];

    const isAtomOf = (names, item) =>
      Type.isAtom(item) && names.includes(Type.atomToString(item));

    // {dictionary, Key}, with any term as the key.
    const isDictionaryKeyItem = (item) =>
      Type.isTuple(item) &&
      Type.tupleSize(item) === 2 &&
      isAtomOf(["dictionary"], Type.tupleGet(item, 0));

    if (!Type.isPid(pid) || pid.node !== ERTS.nodeTable.CLIENT_NODE) {
      raiseBadarg();
    }

    const isList = Type.isList(itemOrItems);

    if (isList && !Type.isProperList(itemOrItems)) {
      raiseBadarg();
    }

    const items = isList ? Type.listToArray(itemOrItems) : [itemOrItems];

    const otherItem = items.find((item) => isAtomOf(otherItems, item));

    // The BEAM checks the items first, also for a process that has ended.
    if (
      !items.every(
        (item) =>
          isAtomOf(portedItems, item) ||
          isAtomOf(otherItems, item) ||
          isDictionaryKeyItem(item),
      )
    ) {
      raiseBadarg();
    }

    // An item that isn't ported matters only for a live process. No items at all tell whether it's one.
    const askedItems = otherItem === undefined ? itemOrItems : Type.list();

    const finish = (info) => {
      if (otherItem !== undefined && Type.isList(info)) {
        Interpreter.raiseNotYetPortedError(
          "erlang",
          "process_info",
          2,
          `the ${Interpreter.inspectAtomAs("literal", Type.atomToString(otherItem))} item`,
        );
      }

      return info;
    };

    const slot = scheduler === null ? null : scheduler.remoteSlotOf(pid);

    if (slot === null) {
      // The BEAM gives no frame for process_info/2 itself.
      ERTS.callStack.hideErlangFrame("process_info");

      return finish(Erlang["_process_info/3"](pid, askedItems, false));
    }

    // No process can have the PID, so nobody is asked.
    if (!ERTS.threads.canHaveProcess(slot)) {
      return Type.atom("undefined");
    }

    if (!canWait) {
      Interpreter.raisePortCantWaitError("erlang", "process_info", 2);
    }

    return scheduler.remoteAsk(slot, "processInfo", [pid, askedItems], finish);
  },
  // End process_info/2
  // Deps: [:erlang._process_info/3]

  // Start processes/0
  "processes/0": () => {
    // Without the scheduler there are only the root process and the standard output devices.
    const pids = ERTS.scheduler?.processes().map(({pid}) => pid) ?? [
      ERTS.INIT_PID,
      ERTS.standardDevices.userPid,
      ERTS.standardDevices.standardErrorPid,
    ];

    return Type.list(pids);
  },
  // End processes/0
  // Deps: []

  // Start put/2
  "put/2": (key, value) => {
    return ERTS.processDictionary.put(key, value) ?? Type.atom("undefined");
  },
  // End put/2
  // Deps: []

  // Start raise/3
  "raise/3": (kind, reason, stacktrace) => {
    if (
      !Type.isAtom(kind) ||
      !["error", "exit", "throw"].includes(Type.atomToString(kind))
    ) {
      return Type.atom("badarg");
    }

    // A stacktrace entry is {module, function, arity_or_args, location} with
    // atom module and function, or {fun, arity_or_args, location}. The location
    // can be left out, and is then an empty list. Only these shapes are
    // validated - the arity_or_args slot and the location's content are accepted
    // as given, mirroring the BEAM. Returns null for an entry that isn't valid.
    const completeEntry = (entry) => {
      if (!Type.isTuple(entry)) {
        return null;
      }

      const elems = Type.tupleToArray(entry);

      if (elems.length < 2) {
        return null;
      }

      const isFunEntry = Type.isAnonymousFunction(elems[0]);

      if (!isFunEntry && !(Type.isAtom(elems[0]) && Type.isAtom(elems[1]))) {
        return null;
      }

      const completeSize = isFunEntry ? 3 : 4;

      if (elems.length === completeSize) {
        return Type.isList(elems.at(-1)) ? entry : null;
      }

      return elems.length === completeSize - 1
        ? Type.tuple([...elems, Type.list()])
        : null;
    };

    if (!Type.isProperList(stacktrace)) {
      return Type.atom("badarg");
    }

    const givenEntries = Type.listToArray(stacktrace);
    const entries = givenEntries.map(completeEntry);

    if (entries.includes(null)) {
      return Type.atom("badarg");
    }

    const error = HologramBoxedError.underived(reason, kind);

    // The given boxed trace replaces the construction-time snapshot, cut to the
    // depth limit but with equal entries kept, matching the BEAM - this is what
    // makes reraise preserve traces. The struct and message derive against
    // it, since they may read its top frame and the message shows it.
    const maxDepth = ERTS.callStack.maxTraceDepth();

    error.stacktrace =
      entries.length > maxDepth ||
      entries.some((entry, index) => entry !== givenEntries[index])
        ? Type.list(entries.slice(0, maxDepth))
        : stacktrace;

    error.rederive();

    throw error;
  },
  // End raise/3
  // Deps: []

  // Start read_timer/1
  "read_timer/1": (ref, canWait = false) => {
    return Erlang["_stop_or_read_timer/4"]("read_timer", ref, null, canWait);
  },
  // End read_timer/1
  // Deps: [:erlang._stop_or_read_timer/4]

  // Start read_timer/2
  "read_timer/2": (ref, options, canWait = false) => {
    return Erlang["_stop_or_read_timer/4"]("read_timer", ref, options, canWait);
  },
  // End read_timer/2
  // Deps: [:erlang._stop_or_read_timer/4]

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

  // Start register/2
  "register/2": (name, pidOrPort) => {
    const scheduler = Interpreter.scheduler();

    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "register",
        [name, pidOrPort],
        undefined,
        cause,
      );

    // The client has no live ports, so a port is always an error.
    if (
      !Type.isAtom(name) ||
      Type.atomToString(name) === "undefined" ||
      !Type.isPid(pidOrPort) ||
      !scheduler.isLocalPid(pidOrPort)
    ) {
      raiseBadarg("none");
    }

    const process = scheduler.lookup(pidOrPort);

    if (process === null) {
      raiseBadarg("notalive");
    }

    if (process.registeredName !== null) {
      raiseBadarg("registered_name");
    }

    if (scheduler.whereis(name) !== null) {
      raiseBadarg("none");
    }

    scheduler.register(name, process);

    return Type.boolean(true);
  },
  // End register/2
  // Deps: []

  // A build without pausable execution has no scheduler, so only the standard output devices have a
  // name.
  // Start registered/0
  "registered/0": () => {
    // The scheduler has the standard output devices too.
    const names = ERTS.scheduler ?? ERTS.standardDevices;

    return Type.list(names.registeredNames());
  },
  // End registered/0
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

  // Start resume_process/1
  "resume_process/1": (pid) => {
    const raiseBadarg = () =>
      Interpreter.raiseBifError("badarg", "erlang", "resume_process", [pid]);

    if (
      !Type.isPid(pid) ||
      !ERTS.nodeTable.isLocal(pid.node, pid.segments[2])
    ) {
      raiseBadarg();
    }

    const scheduler = Interpreter.scheduler();

    // The caller never suspends itself, so its own PID is an error too.
    if (!scheduler.unsuspendPid(scheduler.current(), pid)) {
      raiseBadarg();
    }

    return Type.boolean(true);
  },
  // End resume_process/1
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

  // Start self/0
  // A build without pausable execution has no scheduler and runs everything in the root process.
  "self/0": () => {
    return ERTS.scheduler?.current().pid ?? ERTS.INIT_PID;
  },
  // End self/0
  // Deps: []

  // Start send/2
  "send/2": (dest, message) => {
    if (Erlang["_send/3"](dest, message, null) === "badarg") {
      Interpreter.raiseBifError("badarg", "erlang", "send", [dest, message]);
    }

    return message;
  },
  // End send/2
  // Deps: [:erlang._send/3]

  // Start send/3
  "send/3": (dest, message, options) => {
    const result = Erlang["_send/3"](dest, message, options);

    if (result === "badarg" || result === "badopt") {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "send",
        [dest, message, options],
        undefined,
        result === "badopt" ? result : undefined,
      );
    }

    return Type.atom(result);
  },
  // End send/3
  // Deps: [:erlang._send/3]

  // Start send_after/3
  "send_after/3": (time, dest, message) => {
    return Erlang["_start_timer/5"]("send_after", time, dest, message, null);
  },
  // End send_after/3
  // Deps: [:erlang._start_timer/5]

  // Start send_after/4
  "send_after/4": (time, dest, message, options) => {
    return Erlang["_start_timer/5"]("send_after", time, dest, message, options);
  },
  // End send_after/4
  // Deps: [:erlang._start_timer/5]

  // OTP's version is Erlang code, but compiled it would reach the auth server, which the client doesn't
  // have. Both nonode@nohost and the client's node name are refused.
  // Start set_cookie/2
  "set_cookie/2": (node, cookie) => {
    if (
      !Type.isAtom(node) ||
      ["nonode@nohost", ERTS.nodeTable.CLIENT_NODE].includes(
        Type.atomToString(node),
      ) ||
      !Type.isAtom(cookie)
    ) {
      Interpreter.raiseBifError("badarg", "erlang", "set_cookie", [
        node,
        cookie,
      ]);
    }

    Erlang["error/1"](Type.atom("distribution_not_started"));
  },
  // End set_cookie/2
  // Deps: [:erlang.error/1]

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

  // The client never has distribution started, so there's nothing that could change the node's name.
  // Start setnode/2
  "setnode/2": (node, creation) => {
    Interpreter.raiseBifError("badarg", "erlang", "setnode", [node, creation]);
  },
  // End setnode/2
  // Deps: []

  // Start size/1
  "size/1": (term) => {
    if (Type.isTuple(term)) {
      return Type.integer(Type.tupleSize(term));
    }

    if (!Type.isBitstring(term)) {
      Interpreter.raiseBifError("badarg", "erlang", "size", [term]);
    }

    // Only the whole bytes count, while byte_size/1 rounds up
    return Type.integer(Math.floor(Bitstring.calculateBitCount(term) / 8));
  },
  // End size/1
  // Deps: []

  // Start spawn/1
  "spawn/1": (fun) => {
    const scheduler = Interpreter.scheduler();

    // The BEAM takes a {module, function} tuple too, and the process fails with badfun.
    if (!(
      Type.isAnonymousFunction(fun) ||
      (Type.isTuple(fun) &&
        Type.tupleSize(fun) === 2 &&
        Type.tupleToArray(fun).every(Type.isAtom))
    )) {
      Interpreter.raiseBifError("badarg", "erlang", "spawn", [fun]);
    }

    return scheduler.spawnDescribed({type: "fun", fun: fun});
  },
  // End spawn/1
  // Deps: []

  // Start spawn/3
  "spawn/3": (module, fun, args) => {
    const scheduler = Interpreter.scheduler();

    if (!Type.isAtom(module) || !Type.isAtom(fun) || !Type.isProperList(args)) {
      Interpreter.raiseBifError("badarg", "erlang", "spawn", [
        module,
        fun,
        args,
      ]);
    }

    return scheduler.spawnDescribed({
      type: "apply",
      module: module,
      name: fun,
      args: args,
    });
  },
  // End spawn/3
  // Deps: []

  // Start spawn_link/3
  "spawn_link/3": (module, fun, args) => {
    return Erlang["_spawn_with_options/5"](
      "spawn_link",
      module,
      fun,
      args,
      null,
    );
  },
  // End spawn_link/3
  // Deps: [:erlang._spawn_with_options/5]

  // Start spawn_opt/4
  "spawn_opt/4": (module, fun, args, options) => {
    return Erlang["_spawn_with_options/5"](
      "spawn_opt",
      module,
      fun,
      args,
      options,
    );
  },
  // End spawn_opt/4
  // Deps: [:erlang._spawn_with_options/5]

  // Returns false for every reference, since a spawn request on the client is always answered before
  // its function returns, so there is never one to abandon.
  // Start spawn_request_abandon/1
  "spawn_request_abandon/1": (requestId) => {
    if (!Type.isReference(requestId)) {
      Interpreter.raiseBifError("badarg", "erlang", "spawn_request_abandon", [
        requestId,
      ]);
    }

    return Type.boolean(false);
  },
  // End spawn_request_abandon/1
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

  // Start start_timer/3
  "start_timer/3": (time, dest, message) => {
    return Erlang["_start_timer/5"]("start_timer", time, dest, message, null);
  },
  // End start_timer/3
  // Deps: [:erlang._start_timer/5]

  // Start start_timer/4
  "start_timer/4": (time, dest, message, options) => {
    return Erlang["_start_timer/5"](
      "start_timer",
      time,
      dest,
      message,
      options,
    );
  },
  // End start_timer/4
  // Deps: [:erlang._start_timer/5]

  // Start system_flag/2
  "system_flag/2": (flag, value) => {
    // The highest backtrace_depth. The BEAM takes a higher one, but sets this one.
    const MAX_BACKTRACE_DEPTH = 64n;

    // The largest small integer on a 64-bit BEAM
    const MAX_SMALL = 2n ** 59n - 1n;

    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "system_flag",
        [flag, value],
        undefined,
        cause,
      );

    // Returns the value as a BigInt when it's an integer from the range, and raises otherwise.
    const integerValue = (min, max) => {
      const number = Type.isInteger(value) ? Type.integerToBigInt(value) : -1n;

      if (number < min || number > max) {
        raiseBadarg();
      }

      return number;
    };

    // Returns the value as a BigInt when it's a non-negative small integer, and raises otherwise.
    const smallValue = () => integerValue(0n, MAX_SMALL);

    // Changes the default that new processes get for the process flag of the same name.
    const setProcessDefault = (newValue) => {
      const oldValue = systemFlags.processDefault(name);
      systemFlags.setProcessDefault(name, newValue);

      return oldValue;
    };

    // Whether the value is the atom with one of the given names
    const isAtomValue = (...names) =>
      Type.isAtom(value) && names.includes(Type.atomToString(value));

    const {systemFlags} = ERTS;
    const name = Type.isAtom(flag) ? Type.atomToString(flag) : null;

    if (name === "backtrace_depth") {
      const depth = smallValue();
      const previousDepth = ERTS.callStack.backtraceDepth;

      ERTS.callStack.backtraceDepth = Number(
        depth > MAX_BACKTRACE_DEPTH ? MAX_BACKTRACE_DEPTH : depth,
      );

      return Type.integer(previousDepth);
    }

    // As on the BEAM, the compiled function takes over from here, so an error has its frame and not one of
    // system_flag/2. It turns the topology into the list that the internal_cpu_topology flag takes.
    if (name === "cpu_topology") {
      ERTS.callStack.hideErlangFrame("system_flag");

      return Interpreter.moduleProxy(Type.atom("erlang"))["set_cpu_topology/1"](
        value,
      );
    }

    // Both take any value. The client has no debug flags, and no seq_trace tokens to clear.
    if (name === "debug_flags" || name === "reset_seq_trace") {
      return Type.boolean(true);
    }

    // The client has none of these allocators. The BEAM gives notsup too for an allocator that's turned
    // off, once it has checked the value.
    if (name === "erts_alloc") {
      const ALLOCATORS = [
        "binary_alloc",
        "driver_alloc",
        "eheap_alloc",
        "ets_alloc",
        "fix_alloc",
        "literal_alloc",
        "ll_alloc",
        "sl_alloc",
        "std_alloc",
        "sys_alloc",
        "temp_alloc",
        "test_alloc",
      ];

      if (Type.isTuple(value) && Type.tupleSize(value) === 3) {
        const allocator = Type.tupleGet(value, 0);

        if (
          Type.isAtom(allocator) &&
          ALLOCATORS.includes(Type.atomToString(allocator)) &&
          Type.isAtom(Type.tupleGet(value, 1)) &&
          Type.isInteger(Type.tupleGet(value, 2))
        ) {
          return Type.atom("notsup");
        }
      }

      raiseBadarg();
    }

    // process_flag/2 cuts a higher one to its low 16 bits instead, as the BEAM does.
    if (name === "fullsweep_after") {
      const count = smallValue();

      return setProcessDefault(Type.integer(count > 65535n ? 65535n : count));
    }

    // A list of {cpu, Node, Processor, ProcessorNode, Core, Thread, Logical}, where -1 stands for none
    if (name === "internal_cpu_topology") {
      const oldValue =
        systemFlags.cpuTopology?.internal ?? Type.atom("undefined");

      if (isAtomValue("undefined")) {
        systemFlags.cpuTopology = null;

        return oldValue;
      }

      if (!Type.isProperList(value) || Type.isEmptyList(value)) {
        raiseBadarg();
      }

      const isId = (term) =>
        Type.isInteger(term) &&
        Type.integerToBigInt(term) >= -1n &&
        Type.integerToBigInt(term) <= 65535n;

      const cpus = Type.listToArray(value).map((term) => {
        if (!Type.isRecordTuple(term, "cpu", 7) || !term.slice(1).every(isId)) {
          raiseBadarg();
        }

        const [node, processor, processorNode, core, thread, logical] = term
          .slice(1)
          .map((id) => Type.integerToNumber(id));

        return {
          term,
          node,
          processor,
          processorNode,
          logical,
          position: [processor, node, processorNode, core, thread],
        };
      });

      // The first difference between the positions, or 0 for the same position
      const comparePositions = (cpu1, cpu2) =>
        cpu1.position
          .map((id, index) => id - cpu2.position[index])
          .find((difference) => difference !== 0) ?? 0;

      cpus.sort(comparePositions);

      const hasNodes = cpus[0].node >= 0 || cpus[0].processorNode >= 0;

      // A processor is in one node, or has nodes in it, for all processors or for none. As on the BEAM,
      // the first one can have both.
      const isValidNext = (cpu, previous) => {
        if (comparePositions(cpu, previous) === 0) {
          return false;
        }

        if (!hasNodes) {
          return cpu.node < 0 && cpu.processorNode < 0;
        }

        return (
          (cpu.processor !== previous.processor ||
            cpu.node === previous.node) &&
          cpu.node >= 0 !== cpu.processorNode >= 0
        );
      };

      if (
        new Set(cpus.map(({logical}) => logical)).size !== cpus.length ||
        !cpus.slice(1).every((cpu, index) => isValidNext(cpu, cpus[index]))
      ) {
        raiseBadarg();
      }

      const internal = Type.list(cpus.map(({term}) => term));

      // Formatted here, so :erlang.system_info/1 doesn't bring the function into each bundle.
      const formatted = Interpreter.moduleProxy(Type.atom("erlang"))[
        "format_cpu_topology/1"
      ](internal);

      systemFlags.cpuTopology = {internal, formatted};

      return oldValue;
    }

    if (name === "max_heap_size") {
      const newValue = Erlang["_process_flag_value/2"](name, value);

      if (newValue === null) {
        raiseBadarg();
      }

      const size = Type.integerToBigInt(
        Type.mapGet(newValue, Type.atom("size")),
      );

      const minSize = Type.integerToBigInt(
        systemFlags.processDefault("min_heap_size"),
      );

      if (size !== 0n && size < minSize) {
        raiseBadarg();
      }

      return setProcessDefault(newValue);
    }

    if (name === "microstate_accounting") {
      if (!isAtomValue("true", "false", "reset")) {
        raiseBadarg();
      }

      const oldValue = systemFlags.microstateAccounting;

      if (!isAtomValue("reset")) {
        systemFlags.microstateAccounting = Type.isTrue(value);
      }

      return Type.boolean(oldValue);
    }

    // Unlike in process_flag/2, a size can go below the current one. The BEAM keeps these two as signed
    // 32-bit integers, so a larger heap size wraps around there. That's a bad value here.
    if (name === "min_bin_vheap_size" || name === "min_heap_size") {
      const size = Erlang["_next_heap_size/1"](Number(smallValue()));

      if (size === null || size > 2 ** 31 - 1) {
        raiseBadarg();
      }

      return setProcessDefault(Type.integer(size));
    }

    // Only counted, since the client's one scheduler never runs two processes at once. The state is the
    // one after the call, and stays blocked while another process has a block.
    if (name === "multi_scheduling") {
      if (!isAtomValue("block", "block_normal", "unblock", "unblock_normal")) {
        raiseBadarg();
      }

      const action = Type.atomToString(value);
      const pid = Erlang["self/0"]();

      if (action.startsWith("un")) {
        systemFlags.release(action.slice(2), pid);
      } else {
        systemFlags.hold(action, pid);
      }

      return Type.atom(systemFlags.multiSchedulingState());
    }

    if (name === "outstanding_system_requests_limit") {
      const oldValue = systemFlags.outstandingSystemRequestsLimit;

      systemFlags.outstandingSystemRequestsLimit = Number(
        integerValue(1n, 2n ** 27n - 1n),
      );

      return Type.integer(oldValue);
    }

    // The BEAM raises this one too where it can't bind schedulers to CPUs, like on macOS.
    if (name === "scheduler_bind_type") {
      if (!isAtomValue("unbound")) {
        Interpreter.raiseBifError("notsup", "erlang", "system_flag", [
          flag,
          value,
        ]);
      }

      return value;
    }

    // The runtime places every process on the main thread until #3249, so the counts can only be set to the 1
    // they already are.
    if (
      name === "dirty_cpu_schedulers_online" ||
      name === "schedulers_online"
    ) {
      if (!Interpreter.isStrictlyEqual(value, Type.integer(1))) {
        raiseBadarg();
      }

      return Type.integer(1);
    }

    // Only counted, since the client doesn't measure its scheduler's time. As on the BEAM, it's on while any
    // process has a true that it hasn't taken back with a false.
    if (name === "scheduler_wall_time") {
      if (!Type.isBoolean(value)) {
        raiseBadarg();
      }

      const oldValue = systemFlags.isHeld(name);
      const pid = Erlang["self/0"]();

      if (Type.isTrue(value)) {
        systemFlags.hold(name, pid);
      } else {
        systemFlags.release(name, pid);
      }

      return Type.boolean(oldValue);
    }

    // The client keeps no scheduling statistics.
    if (name === "scheduling_statistics") {
      if (!isAtomValue("enable", "disable", "clear")) {
        raiseBadarg();
      }

      return Type.boolean(true);
    }

    if (name === "sequential_tracer") {
      // The BEAM's tracer module for processes, in the form {Module, State}
      const isTracerTuple =
        Type.isTuple(value) &&
        Type.tupleSize(value) === 2 &&
        Interpreter.isStrictlyEqual(
          Type.tupleGet(value, 0),
          Type.atom("erl_tracer"),
        );

      const tracer = ERTS.etsTables.livePid(
        isTracerTuple ? Type.tupleGet(value, 1) : value,
      );

      if (tracer === null && !Type.isFalse(value)) {
        raiseBadarg();
      }

      // As on the BEAM, it can be a process that has ended, when nothing read the system info since.
      const oldValue = systemFlags.sequentialTracer ?? Type.boolean(false);
      systemFlags.sequentialTracer = tracer;

      return oldValue;
    }

    // Unlike the sequential tracer, it can be a process that has ended.
    if (name === "system_logger") {
      const isLocalPid =
        Type.isPid(value) &&
        ERTS.nodeTable.isLocal(value.node, value.segments[2]);

      if (!isLocalPid && !isAtomValue("logger", "undefined")) {
        raiseBadarg();
      }

      const oldValue = systemFlags.systemLogger ?? Type.atom("logger");
      systemFlags.systemLogger = isAtomValue("logger") ? null : value;

      return oldValue;
    }

    // The time warp mode is multi_time_warp, where the offset can't be finalized. The BEAM knows the
    // flag only with this value.
    if (name === "time_offset" && isAtomValue("finalize")) {
      return Type.atom("volatile");
    }

    if (name === "trace_control_word") {
      const oldValue = systemFlags.traceControlWord;
      systemFlags.traceControlWord = Number(integerValue(0n, 2n ** 32n - 1n));

      return Type.integer(oldValue);
    }

    raiseBadarg("badopt");
  },
  // End system_flag/2
  // Deps: [:erlang._next_heap_size/1, :erlang._process_flag_value/2, :erlang.format_cpu_topology/1, :erlang.self/0, :erlang.set_cpu_topology/1]

  // Start system_info/1
  "system_info/1": (item) => {
    const {systemFlags} = ERTS;

    const cpuTopology = () =>
      systemFlags.cpuTopology?.formatted ?? Type.atom("undefined");

    const raiseNotImplemented = (itemText) => {
      throw new HologramInterpreterError(
        `the ${itemText} system info item is not yet implemented in Hologram`,
        {isUnported: true},
      );
    };

    // The details of a clock of the OS, whose time is given in nanoseconds, as a BigInt
    const timeSource = (details, time) =>
      Type.list(
        [
          ...details,
          ["parallel", Type.atom("yes")],
          ["time", Type.integer(time)],
        ].map(([key, value]) => Type.tuple([Type.atom(key), value])),
      );

    if (Type.isAtom(item)) {
      const name = Type.atomToString(item);

      switch (name) {
        // One scheduler of each type, all of them online and active
        case "all_schedulers_state":
          return Type.list(
            ["normal", "dirty_cpu", "dirty_io"].map((type) =>
              Type.tuple([
                Type.atom(type),
                Type.integer(1),
                Type.integer(1),
                Type.integer(1),
              ]),
            ),
          );

        // The BEAM gives the full list also when they're off, as they are here.
        case "alloc_util_allocators":
          return Type.list(
            Erlang["_alloc_util_allocators/0"]().map((allocator) =>
              Type.atom(allocator),
            ),
          );

        // Only the allocator of the system is on. The settings of the BEAM's own allocation code, which
        // the client doesn't have, are left out.
        case "allocator": {
          const disabled = Type.keywordList([
            [Type.atom("e"), Type.boolean(false)],
          ]);

          return Type.tuple([
            Type.atom("undefined"),
            Type.list(),
            Type.list([Type.atom("sys_alloc")]),
            Type.keywordList([
              [
                Type.atom("sys_alloc"),
                Type.keywordList([
                  [Type.atom("e"), Type.boolean(true)],
                  [Type.atom("m"), Type.atom("libc")],
                ]),
              ],
              ...[...Erlang["_alloc_util_allocators/0"](), "test_alloc"].map(
                (allocator) => [Type.atom(allocator), disabled],
              ),
              [Type.atom("lock_physical_memory"), Type.atom("no")],
            ]),
          ]);
        }

        // The features that the client doesn't have, or has turned off as the BEAM's default is. There's no
        // time correction, see time_offset/0.
        case "async_dist":
        case "break_ignored":
        case "debug_compiled":
        case "dynamic_trace_probes":
        case "ets_always_compress":
        case "ets_realloc_moves":
        case "io_thread":
        case "kernel_poll":
        case "lock_checking":
        case "lock_counting":
        case "port_parallelism":
        case "time_correction":
          return Type.boolean(false);

        case "atom_count":
          return Type.integer(Type.atomCount());

        // The BEAM's default limits, which the client doesn't enforce
        case "atom_limit":
        case "dist_buf_busy_limit":
        case "process_limit":
          return Type.integer(1_048_576);

        // The BEAM's regular build, not a debug one
        case "build_type":
          return Type.atom("opt");

        // What the BEAM gives for a compiler it doesn't know
        case "c_compiler_used":
          return Type.tuple([Type.atom("undefined"), Type.atom("undefined")]);

        // The lists of things that the client never has or can't measure. The BEAM fills some of them, but
        // they describe its own memory, polling, threads and locks.
        case "allocated_areas":
        case "check_io":
        case "decentralized_counter_groups_map":
        case "dist_ctrl":
        case "ethread_info":
        case "reader_groups_map":
        case "taints":
          return Type.list();

        // The OTP release, see the otp_release item
        case "compat_rel":
          return Type.integer(29);

        // Always true on the BEAM, smp_support even with one scheduler
        case "constant_pool_support":
        case "eager_check_io":
        case "port_tasks":
        case "smp_support":
        case "threads":
          return Type.boolean(true);

        // The BEAM's fixed budget of reductions per scheduled run
        case "context_reductions":
          return Type.integer(4000);

        case "cpu_quota":
          return Type.atom("unknown");

        // The creation the client's own PIDs, ports and references carry. A BEAM without
        // distribution gives 0, which is the one its own identifiers carry.
        case "creation":
          return Type.integer(ERTS.nodeTable.clientCreation);

        // Undefined until it's set, since the client can't detect it.
        case "cpu_topology":
          return cpuTopology();

        // The client never drops a node entry, and the BEAM's default is to wait for a flush without a limit.
        case "delayed_node_table_gc":
        case "halt_flush_timeout":
          return Type.atom("infinity");

        // The one of ERTS 17.0, like the nif_version
        case "driver_version":
          return Type.charlist("3.3");

        case "dynamic_trace":
          return Type.atom("none");

        // The client has none of the C libraries that the BEAM can be built with.
        case "embedded_3pps":
          return Type.map([
            [Type.atom("included"), Type.list()],
            [Type.atom("excluded"), Type.list()],
          ]);

        // The BEAM's emulator without the JIT
        case "emu_flavor":
          return Type.atom("emu");

        // The BEAM's regular emulator, not a debug one
        case "emu_type":
          return Type.atom("opt");

        // In nanoseconds, as long after the start_time as on the BEAM. It's the end of the timers too, see
        // _start_timer/5.
        case "end_time":
          return Type.integer(9_223_372_035_000_000_000n);

        // Byte order of JS typed arrays on all supported platforms
        case "endian":
          return Type.atom("little");

        // The tables of the thread that asks
        case "ets_count":
          return Type.integer(ERTS.etsTables.count());

        case "ets_limit":
          return Type.integer(8192);

        case "fullsweep_after":
        case "min_bin_vheap_size":
        case "min_heap_size":
          return Type.tuple([item, systemFlags.processDefault(name)]);

        // The defaults of new processes, with only the size of max_heap_size
        case "garbage_collection":
          return Type.list(
            [
              "max_heap_size",
              "min_bin_vheap_size",
              "min_heap_size",
              "fullsweep_after",
            ].map((flag) => {
              const value = systemFlags.processDefault(flag);

              return Type.tuple([
                Type.atom(flag),
                flag === "max_heap_size"
                  ? Type.mapGet(value, Type.atom("size"))
                  : value,
              ]);
            }),
          );

        // In words
        case "heap_sizes":
          return Type.list(
            Erlang["_heap_sizes/0"]().map((size) => Type.integer(size)),
          );

        // The BEAM's only heap type, where each process has a heap of its own
        case "heap_type":
          return Type.atom("private");

        case "hipe_architecture":
        case "modified_timing_level":
          return Type.atom("undefined");

        // The browser gives one number, and none when it doesn't tell.
        case "logical_processors":
        case "logical_processors_available":
        case "logical_processors_online": {
          const count = globalThis.navigator?.hardwareConcurrency;

          return count ? Type.integer(count) : Type.atom("unknown");
        }

        case "machine":
          return Type.charlist("BEAM");

        // The map alone, while the BEAM's docs say {max_heap_size, Map}
        case "max_heap_size":
          return systemFlags.processDefault(name);

        case "max_integer":
          return Type.maxInteger();

        // The BEAM's default for new processes
        case "message_queue_data":
          return Type.atom("on_heap");

        case "multi_scheduling":
          return Type.atom(systemFlags.multiSchedulingState());

        // Empty also while blocked, as on a BEAM with one scheduler
        case "multi_scheduling_blockers":
        case "normal_multi_scheduling_blockers":
          return Type.list();

        case "nif_version":
          return Type.charlist("2.18");

        // The browser's own clock, without what ERTS.monotonicTime() adds to it. The resolutions, in ticks
        // per second, are nominal, since browsers don't tell how much they round the time.
        case "os_monotonic_time_source":
          return timeSource(
            [
              ["function", Type.atom("performance_now")],
              ["resolution", Type.integer(1_000_000)],
              ["used_resolution", Type.integer(1_000_000)],
              ["extended", Type.atom("no")],
            ],
            BigInt(Math.round(performance.now() * 1_000_000)),
          );

        case "os_system_time_source":
          return timeSource(
            [
              ["function", Type.atom("date_now")],
              ["resolution", Type.integer(1000)],
            ],
            BigInt(Date.now()) * 1_000_000n,
          );

        // The runtime is sandboxed from the underlying OS. Web conventions are closest to :unix
        // (paths, etc.), and :web identifies the browser or webview.
        case "os_type":
          return Type.tuple([Type.atom("unix"), Type.atom("web")]);

        // The runtime is sandboxed from the underlying OS, so its version isn't known
        case "os_version":
          return Type.tuple([
            Type.integer(0),
            Type.integer(0),
            Type.integer(0),
          ]);

        // The newest Erlang/OTP release the client runtime emulates
        case "otp_release":
          return Type.charlist("29");

        case "outstanding_system_requests_limit":
          return Type.integer(systemFlags.outstandingSystemRequestsLimit);

        // The client has no ports.
        case "port_count":
          return Type.integer(0);

        // The BEAM's default. It raises the limit when the OS lets it open more files.
        case "port_limit":
          return Type.integer(65_536);

        // The processes of the thread that asks. Without the scheduler there are only the root process
        // and the standard output devices.
        case "process_count":
          return Type.integer(
            ERTS.scheduler?.processCount() ??
              ERTS.standardDevices.registeredNames().length + 1,
          );

        case "scheduler_bind_type":
          return Type.atom("unbound");

        // One element per scheduler
        case "scheduler_bindings":
          return Type.tuple([Type.atom("unbound")]);

        // The runtime places every process on the main thread until #3249. The thread_pool_size is the
        // BEAM's default.
        case "dirty_cpu_schedulers":
        case "dirty_cpu_schedulers_online":
        case "dirty_io_schedulers":
        case "run_queues":
        case "scheduler_id":
        case "schedulers":
        case "schedulers_active":
        case "schedulers_online":
        case "schedulers_total":
        case "thread_pool_size":
          return Type.integer(1);

        // The total, online and active ones
        case "schedulers_state":
          return Type.tuple([
            Type.integer(1),
            Type.integer(1),
            Type.integer(1),
          ]);

        // What a BEAM that doesn't collect the statistics gives
        case "scheduling_statistics":
        case "total_scheduling_statistics":
          return Type.list(
            [
              "process_max",
              "process_high",
              "process_normal",
              "process_low",
              "port",
            ].map((type) =>
              Type.tuple([Type.atom(type), Type.integer(0), Type.integer(0)]),
            ),
          );

        // As on the BEAM, reading it is what drops a tracer that has ended.
        case "sequential_tracer":
          if (
            systemFlags.sequentialTracer !== null &&
            ERTS.etsTables.livePid(systemFlags.sequentialTracer) === null
          ) {
            systemFlags.sequentialTracer = null;
          }

          return Type.tuple([
            item,
            systemFlags.sequentialTracer ?? Type.boolean(false),
          ]);

        // The client's monotonic clock starts at 0.
        case "start_time":
          return Type.integer(0);

        case "system_architecture":
          return Type.charlist("javascript-unknown-web");

        case "system_logger":
          return systemFlags.systemLogger ?? Type.atom("logger");

        // The BEAM's text for one scheduler of each type, without the JIT
        case "system_version":
          return Type.charlist(
            "Erlang/OTP 29 [erts-17.0] [source] [64-bit] [smp:1:1] [ds:1:1:1] [async-threads:1]\n",
          );

        case "time_offset":
          return Type.atom("volatile");

        // The client's time offset can change at any time, as the system clock does.
        case "time_warp_mode":
          return Type.atom("multi_time_warp");

        // Only a BEAM with time correction has it.
        case "tolerant_timeofday":
          return Type.atom("disabled");

        case "trace_control_word":
          return Type.integer(systemFlags.traceControlWord);

        case "update_cpu_info":
          return Type.atom("unchanged");

        // The ERTS of OTP 29.0, to go with the otp_release item
        case "version":
          return Type.charlist("17.0");

        // In bytes. The client emulates a 64-bit BEAM.
        case "wordsize":
          return Type.integer(8);

        case "dist":
        case "info":
        case "loaded":
        case "procs":
          return Erlang["_system_info_report/1"](name);

        // The items that the BEAM has and the client doesn't yet
        case "beam_jump_table":
        case "compile_info":
        case "emu_args":
        case "ethread_used_tse":
        case "literal_test":
        case "snifs":
        case "thread_progress":
          raiseNotImplemented(`:${name}`);
      }
    }

    // The BEAM goes through erlang:get_alloc_info/2 here, which takes an allocator or a list of them, and
    // asks system_info/1 for their info in a message.
    for (const kind of ["allocator", "allocator_sizes"]) {
      if (!Type.isRecordTuple(item, kind, 2)) {
        continue;
      }

      const [boxedKind, asked] = Type.tupleToArray(item);
      const isList = Type.isList(asked);

      if (!isList && !Type.isAtom(asked)) {
        Interpreter.raiseFunctionClauseError("erlang", "get_alloc_info", 2, [
          boxedKind,
          asked,
        ]);
      }

      const allocators = isList ? asked : Type.list([asked]);

      const answers = Erlang["_allocator_info/2"](kind, allocators)?.map(
        ([allocator, info]) => [
          allocator,
          info === null
            ? Type.boolean(false)
            : Type.list([
                Type.tuple([Type.atom("instance"), Type.integer(0), info]),
              ]),
        ],
      );

      if (!answers) {
        Interpreter.raiseBifError(
          "badarg",
          "erlang",
          "system_info",
          [Type.tuple([boxedKind, ERTS.uniqueReference(), allocators])],
          undefined,
          null,
          {function: "get_alloc_info", arityOrArgs: 2},
        );
      }

      return isList ? Type.keywordList(answers) : answers[0][1];
    }

    // The answer comes in a message. On the BEAM each thread with allocators sends one, and here only the
    // one scheduler does, which has the ID 1 (see :erts_internal.no_aux_work_threads/0).
    for (const kind of ["allocator", "allocator_sizes", "memory_internal"]) {
      if (!Type.isRecordTuple(item, kind, 3)) {
        continue;
      }

      const [_kind, ref, allocators] = Type.tupleToArray(item);

      const answers =
        Type.isReference(ref) &&
        ERTS.nodeTable.isLocal(ref.node, ref.creation) &&
        Erlang["_allocator_info/2"](kind, allocators);

      if (answers) {
        const entries = answers.map(([allocator, info]) =>
          Type.tuple(
            info === null
              ? [allocator, Type.boolean(false)]
              : [allocator, Type.integer(0), info],
          ),
        );

        Interpreter.scheduler().send(
          Erlang["self/0"](),
          Type.tuple([ref, Type.integer(1), Type.list(entries)]),
        );

        return Type.boolean(true);
      }
    }

    if (Type.isRecordTuple(item, "cpu_topology", 2)) {
      const kind = Type.tupleGet(item, 1);

      if (
        Interpreter.isStrictlyEqual(kind, Type.atom("defined")) ||
        Interpreter.isStrictlyEqual(kind, Type.atom("used"))
      ) {
        return cpuTopology();
      }

      if (Interpreter.isStrictlyEqual(kind, Type.atom("detected"))) {
        return Type.atom("undefined");
      }
    }

    // The rest of the memory_checker tuples raise, as on a BEAM without a memory checker, which
    // test_server:memory_checker/0 counts on.
    if (Type.isRecordTuple(item, "memory_checker", 2)) {
      const action = Type.tupleGet(item, 1);

      if (Interpreter.isStrictlyEqual(action, Type.atom("test_leak"))) {
        return Type.atom("ok");
      }

      if (Interpreter.isStrictlyEqual(action, Type.atom("test_overflow"))) {
        raiseNotImplemented("{:memory_checker, :test_overflow}");
      }
    }

    if (Type.isRecordTuple(item, "internal_cpu_topology", 2)) {
      raiseNotImplemented("{:internal_cpu_topology, _}");
    }

    // In bytes, like the wordsize item. Both sizes are the same on a 64-bit BEAM.
    if (Type.isRecordTuple(item, "wordsize", 2)) {
      const kind = Type.tupleGet(item, 1);

      if (
        Interpreter.isStrictlyEqual(kind, Type.atom("internal")) ||
        Interpreter.isStrictlyEqual(kind, Type.atom("external"))
      ) {
        return Type.integer(8);
      }
    }

    Interpreter.raiseBifError("badarg", "erlang", "system_info", [item]);
  },
  // End system_info/1
  // Deps: [:erlang._alloc_util_allocators/0, :erlang._allocator_info/2, :erlang._heap_sizes/0, :erlang._system_info_report/1, :erlang.self/0]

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

    const options = Erlang["_external_term_options/1"](opts);

    if (options === null) {
      Interpreter.raiseBifError("badarg", "erlang", "term_to_binary", [
        term,
        opts,
      ]);
    }

    const encoded = Erlang["_encode_external_term/2"](term, options);

    if (options.level === 0) {
      return Bitstring.fromBytes(encoded);
    }

    // The shortest zlib stream is 8 bytes: a 2-byte header, an empty block and a 4-byte checksum.
    // A shorter term would only grow, so it isn't compressed at all.
    if (COMPRESSED_HEADER_SIZE + 8 > encoded.length) {
      return Bitstring.fromBytes(encoded);
    }

    const payload = encoded.subarray(1);
    const stream = Erlang_Zlib["_deflate/2"](payload, options.level);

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
  // Deps: [:erlang._encode_external_term/2, :erlang._external_term_options/1, :zlib._deflate/2]

  // The BEAM splits the bytes into several binaries to avoid copying the large ones. Its docs promise
  // only that the list joins to what term_to_binary/1 gives, so here it's always one binary.
  // Start term_to_iovec/1
  "term_to_iovec/1": (term) => {
    return Type.list([Erlang["term_to_binary/1"](term)]);
  },
  // End term_to_iovec/1
  // Deps: [:erlang.term_to_binary/1]

  // Gives one binary, see term_to_iovec/1.
  // Start term_to_iovec/2
  "term_to_iovec/2": (term, opts) => {
    try {
      return Type.list([Erlang["term_to_binary/2"](term, opts)]);
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "erlang", "term_to_iovec", [
          term,
          opts,
        ]);
      }

      throw error;
    }
  },
  // End term_to_iovec/2
  // Deps: [:erlang.term_to_binary/2]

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

    const currentOffset =
      Type.integerToBigInt(systemTime) - Type.integerToBigInt(monotonicTime);

    const drift =
      ERTS.keptTimeOffset === null ? null : currentOffset - ERTS.keptTimeOffset;

    // The clocks are read one after the other, and the system one moves in whole milliseconds, so their
    // difference is never quite the same. A change of more than 10 ms is a real one, like after sleep
    // or when the OS clock was set.
    if (drift === null || drift > 10_000_000n || drift < -10_000_000n) {
      ERTS.keptTimeOffset = currentOffset;
    }

    return Type.integer(ERTS.keptTimeOffset);
  },
  // End time_offset/0
  // Deps: [:erlang.monotonic_time/0, :os.system_time/0]

  // Start time_offset/1
  // See: docs/erlang_time_functions_porting_strategy.md
  "time_offset/1": (unit) => {
    if (!Erlang["_is_valid_time_unit/1"](unit)) {
      Interpreter.raiseBifError("badarg", "erlang", "time_offset", [unit]);
    }
    const nativeTime = Erlang["time_offset/0"]();

    return Erlang["_convert_native_time/2"](nativeTime, unit);
  },
  // End time_offset/1
  // Deps: [:erlang._convert_native_time/2, :erlang._is_valid_time_unit/1, :erlang.time_offset/0]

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

  // Start unalias/1
  "unalias/1": (ref) => {
    const scheduler = Interpreter.scheduler();

    if (!Type.isReference(ref)) {
      Interpreter.raiseBifError("badarg", "erlang", "unalias", [ref]);
    }

    return Type.boolean(scheduler.unalias(scheduler.current(), ref));
  },
  // End unalias/1
  // Deps: []

  // Start unique_integer/0
  "unique_integer/0": () => {
    return Type.integer(
      ERTS.threads === null
        ? ERTS.uniqueIntegerSequence.next()
        : ERTS.threads.uniqueInteger(),
    );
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

  // Start unlink/1
  "unlink/1": (pidOrPort) => {
    const scheduler = Interpreter.scheduler();

    if (Type.isPid(pidOrPort)) {
      scheduler.unlinkPid(scheduler.current(), pidOrPort);
    } else if (
      !Type.isPort(pidOrPort) ||
      pidOrPort.node !== ERTS.nodeTable.CLIENT_NODE
    ) {
      Interpreter.raiseBifError("badarg", "erlang", "unlink", [pidOrPort]);
    }

    return Type.boolean(true);
  },
  // End unlink/1
  // Deps: []

  // It doesn't call :io.put_chars/2 itself. IO.warn/1,2 do, once the name standard_error isn't the
  // browser's own device's, and only this function can take it from the device. So the dependency is
  // here, and the apps that never unregister a name don't ship OTP's :io module for it.
  // Start unregister/1
  "unregister/1": (name) => {
    const scheduler = Interpreter.scheduler();

    if (!Type.isAtom(name) || !scheduler.unregister(name)) {
      Interpreter.raiseBifError("badarg", "erlang", "unregister", [name]);
    }

    return Type.boolean(true);
  },
  // End unregister/1
  // Deps: [:io.put_chars/2]

  // A build without pausable execution has no scheduler, so only the standard output devices have a
  // name.
  // Start whereis/1
  "whereis/1": (name) => {
    if (!Type.isAtom(name)) {
      Interpreter.raiseBifError("badarg", "erlang", "whereis", [name]);
    }

    return ERTS.lookupName(name) ?? Type.atom("undefined");
  },
  // End whereis/1
  // Deps: []

  // Start xor/2
  "xor/2": (left, right) => {
    if (!Type.isBoolean(left) || !Type.isBoolean(right)) {
      Interpreter.raiseBifError("badarg", "erlang", "xor", [left, right]);
    }

    return Type.boolean(Type.atomToString(left) != Type.atomToString(right));
  },
  // End xor/2
  // Deps: []

  // For code that can't pause: it can't stop in the middle, so it goes on at once. Code that can
  // pause lets the other processes run instead (see Scheduler.yield).
  // Start yield/0
  "yield/0": () => {
    return Type.boolean(true);
  },
  // End yield/0
  // Deps: []
};

export default Erlang;
