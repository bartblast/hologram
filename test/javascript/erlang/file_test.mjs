"use strict";

import {
  assert,
  assertBoxedError,
  contextFixture,
  DEEP_NESTING,
  deepTermFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
  raiseWithFrames,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import CallStack from "../../../assets/js/erts/call_stack.mjs";
import Erlang_File from "../../../assets/js/erlang/file.mjs";
import Erlang_Lists from "../../../assets/js/erlang/lists.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/file_test.exs
// Always update both together.

describe("Erlang_File", () => {
  // Private in the port, so there's no consistency test. The expected values come from
  // io_lib:format("~w", [term]) on the BEAM, with the outer list off.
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

        const text = Type.listToArray(Erlang_Lists["flatten/1"](result))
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

  describe("get_cwd/0", () => {
    // The client has no file system yet, so it has no working directory (#1532).
    it("working directory", () => {
      const result = Erlang_File["get_cwd/0"]();
      const expected = Type.tuple([Type.atom("error"), Type.atom("enoent")]);

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("native_name_encoding/0", () => {
    it("returns utf8", () => {
      const result = Erlang_File["native_name_encoding/0"]();
      assert.deepStrictEqual(result, Type.atom("utf8"));
    });
  });

  describe("read_file_info/1", () => {
    const read_file_info = Erlang_File["read_file_info/1"];

    const enoent = Type.tuple([Type.atom("error"), Type.atom("enoent")]);
    const badarg = Type.tuple([Type.atom("error"), Type.atom("badarg")]);

    it("binary path that doesn't exist", () => {
      const result = read_file_info(Type.bitstring("nonexistent_dir/file"));

      assert.deepStrictEqual(result, enoent);
    });

    it("charlist path that doesn't exist", () => {
      const result = read_file_info(Type.charlist("nonexistent_dir/file"));

      assert.deepStrictEqual(result, enoent);
    });

    it("atom path that doesn't exist", () => {
      const result = read_file_info(Type.atom("nonexistent_file"));

      assert.deepStrictEqual(result, enoent);
    });

    it("deep list path that doesn't exist", () => {
      const result = read_file_info(
        Type.list([
          Type.atom("nonexistent_"),
          Type.list([Type.charlist("fi"), Type.atom("le")]),
        ]),
      );

      assert.deepStrictEqual(result, enoent);
    });

    it("improper list path with an atom tail", () => {
      const result = read_file_info(
        Type.improperList([Type.atom("nonexistent_"), Type.atom("file")]),
      );

      assert.deepStrictEqual(result, enoent);
    });

    it("binary path that isn't valid UTF-8", () => {
      const result = read_file_info(Bitstring.fromBytes([255]));

      assert.deepStrictEqual(result, enoent);
    });

    it("empty binary", () => {
      const result = read_file_info(Type.bitstring(""));

      assert.deepStrictEqual(result, enoent);
    });

    it("empty list", () => {
      const result = read_file_info(Type.list());

      assert.deepStrictEqual(result, enoent);
    });

    it("binary with a null character", () => {
      const result = read_file_info(Type.bitstring("a\0b"));

      assert.deepStrictEqual(result, badarg);
    });

    it("charlist with a null character", () => {
      const result = read_file_info(Type.charlist("a\0b"));

      assert.deepStrictEqual(result, badarg);
    });

    it("atom with a null character", () => {
      const result = read_file_info(Type.atom("a\0b"));

      assert.deepStrictEqual(result, badarg);
    });

    it("list with an integer that isn't a code point", () => {
      const result = read_file_info(Type.list([Type.integer(0xd800)]));

      assert.deepStrictEqual(result, badarg);
    });

    it("list with a binary", () => {
      const result = read_file_info(Type.list([Type.bitstring("a")]));

      assert.deepStrictEqual(result, badarg);
    });

    it("improper list with an integer tail", () => {
      const result = read_file_info(
        Type.improperList([Type.integer(97), Type.integer(98)]),
      );

      assert.deepStrictEqual(result, badarg);
    });

    it("bitstring that isn't a binary", () => {
      const result = read_file_info(Type.bitstring([1, 0, 1]));

      assert.deepStrictEqual(result, badarg);
    });

    // Client-only, with no Elixir consistency twin - the BEAM asks the process for the info of the file
    // it has open.
    it("PID", () => {
      const result = read_file_info(Type.pid("client@host", [0, 11, 112]));

      assert.deepStrictEqual(result, badarg);
    });

    it("term that can't be a path", () => {
      const result = read_file_info(Type.integer(1));

      assert.deepStrictEqual(result, badarg);
    });
  });

  describe("read_link/1", () => {
    const read_link = Erlang_File["read_link/1"];

    const enoent = Type.tuple([Type.atom("error"), Type.atom("enoent")]);
    const badarg = Type.tuple([Type.atom("error"), Type.atom("badarg")]);

    it("binary path that doesn't exist", () => {
      const result = read_link(Type.bitstring("nonexistent_dir/link"));

      assert.deepStrictEqual(result, enoent);
    });

    it("charlist path that doesn't exist", () => {
      const result = read_link(Type.charlist("nonexistent_dir/link"));

      assert.deepStrictEqual(result, enoent);
    });

    it("atom path that doesn't exist", () => {
      const result = read_link(Type.atom("nonexistent_link"));

      assert.deepStrictEqual(result, enoent);
    });

    it("deep list path that doesn't exist", () => {
      const result = read_link(
        Type.list([
          Type.atom("nonexistent_"),
          Type.list([Type.charlist("li"), Type.atom("nk")]),
        ]),
      );

      assert.deepStrictEqual(result, enoent);
    });

    it("improper list path with an atom tail", () => {
      const result = read_link(
        Type.improperList([Type.atom("nonexistent_"), Type.atom("link")]),
      );

      assert.deepStrictEqual(result, enoent);
    });

    it("binary path that isn't valid UTF-8", () => {
      const result = read_link(Bitstring.fromBytes([255]));

      assert.deepStrictEqual(result, enoent);
    });

    it("empty binary", () => {
      const result = read_link(Type.bitstring(""));

      assert.deepStrictEqual(result, enoent);
    });

    it("empty list", () => {
      const result = read_link(Type.list());

      assert.deepStrictEqual(result, enoent);
    });

    it("binary with a null character", () => {
      const result = read_link(Type.bitstring("a\0b"));

      assert.deepStrictEqual(result, badarg);
    });

    it("charlist with a null character", () => {
      const result = read_link(Type.charlist("a\0b"));

      assert.deepStrictEqual(result, badarg);
    });

    it("atom with a null character", () => {
      const result = read_link(Type.atom("a\0b"));

      assert.deepStrictEqual(result, badarg);
    });

    it("list with an integer that isn't a code point", () => {
      const result = read_link(Type.list([Type.integer(0xd800)]));

      assert.deepStrictEqual(result, badarg);
    });

    it("list with a binary", () => {
      const result = read_link(Type.list([Type.bitstring("a")]));

      assert.deepStrictEqual(result, badarg);
    });

    it("improper list with an integer tail", () => {
      const result = read_link(
        Type.improperList([Type.integer(97), Type.integer(98)]),
      );

      assert.deepStrictEqual(result, badarg);
    });

    it("bitstring that isn't a binary", () => {
      const result = read_link(Type.bitstring([1, 0, 1]));

      assert.deepStrictEqual(result, badarg);
    });

    it("term that can't be a path", () => {
      const result = read_link(Type.integer(1));

      assert.deepStrictEqual(result, badarg);
    });
  });
});
