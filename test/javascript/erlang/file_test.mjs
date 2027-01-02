"use strict";

import {File} from "node:buffer";
import {gunzipSync} from "node:zlib";

import {
  assert,
  assertBoxedError,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  contextFixture,
  DEEP_NESTING,
  deepTermFixture,
  defineRuntimeGlobals,
  droppedFile,
  droppedFolder,
  installOpfs,
  nativeRecordFixture,
  raiseWithFrames,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import CallStack from "../../../assets/js/erts/call_stack.mjs";
import DroppedFileRegistry from "../../../assets/js/dropped_file_registry.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Erlang_File from "../../../assets/js/erlang/file.mjs";
import Erlang_Lists from "../../../assets/js/erlang/lists.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/file_test.exs
// Always update both together.

describe("Erlang_File", () => {
  const MODIFIED_AT = Date.UTC(2026, 6, 1, 12, 30, 15, 999);

  const error = (reason) => Type.tuple([Type.atom("error"), Type.atom(reason)]);
  const ok = (value) => Type.tuple([Type.atom("ok"), value]);

  const assertMissing = async (path) =>
    assert.deepStrictEqual(
      await Erlang_File["read_file_info/1"](path),
      error("enoent"),
    );

  const assertExists = async (path) => {
    const result = await Erlang_File["read_file_info/1"](path);

    assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("ok"));
  };

  let originalStorage;

  beforeEach(() => {
    originalStorage = Object.getOwnPropertyDescriptor(navigator, "storage");

    installOpfs().files.set(
      "hologram_files",
      new Map([
        ["a.txt", "a"],
        [
          "dir",
          new Map([
            [
              "b.txt",
              new File([new Uint8Array([98, 0, 255])], "b.txt", {
                lastModified: MODIFIED_AT,
              }),
            ],
            ["ż", new Map()],
          ]),
        ],
        [
          "old.txt",
          new File(["old"], "old.txt", {
            lastModified: Date.UTC(1901, 11, 20),
          }),
        ],
        ["ż.txt", "z"],
      ]),
    );
  });

  afterEach(() => {
    ERTS.workingDirectory = "/$hologram/files";

    if (originalStorage) {
      Object.defineProperty(navigator, "storage", originalStorage);
    } else {
      delete navigator.storage;
    }
  });

  // Client-only: only a page has dropped files.
  describe("dropped files", () => {
    beforeEach(() => {
      DroppedFileRegistry.put(
        "id_1",
        droppedFile(new File(["note"], "notes.txt")),
      );

      DroppedFileRegistry.put(
        "id_2",
        droppedFolder("photos", [new File(["aa"], "a.png")]),
      );
    });

    afterEach(() => {
      DroppedFileRegistry.entries = new Map();
    });

    it("are read", async () => {
      const result = await Erlang_File["read_file/1"](
        Type.bitstring("/$hologram/drops/id_1/notes.txt"),
      );

      assert.deepStrictEqual(
        result,
        ok(Bitstring.fromBytes([110, 111, 116, 101])),
      );
    });

    it("are read inside a folder", async () => {
      const result = await Erlang_File["read_file/1"](
        Type.charlist("/$hologram/drops/id_2/photos/a.png"),
      );

      assert.deepStrictEqual(result, ok(Bitstring.fromBytes([97, 97])));
    });

    it("have a file_info record", async () => {
      const [status, info] = Type.tupleToArray(
        await Erlang_File["read_file_info/1"](
          Type.bitstring("/$hologram/drops/id_1/notes.txt"),
        ),
      );

      const [, size, type, access] = Type.tupleToArray(info);

      assert.deepStrictEqual(
        [status, size, type, access],
        [
          Type.atom("ok"),
          Type.integer(4),
          Type.atom("regular"),
          Type.atom("read"),
        ],
      );
    });
  });

  // Client-only: a private function of the port. The expected values come from io_lib:format("~w",
  // [term]) on the BEAM, with the outer list off.
  describe("_write_term/1", () => {
    const writeTerm = Erlang_File["_write_term/1"];

    const toCharData = (value) =>
      Array.isArray(value)
        ? Type.list(value.map(toCharData))
        : Type.integer(value);

    const cases = [
      ["atom", Type.atom("a"), [97]],
      [
        "atom to quote",
        Type.atom("Hello world"),
        [39, 72, 101, 108, 108, 111, 32, 119, 111, 114, 108, 100, 39],
      ],
      ["atom with a letter past U+007F", Type.atom("é"), [233]],
      [
        "atom with letters past U+00FF",
        Type.atom("aé😀"),
        [39, 97, 233, 92, 120, 123, 49, 70, 54, 48, 48, 125, 39],
      ],
      ["integer", Type.integer(-12), [45, 49, 50]],
      ["float", Type.float(1.5), [49, 46, 53]],
      ["empty list", Type.list(), [91, 93]],
      [
        "proper list, which is never written as text",
        Type.charlist("ab"),
        [91, [[57, 55], 44, [57, 56]], 93],
      ],
      [
        "nested list",
        Type.list([
          Type.integer(1),
          Type.list([Type.atom("a")]),
          Type.charlist("b"),
        ]),
        [91, [[49], 44, [91, [[97]], 93], 44, [91, [[57, 56]], 93]], 93],
      ],
      [
        "improper list",
        Type.improperList([Type.integer(1), Type.integer(2), Type.atom("b")]),
        [91, [[49], 44, [50], 124, [98]], 93],
      ],
      ["empty tuple", Type.tuple(), [123, 125]],
      [
        "tuple",
        Type.tuple([
          Type.atom("a"),
          Type.tuple([Type.integer(1)]),
          Type.charlist("é"),
        ]),
        [
          123,
          [[97], 44, [123, [[49]], 125], 44, [91, [[50, 51, 51]], 93]],
          125,
        ],
      ],
      ["empty map", Type.map(), [35, 123, 125]],
      [
        "map",
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.integer(2), Type.tuple([Type.atom("b")])],
        ]),
        [
          35,
          123,
          [
            [[50], [32, 61, 62, 32], [123, [[98]], 125]],
            44,
            [[97], [32, 61, 62, 32], [49]],
          ],
          125,
        ],
      ],
      ["empty bitstring", Type.bitstring(""), [60, 60, [], 62, 62]],
      [
        "bitstring of whole bytes",
        Bitstring.fromBytes([1, 22, 97]),
        [60, 60, [[49], 44, [50, 50], 44, [57, 55]], 62, 62],
      ],
      [
        "bitstring with bits left over",
        Bitstring.fromBytes([1, 0b10100000], 3),
        [60, 60, [[49], 44, [53], 58, [51]], 62, 62],
      ],
      [
        "bitstring of less than a byte",
        Bitstring.fromBytes([0b10100000], 3),
        [60, 60, [[53], 58, [51]], 62, 62],
      ],
      [
        "function capture",
        Type.functionCapture(":lists", "map", 2, contextFixture()),
        [102, 117, 110, 32, 108, 105, 115, 116, 115, 58, 109, 97, 112, 47, 50],
      ],
      [
        "pid",
        Type.pid(NodeTable.CLIENT_NODE, [94, 0, NodeTable.clientCreation]),
        [60, 48, 46, 57, 52, 46, 48, 62],
      ],
      [
        "native record",
        nativeRecordFixture([Type.integer(1), Type.tuple([Type.atom("a")])], {
          module: "w",
        }),
        [
          35,
          [119],
          58,
          [112, 111, 105, 110, 116],
          123,
          [
            [120],
            [32, 61, 32],
            [49],
            [44],
            [121],
            [32, 61, 32],
            [123, [[97]], 125],
          ],
          125,
        ],
      ],
      [
        "native record with names to quote",
        nativeRecordFixture([Type.integer(1), Type.list([Type.integer(2)])], {
          module: "w",
          name: "Foo",
          fieldNames: ["A", "é"],
        }),
        [
          35,
          [119],
          58,
          [39, 70, 111, 111, 39],
          123,
          [
            [39, 65, 39],
            [32, 61, 32],
            [49],
            [44],
            [233],
            [32, 61, 32],
            [91, [[50]], 93],
          ],
          125,
        ],
      ],
      [
        "native record with no fields",
        nativeRecordFixture([], {module: "w", name: "empty", fieldNames: []}),
        [35, [119], 58, [101, 109, 112, 116, 121], 123, [], 125],
      ],
    ];

    for (const [label, term, expected] of cases) {
      it(label, () => {
        assert.deepStrictEqual(writeTerm(term), toCharData(expected));
      });
    }

    // The text around the nested term at each level.
    const deepCases = {
      improperList: ["[", "|1]"],
      list: ["[", "]"],
      mapKey: ["#{", " => 1}"],
      mapValue: ["#{a => ", "}"],
      nativeRecord: ["#nr:point{x = ", ",y = 1}"],
      tuple: ["{", "}"],
    };

    for (const [shape, [before, after]] of Object.entries(deepCases)) {
      it(`deeply nested term, ${shape}`, () => {
        const result = writeTerm(deepTermFixture(shape));

        const text = Type.flattenedListToArray(result)
          .map((char) => String.fromCodePoint(Type.integerToNumber(char)))
          .join("");

        const expected =
          before.repeat(DEEP_NESTING) + "1" + after.repeat(DEEP_NESTING);

        // Not assert.equal(), as a failure would print both texts
        assert.isTrue(text === expected);
      });
    }
  });

  describe("format_error/1", () => {
    const format_error = Erlang_File["format_error/1"];

    const lineReason = (module, error) =>
      Type.tuple([Type.integer(1), Type.atom(module), error]);

    // The parts are strings, whose characters go into the list, and terms.
    const flatList = (...parts) =>
      Type.list(
        parts.flatMap((part) =>
          typeof part === "string"
            ? Type.listToArray(Type.charlist(part))
            : [part],
        ),
      );

    // The error is the text that aaa_bbb:format_error/1 gives.
    const assertText = (error, ...expected) => {
      assert.deepStrictEqual(
        format_error(lineReason("aaa_bbb", error)),
        flatList(Type.charlist("1"), ": ", ...expected),
      );
    };

    beforeEach(() => {
      Interpreter.defineErlangFunction(
        "aaa_bbb",
        "format_error",
        1,
        (text) => text,
      );
    });

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
    });

    it("badarg", () => {
      assert.deepStrictEqual(
        format_error(Type.atom("badarg")),
        Type.charlist("bad argument"),
      );
    });

    it("system_limit", () => {
      assert.deepStrictEqual(
        format_error(Type.atom("system_limit")),
        Type.charlist("a system limit was hit, probably not enough ports"),
      );
    });

    it("terminated", () => {
      assert.deepStrictEqual(
        format_error(Type.atom("terminated")),
        Type.charlist("the file server process is terminated"),
      );
    });

    it("script that returned no value", () => {
      assert.deepStrictEqual(
        format_error(lineReason("file", Type.atom("undefined_script"))),
        Type.charlist("no value returned from script"),
      );
    });

    it("failed evaluation, with the class", () => {
      const error = Type.tuple([
        Type.atom("error"),
        Type.atom("a"),
        Type.list(),
      ]);

      assert.deepStrictEqual(
        format_error(lineReason("file", error)),
        flatList(
          Type.charlist("1"),
          ": evaluation failed with reason ",
          Type.charlist("error"),
          ":",
          Type.charlist("a"),
          " and stacktrace ",
          Type.charlist("[]"),
        ),
      );
    });

    it("failed evaluation, without the class", () => {
      const error = Type.tuple([
        Type.tuple([Type.atom("a"), Type.integer(1)]),
        Type.list([Type.integer(2)]),
      ]);

      const reason = Type.tuple([Type.atom("x"), Type.atom("file"), error]);

      assert.deepStrictEqual(
        format_error(reason),
        flatList(
          Type.charlist("x"),
          ": evaluation failed with reason ",
          flatList(
            "{",
            flatList(Type.charlist("a"), ",", Type.charlist("1")),
            "}",
          ),
          " and stacktrace ",
          flatList("[", Type.list([Type.charlist("2")]), "]"),
        ),
      );
    });

    it("another reason of the file module", () => {
      assert.deepStrictEqual(
        format_error(lineReason("file", Type.atom("badarg"))),
        flatList(Type.charlist("1"), ": ", Type.charlist("bad argument")),
      );
    });

    it("module that gives a string", () => {
      assertText(Type.charlist("aż"), Type.charlist("aż"));
    });

    it("module that gives an empty string", () => {
      assertText(Type.list(), Type.list());
    });

    it("module that gives a binary", () => {
      assertText(Type.bitstring("aż"), Type.charlist("aż"));
    });

    it("module that gives a binary that isn't UTF-8", () => {
      assertText(
        Bitstring.fromBytes([97, 197]),
        Type.list([Type.integer(97), Type.integer(197)]),
      );
    });

    it("module that gives a nested list", () => {
      assertText(
        Type.list([
          Type.integer(97),
          Type.list([Type.bitstring("ż"), Type.charlist("c"), Type.list()]),
          Bitstring.fromBytes([200]),
        ]),
        Type.list([
          Type.integer(97),
          Type.list([Type.charlist("ż"), Type.charlist("c"), Type.list()]),
          Type.list([Type.integer(200)]),
        ]),
      );
    });

    it("module that gives an improper list with a binary tail", () => {
      assertText(
        Type.improperList([Type.integer(97), Type.bitstring("bż")]),
        Type.charlist("abż"),
      );

      assertText(
        Type.improperList([Type.integer(97), Bitstring.fromBytes([255])]),
        Type.list([Type.integer(97), Type.integer(255)]),
      );
    });

    it("module that gives a list with integers that aren't code points", () => {
      const text = Type.list([
        Type.integer(0x110000),
        Type.integer(0xd800),
        Type.integer(2n ** 70n),
      ]);

      assertText(text, text);
    });

    it("module that gives an atom", () => {
      assertText(Type.atom("aż"), "aż");
    });

    it("module that gives a deeply nested list", () => {
      let text = Type.charlist("a");

      for (let i = 0; i < DEEP_NESTING; i++) {
        text = Type.list([text]);
      }

      // Walked by hand, since deepStrictEqual() recurses
      let result = Type.listToArray(
        format_error(lineReason("aaa_bbb", text)),
      )[3];

      for (let i = 0; i < DEEP_NESTING; i++) {
        assert.equal(Type.listLength(result), 1);
        result = Type.listHead(result);
      }

      assert.deepStrictEqual(result, Type.charlist("a"));
    });

    it("module that gives a text that can't be printed", () => {
      const texts = [
        Type.integer(1),
        Type.float(1.5),
        Type.map(),
        Type.bitstring([0, 0, 1]),
        Type.list([Type.integer(-1)]),
        Type.list([Type.atom("a")]),
        Type.list([Type.list([Type.float(1.5)])]),
        Type.improperList([Type.integer(97), Type.integer(98)]),
        Type.improperList([Type.integer(97), Type.atom("b")]),
      ];

      for (const text of texts) {
        assertBoxedError(
          () => format_error(lineReason("aaa_bbb", text)),
          "ArgumentError",
          "argument error",
        );
      }
    });

    it("module that isn't loaded", () => {
      assertBoxedError(
        () => format_error(lineReason("nomod", Type.integer(1))),
        "UndefinedFunctionError",
        "function :nomod.format_error/1 is undefined (module :nomod is not available)",
      );
    });

    it("module that isn't an atom", () => {
      const reason = Type.tuple([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assertBoxedError(
        () => format_error(reason),
        "ArgumentError",
        "you attempted to apply a function on 2. Modules (the first argument of apply) must always be an atom",
      );
    });

    // Client-only: on the BEAM the frame is the one of io_lib:format/2.
    it("names itself in the trace of a text that can't be printed", () => {
      const reason = lineReason("aaa_bbb", Type.integer(1));

      const wrapper = Interpreter.defineErlangFunction(
        "aaa_bbb",
        "wrapped_format_error",
        1,
        format_error,
      );

      const error = raiseWithFrames(() => wrapper(reason));

      assert.deepStrictEqual(
        error.stacktrace.map((frame) => [frame.module, frame.function]),
        [["file", "format_error"]],
      );

      assert.deepStrictEqual(
        error.stacktrace[0].arityOrArgs,
        Type.list([reason]),
      );
    });

    // Client-only: the unit tests load no compiled code, so what the compiled function returns and
    // raises is covered by file_errors_test.exs in test/elixir/hologram/compiler/bytecode.
    describe("hand-over to the compiled erl_posix_msg:message/1", () => {
      const returned = Type.charlist("returned");
      let message, originalModule;

      beforeEach(() => {
        originalModule = globalThis.Erlang_Erl_Posix_Msg;
        message = sinon.stub().returns(returned);
        globalThis.Erlang_Erl_Posix_Msg = {"message/1": message};
      });

      afterEach(() => {
        CallStack.reset();

        if (originalModule === undefined) {
          delete globalThis.Erlang_Erl_Posix_Msg;
        } else {
          globalThis.Erlang_Erl_Posix_Msg = originalModule;
        }
      });

      for (const [name, reason] of [
        ["POSIX error", Type.atom("enoent")],
        ["atom that names a property of every object", Type.atom("toString")],
        ["string", Type.charlist("a")],
        ["2-tuple", Type.tuple([Type.integer(1), Type.integer(2)])],
        ["4-tuple", Type.tuple([1, 2, 3, 4].map((item) => Type.integer(item)))],
      ]) {
        it(name, () => {
          assert.equal(format_error(reason), returned);
          sinon.assert.calledOnceWithExactly(message, reason);
        });
      }

      it("hides the frame of file:format_error/1", () => {
        CallStack.reset();

        CallStack.push({
          module: "file",
          function: "format_error",
          arityOrArgs: 1,
          file: null,
          line: null,
          errorInfo: null,
        });

        format_error(Type.atom("enoent"));

        assert.isTrue(CallStack.peek().hidden);
      });
    });
  });

  describe("altname/1", () => {
    const altname = Erlang_File["altname/1"];

    it("path", async () => {
      const result = await altname(Type.bitstring("a.txt"));

      assert.deepStrictEqual(result, error("enotsup"));
    });

    it("empty path", async () => {
      const result = await altname(Type.bitstring(""));

      assert.deepStrictEqual(result, error("enotsup"));
    });

    it("term that can't be a path", async () => {
      const result = await altname(Type.integer(1));

      assert.deepStrictEqual(result, error("badarg"));
    });
  });

  // Client-only: the server has a process that does the command.
  describe("call/2", () => {
    const assertNotYetPorted = (command, args, expectedMessage) => {
      let thrown = null;

      try {
        Erlang_File["call/2"](Type.atom(command), Type.list(args));
      } catch (error) {
        thrown = error;
      }

      assert.isTrue(HologramInterpreterError.isUnported(thrown));

      assert.include(thrown.message, expectedMessage);
    };

    const path = Type.bitstring("a.txt");
    const modes = Type.list([Type.atom("read")]);

    it("open", () =>
      assertNotYetPorted(
        "open",
        [path, modes],
        "Function :file.open/2 is not yet ported for files opened without the :raw mode, as File.open/2",
      ));

    it("a command with the args of its function", () =>
      assertNotYetPorted(
        "rename",
        [path, path],
        "Function :file.rename/2 is not yet ported.",
      ));

    it("copy, which has the modes of both files too", () =>
      assertNotYetPorted(
        "copy",
        [path, modes, path, modes, Type.atom("infinity")],
        "Function :file.copy/3 is not yet ported.",
      ));
  });

  describe("del_dir/1", () => {
    const del_dir = Erlang_File["del_dir/1"];

    it("empty directory", async () => {
      const path = Type.bitstring("dir/ż");

      assert.deepStrictEqual(await del_dir(path), Type.atom("ok"));
      await assertMissing(path);
    });

    it("charlist path", async () => {
      const path = Type.charlist("dir/ż");

      assert.deepStrictEqual(await del_dir(path), Type.atom("ok"));
      await assertMissing(path);
    });

    const errors = [
      ["directory with entries", Type.bitstring("dir"), "eexist"],
      ["file", Type.bitstring("dir/b.txt"), "enotdir"],
      ["path that doesn't exist", Type.bitstring("dir/nonexistent"), "enoent"],
      ["path under a file", Type.bitstring("dir/b.txt/new"), "enotdir"],
      ["empty path", Type.bitstring(""), "enoent"],
      ["empty list path", Type.list(), "enoent"],
      ["binary with a null character", Type.bitstring("dir/ż\0"), "badarg"],
      ["term that can't be a path", Type.integer(1), "badarg"],
    ];

    for (const [label, path, reason] of errors) {
      it(label, async () => {
        assert.deepStrictEqual(await del_dir(path), error(reason));
      });
    }

    // Client-only: a server has no such place.
    it("path that can't be changed", async () => {
      const result = await del_dir(Type.bitstring("/$hologram/files"));

      assert.deepStrictEqual(result, error("erofs"));
    });
  });

  for (const name of ["delete/1", "delete/2"]) {
    describe(name, () => {
      // delete/2 without options does the same as delete/1.
      const remove = (path) =>
        Erlang_File[name](path, ...(name === "delete/2" ? [Type.list()] : []));

      it("file", async () => {
        const path = Type.bitstring("dir/b.txt");

        assert.deepStrictEqual(await remove(path), Type.atom("ok"));
        await assertMissing(path);
      });

      it("charlist path", async () => {
        const path = Type.charlist("dir/b.txt");

        assert.deepStrictEqual(await remove(path), Type.atom("ok"));
        await assertMissing(path);
      });

      const errors = [
        ["directory", Type.bitstring("dir/ż"), "eperm"],
        [
          "path that doesn't exist",
          Type.bitstring("dir/nonexistent"),
          "enoent",
        ],
        ["path under a file", Type.bitstring("dir/b.txt/new"), "enotdir"],
        ["empty path", Type.bitstring(""), "enoent"],
        ["empty list path", Type.list(), "enoent"],
        [
          "binary with a null character",
          Type.bitstring("dir/b.txt\0"),
          "badarg",
        ],
        ["term that can't be a path", Type.integer(1), "badarg"],
      ];

      for (const [label, path, reason] of errors) {
        it(label, async () => {
          assert.deepStrictEqual(await remove(path), error(reason));
        });
      }

      // Client-only: a server has no such place.
      it("path that can't be changed", async () => {
        const result = await remove(Type.bitstring("/$hologram/files"));

        assert.deepStrictEqual(result, error("erofs"));
      });
    });
  }

  describe("delete/2, options", () => {
    const remove = Erlang_File["delete/2"];
    const path = Type.bitstring("dir/b.txt");
    const raw = Type.atom("raw");

    it("raw option", async () => {
      const result = await remove(path, Type.list([raw]));

      assert.deepStrictEqual(result, Type.atom("ok"));
      await assertMissing(path);
    });

    it("unknown option", async () => {
      const result = await remove(path, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(result, Type.atom("ok"));
      await assertMissing(path);
    });

    it("error tuple in the options", async () => {
      const result = await remove(path, Type.list([raw, error("my_reason")]));

      assert.deepStrictEqual(result, error("my_reason"));
      await assertExists(path);
    });

    it("error tuple in the options, before a term that can't be a path", async () => {
      const result = await remove(
        Type.integer(1),
        Type.list([error("my_reason")]),
      );

      assert.deepStrictEqual(result, error("my_reason"));
    });

    it("error tuple in an improper list of options", async () => {
      const result = await remove(
        path,
        Type.improperList([error("my_reason"), raw]),
      );

      assert.deepStrictEqual(result, error("my_reason"));
    });

    it("term that can't be a path, raw option", async () => {
      const result = await remove(Type.integer(1), Type.list([raw]));

      assert.deepStrictEqual(result, error("badarg"));
    });

    it("options that aren't a list, before a term that can't be a path", () => {
      const wrongPath = Type.integer(1);

      assertBoxedError(
        () => remove(wrongPath, raw),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":file.delete/2", [wrongPath, raw]),
      );
    });

    it("improper list of options, before a term that can't be a path", () => {
      const tail = Type.integer(1);

      assertBoxedError(
        () => remove(Type.integer(1), Type.improperList([raw, tail])),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":file.check_args/1", [tail]),
      );
    });
  });

  describe("get_cwd/0", () => {
    it("working directory", () => {
      const result = Erlang_File["get_cwd/0"]();

      assert.deepStrictEqual(result, ok(Type.charlist("/$hologram/files")));
    });

    // Client-only: the BEAM would change the directory of the tests that run at the same time.
    it("working directory another call set", () => {
      ERTS.workingDirectory = "/$hologram/files/dir";
      const result = Erlang_File["get_cwd/0"]();

      assert.deepStrictEqual(result, ok(Type.charlist("/$hologram/files/dir")));
    });
  });

  describe("get_cwd/1", () => {
    const get_cwd = Erlang_File["get_cwd/1"];

    it("lowercase drive", () => {
      const result = get_cwd(Type.charlist("c:"));

      assert.deepStrictEqual(result, error("enotsup"));
    });

    it("uppercase drive", () => {
      const result = get_cwd(Type.charlist("C:"));

      assert.deepStrictEqual(result, error("enotsup"));
    });

    it("atom drive", () => {
      const result = get_cwd(Type.atom("c:"));

      assert.deepStrictEqual(result, error("enotsup"));
    });

    it("improper list drive with an atom tail", () => {
      const result = get_cwd(
        Type.improperList([Type.integer(99), Type.atom(":")]),
      );

      assert.deepStrictEqual(result, error("enotsup"));
    });

    it("drive that isn't a letter", () => {
      const result = get_cwd(Type.charlist("1:"));

      assert.deepStrictEqual(result, error("einval"));
    });

    it("drive with the number of a letter plus 65,536", () => {
      const result = get_cwd(
        Type.list([Type.integer(65536 + 99), Type.integer(58)]),
      );

      assert.deepStrictEqual(result, error("einval"));
    });

    it("letter without a colon", () => {
      const result = get_cwd(Type.charlist("cc"));

      assert.deepStrictEqual(result, error("einval"));
    });

    it("drive with a path", () => {
      const result = get_cwd(Type.charlist("c:/"));

      assert.deepStrictEqual(result, error("einval"));
    });

    it("list with integers that aren't characters", () => {
      const result = get_cwd(Type.list([Type.integer(-1), Type.integer(58)]));

      assert.deepStrictEqual(result, error("einval"));
    });

    it("empty list", () => {
      const result = get_cwd(Type.list());

      assert.deepStrictEqual(result, error("badarg"));
    });

    it("binary", () => {
      const result = get_cwd(Type.bitstring("c:"));

      assert.deepStrictEqual(result, error("badarg"));
    });

    it("term that can't be a path", () => {
      const result = get_cwd(Type.integer(1));

      assert.deepStrictEqual(result, error("badarg"));
    });
  });

  for (const name of ["list_dir/1", "list_dir_all/1"]) {
    describe(name, () => {
      const list = Erlang_File[name];

      it("directory", async () => {
        const result = await list(Type.bitstring("dir"));

        assert.deepStrictEqual(
          result,
          ok(Type.list([Type.charlist("b.txt"), Type.charlist("ż")])),
        );
      });

      it("empty directory", async () => {
        const result = await list(Type.bitstring("dir/ż"));

        assert.deepStrictEqual(result, ok(Type.list()));
      });

      it("file", async () => {
        const result = await list(Type.bitstring("a.txt"));

        assert.deepStrictEqual(result, error("enotdir"));
      });

      it("directory that doesn't exist", async () => {
        const result = await list(Type.bitstring("nonexistent"));

        assert.deepStrictEqual(result, error("enoent"));
      });

      it("empty path", async () => {
        const result = await list(Type.bitstring(""));

        assert.deepStrictEqual(result, error("enoent"));
      });

      it("term that can't be a path", async () => {
        const result = await list(Type.integer(1));

        assert.deepStrictEqual(result, error("badarg"));
      });
    });
  }

  describe("make_dir/1", () => {
    const make_dir = Erlang_File["make_dir/1"];

    it("new directory", async () => {
      const path = Type.bitstring("dir/new");

      assert.deepStrictEqual(await make_dir(path), Type.atom("ok"));

      assert.deepStrictEqual(
        await Erlang_File["list_dir/1"](path),
        ok(Type.list()),
      );
    });

    it("charlist path", async () => {
      const path = Type.charlist("dir/new");

      assert.deepStrictEqual(await make_dir(path), Type.atom("ok"));
      await assertExists(path);
    });

    const errors = [
      ["directory", Type.bitstring("dir"), "eexist"],
      ["file", Type.bitstring("dir/b.txt"), "eexist"],
      [
        "path in a directory that doesn't exist",
        Type.bitstring("dir/nonexistent/new"),
        "enoent",
      ],
      ["path under a file", Type.bitstring("dir/b.txt/new"), "enotdir"],
      ["empty path", Type.bitstring(""), "enoent"],
      ["empty list path", Type.list(), "enoent"],
      ["binary with a null character", Type.bitstring("dir/new\0"), "badarg"],
      ["term that can't be a path", Type.integer(1), "badarg"],
    ];

    for (const [label, path, reason] of errors) {
      it(label, async () => {
        assert.deepStrictEqual(await make_dir(path), error(reason));
      });
    }

    // Client-only: a server has no such place.
    it("path that can't be changed", async () => {
      const result = await make_dir(Type.bitstring("/$hologram/drops/new"));

      assert.deepStrictEqual(result, error("erofs"));
    });
  });

  for (const name of ["make_link/2", "make_symlink/2"]) {
    describe(name, () => {
      const makeLink = Erlang_File[name];
      const path = Type.bitstring("dir/b.txt");
      const link = Type.bitstring("dir/link");

      // Client-only: a server makes the link.
      it("new link", async () => {
        assert.deepStrictEqual(await makeLink(path, link), error("enotsup"));
        await assertMissing(link);
      });

      // Client-only: a server makes the link.
      it("charlist paths", async () => {
        const result = await makeLink(
          Type.charlist("dir/b.txt"),
          Type.charlist("dir/link"),
        );

        assert.deepStrictEqual(result, error("enotsup"));
      });

      const empty = Type.bitstring("");
      const wrong = Type.integer(1);

      const errors = [
        ["empty link path", path, empty, "enoent"],
        ["empty list link path", path, Type.list(), "enoent"],
        ["both paths empty", empty, empty, "enoent"],
        [
          "first path with a null character",
          Type.bitstring("dir/b.txt\0"),
          link,
          "badarg",
        ],
        [
          "link path with a null character",
          path,
          Type.bitstring("dir/link\0"),
          "badarg",
        ],
        ["first path that can't be a path", wrong, link, "badarg"],
        ["link path that can't be a path", path, wrong, "badarg"],
        [
          "first path that can't be a path, empty link path",
          wrong,
          empty,
          "badarg",
        ],
        [
          "empty first path, link path that can't be a path",
          empty,
          wrong,
          "badarg",
        ],
      ];

      for (const [label, firstPath, linkPath, reason] of errors) {
        it(label, async () => {
          assert.deepStrictEqual(
            await makeLink(firstPath, linkPath),
            error(reason),
          );
        });
      }

      const assertEmptyFirstPathError = async () =>
        assert.deepStrictEqual(await makeLink(empty, link), error("enoent"));

      if (name === "make_link/2") {
        it("empty first path", assertEmptyFirstPathError);
      } else {
        // Client-only: on the server macOS makes the link, and Linux gives enoent.
        it("empty first path", assertEmptyFirstPathError);
      }
    });
  }

  describe("native_name_encoding/0", () => {
    it("returns utf8", () => {
      const result = Erlang_File["native_name_encoding/0"]();
      assert.deepStrictEqual(result, Type.atom("utf8"));
    });
  });

  describe("read_file/1", () => {
    const read_file = Erlang_File["read_file/1"];

    const cases = [
      ["binary path", Type.bitstring("/$hologram/files/dir/b.txt")],
      ["charlist path", Type.charlist("dir/b.txt")],
      ["atom path", Type.atom("dir/b.txt")],
      [
        "deep list path",
        Type.list([
          Type.charlist("d"),
          Type.list([Type.atom("ir"), Type.charlist("/b")]),
          Type.atom(".txt"),
        ]),
      ],
      [
        "improper list path with an atom tail",
        Type.improperList([Type.atom("dir"), Type.atom("/b.txt")]),
      ],
    ];

    for (const [label, path] of cases) {
      it(label, async () => {
        const result = await read_file(path);

        assert.deepStrictEqual(result, ok(Bitstring.fromBytes([98, 0, 255])));
      });
    }

    it("path with a letter past U+007F", async () => {
      const result = await read_file(Type.charlist("ż.txt"));

      assert.deepStrictEqual(result, ok(Bitstring.fromBytes([122])));
    });

    it("deeply nested list path", async () => {
      let path = Type.atom("ż.txt");

      for (let i = 0; i < DEEP_NESTING; ++i) {
        path = Type.list([path]);
      }

      const result = await read_file(path);

      assert.deepStrictEqual(result, ok(Bitstring.fromBytes([122])));
    });

    it("directory", async () => {
      const result = await read_file(Type.bitstring("dir"));

      assert.deepStrictEqual(result, error("eisdir"));
    });

    it("path that doesn't exist", async () => {
      const result = await read_file(Type.bitstring("nonexistent"));

      assert.deepStrictEqual(result, error("enoent"));
    });

    it("empty path", async () => {
      const result = await read_file(Type.bitstring(""));

      assert.deepStrictEqual(result, error("enoent"));
    });

    it("binary with a null character", async () => {
      const result = await read_file(Type.bitstring("a.txt\0"));

      assert.deepStrictEqual(result, error("badarg"));
    });

    it("term that can't be a path", async () => {
      const result = await read_file(Type.integer(1));

      assert.deepStrictEqual(result, error("badarg"));
    });
  });

  describe("read_file/2", () => {
    const read_file = Erlang_File["read_file/2"];
    const path = Type.bitstring("a.txt");
    const raw = Type.atom("raw");

    it("no options", async () => {
      const result = await read_file(path, Type.list());

      assert.deepStrictEqual(result, ok(Bitstring.fromBytes([97])));
    });

    it("raw option", async () => {
      const result = await read_file(path, Type.list([raw]));

      assert.deepStrictEqual(result, ok(Bitstring.fromBytes([97])));
    });

    it("unknown option", async () => {
      const result = await read_file(path, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(result, ok(Bitstring.fromBytes([97])));
    });

    it("error tuple in the options, before a term that can't be a path", async () => {
      const result = await read_file(
        Type.integer(1),
        Type.list([raw, error("my_reason")]),
      );

      assert.deepStrictEqual(result, error("my_reason"));
    });

    it("term that can't be a path", async () => {
      const result = await read_file(Type.integer(1), Type.list([raw]));

      assert.deepStrictEqual(result, error("badarg"));
    });

    it("options that aren't a list", () => {
      assertBoxedError(
        () => read_file(path, raw),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":file.read_file/2", [path, raw]),
      );
    });

    it("improper list of options", () => {
      const tail = Type.integer(1);

      assertBoxedError(
        () => read_file(path, Type.improperList([raw, tail])),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":file.check_args/1", [tail]),
      );
    });
  });

  for (const functionName of ["read_file_info", "read_link_info"]) {
    const fileInfo = (size, type, time, mode) =>
      Type.tuple([
        Type.atom("file_info"),
        Type.integer(size),
        Type.atom(type),
        Type.atom("read_write"),
        time,
        time,
        time,
        Type.integer(mode),
        Type.integer(1),
        ...Array(5).fill(Type.integer(0)),
      ]);

    const dateTime = (date) =>
      Type.tuple([
        Type.tuple(
          [date.getFullYear(), date.getMonth() + 1, date.getDate()].map(
            Type.integer,
          ),
        ),
        Type.tuple(
          [date.getHours(), date.getMinutes(), date.getSeconds()].map(
            Type.integer,
          ),
        ),
      ]);

    // Worked out while a test runs, since the time zone can change after this file loads: on Windows,
    // the zone that an earlier test file sets can stay after it's done.
    const localTime = () => dateTime(new Date(MODIFIED_AT));

    const universalTime = Type.tuple([
      Type.tuple([2026, 7, 1].map(Type.integer)),
      Type.tuple([12, 30, 15].map(Type.integer)),
    ]);

    describe(`${functionName}/1`, () => {
      const read_info = Erlang_File[`${functionName}/1`];

      it("file", async () => {
        const result = await read_info(Type.bitstring("dir/b.txt"));

        assert.deepStrictEqual(
          result,
          ok(fileInfo(3, "regular", localTime(), 0o100644)),
        );
      });

      it("directory", async () => {
        const result = await read_info(Type.bitstring("dir"));

        assert.deepStrictEqual(
          result,
          ok(fileInfo(0, "directory", dateTime(new Date(0)), 0o40755)),
        );
      });

      it("binary path that doesn't exist", async () => {
        const result = await read_info(Type.bitstring("nonexistent_dir/file"));

        assert.deepStrictEqual(result, error("enoent"));
      });

      it("binary path that isn't valid UTF-8", async () => {
        const result = await read_info(Bitstring.fromBytes([255]));

        assert.deepStrictEqual(result, error("enoent"));
      });

      it("empty binary", async () => {
        const result = await read_info(Type.bitstring(""));

        assert.deepStrictEqual(result, error("enoent"));
      });

      it("empty list", async () => {
        const result = await read_info(Type.list());

        assert.deepStrictEqual(result, error("enoent"));
      });

      it("binary with a null character", async () => {
        const result = await read_info(Type.bitstring("a\0b"));

        assert.deepStrictEqual(result, error("badarg"));
      });

      it("term that can't be a path", async () => {
        const result = await read_info(Type.integer(1));

        assert.deepStrictEqual(result, error("badarg"));
      });
    });

    describe(`${functionName}/2`, () => {
      const read_info = Erlang_File[`${functionName}/2`];
      const path = Type.bitstring("dir/b.txt");
      const raw = Type.atom("raw");
      const time = Type.atom("time");

      const timeOption = (value) => Type.tuple([time, value]);

      const cases = [
        ["no options", [], localTime],
        ["local time", [timeOption(Type.atom("local"))], localTime],
        [
          "universal time",
          [timeOption(Type.atom("universal"))],
          () => universalTime,
        ],
        [
          "POSIX time",
          [timeOption(Type.atom("posix"))],
          () => Type.integer(Math.floor(MODIFIED_AT / 1000)),
        ],
        [
          "several time options, with others",
          [
            raw,
            Type.integer(1),
            timeOption(Type.atom("universal")),
            timeOption(Type.atom("posix")),
          ],
          () => universalTime,
        ],
      ];

      for (const [label, opts, expectedTime] of cases) {
        it(label, async () => {
          const result = await read_info(path, Type.list(opts));

          assert.deepStrictEqual(
            result,
            ok(fileInfo(3, "regular", expectedTime(), 0o100644)),
          );
        });
      }

      it("time before 1902", async () => {
        const oldPath = Type.bitstring("old.txt");
        const earliest = Date.UTC(1902, 0, 1);

        const expectedTimes = {
          local: dateTime(new Date(earliest)),
          posix: Type.integer(earliest / 1000),
          universal: Type.tuple([
            Type.tuple([1902, 1, 1].map(Type.integer)),
            Type.tuple([0, 0, 0].map(Type.integer)),
          ]),
        };

        for (const [type, expected] of Object.entries(expectedTimes)) {
          assert.deepStrictEqual(
            await read_info(oldPath, Type.list([timeOption(Type.atom(type))])),
            ok(fileInfo(3, "regular", expected, 0o100644)),
          );
        }
      });

      it("unknown time type", async () => {
        const opts = Type.list([timeOption(Type.atom("abc"))]);
        const result = await read_info(path, opts);

        assert.deepStrictEqual(result, error("badarg"));
      });

      it("time option without a type", async () => {
        const result = await read_info(path, Type.list([time]));

        assert.deepStrictEqual(result, error("badarg"));
      });

      it("unknown time type, for a path that doesn't exist", async () => {
        const result = await read_info(
          Type.bitstring("nonexistent"),
          Type.list([time]),
        );

        assert.deepStrictEqual(result, error("enoent"));
      });

      it("options that aren't a list, before a term that can't be a path", () => {
        assertBoxedError(
          () => read_info(Type.integer(1), raw),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(`:file.${functionName}/2`, [
            Type.integer(1),
            raw,
          ]),
        );
      });

      it("improper list of options", () => {
        assertBoxedError(
          () =>
            read_info(
              path,
              Type.improperList([Type.atom("a"), Type.atom("b")]),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a proper list"),
        );
      });

      it("improper list of options with a time option before its tail", async () => {
        const result = await read_info(
          path,
          Type.improperList([
            raw,
            timeOption(Type.atom("universal")),
            Type.atom("b"),
          ]),
        );

        assert.deepStrictEqual(
          result,
          ok(fileInfo(3, "regular", universalTime, 0o100644)),
        );
      });

      it("improper list of options with raw and no time option", () => {
        assertBoxedError(
          () => read_info(path, Type.improperList([raw, Type.atom("b")])),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":prim_file.proplist_get_value/3", [
            time,
            Type.atom("b"),
            Type.atom("local"),
          ]),
        );
      });

      it("improper list of options, with a term that can't be a path", async () => {
        const result = await read_info(
          Type.integer(1),
          Type.improperList([raw, Type.atom("b")]),
        );

        assert.deepStrictEqual(result, error("badarg"));
      });
    });
  }

  // Client-only: the test wraps the ports the way a bundle registers them. The BEAM's frames were
  // checked by hand.
  describe("traces of improper lists of options", () => {
    const member = Erlang_Lists["member/2"];
    const originals = {};

    // The runtime wraps each function, so that it has a frame.
    beforeEach(() => {
      for (const key of [
        "_check_args/1",
        "_read_info/3",
        "delete/2",
        "read_file/2",
        "read_file_info/2",
        "read_link_info/2",
        "write_file/3",
      ]) {
        const [name, arity] = key.split("/");
        originals[key] = Erlang_File[key];

        Erlang_File[key] = Interpreter.defineErlangFunction(
          "file",
          name,
          Number(arity),
          originals[key],
        );
      }

      Erlang_Lists["member/2"] = Interpreter.defineErlangFunction(
        "lists",
        "member",
        2,
        member,
      );
    });

    afterEach(() => {
      Object.assign(Erlang_File, originals);
      Erlang_Lists["member/2"] = member;
    });

    const cases = [
      ["delete/2", "raw", "file:check_args", "file:delete"],
      ["read_file/2", "raw", "file:check_args", "file:read_file"],
      ["read_file_info/2", "a", "lists:member", "file:read_file_info"],
      [
        "read_file_info/2",
        "raw",
        "prim_file:proplist_get_value",
        "prim_file:read_file_info",
      ],
      ["read_link_info/2", "a", "lists:member", "file:read_link_info"],
      [
        "read_link_info/2",
        "raw",
        "prim_file:proplist_get_value",
        "prim_file:read_link_info",
      ],
    ];

    for (const [key, option, ...frames] of cases) {
      it(`${key}, ${option} option`, () => {
        const opts = Type.improperList([Type.atom(option), Type.atom("b")]);

        const {stacktrace} = raiseWithFrames(() =>
          Erlang_File[key](Type.bitstring("a.txt"), opts),
        );

        assert.deepStrictEqual(
          stacktrace.map((frame) => `${frame.module}:${frame.function}`),
          frames,
        );
      });
    }

    // The modes that the BEAM opens the file with.
    const openModes = (...modes) =>
      Type.improperList([
        Type.atom("binary"),
        Type.atom("write"),
        ...modes.map((mode) => Type.atom(mode)),
      ]);

    const writeCases = [
      [
        ["append"],
        [
          Type.atom("raw"),
          Type.improperList([Type.atom("append"), Type.atom("b")]),
        ],
        ["lists:member/2", "file:write_file/3"],
      ],
      [
        ["raw"],
        [Type.atom("ram"), openModes("raw", "b")],
        ["lists:member/2", "file:open/2", "file:do_write_file/3"],
      ],
      [
        ["raw", "ram"],
        [Type.bitstring("a.txt"), openModes("raw", "ram", "b")],
        ["file:open/2", "file:do_write_file/3"],
      ],
    ];

    for (const [modes, args, frames] of writeCases) {
      it(`write_file/3, ${modes.join(" and ")}`, () => {
        const wrongModes = Type.improperList(
          [...modes, "b"].map((mode) => Type.atom(mode)),
        );

        const {stacktrace} = raiseWithFrames(() =>
          Erlang_File["write_file/3"](
            Type.bitstring("a.txt"),
            Type.bitstring("x"),
            wrongModes,
          ),
        );

        assert.deepStrictEqual(
          stacktrace.map(({module, function: name, arityOrArgs}) => {
            const arity = Type.isList(arityOrArgs)
              ? Type.listLength(arityOrArgs)
              : arityOrArgs;

            return `${module}:${name}/${arity}`;
          }),
          frames,
        );

        assert.deepStrictEqual(stacktrace[0].arityOrArgs, Type.list(args));
      });
    }
  });

  // Client-only: the BEAM gives the info of the open file.
  it("read_file_info/1 and read_file_info/2 with a file opened with the raw mode", () => {
    const file = Type.tuple([
      Type.atom("file_descriptor"),
      Type.atom("prim_file"),
      Type.map(),
    ]);

    for (const args of [[file], [file, Type.list()]]) {
      let thrown = null;

      try {
        Erlang_File[`read_file_info/${args.length}`](...args);
      } catch (error) {
        thrown = error;
      }

      assert.isTrue(HologramInterpreterError.isUnported(thrown));

      assert.include(
        thrown.message,
        `Function :file.read_file_info/${args.length} is not yet ported for an open file.`,
      );
    }
  });

  // Client-only: the BEAM asks the process for the info of the file it has open.
  it("read_file_info/1 with a PID", async () => {
    const result = await Erlang_File["read_file_info/1"](
      Type.pid("client@host", [0, 11, 112]),
    );

    assert.deepStrictEqual(result, error("badarg"));
  });

  for (const name of ["read_link/1", "read_link_all/1"]) {
    describe(name, () => {
      const read_link = Erlang_File[name];

      const cases = [
        ["binary path of a file", Type.bitstring("a.txt"), "einval"],
        ["charlist path of a file", Type.charlist("a.txt"), "einval"],
        ["atom path of a file", Type.atom("a.txt"), "einval"],
        [
          "deep list path of a file",
          Type.list([
            Type.charlist("a"),
            Type.list([Type.charlist(".t"), Type.atom("xt")]),
          ]),
          "einval",
        ],
        [
          "improper list path of a file, with an atom tail",
          Type.improperList([Type.atom("a"), Type.atom(".txt")]),
          "einval",
        ],
        [
          "binary path that isn't valid UTF-8",
          Bitstring.fromBytes([255]),
          "enoent",
        ],
        ["empty binary", Type.bitstring(""), "enoent"],
        ["empty list", Type.list(), "enoent"],
        ["binary with a null character", Type.bitstring("a\0b"), "badarg"],
        ["charlist with a null character", Type.charlist("a\0b"), "badarg"],
        ["atom with a null character", Type.atom("a\0b"), "badarg"],
        [
          "list with an integer that isn't a code point",
          Type.list([Type.integer(0xd800)]),
          "badarg",
        ],
        ["list with a binary", Type.list([Type.bitstring("a")]), "badarg"],
        [
          "improper list with an integer tail",
          Type.improperList([Type.integer(97), Type.integer(98)]),
          "badarg",
        ],
        ["bitstring that isn't a binary", Type.bitstring([1, 0, 1]), "badarg"],
        ["term that can't be a path", Type.integer(1), "badarg"],
      ];

      for (const [label, path, reason] of cases) {
        it(label, () => {
          assert.deepStrictEqual(read_link(path), error(reason));
        });
      }

      // Client-only: the BEAM gives enoent, while the client doesn't look.
      it("path that doesn't exist", () => {
        const result = read_link(Type.bitstring("nonexistent"));

        assert.deepStrictEqual(result, error("einval"));
      });
    });
  }

  describe("set_cwd/1", () => {
    const set_cwd = Erlang_File["set_cwd/1"];

    it("current directory", async () => {
      const result = await set_cwd(Type.bitstring("."));

      assert.deepStrictEqual(result, Type.atom("ok"));
    });

    // Client-only: the BEAM would change the directory of the tests that run at the same time.
    it("absolute path", async () => {
      const result = await set_cwd(Type.bitstring("/$hologram/files/dir/ż"));

      assert.deepStrictEqual(result, Type.atom("ok"));

      assert.deepStrictEqual(
        Erlang_File["get_cwd/0"](),
        ok(Type.charlist("/$hologram/files/dir/ż")),
      );
    });

    // Client-only: the BEAM would change the directory of the tests that run at the same time.
    it("relative path", async () => {
      await set_cwd(Type.bitstring("dir/ż"));

      const result = await set_cwd(Type.bitstring("../../dir"));

      assert.deepStrictEqual(result, Type.atom("ok"));

      assert.deepStrictEqual(
        Erlang_File["get_cwd/0"](),
        ok(Type.charlist("/$hologram/files/dir")),
      );
    });

    const errors = [
      ["file", Type.bitstring("a.txt"), "enotdir"],
      ["path that doesn't exist", Type.bitstring("nonexistent"), "enoent"],
      ["empty path", Type.bitstring(""), "enoent"],
      [
        "binary path that isn't valid UTF-8",
        Bitstring.fromBytes([255]),
        "no_translation",
      ],
      ["term that can't be a path", Type.integer(1), "badarg"],
    ];

    for (const [label, path, reason] of errors) {
      it(label, async () => {
        const result = await set_cwd(path);

        assert.deepStrictEqual(result, error(reason));

        assert.deepStrictEqual(
          Erlang_File["get_cwd/0"](),
          ok(Type.charlist("/$hologram/files")),
        );
      });
    }
  });

  describe("write_file/2", () => {
    const write_file = Erlang_File["write_file/2"];
    const path = Type.bitstring("dir/b.txt");

    const assertContent = async (writtenPath, bytes) =>
      assert.deepStrictEqual(
        await Erlang_File["read_file/1"](writtenPath),
        ok(Bitstring.fromBytes(bytes)),
      );

    it("new file", async () => {
      const newPath = Type.bitstring("dir/new.txt");

      const result = await write_file(
        newPath,
        Bitstring.fromBytes([120, 0, 255]),
      );

      assert.deepStrictEqual(result, Type.atom("ok"));
      await assertContent(newPath, [120, 0, 255]);
    });

    it("existing file", async () => {
      const result = await write_file(path, Type.bitstring("x"));

      assert.deepStrictEqual(result, Type.atom("ok"));
      await assertContent(path, [120]);
    });

    it("empty data", async () => {
      const result = await write_file(path, Type.bitstring(""));

      assert.deepStrictEqual(result, Type.atom("ok"));
      await assertContent(path, []);
    });

    it("iolist data", async () => {
      const data = Type.improperList([
        Type.integer(97),
        Type.list([Type.bitstring("bc"), Type.list([Type.integer(100)])]),
        Type.bitstring("e"),
      ]);

      const result = await write_file(path, data);

      assert.deepStrictEqual(result, Type.atom("ok"));
      await assertContent(path, [97, 98, 99, 100, 101]);
    });

    it("charlist path", async () => {
      const result = await write_file(
        Type.charlist("dir/new.txt"),
        Type.bitstring("x"),
      );

      assert.deepStrictEqual(result, Type.atom("ok"));
      await assertContent(Type.bitstring("dir/new.txt"), [120]);
    });

    const pathErrors = [
      ["directory", Type.bitstring("dir"), "eisdir"],
      [
        "path in a directory that doesn't exist",
        Type.bitstring("dir/nonexistent/new.txt"),
        "enoent",
      ],
      ["path under a file", Type.bitstring("dir/b.txt/new.txt"), "enotdir"],
      ["empty path", Type.bitstring(""), "enoent"],
      ["term that can't be a path", Type.integer(1), "badarg"],
    ];

    for (const [label, wrongPath, reason] of pathErrors) {
      it(label, async () => {
        const result = await write_file(wrongPath, Type.bitstring("x"));

        assert.deepStrictEqual(result, error(reason));
      });
    }

    const wrongData = [
      ["list that isn't iodata", Type.list([Type.integer(256)])],
      ["term that isn't iodata", Type.atom("abc")],
      ["bitstring that isn't a binary", Type.bitstring([1, 0, 1])],
    ];

    for (const [label, data] of wrongData) {
      it(label, async () => {
        const result = await write_file(path, data);

        assert.deepStrictEqual(result, error("badarg"));
        await assertContent(path, [98, 0, 255]);
      });
    }

    it("data that isn't iodata, before an empty path", async () => {
      const result = await write_file(Type.bitstring(""), Type.atom("abc"));

      assert.deepStrictEqual(result, error("badarg"));
    });

    // Client-only: a server has no such place.
    it("path that can't be changed", async () => {
      const result = await write_file(
        Type.bitstring("/$hologram/drops/new.txt"),
        Type.bitstring("x"),
      );

      assert.deepStrictEqual(result, error("erofs"));
    });
  });

  describe("write_file/3", () => {
    const write_file = Erlang_File["write_file/3"];
    const path = Type.bitstring("dir/b.txt");
    const newPath = Type.bitstring("dir/new.txt");
    const data = Type.bitstring("x");

    const modes = (...names) => Type.list(names.map((name) => Type.atom(name)));

    const assertContent = async (writtenPath, bytes) =>
      assert.deepStrictEqual(
        await Erlang_File["read_file/1"](writtenPath),
        ok(Bitstring.fromBytes(bytes)),
      );

    // The modes, then the content of an existing file afterwards, which was <<98, 0, 255>>.
    const writingModes = [
      ["no modes", modes(), [120]],
      ["append", modes("append"), [98, 0, 255, 120]],
      ["read", modes("read"), [120, 0, 255]],
      ["read and append", modes("read", "append"), [98, 0, 255, 120]],
      ["raw", modes("raw"), [120]],
      ["raw and append", modes("raw", "append"), [98, 0, 255, 120]],
      ["binary and write", modes("binary", "write"), [120]],
      [
        "modes that don't matter",
        modes("delayed_write", "read_ahead", "sync"),
        [120],
      ],
      [
        "terms that aren't modes",
        Type.list([
          Type.atom("abc"),
          Type.integer(1),
          Type.tuple([Type.atom("abc"), Type.integer(1)]),
        ]),
        [120],
      ],
      [
        "raw and an error tuple",
        Type.list([Type.atom("raw"), error("my_reason")]),
        [120],
      ],
      [
        "raw and an encoding",
        Type.list([
          Type.atom("raw"),
          Type.tuple([Type.atom("encoding"), Type.atom("abc")]),
        ]),
        [120],
      ],
    ];

    for (const [label, writingMode, content] of writingModes) {
      it(`${label}, existing file`, async () => {
        const result = await write_file(path, data, writingMode);

        assert.deepStrictEqual(result, Type.atom("ok"));
        await assertContent(path, content);
      });

      it(`${label}, new file`, async () => {
        const result = await write_file(newPath, data, writingMode);

        assert.deepStrictEqual(result, Type.atom("ok"));
        await assertContent(newPath, [120]);
      });
    }

    it("exclusive, new file", async () => {
      const result = await write_file(newPath, data, modes("exclusive"));

      assert.deepStrictEqual(result, Type.atom("ok"));
      await assertContent(newPath, [120]);
    });

    it("exclusive, existing file", async () => {
      const result = await write_file(path, data, modes("exclusive"));

      assert.deepStrictEqual(result, error("eexist"));
      await assertContent(path, [98, 0, 255]);
    });

    it("exclusive and append, existing file", async () => {
      const result = await write_file(path, data, modes("exclusive", "append"));

      assert.deepStrictEqual(result, error("eexist"));
      await assertContent(path, [98, 0, 255]);
    });

    it("iolist data", async () => {
      const iolist = Type.list([Type.integer(97), Type.bitstring("bc")]);
      const result = await write_file(path, iolist, modes("raw"));

      assert.deepStrictEqual(result, Type.atom("ok"));
      await assertContent(path, [97, 98, 99]);
    });

    it("directory mode", async () => {
      const result = await write_file(newPath, data, modes("directory"));

      assert.deepStrictEqual(result, error("einval"));
      await assertMissing(newPath);
    });

    it("directory mode, before an empty path", async () => {
      const result = await write_file(
        Type.bitstring(""),
        data,
        modes("directory"),
      );

      assert.deepStrictEqual(result, error("einval"));
    });

    it("directory mode, after a path with a null character", async () => {
      const result = await write_file(
        Type.bitstring("a\0"),
        data,
        modes("directory"),
      );

      assert.deepStrictEqual(result, error("badarg"));
    });

    for (const ramModes of [["ram"], ["ram", "read", "write", "binary"]]) {
      it(`nothing written with ${ramModes.join(", ")}`, async () => {
        const result = await write_file(newPath, data, modes(...ramModes));

        assert.deepStrictEqual(result, Type.atom("ok"));
        await assertMissing(newPath);
      });
    }

    it("ram, empty path", async () => {
      const result = await write_file(Type.bitstring(""), data, modes("ram"));

      assert.deepStrictEqual(result, Type.atom("ok"));
    });

    it("ram, path that isn't iodata", async () => {
      const result = await write_file(Type.atom("abc"), data, modes("ram"));

      assert.deepStrictEqual(result, error("badarg"));
    });

    it("ram with a mode it doesn't take", async () => {
      const result = await write_file(newPath, data, modes("ram", "append"));

      assert.deepStrictEqual(result, error("badarg"));
      await assertMissing(newPath);
    });

    it("ram and raw", () => {
      assertBoxedError(
        () => write_file(path, data, modes("ram", "raw")),
        "ArgumentError",
        "argument error",
      );
    });

    it("error tuple in the modes", async () => {
      const result = await write_file(
        Type.bitstring(""),
        data,
        Type.list([
          Type.tuple([Type.atom("encoding"), Type.atom("abc")]),
          error("my_reason"),
          error("other_reason"),
        ]),
      );

      assert.deepStrictEqual(result, error("my_reason"));
    });

    it("error tuple in the modes, after a term that can't be a path", async () => {
      const result = await write_file(
        Type.integer(1),
        data,
        Type.list([error("my_reason")]),
      );

      assert.deepStrictEqual(result, error("badarg"));
    });

    const pathErrors = [
      ["directory", Type.bitstring("dir"), "eisdir"],
      [
        "path in a directory that doesn't exist",
        Type.bitstring("dir/nonexistent/new.txt"),
        "enoent",
      ],
      ["empty path", Type.bitstring(""), "enoent"],
      ["term that can't be a path", Type.integer(1), "badarg"],
    ];

    for (const [label, wrongPath, reason] of pathErrors) {
      for (const mode of ["append", "raw"]) {
        it(`${label}, ${mode}`, async () => {
          const result = await write_file(wrongPath, data, modes(mode));

          assert.deepStrictEqual(result, error(reason));
        });
      }
    }

    it("directory, exclusive", async () => {
      const result = await write_file(
        Type.bitstring("dir"),
        data,
        modes("exclusive"),
      );

      assert.deepStrictEqual(result, error("eexist"));
    });

    for (const mode of ["append", "raw", "ram"]) {
      it(`term that isn't iodata, ${mode}`, async () => {
        const result = await write_file(path, Type.atom("abc"), modes(mode));

        assert.deepStrictEqual(result, error("badarg"));
        await assertContent(path, [98, 0, 255]);
      });
    }

    it("term that isn't iodata, before an error tuple in the modes", async () => {
      const result = await write_file(
        path,
        Type.atom("abc"),
        Type.list([error("my_reason")]),
      );

      assert.deepStrictEqual(result, error("badarg"));
    });

    it("modes that aren't a list, before a term that isn't iodata", () => {
      const args = [path, Type.atom("abc"), Type.atom("append")];

      assertBoxedError(
        () => write_file(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":file.write_file/3", args),
      );
    });

    it("improper list of modes, before a term that isn't iodata", () => {
      const wrongModes = Type.improperList([
        Type.atom("append"),
        Type.atom("abc"),
      ]);

      assertBoxedError(
        () => write_file(path, Type.atom("abc"), wrongModes),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a proper list"),
      );
    });

    it("improper list of modes with raw", () => {
      const wrongModes = Type.improperList([
        Type.atom("raw"),
        Type.atom("abc"),
      ]);

      assertBoxedError(
        () => write_file(path, data, wrongModes),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a proper list"),
      );
    });

    it("improper list of modes with raw, after a term that isn't iodata", async () => {
      const wrongModes = Type.improperList([
        Type.atom("raw"),
        Type.atom("abc"),
      ]);

      const result = await write_file(path, Type.atom("abc"), wrongModes);

      assert.deepStrictEqual(result, error("badarg"));
    });

    describe("encodings", () => {
      const text = Bitstring.fromBytes([97, 127, 128, 255]);
      const utf8 = [97, 127, 194, 128, 195, 191];
      const utf16 = [0, 97, 0, 127, 0, 128, 0, 255];
      const utf32 = [0, 0, 0, 97, 0, 0, 0, 127, 0, 0, 0, 128, 0, 0, 0, 255];

      const encoding = (value) => Type.tuple([Type.atom("encoding"), value]);

      const withByteOrder = (name, byteOrder) =>
        encoding(Type.tuple([Type.atom(name), Type.atom(byteOrder)]));

      const cases = [
        ["latin1 mode", [Type.atom("latin1")], [97, 127, 128, 255]],
        ["unicode mode", [Type.atom("unicode")], utf8],
        ["latin1", [encoding(Type.atom("latin1"))], [97, 127, 128, 255]],
        ["unicode", [encoding(Type.atom("unicode"))], utf8],
        ["utf8", [encoding(Type.atom("utf8"))], utf8],
        ["utf16", [encoding(Type.atom("utf16"))], utf16],
        ["big-endian utf16", [withByteOrder("utf16", "big")], utf16],
        [
          "little-endian utf16",
          [withByteOrder("utf16", "little")],
          [97, 0, 127, 0, 128, 0, 255, 0],
        ],
        ["utf32", [encoding(Type.atom("utf32"))], utf32],
        ["big-endian utf32", [withByteOrder("utf32", "big")], utf32],
        [
          "little-endian utf32",
          [withByteOrder("utf32", "little")],
          [97, 0, 0, 0, 127, 0, 0, 0, 128, 0, 0, 0, 255, 0, 0, 0],
        ],
        [
          "the last of many encodings",
          [Type.atom("unicode"), encoding(Type.atom("utf16"))],
          utf16,
        ],
        [
          "latin1 after another encoding",
          [encoding(Type.atom("utf16")), Type.atom("latin1")],
          [97, 127, 128, 255],
        ],
        [
          "an atom that is only an encoding, not a mode",
          [Type.atom("utf8")],
          [97, 127, 128, 255],
        ],
        [
          "raw, which ignores encodings",
          [Type.atom("raw"), Type.atom("unicode")],
          [97, 127, 128, 255],
        ],
      ];

      for (const [label, encodingModes, content] of cases) {
        it(label, async () => {
          const result = await write_file(path, text, Type.list(encodingModes));

          assert.deepStrictEqual(result, Type.atom("ok"));
          await assertContent(path, content);
        });
      }

      it("append", async () => {
        const result = await write_file(path, text, modes("unicode", "append"));

        assert.deepStrictEqual(result, Type.atom("ok"));
        await assertContent(path, [98, 0, 255, ...utf8]);
      });

      it("no data", async () => {
        const result = await write_file(
          path,
          Type.bitstring(""),
          Type.list([encoding(Type.atom("utf16"))]),
        );

        assert.deepStrictEqual(result, Type.atom("ok"));
        await assertContent(path, []);
      });

      const wrongEncodings = [
        ["unknown name", Type.atom("abc")],
        ["binary name", Type.bitstring("utf8")],
        [
          "unknown byte order",
          Type.tuple([Type.atom("utf16"), Type.atom("abc")]),
        ],
        [
          "byte order of utf8",
          Type.tuple([Type.atom("utf8"), Type.atom("big")]),
        ],
        [
          "tuple with three elements",
          Type.tuple([Type.atom("utf16"), Type.atom("big"), Type.integer(1)]),
        ],
      ];

      for (const [label, value] of wrongEncodings) {
        it(`wrong encoding, ${label}`, async () => {
          const result = await write_file(
            path,
            text,
            Type.list([encoding(value)]),
          );

          assert.deepStrictEqual(result, error("badarg"));
          await assertContent(path, [98, 0, 255]);
        });
      }

      it("wrong encoding, before a valid one", async () => {
        const result = await write_file(
          path,
          text,
          Type.list([encoding(Type.atom("abc")), Type.atom("unicode")]),
        );

        assert.deepStrictEqual(result, error("badarg"));
      });

      it("wrong encoding, before an empty path", async () => {
        const result = await write_file(
          Type.bitstring(""),
          text,
          Type.list([encoding(Type.atom("abc"))]),
        );

        assert.deepStrictEqual(result, error("badarg"));
      });
    });

    describe("compressed", () => {
      const zstd = (value) => Type.tuple([Type.atom("zstd"), value]);

      const assertUnzipped = async (writtenPath, bytes) => {
        const result = await Erlang_File["read_file/1"](writtenPath);
        const content = Bitstring.toBytes(Type.tupleGet(result, 1));

        assert.deepStrictEqual([...gunzipSync(content)], bytes);
      };

      const cases = [
        ["compressed", "x", modes("compressed"), [120]],
        ["raw", "x", modes("compressed", "raw"), [120]],
        ["exclusive", "x", modes("compressed", "exclusive"), [120]],
        ["no data", "", modes("compressed"), []],
      ];

      for (const [label, content, compressedModes, bytes] of cases) {
        it(`${label}, new file`, async () => {
          const result = await write_file(
            newPath,
            Type.bitstring(content),
            compressedModes,
          );

          assert.deepStrictEqual(result, Type.atom("ok"));
          await assertUnzipped(newPath, bytes);
        });
      }

      it("existing file", async () => {
        const result = await write_file(path, data, modes("compressed"));

        assert.deepStrictEqual(result, Type.atom("ok"));
        await assertUnzipped(path, [120]);
      });

      it("an encoding is applied first", async () => {
        const result = await write_file(
          path,
          Bitstring.fromBytes([233]),
          modes("compressed", "unicode"),
        );

        assert.deepStrictEqual(result, Type.atom("ok"));
        await assertUnzipped(path, [195, 169]);
      });

      const errors = [
        ["append", modes("compressed", "append"), "einval"],
        ["read", modes("compressed", "read"), "einval"],
        ["directory mode", modes("compressed", "directory"), "einval"],
        [
          "exclusive, existing file",
          modes("compressed", "exclusive"),
          "eexist",
        ],
        [
          "compressed twice",
          modes("compressed", "compressed"),
          "function_clause",
        ],
        ["compressed_one", modes("compressed_one"), "function_clause"],
        ["compressed_one, append", modes("compressed_one", "append"), "einval"],
        [
          "compressed_one, directory mode",
          modes("compressed_one", "directory"),
          "function_clause",
        ],
        [
          "compressed and zstd",
          Type.list([Type.atom("compressed"), zstd(Type.map())]),
          "function_clause",
        ],
        [
          "zstd, append",
          Type.list([zstd(Type.map()), Type.atom("append")]),
          "einval",
        ],
        [
          "zstd with parameters that aren't a map",
          Type.list([zstd(Type.integer(1))]),
          "badarg",
        ],
        [
          "compressed_one, after a wrong encoding",
          Type.list([
            Type.atom("compressed_one"),
            Type.tuple([Type.atom("encoding"), Type.atom("abc")]),
          ]),
          "badarg",
        ],
      ];

      for (const [label, wrongModes, reason] of errors) {
        it(label, async () => {
          const result = await write_file(path, data, wrongModes);

          assert.deepStrictEqual(result, error(reason));
          await assertContent(path, [98, 0, 255]);
        });
      }

      const wrongPaths = [
        ["empty path", Type.bitstring(""), modes("compressed"), "enoent"],
        [
          "append, before an empty path",
          Type.bitstring(""),
          modes("compressed", "append"),
          "einval",
        ],
        [
          "append, before a path with a null character",
          Type.bitstring("a\0"),
          modes("compressed", "append"),
          "einval",
        ],
        [
          "append, after a term that can't be a path",
          Type.integer(1),
          modes("compressed", "append"),
          "badarg",
        ],
        [
          "append and raw, before a term that can't be a path",
          Type.integer(1),
          modes("compressed", "append", "raw"),
          "einval",
        ],
      ];

      for (const [label, wrongPath, wrongModes, reason] of wrongPaths) {
        it(label, async () => {
          const result = await write_file(wrongPath, data, wrongModes);

          assert.deepStrictEqual(result, error(reason));
        });
      }
    });

    // Client-only: a server has no such place.
    it("path that can't be changed", async () => {
      const result = await write_file(
        Type.bitstring("/$hologram/drops/new.txt"),
        data,
        modes("append"),
      );

      assert.deepStrictEqual(result, error("erofs"));
    });

    // Client-only: the BEAM supports these modes.
    describe("modes that aren't ported", () => {
      const cases = [
        [
          "files compressed with zstd",
          Type.tuple([Type.atom("zstd"), Type.map()]),
        ],
      ];

      for (const [unportedCase, mode] of cases) {
        it(Interpreter.inspect(mode), () => {
          assert.throw(
            () => write_file(path, data, Type.list([mode])),
            HologramInterpreterError,
            `Function :file.write_file/3 is not yet ported for ${unportedCase}.`,
          );
        });
      }
    });
  });
});
