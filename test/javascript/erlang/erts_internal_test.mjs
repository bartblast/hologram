"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  assertBoxedTrue,
  clauseFunFixture,
  contextFixture,
  defineRuntimeGlobals,
  drainMailbox,
  loadVersion,
  nativeRecordFixture,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import CodeLoader from "../../../assets/js/erts/code_loader.mjs";
import CodeTable from "../../../assets/js/erts/code_table.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Atomics from "../../../assets/js/erlang/atomics.mjs";
import Erlang_Erts_Internal from "../../../assets/js/erlang/erts_internal.mjs";
import Erlang_Maps from "../../../assets/js/erlang/maps.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import StandardDevices from "../../../assets/js/erts/standard_devices.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/erts_internal_test.exs
// Always update both together.

describe("Erlang_Erts_Internal", () => {
  const closedPort = Type.port(ERTS.nodeTable.CLIENT_NODE, [
    99999,
    ERTS.nodeTable.clientCreation,
  ]);
  const nonPort = Type.integer(1);
  const remotePort = Type.port("a@host", [5, 7]);
  const unknownName = Type.atom("nosuch_hologram");

  // The numbers as big-endian 32-bit integers.
  const ints = (...values) =>
    values.flatMap((value) => [
      (value >>> 24) & 255,
      (value >>> 16) & 255,
      (value >>> 8) & 255,
      value & 255,
    ]);

  // A small BEAM file made of the given chunks, as [name, bytes] pairs.
  const beamFile = (chunks) => {
    const body = chunks.flatMap(([name, bytes]) => [
      ...Buffer.from(name),
      ...ints(bytes.length),
      ...bytes,
      ...new Array((4 - (bytes.length % 4)) % 4).fill(0),
    ]);

    return Bitstring.fromBytes([
      ...Buffer.from("FOR1"),
      ...ints(body.length + 4),
      ...Buffer.from("BEAM"),
      ...body,
    ]);
  };

  const beamTables = {
    AtU8: [...ints(2), 1, 109, 1, 102],
    Code: [...ints(16, 0, 0, 2, 1), 3],
    ImpT: ints(1, 1, 2, 0),
    ExpT: ints(1, 2, 0, 1),
    FunT: ints(1, 2, 0, 1, 0, 0, 7),
    LitT: [...ints(0, 1, 2), 131, 106],
    Line: [...ints(0, 0, 0, 1, 1), 18, 81, 0, 1, 120],
    Type: [...ints(3, 1), 15, 255],
  };

  // The small BEAM file with some of its chunks replaced, or left out when null is given.
  const beamFileWith = (tables) =>
    beamFile(
      Object.entries({...beamTables, ...tables}).filter(
        ([_name, bytes]) => bytes !== null,
      ),
    );

  describe("atomics_new/2", () => {
    const atomicsNew = Erlang_Erts_Internal["atomics_new/2"];
    const info = Erlang_Atomics["info/1"];

    const maxOf = (ref) => Erlang_Maps["get/2"](Type.atom("max"), info(ref));

    const signedMax = Type.integer(2n ** 63n - 1n);
    const unsignedMax = Type.integer(2n ** 64n - 1n);

    it("returns a new reference on each call", () => {
      const ref1 = atomicsNew(Type.integer(1), Type.integer(1));
      const ref2 = atomicsNew(Type.integer(1), Type.integer(1));

      assert.isTrue(Type.isReference(ref1));
      assert.isTrue(Type.isReference(ref2));
      assert.notDeepEqual(ref1, ref2);
    });

    it("makes a signed array if the lowest bit of the options is set", () => {
      for (const opts of [1, 7]) {
        const ref = atomicsNew(Type.integer(1), Type.integer(opts));
        assert.deepStrictEqual(maxOf(ref), signedMax);
      }
    });

    it("makes an unsigned array if the lowest bit of the options isn't set", () => {
      for (const opts of [0, 2, 2n ** 64n - 2n]) {
        const ref = atomicsNew(Type.integer(1), Type.integer(opts));
        assert.deepStrictEqual(maxOf(ref), unsignedMax);
      }
    });

    it("raises ArgumentError if an argument is not valid", () => {
      for (const [size, opts] of [
        [Type.integer(0), Type.integer(1)],
        [Type.integer(-1), Type.integer(1)],
        [Type.integer(-(2n ** 70n)), Type.integer(1)],
        [Type.float(1.0), Type.integer(1)],
        [Type.atom("abc"), Type.integer(2n ** 64n)],
        [Type.integer(1), Type.integer(-1)],
        [Type.integer(1), Type.atom("abc")],
        [Type.integer(2n ** 61n), Type.atom("abc")],
      ]) {
        assertBoxedError(
          () => atomicsNew(size, opts),
          "ArgumentError",
          "argument error",
        );
      }
    });

    it("raises SystemLimitError if an argument is too big", () => {
      for (const [size, opts] of [
        [Type.integer(2n ** 61n), Type.integer(1)],
        [Type.integer(2n ** 64n), Type.integer(1)],
        [Type.integer(2n ** 64n), Type.atom("abc")],
        [Type.integer(1), Type.integer(2n ** 64n)],
      ]) {
        assertBoxedError(
          () => atomicsNew(size, opts),
          "SystemLimitError",
          "a system limit has been reached",
        );
      }
    });

    // Client-only: the BEAM aborts when it can't allocate the array.
    it("raises SystemLimitError if the browser can't allocate the array", () => {
      assertBoxedError(
        () => atomicsNew(Type.integer(2n ** 61n - 1n), Type.integer(1)),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("error frame carries args and error_info", () => {
      const args = [Type.integer(0), Type.integer(1)];
      let caught;

      try {
        atomicsNew(...args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erts_internal",
          function: "atomics_new",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    });
  });

  describe("beamfile_chunk/2", () => {
    const beamfileChunk = Erlang_Erts_Internal["beamfile_chunk/2"];
    const undefinedAtom = Type.atom("undefined");

    const file = beamFile([
      ["Abcd", [1, 2, 3, 4, 5]],
      ["Efgh", []],
      ["Ijkl", [6]],
    ]);

    const bytesOf = (bitstring) => [...Bitstring.toBytes(bitstring)];

    it("chunk of the file", () => {
      assert.deepStrictEqual(
        bytesOf(beamfileChunk(file, Type.charlist("Abcd"))),
        [1, 2, 3, 4, 5],
      );
    });

    it("last chunk of the file", () => {
      assert.deepStrictEqual(
        bytesOf(beamfileChunk(file, Type.charlist("Ijkl"))),
        [6],
      );
    });

    it("the last one of the chunks with the same name", () => {
      const twice = beamFile([
        ["Abcd", [1]],
        ["Abcd", [2]],
      ]);

      assert.deepStrictEqual(
        bytesOf(beamfileChunk(twice, Type.charlist("Abcd"))),
        [2],
      );
    });

    it("missing chunk", () => {
      assert.deepStrictEqual(
        beamfileChunk(file, Type.charlist("Nope")),
        undefinedAtom,
      );
    });

    it("empty chunk", () => {
      assert.deepStrictEqual(
        beamfileChunk(file, Type.charlist("Efgh")),
        undefinedAtom,
      );
    });

    it("ignores bytes after the end of the file", () => {
      const longer = Bitstring.fromBytes([...bytesOf(file), 1, 2, 3]);

      assert.deepStrictEqual(
        bytesOf(beamfileChunk(longer, Type.charlist("Ijkl"))),
        [6],
      );
    });

    it("file whose bytes aren't aligned", () => {
      const bits = Bitstring.fromSegments([
        Type.bitstringSegment(Type.integer(1), {
          type: "integer",
          size: Type.integer(1),
        }),
        Type.bitstringSegment(file, {type: "binary"}),
      ]);

      const unaligned = Bitstring.takeChunk(
        bits,
        1,
        Bitstring.calculateBitCount(file),
      );

      assert.deepStrictEqual(
        bytesOf(beamfileChunk(unaligned, Type.charlist("Abcd"))),
        [1, 2, 3, 4, 5],
      );
    });

    it("file cut at any point", () => {
      const bytes = bytesOf(file);

      for (let size = 0; size < bytes.length; ++size) {
        assert.deepStrictEqual(
          beamfileChunk(
            Bitstring.fromBytes(bytes.slice(0, size)),
            Type.charlist("Abcd"),
          ),
          undefinedAtom,
        );
      }
    });

    it("chunk without its padding", () => {
      const bytes = bytesOf(file).slice(0, -3);
      bytes[7] -= 3;

      assert.deepStrictEqual(
        beamfileChunk(Bitstring.fromBytes(bytes), Type.charlist("Abcd")),
        undefinedAtom,
      );
    });

    it("chunk header cut by the end of the file", () => {
      const bytes = [...bytesOf(file), 0, 0, 0, 0];
      bytes[7] += 4;

      assert.deepStrictEqual(
        beamfileChunk(Bitstring.fromBytes(bytes), Type.charlist("Abcd")),
        undefinedAtom,
      );
    });

    it("chunk with a negative size", () => {
      const bytes = bytesOf(file);
      bytes[16] = 255;

      assert.deepStrictEqual(
        beamfileChunk(Bitstring.fromBytes(bytes), Type.charlist("Abcd")),
        undefinedAtom,
      );
    });

    it("file of another kind", () => {
      for (const index of [0, 8]) {
        const bytes = bytesOf(file);
        bytes[index] = 88;

        assert.deepStrictEqual(
          beamfileChunk(Bitstring.fromBytes(bytes), Type.charlist("Abcd")),
          undefinedAtom,
        );
      }
    });

    it("raises ArgumentError if the first argument is not a binary", () => {
      for (const term of [
        Type.atom("abc"),
        Type.bitstring([1, 0, 1]),
        Type.list([file]),
      ]) {
        assertBoxedError(
          () => beamfileChunk(term, Type.charlist("Abcd")),
          "ArgumentError",
          "argument error",
        );
      }
    });

    it("raises ArgumentError if the chunk name is not a list of four bytes", () => {
      for (const name of [
        Type.atom("Abcd"),
        Type.bitstring("Abcd"),
        Type.charlist("Abc"),
        Type.charlist("Abcde"),
        Type.list([65, 98, 99, 256].map((byte) => Type.integer(byte))),
        Type.list([65, 98, 99, -1].map((byte) => Type.integer(byte))),
        Type.improperList([65, 98, 99, 100].map((byte) => Type.integer(byte))),
      ]) {
        assertBoxedError(
          () => beamfileChunk(file, name),
          "ArgumentError",
          "argument error",
        );
      }
    });
  });

  describe("beamfile_module_md5/1", () => {
    const beamfileModuleMd5 = Erlang_Erts_Internal["beamfile_module_md5/1"];

    const md5Hex = (tables) =>
      Buffer.from(
        Bitstring.toBytes(beamfileModuleMd5(beamFileWith(tables))),
      ).toString("hex");

    const assertBad = (tables) =>
      assert.deepStrictEqual(
        beamfileModuleMd5(beamFileWith(tables)),
        Type.atom("undefined"),
      );

    it("file with all the tables", () => {
      assert.equal(md5Hex({}), "a1da64bb3d53c743e8bd3521b3d30698");
    });

    it("file with only the required tables", () => {
      assert.equal(
        md5Hex({FunT: null, LitT: null, Line: null, Type: null}),
        "f28c2538c69269e3b7b5bf70789ff96f",
      );
    });

    it("file with the optional tables that count", () => {
      assert.equal(
        md5Hex({StrT: [1, 2, 3], Meta: [131, 106]}),
        "aff6f4d18006030627b625b58d58a509",
      );
    });

    it("the order of the tables doesn't matter", () => {
      const reversed = beamFile(Object.entries(beamTables).reverse());

      assert.deepStrictEqual(
        beamfileModuleMd5(reversed),
        beamfileModuleMd5(beamFileWith({})),
      );
    });

    it("ignores the hashes of the funs", () => {
      assert.equal(md5Hex({FunT: ints(1, 2, 0, 1, 0, 0, 8)}), md5Hex({}));
    });

    it("ignores the lines, the types and other chunks", () => {
      assert.equal(
        md5Hex({Line: null, Type: null, Attr: [1], CInf: [2], Docs: [3]}),
        md5Hex({}),
      );
    });

    // Client-only: a binary can't change on the BEAM.
    it("doesn't change the given binary", () => {
      const file = beamFileWith({});
      const bytes = [...Bitstring.toBytes(file)];
      beamfileModuleMd5(file);

      assert.deepStrictEqual([...Bitstring.toBytes(file)], bytes);
    });

    it("atom lengths in the compact format", () => {
      assert.equal(
        md5Hex({
          AtU8: [...ints(-2), 41, 44, ...new Array(300).fill(120), 16, 109],
        }),
        "454b4c59d57764ecddbae7ad659e4d95",
      );

      // The same length in its own two bytes
      assert.equal(
        md5Hex({
          AtU8: [...ints(-2), 25, 1, 44, ...new Array(300).fill(120), 16, 109],
        }),
        "a72e56a030320f499e9a9a563a842ea9",
      );
    });

    it("indexes, arities and labels at their limits", () => {
      assert.equal(
        md5Hex({
          Code: [...ints(16, 0, 0, -1, 1), 3],
          ImpT: ints(2, 0, 0, 255, 2, 2, 0),
          ExpT: ints(1, 0, 255, 0),
          FunT: ints(1, 0, 0, 0x7fffffff, 0, 0, 7),
        }),
        "ce3d2d30f05e626a7acf9095bccb19f5",
      );
    });

    it("compressed literals", () => {
      assert.equal(
        md5Hex({
          LitT: [
            ...ints(10),
            120,
            156,
            99,
            96,
            96,
            96,
            100,
            96,
            96,
            96,
            106,
            206,
            2,
            0,
            1,
            135,
            0,
            241,
          ],
        }),
        "cedf0a51180580015e6b18e147f0a05f",
      );
    });

    it("line with a file index that's one too high", () => {
      const lines = [...ints(0, 0, 0, 1, 1), 34, 81, 0, 1, 120];

      assert.equal(md5Hex({Line: lines}), md5Hex({}));
    });

    it("the highest line of two bytes", () => {
      const lines = [...ints(0, 0, 0, 1, 0), 25, 127, 255];

      assert.equal(md5Hex({Line: lines}), md5Hex({}));
    });

    it("the highest line", () => {
      const lines = [
        ...ints(0, 0, 0, 1, 0),
        ...[217, 7, 255, 255, 255, 255, 255, 255, 255],
      ];

      assert.equal(md5Hex({Line: lines}), md5Hex({}));
    });

    it("first type with a bound that leaves no integers", () => {
      const withMin = [...ints(3, 1), 0x1f, 255, ...ints(0xf8000000, 0)];
      const withMax = [...ints(3, 1), 0x2f, 255, ...ints(0x07ffffff, -1)];

      assert.equal(md5Hex({Type: withMin}), md5Hex({}));
      assert.equal(md5Hex({Type: withMax}), md5Hex({}));
    });

    it("types of version 4", () => {
      assert.equal(md5Hex({Type: [...ints(4, 1), 0x1f, 255]}), md5Hex({}));
    });

    it("lines and types of a version the BEAM doesn't read", () => {
      assert.equal(md5Hex({Line: ints(1), Type: ints(2)}), md5Hex({}));
    });

    it("types with bounds and units", () => {
      const types = [
        ...ints(3, 4, 0x0fff1020),
        ...new Array(8).fill(0),
        ...[0x30, 0x28],
        ...new Array(16).fill(0),
        ...[0x40, 0x02, 7, 0, 1],
      ];

      assert.equal(md5Hex({Type: types}), md5Hex({}));
    });

    it("file without a required table", () => {
      for (const name of ["AtU8", "Code", "ImpT", "ExpT"]) {
        assertBad({[name]: null});
        assertBad({[name]: []});
      }
    });

    it("table cut before its end", () => {
      for (const name of [
        "AtU8",
        "ImpT",
        "ExpT",
        "FunT",
        "LitT",
        "Line",
        "Type",
      ]) {
        for (let size = 1; size < beamTables[name].length; ++size) {
          assertBad({[name]: beamTables[name].slice(0, size)});
        }
      }
    });

    for (const [description, name, table] of [
      [
        "code header that ends before its numbers",
        "Code",
        ints(12, 0, 0, 2, 1),
      ],
      ["code header longer than the table", "Code", ints(100, 0, 0, 2, 1)],
      ["code header with a negative size", "Code", ints(-1, 0, 0, 2, 1)],
      ["code of another version", "Code", ints(16, 1, 0, 2, 1)],
      ["no atoms", "AtU8", ints(0)],
      ["atom that isn't valid UTF-8", "AtU8", [...ints(2), 1, 255, 1, 102]],
      ["negative count of imports", "ImpT", ints(-1)],
      ["import with a module index that's too high", "ImpT", ints(1, 3, 2, 0)],
      ["import with a negative module index", "ImpT", ints(1, -1, 2, 0)],
      [
        "import with a function index that's too high",
        "ImpT",
        ints(1, 1, 3, 0),
      ],
      ["import with an arity that's too high", "ImpT", ints(1, 1, 2, 256)],
      ["import with a negative arity", "ImpT", ints(1, 1, 2, -1)],
      ["negative count of exports", "ExpT", ints(-1)],
      [
        "export with a function index that's too high",
        "ExpT",
        ints(1, 3, 0, 1),
      ],
      ["export with an arity that's too high", "ExpT", ints(1, 2, 256, 1)],
      ["export with a negative label", "ExpT", ints(1, 2, 0, -1)],
      ["negative count of funs", "FunT", ints(-1)],
      [
        "fun with a function index that's too high",
        "FunT",
        ints(1, 3, 0, 1, 0, 0, 7),
      ],
      ["fun without a label", "FunT", ints(1, 2, 0, 0, 0, 0, 7)],
      ["fun with a label that's too high", "FunT", ints(1, 2, 0, 2, 0, 0, 7)],
      ["bytes after the funs", "FunT", ints(1, 2, 0, 1, 0, 0, 7, 0)],
      ["negative count of literals", "LitT", ints(0, -1)],
      ["literal with a negative size", "LitT", [...ints(0, 1, -1), 131, 106]],
      ["empty literal", "LitT", ints(0, 1, 0)],
      [
        "literal of another version of the format",
        "LitT",
        [...ints(0, 1, 2), 130, 106],
      ],
      ["negative count of lines", "Line", ints(0, 0, 0, -1, 0)],
      ["negative count of files", "Line", ints(0, 0, 0, 0, -1)],
      ["line with a wrong tag", "Line", [...ints(0, 0, 0, 1, 0), 16]],
      ["negative line", "Line", [...ints(0, 0, 0, 1, 0), 25, 128, 0]],
      [
        "line that's too high",
        "Line",
        [...ints(0, 0, 0, 1, 0), 217, 8, 0, 0, 0, 0, 0, 0, 0],
      ],
      [
        "line of more than 8 bytes",
        "Line",
        [...ints(0, 0, 0, 1, 0), 249, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5],
      ],
      [
        "line with a file index that's too high",
        "Line",
        [...ints(0, 0, 0, 1, 1), 50, 81, 0, 1, 120],
      ],
      [
        "file name that isn't valid UTF-8",
        "Line",
        [...ints(0, 0, 0, 0, 1), 0, 1, 255],
      ],
      ["no types", "Type", ints(3, 0)],
      ["empty type", "Type", [...ints(3, 1), 0, 0]],
      ["first type that isn't any term", "Type", [...ints(3, 1), 0, 1]],
      [
        "first type with a lower bound that's too low",
        "Type",
        [...ints(3, 1), 0x1f, 255, ...ints(0xf7ffffff, -1)],
      ],
      [
        "first type with an upper bound that's too high",
        "Type",
        [...ints(3, 1), 0x2f, 255, ...ints(0x08000000, 0)],
      ],
      [
        "first type with both bounds",
        "Type",
        [...ints(3, 1), 0x3f, 255, ...ints(0, 0, 0, 0)],
      ],
      [
        "lower bound of a type without numbers",
        "Type",
        [...ints(3, 2), 15, 255, 16, 1, 0, 0, 0, 0, 0, 0, 0, 0],
      ],
      [
        "upper bound of a type without numbers",
        "Type",
        [...ints(3, 2), 15, 255, 32, 1, 0, 0, 0, 0, 0, 0, 0, 0],
      ],
      [
        "unit of a type without bitstrings",
        "Type",
        [...ints(3, 2), 15, 255, 64, 1, 0],
      ],
    ]) {
      it(`bad table: ${description}`, () => {
        assertBad({[name]: table});
      });
    }

    it("record and debug tables", () => {
      assert.equal(
        md5Hex({Recs: ints(0, 0, 0), DbgB: ints(1, 0, 0)}),
        "9c2a36596838fee604478f761fbcbcca",
      );
    });

    it("record table of another version", () => {
      assertBad({Recs: ints(1, 0, 0)});
    });

    it("first type of version 4 that isn't any term", () => {
      assertBad({Type: [...ints(4, 1), 0x0f, 255]});
    });

    it("raises ArgumentError if the argument is not a binary", () => {
      for (const term of [
        Type.atom("abc"),
        Type.bitstring([1, 0, 1]),
        Type.list([beamFileWith({})]),
      ]) {
        assertBoxedError(
          () => beamfileModuleMd5(term),
          "ArgumentError",
          "argument error",
        );
      }
    });
  });

  describe("binary_to_integer/2", () => {
    const binaryToInteger = Erlang_Erts_Internal["binary_to_integer/2"];
    const badarg = Type.atom("badarg");

    const call = (text, base) =>
      binaryToInteger(Type.bitstring(text), Type.integer(base));

    it("base 10", () => {
      assert.deepStrictEqual(call("123", 10), Type.integer(123));
    });

    it("base 2", () => {
      assert.deepStrictEqual(call("101", 2), Type.integer(5));
    });

    it("base 8", () => {
      assert.deepStrictEqual(call("17", 8), Type.integer(15));
    });

    it("base 16 lower case", () => {
      assert.deepStrictEqual(call("ff", 16), Type.integer(255));
    });

    it("base 16 upper case", () => {
      assert.deepStrictEqual(call("FF", 16), Type.integer(255));
    });

    it("base 36 mixed case", () => {
      assert.deepStrictEqual(call("zZ", 36), Type.integer(1295));
    });

    it("odd base", () => {
      assert.deepStrictEqual(call("212", 3), Type.integer(23));
    });

    it("leading plus sign", () => {
      assert.deepStrictEqual(call("+12", 10), Type.integer(12));
    });

    it("leading minus sign", () => {
      assert.deepStrictEqual(call("-12", 10), Type.integer(-12));
    });

    it("negative zero", () => {
      assert.deepStrictEqual(call("-0", 10), Type.integer(0));
    });

    it("leading zeros", () => {
      assert.deepStrictEqual(call("007", 10), Type.integer(7));
    });

    // Client-only: the BEAM returns big here, and erlang.erl parses the number in Erlang code.
    it("30-digit decimal", () => {
      assert.deepStrictEqual(
        call("123456789012345678901234567890", 10),
        Type.integer(123456789012345678901234567890n),
      );
    });

    // Client-only: the BEAM returns big here, and erlang.erl parses the number in Erlang code.
    it("big base 16 number", () => {
      assert.deepStrictEqual(
        call("f".repeat(18), 16),
        Type.integer(4722366482869645213695n),
      );
    });

    // Client-only: the BEAM returns big here, and erlang.erl parses the number in Erlang code.
    it("big base 36 number", () => {
      assert.deepStrictEqual(
        call("z".repeat(16), 36),
        Type.integer(7958661109946400884391935n),
      );
    });

    // Client-only: the BEAM returns big here, and erlang.erl parses the number in Erlang code.
    it("big negative number", () => {
      assert.deepStrictEqual(
        call("-576460752303423488", 10),
        Type.integer(-576460752303423488n),
      );
    });

    it("invalid digit for the base", () => {
      assert.deepStrictEqual(call("12a", 10), badarg);
    });

    it("empty binary", () => {
      assert.deepStrictEqual(call("", 10), badarg);
    });

    it("sign without digits", () => {
      assert.deepStrictEqual(call("+", 10), badarg);
    });

    it("space", () => {
      assert.deepStrictEqual(call(" 1", 10), badarg);
    });

    it("underscore", () => {
      assert.deepStrictEqual(call("1_0", 10), badarg);
    });

    it("0x prefix in base 16", () => {
      assert.deepStrictEqual(call("0x1", 16), badarg);
    });

    it("non-ASCII character", () => {
      assert.deepStrictEqual(call("é", 10), badarg);
    });

    it("invalid UTF-8 byte", () => {
      const binary = Bitstring.fromBytes([255]);

      assert.deepStrictEqual(binaryToInteger(binary, Type.integer(36)), badarg);
    });

    it("not a binary", () => {
      assert.deepStrictEqual(
        binaryToInteger(Type.atom("a"), Type.integer(10)),
        badarg,
      );
    });

    it("non-byte bitstring", () => {
      const bitstring = Type.bitstring([0, 0, 0, 1]);

      assert.deepStrictEqual(
        binaryToInteger(bitstring, Type.integer(10)),
        badarg,
      );
    });

    it("base 1", () => {
      assert.deepStrictEqual(call("1", 1), badarg);
    });

    it("base 37", () => {
      assert.deepStrictEqual(call("1", 37), badarg);
    });

    it("float base", () => {
      assert.deepStrictEqual(
        binaryToInteger(Type.bitstring("1"), Type.float(2.0)),
        badarg,
      );
    });

    it("value past the integer size limit", () => {
      assert.deepStrictEqual(
        call("1" + "0".repeat(1_048_560), 16),
        Type.atom("big"),
      );
    });

    it("negative value past the integer size limit", () => {
      assert.deepStrictEqual(
        call("-1" + "0".repeat(1_048_560), 16),
        Type.atom("big"),
      );
    });

    it("too many characters in base 10, with an invalid one", () => {
      assert.deepStrictEqual(
        call("-00x" + "1".repeat(1_262_611), 10),
        Type.atom("big"),
      );
    });

    it("too many characters in base 2, with an invalid one", () => {
      assert.deepStrictEqual(
        call("x" + "1".repeat(4_194_304), 2),
        Type.atom("big"),
      );
    });

    // Client-only: the BEAM returns big here, and erlang.erl parses the number in Erlang code.
    it("biggest value within the integer size limit", () => {
      const result = call("F".repeat(1_048_560), 16);

      assert.isTrue(result === (1n << 4_194_240n) - 1n);
    });

    // Client-only: the BEAM returns big here, and erlang.erl parses the number in Erlang code.
    it("biggest negative value in magnitude within the integer size limit", () => {
      const result = call("-" + "F".repeat(1_048_560), 16);

      assert.isTrue(result === 1n - (1n << 4_194_240n));
    });

    it("the most characters in base 10 that fit in a machine word, with an invalid one", () => {
      assert.deepStrictEqual(call("-00" + "1".repeat(16) + "x", 10), badarg);
    });

    it("one character more than fits in a machine word in base 10, with an invalid one", () => {
      assert.deepStrictEqual(
        call("-00" + "1".repeat(17) + "x", 10),
        Type.atom("big"),
      );
    });

    it("the most characters in base 36 that fit in a machine word, with an invalid one", () => {
      assert.deepStrictEqual(call("z".repeat(10) + "!", 36), badarg);
    });

    it("one character more than fits in a machine word in base 36, with an invalid one", () => {
      assert.deepStrictEqual(call("z".repeat(11) + "!", 36), Type.atom("big"));
    });

    it("many characters in base 37", () => {
      assert.deepStrictEqual(call("1".repeat(100), 37), badarg);
    });
  });

  describe("process code checks", () => {
    const checkOwn = Erlang_Erts_Internal["check_process_code/1"];
    const check = Erlang_Erts_Internal["check_process_code/3"];
    const myRef = Type.atom("my_ref");
    const async = (id) => Type.tuple([Type.atom("async"), id]);
    const NAME = "erts_internal_test_module";
    const module = Type.atom(NAME);
    const noOptions = Type.list();

    const self = () => Scheduler.current().pid;
    const takeMessages = () => drainMailbox(Scheduler.current());

    const answer = (id, result) =>
      Type.tuple([Type.atom("check_process_code"), id, Type.boolean(result)]);

    // The module's wait/0 waits, and its call/1 calls the given fun, but not as a tail call.
    const loadModule = () =>
      loadVersion(NAME, (interpreter) => {
        interpreter.definePausableFunction(NAME, "wait", 0, () =>
          Scheduler.pause((stack) => stack.pop()),
        );

        interpreter.definePausableFunction(NAME, "call", 1, (stack) => {
          Scheduler.state.x[0]();
          return stack.pop();
        });
      });

    const functionEntry = (name) => Interpreter.moduleProxy(NAME)[name].entry;

    // Returns the PID of a process that waits in the old code of the module.
    const spawnInOldCode = () => {
      loadModule();
      const process = Scheduler.spawn(functionEntry("wait/0"), []);
      Scheduler.run();
      CodeTable.deleteModule(NAME);

      return process.pid;
    };

    // Returns what the given function gives when old code of the module calls it.
    const callFromOldCode = (fun) => {
      let result = null;
      loadModule();

      Scheduler.spawn(functionEntry("call/1"), [
        () => {
          CodeTable.deleteModule(NAME);
          result = fun();
        },
      ]);

      Scheduler.run();

      return result;
    };

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
      CodeTable.reset();
    });

    describe("check_process_code/1", () => {
      it("tells whether the caller runs old code of the module", () => {
        assertBoxedTrue(callFromOldCode(() => checkOwn(module)));
        assertBoxedFalse(checkOwn(module));
      });

      it("module that was never loaded", () => {
        assertBoxedFalse(checkOwn(Type.atom("nosuch_hologram")));
      });

      it("raises ArgumentError if the argument is not an atom", () => {
        assertBoxedError(
          () => checkOwn(Type.integer(1)),
          "ArgumentError",
          "argument error",
        );
      });
    });

    describe("request_system_task/3 with a check_process_code request", () => {
      const inherit = Type.atom("inherit");
      const request = Erlang_Erts_Internal["request_system_task/3"];

      const codeCheck = (...rest) =>
        Type.tuple([Type.atom("check_process_code"), myRef, ...rest]);

      it("sends the caller whether the process runs old code of the module", () => {
        const pid = spawnInOldCode();
        const other = Type.atom("nosuch_hologram");

        for (const [checked, checkedModule, result] of [
          [pid, module, true],
          [pid, other, false],
          [self(), module, false],
        ]) {
          assert.deepStrictEqual(
            request(checked, inherit, codeCheck(checkedModule)),
            Type.atom("ok"),
          );

          assert.deepStrictEqual(takeMessages(), [answer(myRef, result)]);
        }
      });

      it("sends the caller false for a process that has ended", () => {
        const pid = spawnInOldCode();
        Scheduler.resume(Scheduler.lookup(pid));
        Scheduler.run();

        request(pid, inherit, codeCheck(module));

        assert.deepStrictEqual(takeMessages(), [answer(myRef, false)]);
      });

      it("takes a fourth element", () => {
        request(spawnInOldCode(), inherit, codeCheck(module, Type.integer(1)));

        assert.deepStrictEqual(takeMessages(), [answer(myRef, true)]);
      });

      it("raises ArgumentError if the request is not valid", () => {
        const one = Type.integer(1);

        for (const rest of [[], [one], [module, one, one]]) {
          assertBoxedError(
            () => request(self(), inherit, codeCheck(...rest)),
            "ArgumentError",
            "argument error",
          );
        }

        assert.deepStrictEqual(takeMessages(), []);
      });

      // Client-only: the BEAM always has a code table.
      it("sends the caller false on a page without the code table", () => {
        const codeTable = ERTS.codeTable;
        ERTS.codeTable = null;

        try {
          request(self(), inherit, codeCheck(module));
        } finally {
          ERTS.codeTable = codeTable;
        }

        assert.deepStrictEqual(takeMessages(), [answer(myRef, false)]);
      });
    });

    describe("check_process_code/3", () => {
      it("process that waits in old code", () => {
        assertBoxedTrue(check(spawnInOldCode(), module, noOptions));
      });

      it("process that doesn't run old code of the module", () => {
        const pid = spawnInOldCode();
        const other = Type.atom("nosuch_hologram");

        assertBoxedFalse(check(pid, other, noOptions));
      });

      it("caller", () => {
        const checkSelf = () => check(self(), module, noOptions);

        assertBoxedTrue(callFromOldCode(checkSelf));
        assertBoxedFalse(checkSelf());
      });

      it("process that has ended", () => {
        const pid = spawnInOldCode();
        const process = Scheduler.lookup(pid);
        Scheduler.resume(process, []);
        Scheduler.run();

        assertBoxedFalse(check(pid, module, noOptions));
      });

      it("process of the client's node from another creation", () => {
        const [id, serial, creation] = spawnInOldCode().segments;

        const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
          id,
          serial,
          creation + 1,
        ]);

        assertBoxedFalse(check(pid, module, noOptions));

        assert.deepStrictEqual(
          check(pid, module, Type.list([async(myRef)])),
          Type.atom("async"),
        );

        assert.deepStrictEqual(takeMessages(), [answer(myRef, false)]);
      });

      it("allow_gc option", () => {
        const pid = spawnInOldCode();

        for (const value of [true, false]) {
          const option = Type.tuple([
            Type.atom("allow_gc"),
            Type.boolean(value),
          ]);

          assertBoxedTrue(check(pid, module, Type.list([option])));
        }
      });

      it("async option sends the result", () => {
        const pid = spawnInOldCode();

        for (const [checked, result] of [
          [pid, true],
          [self(), false],
        ]) {
          assert.deepStrictEqual(
            check(checked, module, Type.list([async(myRef)])),
            Type.atom("async"),
          );

          assert.deepStrictEqual(takeMessages(), [answer(myRef, result)]);
        }
      });

      it("the last of several async options counts", () => {
        const options = Type.list([async(Type.integer(1)), async(myRef)]);

        check(spawnInOldCode(), module, options);

        assert.deepStrictEqual(takeMessages(), [answer(myRef, true)]);
      });

      it("raises bad_option for invalid options, also when the other arguments are invalid", () => {
        for (const options of [
          Type.atom("abc"),
          Type.list([Type.atom("async")]),
          Type.list([Type.tuple([Type.atom("allow_gc"), Type.integer(1)])]),
          Type.list([Type.tuple([Type.atom("abc"), Type.integer(1)])]),
          Type.improperList([async(myRef), Type.integer(1)]),
        ]) {
          for (const pid of [self(), Type.integer(1)]) {
            assertBoxedError(
              () => check(pid, module, options),
              "ErlangError",
              "Erlang error: :bad_option",
            );
          }
        }

        assert.deepStrictEqual(takeMessages(), []);
      });

      it("raises ArgumentError for a PID that isn't one of a local process, and a module that is not an atom", () => {
        const remotePid = Type.pid("a@host", [5, 0, 7]);

        for (const args of [
          [Type.integer(1), module, noOptions],
          [remotePid, module, noOptions],
          [remotePid, module, Type.list([async(myRef)])],
          [self(), Type.integer(1), noOptions],
          [self(), Type.integer(1), Type.list([async(myRef)])],
          [spawnInOldCode(), Type.integer(1), noOptions],
        ]) {
          assertBoxedError(
            () => check(...args),
            "ArgumentError",
            "argument error",
          );
        }

        assert.deepStrictEqual(takeMessages(), []);
      });

      it("error frame carries the request to the process", () => {
        let caught;

        try {
          check(Type.integer(1), module, Type.list([async(myRef)]));
        } catch (e) {
          caught = e;
        }

        assert.deepStrictEqual(caught.stacktrace, [
          {
            module: "erts_internal",
            function: "request_system_task",
            arityOrArgs: Type.list([
              Type.integer(1),
              Type.atom("inherit"),
              Type.tuple([Type.atom("check_process_code"), myRef, module]),
            ]),
            file: null,
            line: null,
            errorInfo: Type.map([
              [Type.atom("module"), Type.atom("erl_erts_errors")],
            ]),
          },
        ]);
      });
    });
  });

  describe("cmp_term/2", () => {
    const cmpTerm = Erlang_Erts_Internal["cmp_term/2"];

    it("equal terms", () => {
      const term = () =>
        Type.tuple([Type.integer(1), Type.list([Type.atom("a")])]);

      const result = cmpTerm(term(), term());

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("integer before a float, even a smaller one", () => {
      const result = cmpTerm(Type.integer(2), Type.float(1.0));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("float after an integer, even a bigger one", () => {
      const result = cmpTerm(Type.float(1.0), Type.integer(2));

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("floats by value", () => {
      const result = cmpTerm(Type.float(1.5), Type.float(2.5));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("-0.0 before 0.0", () => {
      const result = cmpTerm(Type.float(-0.0), Type.float(0.0));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("list items exactly", () => {
      const result = cmpTerm(
        Type.list([Type.integer(1)]),
        Type.list([Type.float(1.0)]),
      );

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("tuple items exactly", () => {
      const result = cmpTerm(
        Type.tuple([Type.float(1.0)]),
        Type.tuple([Type.integer(1)]),
      );

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("map values exactly", () => {
      const result = cmpTerm(
        Type.map([[Type.atom("a"), Type.integer(1)]]),
        Type.map([[Type.atom("a"), Type.float(1.0)]]),
      );

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("map keys exactly", () => {
      const result = cmpTerm(
        Type.map([[Type.integer(1), Type.atom("a")]]),
        Type.map([[Type.float(1.0), Type.atom("a")]]),
      );

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("number before atom", () => {
      const result = cmpTerm(Type.atom("a"), Type.integer(1));

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("atom before tuple", () => {
      const result = cmpTerm(Type.atom("a"), Type.tuple([Type.atom("a")]));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("tuple before map", () => {
      const result = cmpTerm(Type.map(), Type.tuple([Type.atom("a")]));

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("map before list", () => {
      const result = cmpTerm(Type.map(), Type.list([Type.atom("a")]));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("list before bitstring", () => {
      const result = cmpTerm(Type.charlist("a"), Type.bitstring("a"));

      assert.deepStrictEqual(result, Type.integer(-1));
    });
  });

  describe("counters arrays", () => {
    const add = Erlang_Erts_Internal["counters_add/3"];
    const get = Erlang_Erts_Internal["counters_get/2"];
    const put = Erlang_Erts_Internal["counters_put/3"];

    const ok = Type.atom("ok");

    const max = Type.integer(2n ** 63n - 1n);
    const maxUnsigned = Type.integer(2n ** 64n - 1n);
    const min = Type.integer(-(2n ** 63n));
    const minusOne = Type.integer(-1);
    const one = Type.integer(1);
    const three = Type.integer(3);
    const two = Type.integer(2);
    const zero = Type.integer(0);

    const belowMin = Type.integer(-(2n ** 63n) - 1n);
    const pastMax = Type.integer(2n ** 63n);
    const pastMaxUnsigned = Type.integer(2n ** 64n);

    let ref;

    beforeEach(() => {
      ref = Erlang_Erts_Internal["counters_new/1"](three);
    });

    // Fails unless the function raises badarg, with its own name and args in the top frame.
    const assertBadarg = (functionName, args) => {
      let caught = null;

      try {
        Erlang_Erts_Internal[`${functionName}/${args.length}`](...args);
      } catch (error) {
        caught = error;
      }

      assert.instanceOf(caught, HologramBoxedError);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, Type.atom("badarg"));

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erts_internal",
          function: functionName,
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    };

    // The other args are valid.
    const testWrongRefOrIndex = (functionName, otherArgs) => {
      it("raises ArgumentError if the first argument is not a reference of a counters array", () => {
        const wrongRefs = [
          Type.atom("abc"),
          Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [3, 2, 1]),
          Erlang_Erts_Internal["atomics_new/2"](three, one),
          ERTS.registerNativeObject({}),
        ];

        for (const wrongRef of wrongRefs) {
          assertBadarg(functionName, [wrongRef, one, ...otherArgs]);
        }
      });

      it("raises ArgumentError if the index is not valid", () => {
        const indexes = [
          zero,
          minusOne,
          Type.integer(4),
          pastMaxUnsigned,
          Type.float(1.0),
          Type.atom("abc"),
        ];

        for (const index of indexes) {
          assertBadarg(functionName, [ref, index, ...otherArgs]);
        }
      });
    };

    const testWrongValue = (functionName, values) => {
      it("raises ArgumentError and keeps the counter if the value is not valid", () => {
        put(ref, one, Type.integer(5));

        for (const value of values) {
          assertBadarg(functionName, [ref, one, value]);
        }

        assert.deepStrictEqual(get(ref, one), Type.integer(5));
      });
    };

    describe("counters_add/3", () => {
      it("adds to the counter at the index only", () => {
        assert.deepStrictEqual(add(ref, two, Type.integer(5)), ok);
        assert.deepStrictEqual(add(ref, two, Type.integer(-7)), ok);

        assert.deepStrictEqual(get(ref, one), zero);
        assert.deepStrictEqual(get(ref, two), Type.integer(-2));
        assert.deepStrictEqual(get(ref, three), zero);
      });

      it("wraps around at both ends", () => {
        put(ref, one, max);
        add(ref, one, one);
        assert.deepStrictEqual(get(ref, one), min);

        add(ref, one, minusOne);
        assert.deepStrictEqual(get(ref, one), max);
      });

      it("takes any signed or unsigned 64-bit increment", () => {
        add(ref, one, maxUnsigned);
        assert.deepStrictEqual(get(ref, one), minusOne);

        add(ref, two, min);
        assert.deepStrictEqual(get(ref, two), min);
      });

      testWrongRefOrIndex("counters_add", [one]);

      testWrongValue("counters_add", [
        belowMin,
        pastMaxUnsigned,
        Type.float(1.0),
        Type.atom("abc"),
      ]);
    });

    describe("counters_get/2", () => {
      it("returns 0 for each counter of a new array", () => {
        for (const index of [one, two, three]) {
          assert.deepStrictEqual(get(ref, index), zero);
        }
      });

      testWrongRefOrIndex("counters_get", []);
    });

    describe("counters_put/3", () => {
      it("puts the lowest and the highest value", () => {
        for (const value of [min, max]) {
          assert.deepStrictEqual(put(ref, one, value), ok);
          assert.deepStrictEqual(get(ref, one), value);
        }
      });

      it("puts the value at the index only", () => {
        put(ref, three, Type.integer(5));

        assert.deepStrictEqual(get(ref, one), zero);
        assert.deepStrictEqual(get(ref, two), zero);
        assert.deepStrictEqual(get(ref, three), Type.integer(5));
      });

      testWrongRefOrIndex("counters_put", [one]);

      testWrongValue("counters_put", [
        belowMin,
        pastMax,
        Type.float(1.0),
        Type.atom("abc"),
      ]);
    });
  });

  describe("counters_info/1", () => {
    const countersInfo = Erlang_Erts_Internal["counters_info/1"];
    const countersNew = Erlang_Erts_Internal["counters_new/1"];

    it("returns the size and the memory of the array", () => {
      for (const [size, memory] of [
        [1, 160],
        [8, 160],
        [9, 288],
      ]) {
        assert.deepStrictEqual(
          countersInfo(countersNew(Type.integer(size))),
          Type.map([
            [Type.atom("memory"), Type.integer(memory)],
            [Type.atom("size"), Type.integer(size)],
          ]),
        );
      }
    });

    it("raises ArgumentError if the argument is not a reference of a counters array", () => {
      const atomicsRef = Erlang_Erts_Internal["atomics_new/2"](
        Type.integer(3),
        Type.integer(1),
      );

      for (const ref of [
        Type.atom("abc"),
        Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [3, 2, 1]),
        atomicsRef,
        ERTS.registerNativeObject({}),
      ]) {
        assertBoxedError(
          () => countersInfo(ref),
          "ArgumentError",
          "argument error",
        );
      }
    });

    it("error frame carries args and error_info", () => {
      const args = [Type.atom("abc")];
      let caught;

      try {
        countersInfo(...args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erts_internal",
          function: "counters_info",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    });
  });

  describe("counters_new/1", () => {
    const countersNew = Erlang_Erts_Internal["counters_new/1"];

    it("returns a new reference on each call", () => {
      const ref1 = countersNew(Type.integer(1));
      const ref2 = countersNew(Type.integer(1));

      assert.isTrue(Type.isReference(ref1));
      assert.isTrue(Type.isReference(ref2));
      assert.notDeepEqual(ref1, ref2);
    });

    it("raises ArgumentError if the size is not a positive integer", () => {
      for (const size of [
        Type.integer(0),
        Type.integer(-1),
        Type.integer(-(2n ** 70n)),
        Type.float(1.0),
        Type.atom("abc"),
      ]) {
        assertBoxedError(
          () => countersNew(size),
          "ArgumentError",
          "argument error",
        );
      }
    });

    it("raises SystemLimitError if the size is too big", () => {
      for (const size of [2n ** 59n, 2n ** 64n]) {
        assertBoxedError(
          () => countersNew(Type.integer(size)),
          "SystemLimitError",
          "a system limit has been reached",
        );
      }
    });

    // Client-only: the BEAM aborts when it can't allocate the array.
    it("raises SystemLimitError if the browser can't allocate the array", () => {
      assertBoxedError(
        () => countersNew(Type.integer(2n ** 59n - 1n)),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("error frame carries args and error_info", () => {
      const args = [Type.integer(0)];
      let caught;

      try {
        countersNew(...args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erts_internal",
          function: "counters_new",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    });
  });

  describe("create_dist_channel/3", () => {
    const createDistChannel = Erlang_Erts_Internal["create_dist_channel/3"];

    it("plausible args", () => {
      const result = createDistChannel(
        Type.atom("a@host"),
        Type.pid(ERTS.nodeTable.CLIENT_NODE, [
          0,
          1,
          ERTS.nodeTable.clientCreation,
        ]),
        Type.tuple([Type.integer(0), Type.integer(1)]),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("args of wrong types", () => {
      const result = createDistChannel(
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("crasher/6", () => {
    const crasher = Erlang_Erts_Internal["crasher/6"];

    let consoleWarnStub;

    beforeEach(() => {
      consoleWarnStub = sinon.stub(console, "warn");
    });

    afterEach(() => {
      sinon.restore();
    });

    const assertCrash = (args, options, expectedText) => {
      const reason = Type.tuple([Type.atom("my_reason"), Type.integer(1)]);

      let error;

      try {
        crasher(
          Type.atom("my_node"),
          Type.alias("Aaa.Bbb"),
          Type.atom("my_fun"),
          args,
          options,
          reason,
        );
      } catch (e) {
        error = e;
      }

      assert.instanceOf(error, HologramBoxedError);
      assert.deepStrictEqual(error.kind, Type.atom("exit"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, reason);

      sinon.assert.calledOnceWithExactly(consoleWarnStub, expectedText);
    };

    it("without options", () => {
      assertCrash(
        Type.list([Type.integer(1), Type.bitstring("abc")]),
        Type.list(),
        '** Can not start Aaa.Bbb::my_fun,[1, "abc"] on :my_node **',
      );
    });

    it("with options", () => {
      assertCrash(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.atom("link"),
          Type.tuple([Type.atom("priority"), Type.atom("low")]),
        ]),
        "** Can not start Aaa.Bbb::my_fun,[1] ([:link, {:priority, :low}]) on :my_node **",
      );
    });
  });

  describe("dist_spawn_request/4", () => {
    const distSpawnRequest = Erlang_Erts_Internal["dist_spawn_request/4"];
    const badarg = Type.atom("badarg");
    const badopt = Type.atom("badopt");
    const erlang = Type.atom("erlang");
    const isAtom = Type.atom("is_atom");
    const link = Type.atom("link");
    const monitor = Type.atom("monitor");
    const myTag = Type.atom("my_tag");
    const noconnection = Type.atom("noconnection");
    const node = Type.atom("a@b");
    const spawnOpt = Type.atom("spawn_opt");
    const spawnReply = Type.atom("spawn_reply");
    const spawnRequest = Type.atom("spawn_request");
    const unknown = Type.atom("unknown");

    const args = Type.list([Type.atom("a")]);
    const improperList = Type.improperList([Type.integer(1), Type.integer(2)]);
    const mfa = Type.tuple([erlang, isAtom, args]);

    const option = (key, value) => Type.tuple([Type.atom(key), value]);
    const reply = (value) => option("reply", Type.atom(value));

    const badLink = option("link", Type.list([unknown]));

    const request = (type, ...options) =>
      distSpawnRequest(node, mfa, Type.list(options), type);

    const takeMessages = () => drainMailbox(Scheduler.current());

    const errorReply = (tag, ref, reason) =>
      Type.tuple([tag, ref, Type.atom("error"), reason]);

    const assertRequestAnswer = (options, tag, reason) => {
      const ref = distSpawnRequest(node, mfa, options, spawnRequest);

      assert.isTrue(Type.isReference(ref));
      assert.deepStrictEqual(takeMessages(), [errorReply(tag, ref, reason)]);
    };

    const assertSpawnOptAnswer = (type, options, hasMonitor) => {
      const result = request(type, ...options);
      const ref = Type.tupleGet(result, 0);

      assert.isTrue(Type.isReference(ref));

      assert.deepStrictEqual(
        result,
        Type.tuple([ref, Type.boolean(hasMonitor)]),
      );

      assert.deepStrictEqual(takeMessages(), [
        errorReply(spawnReply, ref, noconnection),
      ]);
    };

    const assertBadarg = (...callArgs) => {
      assert.deepStrictEqual(distSpawnRequest(...callArgs), badarg);
      assert.deepStrictEqual(takeMessages(), []);
    };

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("sends noconnection, and says whether there's a monitor option for spawn_opt", () => {
      for (const [options, hasMonitor] of [
        [[], false],
        [[link], false],
        [[option("link", Type.list())], false],
        [[option("link", Type.list([Type.atom("priority")]))], false],
        [[monitor], true],
        [[monitor, link], true],
        [[option("monitor", Type.list())], true],
        [[option("monitor", Type.list([option("tag", myTag)]))], true],
      ]) {
        assertSpawnOptAnswer(spawnOpt, options, hasMonitor);
        assertRequestAnswer(Type.list(options), spawnReply, noconnection);
      }
    });

    it("makes no link, monitor or alias", () => {
      const alias = option("alias", Type.atom("explicit_unalias"));
      const options = [link, option("monitor", Type.list([alias]))];

      for (const ref of [
        Type.tupleGet(request(spawnOpt, ...options), 0),
        request(spawnRequest, ...options),
      ]) {
        assert.isTrue(Type.isReference(ref));
        assert.isNull(Scheduler.lookupAlias(ref));
        assert.isNull(Scheduler.current().links);
        assert.isNull(Scheduler.current().monitors);
      }
    });

    it("doesn't notice unknown options and bad flag values", () => {
      for (const badOption of [
        unknown,
        Type.integer(1),
        Type.tuple([Type.integer(1), Type.integer(2)]),
        option("unknown", Type.integer(1)),
        option("priority", unknown),
        option("max_heap_size", Type.integer(1)),
        Type.atom("reply"),
        Type.tuple([Type.atom("reply"), Type.atom("no"), Type.integer(1)]),
        Type.tuple([Type.atom("link"), unknown, Type.integer(1)]),
        Type.tuple([Type.atom("monitor"), unknown, Type.integer(1)]),
      ]) {
        assertSpawnOptAnswer(spawnOpt, [badOption], false);
        assertSpawnOptAnswer(spawnOpt, [badOption, monitor], true);

        assertRequestAnswer(Type.list([badOption]), spawnReply, noconnection);
      }
    });

    it("gives badarg for spawn_opt and sends badopt for spawn_request for a bad list inside link or monitor", () => {
      const improperPriority = Type.improperList([
        Type.atom("priority"),
        unknown,
      ]);

      for (const badOption of [
        badLink,
        option("link", unknown),
        option("link", improperPriority),
        option("monitor", Type.list([unknown])),
        option("monitor", unknown),
        option("monitor", improperPriority),
        option("monitor", Type.list([option("alias", unknown)])),
      ]) {
        for (const options of [
          Type.list([badOption]),
          Type.list([monitor, badOption]),
          Type.list([badOption, monitor]),
        ]) {
          assertBadarg(node, mfa, options, spawnOpt);
          assertRequestAnswer(options, spawnReply, badopt);
        }
      }
    });

    it("the reply option says whether spawn_request sends the error", () => {
      for (const [value, isSent] of [
        ["yes", true],
        ["no", false],
        ["error_only", true],
        ["success_only", false],
      ]) {
        for (const [options, reason] of [
          [[reply(value)], noconnection],
          [[reply(value), badLink], badopt],
        ]) {
          const ref = request(spawnRequest, ...options);

          assert.isTrue(Type.isReference(ref), value);

          assert.deepStrictEqual(
            takeMessages(),
            isSent ? [errorReply(spawnReply, ref, reason)] : [],
            value,
          );
        }
      }
    });

    it("the reply_tag option replaces the first element of the spawn_request reply", () => {
      for (const tag of [myTag, Type.tuple([Type.integer(1), args])]) {
        const tagOption = option("reply_tag", tag);

        assertRequestAnswer(Type.list([tagOption]), tag, noconnection);
        assertRequestAnswer(Type.list([tagOption, badLink]), tag, badopt);
      }
    });

    it("the last reply and reply_tag options win for spawn_request", () => {
      assert.isTrue(
        Type.isReference(request(spawnRequest, reply("yes"), reply("no"))),
      );

      assert.deepStrictEqual(takeMessages(), []);

      assertRequestAnswer(
        Type.list([reply("no"), reply("yes")]),
        spawnReply,
        noconnection,
      );

      assertRequestAnswer(
        Type.list([
          option("reply_tag", Type.atom("a")),
          option("reply_tag", myTag),
        ]),
        myTag,
        noconnection,
      );
    });

    it("a bad reply value is a bad option for spawn_request", () => {
      for (const badReply of [reply("a"), option("reply", Type.integer(1))]) {
        assertRequestAnswer(Type.list([badReply]), spawnReply, badopt);

        const ref = request(spawnRequest, reply("no"), badReply);

        assert.isTrue(Type.isReference(ref));
        assert.deepStrictEqual(takeMessages(), []);
      }
    });

    it("spawn_request doesn't read the options behind a bad one", () => {
      for (const badOption of [badLink, reply("a")]) {
        assertRequestAnswer(
          Type.list([badOption, reply("no"), option("reply_tag", myTag)]),
          spawnReply,
          badopt,
        );

        assertRequestAnswer(
          Type.improperList([badOption, monitor]),
          spawnReply,
          badopt,
        );
      }
    });

    it("gives badarg for any reply and reply_tag option of spawn_opt", () => {
      for (const badOption of [
        reply("yes"),
        reply("no"),
        reply("a"),
        option("reply_tag", myTag),
      ]) {
        assertBadarg(node, mfa, Type.list([badOption]), spawnOpt);
      }
    });

    it("returns badarg for options that are not a proper list", () => {
      for (const type of [spawnOpt, spawnRequest]) {
        for (const options of [
          link,
          Type.improperList([link, monitor]),
          Type.improperList([link, badLink]),
          Type.improperList([unknown, monitor]),
        ]) {
          assertBadarg(node, mfa, options, type);
        }
      }

      assertBadarg(
        node,
        mfa,
        Type.improperList([reply("no"), monitor]),
        spawnRequest,
      );

      assertBadarg(node, mfa, Type.improperList([badLink, monitor]), spawnOpt);
    });

    it("returns badarg for a bad node, module, function or args, also with a bad option", () => {
      for (const [badNode, badMfa] of [
        [Type.integer(1), mfa],
        [Type.atom(ERTS.nodeTable.CLIENT_NODE), mfa],
        [node, erlang],
        [node, Type.tuple([erlang, isAtom])],
        [node, Type.tuple([erlang, isAtom, args, args])],
        [node, Type.tuple([Type.integer(1), isAtom, args])],
        [node, Type.tuple([erlang, Type.integer(1), args])],
        [node, Type.tuple([erlang, isAtom, Type.integer(1)])],
        [node, Type.tuple([erlang, isAtom, improperList])],
      ]) {
        for (const type of [spawnOpt, spawnRequest]) {
          for (const options of [Type.list(), Type.list([badLink])]) {
            assertBadarg(badNode, badMfa, options, type);
          }
        }
      }
    });

    it("any other type counts as spawn_opt", () => {
      for (const type of [unknown, Type.integer(1)]) {
        assertSpawnOptAnswer(type, [], false);
        assertSpawnOptAnswer(type, [monitor], true);
        assertBadarg(node, mfa, Type.list([badLink]), type);
        assertBadarg(node, mfa, Type.list([reply("yes")]), type);
      }
    });

    // Client-only: on the BEAM this is the name of the local node when it isn't distributed.
    it("nonode@nohost is another node", () => {
      const ref = distSpawnRequest(
        Type.atom("nonode@nohost"),
        mfa,
        Type.list(),
        spawnRequest,
      );

      assert.deepStrictEqual(takeMessages(), [
        errorReply(spawnReply, ref, noconnection),
      ]);
    });

    // Client-only: the BEAM always has a scheduler.
    it("throws when the build doesn't ship the scheduler, also for invalid arguments", () => {
      ERTS.scheduler = null;

      for (const callArgs of [
        [node, mfa, Type.list(), spawnOpt],
        [node, mfa, Type.list(), spawnRequest],
        [Type.integer(1), mfa, Type.list(), spawnOpt],
        [node, mfa, link, spawnRequest],
      ]) {
        assert.throw(
          () => distSpawnRequest(...callArgs),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("garbage_collect/1", () => {
    const garbageCollect = Erlang_Erts_Internal["garbage_collect/1"];

    it("major", () => {
      assertBoxedTrue(garbageCollect(Type.atom("major")));
    });

    it("minor", () => {
      assertBoxedTrue(garbageCollect(Type.atom("minor")));
    });

    it("raises ArgumentError if the mode is not valid", () => {
      for (const mode of [Type.atom("abc"), Type.integer(1)]) {
        assertBoxedError(
          () => garbageCollect(mode),
          "ArgumentError",
          "argument error",
        );
      }
    });

    it("error frame carries args and error_info", () => {
      const mode = Type.atom("abc");
      let caught;

      try {
        garbageCollect(mode);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erts_internal",
          function: "garbage_collect",
          arityOrArgs: Type.list([mode]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    });
  });

  describe("get_creation/0", () => {
    it("returns undefined", () => {
      const result = Erlang_Erts_Internal["get_creation/0"]();

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });
  });

  describe("group_leader/2", () => {
    const groupLeader = Erlang_Erts_Internal["group_leader/2"];

    const badarg = Type.atom("badarg");
    const leader = Type.pid("a@host", [6, 0, 7]);
    const otherCreationPid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [5, 0, 7]);
    const remotePid = Type.pid("a@host", [5, 0, 7]);

    // The number is higher than any the tests spawn.
    const neverSpawnedPid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
      99999,
      0,
      ERTS.nodeTable.clientCreation,
    ]);

    afterEach(() => {
      StandardDevices.reset();
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    const testCallerAndOtherPids = () => {
      it("sets the group leader of the caller", () => {
        assert.deepStrictEqual(
          groupLeader(leader, ERTS.INIT_PID),
          Type.boolean(true),
        );

        assert.strictEqual(ERTS.groupLeader, leader);
      });

      it("sets a group leader that has ended or is of another creation of the local node", () => {
        for (const pid of [neverSpawnedPid, otherCreationPid]) {
          assert.deepStrictEqual(
            groupLeader(pid, ERTS.INIT_PID),
            Type.boolean(true),
          );

          assert.strictEqual(ERTS.groupLeader, pid);
        }
      });

      it("does nothing for a process of another node", () => {
        assert.deepStrictEqual(
          groupLeader(leader, remotePid),
          Type.boolean(true),
        );

        assert.strictEqual(ERTS.groupLeader, StandardDevices.userPid);
      });

      // Client-only: on the BEAM these are processes that all the tests share.
      it("returns true for a standard output device", () => {
        for (const pid of [
          StandardDevices.userPid,
          StandardDevices.standardErrorPid,
        ]) {
          assert.deepStrictEqual(groupLeader(leader, pid), Type.boolean(true));
        }

        assert.strictEqual(ERTS.groupLeader, StandardDevices.userPid);
      });

      it("returns badarg for a process that has ended", () => {
        assert.deepStrictEqual(groupLeader(leader, neverSpawnedPid), badarg);
      });

      it("returns badarg if the group leader is not a PID", () => {
        for (const pid of [
          ERTS.INIT_PID,
          neverSpawnedPid,
          otherCreationPid,
          remotePid,
        ]) {
          assert.deepStrictEqual(groupLeader(nonPort, pid), badarg);
        }

        assert.strictEqual(ERTS.groupLeader, StandardDevices.userPid);
      });

      it("returns badarg if the second argument is not a PID", () => {
        for (const term of [nonPort, closedPort, unknownName]) {
          assert.deepStrictEqual(groupLeader(leader, term), badarg);
        }
      });

      it("raises ArgumentError for a PID of the local node from another creation", () => {
        assertBoxedError(
          () => groupLeader(leader, otherCreationPid),
          "ArgumentError",
          "argument error",
        );
      });
    };

    beforeEach(() => {
      StandardDevices.reset();
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    testCallerAndOtherPids();

    it("sets the group leader of another process", () => {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);

      assert.deepStrictEqual(
        groupLeader(leader, process.pid),
        Type.boolean(true),
      );

      assert.strictEqual(process.groupLeader, leader);
      assert.strictEqual(ERTS.groupLeader, StandardDevices.userPid);
    });

    // Client-only: the BEAM always has a scheduler.
    describe("without the scheduler", () => {
      beforeEach(() => {
        ERTS.scheduler = null;
      });

      testCallerAndOtherPids();
    });
  });

  describe("list_to_integer/2", () => {
    const listToInteger = Erlang_Erts_Internal["list_to_integer/2"];

    const badarg = Type.atom("badarg");
    const noInteger = Type.atom("no_integer");

    const call = (text, base) =>
      listToInteger(Type.charlist(text), Type.integer(base));

    const result = (integer, rest) => Type.tuple([Type.integer(integer), rest]);

    it("whole string", () => {
      assert.deepStrictEqual(call("123", 10), result(123, Type.list()));
    });

    it("rest after the digits", () => {
      assert.deepStrictEqual(call("12a", 10), result(12, Type.charlist("a")));
    });

    it("leading plus sign and rest", () => {
      assert.deepStrictEqual(
        call("+12 x", 10),
        result(12, Type.charlist(" x")),
      );
    });

    it("base 16 mixed case", () => {
      assert.deepStrictEqual(call("aF", 16), result(175, Type.list()));
    });

    it("base 36 mixed case", () => {
      assert.deepStrictEqual(call("Zz", 36), result(1295, Type.list()));
    });

    it("negative zero", () => {
      assert.deepStrictEqual(call("-0", 10), result(0, Type.list()));
    });

    it("improper tail after the last digit", () => {
      const list = Type.improperList([Type.integer(49), Type.integer(50)]);

      assert.deepStrictEqual(
        listToInteger(list, Type.integer(10)),
        result(1, Type.integer(50)),
      );
    });

    it("improper tail after every head", () => {
      const tail = Type.atom("t");

      const list = Type.improperList([
        Type.integer(49),
        Type.integer(50),
        tail,
      ]);

      assert.deepStrictEqual(
        listToInteger(list, Type.integer(10)),
        result(12, tail),
      );
    });

    it("non-integer element", () => {
      const rest = Type.list([Type.atom("x")]);
      const list = Type.list([Type.integer(49), Type.atom("x")]);

      assert.deepStrictEqual(
        listToInteger(list, Type.integer(10)),
        result(1, rest),
      );
    });

    // Client-only: the BEAM returns big here, and erlang.erl parses the number in Erlang code.
    it("30-digit decimal", () => {
      assert.deepStrictEqual(
        call("123456789012345678901234567890", 10),
        Type.tuple([
          Type.integer(123456789012345678901234567890n),
          Type.list(),
        ]),
      );
    });

    // Client-only: the BEAM returns big here, and erlang.erl parses the number in Erlang code.
    it("big negative number", () => {
      assert.deepStrictEqual(
        call("-576460752303423488", 10),
        Type.tuple([Type.integer(-576460752303423488n), Type.list()]),
      );
    });

    it("empty list", () => {
      assert.deepStrictEqual(call("", 10), noInteger);
    });

    it("sign without digits", () => {
      assert.deepStrictEqual(call("-", 10), noInteger);
    });

    it("space", () => {
      assert.deepStrictEqual(call(" 1", 10), noInteger);
    });

    it("sign before an improper tail", () => {
      const list = Type.improperList([Type.integer(45), Type.integer(50)]);

      assert.deepStrictEqual(listToInteger(list, Type.integer(10)), noInteger);
    });

    it("not a list", () => {
      assert.deepStrictEqual(
        listToInteger(Type.atom("a"), Type.integer(10)),
        Type.atom("not_a_list"),
      );
    });

    it("base 1", () => {
      assert.deepStrictEqual(
        listToInteger(Type.list([Type.atom("a")]), Type.integer(1)),
        badarg,
      );
    });

    it("base 1 with an empty list", () => {
      assert.deepStrictEqual(call("", 1), noInteger);
    });

    it("base 1 with a non-list", () => {
      assert.deepStrictEqual(
        listToInteger(Type.atom("a"), Type.integer(1)),
        Type.atom("not_a_list"),
      );
    });

    it("base 37", () => {
      assert.deepStrictEqual(call("1", 37), badarg);
    });

    it("float base", () => {
      assert.deepStrictEqual(
        listToInteger(Type.charlist("1"), Type.float(2.0)),
        badarg,
      );
    });

    it("value past the integer size limit", () => {
      assert.deepStrictEqual(
        call("1" + "0".repeat(1_048_560), 16),
        Type.atom("big"),
      );
    });

    it("negative value past the integer size limit", () => {
      assert.deepStrictEqual(
        call("-1" + "0".repeat(1_048_560), 16),
        Type.atom("big"),
      );
    });

    it("too many characters in base 10, with an invalid one after 18 digits", () => {
      assert.deepStrictEqual(
        call("-00" + "1".repeat(18) + "x".repeat(1_262_594), 10),
        Type.atom("big"),
      );
    });

    it("too many characters in base 2, with an invalid one after 60 digits", () => {
      assert.deepStrictEqual(
        call("1".repeat(60) + "x".repeat(4_194_245), 2),
        Type.atom("big"),
      );
    });

    it("too many characters, with an invalid one after 17 digits", () => {
      const [integer, rest] = Type.tupleToArray(
        call("1".repeat(17) + "x".repeat(1_262_595), 10),
      );

      assert.deepStrictEqual(integer, Type.integer(11_111_111_111_111_111n));
      assert.equal(Type.listLength(rest), 1_262_595);
    });

    it("invalid character after the most digits that fit in a machine word", () => {
      assert.deepStrictEqual(
        call("-00" + "1".repeat(17) + "x", 10),
        result(-11_111_111_111_111_111n, Type.charlist("x")),
      );
    });

    it("invalid character after one digit more than fits in a machine word", () => {
      assert.deepStrictEqual(
        call("-00" + "1".repeat(18) + "x", 10),
        Type.atom("big"),
      );
    });

    it("improper tail after more digits than fit in a machine word", () => {
      const list = Type.improperList([
        ...Array.from({length: 18}, () => Type.integer(49)),
        Type.integer(49),
      ]);

      assert.deepStrictEqual(
        listToInteger(list, Type.integer(10)),
        Type.atom("big"),
      );
    });

    // Client-only: the BEAM returns big here, and erlang.erl parses the number in Erlang code.
    it("biggest value within the integer size limit", () => {
      const [integer, rest] = Type.tupleToArray(
        call("F".repeat(1_048_560), 16),
      );

      assert.isTrue(integer === (1n << 4_194_240n) - 1n);
      assert.deepStrictEqual(rest, Type.list());
    });
  });

  describe("map_next/3", () => {
    const mapNext = Erlang_Erts_Internal["map_next/3"];

    const atomA = Type.atom("a");
    const atomB = Type.atom("b");
    const atomC = Type.atom("c");
    const iterator = Type.atom("iterator");
    const none = Type.atom("none");

    const integer1 = Type.integer(1);
    const integer2 = Type.integer(2);
    const integer3 = Type.integer(3);

    const map = Type.map([
      [integer1, atomA],
      [integer2, atomB],
      [integer3, atomC],
    ]);

    const chain = Type.tuple([
      integer1,
      atomA,
      Type.tuple([integer2, atomB, Type.tuple([integer3, atomC, none])]),
    ]);

    const entryTuples = [
      Type.tuple([integer1, atomA]),
      Type.tuple([integer2, atomB]),
      Type.tuple([integer3, atomC]),
    ];

    const buildBigMap = () =>
      Type.map(
        Array.from({length: 40}, (_, index) => [
          Type.integer(index + 1),
          Type.integer(index + 1),
        ]),
      );

    const buildBigChain = (
      keys = Array.from({length: 40}, (_, index) => Type.integer(index + 1)),
    ) =>
      keys.reduceRight(
        (next, integer) => Type.tuple([integer, integer, next]),
        none,
      );

    // Maps of more than 32 keys iterate in hash order, not key order.
    const bigMapKeys = () => Type.mapEntries(buildBigMap()).map(([key]) => key);

    const assertArgumentError = (path, mapArg, acc) =>
      assertBoxedError(
        () => mapNext(path, mapArg, acc),
        "ArgumentError",
        "argument error",
      );

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        mapNext(Type.integer(0), atomA, iterator);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erts_internal",
          function: "map_next",
          arityOrArgs: Type.list([Type.integer(0), atomA, iterator]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    });

    it("path 0 in iterator mode returns every entry", () => {
      const result = mapNext(Type.integer(0), map, iterator);

      assert.deepStrictEqual(result, chain);
    });

    it("a path in the middle returns every entry", () => {
      const result = mapNext(integer2, map, iterator);

      assert.deepStrictEqual(result, chain);
    });

    it("a path equal to the map size returns every entry", () => {
      const result = mapNext(integer3, map, iterator);

      assert.deepStrictEqual(result, chain);
    });

    it("path 0 in list mode with an empty acc", () => {
      const result = mapNext(Type.integer(0), map, Type.list());

      assert.deepStrictEqual(result, Type.list(entryTuples));
    });

    it("list mode with an improper acc", () => {
      const acc = Type.improperList([Type.atom("x"), Type.atom("y")]);
      const result = mapNext(Type.integer(0), map, acc);

      const expected = Type.improperList([
        ...entryTuples,
        Type.atom("x"),
        Type.atom("y"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("list mode with a nonempty acc", () => {
      const result = mapNext(Type.integer(0), map, Type.list([Type.atom("z")]));

      assert.deepStrictEqual(
        result,
        Type.list([...entryTuples, Type.atom("z")]),
      );
    });

    it("empty map, path 0 in iterator mode", () => {
      const result = mapNext(Type.integer(0), Type.map(), iterator);

      assert.deepStrictEqual(result, none);
    });

    it("empty map, path 0 in list mode returns the acc", () => {
      const acc = Type.list([Type.atom("z")]);
      const result = mapNext(Type.integer(0), Type.map(), acc);

      assert.deepStrictEqual(result, acc);
    });

    it("key path in order, with a duplicate", () => {
      const path = Type.list([integer3, integer1, integer3]);
      const result = mapNext(path, map, iterator);

      const expected = Type.tuple([
        integer3,
        atomC,
        Type.tuple([integer1, atomA, Type.tuple([integer3, atomC, none])]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("empty key path", () => {
      const result = mapNext(Type.list(), map, iterator);

      assert.deepStrictEqual(result, none);
    });

    it("key path over a map of more than 32 keys", () => {
      const path = Type.list(
        Array.from({length: 40}, (_, index) => Type.integer(index + 1)),
      );

      const result = mapNext(path, buildBigMap(), iterator);

      assert.deepStrictEqual(result, buildBigChain());
    });

    // Client-only: on the BEAM, maps of more than 32 keys use other integer paths and return continuations.
    it("integer path over a map of more than 32 keys in iterator mode", () => {
      const result = mapNext(Type.integer(0), buildBigMap(), iterator);

      assert.deepStrictEqual(result, buildBigChain(bigMapKeys()));
    });

    // Client-only: on the BEAM, maps of more than 32 keys use other integer paths and return continuations.
    it("integer path over a map of more than 32 keys in list mode", () => {
      const result = mapNext(Type.integer(0), buildBigMap(), Type.list());

      const expected = Type.list(
        bigMapKeys().map((key) => Type.tuple([key, key])),
      );

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the map is not a map", () => {
      assertArgumentError(Type.integer(0), Type.atom("foo"), iterator);
    });

    it("raises ArgumentError if the acc is neither iterator nor a list", () => {
      assertArgumentError(Type.integer(0), map, Type.map());
    });

    it("raises ArgumentError if the acc is an atom other than iterator", () => {
      assertArgumentError(Type.integer(0), map, Type.atom("foo"));
    });

    it("raises ArgumentError if the path is negative", () => {
      assertArgumentError(Type.integer(-1), map, iterator);
    });

    it("raises ArgumentError if the path is greater than the map size", () => {
      assertArgumentError(Type.integer(4), map, iterator);
    });

    it("raises ArgumentError if the path is 1 for an empty map", () => {
      assertArgumentError(integer1, Type.map(), iterator);
    });

    it("raises ArgumentError if the path is a float", () => {
      assertArgumentError(Type.float(1.0), map, iterator);
    });

    it("raises ArgumentError if the path is an atom", () => {
      assertArgumentError(atomA, map, iterator);
    });

    it("raises ArgumentError if the key path is an improper list", () => {
      assertArgumentError(
        Type.improperList([integer1, integer2]),
        map,
        iterator,
      );
    });

    it("raises ArgumentError if a key in the path is not in the map", () => {
      assertArgumentError(
        Type.list([integer1, Type.integer(4)]),
        map,
        iterator,
      );
    });

    it("raises ArgumentError if a key path is given in list mode", () => {
      assertArgumentError(Type.list([integer1]), map, Type.list());
    });
  });

  describe("no_aux_work_threads/0", () => {
    it("returns the number of threads", () => {
      const result = Erlang_Erts_Internal["no_aux_work_threads/0"]();

      assert.deepStrictEqual(result, Type.integer(2));
    });
  });

  describe("open_port/2", () => {
    const openPort = Erlang_Erts_Internal["open_port/2"];

    const missingProgram = Type.tuple([
      Type.atom("spawn_executable"),
      Type.bitstring("/nosuch_hologram"),
    ]);

    it("no options", () => {
      const opts = Type.list();
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("options not a list", () => {
      const opts = Type.atom("binary");
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("improper list of options", () => {
      const opts = Type.improperList([Type.atom("binary"), Type.atom("eof")]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("all the options without a value that fit together", () => {
      const opts = Type.list([
        Type.atom("stream"),
        Type.atom("binary"),
        Type.atom("eof"),
        Type.atom("exit_status"),
        Type.atom("hide"),
        Type.atom("in"),
        Type.atom("out"),
        Type.atom("overlapped_io"),
        Type.atom("use_stdio"),
        Type.atom("stderr_to_stdout"),
        Type.atom("line"),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("unknown option", () => {
      const opts = Type.list([Type.atom("binary"), Type.atom("x")]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("option that is neither an atom nor a tuple", () => {
      const opts = Type.list([Type.integer(1)]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("unknown option with a value", () => {
      const opts = Type.list([Type.tuple([Type.atom("x"), Type.integer(1)])]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("option with a value that takes none", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("exit_status"), Type.atom("true")]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("option tuple with one element", () => {
      const opts = Type.list([Type.tuple([Type.atom("packet")])]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("option tuple with three elements", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("packet"), Type.integer(1), Type.integer(2)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("empty option tuple", () => {
      const opts = Type.list([Type.tuple([])]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("option with a name that is not an atom", () => {
      const opts = Type.list([
        Type.tuple([Type.bitstring("packet"), Type.integer(1)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("packet option, 1", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("packet"), Type.integer(1)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("packet option, 2", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("packet"), Type.integer(2)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("packet option, 4", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("packet"), Type.integer(4)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("packet option, size that is not supported", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("packet"), Type.integer(3)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("packet option, only the low 32 bits count", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("packet"), Type.integer(4_294_967_297)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("packet option, low 32 bits of a negative size", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("packet"), Type.integer(-4_294_967_295)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("packet option, integer too large to be read", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("packet"),
          Type.integer(576_460_752_303_423_489n),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("packet option, float", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("packet"), Type.float(1.0)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("line option, smallest length", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("line"), Type.integer(1)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("line option, zero", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("line"), Type.integer(0)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("line option, largest length", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("line"), Type.integer(576_460_752_303_423_487n)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("line option, too large length", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("line"), Type.integer(576_460_752_303_423_488n)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("line option, not an integer", () => {
      const opts = Type.list([Type.tuple([Type.atom("line"), Type.atom("x")])]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("line and packet options", () => {
      const opts = Type.list([
        Type.atom("line"),
        Type.tuple([Type.atom("packet"), Type.integer(1)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("line with a length and packet options", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("packet"), Type.integer(1)]),
        Type.tuple([Type.atom("line"), Type.integer(1)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("stream option after the line and packet ones", () => {
      const opts = Type.list([
        Type.atom("line"),
        Type.tuple([Type.atom("packet"), Type.integer(1)]),
        Type.atom("stream"),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("stream option before the line and packet ones", () => {
      const opts = Type.list([
        Type.atom("stream"),
        Type.atom("line"),
        Type.tuple([Type.atom("packet"), Type.integer(1)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("nouse_stdio option", () => {
      const opts = Type.list([Type.atom("nouse_stdio")]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("stderr_to_stdout and nouse_stdio options", () => {
      const opts = Type.list([
        Type.atom("stderr_to_stdout"),
        Type.atom("nouse_stdio"),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("stderr_to_stdout option with use_stdio after nouse_stdio", () => {
      const opts = Type.list([
        Type.atom("stderr_to_stdout"),
        Type.atom("nouse_stdio"),
        Type.atom("use_stdio"),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("env option, no variables", () => {
      const opts = Type.list([Type.tuple([Type.atom("env"), Type.list()])]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("env option, variables to set and unset", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("env"),
          Type.list([
            Type.tuple([Type.charlist("A"), Type.charlist("b=c")]),
            Type.tuple([Type.charlist("B"), Type.atom("false")]),
            Type.tuple([Type.charlist("C"), Type.list()]),
          ]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("env option, nested name and value", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("env"),
          Type.list([
            Type.tuple([
              Type.list([Type.charlist("A"), Type.charlist("B")]),
              Type.list([Type.charlist("b")]),
            ]),
          ]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("env option, name with an equals sign", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("env"),
          Type.list([Type.tuple([Type.charlist("A=B"), Type.charlist("b")])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("env option, invalid name of a variable to unset", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("env"),
          Type.list([Type.tuple([Type.charlist("A=B"), Type.atom("false")])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("env option, binary name", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("env"),
          Type.list([Type.tuple([Type.bitstring("A"), Type.charlist("b")])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("env option, binary value", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("env"),
          Type.list([Type.tuple([Type.charlist("A"), Type.bitstring("b")])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("env option, value with a null character", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("env"),
          Type.list([
            Type.tuple([Type.charlist("A"), Type.list([Type.integer(0)])]),
          ]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("env option, true as a value", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("env"),
          Type.list([Type.tuple([Type.charlist("A"), Type.atom("true")])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("env option, variable with three elements", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("env"),
          Type.list([
            Type.tuple([
              Type.charlist("A"),
              Type.charlist("b"),
              Type.integer(1),
            ]),
          ]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("env option, variable that is not a tuple", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("env"), Type.list([Type.charlist("A")])]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("env option, improper list", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("env"),
          Type.improperList([
            Type.tuple([Type.charlist("A"), Type.charlist("b")]),
            Type.atom("x"),
          ]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("env option, not a list", () => {
      const opts = Type.list([Type.tuple([Type.atom("env"), Type.atom("x")])]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, no arguments", () => {
      const opts = Type.list([Type.tuple([Type.atom("args"), Type.list()])]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("args option, binary, atom and list arguments", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([
            Type.bitstring("a"),
            Type.bitstring(""),
            Type.atom("b"),
            Type.charlist("c"),
            Type.list(),
            Type.list([
              Type.charlist("d"),
              Type.list([Type.list([Type.integer(101)])]),
            ]),
          ]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("args option, largest code point of two bytes in UTF-16", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([Type.list([Type.integer(65_535)])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("args option, binary that is not UTF-8", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([Bitstring.fromBytes([255])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("args option, bitstring argument", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("args"), Type.list([Type.bitstring([1, 1, 0])])]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, binary with a null character", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("args"), Type.list([Type.bitstring("a\0")])]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, atom with a null character", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("args"), Type.list([Type.atom("a\0")])]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, list with a null character", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([Type.list([Type.integer(97), Type.integer(0)])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, surrogate", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([Type.list([Type.integer(55_296)])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, too large code point", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([Type.list([Type.integer(1_114_112)])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, negative code point", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([Type.list([Type.integer(-1)])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, integer outside the safe range", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([
            Type.list([Type.integer(1_180_591_620_717_411_303_424n)]),
          ]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, float in a list", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([Type.list([Type.float(1.0)])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, atom in a list", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([Type.list([Type.atom("a")])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, binary in a list", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([Type.list([Type.bitstring("a")])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, improper list argument", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.list([Type.improperList([Type.integer(97), Type.integer(98)])]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, integer argument", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("args"), Type.list([Type.integer(1)])]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, improper list", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("args"),
          Type.improperList([Type.bitstring("a"), Type.bitstring("b")]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("args option, not a list", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("args"), Type.bitstring("a")]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("arg0 option", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("arg0"), Type.bitstring("a")]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("arg0 option, empty list", () => {
      const opts = Type.list([Type.tuple([Type.atom("arg0"), Type.list()])]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("arg0 option, invalid name", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("arg0"), Type.integer(1)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("cd option", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("cd"), Type.bitstring("/nosuch_hologram")]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("cd option, empty list", () => {
      const opts = Type.list([Type.tuple([Type.atom("cd"), Type.list()])]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("cd option, invalid name", () => {
      const opts = Type.list([Type.tuple([Type.atom("cd"), Type.integer(1)])]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("cd option, only the last one counts", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("cd"), Type.integer(1)]),
        Type.tuple([Type.atom("cd"), Type.bitstring("a")]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("cd option, last one invalid", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("cd"), Type.bitstring("a")]),
        Type.tuple([Type.atom("cd"), Type.integer(1)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("cd option, invalid name before an unknown option", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("cd"), Type.integer(1)]),
        Type.tuple([Type.atom("x"), Type.integer(1)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("parallelism option, true", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("parallelism"), Type.atom("true")]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("parallelism option, false", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("parallelism"), Type.atom("false")]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("parallelism option, not a boolean", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("parallelism"), Type.integer(1)]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("busy_limits_port option, disabled", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("busy_limits_port"), Type.atom("disabled")]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("busy_limits_port option, low and high limit", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_port"),
          Type.tuple([
            Type.integer(1),
            Type.integer(18_446_744_073_709_551_614n),
          ]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("busy_limits_port option, low limit above the high one", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_port"),
          Type.tuple([Type.integer(2), Type.integer(1)]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("busy_limits_port option, zero", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_port"),
          Type.tuple([Type.integer(0), Type.integer(1)]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("busy_limits_port option, too large limit", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_port"),
          Type.tuple([
            Type.integer(1),
            Type.integer(18_446_744_073_709_551_615n),
          ]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("busy_limits_port option, float", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_port"),
          Type.tuple([Type.float(1.0), Type.integer(2)]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("busy_limits_port option, three limits", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_port"),
          Type.tuple([Type.integer(1), Type.integer(2), Type.integer(3)]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("busy_limits_port option, unknown atom", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("busy_limits_port"), Type.atom("x")]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("busy_limits_msgq option, disabled", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("busy_limits_msgq"), Type.atom("disabled")]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("busy_limits_msgq option, low and high limit", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_msgq"),
          Type.tuple([
            Type.integer(1),
            Type.integer(18_446_744_073_709_551_614n),
          ]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("busy_limits_msgq option, low limit above the high one", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_msgq"),
          Type.tuple([Type.integer(2), Type.integer(1)]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("busy_limits_msgq option, zero", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_msgq"),
          Type.tuple([Type.integer(0), Type.integer(1)]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("busy_limits_msgq option, too large limit", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_msgq"),
          Type.tuple([
            Type.integer(1),
            Type.integer(18_446_744_073_709_551_615n),
          ]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("busy_limits_msgq option, float", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_msgq"),
          Type.tuple([Type.float(1.0), Type.integer(2)]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("busy_limits_msgq option, three limits", () => {
      const opts = Type.list([
        Type.tuple([
          Type.atom("busy_limits_msgq"),
          Type.tuple([Type.integer(1), Type.integer(2), Type.integer(3)]),
        ]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("busy_limits_msgq option, unknown atom", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("busy_limits_msgq"), Type.atom("x")]),
      ]);
      const result = openPort(missingProgram, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("options checked before the name", () => {
      const name = Type.atom("x");
      const opts = Type.list([Type.atom("x")]);
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("name not a tuple", () => {
      const name = Type.atom("x");
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("empty tuple name", () => {
      const name = Type.tuple([]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("unknown kind of name", () => {
      const name = Type.tuple([Type.atom("x"), Type.bitstring("a")]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("kind of name that is not an atom", () => {
      const name = Type.tuple([Type.bitstring("spawn"), Type.bitstring("a")]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("spawn_executable, atom name", () => {
      const name = Type.tuple([
        Type.atom("spawn_executable"),
        Type.atom("nosuch_hologram"),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("spawn_executable, nested list name", () => {
      const name = Type.tuple([
        Type.atom("spawn_executable"),
        Type.list([
          Type.charlist("/nosuch"),
          Type.list([Type.integer(95), Type.charlist("hologram")]),
        ]),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("spawn_executable, empty binary name", () => {
      const name = Type.tuple([
        Type.atom("spawn_executable"),
        Type.bitstring(""),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("spawn_executable, empty atom name", () => {
      const name = Type.tuple([Type.atom("spawn_executable"), Type.atom("")]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("spawn_executable, empty list in a list name", () => {
      const name = Type.tuple([
        Type.atom("spawn_executable"),
        Type.list([Type.list()]),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("spawn_executable, empty list name", () => {
      const name = Type.tuple([Type.atom("spawn_executable"), Type.list()]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("spawn_executable, name with a null character", () => {
      const name = Type.tuple([
        Type.atom("spawn_executable"),
        Type.bitstring("a\0"),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("spawn_executable, integer name", () => {
      const name = Type.tuple([Type.atom("spawn_executable"), Type.integer(1)]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("spawn_executable, no name", () => {
      const name = Type.tuple([Type.atom("spawn_executable")]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("spawn_executable, three elements", () => {
      const name = Type.tuple([
        Type.atom("spawn_executable"),
        Type.bitstring("a"),
        Type.integer(1),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("spawn_driver, unknown driver", () => {
      const name = Type.tuple([
        Type.atom("spawn_driver"),
        Type.bitstring("nosuch_hologram"),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("spawn, empty list name", () => {
      const name = Type.tuple([Type.atom("spawn"), Type.list()]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("spawn, integer name", () => {
      const name = Type.tuple([Type.atom("spawn"), Type.integer(1)]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("spawn, args option", () => {
      const name = Type.tuple([
        Type.atom("spawn"),
        Type.bitstring("nosuch_hologram"),
      ]);
      const opts = Type.list([Type.tuple([Type.atom("args"), Type.list()])]);
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("spawn, arg0 option", () => {
      const name = Type.tuple([
        Type.atom("spawn"),
        Type.bitstring("nosuch_hologram"),
      ]);
      const opts = Type.list([
        Type.tuple([Type.atom("arg0"), Type.bitstring("a")]),
      ]);
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("spawn, invalid directory", () => {
      const name = Type.tuple([
        Type.atom("spawn"),
        Type.bitstring("nosuch_hologram"),
      ]);
      const opts = Type.list([Type.tuple([Type.atom("cd"), Type.integer(1)])]);
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    // Client-only: the BEAM can open a port here.
    it("spawn, valid arguments", () => {
      const name = Type.tuple([
        Type.atom("spawn"),
        Type.bitstring("nosuch_hologram"),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });

    it("fd, one descriptor", () => {
      const name = Type.tuple([Type.atom("fd"), Type.integer(0)]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("fd, three descriptors", () => {
      const name = Type.tuple([
        Type.atom("fd"),
        Type.integer(0),
        Type.integer(1),
        Type.integer(2),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("fd, descriptor that is not an integer", () => {
      const name = Type.tuple([
        Type.atom("fd"),
        Type.integer(0),
        Type.atom("x"),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("fd, too large descriptor", () => {
      const name = Type.tuple([
        Type.atom("fd"),
        Type.integer(576_460_752_303_423_488n),
        Type.integer(1),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("fd, too small descriptor", () => {
      const name = Type.tuple([
        Type.atom("fd"),
        Type.integer(0),
        Type.integer(-576_460_752_303_423_489n),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("fd, exit_status option", () => {
      const name = Type.tuple([
        Type.atom("fd"),
        Type.integer(0),
        Type.integer(1),
      ]);
      const opts = Type.list([Type.atom("exit_status")]);
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("fd, args option", () => {
      const name = Type.tuple([
        Type.atom("fd"),
        Type.integer(0),
        Type.integer(1),
      ]);
      const opts = Type.list([Type.tuple([Type.atom("args"), Type.list()])]);
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("fd, invalid directory", () => {
      const name = Type.tuple([
        Type.atom("fd"),
        Type.integer(0),
        Type.integer(1),
      ]);
      const opts = Type.list([Type.tuple([Type.atom("cd"), Type.integer(1)])]);
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    // Client-only: the BEAM can open a port here.
    it("fd, valid arguments", () => {
      const name = Type.tuple([
        Type.atom("fd"),
        Type.integer(0),
        Type.integer(1),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("einval"));
    });

    // Client-only: the BEAM can open a port here.
    it("fd, smallest and largest descriptor", () => {
      const name = Type.tuple([
        Type.atom("fd"),
        Type.integer(-576_460_752_303_423_488n),
        Type.integer(576_460_752_303_423_487n),
      ]);
      const opts = Type.list();
      const result = openPort(name, opts);

      assert.deepStrictEqual(result, Type.atom("einval"));
    });

    it("list name nested deeper than the JS stack allows", () => {
      let deepName = Type.charlist("a");

      for (let i = 0; i < 100_000; i++) {
        deepName = Type.list([deepName]);
      }

      const name = Type.tuple([Type.atom("spawn_executable"), deepName]);
      const result = openPort(name, Type.list());

      assert.deepStrictEqual(result, Type.atom("enoent"));
    });
  });

  describe("perf_counter_unit/0", () => {
    it("returns nanoseconds", () => {
      const result = Erlang_Erts_Internal["perf_counter_unit/0"]();

      assert.deepStrictEqual(result, Type.integer(1_000_000_000));
    });
  });

  describe("port_call/3", () => {
    const portCall = Erlang_Erts_Internal["port_call/3"];

    it("closed local port", () => {
      const result = portCall(closedPort, Type.integer(0), Type.bitstring("x"));

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("remote port", () => {
      const result = portCall(remotePort, Type.integer(0), Type.bitstring("x"));

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portCall(
        unknownName,
        Type.integer(0),
        Type.bitstring("x"),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("not a port", () => {
      const result = portCall(nonPort, Type.integer(0), Type.bitstring("x"));

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("port_close/1", () => {
    const portClose = Erlang_Erts_Internal["port_close/1"];

    it("closed local port", () => {
      const result = portClose(closedPort);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("remote port", () => {
      const result = portClose(remotePort);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portClose(unknownName);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("not a port", () => {
      const result = portClose(nonPort);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("port_command/3", () => {
    const portCommand = Erlang_Erts_Internal["port_command/3"];

    it("closed local port", () => {
      const result = portCommand(closedPort, Type.bitstring("x"), Type.list());

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("remote port", () => {
      const result = portCommand(remotePort, Type.bitstring("x"), Type.list());

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portCommand(unknownName, Type.bitstring("x"), Type.list());

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("not a port", () => {
      const result = portCommand(nonPort, Type.bitstring("x"), Type.list());

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("both options", () => {
      const opts = Type.list([Type.atom("force"), Type.atom("nosuspend")]);
      const result = portCommand(closedPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("unknown option", () => {
      const opts = Type.list([Type.atom("force"), Type.atom("x")]);
      const result = portCommand(closedPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("non-atom option", () => {
      const opts = Type.list([Type.bitstring("force")]);
      const result = portCommand(closedPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("improper list of options", () => {
      const opts = Type.improperList([
        Type.atom("force"),
        Type.atom("nosuspend"),
      ]);
      const result = portCommand(closedPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("options not a list", () => {
      const opts = Type.atom("force");
      const result = portCommand(closedPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("unknown option and not a port", () => {
      const opts = Type.list([Type.atom("x")]);
      const result = portCommand(nonPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });
  });

  describe("port_connect/2", () => {
    const portConnect = Erlang_Erts_Internal["port_connect/2"];
    const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
      0,
      1,
      ERTS.nodeTable.clientCreation,
    ]);

    it("closed local port", () => {
      const result = portConnect(closedPort, pid);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("remote port", () => {
      const result = portConnect(remotePort, pid);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portConnect(unknownName, pid);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("not a port", () => {
      const result = portConnect(nonPort, pid);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("port_control/3", () => {
    const portControl = Erlang_Erts_Internal["port_control/3"];

    it("closed local port", () => {
      const result = portControl(
        closedPort,
        Type.integer(0),
        Type.bitstring("x"),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("remote port", () => {
      const result = portControl(
        remotePort,
        Type.integer(0),
        Type.bitstring("x"),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portControl(
        unknownName,
        Type.integer(0),
        Type.bitstring("x"),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("not a port", () => {
      const result = portControl(nonPort, Type.integer(0), Type.bitstring("x"));

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("port_info/1", () => {
    const portInfo = Erlang_Erts_Internal["port_info/1"];

    it("closed local port", () => {
      const result = portInfo(closedPort);

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("remote port", () => {
      const result = portInfo(remotePort);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portInfo(unknownName);

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("not a port", () => {
      const result = portInfo(nonPort);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("port_info/2", () => {
    const portInfo = Erlang_Erts_Internal["port_info/2"];

    it("closed local port", () => {
      const result = portInfo(closedPort, Type.atom("id"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("remote port", () => {
      const result = portInfo(remotePort, Type.atom("id"));

      assert.deepStrictEqual(result, Type.atom("badtype"));
    });

    it("atom that names no port", () => {
      const result = portInfo(unknownName, Type.atom("id"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("not a port", () => {
      const result = portInfo(nonPort, Type.atom("id"));

      assert.deepStrictEqual(result, Type.atom("badtype"));
    });

    it("unknown item, closed local port", () => {
      const result = portInfo(closedPort, Type.atom("x"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("unknown item, not a port", () => {
      const result = portInfo(nonPort, Type.atom("x"));

      assert.deepStrictEqual(result, Type.atom("badtype"));
    });
  });

  describe("process_flag/3", () => {
    const processFlag = Erlang_Erts_Internal["process_flag/3"];
    const badarg = Type.atom("badarg");
    const badtype = Type.atom("badtype");
    const saveCalls = Type.atom("save_calls");

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    const setSaveCalls = (pid, value) =>
      processFlag(pid, saveCalls, Type.integer(value));

    function deadPid() {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();

      return process.pid;
    }

    it("sets save_calls of the caller and gives its old value", () => {
      const pid = Scheduler.current().pid;

      assert.deepStrictEqual(setSaveCalls(pid, 5), Type.integer(0));
      assert.deepStrictEqual(setSaveCalls(pid, 10_000), Type.integer(5));
      assert.deepStrictEqual(setSaveCalls(pid, 0), Type.integer(10_000));
      assert.deepStrictEqual(setSaveCalls(pid, 0), Type.integer(0));
    });

    it("sets save_calls of another process", () => {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.run();

      assert.deepStrictEqual(setSaveCalls(process.pid, 5), Type.integer(0));
      assert.deepStrictEqual(setSaveCalls(process.pid, 6), Type.integer(5));

      assert.deepStrictEqual(
        process.flags,
        new Map([["save_calls", Type.integer(6)]]),
      );

      assert.isNull(Scheduler.current().flags);
    });

    it("another flag", () => {
      const pid = Scheduler.current().pid;

      const result = processFlag(pid, Type.atom("priority"), Type.atom("high"));

      assert.deepStrictEqual(result, badarg);
      assert.isNull(Scheduler.current().flags);
    });

    it("flag that is not an atom", () => {
      const pid = Scheduler.current().pid;
      const result = processFlag(pid, Type.integer(1), Type.integer(1));

      assert.deepStrictEqual(result, badarg);
    });

    it("bad value", () => {
      const pid = Scheduler.current().pid;

      assert.deepStrictEqual(setSaveCalls(pid, -1), badarg);
      assert.deepStrictEqual(setSaveCalls(pid, 10_001), badarg);

      assert.deepStrictEqual(
        processFlag(pid, saveCalls, Type.float(1.0)),
        badarg,
      );

      assert.isNull(Scheduler.current().flags);
    });

    it("process that has ended", () => {
      assert.deepStrictEqual(setSaveCalls(deadPid(), 1), badtype);
    });

    it("process of another node", () => {
      const pid = Type.pid("a@host", [5, 0, 7]);

      assert.deepStrictEqual(setSaveCalls(pid, 1), badtype);
    });

    it("process of the client's node from another creation", () => {
      const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        0,
        0,
        ERTS.nodeTable.clientCreation + 1,
      ]);

      assert.deepStrictEqual(setSaveCalls(pid, 1), badtype);
    });

    it("not a PID", () => {
      assert.deepStrictEqual(setSaveCalls(Type.atom("a"), 1), badtype);
    });

    it("process that has ended, with a bad flag and value", () => {
      const result = processFlag(
        deadPid(),
        Type.atom("priority"),
        Type.integer(-1),
      );

      assert.deepStrictEqual(result, badtype);
    });
  });

  describe("prepare_loading/2", () => {
    const prepare_loading = Erlang_Erts_Internal["prepare_loading/2"];
    const compileModule = CodeLoader.compileModule;
    const module = Type.atom("m");
    const file = beamFile(Object.entries(beamTables));

    const badFile = Type.tuple([Type.atom("error"), Type.atom("badfile")]);

    beforeEach(() => {
      CodeLoader.compileModule = () => ({define: () => null, onLoad: null});
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      CodeLoader.compileModule = compileModule;
      ERTS.scheduler = null;
    });

    it("returns a reference to the prepared code", () => {
      const result = prepare_loading(module, file);

      assert.isTrue(Type.isReference(result));
      assert.equal(CodeLoader.preparedCode(result).name, "m");
      assert.isFalse(CodeTable.isLoaded("m"));
    });

    it("reads the name in each format that the atom table can have", () => {
      const longName = "n".repeat(20);

      const bytesOf = (text) => [...Buffer.from(text)];

      const cases = [
        ["m", [...ints(2), 1, 109, 1, 102]],
        [longName, [...ints(2), 20, ...bytesOf(longName), 1, 102]],
        ["m", [...ints(-2), 0x10, 109, 0x10, 102]],
        [longName, [...ints(-2), 0x08, 20, ...bytesOf(longName), 0x10, 102]],
        ["żó", [...ints(-2), 0x40, ...bytesOf("żó"), 0x10, 102]],
        ["m", [...ints(-2), 0x18, 0, 1, 109, 0x10, 102]],
        ["m", [...ints(-2), 0x19, 0, 1, 109, 0x10, 102]],
        ["m", [...ints(-2), 0x38, 0, 0, 1, 109, 0x10, 102]],
      ];

      for (const [name, atoms] of cases) {
        const result = prepare_loading(
          Type.atom(name),
          beamFileWith({AtU8: atoms}),
        );

        assert.equal(CodeLoader.preparedCode(result)?.name, name);
      }

      // The BEAM allows names of up to 255 characters, which can take more bytes.
      const wideName = "ż".repeat(150);

      const result = prepare_loading(
        Type.atom(wideName),
        beamFileWith({
          AtU8: [...ints(-2), 0x28, 44, ...bytesOf(wideName), 0x10, 102],
        }),
      );

      assert.equal(CodeLoader.preparedCode(result)?.name, wideName);
    });

    it("returns badfile for a file of another module", () => {
      assert.deepStrictEqual(
        prepare_loading(Type.atom("other"), file),
        badFile,
      );
    });

    it("returns badfile for a binary that isn't a valid BEAM file", () => {
      for (const binary of [
        Type.bitstring(""),
        Type.bitstring("abc"),
        beamFileWith({Code: null}),
        beamFileWith({ExpT: ints(1, 9, 0, 1)}),
      ]) {
        assert.deepStrictEqual(prepare_loading(module, binary), badFile);
      }
    });

    it("raises ArgumentError if the first argument is not an atom", () => {
      assertBoxedError(
        () => prepare_loading(Type.bitstring("m"), file),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the second argument is not a binary", () => {
      for (const term of [Type.atom("abc"), Type.bitstring([1, 0, 1])]) {
        assertBoxedError(
          () => prepare_loading(module, term),
          "ArgumentError",
          "argument error",
        );
      }
    });
  });

  describe("processes_next/1", () => {
    const processesNext = Erlang_Erts_Internal["processes_next/1"];
    const limit = Type.integer(1_048_576);
    const none = Type.atom("none");

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns the next index and PIDs for the first index", () => {
      const result = processesNext(Type.integer(0));

      assert.isTrue(Type.isTupleOfSize(result, 2));

      const [index, pids] = Type.tupleToArray(result);

      assert.isTrue(Type.isInteger(index));
      assert.deepInclude(Type.listToArray(pids), ERTS.INIT_PID);
    });

    it("gives each live process once until none is left", () => {
      const spawned = [1, 2, 3].map(
        () => Scheduler.spawn(() => Scheduler.pause(null), []).pid,
      );

      Scheduler.run();

      const pids = [];
      let result = processesNext(Type.integer(0));

      while (Type.isTuple(result)) {
        const [index, chunk] = Type.tupleToArray(result);
        pids.push(...Type.listToArray(chunk));
        result = processesNext(index);
      }

      assert.deepStrictEqual(result, none);

      for (const pid of [ERTS.INIT_PID, ...spawned]) {
        const matches = pids.filter((other) =>
          Interpreter.isStrictlyEqual(other, pid),
        );

        assert.equal(matches.length, 1);
      }
    });

    it("returns none for the process limit", () => {
      assert.deepStrictEqual(processesNext(limit), none);
    });

    // Client-only: the server gives the PIDs in several chunks.
    it("returns all the PIDs for the first index", () => {
      Scheduler.spawn(() => Scheduler.pause(null), []);
      Scheduler.run();

      assert.deepStrictEqual(
        processesNext(Type.integer(0)),
        Type.tuple([limit, Erlang["processes/0"]()]),
      );
    });

    // Client-only: the server gives the PIDs in several chunks, so other indexes have some too.
    it("returns no PIDs for the other indexes below the limit", () => {
      for (const index of [1, 1_048_575]) {
        assert.deepStrictEqual(
          processesNext(Type.integer(index)),
          Type.tuple([limit, Type.list()]),
        );
      }
    });

    it("raises ArgumentError if the index is out of range", () => {
      for (const index of [-1, 1_048_577, 2n ** 70n, -(2n ** 70n)]) {
        assertBoxedError(
          () => processesNext(Type.integer(index)),
          "ArgumentError",
          "argument error",
        );
      }
    });

    it("raises ArgumentError if the index is not an integer", () => {
      for (const index of [Type.float(1.0), Type.atom("a"), none]) {
        assertBoxedError(
          () => processesNext(index),
          "ArgumentError",
          "argument error",
        );
      }
    });
  });

  describe("purge_module/2", () => {
    it("raises ErlangError, since the caller isn't the code purger", () => {
      assertBoxedError(
        () =>
          Erlang_Erts_Internal["purge_module/2"](
            Type.atom("lists"),
            Type.atom("prepare"),
          ),
        "ErlangError",
        "Erlang error: :notsup",
      );
    });
  });

  describe("request_system_task/3", () => {
    const requestSystemTask = Erlang_Erts_Internal["request_system_task/3"];
    const garbageCollect = Type.atom("garbage_collect");
    const id = Type.integer(1);
    const inherit = Type.atom("inherit");
    const major = Type.atom("major");
    const minor = Type.atom("minor");
    const ok = Type.atom("ok");
    const remotePid = Type.pid("a@host", [5, 0, 7]);
    const request = Type.tuple([garbageCollect, id, major]);

    const answer = (id, isCollected) =>
      Type.tuple([garbageCollect, id, Type.boolean(isCollected)]);

    const spawnIdle = () =>
      Scheduler.spawn(() => Scheduler.pause(() => null), []).pid;

    const takeMessages = () => drainMailbox(Scheduler.current());

    function deadPid() {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();

      return process.pid;
    }

    function assertBadarg(...args) {
      assertBoxedError(
        () => requestSystemTask(...args),
        "ArgumentError",
        "argument error",
      );

      assert.deepStrictEqual(takeMessages(), []);
    }

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("sends the caller true for another process", () => {
      const pid = spawnIdle();

      assert.deepStrictEqual(requestSystemTask(pid, inherit, request), ok);
      assert.deepStrictEqual(takeMessages(), [answer(id, true)]);
      assert.deepStrictEqual(Scheduler.lookup(pid).mailbox.toArray(), []);
    });

    it("sends the caller true for the caller itself", () => {
      const pid = Scheduler.current().pid;

      assert.deepStrictEqual(requestSystemTask(pid, inherit, request), ok);
      assert.deepStrictEqual(takeMessages(), [answer(id, true)]);
    });

    it("sends the caller false for a process that has ended", () => {
      const pid = deadPid();

      assert.deepStrictEqual(requestSystemTask(pid, inherit, request), ok);
      assert.deepStrictEqual(takeMessages(), [answer(id, false)]);
    });

    it("sends the caller false for a process of the client's node from another creation", () => {
      const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        0,
        0,
        ERTS.nodeTable.clientCreation + 1,
      ]);

      assert.deepStrictEqual(requestSystemTask(pid, inherit, request), ok);
      assert.deepStrictEqual(takeMessages(), [answer(id, false)]);
    });

    it("takes every priority", () => {
      const pid = spawnIdle();

      for (const priority of ["inherit", "low", "normal", "high", "max"]) {
        const result = requestSystemTask(pid, Type.atom(priority), request);

        assert.deepStrictEqual(result, ok);
        assert.deepStrictEqual(takeMessages(), [answer(id, true)]);
      }
    });

    it("takes a minor collection, any term as the ID and a fourth element", () => {
      const pid = spawnIdle();
      const listId = Type.list([Type.atom("a"), Type.float(1.5)]);

      for (const elements of [
        [garbageCollect, listId, minor],
        [garbageCollect, listId, major, Type.atom("x")],
      ]) {
        const result = requestSystemTask(pid, inherit, Type.tuple(elements));

        assert.deepStrictEqual(result, ok);
        assert.deepStrictEqual(takeMessages(), [answer(listId, true)]);
      }
    });

    it("raises ArgumentError if the target is not a local PID", () => {
      for (const target of [remotePid, Type.atom("a"), id]) {
        assertBadarg(target, inherit, request);
      }
    });

    it("raises ArgumentError if the priority is not valid", () => {
      for (const priority of [Type.atom("abc"), id, Type.bitstring("low")]) {
        assertBadarg(spawnIdle(), priority, request);
        assertBadarg(deadPid(), priority, request);
      }
    });

    it("raises ArgumentError if the request is not valid", () => {
      for (const badRequest of [
        garbageCollect,
        Type.list([garbageCollect, id, major]),
        Type.tuple([]),
        Type.tuple([garbageCollect]),
        Type.tuple([garbageCollect, id]),
        Type.tuple([garbageCollect, id, major, id, id]),
        Type.tuple([garbageCollect, id, major, id, id, id]),
        Type.tuple([garbageCollect, id, Type.atom("abc")]),
        Type.tuple([garbageCollect, id, id]),
        Type.tuple([Type.atom("abc"), id, major]),
        Type.tuple([id, id, major]),
      ]) {
        assertBadarg(spawnIdle(), inherit, badRequest);
        assertBadarg(deadPid(), inherit, badRequest);
      }
    });

    it("error frame carries args and error_info", () => {
      const args = [id, inherit, request];
      let caught;

      try {
        requestSystemTask(...args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erts_internal",
          function: "request_system_task",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    });

    // Client-only: the BEAM has these requests.
    it("throws for a request that is not ported", () => {
      const pid = spawnIdle();

      for (const name of ["copy_literals", "system_task_test"]) {
        const unported = Type.tuple([Type.atom(name), id, Type.atom("a")]);

        assert.throw(
          () => requestSystemTask(pid, inherit, unported),
          HologramInterpreterError,
          `Function :erts_internal.request_system_task/3 is not yet ported for the ${name} request.`,
        );

        assertBadarg(remotePid, inherit, unported);
        assertBadarg(pid, Type.atom("abc"), unported);
      }
    });

    // Client-only: the BEAM always has a scheduler.
    it("throws when the build doesn't ship the scheduler, after checking the arguments", () => {
      ERTS.scheduler = null;

      assert.throw(
        () => requestSystemTask(ERTS.INIT_PID, inherit, request),
        HologramInterpreterError,
        "client processes need pausable execution, which is off",
      );

      assertBoxedError(
        () => requestSystemTask(remotePid, inherit, request),
        "ArgumentError",
        "argument error",
      );
    });
  });

  describe("spawn_request/4", () => {
    const spawnRequest = Erlang_Erts_Internal["spawn_request/4"];
    const args = Type.list([Type.atom("a")]);
    const badarg = Type.atom("badarg");
    const badopt = Type.atom("badopt");
    const boom = Type.atom("boom");
    const erlang = Type.atom("erlang");
    const isAtom = Type.atom("is_atom");
    const link = Type.atom("link");
    const monitor = Type.atom("monitor");
    const myTag = Type.atom("my_tag");
    const normal = Type.atom("normal");
    const spawnReply = Type.atom("spawn_reply");
    const unknown = Type.atom("unknown");

    const option = (key, value) => Type.tuple([Type.atom(key), value]);
    const reply = (value) => option("reply", Type.atom(value));

    const request = (...options) =>
      spawnRequest(erlang, isAtom, args, Type.list(options));

    const takeMessages = () => drainMailbox(Scheduler.current());

    const okReply = (tag, ref, pid) =>
      Type.tuple([tag, ref, Type.atom("ok"), pid]);

    const errorReply = (tag, ref) =>
      Type.tuple([tag, ref, Type.atom("error"), badopt]);

    const exit = (pid, reason) => Type.tuple([Type.atom("EXIT"), pid, reason]);

    const down = (tag, ref, pid, reason) =>
      Type.tuple([tag, ref, Type.atom("process"), pid, reason]);

    // The PID in the only message, which has to be an ok reply to the request.
    const takeRepliedPid = (ref) => {
      const messages = takeMessages();
      const pid = Type.tupleGet(messages[0], 3);

      assert.deepStrictEqual(messages, [okReply(spawnReply, ref, pid)]);

      return pid;
    };

    const assertNothingStarted = (startProcess) => {
      const spawnIdle = () =>
        Scheduler.spawn(() => Scheduler.pause(() => null), []);

      const lastProcess = spawnIdle();
      startProcess();
      const nextProcess = spawnIdle();

      assert.strictEqual(
        nextProcess.pid.segments[0],
        lastProcess.pid.segments[0] + 1,
      );
    };

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns a reference, and sends the caller the PID of the new process", () => {
      const ref = request();

      assert.isTrue(Type.isReference(ref));

      const process = Scheduler.lookup(takeRepliedPid(ref));

      assert.strictEqual(process.status, "runnable");
      assert.isNull(process.links);
      assert.isNull(process.monitoredBy);

      Scheduler.run();

      assert.deepStrictEqual(process.result, Type.boolean(true));
      assert.deepStrictEqual(takeMessages(), []);
    });

    it("sends an error when the system flags leave max_heap_size below min_heap_size", () => {
      const system_flag = Erlang["system_flag/2"];

      system_flag(Type.atom("max_heap_size"), Type.integer(5000000));
      system_flag(Type.atom("min_heap_size"), Type.integer(5000000));

      const failedRef = request();

      assert.deepStrictEqual(takeMessages(), [
        errorReply(spawnReply, failedRef),
      ]);

      takeRepliedPid(request(option("max_heap_size", Type.integer(0))));
    });

    it("the reply option says which replies are sent", () => {
      for (const [value, isSentOnSuccess, isSentOnError] of [
        ["yes", true, true],
        ["no", false, false],
        ["error_only", false, true],
        ["success_only", true, false],
      ]) {
        const ref = request(reply(value), monitor);
        const messages = takeMessages();
        Scheduler.run();

        // The DOWN shows that the process was started also without a reply.
        const [downMessage] = takeMessages();
        const pid = Type.tupleGet(downMessage, 3);

        assert.deepStrictEqual(
          downMessage,
          down(Type.atom("DOWN"), ref, pid, normal),
          value,
        );

        assert.deepStrictEqual(
          messages,
          isSentOnSuccess ? [okReply(spawnReply, ref, pid)] : [],
          value,
        );

        // It counts on either side of the bad option.
        for (const options of [
          [reply(value), unknown],
          [unknown, reply(value)],
        ]) {
          const errorRef = request(...options);

          assert.isTrue(Type.isReference(errorRef), value);

          assert.deepStrictEqual(
            takeMessages(),
            isSentOnError ? [errorReply(spawnReply, errorRef)] : [],
            value,
          );
        }
      }
    });

    it("the reply_tag option replaces the first element of the reply", () => {
      for (const tag of [myTag, Type.tuple([Type.integer(1), args])]) {
        const ref = request(option("reply_tag", tag));
        const messages = takeMessages();
        const pid = Type.tupleGet(messages[0], 3);

        assert.isTrue(Type.isPid(pid));
        assert.deepStrictEqual(messages, [okReply(tag, ref, pid)]);

        for (const options of [
          [option("reply_tag", tag), unknown],
          [unknown, option("reply_tag", tag)],
        ]) {
          const errorRef = request(...options);

          assert.deepStrictEqual(takeMessages(), [errorReply(tag, errorRef)]);
        }
      }
    });

    it("the last reply and reply_tag options win", () => {
      assert.isTrue(Type.isReference(request(reply("yes"), reply("no"))));
      assert.deepStrictEqual(takeMessages(), []);

      takeRepliedPid(request(reply("no"), reply("yes")));

      const ref = request(
        option("reply_tag", Type.atom("a")),
        option("reply_tag", myTag),
      );

      const [message] = takeMessages();

      assert.deepStrictEqual(
        message,
        okReply(myTag, ref, Type.tupleGet(message, 3)),
      );
    });

    it("a bad reply value is a bad option, and leaves the reply setting as it was", () => {
      for (const badReply of [reply("a"), option("reply", Type.integer(1))]) {
        for (const [options, isSent] of [
          [[badReply], true],
          [[badReply, reply("no")], false],
          [[reply("no"), badReply], false],
          [[badReply, reply("error_only")], true],
          [[reply("error_only"), badReply], true],
          [[badReply, reply("success_only")], false],
          [[reply("success_only"), badReply], false],
        ]) {
          const ref = request(...options);

          assert.isTrue(Type.isReference(ref));

          assert.deepStrictEqual(
            takeMessages(),
            isSent ? [errorReply(spawnReply, ref)] : [],
          );
        }
      }
    });

    it("sends badopt for a bad option, and starts nothing", () => {
      for (const options of [
        [unknown],
        [unknown, link, monitor],
        [link, monitor, unknown],
        [option("link", Type.list([unknown]))],
        [option("monitor", Type.list([unknown]))],
        [option("priority", unknown)],
        [
          option("min_heap_size", Type.integer(1000)),
          option("max_heap_size", Type.integer(500)),
        ],
      ]) {
        assertNothingStarted(() => {
          const ref = request(...options);

          assert.deepStrictEqual(takeMessages(), [errorReply(spawnReply, ref)]);
        });

        assert.isNull(Scheduler.current().links);
        assert.isNull(Scheduler.current().monitors);
      }
    });

    it("links the new process before it runs, and its EXIT comes after the reply", () => {
      Scheduler.current().trapExit = true;

      const ref = spawnRequest(
        erlang,
        Type.atom("exit"),
        Type.list([boom]),
        Type.list([link]),
      );

      const pid = Type.tupleGet(Scheduler.current().mailbox.toArray()[0], 3);
      Scheduler.run();

      assert.deepStrictEqual(takeMessages(), [
        okReply(spawnReply, ref, pid),
        exit(pid, boom),
      ]);
    });

    it("monitors the new process with the request's reference, and its DOWN comes after the reply", () => {
      for (const [monitorOption, tag] of [
        [monitor, Type.atom("DOWN")],
        [option("monitor", Type.list([option("tag", myTag)])), myTag],
      ]) {
        const ref = request(monitorOption);
        const pid = Type.tupleGet(Scheduler.current().mailbox.toArray()[0], 3);

        assert.isNull(Scheduler.lookupAlias(ref));

        Scheduler.run();

        assert.deepStrictEqual(takeMessages(), [
          okReply(spawnReply, ref, pid),
          down(tag, ref, pid, normal),
        ]);
      }
    });

    it("with link and monitor gives the reply, the EXIT and the DOWN in this order", () => {
      Scheduler.current().trapExit = true;

      for (const options of [
        [link, monitor],
        [monitor, link],
      ]) {
        const ref = request(...options);
        const pid = Type.tupleGet(Scheduler.current().mailbox.toArray()[0], 3);
        Scheduler.run();

        assert.deepStrictEqual(takeMessages(), [
          okReply(spawnReply, ref, pid),
          exit(pid, normal),
          down(Type.atom("DOWN"), ref, pid, normal),
        ]);
      }
    });

    it("makes an alias of the caller with the request's reference, which the reply doesn't take away", () => {
      for (const [mode, isKept] of [
        ["explicit_unalias", true],
        ["demonitor", false],
        ["reply_demonitor", false],
      ]) {
        const alias = option("alias", Type.atom(mode));
        const ref = request(option("monitor", Type.list([alias])));

        takeRepliedPid(ref);

        assert.deepStrictEqual(
          Scheduler.lookupAlias(ref),
          {process: Scheduler.current(), mode, priority: false},
          mode,
        );

        Scheduler.run();
        takeMessages();

        assert.strictEqual(Scheduler.lookupAlias(ref) !== null, isKept, mode);
      }
    });

    it("priority puts the EXIT and the DOWN ahead of the messages, and not the reply", () => {
      const ordinary = Type.atom("ordinary");
      const priority = Type.list([Type.atom("priority")]);

      for (const [name, buildSignal] of [
        ["link", (_ref, pid) => exit(pid, normal)],
        ["monitor", (ref, pid) => down(Type.atom("DOWN"), ref, pid, normal)],
      ]) {
        Scheduler.reset();
        const parent = Scheduler.current();
        parent.trapExit = true;
        Scheduler.send(parent.pid, ordinary);

        const ref = request(option(name, priority));
        const pid = Type.tupleGet(parent.mailbox.toArray()[1], 3);
        Scheduler.run();

        assert.deepStrictEqual(
          takeMessages(),
          [buildSignal(ref, pid), ordinary, okReply(spawnReply, ref, pid)],
          name,
        );
      }
    });

    it("the other options become flags of the new process", () => {
      const ref = request(option("priority", Type.atom("high")));

      assert.deepStrictEqual(
        Scheduler.lookup(takeRepliedPid(ref)).flags,
        new Map([["priority", Type.atom("high")]]),
      );
    });

    it("returns badarg for a bad module, function or args, whatever the options are", () => {
      const improperList = Type.improperList([
        Type.integer(1),
        Type.integer(2),
      ]);

      for (const [module, fun, funArgs] of [
        [Type.integer(1), isAtom, args],
        [erlang, Type.integer(1), args],
        [erlang, isAtom, Type.integer(1)],
        [erlang, isAtom, improperList],
      ]) {
        for (const options of [
          Type.list(),
          Type.list([link, monitor]),
          Type.list([unknown]),
          Type.integer(1),
          improperList,
        ]) {
          assertNothingStarted(() => {
            assert.deepStrictEqual(
              spawnRequest(module, fun, funArgs, options),
              badarg,
            );
          });

          assert.deepStrictEqual(takeMessages(), []);
        }
      }
    });

    it("returns badopt for options that are not a proper list, also behind a bad option", () => {
      for (const options of [
        link,
        Type.improperList([link, monitor]),
        Type.improperList([unknown, monitor]),
        Type.improperList([option("link", unknown), monitor]),
      ]) {
        assertNothingStarted(() => {
          assert.deepStrictEqual(
            spawnRequest(erlang, isAtom, args, options),
            badopt,
          );
        });

        assert.deepStrictEqual(takeMessages(), []);
      }
    });

    // Client-only: the BEAM always has a scheduler.
    it("throws when the build doesn't ship the scheduler, also for invalid arguments", () => {
      ERTS.scheduler = null;

      for (const callArgs of [
        [erlang, isAtom, args, Type.list()],
        [Type.integer(1), isAtom, args, Type.list()],
        [erlang, isAtom, args, link],
      ]) {
        assert.throw(
          () => spawnRequest(...callArgs),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("suspend_process/2", () => {
    const suspendProcess = Erlang_Erts_Internal["suspend_process/2"];
    const asynchronous = Type.atom("asynchronous");
    const badarg = Type.atom("badarg");
    const badopt = Type.atom("badopt");
    const suspended = Type.atom("suspended");
    const unlessSuspending = Type.atom("unless_suspending");

    const otherCreationPid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
      0,
      0,
      ERTS.nodeTable.clientCreation + 1,
    ]);

    const remotePid = Type.pid("a@host", [5, 0, 7]);
    const tag = Type.list([Type.atom("t"), Type.float(1.5)]);
    const tagged = Type.tuple([asynchronous, tag]);

    const badOptions = [
      Type.atom("abc"),
      Type.tuple([asynchronous, tag]),
      Type.list([Type.atom("abc")]),
      Type.list([Type.integer(1)]),
      Type.list([Type.tuple([])]),
      Type.list([Type.tuple([asynchronous])]),
      Type.list([Type.tuple([asynchronous, tag, tag])]),
      Type.list([Type.tuple([unlessSuspending, tag])]),
      Type.list([Type.tuple([Type.atom("abc"), tag])]),
      Type.list([tagged, Type.atom("abc")]),
      Type.improperList([asynchronous, unlessSuspending]),
    ];

    const goodOptions = [
      [],
      [asynchronous],
      [tagged],
      [unlessSuspending],
      [unlessSuspending, tagged],
    ].map((options) => Type.list(options));

    const spawnIdle = () =>
      Scheduler.spawn(() => Scheduler.pause(() => null), []);

    const takeMessages = () => drainMailbox(Scheduler.current());

    // How many times the caller suspends the process.
    const suspendCount = (process) =>
      Scheduler.current().suspending?.get(process) ?? 0;

    function assertResult(pid, options, result, messages = []) {
      assert.deepStrictEqual(suspendProcess(pid, options), result);
      assert.deepStrictEqual(takeMessages(), messages);
    }

    function deadPid() {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();

      return process.pid;
    }

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("suspends the process once more on each call", () => {
      const process = spawnIdle();

      assertResult(process.pid, Type.list(), Type.boolean(true));
      assert.strictEqual(suspendCount(process), 1);

      assertResult(process.pid, Type.list(), Type.boolean(true));
      assert.strictEqual(suspendCount(process), 2);
    });

    it("asynchronous option", () => {
      const process = spawnIdle();
      const options = Type.list([asynchronous]);

      assertResult(process.pid, options, Type.boolean(true));
      assert.strictEqual(suspendCount(process), 1);
    });

    it("asynchronous option with a tag sends the caller a reply", () => {
      const process = spawnIdle();
      const reply = Type.tuple([tag, suspended]);

      for (const options of [
        [tagged],
        [asynchronous, tagged],
        [tagged, asynchronous],
      ]) {
        assertResult(process.pid, Type.list(options), Type.boolean(true), [
          reply,
        ]);
      }

      assert.strictEqual(suspendCount(process), 3);
      assert.deepStrictEqual(process.mailbox.toArray(), []);
    });

    it("the last tag wins", () => {
      const options = Type.list([
        Type.tuple([asynchronous, Type.atom("a")]),
        Type.tuple([asynchronous, Type.atom("b")]),
      ]);

      assertResult(spawnIdle().pid, options, Type.boolean(true), [
        Type.tuple([Type.atom("b"), suspended]),
      ]);
    });

    it("unless_suspending option, process that the caller doesn't suspend", () => {
      const process = spawnIdle();
      Scheduler.suspend(spawnIdle(), process);

      const options = Type.list([unlessSuspending]);

      assertResult(process.pid, options, Type.boolean(true));
      assert.strictEqual(suspendCount(process), 1);
    });

    it("unless_suspending option, process that the caller suspends", () => {
      const process = spawnIdle();
      suspendProcess(process.pid, Type.list());

      assertResult(
        process.pid,
        Type.list([unlessSuspending]),
        Type.boolean(false),
      );

      assertResult(
        process.pid,
        Type.list([unlessSuspending, tagged]),
        Type.boolean(false),
        [Type.tuple([tag, suspended])],
      );

      assert.strictEqual(suspendCount(process), 1);
    });

    it("process that has ended", () => {
      const pid = deadPid();

      assertResult(pid, Type.list(), badarg);
      assertResult(pid, Type.list([unlessSuspending]), badarg);
      assertResult(pid, Type.list([asynchronous]), Type.boolean(true));

      for (const options of [[tagged], [unlessSuspending, tagged]]) {
        assertResult(pid, Type.list(options), Type.boolean(true), [
          Type.tuple([tag, badarg]),
        ]);
      }

      assert.isNull(Scheduler.current().suspending);
    });

    it("bad options", () => {
      const process = spawnIdle();

      for (const options of badOptions) {
        assertResult(process.pid, options, badopt);
        assertResult(deadPid(), options, badopt);
      }

      assert.strictEqual(suspendCount(process), 0);
    });

    it("PID of the caller", () => {
      for (const options of [...goodOptions, ...badOptions]) {
        assertResult(ERTS.INIT_PID, options, badarg);
      }

      let isReached = false;

      Scheduler.spawn(() => {
        for (const options of [...goodOptions, ...badOptions]) {
          assertResult(Scheduler.current().pid, options, badarg);
        }

        isReached = true;

        return Scheduler.state.stack.pop();
      }, []);

      Scheduler.run();
      assert.isTrue(isReached);
    });

    it("process of the client's node from another creation", () => {
      for (const options of [...goodOptions, ...badOptions]) {
        assertResult(otherCreationPid, options, badarg);
      }
    });

    it("process of another node", () => {
      for (const options of [...goodOptions, ...badOptions]) {
        assertResult(remotePid, options, badarg);
      }
    });

    it("not a PID", () => {
      for (const options of [...goodOptions, ...badOptions]) {
        assertResult(Type.atom("a"), options, badarg);
      }
    });

    // Client-only: the BEAM always has a scheduler.
    it("throws when the build doesn't ship the scheduler, after checking the arguments", () => {
      const pid = spawnIdle().pid;
      ERTS.scheduler = null;

      assert.throw(
        () => suspendProcess(pid, Type.list()),
        HologramInterpreterError,
        "client processes need pausable execution, which is off",
      );

      assert.deepStrictEqual(
        suspendProcess(ERTS.INIT_PID, Type.list()),
        badarg,
      );
      assert.deepStrictEqual(suspendProcess(pid, Type.atom("abc")), badopt);
    });
  });

  describe("term_type/1", () => {
    const assertTermType = (term, expected) =>
      assert.deepStrictEqual(
        Erlang_Erts_Internal["term_type/1"](term),
        Type.atom(expected),
      );

    const buildMap = (size) =>
      Type.map(
        Array.from({length: size}, (_item, i) => [
          Type.integer(i),
          Type.integer(i),
        ]),
      );

    it("atom", () => {
      assertTermType(Type.atom("abc"), "atom");
    });

    it("small integer", () => {
      assertTermType(Type.integer(42), "fixnum");
    });

    it("highest small integer", () => {
      assertTermType(Type.integer(2n ** 59n - 1n), "fixnum");
    });

    it("lowest small integer", () => {
      assertTermType(Type.integer(-(2n ** 59n)), "fixnum");
    });

    it("lowest positive big integer", () => {
      assertTermType(Type.integer(2n ** 59n), "bignum");
    });

    it("highest negative big integer", () => {
      assertTermType(Type.integer(-(2n ** 59n) - 1n), "bignum");
    });

    it("float", () => {
      assertTermType(Type.float(1.5), "hfloat");
    });

    it("empty list", () => {
      assertTermType(Type.list(), "nil");
    });

    it("list", () => {
      assertTermType(Type.list([Type.integer(1)]), "list");
    });

    it("improper list", () => {
      assertTermType(
        Type.improperList([Type.integer(1), Type.integer(2)]),
        "list",
      );
    });

    it("empty tuple", () => {
      assertTermType(Type.tuple(), "tuple");
    });

    it("tuple", () => {
      assertTermType(Type.tuple([Type.integer(1)]), "tuple");
    });

    it("empty map", () => {
      assertTermType(Type.map(), "flatmap");
    });

    it("map of 32 keys", () => {
      assertTermType(buildMap(32), "flatmap");
    });

    it("map of 33 keys", () => {
      assertTermType(buildMap(33), "hashmap");
    });

    it("fun", () => {
      assertTermType(clauseFunFixture(0, [], contextFixture()), "fun");
    });

    it("external fun", () => {
      assertTermType(
        Type.functionCapture(":lists", "map", 2, contextFixture()),
        "export",
      );
    });

    it("empty binary", () => {
      assertTermType(Type.bitstring(""), "heap_binary");
    });

    it("bitstring that isn't a binary", () => {
      assertTermType(Type.bitstring([1, 0, 1]), "heap_binary");
    });

    it("bitstring of 512 bits", () => {
      assertTermType(Type.bitstring("a".repeat(64)), "heap_binary");
    });

    it("bitstring of 513 bits", () => {
      assertTermType(Type.bitstring(new Array(513).fill(0)), "sub_binary");
    });

    it("local pid", () => {
      assertTermType(
        Type.pid(ERTS.nodeTable.CLIENT_NODE, [
          5,
          0,
          ERTS.nodeTable.clientCreation,
        ]),
        "pid",
      );
    });

    it("pid of another node", () => {
      assertTermType(Type.pid("a@host", [5, 0, 7]), "external_pid");
    });

    it("pid of the client's node name and another creation", () => {
      assertTermType(
        Type.pid(ERTS.nodeTable.CLIENT_NODE, [
          5,
          0,
          ERTS.nodeTable.clientCreation + 1,
        ]),
        "external_pid",
      );
    });

    it("local port", () => {
      assertTermType(closedPort, "port");
    });

    it("port of another node", () => {
      assertTermType(remotePort, "external_port");
    });

    it("port of the client's node name and another creation", () => {
      assertTermType(
        Type.port(ERTS.nodeTable.CLIENT_NODE, [
          5,
          ERTS.nodeTable.clientCreation + 1,
        ]),
        "external_port",
      );
    });

    it("local reference", () => {
      assertTermType(
        Type.reference(
          ERTS.nodeTable.CLIENT_NODE,
          ERTS.nodeTable.clientCreation,
          [3, 2, 1],
        ),
        "reference",
      );
    });

    it("reference of another node", () => {
      assertTermType(
        Type.reference("a@host", 7, [3, 2, 1]),
        "external_reference",
      );
    });

    it("reference of the client's node name and another creation", () => {
      assertTermType(
        Type.reference(
          ERTS.nodeTable.CLIENT_NODE,
          ERTS.nodeTable.clientCreation + 1,
          [3, 2, 1],
        ),
        "external_reference",
      );
    });

    // Client-only: the BEAM crashes for a native record.
    it("throws for a native record", () => {
      assert.throw(
        () => Erlang_Erts_Internal["term_type/1"](nativeRecordFixture()),
        HologramInterpreterError,
        ":erts_internal.term_type/1 doesn't support native records",
      );
    });
  });

  describe("time_unit/0", () => {
    it("returns nanoseconds", () => {
      const result = Erlang_Erts_Internal["time_unit/0"]();

      assert.deepStrictEqual(result, Type.integer(1_000_000_000));
    });
  });
});
