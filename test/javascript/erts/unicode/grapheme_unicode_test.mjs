"use strict";

import {assert} from "../../support/helpers.mjs";
import {runsLiteral} from "../../support/unicode_runs.mjs";

import GraphemeUnicode from "../../../../assets/js/erts/unicode/grapheme_unicode.mjs";

// A character of each class.
const CHARACTERS = {
  none: 0x61,
  c: 0x01,
  e: 0x0300,
  i: 0x0915,
  k: 0x094d,
  L: 0x1100,
  n: 0x200c,
  p: 0x0600,
  r: 0x1f1e6,
  s: 0x0903,
  t: 0xac01,
  T: 0x11a8,
  v: 0xac00,
  V: 0x1160,
  x: 0x2764,
  z: 0x200d,
};

function build(zwjJoins) {
  const runs = Object.entries(CHARACTERS)
    .filter(([characterClass]) => !["none", "t", "v"].includes(characterClass))
    .map(([characterClass, codePoint]) => [
      codePoint,
      codePoint,
      characterClass,
    ])
    .sort(([codePoint1], [codePoint2]) => codePoint1 - codePoint2);

  return new GraphemeUnicode({
    graphemes: {classes: runsLiteral(runs), zwjJoins},
  });
}

const unicode = build(true);

// Checks the state after a character of each class: the given one, or null for the classes that
// aren't given.
function assertNextStates(state, expected, graphemeUnicode = unicode) {
  for (const [characterClass, codePoint] of Object.entries(CHARACTERS)) {
    assert.strictEqual(
      graphemeUnicode.next(state, codePoint),
      expected[characterClass] ?? null,
      `state ${state}, class ${characterClass}`,
    );
  }
}

describe("GraphemeUnicode", () => {
  describe("next()", () => {
    const extending = {e: "a", k: "a", n: "a", s: "a", z: "a"};

    it("after a character nothing else but an extending one joins", () => {
      assertNextStates("a", extending);
    });

    it("after an Indic consonant", () => {
      assertNextStates("i", {...extending, e: "i", k: "j", z: "i"});
    });

    it("after an Indic consonant and a linker", () => {
      assertNextStates("j", {...extending, e: "j", i: "i", k: "j", z: "j"});
    });

    it("after a leading part of a Hangul syllable", () => {
      assertNextStates("L", {...extending, L: "L", t: "T", v: "V", V: "V"});
    });

    it("after a vowel part of a Hangul syllable", () => {
      assertNextStates("V", {...extending, T: "T", V: "V"});
    });

    it("after a trailing part of a Hangul syllable", () => {
      assertNextStates("T", {...extending, T: "T"});
    });

    it("after a character that joins the next one", () => {
      assertNextStates("p", {
        ...extending,
        none: "a",
        i: "i",
        L: "L",
        p: "p",
        r: "r",
        t: "T",
        T: "T",
        v: "V",
        V: "V",
        x: "x",
      });
    });

    it("after a regional indicator", () => {
      assertNextStates("r", {...extending, r: "a"});
    });

    it("after a pictograph", () => {
      assertNextStates("x", {...extending, e: "x", k: "x", n: "x", z: "y"});
    });

    it("after a pictograph and a zero width joiner, when marks still join", () => {
      assertNextStates("y", {...extending, x: "x"});
    });

    it("after a pictograph and a zero width joiner, when marks don't join", () => {
      assertNextStates("y", {x: "x"}, build(false));
    });

    it("lets marks join in the other states when they don't join after a pictograph and a zero width joiner", () => {
      assertNextStates("a", extending, build(false));
    });
  });

  describe("start()", () => {
    it("gives the state for each class", () => {
      const states = Object.entries(CHARACTERS).map(
        ([characterClass, codePoint]) => [
          characterClass,
          unicode.start(codePoint),
        ],
      );

      assert.deepStrictEqual(Object.fromEntries(states), {
        none: "a",
        c: "c",
        e: "a",
        i: "i",
        k: "a",
        L: "L",
        n: "a",
        p: "p",
        r: "r",
        s: "a",
        t: "T",
        T: "T",
        v: "V",
        V: "V",
        x: "x",
        z: "a",
      });
    });

    it("tells Hangul syllables with a trailing consonant from the ones without it", () => {
      assert.equal(unicode.start(0xabff), "a");
      assert.equal(unicode.start(0xac00), "V");
      assert.equal(unicode.start(0xac01), "T");
      assert.equal(unicode.start(0xac1b), "T");
      assert.equal(unicode.start(0xac1c), "V");
      assert.equal(unicode.start(0xd788), "V");
      assert.equal(unicode.start(0xd7a3), "T");
      assert.equal(unicode.start(0xd7a4), "a");
    });

    it("gives the same answers after more characters than it keeps", () => {
      const graphemeUnicode = build(true);

      for (let codePoint = 0x20000; codePoint < 0x24001; codePoint++) {
        graphemeUnicode.start(codePoint);
      }

      assert.equal(graphemeUnicode.start(0x20000), "a");
      assert.equal(graphemeUnicode.start(CHARACTERS.x), "x");
    });
  });
});
