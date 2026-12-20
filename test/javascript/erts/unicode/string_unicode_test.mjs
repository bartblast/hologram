"use strict";

import {assert} from "../../support/helpers.mjs";
import {runsLiteral} from "../../support/unicode_runs.mjs";

import StringUnicode from "../../../../assets/js/erts/unicode/string_unicode.mjs";
import Type from "../../../../assets/js/type.mjs";

const noPairs = {p: [], h: [true, true]};
const nothing = runsLiteral([]);

// Returns the literal of a run of one character.
function run(codePoint, text) {
  return runsLiteral([[codePoint, codePoint, text]]);
}

// The fields with runs that the methods asking the browser need.
const runFields = [
  "canonical",
  "casefold",
  "category",
  "ccc",
  "compat",
  "lowercase",
  "titlecase",
  "unassigned",
  "uppercase",
];

// Builds the class with the given fields, and the other ones empty.
function build(fields) {
  return new StringUnicode({
    ...Object.fromEntries(runFields.map((name) => [name, nothing])),
    categories:
      "Cn other not_assigned,Cs other surrogate,Ll letter lowercase,Lu letter uppercase,Sm symbol math",
    compose: noPairs,
    ...fields,
  });
}

function assertFalse(term) {
  assert.strictEqual(term, Type.boolean(false));
}

// The term of a decomposition, given as [class, code point] pairs.
function decomposition(pairs) {
  return Type.list(pairs.map((pair) => Type.tuple(pair)));
}

// The term unicodeTable() gives. The tag is null for a character without a compatibility
// decomposition.
function tableTerm(ccc, canonical, tag, compat) {
  return Type.tuple([
    ccc,
    decomposition(canonical),
    tag === null
      ? Type.list()
      : Type.tuple([Type.atom(tag), decomposition(compat)]),
    Type.atom("lookup_category"),
  ]);
}

const browserOnly = build({});

