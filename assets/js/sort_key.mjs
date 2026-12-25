"use strict";

import {downcaseText} from "./elixir/string/unicode.mjs";

// IMPORTANT!
// This module has a twin in lib/hologram/db/sort_key.ex, and their suites mirror each other case
// for case (test/javascript/sort_key_test.mjs and test/elixir/hologram/db/sort_key_test.exs).
// Always update all four together: a rule that holds on one tier and not the other sorts a
// client's own rows differently from the server's, silently, and only for the values the rule
// touches. Hologram.DB.SortKey.search_key/1 has no twin here: only the server stores a search
// key, and the browser folds the value with fold() when it searches.
//
// Computes practical-order sort keys for string attribute values - the derived values that
// the sort stage's companion columns store and both tiers compare. Hologram.DB.SortKey is the
// reference implementation: the version 1 rules are frozen, and a version bump regenerates every
// stored key from source values on both tiers.
//
// Both tiers downcase alike, since the browser does it with the port of String.Unicode, which knows
// the letters up to Unicode 17. Where they still differ: a browser with a newer Unicode also
// downcases the letters added since, and a runtime with Unicode 15 doesn't decompose 20 letters
// added in Unicode 16. Both resolve as the runtimes catch up.

export default class SortKey {
  // The pinned strip ranges cover marks that dictionaries ignore: general combining diacritics,
  // Hebrew niqqud, and Arabic harakat. Indic vowel signs stay deliberately unstripped - they
  // distinguish words.
  static #combiningMarkRanges = [
    [0x0300, 0x036f],
    [0x05b0, 0x05bc],
    [0x05c7, 0x05c7],
    [0x064b, 0x065f],
    [0x0670, 0x0670],
    [0x1ab0, 0x1aff],
    [0x1dc0, 0x1dff],
    [0x20d0, 0x20ff],
    [0xfe20, 0xfe2f],
  ];

  // Letters NFD cannot decompose, folded to their dictionary neighbors.
  //
  // Greek sigma is one letter with two lowercase spellings, so folding them together is what puts
  // ΑΘΗΝΑΣ beside αθηνας the way a dictionary does.
  static #foldMap = {
    ß: "ss",
    æ: "ae",
    đ: "d",
    ħ: "h",
    ı: "i",
    ĸ: "k",
    ł: "l",
    ŋ: "n",
    œ: "oe",
    ð: "d",
    ø: "o",
    þ: "th",
    ſ: "s",
    ς: "σ",
  };

  static #maxKeyBytes = 64;

  // Computes the sort key of the given string value - downcased, canonically decomposed, with
  // ignorable combining marks stripped and non-decomposable letters folded, capped at a
  // byte-size prefix that never splits a codepoint.
  static compute(value) {
    return SortKey.#cap(SortKey.fold(value));
  }

  // Folds the given string value the way its sort key is folded - downcased, canonically
  // decomposed, with ignorable combining marks stripped and non-decomposable letters folded - and
  // keeps all of it. A loose search compares two strings by this.
  static fold(value) {
    const decomposed = downcaseText(value, "default").normalize("NFD");
    const stripped = SortKey.#stripCombiningMarks(decomposed);

    return SortKey.#foldLetters(stripped);
  }

  // Returns the version of the sort-key rule set.
  //
  // Staying at 1 is the correct state until the data layer ships, and correcting the version 1
  // rules costs nothing while it holds - see Hologram.DB.SortKey.version/0, which carries the
  // reasoning and the regeneration work the first bump waits on.
  static version() {
    return 1;
  }

  static #cap(text) {
    let byteCount = 0;
    let result = "";

    for (const char of text) {
      byteCount += SortKey.#utf8ByteSize(char.codePointAt(0));

      if (byteCount > SortKey.#maxKeyBytes) {
        break;
      }

      result += char;
    }

    return result;
  }

  static #foldLetters(text) {
    let result = "";

    for (const char of text) {
      result += SortKey.#foldMap[char] ?? char;
    }

    return result;
  }

  static #isCombiningMark(codepoint) {
    return SortKey.#combiningMarkRanges.some(
      ([first, last]) => codepoint >= first && codepoint <= last,
    );
  }

  static #stripCombiningMarks(text) {
    let result = "";

    for (const char of text) {
      if (!SortKey.#isCombiningMark(char.codePointAt(0))) {
        result += char;
      }
    }

    return result;
  }

  static #utf8ByteSize(codepoint) {
    if (codepoint < 0x80) {
      return 1;
    }

    if (codepoint < 0x800) {
      return 2;
    }

    if (codepoint < 0x10000) {
      return 3;
    }

    return 4;
  }
}
