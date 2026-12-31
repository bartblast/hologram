"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  buildFunctionClauseErrorMsg,
  DEEP_NESTING,
  defineRuntimeGlobals,
} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import InspectAlgebra from "../../assets/js/inspect_algebra.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

const {concat, empty, flexGlue, glue, group, isSimple, nest} = InspectAlgebra;

const atom = Type.atom;
const text = Type.bitstring;

const EMPTY_BREAK = breakDoc("", "strict");
const FLEX_BREAK = breakDoc(" ", "flex");
const LINE = atom("doc_line");
const SPACE = breakDoc(" ", "strict");

// The end of the text is an empty document, as in the documents Elixir's concat/1 builds.
function all(...docs) {
  return docs.reduceRight((acc, doc) => concat(doc, acc), empty());
}

function breakDoc(breakText, mode) {
  return tagged("doc_break", text(breakText), atom(mode));
}

function collapse(max) {
  return tagged("doc_collapse", Type.integer(max));
}

function color(doc, colorText) {
  return tagged("doc_color", doc, text(colorText));
}

function fits(doc, mode) {
  return tagged("doc_fits", doc, atom(mode));
}

function force(doc) {
  return tagged("doc_force", doc);
}

function limit(doc, width) {
  return tagged("doc_limit", doc, boxWidth(width));
}

function groupAs(doc, mode) {
  return tagged("doc_group", doc, atom(mode));
}

function nestAs(doc, indent, mode) {
  return tagged(
    "doc_nest",
    doc,
    typeof indent === "string" ? atom(indent) : Type.integer(indent),
    atom(mode),
  );
}

function sizedText(content, length) {
  return tagged("doc_string", text(content), Type.integer(length));
}

function tagged(tag, ...fields) {
  return Type.tuple([atom(tag), ...fields]);
}

function boxWidth(width) {
  return width === Infinity ? atom("infinity") : Type.integer(width);
}

function format(doc, width) {
  return InspectAlgebra.format(doc, boxWidth(width));
}

function assertNoClause(doc, width, functionName) {
  assertBoxedError(
    () => format(doc, width),
    "FunctionClauseError",
    buildFunctionClauseErrorMsg(`Inspect.Algebra.${functionName}/4`),
  );
}

