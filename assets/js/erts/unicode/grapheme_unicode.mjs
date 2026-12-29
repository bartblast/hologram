"use strict";

import UnicodeRuns from "./runs.mjs";

const HANGUL_SYLLABLE_FIRST = 0xac00;
const HANGUL_SYLLABLE_LAST = 0xd7a3;

// The syllables that start with the same consonant and vowel come one after another, first the one
// without a trailing consonant and then one for each of the 27 trailing consonants.
const HANGUL_TRAILING_COUNT = 28;

const CLASS_CACHE_LIMIT = 0x4000;

// The classes of the characters that join the one before them.
const EXTENDING_CLASSES = "eknsz";

// The state after the first character of a grapheme, by its class. It's "a" for a class that isn't
// here.
const START_STATES = {
  c: "c",
  i: "i",
  L: "L",
  p: "p",
  r: "r",
  t: "T",
  T: "T",
  v: "V",
  V: "V",
  x: "x",
};

// The state after a character that joins, by the state before it and the character's class. A
// character with an extending class that isn't here joins too, and the state after it is "a".
const NEXT_STATES = {
  i: {e: "i", k: "j", z: "i"},
  j: {e: "j", i: "i", k: "j", z: "j"},
  L: {L: "L", t: "T", v: "V", V: "V"},
  r: {r: "a"},
  T: {T: "T"},
  V: {T: "T", V: "V"},
  x: {e: "x", k: "x", n: "x", z: "y"},
  y: {x: "x"},
};

// Tells which characters join into one grapheme on the server, from the literal
// Hologram.Compiler.GraphemeUnicode builds by asking the server's :unicode_util.gc/1:
//   - graphemes:
//     - classes: the runs (see UnicodeRuns) of the characters that don't join the way a letter does,
//       each with its class. The Hangul syllables aren't listed.
//     - zwjJoins: whether a mark after a pictograph and a zero width joiner still joins them.
//
// The classes:
//   - c: a control character, which joins nothing. A CR and an LF have it too, so the caller joins
//     those two itself.
//   - e, k, n, s, z: a character that joins the one before it. k is a linker, which joins two Indic
//     consonants, and z is the zero width joiner, which joins two pictographs. The others differ in
//     what can stand between the joined characters: e between both kinds, n only between pictographs,
//     and s between neither.
//   - i: an Indic consonant.
//   - L, V, T: a leading, a vowel and a trailing part of a Hangul syllable.
//   - p: a character that joins the one after it.
//   - r: a regional indicator, two of which make a flag.
//   - t, v: a whole Hangul syllable, with and without a trailing consonant.
//   - x: a pictograph.
//
// The states, which say what the grapheme read so far can be joined by. All but c can be joined by an
// extending character, y only with zwjJoins:
//   - a: nothing else.
//   - c: nothing at all.
//   - i: a linker, after an Indic consonant.
//   - j: another Indic consonant, after a linker.
//   - L, V, T: the next parts of a Hangul syllable, after a part of that kind.
//   - p: anything but a control character.
//   - r: another regional indicator.
//   - x: a zero width joiner, after a pictograph.
//   - y: another pictograph, after a zero width joiner.
export default class GraphemeUnicode {
  // The classes by code point, kept because finding a character's run is slow.
  #classes = new Map();
  #runs;
  #zwjJoins;

  constructor({graphemes}) {
    this.#runs = UnicodeRuns.decode(graphemes.classes);
    this.#zwjJoins = graphemes.zwjJoins;
  }

  // Returns the state after the given character joins the grapheme that is in the given state, or null
  // when it doesn't join. Doesn't take the state "c", which nothing joins.
  next(state, codePoint) {
    const characterClass = this.#classOf(codePoint);

    if (state === "p") {
      return characterClass === "c" ? null : this.start(codePoint);
    }

    const nextState = NEXT_STATES[state]?.[characterClass];

    if (nextState !== undefined) {
      return nextState;
    }

    const isJoined =
      EXTENDING_CLASSES.includes(characterClass) &&
      (state !== "y" || this.#zwjJoins);

    return isJoined ? "a" : null;
  }

  // Returns the state of a grapheme that starts with the given character.
  start(codePoint) {
    return START_STATES[this.#classOf(codePoint)] ?? "a";
  }

  // Returns "none" for a character that joins the way a letter does.
  #classOf(codePoint) {
    let characterClass = this.#classes.get(codePoint);

    if (characterClass === undefined) {
      characterClass = this.#findClass(codePoint);

      if (this.#classes.size === CLASS_CACHE_LIMIT) {
        this.#classes.clear();
      }

      this.#classes.set(codePoint, characterClass);
    }

    return characterClass;
  }

  #findClass(codePoint) {
    if (
      codePoint >= HANGUL_SYLLABLE_FIRST &&
      codePoint <= HANGUL_SYLLABLE_LAST
    ) {
      return (codePoint - HANGUL_SYLLABLE_FIRST) % HANGUL_TRAILING_COUNT === 0
        ? "v"
        : "t";
    }

    return UnicodeRuns.find(this.#runs, codePoint) ?? "none";
  }
}