describe("StringUnicode", () => {
  it("raises when a field the method needs is missing", () => {
    const withoutQuestion = new StringUnicode({unassigned: nothing});

    const withoutUnassigned = new StringUnicode({
      canonical: nothing,
      casefold: nothing,
      category: nothing,
      ccc: nothing,
      compat: nothing,
      compose: noPairs,
      lowercase: nothing,
      titlecase: nothing,
      uppercase: nothing,
    });

    for (const unicode of [withoutQuestion, withoutUnassigned]) {
      assert.throws(() => unicode.caseTable(0x61), TypeError);
      assert.throws(() => unicode.composePair(0x65, 0x0301), TypeError);
      assert.throws(() => unicode.lookupCategory(0x61), TypeError);
      assert.throws(() => unicode.unicodeTable(0x61), TypeError);
      assert.throws(() => unicode.is("is_control", 0x61), TypeError);
    }
  });

  it("forgets the terms of a lookup when it remembers too many", () => {
    const unicode = build({});
    const term = unicode.caseTable(0x61);
    const otherLookupTerm = unicode.unicodeTable(0x61);

    for (let i = 1; i < 0x4000; i++) {
      unicode.caseTable(0x4e00 + i);
    }

    assert.strictEqual(unicode.caseTable(0x61), term);

    unicode.caseTable(0x4e00);
    const newTerm = unicode.caseTable(0x61);

    assert.notStrictEqual(newTerm, term);
    assert.deepStrictEqual(newTerm, term);
    assert.strictEqual(unicode.unicodeTable(0x61), otherLookupTerm);
  });

  describe("caseTable()", () => {
    it("needs only the case fields and the unassigned characters", () => {
      const unicode = new StringUnicode({
        casefold: nothing,
        lowercase: nothing,
        titlecase: nothing,
        unassigned: nothing,
        uppercase: nothing,
      });

      assert.deepStrictEqual(
        unicode.caseTable(0x41),
        Type.tuple([0x41, 0x61, 0x41, 0x61]),
      );
    });

    it("gives the browser's answer for a character that isn't listed", () => {
      const unicode = build({
        unassigned: run(0x62, ""),
        uppercase: run(0x62, "0"),
      });

      assert.deepStrictEqual(
        unicode.caseTable(0x61),
        Type.tuple([0x41, 0x61, 0x41, 0x61]),
      );
    });

    it("gives a list for a longer mapping", () => {
      assert.deepStrictEqual(
        browserOnly.caseTable(0x00df),
        Type.tuple([
          Type.list([0x53, 0x53]),
          0x00df,
          Type.list([0x53, 0x53]),
          Type.list([0x73, 0x73]),
        ]),
      );
    });

    it("maps an unassigned character to itself", () => {
      const unicode = build({unassigned: run(0x61, "")});

      assert.deepStrictEqual(
        unicode.caseTable(0x61),
        Type.tuple([0x61, 0x61, 0x61, 0x61]),
      );
    });

    it("gives each field's listed answer first", () => {
      const unicode = build({
        casefold: run(0x61, "4"),
        lowercase: run(0x61, "2"),
        titlecase: run(0x61, "3,-1"),
        unassigned: run(0x61, ""),
        uppercase: run(0x61, "1"),
      });

      assert.deepStrictEqual(
        unicode.caseTable(0x61),
        Type.tuple([0x62, 0x63, Type.list([0x64, 0x60]), 0x65]),
      );
    });

    it("maps a character to itself when the browser maps it to an unassigned one", () => {
      const withoutLowercase = build({unassigned: run(0x61, "")});

      assert.deepStrictEqual(
        withoutLowercase.caseTable(0x41),
        Type.tuple([0x41, 0x41, 0x41, 0x41]),
      );

      const withoutUppercase = build({unassigned: run(0x41, "")});

      assert.deepStrictEqual(
        withoutUppercase.caseTable(0x61),
        Type.tuple([0x61, 0x61, 0x61, 0x61]),
      );
    });

    it("maps a surrogate to itself", () => {
      assert.deepStrictEqual(
        browserOnly.caseTable(0xd800),
        Type.tuple([0xd800, 0xd800, 0xd800, 0xd800]),
      );
    });

    it("gives the same term on a second call", () => {
      const unicode = build({});

      assert.strictEqual(unicode.caseTable(0x61), unicode.caseTable(0x61));
      assert.notStrictEqual(unicode.caseTable(0x61), unicode.caseTable(0x62));
    });
  });

  describe("is()", () => {
    it("needs only the question's field", () => {
      const unicode = new StringUnicode({
        is_extend: runsLiteral([
          [0x0300, 0x0300, "true"],
          [0x200d, 0x200d, "zwj"],
        ]),
      });

      assert.strictEqual(unicode.is("is_extend", 0x0300), Type.boolean(true));
      assert.strictEqual(unicode.is("is_extend", 0x200d), Type.atom("zwj"));
      assertFalse(unicode.is("is_extend", 0x61));
    });

    // The second character really has the property, but isn't in the runs.
    for (const [question, codePoint, unlistedCodePoint] of [
      ["is_control", 0x0000, 0x00ad],
      ["is_ext_pict", 0x1f600, 0x1f601],
      ["is_extend", 0x0300, 0x0301],
      ["is_indic_consonant", 0x0915, 0x0916],
      ["is_spacing_mark", 0x0e33, 0x0903],
      ["is_wide_cp", 0x1f600, 0x1f601],
    ]) {
      it(`doesn't ask the browser about ${question}`, () => {
        const unicode = new StringUnicode({[question]: run(codePoint, "true")});

        assert.strictEqual(unicode.is(question, codePoint), Type.boolean(true));
        assertFalse(unicode.is(question, unlistedCodePoint));
      });
    }

    it("remembers the answers of each question apart", () => {
      const unicode = new StringUnicode({
        is_control: run(0x61, "true"),
        is_wide_cp: nothing,
      });

      for (let i = 0; i < 2; i++) {
        assert.strictEqual(unicode.is("is_control", 0x61), Type.boolean(true));
        assertFalse(unicode.is("is_wide_cp", 0x61));
      }
    });
  });

  describe("lookupCategory()", () => {
    const lowercase = Type.tuple([Type.atom("letter"), Type.atom("lowercase")]);

    it("gives the browser's answer for a character that isn't listed", () => {
      const unicode = new StringUnicode({
        categories: "Ll letter lowercase",
        category: run(0x62, "Sm"),
        unassigned: run(0x62, ""),
      });

      assert.deepStrictEqual(unicode.lookupCategory(0x61), lowercase);
    });

    it("gives the unassigned category before the browser's", () => {
      const unicode = build({unassigned: run(0x61, "")});

      assert.deepStrictEqual(
        unicode.lookupCategory(0x61),
        Type.tuple([Type.atom("other"), Type.atom("not_assigned")]),
      );
    });

    it("gives the listed category first", () => {
      const unicode = build({
        category: run(0x61, "Sm"),
        unassigned: run(0x61, ""),
      });

      assert.deepStrictEqual(
        unicode.lookupCategory(0x61),
        Type.tuple([Type.atom("symbol"), Type.atom("math")]),
      );
    });

    it("gives atoms when the server spells the categories so", () => {
      const unicode = build({
        categories: "Cn cn,Ll ll,Lu lu",
        unassigned: run(0x62, ""),
      });

      assert.strictEqual(unicode.lookupCategory(0x41), Type.atom("lu"));
      assert.strictEqual(unicode.lookupCategory(0x61), Type.atom("ll"));
      assert.strictEqual(unicode.lookupCategory(0x62), Type.atom("cn"));
    });

    it("surrogate", () => {
      assert.deepStrictEqual(
        browserOnly.lookupCategory(0xd800),
        Type.tuple([Type.atom("other"), Type.atom("surrogate")]),
      );
    });

    it("gives the same term on a second call", () => {
      const unicode = build({});

      assert.strictEqual(
        unicode.lookupCategory(0x61),
        unicode.lookupCategory(0x61),
      );
    });
  });

  describe("unicodeTable()", () => {
    const nothingTerm = tableTerm(0, [], null);

    it("needs only its own fields, without compat_tag", () => {
      const unicode = new StringUnicode({
        canonical: nothing,
        ccc: nothing,
        compat: nothing,
        unassigned: nothing,
      });

      assert.deepStrictEqual(unicode.unicodeTable(0x61), nothingTerm);
    });

    it("gives the browser's decomposition with the combining classes of the ccc field", () => {
      const unicode = build({
        canonical: run(0x00ea, "1"),
        ccc: runsLiteral([
          [0x0302, 0x0302, "230"],
          [0x0323, 0x0323, "220"],
        ]),
        compat: run(0x00ea, "1"),
        unassigned: run(0x00ea, ""),
      });

      assert.deepStrictEqual(
        unicode.unicodeTable(0x1ec7),
        tableTerm(
          0,
          [
            [0, 0x65],
            [220, 0x0323],
            [230, 0x0302],
          ],
          null,
        ),
      );

      assert.deepStrictEqual(
        unicode.unicodeTable(0x0323),
        tableTerm(220, [], null),
      );
    });

    it("gives the compatibility decomposition when it differs from the canonical one", () => {
      assert.deepStrictEqual(
        browserOnly.unicodeTable(0xfb01),
        tableTerm(0, [], "compat", [
          [0, 0x66],
          [0, 0x69],
        ]),
      );
    });

    it("gives the listed tag, or compat for another character", () => {
      const unicode = build({compat_tag: run(0x00a0, "noBreak")});

      assert.deepStrictEqual(
        unicode.unicodeTable(0x00a0),
        tableTerm(0, [], "noBreak", [[0, 0x20]]),
      );

      assert.deepStrictEqual(
        unicode.unicodeTable(0xfb01),
        tableTerm(0, [], "compat", [
          [0, 0x66],
          [0, 0x69],
        ]),
      );
    });

    it("gives the compat tag without the compat_tag field", () => {
      assert.deepStrictEqual(
        browserOnly.unicodeTable(0x00a0),
        tableTerm(0, [], "compat", [[0, 0x20]]),
      );
    });

    it("has no decompositions for an unassigned character", () => {
      for (const codePoint of [0x00e9, 0xfb01]) {
        const unicode = build({unassigned: run(codePoint, "")});

        assert.deepStrictEqual(unicode.unicodeTable(codePoint), nothingTerm);
      }
    });

    it("gives the listed decompositions first", () => {
      const unicode = build({
        canonical: run(0x00e9, "1,2"),
        ccc: run(0x00eb, "230"),
        compat: run(0x00e9, "-1"),
        unassigned: run(0x00e9, ""),
      });

      assert.deepStrictEqual(
        unicode.unicodeTable(0x00e9),
        tableTerm(
          0,
          [
            [0, 0x00ea],
            [230, 0x00eb],
          ],
          "compat",
          [[0, 0x00e8]],
        ),
      );
    });

    it("has no decompositions when they're listed as empty", () => {
      const unicode = build({
        canonical: run(0x00e9, ""),
        compat: run(0xfb01, ""),
      });

      assert.deepStrictEqual(unicode.unicodeTable(0x00e9), nothingTerm);
      assert.deepStrictEqual(unicode.unicodeTable(0xfb01), nothingTerm);
    });

    it("has no decompositions for Hangul syllables and surrogates", () => {
      for (const codePoint of [0xac00, 0xd7a3, 0xd800, 0xdfff]) {
        assert.deepStrictEqual(
          browserOnly.unicodeTable(codePoint),
          nothingTerm,
        );
      }
    });

    it("gives the same term on a second call", () => {
      const unicode = build({});

      assert.strictEqual(
        unicode.unicodeTable(0x00e9),
        unicode.unicodeTable(0x00e9),
      );
    });
  });

  describe("composePair()", () => {
    const composing = (p, h = [true, true]) => build({compose: {p, h}});

    it("needs only the pairs and the unassigned characters", () => {
      const unicode = new StringUnicode({
        compose: {p: [0x61, 1, 2], h: [true, true]},
        unassigned: nothing,
      });

      assert.equal(unicode.composePair(0x61, 0x62), 0x63);
      assert.equal(unicode.composePair(0x65, 0x0301), 0x00e9);
    });

    it("pair the browser composes", () => {
      assert.equal(browserOnly.composePair(0x65, 0x0301), 0x00e9);
      assert.equal(browserOnly.composePair(0x11099, 0x110ba), 0x1109a);
    });

    it("gives the same term on a second call", () => {
      const unicode = build({});
      const pair = [0x65, 0x0301];

      assert.equal(unicode.composePair(...pair), 0x00e9);
      assert.equal(unicode.composePair(...pair), 0x00e9);
      assertFalse(unicode.composePair(0x61, 0x62));
      assertFalse(unicode.composePair(0x61, 0x62));

      // The same numbers the other way round are another pair.
      assertFalse(unicode.composePair(0x0301, 0x65));
    });

    it("surrogates", () => {
      assertFalse(browserOnly.composePair(0xd83d, 0xde00));
    });

    it("pair that doesn't compose", () => {
      assertFalse(browserOnly.composePair(0x61, 0x62));
    });

    it("pair the browser composes only after it changes a part", () => {
      // U+212B (Angstrom sign) becomes U+00C5 on its own, U+0344 becomes U+0308 U+0301.
      assertFalse(browserOnly.composePair(0x212b, 0x0301));
      assertFalse(browserOnly.composePair(0x61, 0x0344));
    });

    it("pair the browser composes only after it reorders the marks", () => {
      // U+1E69 is U+1E63 (s with dot below) and U+0307, not U+1E61 (s with dot above) and U+0323.
      assert.equal(browserOnly.composePair(0x1e63, 0x0307), 0x1e69);
      assertFalse(browserOnly.composePair(0x1e61, 0x0323));
    });

    it("gives the listed answer first", () => {
      // U+0065 U+0301 gives U+0041, and U+0061 U+0301 gives false.
      const unicode = build({
        compose: {
          p: [0x65, 0x029c, -0x24, -4, 0x02a0, false],
          h: [true, true],
        },
        unassigned: run(0x65, ""),
      });

      assert.equal(unicode.composePair(0x65, 0x0301), 0x41);
      assertFalse(unicode.composePair(0x61, 0x0301));
    });

    it("reads listed pairs with the same first code point", () => {
      // U+0061 U+0062 gives U+0063, and U+0061 U+0300 gives false.
      const unicode = composing([0x61, 1, 2, 0, 0x029f, false]);

      assert.equal(unicode.composePair(0x61, 0x62), 0x63);
      assertFalse(unicode.composePair(0x61, 0x0300));
    });

    it("gives false when a part or the result is unassigned", () => {
      for (const codePoint of [0x65, 0x0301, 0x00e9]) {
        const unicode = build({unassigned: run(codePoint, "")});

        assertFalse(unicode.composePair(0x65, 0x0301));
      }
    });

    it("composes Hangul L+V pairs only with the first flag", () => {
      const on = composing([], [true, false]);
      const off = composing([], [false, true]);

      assert.equal(on.composePair(0x1100, 0x1161), 0xac00);
      assert.equal(on.composePair(0x1112, 0x1175), 0xd788);
      assertFalse(off.composePair(0x1100, 0x1161));
      assertFalse(on.composePair(0x1113, 0x1161));
      assertFalse(on.composePair(0x1100, 0x1176));
    });

    it("composes Hangul LV+T pairs only with the second flag", () => {
      const on = composing([], [false, true]);
      const off = composing([], [true, false]);

      assert.equal(on.composePair(0xac00, 0x11a8), 0xac01);
      assert.equal(on.composePair(0xd788, 0x11c2), 0xd7a3);
      assertFalse(off.composePair(0xac00, 0x11a8));
      assertFalse(on.composePair(0xac01, 0x11a8));
      assertFalse(on.composePair(0xac00, 0x11a7));
    });
  });
});