// The documents and the formatted texts in these tests are the ones Elixir's Inspect.Algebra gives.
describe("InspectAlgebra", () => {
  it("breakDoc()", () => {
    assert.deepStrictEqual(
      InspectAlgebra.breakDoc(" ", "flex"),
      Type.tuple([
        Type.atom("doc_break"),
        Type.bitstring(" "),
        Type.atom("flex"),
      ]),
    );
  });

  describe("colorDoc()", () => {
    const doc = text("a");
    const key = atom("atom");
    const port = "_format_ansi_fragment/1";

    const colorDoc = (syntaxColors, colorKey = key) =>
      InspectAlgebra.colorDoc(doc, colorKey, Type.keywordList(syntaxColors));

    // What Elixir's color_doc/3 gives.
    const colored = (codes, codesAfter) =>
      Type.improperList([color(doc, codes), color(empty(), codesAfter)]);

    it("returns the document as it is without a color for the key", () => {
      assert.strictEqual(colorDoc([]), doc);
      assert.strictEqual(colorDoc([[atom("number"), atom("red")]]), doc);
    });

    it("returns the document as it is for a nil or false color", () => {
      assert.strictEqual(colorDoc([[key, Type.nil()]]), doc);
      assert.strictEqual(colorDoc([[key, Type.boolean(false)]]), doc);
    });

    it("puts the document between the color and a reset", () => {
      assert.deepStrictEqual(
        colorDoc([[key, atom("red")]]),
        colored("\x1b[31m", "\x1b[0m"),
      );
    });

    it("takes a list of names and codes as a color", () => {
      const ansidata = Type.list([atom("bright"), text("\x1b[38;5;208m")]);

      assert.deepStrictEqual(
        colorDoc([[key, ansidata]]),
        colored("\x1b[1m\x1b[38;5;208m", "\x1b[0m"),
      );
    });

    it("uses the given reset", () => {
      const syntaxColors = [
        [key, atom("red")],
        [atom("reset"), atom("yellow")],
      ];

      assert.deepStrictEqual(
        colorDoc(syntaxColors),
        colored("\x1b[31m", "\x1b[33m"),
      );
    });

    it("doesn't read a nil reset as a missing one", () => {
      const syntaxColors = [
        [key, atom("red")],
        [atom("reset"), Type.nil()],
      ];

      assertBoxedError(
        () => colorDoc(syntaxColors),
        "ArgumentError",
        "invalid ANSI sequence specification: nil",
      );
    });

    it("raises for a key that isn't an atom", () => {
      const integerKey = Type.integer(1);

      assertBoxedError(
        () => colorDoc([], integerKey),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Keyword.get/3", [
          Type.list(),
          integerKey,
          Type.nil(),
        ]),
      );
    });

    describe("without the code that makes the colors", () => {
      const message =
        "inspect got the :syntax_colors option, but the code that makes the colors isn't in the browser, because the compiler found no client code that passes the option. Name the option in the code that runs in the browser, like in inspect(term, syntax_colors: colors).";

      const ioModule = globalThis.Erlang_Io;

      afterEach(() => {
        globalThis.Erlang_Io = ioModule;
      });

      it("raises UndefinedFunctionError when :io lacks the function", () => {
        const {[port]: _port, ...otherFunctions} = ioModule;
        globalThis.Erlang_Io = otherFunctions;

        assertBoxedError(
          () => colorDoc([[key, atom("red")]]),
          "UndefinedFunctionError",
          message,
        );
      });

      it("raises UndefinedFunctionError when there is no :io", () => {
        globalThis.Erlang_Io = undefined;

        assertBoxedError(
          () => colorDoc([[key, atom("red")]]),
          "UndefinedFunctionError",
          message,
        );
      });

      it("returns the document as it is without a color", () => {
        globalThis.Erlang_Io = undefined;

        assert.strictEqual(colorDoc([]), doc);
      });
    });
  });

  it("concat()", () => {
    assert.deepStrictEqual(
      concat(text("a"), text("b")),
      Type.improperList([text("a"), text("b")]),
    );
  });

  it("empty()", () => {
    assert.deepStrictEqual(empty(), Type.list());
  });

  it("flexGlue()", () => {
    assert.deepStrictEqual(
      flexGlue(text("a"), " ", text("b")),
      Type.improperList([
        text("a"),
        Type.tuple([Type.atom("doc_break"), text(" "), Type.atom("flex")]),
        text("b"),
      ]),
    );
  });

  describe("format()", () => {
    it("empty document", () => {
      assert.equal(format(empty(), 0), "");
      assert.equal(format(concat(empty(), text("a")), 0), "a");
    });

    it("text", () => {
      assert.equal(format(text("abc"), Infinity), "abc");
      assert.equal(format(text("abc"), 0), "abc");
    });

    it("concat", () => {
      const doc = concat(concat(text("a"), text("b")), text("c"));

      assert.equal(format(doc, 0), "abc");
    });

    it("breaks outside of a group", () => {
      // A flex break may break there, but a strict one doesn't
      assert.equal(format(glue(text("a"), " ", text("b")), 0), "a b");
      assert.equal(format(flexGlue(text("a"), " ", text("b")), 0), "a b");
    });

    it("strict breaks, which all break when the group doesn't fit", () => {
      const doc = group(glue(text("a"), " ", glue(text("b"), " ", text("c"))));

      assert.equal(format(doc, Infinity), "a b c");
      assert.equal(format(doc, 5), "a b c");
      assert.equal(format(doc, 4), "a\nb\nc");
    });

    it("flex breaks, which break only where the line ends", () => {
      const doc = group(
        flexGlue(text("a"), " ", flexGlue(text("b"), " ", text("c"))),
      );

      assert.equal(format(doc, Infinity), "a b c");
      assert.equal(format(doc, 5), "a b c");
      assert.equal(format(doc, 4), "a b\nc");
      assert.equal(format(doc, 2), "a\nb\nc");
    });

    it("break with an empty text", () => {
      const doc = group(glue(text("ab"), "", text("cd")));

      assert.equal(format(doc, 4), "abcd");
      assert.equal(format(doc, 3), "ab\ncd");
    });

    it("nest, which indents the lines that start in it", () => {
      const doc = group(
        glue(
          nest(
            glue(text("a"), " ", nest(glue(text("b"), " ", text("c")), 3)),
            2,
          ),
          " ",
          text("d"),
        ),
      );

      assert.equal(format(doc, 7), "a b c d");
      assert.equal(format(doc, 6), "a\n  b\n     c\nd");
    });

    it("nested group that fits in a group that doesn't", () => {
      const doc = group(
        glue(text("aaa"), " ", group(glue(text("b"), " ", text("c")))),
      );

      assert.equal(format(doc, 7), "aaa b c");
      assert.equal(format(doc, 6), "aaa\nb c");
      assert.equal(format(doc, 2), "aaa\nb\nc");
    });

    it("flex break before a group, which looks only as far as the group's end", () => {
      const inner = group(glue(text("bb"), " ", text("cc")));
      const doc = group(flexGlue(text("aa"), " ", concat(inner, text("dd"))));

      assert.equal(format(doc, 10), "aa bb ccdd");
      assert.equal(format(doc, 9), "aa\nbb ccdd");
    });

    it("flex break at the end of a group, with more after the group", () => {
      const inner = group(
        flexGlue(text("aaa"), " ", flexGlue(text("bbb"), " ", text("c"))),
      );

      const doc = group(glue(inner, " ", text("dddddd")));

      assert.equal(format(doc, 7), "aaa bbb\nc\ndddddd");
    });

    it("counts the UTF-8 bytes of texts", () => {
      for (const [char, byteCount] of [
        ["a", 1],
        ["\u007F", 1],
        ["\u0080", 2],
        ["é", 2],
        ["\u07FF", 2],
        ["\u0800", 3],
        ["全", 3],
        ["\uE000", 3],
        ["\uFFFF", 3],
        ["😀", 4],
      ]) {
        const doc = group(glue(text(char), " ", text(char)));
        const width = 2 * byteCount + 1;

        assert.equal(format(doc, width), `${char} ${char}`);
        assert.equal(format(doc, width - 1), `${char}\n${char}`);
      }
    });

    it("new line", () => {
      const doc = all(text("a"), LINE, text("b"));

      assert.equal(format(doc, Infinity), "a\nb");
      assert.equal(format(doc, 0), "a\nb");
      assert.equal(format(nest(doc, 2), Infinity), "a\n  b");
    });

    it("new line in a group, where each line has to fit", () => {
      const doc = group(
        all(
          text("a"),
          SPACE,
          text("b"),
          LINE,
          text("cccccc"),
          SPACE,
          text("d"),
        ),
      );

      assert.equal(format(doc, 8), "a b\ncccccc d");
      assert.equal(format(doc, 7), "a\nb\ncccccc\nd");
    });

    it("new line in a group, where the line after it has no breaks", () => {
      const doc = group(all(text("a"), SPACE, text("b"), LINE, text("cccccc")));

      assert.equal(format(doc, 3), "a b\ncccccc");
      assert.equal(format(doc, 2), "a\nb\ncccccc");
    });

    it("new line in a nested document in a group, which counts the indent", () => {
      const doc = group(
        nest(
          all(text("a"), SPACE, text("b"), LINE, text("cc"), SPACE, text("d")),
          3,
        ),
      );

      assert.equal(format(doc, 7), "a b\n   cc d");
      assert.equal(format(doc, 6), "a\n   b\n   cc\n   d");
    });

    it("text with a length of its own", () => {
      const doc = group(all(sizedText("全全", 2), SPACE, text("b")));

      assert.equal(format(doc, 4), "全全 b");
      assert.equal(format(doc, 3), "全全\nb");
    });

    it("color, which isn't counted", () => {
      const doc = group(
        all(
          color(all(text("a"), SPACE, text("b")), "<red>"),
          color(empty(), "<reset>"),
        ),
      );

      assert.equal(format(doc, 3), "<red>a b<reset>");
      assert.equal(format(doc, 2), "<red>a\nb<reset>");
    });

    it("color before a :cursor nest", () => {
      const doc = all(
        color(text("a"), "<red>"),
        nestAs(all(LINE, text("b")), "cursor", "always"),
      );

      assert.equal(format(doc, 80), "<red>a\n b");
      assert.equal(format(doc, Infinity), "<red>a\n b");
    });

    it("force, which never fits", () => {
      const doc = force(all(text("a"), SPACE, text("b")));

      assert.equal(format(doc, 0), "a b");
      assert.equal(format(group(doc), 80), "a\nb");
      assert.equal(format(group(doc), Infinity), "a b");
    });

    it("width too large for a JS number, which isn't infinite", () => {
      const width = 10n ** 400n;
      const doc = force(all(text("a"), SPACE, text("b")));

      assert.equal(format(group(doc), width), "a\nb");
      assert.equal(format(limit(group(doc), width), Infinity), "a\nb");
    });

    it("force in an optimistic group, which lets the group around it fit", () => {
      const inner = groupAs(
        force(all(text("b"), SPACE, text("c"))),
        "optimistic",
      );

      const doc = group(all(text("a"), SPACE, inner));

      assert.equal(format(doc, 80), "a b\nc");
    });

    it("normal group at the end of a group", () => {
      const inner = group(
        all(text("["), EMPTY_BREAK, text("bbbb"), EMPTY_BREAK, text("]")),
      );

      const doc = group(all(text("a"), SPACE, inner));

      assert.equal(format(doc, 8), "a [bbbb]");
      assert.equal(format(doc, 3), "a\n[\nbbbb\n]");
    });

    it("optimistic group, whose first break counts as the end of the line", () => {
      const content = all(
        text("["),
        EMPTY_BREAK,
        text("bbbb"),
        EMPTY_BREAK,
        text("]"),
      );

      for (const inner of [
        groupAs(content, "optimistic"),
        fits(group(content), "enabled"),
      ]) {
        const doc = group(all(text("a"), SPACE, inner));

        assert.equal(format(doc, 8), "a [bbbb]");
        assert.equal(format(doc, 3), "a [\nbbbb\n]");
        assert.equal(format(doc, 2), "a\n[\nbbbb\n]");
      }
    });

    it("optimistic group in a flat document, which has to fit with what comes after it", () => {
      const inner = all(text("a"), SPACE, text("b"));
      const rest = all(SPACE, text("cccc"));

      const normalDoc = all(group(inner), rest);
      const optimisticDoc = all(groupAs(inner, "optimistic"), rest);

      assert.equal(format(normalDoc, 7), "a b cccc");
      assert.equal(format(normalDoc, 2), "a\nb cccc");

      assert.equal(format(optimisticDoc, 8), "a b cccc");
      assert.equal(format(optimisticDoc, 7), "a\nb cccc");
    });

    it("pessimistic group, which has to fit whole, optimistic groups in it included", () => {
      const optimistic = groupAs(
        all(text("c"), SPACE, text("d")),
        "optimistic",
      );

      const pessimistic = groupAs(
        all(text("b"), SPACE, optimistic),
        "pessimistic",
      );

      const doc = group(all(text("a"), SPACE, pessimistic));

      assert.equal(format(doc, 7), "a b c d");
      assert.equal(format(doc, 6), "a\nb c d");
      assert.equal(format(doc, 4), "a\nb c\nd");
    });

    it("disabled fits, which wins over the enabled one in it", () => {
      const enabled = fits(all(text("b"), SPACE, text("cc")), "enabled");

      const doc = group(fits(all(text("a"), SPACE, enabled), "disabled"));

      assert.equal(format(doc, 6), "a b cc");
      assert.equal(format(doc, 5), "a\nb\ncc");
    });

    it("enabled fits, which fits up to its first break", () => {
      const doc = group(fits(all(text("a"), SPACE, text("b")), "enabled"));

      assert.equal(format(doc, 1), "a b");
    });

    it("inherit group, which breaks with the group around it", () => {
      const inner = groupAs(all(text("b"), SPACE, text("c")), "inherit");
      const doc = group(all(text("aaaa"), SPACE, inner));

      assert.equal(format(doc, 8), "aaaa b c");
      assert.equal(format(doc, 7), "aaaa\nb\nc");

      // In a flat document it's a normal group
      assert.equal(format(inner, 3), "b c");
      assert.equal(format(inner, 2), "b\nc");
    });

    it("flex break in an inherit group, which looks past the group's end", () => {
      const inner = all(text("b"), FLEX_BREAK, text("c"));

      const wrap = (innerGroup) =>
        group(
          all(text("aaaa"), SPACE, innerGroup, text("dd"), SPACE, text("e")),
        );

      const inheritDoc = wrap(groupAs(inner, "inherit"));

      assert.equal(format(inheritDoc, 5), "aaaa\nb cdd\ne");
      assert.equal(format(inheritDoc, 4), "aaaa\nb\ncdd\ne");
      assert.equal(format(wrap(group(inner)), 4), "aaaa\nb cdd\ne");
    });

    it("nest by :cursor", () => {
      const doc = group(
        all(
          text("ab "),
          nestAs(all(text("c"), SPACE, text("d")), "cursor", "always"),
        ),
      );

      assert.equal(format(doc, 6), "ab c d");
      assert.equal(format(doc, 5), "ab c\n   d");
    });

    it("nest by :cursor at an infinite width", () => {
      const doc = all(
        text("é "),
        nestAs(all(text("c"), LINE, text("d")), "cursor", "always"),
      );

      assert.equal(format(doc, Infinity), "é c\n   d");
    });

    it("nest by :cursor in a group, which counts the column as the indent", () => {
      const doc = group(
        nest(
          all(
            text("abc"),
            SPACE,
            nestAs(all(LINE, text("d"), SPACE, text("e")), "cursor", "always"),
          ),
          1,
        ),
      );

      assert.equal(format(doc, 7), "abc \n    d e");
      assert.equal(format(doc, 6), "abc\n \n d\n e");
    });

    it("nest by :reset", () => {
      const doc = group(
        nest(
          all(
            text("a"),
            SPACE,
            nestAs(all(text("b"), SPACE, text("c")), "reset", "always"),
            SPACE,
            text("d"),
          ),
          2,
        ),
      );

      assert.equal(format(doc, 3), "a\n  b\nc\n  d");
    });

    it(":break nest, which indents only in a group that breaks", () => {
      const brokenDoc = group(
        nestAs(all(text("a"), SPACE, text("b")), 2, "break"),
      );

      const flatDoc = nestAs(all(text("a"), LINE, text("b")), 2, "break");

      assert.equal(format(brokenDoc, 2), "a\n  b");
      assert.equal(format(flatDoc, 2), "a\nb");
    });

    it(":break nest in a group, whose indent isn't counted", () => {
      const wrap = (mode) =>
        group(
          all(
            text("a"),
            LINE,
            nestAs(all(LINE, text("b"), SPACE, text("c")), 5, mode),
          ),
        );

      assert.equal(format(wrap("break"), 3), "a\n\nb c");
      assert.equal(format(wrap("break"), 2), "a\n\n     b\n     c");
      assert.equal(format(wrap("always"), 8), "a\n\n     b c");
      assert.equal(format(wrap("always"), 7), "a\n\n     b\n     c");
    });

    it("document without a limit, which is flat", () => {
      const inner = group(all(text("aaa"), SPACE, text("bbb")));
      const doc = group(all(limit(inner, Infinity), SPACE, text("c")));

      assert.equal(format(doc, 9), "aaa bbb c");
      assert.equal(format(doc, 8), "aaa bbb\nc");
      assert.equal(format(doc, 2), "aaa bbb\nc");
    });

    it("document without a limit that ends in the middle of a line", () => {
      const doc = all(
        limit(text("aaaa"), Infinity),
        group(all(text(" b"), SPACE, text("c"))),
      );

      assert.equal(format(doc, 8), "aaaa b c");
      assert.equal(format(doc, 7), "aaaa b\nc");
    });

    it("finite limit, which stays the width after its document", () => {
      const doc = all(
        limit(group(all(text("a"), SPACE, text("b"))), 2),
        group(all(text("c"), SPACE, text("d"))),
      );

      assert.equal(format(doc, 80), "a\nbc\nd");
      assert.equal(format(doc, Infinity), "a\nbc\nd");
    });

    it("finite limit in a group", () => {
      const doc = group(
        all(limit(all(text("aa"), SPACE, text("b")), 3), text("c")),
      );

      assert.equal(format(doc, 80), "aa\nbc");
    });

    it("finite limit in the middle of a line at an infinite width", () => {
      const wrap = (width) =>
        all(
          text("aaaa"),
          limit(group(all(text("b"), SPACE, text("c"))), width),
        );

      assert.equal(format(wrap(7), Infinity), "aaaab c");
      assert.equal(format(wrap(6), Infinity), "aaaab\nc");
    });

    it("collapse, which leaves up to its count of new lines", () => {
      const doc = all(text("a"), collapse(2), LINE, LINE, LINE, text("b"));

      assert.equal(format(doc, 80), "a\n\nb");
    });

    it("collapse in a nested document", () => {
      const doc = nest(
        all(text("a"), collapse(2), LINE, text("b"), LINE, text("c")),
        2,
      );

      assert.equal(format(doc, 80), "a\n  b\n  c");
    });

    it("collapse with no new lines after it, which still indents", () => {
      const doc = nest(all(text("a"), collapse(2), text("b")), 2);

      assert.equal(format(doc, 80), "a  b");
    });

    it("collapse at the end", () => {
      assert.equal(format(all(text("a"), collapse(2)), 80), "a");
    });

    it("collapse of the new lines in a text", () => {
      const doc = all(text("a"), collapse(1), text("\n  \n b"));

      assert.equal(format(doc, 80), "a\nb");
    });

    it("collapse in a collapse", () => {
      const doc = all(
        text("a"),
        collapse(3),
        LINE,
        collapse(1),
        LINE,
        LINE,
        text("b"),
      );

      assert.equal(format(doc, 80), "a\n\nb");

      // The indent the inner one puts back isn't collapsed by the outer one
      assert.equal(format(nest(doc, 2), 80), "a\n\n    b");
    });

    it("collapse, after which the column is the indent", () => {
      const inGroup = nest(
        all(text("aaaa"), group(all(collapse(1), text("b"), SPACE, text("c")))),
        1,
      );

      const beforeGroup = nest(
        all(text("aaaa"), collapse(1), group(all(text("b"), SPACE, text("c")))),
        1,
      );

      for (const doc of [inGroup, beforeGroup]) {
        assert.equal(format(doc, 4), "aaaa b c");
        assert.equal(format(doc, 3), "aaaa b\n c");
      }
    });

    it("many collapses", () => {
      let doc = text("b");
      for (let i = 0; i < DEEP_NESTING; ++i) doc = all(collapse(1), LINE, doc);

      assert.equal(format(concat(text("a"), doc), 80), "a\nb");
    });

    it("deeply nested groups", () => {
      let doc = text("a");
      for (let i = 0; i < DEEP_NESTING; ++i) doc = group(doc);

      assert.equal(format(doc, Infinity), "a");
    });

    it("deeply nested documents in a group with a width", () => {
      let doc = glue(text("a"), " ", text("b"));

      for (let i = 0; i < DEEP_NESTING; ++i) {
        doc = i % 2 === 0 ? nest(doc, 0) : concat(doc, empty());
      }

      assert.equal(format(group(doc), 3), "a b");
      assert.equal(format(group(doc), 2), "a\nb");
    });

    it("raises FunctionClauseError if the width isn't :infinity or a non-negative integer", () => {
      for (const width of [
        Type.atom("abc"),
        Type.integer(-1),
        Type.float(1.5),
      ]) {
        assertBoxedError(
          () => InspectAlgebra.format(text("a"), width),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("Inspect.Algebra.format/2", [
            text("a"),
            width,
          ]),
        );
      }
    });

    it("raises FunctionClauseError of format/4 if a term with a document's tag isn't one", () => {
      for (const term of [
        tagged("doc_break"),
        tagged("doc_break", text("a")),
        tagged("doc_break", text("a"), atom("weird")),
        tagged("doc_collapse"),
        tagged("doc_color", text("a")),
        tagged("doc_cons", Type.integer(1), Type.integer(2)),
        tagged("doc_fits", text("a")),
        tagged("doc_force"),
        tagged("doc_group", text("a")),
        tagged("doc_limit", text("a")),
        tagged("doc_nest", text("a"), Type.integer(1)),
        tagged("doc_string", text("a")),
      ]) {
        assertNoClause(term, 80, "format");
      }
    });

    it("raises FunctionClauseError of the function that reaches a term that isn't a document", () => {
      for (const term of [
        Type.integer(1),
        atom("doc_break"),
        Type.bitstring([1, 0, 1]),
        Type.tuple(),
        Type.tuple([LINE]),
        tagged("doc_break", text("a")),
      ]) {
        const doc = concat(term, text("a"));

        assertNoClause(doc, 80, "format");
        assertNoClause(group(doc), 80, "fits?");
        assertNoClause(group(doc), Infinity, "format");
      }
    });

    it("raises FunctionClauseError for an unknown mode only where Elixir reads it", () => {
      const weirdBreak = tagged("doc_break", text("a"), atom("weird"));
      const weirdFits = fits(text("a"), "weird");

      assertNoClause(group(weirdBreak), 80, "format");
      assertNoClause(group(weirdFits), 80, "fits?");

      assert.equal(format(weirdFits, 80), "a");
      assert.equal(format(groupAs(weirdFits, "pessimistic"), Infinity), "a");
    });
  });

  describe("formatToIodata()", () => {
    const formatToIodata = (doc, width) =>
      InspectAlgebra.formatToIodata(doc, boxWidth(width));

    const invalid = (...bytes) => Bitstring.fromBytes(bytes);

    it("gives one binary without a collapse", () => {
      const doc = group(glue(text("a"), " ", text("b")));

      assert.deepStrictEqual(formatToIodata(doc, 80), text("a b"));
      assert.deepStrictEqual(formatToIodata(doc, 1), text("a\nb"));
      assert.deepStrictEqual(formatToIodata(empty(), 80), text(""));
    });

    it("gives a list of the pieces with a collapse", () => {
      const doc = all(text("a"), nest(collapse(1), 2), LINE, LINE, text("b"));

      assert.deepStrictEqual(
        formatToIodata(doc, 80),
        Type.list([text("a"), text("\n"), text("  "), text("b")]),
      );

      assert.deepStrictEqual(
        formatToIodata(collapse(1), 80),
        Type.list([text(""), text(""), text("")]),
      );
    });

    it("keeps the bytes of a text that isn't valid UTF-8", () => {
      assertBoxedStrictEqual(
        formatToIodata(invalid(0x61, 0xff, 0x80), 80),
        invalid(0x61, 0xff, 0x80),
      );

      // Next to a character of 4 bytes, whose UTF-16 units look like the escaped bytes
      assertBoxedStrictEqual(
        formatToIodata(all(text("😀"), invalid(0xf0), text("😀é")), 80),
        invalid(
          ...[0xf0, 0x9f, 0x98, 0x80, 0xf0],
          ...[0xf0, 0x9f, 0x98, 0x80, 0xc3, 0xa9],
        ),
      );

      // The parts of a character
      assertBoxedStrictEqual(
        formatToIodata(concat(invalid(0xc3), invalid(0xa9)), 80),
        text("é"),
      );

      const pieces = Type.listToArray(
        formatToIodata(all(invalid(0xff), collapse(1), text("a")), 80),
      );

      assert.equal(pieces.length, 4);
      assertBoxedStrictEqual(pieces[0], invalid(0xff));
      assert.deepStrictEqual(pieces[3], text("a"));
    });

    it("counts each byte of a text that isn't valid UTF-8 as one", () => {
      const doc = group(glue(invalid(0xff, 0xf0, 0x61), " ", text("b")));

      assertBoxedStrictEqual(
        formatToIodata(doc, 5),
        invalid(0xff, 0xf0, 0x61, 0x20, 0x62),
      );

      assertBoxedStrictEqual(
        formatToIodata(doc, 4),
        invalid(0xff, 0xf0, 0x61, 0x0a, 0x62),
      );
    });

    it("raises FunctionClauseError of format/2 if the term isn't a document", () => {
      for (const term of [
        Type.integer(1),
        atom("abc"),
        atom("doc_break"),
        Type.bitstring([1, 0, 1]),
        Type.map(),
        Type.tuple(),
        Type.tuple([LINE]),
        Type.tuple([Type.integer(1), text("a")]),
      ]) {
        assertBoxedError(
          () => formatToIodata(term, 80),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("Inspect.Algebra.format/2", [
            term,
            Type.integer(80),
          ]),
        );
      }
    });
  });

  it("glue()", () => {
    assert.deepStrictEqual(
      glue(text("a"), " ", text("b")),
      Type.improperList([
        text("a"),
        Type.tuple([Type.atom("doc_break"), text(" "), Type.atom("strict")]),
        text("b"),
      ]),
    );
  });

  it("group()", () => {
    assert.deepStrictEqual(
      group(text("a")),
      Type.tuple([Type.atom("doc_group"), text("a"), Type.atom("normal")]),
    );
  });

  it("isDoc()", () => {
    const docs = [
      text("a"),
      Type.list(),
      Type.list([Type.integer(1)]),
      Type.atom("doc_line"),
      InspectAlgebra.group(text("a")),
    ];

    const others = [
      Type.atom("abc"),
      Type.integer(1),
      Type.nil(),
      Type.bitstring([1, 0, 1]),
      Type.tuple([]),
      Type.tuple([Type.atom("abc"), text("a")]),
    ];

    for (const doc of docs) assert.isTrue(InspectAlgebra.isDoc(doc));
    for (const term of others) assert.isFalse(InspectAlgebra.isDoc(term));
  });

  it("isSimple()", () => {
    assert.isTrue(isSimple(empty()));
    assert.isTrue(isSimple(text("a")));
    assert.isTrue(isSimple(concat(concat(text("a"), empty()), text("b"))));

    assert.isTrue(isSimple(sizedText("a", 1)));
    assert.isTrue(isSimple(color(concat(text("a"), text("b")), "<red>")));

    assert.isFalse(isSimple(group(text("a"))));
    assert.isFalse(isSimple(color(group(text("a")), "<red>")));
    assert.isFalse(isSimple(force(text("a"))));
    assert.isFalse(isSimple(LINE));
    assert.isFalse(isSimple(tagged("doc_string", text("a"))));
    assert.isFalse(isSimple(nest(text("a"), 1)));
    assert.isFalse(isSimple(glue(text("a"), " ", text("b"))));
    assert.isFalse(isSimple(concat(text("a"), group(text("b")))));

    let doc = text("a");
    for (let i = 0; i < DEEP_NESTING; ++i) doc = concat(doc, text("b"));
    assert.isTrue(isSimple(doc));
  });

  it("nest()", () => {
    assert.deepStrictEqual(
      nest(text("a"), 2),
      Type.tuple([
        Type.atom("doc_nest"),
        text("a"),
        Type.integer(2),
        Type.atom("always"),
      ]),
    );
  });
});
