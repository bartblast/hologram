"use strict";

import Bitstring from "../bitstring.mjs";
import Erlang from "./erlang.mjs";
import ERTS from "../erts.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Erts_Internal = {
  // The chunks of a BEAM file as Uint8Array views on the binary's bytes, in a Map keyed by their
  // four-character names, or null when the binary isn't a well-formed BEAM file. The last of the
  // chunks with the same name wins. Bytes after the end that the header gives are ignored.
  // Start _beam_chunks/1
  "_beam_chunks/1": (binary) => {
    const bytes = Bitstring.toBytes(binary);

    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);

    const nameAt = (offset) =>
      String.fromCharCode(...bytes.subarray(offset, offset + 4));

    if (bytes.length < 12 || nameAt(0) !== "FOR1" || nameAt(8) !== "BEAM") {
      return null;
    }

    const end = 8 + view.getInt32(4);

    if (end > bytes.length) {
      return null;
    }

    const chunks = new Map();
    let offset = 12;

    while (offset < end) {
      const start = offset + 8;

      if (start > end) {
        return null;
      }

      const size = view.getInt32(offset + 4);
      const name = nameAt(offset);

      // Chunks are padded to 4 bytes, the last one too.
      offset = start + Math.ceil(size / 4) * 4;

      if (size < 0 || offset > end) {
        return null;
      }

      chunks.set(name, bytes.subarray(start, start + size));
    }

    return chunks;
  },
  // End _beam_chunks/1
  // Deps: []

  // The name of the module that the given chunks of a valid BEAM file define: the first of its atoms.
  // Start _beam_module_name/1
  "_beam_module_name/1": (chunks) => {
    const bytes = chunks.get("AtU8");

    // After the number of atoms comes the size of the first one: in one byte, or, when the number is
    // negative, in the compact format, which has one byte up to 15, else two, the high bits first, or
    // a byte that says how many bytes follow.
    const first = bytes[4];
    let size = first;
    let start = 5;

    if (bytes[0] > 127) {
      if ((first & 8) === 0) {
        size = first >> 4;
      } else if ((first & 16) === 0) {
        size = ((first >> 5) << 8) | bytes[5];
        start = 6;
      } else {
        start = 7 + (first >> 5);

        size = bytes
          .subarray(5, start)
          .reduce((value, digit) => value * 256 + digit, 0);
      }
    }

    return Bitstring.toText(
      Bitstring.fromBytes(bytes.subarray(start, start + size)),
    );
  },
  // End _beam_module_name/1
  // Deps: []

  // Whether the BEAM would accept the tables in the given chunks of a BEAM file. The terms in the
  // literal table aren't decoded, and the entries of the debug and the record table aren't read,
  // since that would bring the external term decoder and an instruction reader to the page.
  // Start _has_valid_beam_tables/1
  "_has_valid_beam_tables/1": (chunks) => {
    const TAG_I = 1;
    const TAG_A = 2;

    // Reading past the end of a table throws a RangeError, like DataView does.
    const check = (condition) => {
      if (!condition) {
        throw new RangeError();
      }
    };

    const openTable = (name) => {
      const bytes = chunks.get(name) ?? new Uint8Array(0);

      const view = new DataView(
        bytes.buffer,
        bytes.byteOffset,
        bytes.byteLength,
      );

      let offset = 0;

      const table = {
        isEmpty: bytes.length === 0,
        view,

        readBytes(size) {
          check(size >= 0 && offset + size <= bytes.length);
          offset += size;

          return bytes.subarray(offset - size, offset);
        },

        readByte: () => view.getUint8(offset++),

        readInt() {
          offset += 4;
          return view.getInt32(offset - 4);
        },

        // A number in the compact format of the code chunk, with its tag. No table allows a negative
        // number, or one of 2^59 or more.
        readTagged() {
          const first = table.readByte();
          const tag = first & 7;

          if ((first & 8) === 0) {
            return {tag, number: first >> 4};
          }

          if ((first & 16) === 0) {
            return {tag, number: ((first >> 5) << 8) | table.readByte()};
          }

          const size = (first >> 5) + 2;
          const digits = table.readBytes(size);

          check(
            size < 8
              ? tag !== TAG_I || digits[0] < 128
              : size === 8 && digits[0] < 8,
          );

          return {
            tag,
            number: digits.reduce((value, digit) => value * 256 + digit, 0),
          };
        },

        readText(size) {
          check(Bitstring.isText(Bitstring.fromBytes(table.readBytes(size))));
        },
      };

      return table;
    };

    const readTables = () => {
      const code = openTable("Code");
      const header = code.readBytes(code.readInt());
      check(header.length >= 16 && code.view.getInt32(4) === 0);

      // Unsigned, as the BEAM compares it with labels
      const labelCount = code.view.getUint32(12);

      const atoms = openTable("AtU8");
      const signedAtomCount = atoms.readInt();
      const atomCount = Math.abs(signedAtomCount);
      check(atomCount > 0);

      // A negative count says that the lengths are in the compact format.
      for (let i = 0; i < atomCount; ++i) {
        atoms.readText(
          signedAtomCount < 0 ? atoms.readTagged().number : atoms.readByte(),
        );
      }

      // Index 0 stands for the empty list.
      const checkAtom = (index) => check(index >= 0 && index <= atomCount);
      const checkArity = (arity) => check(arity >= 0 && arity <= 255);

      const readEntries = (table, readEntry) => {
        const count = table.readInt();
        check(count >= 0);

        for (let i = 0; i < count; ++i) {
          readEntry(table);
        }
      };

      readEntries(openTable("ImpT"), (imports) => {
        checkAtom(imports.readInt());
        checkAtom(imports.readInt());
        checkArity(imports.readInt());
      });

      readEntries(openTable("ExpT"), (exports) => {
        checkAtom(exports.readInt());
        checkArity(exports.readInt());
        check(exports.readInt() >= 0);
      });

      const funs = openTable("FunT");

      if (!funs.isEmpty) {
        readEntries(funs, () => {
          checkAtom(funs.readInt());
          funs.readInt();
          const label = funs.readInt();
          check(label > 0 && label < labelCount);
          funs.readBytes(12);
        });
      }

      const literals = openTable("LitT");

      // A size other than 0 says that the table is compressed, as before OTP 28.
      if (!literals.isEmpty && literals.readInt() === 0) {
        readEntries(literals, () => {
          check(literals.readBytes(literals.readInt())[0] === 131);
        });
      }

      const lines = openTable("Line");

      if (!lines.isEmpty && lines.readInt() === 0) {
        lines.readBytes(8);
        const itemCount = lines.readInt();
        const nameCount = lines.readInt();
        check(itemCount >= 0 && nameCount >= 0);

        for (let i = 0; i < itemCount;) {
          const {tag, number} = lines.readTagged();

          // The BEAM lets a file's index be one too high.
          check(tag === TAG_I || (tag === TAG_A && number <= nameCount + 1));

          if (tag === TAG_I) {
            ++i;
          }
        }

        for (let i = 0; i < nameCount; ++i) {
          lines.readText((lines.readByte() << 8) | lines.readByte());
        }
      }

      const types = openTable("Type");
      const typesVersion = types.isEmpty ? null : types.readInt();

      if (typesVersion === 3 || typesVersion === 4) {
        const typeCount = types.readInt();
        check(typeCount > 0);

        for (let i = 0; i < typeCount; ++i) {
          let high = types.readByte();

          // Version 3 has no bit for native records.
          if (typesVersion === 3) {
            const union = high & 0x0f;
            high = ((high << 1) & 0xe0) | (union === 0x0f ? 0x1f : union);
          }

          const flags = (high << 8) | types.readByte();
          const hasMin = (flags & 0x2000) !== 0;
          const hasMax = (flags & 0x4000) !== 0;
          const hasUnit = (flags & 0x8000) !== 0;

          // Only floats and integers have bounds, and only bitstrings a unit.
          check(
            flags !== 0 &&
              (!(hasMin || hasMax) || (flags & 0x28) !== 0) &&
              (!hasUnit || (flags & 2) !== 0),
          );

          const bound = () => {
            const high = types.readInt();
            return (BigInt(high) << 32n) | BigInt(types.readInt() >>> 0);
          };

          const min = hasMin ? bound() : 2n ** 59n;
          const max = hasMax ? bound() : -(2n ** 59n) - 1n;

          if (hasUnit) {
            types.readByte();
          }

          // The first type must be the one of any term.
          check(i > 0 || ((flags & 0x1fff) === 0x1fff && min > max));
        }
      }

      const records = openTable("Recs");
      check(records.isEmpty || records.readInt() === 0);
    };

    try {
      readTables();
      return true;
    } catch (error) {
      if (error instanceof RangeError) {
        return false;
      }

      throw error;
    }
  },
  // End _has_valid_beam_tables/1
  // Deps: []

  // Parses a text as an integer in a base from 2 to 36, like erlang.erl's big_binary_to_int/2. Returns
  // the integer, badarg for a text that isn't one, or system_limit for an integer past the BEAM's size
  // limit or a text erlang.erl refuses by its size.
  // Start _parse_integer/2
  "_parse_integer/2": (binary, base) => {
    const baseValue = Type.integerToBigInt(base);
    const baseNum = Number(baseValue);
    const bytes = Bitstring.toBytes(binary);

    const digitValue = (byte) => {
      if (byte >= 48 && byte <= 57) {
        return byte - 48;
      }

      if (byte >= 97 && byte <= 122) {
        return byte - 87;
      }

      if (byte >= 65 && byte <= 90) {
        return byte - 55;
      }

      return 36;
    };

    const isNegative = bytes[0] === 45;
    const digitsStart = isNegative || bytes[0] === 43 ? 1 : 0;

    if (digitsStart === bytes.length) {
      return Type.atom("badarg");
    }

    let significantStart = digitsStart;

    while (bytes[significantStart] === 48) {
      ++significantStart;
    }

    // The sizes erlang.erl refuses before it looks at the characters
    if (
      bytes.length - significantStart >
      (baseNum < 10 ? 4_194_304 : 1_262_611)
    ) {
      return Type.atom("system_limit");
    }

    let digits = "";

    for (let i = digitsStart; i < bytes.length; ++i) {
      if (digitValue(bytes[i]) >= baseNum) {
        return Type.atom("badarg");
      }

      digits += String.fromCharCode(bytes[i]);
    }

    let value;

    if (baseNum === 10) {
      value = BigInt(digits);
    } else if (baseNum === 2 || baseNum === 8 || baseNum === 16) {
      const prefix = {2: "0b", 8: "0o", 16: "0x"}[baseNum];
      value = BigInt(prefix + digits);
    } else {
      // The largest chunk whose value still fits in a safe integer.
      let chunkLength = 1;

      while (baseNum ** (chunkLength + 1) <= Number.MAX_SAFE_INTEGER) {
        ++chunkLength;
      }

      value = 0n;

      for (let i = 0; i < digits.length; i += chunkLength) {
        const chunk = digits.slice(i, i + chunkLength);

        value =
          value * baseValue ** BigInt(chunk.length) +
          BigInt(
            [...chunk].reduce(
              (acc, digit) => acc * baseNum + parseInt(digit, 36),
              0,
            ),
          );
      }
    }

    if (Type.isPastIntegerLimit(value)) {
      return Type.atom("system_limit");
    }

    return Type.integer(isNegative ? -value : value);
  },
  // End _parse_integer/2
  // Deps: []

  // Start atomics_new/2
  "atomics_new/2": (size, opts) => {
    const raise = (reason) =>
      Interpreter.raiseBifError(reason, "erts_internal", "atomics_new", [
        size,
        opts,
      ]);

    // The BEAM reads both arguments as machine words, the size first.
    if (!Type.isInteger(size) || size <= 0) {
      raise("badarg");
    }

    if (size >= 2n ** 64n) {
      raise("system_limit");
    }

    if (!Type.isInteger(opts) || opts < 0) {
      raise("badarg");
    }

    // The most atomics whose bytes a machine word can count
    if (opts >= 2n ** 64n || size > (2n ** 64n - 1n) / 8n) {
      raise("system_limit");
    }

    // The lowest bit of the options is set for a signed array.
    const isSigned = (Type.integerToBigInt(opts) & 1n) === 1n;
    const arrayClass = isSigned ? BigInt64Array : BigUint64Array;
    let array;

    // The BEAM itself aborts when it can't allocate the array. What is thrown isn't checked, as it
    // differs between browsers.
    try {
      array = new arrayClass(Number(size));
    } catch {
      raise("system_limit");
    }

    // The registry also holds other native objects, so the functions that take the reference check
    // the kind.
    array[Symbol.for("hologram.atomic_array")] = "atomics";

    return ERTS.registerNativeObject(array);
  },
  // End atomics_new/2
  // Deps: []

  // Start beamfile_chunk/2
  "beamfile_chunk/2": (binary, name) => {
    const nameBytes =
      Type.isProperList(name) && Type.listLength(name) === 4
        ? Type.listToArray(name)
        : null;

    const isName =
      nameBytes !== null &&
      nameBytes.every(
        (byte) => Type.isInteger(byte) && byte >= 0 && byte <= 255,
      );

    if (!isName || !Type.isBinary(binary)) {
      Interpreter.raiseBifError("badarg", "erts_internal", "beamfile_chunk", [
        binary,
        name,
      ]);
    }

    const chunk = Erlang_Erts_Internal["_beam_chunks/1"](binary)?.get(
      String.fromCharCode(...nameBytes),
    );

    return chunk?.length > 0
      ? Bitstring.fromBytes(chunk)
      : Type.atom("undefined");
  },
  // End beamfile_chunk/2
  // Deps: [:erts_internal._beam_chunks/1]

  // Start beamfile_module_md5/1
  "beamfile_module_md5/1": (binary) => {
    if (!Type.isBinary(binary)) {
      Interpreter.raiseBifError(
        "badarg",
        "erts_internal",
        "beamfile_module_md5",
        [binary],
      );
    }

    const chunks = Erlang_Erts_Internal["_beam_chunks/1"](binary);

    if (
      chunks === null ||
      !Erlang_Erts_Internal["_has_valid_beam_tables/1"](chunks)
    ) {
      return Type.atom("undefined");
    }

    // The last 4 of the 24 bytes of each fun hold a part of this MD5, filled in after it was
    // computed, so they count as zeros.
    if (chunks.get("FunT")?.length > 0) {
      const funs = chunks.get("FunT").slice();

      if (funs.length % 24 !== 4) {
        return Type.atom("undefined");
      }

      for (let end = 28; end <= funs.length; end += 24) {
        funs.fill(0, end - 4, end);
      }

      chunks.set("FunT", funs);
    }

    // OTP 28 doesn't count the last two.
    const hashedChunks = [
      "AtU8",
      "Code",
      "StrT",
      "ImpT",
      "ExpT",
      "FunT",
      "LitT",
      "Meta",
      "Recs",
      "DbgB",
    ].filter((name) => chunks.has(name));

    return Erlang["md5/1"](
      Type.list(
        hashedChunks.map((name) => Bitstring.fromBytes(chunks.get(name))),
      ),
    );
  },
  // End beamfile_module_md5/1
  // Deps: [:erlang.md5/1, :erts_internal._beam_chunks/1, :erts_internal._has_valid_beam_tables/1]

  // Start binary_to_integer/2
  "binary_to_integer/2": (binary, base) => {
    // The BEAM returns big for any text whose digits may not fit in a machine word, valid or not, and
    // erlang.erl then parses it in Erlang code. The client parses a valid one right away, and returns
    // big only when that code raises, since the error comes from another line than for badarg.
    const badarg = Type.atom("badarg");

    if (!Type.isBinary(binary) || !Type.isInteger(base)) {
      return badarg;
    }

    const baseValue = Type.integerToBigInt(base);

    if (baseValue < 2n || baseValue > 36n) {
      return badarg;
    }

    const result = Erlang_Erts_Internal["_parse_integer/2"](binary, base);

    if (Type.isInteger(result)) {
      return result;
    }

    const bytes = Bitstring.toBytes(binary);
    let significantStart = bytes[0] === 43 || bytes[0] === 45 ? 1 : 0;

    while (bytes[significantStart] === 48) {
      ++significantStart;
    }

    return bytes.length - significantStart >
      Math.floor(59 / Math.log2(Number(baseValue)))
      ? Type.atom("big")
      : badarg;
  },
  // End binary_to_integer/2
  // Deps: [:erts_internal._parse_integer/2]

  // Start check_process_code/1
  "check_process_code/1": (module) => {
    if (!Type.isAtom(module)) {
      Interpreter.raiseBifError(
        "badarg",
        "erts_internal",
        "check_process_code",
        [module],
      );
    }

    return Type.boolean(
      ERTS.codeTable.isInOldCode(
        ERTS.scheduler?.current(),
        Type.atomToString(module),
      ),
    );
  },
  // End check_process_code/1
  // Deps: []

  // Start cmp_term/2
  "cmp_term/2": (term1, term2) => {
    return Type.integer(Interpreter.compareTermsExactly(term1, term2));
  },
  // End cmp_term/2
  // Deps: []

  // Start counters_add/3
  "counters_add/3": (ref, index, increment) => {
    const counter = Erlang_Atomics["_get_atomic/3"](ref, index, "counters");
    const value = Erlang_Atomics["_get_increment/1"](increment);

    if (counter === null || value === null) {
      Interpreter.raiseBifError("badarg", "erts_internal", "counters_add", [
        ref,
        index,
        increment,
      ]);
    }

    counter.array[counter.offset] += value;

    return Type.atom("ok");
  },
  // End counters_add/3
  // Deps: [:atomics._get_atomic/3, :atomics._get_increment/1]

  // Start counters_get/2
  "counters_get/2": (ref, index) => {
    const counter = Erlang_Atomics["_get_atomic/3"](ref, index, "counters");

    if (counter === null) {
      Interpreter.raiseBifError("badarg", "erts_internal", "counters_get", [
        ref,
        index,
      ]);
    }

    return Type.integer(counter.array[counter.offset]);
  },
  // End counters_get/2
  // Deps: [:atomics._get_atomic/3]

  // Start counters_info/1
  "counters_info/1": (ref) => {
    const array = Erlang_Atomics["_get_array/2"](ref, "counters");

    if (array === null) {
      Interpreter.raiseBifError("badarg", "erts_internal", "counters_info", [
        ref,
      ]);
    }

    // What the BEAM takes with one scheduler: 32 bytes for the array itself, and two cache lines of 64
    // bytes for each 8 counters, as it keeps one more copy of them than there are schedulers
    const memory = 32 + 128 * Math.ceil(array.length / 8);

    return Type.map([
      [Type.atom("memory"), Type.integer(memory)],
      [Type.atom("size"), Type.integer(array.length)],
    ]);
  },
  // End counters_info/1
  // Deps: [:atomics._get_array/2]

  // The BEAM keeps a copy of the counters for each scheduler. The client has one array, as the
  // runtime places every process on the main thread until #3249.
  // Start counters_new/1
  "counters_new/1": (size) => {
    const raise = (reason) =>
      Interpreter.raiseBifError(reason, "erts_internal", "counters_new", [
        size,
      ]);

    if (!Type.isInteger(size) || size <= 0) {
      raise("badarg");
    }

    // The most counters the BEAM takes with one scheduler
    if (size > (2n ** 64n - 1n) / 32n) {
      raise("system_limit");
    }

    let array;

    // The BEAM itself aborts when it can't allocate the array. What is thrown isn't checked, as it
    // differs between browsers.
    try {
      array = new BigInt64Array(Number(size));
    } catch {
      raise("system_limit");
    }

    // The registry also holds other native objects, so the functions that take the reference check
    // the kind.
    array[Symbol.for("hologram.atomic_array")] = "counters";

    return ERTS.registerNativeObject(array);
  },
  // End counters_new/1
  // Deps: []

  // Start counters_put/3
  "counters_put/3": (ref, index, term) => {
    const counter = Erlang_Atomics["_get_atomic/3"](ref, index, "counters");

    const value =
      counter === null
        ? null
        : Erlang_Atomics["_get_value/2"](counter.array, term);

    if (value === null) {
      Interpreter.raiseBifError("badarg", "erts_internal", "counters_put", [
        ref,
        index,
        term,
      ]);
    }

    counter.array[counter.offset] = value;

    return Type.atom("ok");
  },
  // End counters_put/3
  // Deps: [:atomics._get_atomic/3, :atomics._get_value/2]

  // The client never has distribution started, so there's no node to create a channel from.
  // Start create_dist_channel/3
  "create_dist_channel/3": (_node, _controller, _opts) => {
    return Type.atom("badarg");
  },
  // End create_dist_channel/3
  // Deps: []

  // The code of the process that stands in for one that couldn't be started on another node. OTP's own
  // code logs through error_logger, which needs OTP's logger. The text is what Elixir's Logger prints.
  // Start crasher/6
  "crasher/6": (node, module, fun, args, options, reason) => {
    const [nodeText, moduleText, funText, argsText, optionsText] = [
      node,
      module,
      fun,
      args,
      options,
    ].map((term) => Interpreter.inspect(term));

    const optionsPart = Type.isEmptyList(options) ? "" : ` (${optionsText})`;

    ERTS.standardDevices.warn(
      `** Can not start ${moduleText}:${funText},${argsText}${optionsPart} on ${nodeText} **`,
    );

    return Erlang["exit/1"](reason);
  },
  // End crasher/6
  // Deps: [:erlang.exit/1]

  // The client has no connection to any node, so valid arguments answer as for a node that can't be
  // reached. The answer is a message to the caller, sent before the function returns.
  // Start dist_spawn_request/4
  "dist_spawn_request/4": (node, mfa, options, type) => {
    // First, so that a build without the scheduler raises for bad arguments too.
    const scheduler = Interpreter.scheduler();

    const badarg = Type.atom("badarg");

    const isAtomIn = (term, names) =>
      Type.isAtom(term) && names.includes(Type.atomToString(term));

    if (
      !Type.isAtom(node) ||
      isAtomIn(node, [ERTS.nodeTable.CLIENT_NODE]) ||
      !Type.isTuple(mfa) ||
      Type.tupleSize(mfa) !== 3
    ) {
      return badarg;
    }

    const [module, fun, args] = Type.tupleToArray(mfa);

    if (
      !Type.isAtom(module) ||
      !Type.isAtom(fun) ||
      !Type.isProperList(args) ||
      !Type.isList(options)
    ) {
      return badarg;
    }

    // Any other type counts as spawn_opt.
    const isRequest = isAtomIn(type, ["spawn_request"]);

    let hasMonitor = false;
    let reply = "yes";
    let replyTag = Type.atom("spawn_reply");

    // Returns false when the option is bad. The other node is the one to check the options that aren't
    // known here, so they're not bad.
    const applyOption = (option) => {
      if (isAtomIn(option, ["monitor"])) {
        hasMonitor = true;
        return true;
      }

      if (!Type.isTuple(option) || Type.tupleSize(option) !== 2) {
        return true;
      }

      const [key, value] = Type.tupleToArray(option);

      switch (Type.isAtom(key) ? Type.atomToString(key) : null) {
        case "link":
          return (
            Type.isProperList(value) &&
            Type.listToArray(value).every((item) =>
              isAtomIn(item, ["priority"]),
            )
          );

        case "monitor":
          hasMonitor = true;
          return Erlang["_monitor_options/1"](value) !== null;

        case "reply":
          if (
            !isRequest ||
            !isAtomIn(value, ["yes", "no", "error_only", "success_only"])
          ) {
            return false;
          }

          reply = Type.atomToString(value);
          return true;

        case "reply_tag":
          replyTag = value;
          return isRequest;

        default:
          return true;
      }
    };

    // The tail of an improper list is not an option, and it's noticed only when no option is bad.
    const items = Type.listToArray(options);
    const isImproper = Type.isImproperList(options);
    const heads = isImproper ? items.slice(0, -1) : items;

    // Reading stops at the first bad option, so the reply options behind it have no effect.
    const isValid = heads.every(applyOption);

    if (isValid ? isImproper : !isRequest) {
      return badarg;
    }

    const ref = ERTS.uniqueReference();

    if (reply === "yes" || reply === "error_only") {
      scheduler.send(
        scheduler.current().pid,
        Type.tuple([
          replyTag,
          ref,
          Type.atom("error"),
          Type.atom(isValid ? "noconnection" : "badopt"),
        ]),
      );
    }

    return isRequest ? ref : Type.tuple([ref, Type.boolean(hasMonitor)]);
  },
  // End dist_spawn_request/4
  // Deps: [:erlang._monitor_options/1]

  // The JS engine collects garbage on its own, so there's nothing to do.
  // Start garbage_collect/1
  "garbage_collect/1": (mode) => {
    if (
      !Type.isAtom(mode) ||
      !["major", "minor"].includes(Type.atomToString(mode))
    ) {
      Interpreter.raiseBifError("badarg", "erts_internal", "garbage_collect", [
        mode,
      ]);
    }

    return Type.boolean(true);
  },
  // End garbage_collect/1
  // Deps: []

  // The client never has distribution started, and a node without distribution has no creation to
  // give here. The one its identifiers have is NodeTable.clientCreation.
  // Start get_creation/0
  "get_creation/0": () => {
    return Type.atom("undefined");
  },
  // End get_creation/0
  // Deps: []

  // Sets the group leader of a process of the acting slot at once. For one of another slot it gives false, which
  // tells :erlang.group_leader/2 to call group_leader/3 and wait for the message, as on the BEAM when it can't
  // set it at once.
  //
  // It doesn't call :io.put_chars/2 itself. IO.inspect/1,2 do, once the group leader isn't one of the
  // browser's own devices, and only this function can set such a one. So the dependency is here, and
  // the apps that never set a group leader don't ship OTP's :io module.
  // Start group_leader/2
  "group_leader/2": (groupLeader, pid) => {
    const badarg = Type.atom("badarg");
    const ok = Type.boolean(true);

    if (!Type.isPid(groupLeader) || !Type.isPid(pid)) {
      return badarg;
    }

    // The client has no distribution, so the signal goes nowhere.
    if (pid.node !== ERTS.nodeTable.CLIENT_NODE) {
      return ok;
    }

    // As on the BEAM, it raises itself for a PID of another page load.
    if (!ERTS.nodeTable.isLocal(pid.node, pid.segments[2])) {
      Interpreter.raiseBifError("badarg", "erts_internal", "group_leader", [
        groupLeader,
        pid,
      ]);
    }

    if (ERTS.scheduler !== null) {
      const slot = ERTS.scheduler.remoteSlotOf(pid);

      // A slot that can't have a process has nobody to answer, so the process counts as ended.
      if (slot !== null) {
        return ERTS.threads.canHaveProcess(slot) ? Type.boolean(false) : badarg;
      }

      return ERTS.scheduler.setGroupLeader(pid, groupLeader) ? ok : badarg;
    }

    // Without the scheduler only the root process and the standard output devices live. Nothing reads
    // the group leader of a device, so it isn't kept.
    if (Interpreter.isStrictlyEqual(pid, ERTS.INIT_PID)) {
      ERTS.groupLeader = groupLeader;

      return ok;
    }

    return ERTS.standardDevices.isDevice(pid) ? ok : badarg;
  },
  // End group_leader/2
  // Deps: [:io.put_chars/2]

  // Sets the group leader like group_leader/2, and sends the caller {ref, result} with the result, true or
  // badarg. For a process of another slot, that slot does both. :erlang.group_leader/2 waits for the message.
  // Start group_leader/3
  "group_leader/3": (groupLeader, pid, ref) => {
    if (
      !Type.isPid(groupLeader) ||
      !Type.isPid(pid) ||
      !Type.isReference(ref) ||
      !ERTS.nodeTable.isLocal(pid.node, pid.segments[2]) ||
      !ERTS.nodeTable.isLocal(ref.node, ref.creation)
    ) {
      Interpreter.raiseBifError("badarg", "erts_internal", "group_leader", [
        groupLeader,
        pid,
        ref,
      ]);
    }

    const scheduler = Interpreter.scheduler();
    const result = Erlang_Erts_Internal["group_leader/2"](groupLeader, pid);

    if (Type.isFalse(result)) {
      scheduler.request(scheduler.remoteSlotOf(pid), "groupLeader", ref, [
        pid,
        groupLeader,
      ]);
    } else {
      scheduler.send(scheduler.current().pid, Type.tuple([ref, result]));
    }

    return Type.atom("ok");
  },
  // End group_leader/3
  // Deps: [:erts_internal.group_leader/2]

  // Start list_to_integer/2
  "list_to_integer/2": (list, base) => {
    // The BEAM returns big for any text whose first digits may not fit in a machine word. The client
    // parses a text of digits alone right away, and returns big only when it's past the size limit or
    // has something else after the digits.
    if (!Type.isList(list)) {
      return Type.atom("not_a_list");
    }

    const noInteger = Type.atom("no_integer");
    const length = Type.listLength(list);

    if (length === 0) {
      return noInteger;
    }

    if (!Type.isInteger(base)) {
      return Type.atom("badarg");
    }

    const baseValue = Type.integerToBigInt(base);

    if (baseValue < 2n || baseValue > 36n) {
      return Type.atom("badarg");
    }

    const baseNum = Number(baseValue);

    // Returns 36, which no base accepts, for anything that isn't a digit.
    const digitValue = (term) => {
      if (!Type.isInteger(term)) {
        return 36;
      }

      const code = Type.integerToBigInt(term);

      if (code >= 48n && code <= 57n) {
        return Number(code) - 48;
      }

      if (code >= 97n && code <= 122n) {
        return Number(code) - 87;
      }

      if (code >= 65n && code <= 90n) {
        return Number(code) - 55;
      }

      return 36;
    };

    const isSign = (term, code) =>
      Type.isInteger(term) && Type.integerToBigInt(term) === code;

    // The tail of an improper list is not an element, so only the heads are walked.
    const headCount = Type.isImproperList(list) ? length - 1 : length;

    let consumedCount = 0;
    let isNegative = false;
    let leadingZeroCount = 0;
    let digits = "";

    for (const item of Type.listItems(list)) {
      if (consumedCount === headCount) {
        break;
      }

      if (consumedCount === 0 && (isSign(item, 43n) || isSign(item, 45n))) {
        isNegative = isSign(item, 45n);
        ++consumedCount;
        continue;
      }

      const digit = digitValue(item);

      if (digit >= baseNum) {
        break;
      }

      if (digit === 0 && leadingZeroCount === digits.length) {
        ++leadingZeroCount;
      }

      digits += digit.toString(36);
      ++consumedCount;
    }

    if (digits === "") {
      return noInteger;
    }

    const significantDigitCount = digits.length - leadingZeroCount;

    if (
      significantDigitCount > Math.floor(59 / Math.log2(baseNum)) &&
      (consumedCount < length ||
        significantDigitCount > (baseNum < 10 ? 4_194_304 : 1_262_611))
    ) {
      return Type.atom("big");
    }

    let value;

    if (baseNum === 10) {
      value = BigInt(digits);
    } else if (baseNum === 2 || baseNum === 8 || baseNum === 16) {
      const prefix = {2: "0b", 8: "0o", 16: "0x"}[baseNum];
      value = BigInt(prefix + digits);
    } else {
      // The largest chunk whose value still fits in a safe integer.
      let chunkLength = 1;

      while (baseNum ** (chunkLength + 1) <= Number.MAX_SAFE_INTEGER) {
        ++chunkLength;
      }

      value = 0n;

      for (let i = 0; i < digits.length; i += chunkLength) {
        const chunk = digits.slice(i, i + chunkLength);

        value =
          value * baseValue ** BigInt(chunk.length) +
          BigInt(
            [...chunk].reduce(
              (acc, digit) => acc * baseNum + parseInt(digit, 36),
              0,
            ),
          );
      }
    }

    if (Type.isPastIntegerLimit(value)) {
      return Type.atom("big");
    }

    return Type.tuple([
      Type.integer(isNegative ? -value : value),
      Type.listDrop(list, consumedCount),
    ]);
  },
  // End list_to_integer/2
  // Deps: []

  // Start map_next/3
  "map_next/3": (path, map, acc) => {
    // Returns every remaining entry at once, never a continuation:
    // the client has no reductions to yield on.
    const raiseBadarg = () =>
      Interpreter.raiseBifError("badarg", "erts_internal", "map_next", [
        path,
        map,
        acc,
      ]);

    if (!Type.isMap(map)) {
      raiseBadarg();
    }

    const isIteratorMode =
      Type.isAtom(acc) && Type.atomToString(acc) === "iterator";

    if (!isIteratorMode && !Type.isList(acc)) {
      raiseBadarg();
    }

    let entries;

    if (Type.isInteger(path)) {
      const pathValue = Type.integerToBigInt(path);

      if (pathValue < 0n || pathValue > BigInt(Type.mapSize(map))) {
        raiseBadarg();
      }

      entries = Type.mapEntries(map);
    } else if (Type.isList(path)) {
      if (!isIteratorMode || !Type.isProperList(path)) {
        raiseBadarg();
      }

      const keys = Type.listToArray(path);

      if (!keys.every((key) => Type.mapHas(map, key))) {
        raiseBadarg();
      }

      entries = keys.map((key) => [key, Type.mapGet(map, key)]);
    } else {
      raiseBadarg();
    }

    if (isIteratorMode) {
      return entries.reduceRight(
        (next, [key, value]) => Type.tuple([key, value, next]),
        Type.atom("none"),
      );
    }

    if (entries.length === 0) {
      return acc;
    }

    const items = entries
      .map(([key, value]) => Type.tuple([key, value]))
      .concat(Type.listToArray(acc));

    return Type.isImproperList(acc)
      ? Type.improperList(items)
      : Type.list(items);
  },
  // End map_next/3
  // Deps: []

  // The BEAM's number with one scheduler: the scheduler and the auxiliary thread. The functions of
  // :erlang that ask for it wait for a message from each of them but the auxiliary thread.
  // Start no_aux_work_threads/0
  "no_aux_work_threads/0": () => {
    return Type.integer(2);
  },
  // End no_aux_work_threads/0
  // Deps: []

  // Start open_port/2
  // The client can't run a program or load a driver, so valid arguments answer as for a missing one.
  "open_port/2": (name, opts) => {
    const badarg = Type.atom("badarg");
    const badopt = Type.atom("badopt");

    const isAtomNamed = (term, names) =>
      Type.isAtom(term) && names.includes(Type.atomToString(term));

    // Fits in a machine word of the BEAM without boxing.
    const isSmallInteger = (term) =>
      Type.isInteger(term) && term >= -(2 ** 59) && term < 2 ** 59;

    // A native name is a binary, an atom, or a deep list of code points, without null characters.
    const isNativeName = (term) => {
      if (Type.isBinary(term)) {
        return !Bitstring.toBytes(term).includes(0);
      }

      if (Type.isAtom(term)) {
        return !Type.atomToString(term).includes("\0");
      }

      if (!Type.isList(term)) {
        return false;
      }

      // The walk doesn't recurse, as a name can nest deeper than the JS stack allows.
      const pending = [term];

      while (pending.length > 0) {
        const item = pending.pop();

        if (Type.isProperList(item)) {
          for (const nestedItem of Type.listToArray(item)) {
            pending.push(nestedItem);
          }
        } else if (
          !Type.isInteger(item) ||
          item === 0 ||
          !Bitstring.isUnicodeScalarValue(item)
        ) {
          return false;
        }
      }

      return true;
    };

    const isEnvEntry = (term) => {
      if (!Type.isTuple(term) || Type.tupleSize(term) !== 2) {
        return false;
      }

      const [envName, envValue] = Type.tupleToArray(term);

      return (
        !ERTS.osEnv.checkChars(envName, true).error &&
        (Type.isFalse(envValue) ||
          !ERTS.osEnv.checkChars(envValue, false).error)
      );
    };

    const isBusyLimits = (term) =>
      isAtomNamed(term, ["disabled"]) ||
      (Type.isTuple(term) &&
        Type.tupleSize(term) === 2 &&
        Type.tupleToArray(term).every(
          (limit) =>
            Type.isInteger(limit) && limit >= 1 && limit <= 2n ** 64n - 2n,
        ));

    const isProperListOf = (term, isValidItem) =>
      Type.isProperList(term) && Type.listToArray(term).every(isValidItem);

    let dir = Type.list();
    let hasArgv = false;
    let hasExitStatus = false;
    let hasLine = false;
    let hasPacket = false;
    let redirectsStderr = false;
    let usesStdio = true;

    const applyFlag = (flag) => {
      switch (flag) {
        case "exit_status":
          hasExitStatus = true;
          return true;

        case "line":
          hasLine = true;
          return true;

        case "nouse_stdio":
          usesStdio = false;
          return true;

        case "stderr_to_stdout":
          redirectsStderr = true;
          return true;

        case "stream":
          hasPacket = false;
          return true;

        case "use_stdio":
          usesStdio = true;
          return true;

        default:
          return [
            "binary",
            "eof",
            "hide",
            "in",
            "out",
            "overlapped_io",
          ].includes(flag);
      }
    };

    const applySetting = (key, value) => {
      switch (key) {
        case "arg0":
          hasArgv = true;
          return isNativeName(value);

        case "args":
          hasArgv = true;
          return isProperListOf(value, isNativeName);

        case "busy_limits_msgq":
        case "busy_limits_port":
          return isBusyLimits(value);

        // Only the last directory counts, so it's checked after all the options.
        case "cd":
          dir = value;
          return true;

        case "env":
          return isProperListOf(value, isEnvEntry);

        case "line":
          hasLine = true;
          return isSmallInteger(value) && value > 0;

        case "packet":
          hasPacket = true;
          // The BEAM reads only the low 32 bits of the size.
          return (
            isSmallInteger(value) &&
            [1n, 2n, 4n].includes(BigInt.asIntN(32, BigInt(value)))
          );

        case "parallelism":
          return Type.isBoolean(value);

        default:
          return false;
      }
    };

    // Returns false when the option is invalid.
    const applyOpt = (opt) => {
      if (Type.isAtom(opt)) {
        return applyFlag(Type.atomToString(opt));
      }

      if (!Type.isTuple(opt) || Type.tupleSize(opt) !== 2) {
        return false;
      }

      const [key, value] = Type.tupleToArray(opt);

      return Type.isAtom(key) && applySetting(Type.atomToString(key), value);
    };

    if (
      !isProperListOf(opts, applyOpt) ||
      (hasLine && hasPacket) ||
      (redirectsStderr && !usesStdio)
    ) {
      return badopt;
    }

    if (!Type.isTuple(name)) {
      return badarg;
    }

    const [kind, ...kindArgs] = Type.tupleToArray(name);

    const isFd =
      kindArgs.length === 2 &&
      isAtomNamed(kind, ["fd"]) &&
      kindArgs.every(isSmallInteger);

    const isSpawn =
      kindArgs.length === 1 &&
      isAtomNamed(kind, ["spawn", "spawn_driver", "spawn_executable"]) &&
      !Type.isEmptyList(kindArgs[0]) &&
      isNativeName(kindArgs[0]);

    if (
      (!isFd && !isSpawn) ||
      (hasArgv && !isAtomNamed(kind, ["spawn_executable"])) ||
      !isNativeName(dir) ||
      (isFd && hasExitStatus)
    ) {
      return badarg;
    }

    // The BEAM's answer for file descriptors it can't use
    if (isFd) {
      return Type.atom("einval");
    }

    return isAtomNamed(kind, ["spawn_driver"]) ? badarg : Type.atom("enoent");
  },
  // End open_port/2
  // Deps: []

  // Start perf_counter_unit/0
  "perf_counter_unit/0": () => {
    return Type.integer(1_000_000_000n);
  },
  // End perf_counter_unit/0
  // Deps: []

  // The client never has an open port, so the functions below that take one answer as for a closed port.
  // Start port_call/3
  "port_call/3": (_port, _operation, _data) => {
    return Type.atom("badarg");
  },
  // End port_call/3
  // Deps: []

  // Start port_close/1
  "port_close/1": (_port) => {
    return Type.atom("badarg");
  },
  // End port_close/1
  // Deps: []

  // Start port_command/3
  "port_command/3": (_port, _data, opts) => {
    const areOptsValid =
      Type.isProperList(opts) &&
      Type.listToArray(opts).every(
        (opt) =>
          Type.isAtom(opt) &&
          ["force", "nosuspend"].includes(Type.atomToString(opt)),
      );

    return Type.atom(areOptsValid ? "badarg" : "badopt");
  },
  // End port_command/3
  // Deps: []

  // Start port_connect/2
  "port_connect/2": (_port, _pid) => {
    return Type.atom("badarg");
  },
  // End port_connect/2
  // Deps: []

  // Start port_control/3
  "port_control/3": (_port, _operation, _data) => {
    return Type.atom("badarg");
  },
  // End port_control/3
  // Deps: []

  // Start port_info/1
  "port_info/1": (port) => {
    const isLocalPort =
      Type.isPort(port) && ERTS.nodeTable.isLocal(port.node, port.segments[1]);

    return Type.atom(isLocalPort || Type.isAtom(port) ? "undefined" : "badarg");
  },
  // End port_info/1
  // Deps: []

  // Start port_info/2
  "port_info/2": (port, _item) => {
    const isLocalPort =
      Type.isPort(port) && ERTS.nodeTable.isLocal(port.node, port.segments[1]);

    return Type.atom(
      isLocalPort || Type.isAtom(port) ? "undefined" : "badtype",
    );
  },
  // End port_info/2
  // Deps: []

  // Sets the flag of a process of the acting slot at once and returns the old value. For a process of another
  // slot it returns a reference, and that slot sends the caller {ref, result}, as the BEAM does for any process
  // other than the caller. :erlang.process_flag/3 takes both.
  // Start process_flag/3
  "process_flag/3": (pid, flag, value) => {
    const scheduler = Interpreter.scheduler();

    if (!Type.isPid(pid)) {
      return Type.atom("badtype");
    }

    const slot = scheduler.remoteSlotOf(pid);

    if (slot === null) {
      return scheduler.setProcessFlag(pid, flag, value);
    }

    // A slot that can't have a process has nobody to answer, so the process counts as ended.
    if (!ERTS.threads.canHaveProcess(slot)) {
      return Type.atom("badtype");
    }

    const ref = ERTS.uniqueReference();
    scheduler.request(slot, "processFlag", ref, [pid, flag, value]);

    return ref;
  },
  // End process_flag/3
  // Deps: []

  // The binary has to be a BEAM file of the given module. The code compiled from it isn't defined before
  // erlang:finish_loading/1 is given the returned reference.
  // Start prepare_loading/2
  "prepare_loading/2": (module, binary) => {
    if (!Type.isAtom(module) || !Type.isBinary(binary)) {
      Interpreter.raiseBifError("badarg", "erts_internal", "prepare_loading", [
        module,
        binary,
      ]);
    }

    const name = Type.atomToString(module);
    const chunks = Erlang_Erts_Internal["_beam_chunks/1"](binary);

    if (
      chunks === null ||
      !Erlang_Erts_Internal["_has_valid_beam_tables/1"](chunks) ||
      Erlang_Erts_Internal["_beam_module_name/1"](chunks) !== name
    ) {
      return Type.tuple([Type.atom("error"), Type.atom("badfile")]);
    }

    return ERTS.codeLoader.prepare(name, binary);
  },
  // End prepare_loading/2
  // Deps: [:erts_internal._beam_chunks/1, :erts_internal._beam_module_name/1, :erts_internal._has_valid_beam_tables/1]

  // The index is one in the BEAM's process table, whose size is the process limit. All the PIDs come
  // with the first index, so a process that lives during the whole iteration is always given. One that
  // ends later can be given too, as on the BEAM.
  // Start processes_next/1
  "processes_next/1": (index) => {
    const PROCESS_LIMIT = 1_048_576;

    if (!Type.isInteger(index) || index < 0 || index > PROCESS_LIMIT) {
      Interpreter.raiseBifError("badarg", "erts_internal", "processes_next", [
        index,
      ]);
    }

    if (index === PROCESS_LIMIT) {
      return Type.atom("none");
    }

    return Type.tuple([
      Type.integer(PROCESS_LIMIT),
      index === 0 ? Erlang["processes/0"]() : Type.list(),
    ]);
  },
  // End processes_next/1
  // Deps: [:erlang.processes/0]

  // On the BEAM only the code purger's process can call it. The client has no such process (see
  // erts_code_purger.mjs), so no caller can.
  // Start purge_module/2
  "purge_module/2": (module, operation) => {
    Interpreter.raiseBifError("notsup", "erts_internal", "purge_module", [
      module,
      operation,
    ]);
  },
  // End purge_module/2
  // Deps: []

  // The answer to a request is a message to the caller. For a process of another slot, it comes once that slot
  // has told the result, except as said below. The JS engine collects garbage on its own, so a garbage_collect request only gets
  // its answer. A check_process_code request needs the code table's script only when a module has old code,
  // which it can't have without that script.
  // Start request_system_task/3
  "request_system_task/3": (pid, priority, request) => {
    const raiseBadarg = () =>
      Interpreter.raiseBifError(
        "badarg",
        "erts_internal",
        "request_system_task",
        [pid, priority, request],
      );

    // A PID of the client's node from another creation is fine, its process has ended.
    if (
      !Type.isPid(pid) ||
      pid.node !== ERTS.nodeTable.CLIENT_NODE ||
      !Type.isAtom(priority) ||
      !["high", "inherit", "low", "max", "normal"].includes(
        Type.atomToString(priority),
      ) ||
      !Type.isTuple(request)
    ) {
      raiseBadarg();
    }

    const [name, id, mode] = Type.tupleToArray(request);
    const nameText =
      name !== undefined && Type.isAtom(name) ? Type.atomToString(name) : null;

    // Valid on the BEAM, but not ported.
    if (["copy_literals", "system_task_test"].includes(nameText)) {
      Interpreter.raiseNotYetPortedError(
        "erts_internal",
        "request_system_task",
        3,
        `the ${nameText} request`,
      );
    }

    const isCodeCheck = nameText === "check_process_code";

    // The BEAM takes a fourth element, which only other requests use. The third one is the module for
    // check_process_code.
    if (
      !(isCodeCheck || nameText === "garbage_collect") ||
      ![3, 4].includes(Type.tupleSize(request)) ||
      !Type.isAtom(mode) ||
      !(isCodeCheck || ["major", "minor"].includes(Type.atomToString(mode)))
    ) {
      raiseBadarg();
    }

    const scheduler = Interpreter.scheduler();
    const slot = scheduler.remoteSlotOf(pid);

    // A slot that can't have a process has nobody to answer, so the process counts as ended.
    const isRemote = slot !== null && ERTS.threads.canHaveProcess(slot);

    // Code that can't wait gets the answer to a garbage_collect request at once, as is_process_alive/1 gives it
    // there, so that the receive of :erlang.garbage_collect/2 finds it. What old code a process of another
    // thread runs isn't known here, so that one is asked for in any code. A caller that waits raises in its
    // receive then, and the message still comes later, as with the async option, which nothing in the request
    // tells from a wait.
    if (isRemote && (isCodeCheck || scheduler.canWait())) {
      scheduler.askForMessage(
        slot,
        isCodeCheck ? "checkProcessCode" : "isAlive",
        isCodeCheck ? [pid, mode] : [pid],
        name,
        id,
      );

      return Type.atom("ok");
    }

    let result;

    if (isCodeCheck) {
      result =
        ERTS.codeTable?.isInOldCode(
          scheduler.lookup(pid),
          Type.atomToString(mode),
        ) ?? false;
    } else {
      result = isRemote
        ? scheduler.isKnownAlive(pid)
        : scheduler.lookup(pid) !== null;
    }

    scheduler.send(
      scheduler.current().pid,
      Type.tuple([name, id, Type.boolean(result)]),
    );

    return Type.atom("ok");
  },
  // End request_system_task/3
  // Deps: []

  // The answer is a message to the caller. It's sent before the function returns, and before the new
  // process runs, so it comes ahead of the process's EXIT and DOWN messages.
  // Start spawn_request/4
  "spawn_request/4": (module, fun, args, options) => {
    // First, so that a build without the scheduler raises for bad arguments too.
    const scheduler = Interpreter.scheduler();

    if (!Type.isAtom(module) || !Type.isAtom(fun) || !Type.isProperList(args)) {
      return Type.atom("badarg");
    }

    const spawnOptions = Erlang["_spawn_options/2"](options, true);

    if (spawnOptions === null) {
      return Type.atom("badopt");
    }

    const {isValid, reply, replyTag} = spawnOptions;
    const ref = ERTS.uniqueReference();

    const result = isValid
      ? Erlang["_start_with_options/5"](module, fun, args, spawnOptions, ref)
      : Type.atom("badopt");

    if (
      reply === "yes" ||
      reply === (isValid ? "success_only" : "error_only")
    ) {
      scheduler.send(
        scheduler.current().pid,
        Type.tuple([
          replyTag,
          ref,
          Type.atom(isValid ? "ok" : "error"),
          result,
        ]),
      );
    }

    return ref;
  },
  // End spawn_request/4
  // Deps: [:erlang._spawn_options/2, :erlang._start_with_options/5]

  // For a process of the acting slot, it never returns a reference to wait for the answer with, unlike on the
  // BEAM: the target doesn't run while the caller does, so the suspend takes effect at once. For a process of
  // another slot it does, unless the caller doesn't have to wait.
  // Start suspend_process/2
  "suspend_process/2": (pid, options) => {
    const badarg = Type.atom("badarg");

    if (
      !Type.isPid(pid) ||
      !ERTS.nodeTable.isLocal(pid.node, pid.segments[2]) ||
      Interpreter.isStrictlyEqual(pid, Erlang["self/0"]())
    ) {
      return badarg;
    }

    if (!Type.isProperList(options)) {
      return Type.atom("badopt");
    }

    let isAsync = false;
    let isUnlessSuspending = false;
    let replyTag = null;

    for (const option of Type.listItems(options)) {
      const isTagged = Type.isTuple(option) && Type.tupleSize(option) === 2;
      const name = isTagged ? Type.tupleGet(option, 0) : option;
      const nameText = Type.isAtom(name) ? Type.atomToString(name) : null;

      if (nameText === "asynchronous") {
        isAsync = true;

        if (isTagged) {
          replyTag = Type.tupleGet(option, 1);
        }
      } else if (nameText === "unless_suspending" && !isTagged) {
        isUnlessSuspending = true;
      } else {
        return Type.atom("badopt");
      }
    }

    const scheduler = Interpreter.scheduler();
    const slot = scheduler.remoteSlotOf(pid);

    // A slot that can't have a process has nobody to answer, so the process counts as ended.
    if (slot !== null && ERTS.threads.canHaveProcess(slot)) {
      return scheduler.suspendRemote(slot, pid, {
        isAsync,
        isUnlessSuspending,
        replyTag,
      });
    }

    const process = scheduler.current();
    const target = scheduler.lookup(pid);

    if (target === null && !isAsync) {
      return badarg;
    }

    const isSuspend =
      target !== null &&
      !(isUnlessSuspending && scheduler.isSuspending(process, target));

    if (isSuspend) {
      scheduler.suspend(process, target);
    }

    if (replyTag !== null) {
      const reply = target === null ? badarg : Type.atom("suspended");

      scheduler.send(process.pid, Type.tuple([replyTag, reply]));
    }

    // An asynchronous call gives true for a process that has ended too.
    return Type.boolean(isSuspend || target === null);
  },
  // End suspend_process/2
  // Deps: [:erlang.self/0]

  // Start term_type/1
  "term_type/1": (term) => {
    const isLocal = (creation) => ERTS.nodeTable.isLocal(term.node, creation);

    const name = () => {
      switch (Type.typeOf(term)) {
        // The BEAM gives fun for &my_fun/1, but compiled Elixir code builds the same capture for it
        // as for &MyModule.my_fun/1 inside MyModule, so the client gives export for both.
        case "anonymous_function":
          return term.capturedModule === null ? "fun" : "export";

        case "atom":
          return "atom";

        // The BEAM keeps the bytes of a longer bitstring outside the process heap. It also does so,
        // unlike here, for a shorter one whose construction starts with a whole binary that isn't a
        // literal, like a <> "c", or that comes from a binary comprehension.
        case "bitstring":
          return Bitstring.calculateBitCount(term) <= 512
            ? "heap_binary"
            : "sub_binary";

        case "float":
          return "hfloat";

        // The BEAM keeps an integer of up to 60 bits, sign included, in the word that holds it. One
        // that is a JS number has up to 54 bits.
        case "integer":
          return typeof term === "number" || BigInt.asIntN(60, term) === term
            ? "fixnum"
            : "bignum";

        case "list":
          return Type.isEmptyList(term) ? "nil" : "list";

        case "map":
          return Type.mapSize(term) <= 32 ? "flatmap" : "hashmap";

        case "pid":
          return isLocal(term.segments[2]) ? "pid" : "external_pid";

        case "port":
          return isLocal(term.segments[1]) ? "port" : "external_port";

        case "reference":
          return isLocal(term.creation) ? "reference" : "external_reference";

        case "tuple":
          return "tuple";

        // The BEAM itself crashes for a native record, so there's no answer to match.
        default:
          throw new HologramInterpreterError(
            ":erts_internal.term_type/1 doesn't support native records",
          );
      }
    };

    return Type.atom(name());
  },
  // End term_type/1
  // Deps: []

  // Start time_unit/0
  "time_unit/0": () => {
    return Type.integer(1_000_000_000n);
  },
  // End time_unit/0
  // Deps: []
};

export default Erlang_Erts_Internal;
