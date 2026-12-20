"use strict";

import {assert} from "../../support/helpers.mjs";
import {runsLiteral} from "../../support/unicode_runs.mjs";

import StringUnicode from "../../../../assets/js/erts/unicode/string_unicode.mjs";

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
    compose: noPairs,
    ...fields,
  });
}

const browserOnly = build({});

describe("StringUnicode", () => {
  // Each question answered from the browser, with a character, the browser's answer for it, the
  // answer when it's unassigned, and an entry with its answer.
  const questions = [
    ["canonical", "canonical", 0x00e9, [0x65, 0x0301], [], "1", [0x00ea]],
    ["casefold", "casefold", 0x41, [0x61], [0x41], "1,-1", [0x42, 0x40]],
    ["category", "category", 0x41, "Lu", "Cn", "Sm", "Sm"],
    ["compat", "compat", 0xfb01, [0x66, 0x69], [], "1", [0xfb02]],
    ["lowercase", "lowercase", 0x41, [0x61], [0x41], "1", [0x42]],
    ["titlecase", "titlecase", 0x61, [0x41], [0x61], "3", [0x64]],
    ["uppercase", "uppercase", 0x00df, [0x53, 0x53], [0x00df], "1", [0x00e0]],
  ];

  for (const [
    question,
    method,
    codePoint,
    browserAnswer,
    unassignedAnswer,
    entry,
    entryAnswer,
  ] of questions) {
    describe(`${method}()`, () => {
      it("gives the browser's answer for a character that isn't listed", () => {
        const unicode = new StringUnicode({
          [question]: run(codePoint + 1, entry),
          unassigned: run(codePoint + 1, ""),
        });

        assert.deepStrictEqual(unicode[method](codePoint), browserAnswer);
      });

      it("gives the unassigned answer before the browser's", () => {
        const unicode = build({unassigned: run(codePoint, "")});

        assert.deepStrictEqual(unicode[method](codePoint), unassignedAnswer);
      });

      it("gives the entry's answer first", () => {
        const unicode = build({
          [question]: run(codePoint, entry),
          unassigned: run(codePoint, ""),
        });

        assert.deepStrictEqual(unicode[method](codePoint), entryAnswer);
      });
    });
  }

  it("raises when a field the method needs is missing", () => {
    const withoutQuestion = new StringUnicode({unassigned: nothing});
    const withoutUnassigned = new StringUnicode({uppercase: nothing});

    assert.throws(() => withoutQuestion.uppercase(0x61), TypeError);
    assert.throws(() => withoutUnassigned.uppercase(0x61), TypeError);
  });

  it("maps a character to itself when the browser maps it to an unassigned one", () => {
    const unicode = build({unassigned: run(0x61, "")});

    assert.deepStrictEqual(unicode.lowercase(0x41), [0x41]);
    assert.deepStrictEqual(unicode.casefold(0x41), [0x41]);

    const withoutUppercase = build({unassigned: run(0x41, "")});

    assert.deepStrictEqual(withoutUppercase.uppercase(0x61), [0x61]);
    assert.deepStrictEqual(withoutUppercase.titlecase(0x61), [0x61]);
  });

  it("has no decomposition for a Hangul syllable", () => {
    assert.deepStrictEqual(browserOnly.canonical(0xac00), []);
    assert.deepStrictEqual(browserOnly.compat(0xac00), []);
  });

  it("has no compatibility decomposition when it's the same as the canonical one", () => {
    assert.deepStrictEqual(browserOnly.compat(0x00e9), []);
  });

  it("answers for surrogates", () => {
    assert.deepStrictEqual(browserOnly.canonical(0xd800), []);
    assert.deepStrictEqual(browserOnly.compat(0xdfff), []);
    assert.deepStrictEqual(browserOnly.uppercase(0xd800), [0xd800]);
    assert.equal(browserOnly.category(0xd800), "Cs");
    assert.isFalse(browserOnly.compose(0xd83d, 0xde00));
  });

  describe("the questions never answered from the browser need only their own field", () => {
    it("ccc()", () => {
      const unicode = new StringUnicode({ccc: run(0x0301, "230")});

      assert.equal(unicode.ccc(0x0301), 230);
      assert.equal(unicode.ccc(0x0302), 0);
    });

    it("compatTag()", () => {
      const unicode = new StringUnicode({compat_tag: run(0x00a0, "noBreak")});

      assert.equal(unicode.compatTag(0x00a0), "noBreak");
      assert.equal(unicode.compatTag(0x00a1), "");
    });

    it("isExtend()", () => {
      const unicode = new StringUnicode({
        is_extend: runsLiteral([
          [0x0300, 0x0300, "true"],
          [0x200d, 0x200d, "zwj"],
        ]),
      });

      assert.isTrue(unicode.isExtend(0x0300));
      assert.equal(unicode.isExtend(0x200d), "zwj");
      assert.isFalse(unicode.isExtend(0x61));
    });

    // The second character really has the property, but isn't in the runs.
    for (const [question, method, codePoint, unlistedCodePoint] of [
      ["is_control", "isControl", 0x0000, 0x00ad],
      ["is_ext_pict", "isExtPict", 0x1f600, 0x1f601],
      ["is_indic_consonant", "isIndicConsonant", 0x0915, 0x0916],
      ["is_spacing_mark", "isSpacingMark", 0x0e33, 0x0903],
      ["is_wide_cp", "isWideCp", 0x1f600, 0x1f601],
    ]) {
      it(`${method}()`, () => {
        const unicode = new StringUnicode({[question]: run(codePoint, "true")});

        assert.isTrue(unicode[method](codePoint));
        assert.isFalse(unicode[method](unlistedCodePoint));
      });
    }
  });

  describe("compose()", () => {
    const composing = (p, h = [true, true]) => build({compose: {p, h}});

    it("needs only the pairs and the unassigned characters", () => {
      const unicode = new StringUnicode({
        compose: {p: [0x61, 1, 2], h: [true, true]},
        unassigned: nothing,
      });

      assert.equal(unicode.compose(0x61, 0x62), 0x63);
      assert.equal(unicode.compose(0x65, 0x0301), 0x00e9);
    });

    it("pair the browser composes", () => {
      assert.equal(browserOnly.compose(0x65, 0x0301), 0x00e9);
      assert.equal(browserOnly.compose(0x11099, 0x110ba), 0x1109a);
    });

    it("pair that doesn't compose", () => {
      assert.isFalse(browserOnly.compose(0x61, 0x62));
    });

    it("pair the browser composes only after it changes a part", () => {
      // U+212B (Angstrom sign) becomes U+00C5 on its own, U+0344 becomes U+0308 U+0301.
      assert.isFalse(browserOnly.compose(0x212b, 0x0301));
      assert.isFalse(browserOnly.compose(0x61, 0x0344));
    });

    it("pair the browser composes only after it reorders the marks", () => {
      // U+1E69 is U+1E63 (s with dot below) and U+0307, not U+1E61 (s with dot above) and U+0323.
      assert.equal(browserOnly.compose(0x1e63, 0x0307), 0x1e69);
      assert.isFalse(browserOnly.compose(0x1e61, 0x0323));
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

      assert.equal(unicode.compose(0x65, 0x0301), 0x41);
      assert.isFalse(unicode.compose(0x61, 0x0301));
    });

    it("reads listed pairs with the same first code point", () => {
      // U+0061 U+0062 gives U+0063, and U+0061 U+0300 gives false.
      const unicode = composing([0x61, 1, 2, 0, 0x029f, false]);

      assert.equal(unicode.compose(0x61, 0x62), 0x63);
      assert.isFalse(unicode.compose(0x61, 0x0300));
    });

    it("gives false when a part or the result is unassigned", () => {
      for (const codePoint of [0x65, 0x0301, 0x00e9]) {
        const unicode = build({unassigned: run(codePoint, "")});

        assert.isFalse(unicode.compose(0x65, 0x0301));
      }
    });

    it("composes Hangul L+V pairs only with the first flag", () => {
      const on = composing([], [true, false]);
      const off = composing([], [false, true]);

      assert.equal(on.compose(0x1100, 0x1161), 0xac00);
      assert.equal(on.compose(0x1112, 0x1175), 0xd788);
      assert.isFalse(off.compose(0x1100, 0x1161));
      assert.isFalse(on.compose(0x1113, 0x1161));
      assert.isFalse(on.compose(0x1100, 0x1176));
    });

    it("composes Hangul LV+T pairs only with the second flag", () => {
      const on = composing([], [false, true]);
      const off = composing([], [true, false]);

      assert.equal(on.compose(0xac00, 0x11a8), 0xac01);
      assert.equal(on.compose(0xd788, 0x11c2), 0xd7a3);
      assert.isFalse(off.compose(0xac00, 0x11a8));
      assert.isFalse(on.compose(0xac01, 0x11a8));
      assert.isFalse(on.compose(0xac00, 0x11a7));
    });
  });
});
