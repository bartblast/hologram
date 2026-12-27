"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  DEEP_NESTING,
  defineRuntimeGlobals,
} from "./support/helpers.mjs";

import InspectAlgebra from "../../assets/js/inspect_algebra.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

const {concat, empty, flexGlue, glue, group, isSimple, nest} = InspectAlgebra;

const text = Type.bitstring;

function format(doc, width) {
  return InspectAlgebra.format(
    doc,
    width === Infinity ? Type.atom("infinity") : Type.integer(width),
  );
}

// The documents and the formatted texts in these tests are the ones Elixir's Inspect.Algebra gives.
describe("InspectAlgebra", () => {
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

  it("isSimple()", () => {
    assert.isTrue(isSimple(empty()));
    assert.isTrue(isSimple(text("a")));
    assert.isTrue(isSimple(concat(concat(text("a"), empty()), text("b"))));

    assert.isFalse(isSimple(group(text("a"))));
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
