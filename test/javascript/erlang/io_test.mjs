"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  buildArgumentErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Io from "../../../assets/js/erlang/io.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import StandardDevices from "../../../assets/js/erts/standard_devices.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/io_test.exs
// Always update both together.

describe("Erlang_Io", () => {
  // Private, so it has no Elixir consistency test. IOANSITest in the differential tests compares it
  // with IO.ANSI.
  describe("_format_ansi_fragment/1", () => {
    const formatFragment = Erlang_Io["_format_ansi_fragment/1"];

    const atom = Type.atom;
    const bitstring = Type.bitstring;

    function assertInvalidName(ansidata, name) {
      assertBoxedError(
        () => formatFragment(ansidata),
        "ArgumentError",
        `invalid ANSI sequence specification: ${name}`,
      );
    }

    for (const [name, sequence] of [
      ["reset", "0m"],
      ["bright", "1m"],
      ["font_9", "19m"],
      ["red", "31m"],
      ["light_red", "91m"],
      ["white_background", "47m"],
      ["light_white_background", "107m"],
      ["clear", "2J"],
      ["home", "H"],
    ]) {
      it(`gives the escape sequence of ${name}`, () => {
        assertBoxedStrictEqual(
          formatFragment(atom(name)),
          bitstring(`\x1b[${sequence}`),
        );
      });
    }

    it("keeps chardata as it is", () => {
      assertBoxedStrictEqual(formatFragment(bitstring("ół")), bitstring("ół"));
      assertBoxedStrictEqual(formatFragment(Type.list()), bitstring(""));
    });

    it("keeps the order of the items in nested and improper lists", () => {
      const ansidata = Type.improperList([
        atom("red"),
        Type.list([
          bitstring("a"),
          Type.list(),
          Type.list([atom("bright"), Type.integer(98)]),
        ]),
        bitstring("c"),
        atom("reset"),
      ]);

      assertBoxedStrictEqual(
        formatFragment(ansidata),
        bitstring("\x1b[31ma\x1b[1mbc\x1b[0m"),
      );
    });

    it("raises ArgumentError for an unknown name", () => {
      assertInvalidName(atom("pink"), ":pink");
      assertInvalidName(Type.list([atom("red"), Type.nil()]), "nil");
      assertInvalidName(atom("constructor"), ":constructor");
      assertInvalidName(atom("__proto__"), ":__proto__");
    });

    it("raises ArgumentError for a term that isn't chardata", () => {
      for (const term of [Type.integer(256), Type.float(1.5), Type.map()]) {
        for (const ansidata of [term, Type.list([term])]) {
          assertBoxedError(
            () => formatFragment(ansidata),
            "ArgumentError",
            buildArgumentErrorMsg(1, "not an iodata term"),
          );
        }
      }
    });

    it("has the text built so far, nested as in IO.ANSI, in the error for such a term", () => {
      const ansidata = Type.list([atom("red"), Type.integer(256)]);

      // [[[] | "\e[31m"], 256]
      const expected = Type.list([
        Type.improperList([Type.list(), bitstring("\x1b[31m")]),
        Type.integer(256),
      ]);

      try {
        formatFragment(ansidata);
      } catch (error) {
        assertBoxedStrictEqual(
          error.stacktrace[0].arityOrArgs,
          Type.list([expected]),
        );
        return;
      }

      assert.fail("no error was raised");
    });
  });

  // Private, so it has no Elixir consistency test. The private ports it calls are tested through it.
  describe("_style_ansi_text/2", () => {
    const styleText = Erlang_Io["_style_ansi_text/2"];

    // The arguments of the console call for the text.
    function print(text) {
      return styleText(text, {}).args;
    }

    // The CSS of the text after the codes, or null when it's printed with no style.
    function cssOf(codes) {
      const [format, ...styles] = print(`\x1b[${codes}mx`);

      if (styles.length === 0) {
        assert.strictEqual(format, "x");
        return null;
      }

      assert.strictEqual(format, "%cx");
      assert.strictEqual(styles.length, 1);

      return styles[0];
    }

    const faint = (color) =>
      `color: color-mix(in srgb, ${color} 60%, transparent)`;

    for (const [name, codes, expected] of [
      ["bold", "1", "font-weight: bold"],
      ["faint", "2", faint("currentcolor")],
      ["faint with a color", "2;31", `color: #cd3131; ${faint("#cd3131")}`],
      ["italic", "3", "font-style: italic"],
      ["underline", "4", "text-decoration-line: underline"],
      ["blinking, which isn't shown", "5;6;25", null],
      ["reverse", "7", "color: Canvas; background-color: CanvasText"],
      [
        "reverse with colors",
        "7;31;42",
        "color: #0a9a5c; background-color: #cd3131",
      ],
      ["concealed", "8", "color: transparent"],
      ["concealed with a color", "8;2;31", "color: transparent"],
      ["strikethrough", "9", "text-decoration-line: line-through"],
      [
        "double underline",
        "21",
        "text-decoration-line: underline; text-decoration-style: double",
      ],
      [
        "underline and strikethrough",
        "4;9",
        "text-decoration-line: underline line-through",
      ],
      ["overline", "53", "text-decoration-line: overline"],
      [
        "all lines",
        "4;9;53",
        "text-decoration-line: underline overline line-through",
      ],
      ["foreground, first", "30", "color: #000000"],
      ["foreground, last", "37", "color: #aaaaaa"],
      ["background, first", "40", "background-color: #000000"],
      ["background, last", "47", "background-color: #aaaaaa"],
      ["bright foreground, first", "90", "color: #666666"],
      ["bright foreground, last", "97", "color: #ffffff"],
      ["bright background, first", "100", "background-color: #666666"],
      ["bright background, last", "107", "background-color: #ffffff"],
      ["indexed basic color", "38;5;1", "color: #cd3131"],
      ["indexed cube color, first", "38;5;16", "color: rgb(0, 0, 0)"],
      ["indexed cube color", "38;5;110", "color: rgb(135, 175, 215)"],
      ["indexed cube color, last", "38;5;231", "color: rgb(255, 255, 255)"],
      ["indexed gray, first", "48;5;232", "background-color: rgb(8, 8, 8)"],
      [
        "indexed gray, last",
        "48;5;255",
        "background-color: rgb(238, 238, 238)",
      ],
      ["RGB foreground", "38;2;1;2;3", "color: rgb(1, 2, 3)"],
      ["RGB background", "48;2;1;2;3", "background-color: rgb(1, 2, 3)"],
      [
        "codes after a color",
        "38;5;4;1;48;2;4;5;6;3",
        "color: #2472c8; background-color: rgb(4, 5, 6); font-weight: bold; font-style: italic",
      ],
      ["color index out of range", "38;5;256;1", "font-weight: bold"],
      ["RGB out of range", "38;2;1;2;256;1", "font-weight: bold"],
      ["cut off index", "38;5", null],
      ["cut off RGB", "38;2;1;2", null],
      ["unknown codes", "10;38:5:1;51;52;54;98;108;999", null],
    ]) {
      it(`shows ${name}`, () => {
        assert.strictEqual(cssOf(codes), expected);
      });
    }

    for (const [name, codes] of [
      ["everything", "1;2;3;4;7;8;9;31;42;53;0"],
      ["everything, with no code", "1;31;"],
      ["bold and faint", "1;2;22"],
      ["italic", "3;23"],
      ["underline", "4;24"],
      ["double underline", "21;24"],
      ["reverse", "7;27"],
      ["concealed", "8;28"],
      ["strikethrough", "9;29"],
      ["overline", "53;55"],
      ["foreground", "31;39"],
      ["background", "41;49"],
    ]) {
      it(`ends ${name}`, () => {
        assert.isNull(cssOf(codes));
      });
    }

    it("ends only what the code names", () => {
      assert.strictEqual(
        cssOf("1;3;31;41;39"),
        "background-color: #cd3131; font-weight: bold; font-style: italic",
      );
    });

    it("gives each part its style", () => {
      assert.deepStrictEqual(
        print("a \x1b[31mb\x1b[1mc\x1b[0m d\x1b[4me\x1b[m"),
        [
          "a %cb%cc%c d%ce",
          "color: #cd3131",
          "color: #cd3131; font-weight: bold",
          "",
          "text-decoration-line: underline",
        ],
      );
    });

    it("escapes percent signs in styled text", () => {
      assert.deepStrictEqual(print("5% %c\x1b[31m%%s%\x1b[0m%"), [
        "5%% %%c%c%%%%s%%%c%%",
        "color: #cd3131",
        "",
      ]);
    });

    it("prints text with no style as it is, as one argument", () => {
      assert.deepStrictEqual(print("5% %c %%"), ["5% %c %%"]);
      assert.deepStrictEqual(print("5%\x1b[0m %c\x1b[2J"), ["5% %c"]);
    });

    it("gives a text with a huge number of parts without styles", () => {
      const styled = styleText("\x1b[31ma\x1b[mb".repeat(5000), {});
      const plain = styleText("\x1b[31ma\x1b[mb".repeat(5001), {});

      assert.strictEqual(styled.args.length, 10_001);
      assert.deepStrictEqual(plain, {args: ["ab".repeat(5001)], style: {}});
    });

    it("starts in the given style and gives the one it ends in", () => {
      const first = styleText("\x1b[31;1ma", {});
      const second = styleText("b\x1b[39mc", first.style);

      assert.deepStrictEqual(first, {
        args: ["%ca", "color: #cd3131; font-weight: bold"],
        style: {foreground: "#cd3131", isBold: true},
      });

      assert.deepStrictEqual(second, {
        args: [
          "%cb%cc",
          "color: #cd3131; font-weight: bold",
          "font-weight: bold",
        ],
        style: {isBold: true},
      });

      assert.deepStrictEqual(styleText("\x1b[22m", second.style), {
        args: [""],
        style: {},
      });
    });

    for (const [name, sequence] of [
      ["a cursor move", "\x1b[2A"],
      ["a private mode", "\x1b[?25l"],
      ["a private sequence that ends in m", "\x1b[>4;1m"],
      ["a sequence with an intermediate character", "\x1b[1 m"],
      ["a sequence with no introducer", "\x1b7"],
      ["a charset", "\x1b(B"],
      ["a title that ends in BEL", "\x1b]0;title\x07"],
      ["a title that ends in ESC \\", "\x1b]0;tytuł\x1b\\"],
      ["the start of a title with no end", "\x1b]"],
    ]) {
      it(`drops ${name}`, () => {
        assert.deepStrictEqual(print(`a${sequence}b`), ["ab"]);
      });
    }

    it("drops an unfinished sequence, but not what follows it", () => {
      assert.deepStrictEqual(print("a\x1b"), ["a"]);
      assert.deepStrictEqual(print("a\x1b["), ["a"]);
      assert.deepStrictEqual(print("a\x1b[31"), ["a"]);
      assert.deepStrictEqual(print("a\x1b[31\nb"), ["a\nb"]);

      assert.deepStrictEqual(print("a\x1b[3\x1b[31mb"), [
        "a%cb",
        "color: #cd3131",
      ]);
    });
  });

  // A local function of :io, so it has no Elixir consistency test. Used only without pausable
  // execution, so these tests run without a scheduler.
  describe("execute_request/3", () => {
    const execute_request = Erlang_Io["execute_request/3"];

    const errorTag = Type.atom("my_error_tag");
    let writes;

    function execute(pid, request) {
      return execute_request(
        pid,
        Type.tuple([Type.boolean(false), request]),
        errorTag,
      );
    }

    function putChars(text) {
      return Type.tuple([
        Type.atom("put_chars"),
        Type.atom("unicode"),
        Type.bitstring(text),
      ]);
    }

    function taggedError(reason) {
      return Type.tuple([errorTag, Type.atom(reason)]);
    }

    beforeEach(() => {
      StandardDevices.reset();

      writes = [];
      StandardDevices.terminal = {write: (...args) => writes.push(args)};
    });

    afterEach(() => {
      StandardDevices.reset();
    });

    it("has the devices handle the request and gives their reply", () => {
      const ok = Type.atom("ok");

      assertBoxedStrictEqual(
        execute(StandardDevices.userPid, putChars("a")),
        ok,
      );

      assertBoxedStrictEqual(
        execute(StandardDevices.standardErrorPid, putChars("b")),
        ok,
      );

      assert.deepStrictEqual(writes, [
        ["a", "user"],
        ["b", "standard_error"],
      ]);
    });

    it("gives an error reply of the device as it is", () => {
      assertBoxedStrictEqual(
        execute(StandardDevices.userPid, Type.atom("my_request")),
        Type.tuple([Type.atom("error"), Type.atom("request")]),
      );
    });

    it("refuses the process itself", () => {
      assertBoxedStrictEqual(
        execute(ERTS.INIT_PID, putChars("a")),
        taggedError("calling_self"),
      );
    });

    it("tells that a process that isn't alive has terminated", () => {
      for (const pid of [
        Type.pid(NodeTable.CLIENT_NODE, [99, 0, NodeTable.clientCreation]),
        Type.pid("my_node@my_host", [1, 0, 0]),
        Type.pid(NodeTable.CLIENT_NODE, [1, 0, 1]),
      ]) {
        assertBoxedStrictEqual(
          execute(pid, putChars("a")),
          taggedError("terminated"),
        );
      }

      assert.deepStrictEqual(writes, []);
    });
  });

  describe("printable_range/0", () => {
    it("returns latin1", () => {
      const result = Erlang_Io["printable_range/0"]();

      assert.deepStrictEqual(result, Type.atom("latin1"));
    });
  });
});
