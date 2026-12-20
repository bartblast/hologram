"use strict";

import UnicodeRuns from "./runs.mjs";

const CATEGORIES = [
  "Lo",
  "Ll",
  "Lu",
  "So",
  "Mn",
  "Po",
  "Sm",
  "No",
  "Nd",
  "Mc",
  "Lm",
  "Cn",
  "Co",
  "Cf",
  "Nl",
  "Sk",
  "Ps",
  "Pe",
  "Cc",
  "Sc",
  "Lt",
  "Pd",
  "Zs",
  "Me",
  "Pi",
  "Pf",
  "Pc",
  "Zl",
  "Zp",
  "Cs",
].map((code) => ({code, regex: new RegExp(`^\\p{${code}}`, "u")}));

const CONTROL_REGEX = /^[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u;
const SPACING_MARK_REGEX = /^\p{Mc}/u;

const HANGUL_L_FIRST = 0x1100;
const HANGUL_L_LAST = 0x1112;
const HANGUL_V_FIRST = 0x1161;
const HANGUL_V_LAST = 0x1175;
const HANGUL_T_FIRST = 0x11a8;
const HANGUL_T_LAST = 0x11c2;
const HANGUL_S_FIRST = 0xac00;
const HANGUL_S_LAST = 0xd7a3;
const HANGUL_T_COUNT = 28;
const HANGUL_VT_COUNT = 588;

const PAIR_KEY_FACTOR = 0x110000;

// Answers the questions string functions ask about characters the way the server's :unicode_util
// does, from what the browser knows and the literals Hologram.Compiler.UnicodeDifferences builds:
//   - unassigned: the runs of the characters unassigned on the server.
//   - strings: the server's answers for the characters a browser can get wrong, as runs by
//     question (see UnicodeRuns), with the composing pairs under "compose" and, when :unicode_util
//     lacks more characters than the first literal has, the runs of those under "unassigned". The
//     value of "compose" is {p, h}:
//     - p: three items for each pair: its first code point minus the one of the previous pair (0 for
//       the first pair), its second code point minus its first one, and the composed code point minus
//       its first one, or false when the pair doesn't compose.
//     - h: whether Hangul L+V pairs compose, and whether LV+T pairs do.
//
// An answer comes from the first of these that has one: the question's runs, the answer every
// unassigned character gets, the browser. The questions no browser can answer have the server's
// whole tables as their runs, without the characters that get the default answer.
//
// Every method takes code points in 0..0x10FFFF.
export default class StringUnicode {
  #hangul;
  #pairs;
  #runs = {};
  #stringsUnassigned;
  #unassigned;

  constructor({unassigned, strings}) {
    const {compose, unassigned: stringsUnassigned, ...questions} = strings;

    this.#unassigned = UnicodeRuns.decode(unassigned);

    this.#stringsUnassigned = stringsUnassigned
      ? UnicodeRuns.decode(stringsUnassigned)
      : null;

    for (const [question, literal] of Object.entries(questions)) {
      this.#runs[question] = UnicodeRuns.decode(literal);
    }

    this.#hangul = {lv: compose.h[0], lvt: compose.h[1]};
    this.#pairs = new Map();
    let first = 0;

    for (let i = 0; i < compose.p.length; i += 3) {
      const composed = compose.p[i + 2];
      first += compose.p[i];

      this.#pairs.set(
        $.#pairKey(first, first + compose.p[i + 1]),
        composed !== false && first + composed,
      );
    }
  }

  // Returns the full canonical decomposition, empty when there is none. Hangul syllables have none
  // here, since :unicode_util decomposes them by formula.
  canonical(codePoint) {
    return this.#codePoints("canonical", codePoint, false, $.#canonical);
  }

  casefold(codePoint) {
    return this.#codePoints("casefold", codePoint, true, $.#casefold);
  }

  // Returns the two-letter code of the general category.
  category(codePoint) {
    return (
      this.#entry("category", codePoint) ??
      (this.#isUnassigned(codePoint) ? "Cn" : $.#category(codePoint))
    );
  }

  // Returns the canonical combining class.
  ccc(codePoint) {
    return Number(this.#entry("ccc", codePoint) ?? 0);
  }

  // Returns the full compatibility decomposition, empty when there is none or it's the same as the
  // canonical one.
  compat(codePoint) {
    return this.#codePoints("compat", codePoint, false, $.#compat);
  }

  // Returns the tag of the compatibility decomposition, like "noBreak", empty when there is none.
  compatTag(codePoint) {
    return this.#entry("compat_tag", codePoint) ?? "";
  }

  // Returns the code point the pair composes to, or false.
  compose(first, second) {
    const listed = this.#pairs.get($.#pairKey(first, second));

    if (listed !== undefined) {
      return listed;
    }

    if (
      first >= HANGUL_L_FIRST &&
      first <= HANGUL_L_LAST &&
      second >= HANGUL_V_FIRST &&
      second <= HANGUL_V_LAST
    ) {
      return (
        this.#hangul.lv &&
        HANGUL_S_FIRST +
          (first - HANGUL_L_FIRST) * HANGUL_VT_COUNT +
          (second - HANGUL_V_FIRST) * HANGUL_T_COUNT
      );
    }

    if (
      first >= HANGUL_S_FIRST &&
      first <= HANGUL_S_LAST &&
      (first - HANGUL_S_FIRST) % HANGUL_T_COUNT === 0 &&
      second >= HANGUL_T_FIRST &&
      second <= HANGUL_T_LAST
    ) {
      return this.#hangul.lvt && first + second - (HANGUL_T_FIRST - 1);
    }

    const composed = $.#compose(first, second);

    // Checked last, because few pairs compose.
    return (
      composed !== false &&
      !this.#isUnassigned(first) &&
      !this.#isUnassigned(second) &&
      !this.#isUnassigned(composed) &&
      composed
    );
  }

  isControl(codePoint) {
    return this.#boolean("is_control", codePoint, CONTROL_REGEX);
  }

  // Returns true, false, or "zwj" for the zero width joiner.
  isExtend(codePoint) {
    const entry = this.#entry("is_extend", codePoint);

    return entry === "zwj" ? entry : entry === "true";
  }

  isExtPict(codePoint) {
    return this.#entry("is_ext_pict", codePoint) === "true";
  }

  isIndicConsonant(codePoint) {
    return this.#entry("is_indic_consonant", codePoint) === "true";
  }

  isSpacingMark(codePoint) {
    return this.#boolean("is_spacing_mark", codePoint, SPACING_MARK_REGEX);
  }

  isWideCp(codePoint) {
    return this.#entry("is_wide_cp", codePoint) === "true";
  }

  lowercase(codePoint) {
    return this.#codePoints("lowercase", codePoint, true, $.#lowercase);
  }

  titlecase(codePoint) {
    return this.#codePoints("titlecase", codePoint, true, $.#uppercase);
  }

  uppercase(codePoint) {
    return this.#codePoints("uppercase", codePoint, true, $.#uppercase);
  }

  static #canonical(codePoint) {
    if ($.#isSurrogateOrHangulSyllable(codePoint)) {
      return [];
    }

    const char = String.fromCodePoint(codePoint);
    const decomposed = char.normalize("NFD");

    return decomposed === char ? [] : $.#toCodePoints(decomposed);
  }

  static #casefold(codePoint) {
    return $.#toCodePoints(
      String.fromCodePoint(codePoint).toUpperCase().toLowerCase(),
    );
  }

  static #category(codePoint) {
    const char = String.fromCodePoint(codePoint);

    return CATEGORIES.find(({regex}) => regex.test(char)).code;
  }

  static #compat(codePoint) {
    if ($.#isSurrogateOrHangulSyllable(codePoint)) {
      return [];
    }

    const char = String.fromCodePoint(codePoint);
    const decomposed = char.normalize("NFKD");

    return decomposed === char.normalize("NFD")
      ? []
      : $.#toCodePoints(decomposed);
  }

  // The browser normalizes the whole string, so a composed character counts only when it comes from
  // this pair: no part changes on its own, and the result decomposes to the pair as it is, without
  // reordered marks.
  static #compose(first, second) {
    if ($.#isSurrogate(first) || $.#isSurrogate(second)) {
      return false;
    }

    const firstChar = String.fromCodePoint(first);
    const secondChar = String.fromCodePoint(second);
    const result = (firstChar + secondChar).normalize("NFC");
    const composed = result.codePointAt(0);

    return (
      result.length === (composed > 0xffff ? 2 : 1) &&
      firstChar.normalize("NFC") === firstChar &&
      secondChar.normalize("NFC") === secondChar &&
      firstChar.normalize("NFD") + secondChar === result.normalize("NFD") &&
      composed
    );
  }

  static #isSurrogate(codePoint) {
    return codePoint >= 0xd800 && codePoint <= 0xdfff;
  }

  static #isSurrogateOrHangulSyllable(codePoint) {
    return (
      $.#isSurrogate(codePoint) ||
      (codePoint >= HANGUL_S_FIRST && codePoint <= HANGUL_S_LAST)
    );
  }

  static #lowercase(codePoint) {
    return $.#toCodePoints(String.fromCodePoint(codePoint).toLowerCase());
  }

  static #pairKey(first, second) {
    return first * PAIR_KEY_FACTOR + second;
  }

  static #toCodePoints(string) {
    return Array.from(string, (char) => char.codePointAt(0));
  }

  static #uppercase(codePoint) {
    return $.#toCodePoints(String.fromCodePoint(codePoint).toUpperCase());
  }

  #boolean(question, codePoint, regex) {
    const entry = this.#entry(question, codePoint);

    return entry === undefined
      ? !this.#isUnassigned(codePoint) &&
          regex.test(String.fromCodePoint(codePoint))
      : entry === "true";
  }

  // An unassigned character maps to itself in the case questions, and has no decomposition. A
  // character the browser maps to an unassigned one maps to itself too, since a newer Unicode version
  // can give a new uppercase to an old character. Decompositions never change that way.
  #codePoints(question, codePoint, mapsToItself, browserFn) {
    const entry = this.#entry(question, codePoint);

    if (entry !== undefined) {
      return UnicodeRuns.codePoints(entry, codePoint);
    }

    if (this.#isUnassigned(codePoint)) {
      return mapsToItself ? [codePoint] : [];
    }

    const answer = browserFn(codePoint);

    return mapsToItself &&
      answer.some(
        (mapped) => mapped !== codePoint && this.#isUnassigned(mapped),
      )
      ? [codePoint]
      : answer;
  }

  // Returns undefined when the question has no entry for the character, or no runs at all.
  #entry(question, codePoint) {
    const runs = this.#runs[question];

    return runs && UnicodeRuns.find(runs, codePoint);
  }

  #isUnassigned(codePoint) {
    return (
      UnicodeRuns.find(this.#unassigned, codePoint) !== undefined ||
      (this.#stringsUnassigned !== null &&
        UnicodeRuns.find(this.#stringsUnassigned, codePoint) !== undefined)
    );
  }
}

const $ = StringUnicode;
