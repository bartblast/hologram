"use strict";

import Type from "../../type.mjs";
import UnicodeRuns from "./runs.mjs";

// The two-letter codes of the general categories. Their regexes are tried in this order, so roughly
// the more often a text has characters of a category, the earlier it is.
const CATEGORY_CODES =
  "LoLlLuSoMnPoSmNoNdMcLmCnCoCfNlSkPsPeCcScLtPdZsMePiPfPcZlZpCs";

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

// How many terms each lookup remembers. No normal text has that many different characters.
const MAX_REMEMBERED_TERMS = 0x4000;

const PAIR_KEY_FACTOR = 0x110000;

// Gives the terms that the table lookups of the server's :unicode_util return, from what the browser
// knows and the fields Hologram.Compiler.UnicodeDifferences builds:
//   - a field for each question about a character, like "uppercase": the server's answers for the
//     characters a browser can get wrong, as runs (see UnicodeRuns).
//   - unassigned: the runs of the characters unassigned on the server.
//   - categories: the server's term for each general category, separated by commas: the two-letter
//     code, then the name of an atom, like "Lu lu", or the names of the atoms of a tuple, like
//     "Lu letter uppercase".
//   - compose: the composing pairs, as {p, h}:
//     - p: three items for each pair: its first code point minus the one of the previous pair (0 for
//       the first pair), its second code point minus its first one, and the composed code point minus
//       its first one, or false when the pair doesn't compose.
//     - h: whether Hangul L+V pairs compose, and whether LV+T pairs do.
//
// An answer comes from the first of these that has one: the question's runs, the answer every
// unassigned character gets, the browser. The combining class, the compatibility tag and the yes/no
// questions never ask the browser: their runs are the server's whole tables, without the characters
// that get the default answer.
//
// Only the fields that the called methods need have to be there:
//   - caseTable(): uppercase, lowercase, titlecase, casefold, unassigned
//   - composePair(): compose, unassigned
//   - is(): the question's own one
//   - lookupCategory(): category, categories, unassigned
//   - unicodeTable(): canonical, compat, ccc, unassigned, and compat_tag when the tags matter
// A missing one raises an error, because the browser's answer alone could be wrong. Only compat_tag
// may be missing: every tag is then "compat". A field is decoded when it's first needed.
//
// Every method takes code points in 0..0x10FFFF. It remembers the term it gives, and gives the same
// one the next time, which is safe because terms are never changed. A lookup that remembers too many
// forgets them all and starts over, so a page that goes through many characters doesn't keep using
// more memory. Each method looks there before it makes a closure, since making one on every call is
// slower.
export default class StringUnicode {
  #categories = null;
  #categoryRegexes = null;
  #fields;

  // The terms by code point, or by the key of a pair.
  #memos = {
    case_table: new Map(),
    compose_pair: new Map(),
    is_control: new Map(),
    is_ext_pict: new Map(),
    is_extend: new Map(),
    is_indic_consonant: new Map(),
    is_spacing_mark: new Map(),
    is_wide_cp: new Map(),
    lookup_category: new Map(),
    unicode_table: new Map(),
  };

  #pairs = null;
  #runs = {};

  constructor(fields) {
    this.#fields = fields;
  }

  // Returns {Upper, Lower, Title, Fold}, each a code point or a list of them. The server leaves out
  // Title and Fold when they're the same as Upper and Lower. get_case/1 and the four case functions
  // read both the same way.
  caseTable(codePoint) {
    return (
      this.#memos.case_table.get(codePoint) ??
      this.#remember("case_table", codePoint, () =>
        Type.tuple([
          this.#mapping("uppercase", codePoint, $.#uppercase),
          this.#mapping("lowercase", codePoint, $.#lowercase),
          this.#mapping("titlecase", codePoint, $.#uppercase),
          this.#mapping("casefold", codePoint, $.#casefold),
        ]),
      )
    );
  }

  // Returns the code point the pair composes to, or false.
  composePair(first, second) {
    const key = $.#pairKey(first, second);

    return (
      this.#memos.compose_pair.get(key) ??
      this.#remember("compose_pair", key, () => {
        const composed = this.#composed(first, second);

        return composed === false ? Type.boolean(false) : composed;
      })
    );
  }

  // Returns the answer to a yes/no question, like "is_control": true or false, or zwj for the zero
  // width joiner in "is_extend".
  is(question, codePoint) {
    return (
      this.#memos[question].get(codePoint) ??
      this.#remember(question, codePoint, () =>
        Type.atom(this.#entry(question, codePoint) ?? "false"),
      )
    );
  }

  // Returns the general category, the way the server spells it.
  lookupCategory(codePoint) {
    return (
      this.#memos.lookup_category.get(codePoint) ??
      this.#remember("lookup_category", codePoint, () => {
        this.#categories ??= $.#decodeCategories(this.#fields.categories);

        return this.#categories.get(this.#categoryCode(codePoint));
      })
    );
  }

  // Returns {CCC, Canonical, Compat, lookup_category}: the canonical combining class and the full
  // decompositions. Compat is empty when there is none or it's the same as the canonical one. The
  // last element makes the server's code get the category from lookup_category/1.
  unicodeTable(codePoint) {
    return (
      this.#memos.unicode_table.get(codePoint) ??
      this.#remember("unicode_table", codePoint, () => {
        const compat = this.#decomposition("compat", codePoint, $.#compat);

        return Type.tuple([
          this.#ccc(codePoint),
          this.#decomposition("canonical", codePoint, $.#canonical),
          Type.isEmptyList(compat)
            ? compat
            : Type.tuple([this.#compatTag(codePoint), compat]),
          Type.atom("lookup_category"),
        ]);
      })
    );
  }

  static #canonical(char) {
    const decomposed = char.normalize("NFD");

    return decomposed === char ? "" : decomposed;
  }

  static #casefold(char) {
    return char.toUpperCase().toLowerCase();
  }

  static #compat(char) {
    const decomposed = char.normalize("NFKD");

    return decomposed === char.normalize("NFD") ? "" : decomposed;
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

  // Returns the term of each category by its two-letter code.
  static #decodeCategories(text) {
    return new Map(
      text.split(",").map((item) => {
        const [code, ...names] = item.split(" ");
        const atoms = names.map((name) => Type.atom(name));

        return [code, atoms.length === 1 ? atoms[0] : Type.tuple(atoms)];
      }),
    );
  }

  // Returns the composed code point, or false, by the key of the pair.
  static #decodePairs(items) {
    const pairs = new Map();
    let first = 0;

    for (let i = 0; i < items.length; i += 3) {
      const composed = items[i + 2];
      first += items[i];

      pairs.set(
        $.#pairKey(first, first + items[i + 1]),
        composed !== false && first + composed,
      );
    }

    return pairs;
  }

  static #isSurrogate(codePoint) {
    return codePoint >= 0xd800 && codePoint <= 0xdfff;
  }

  static #lowercase(char) {
    return char.toLowerCase();
  }

  static #pairKey(first, second) {
    return first * PAIR_KEY_FACTOR + second;
  }

  static #toCodePoints(string) {
    return Array.from(string, (char) => char.codePointAt(0));
  }

  static #uppercase(char) {
    return char.toUpperCase();
  }

  #categoryCode(codePoint) {
    const entry = this.#entry("category", codePoint);

    if (entry !== undefined) {
      return entry;
    }

    if (this.#isUnassigned(codePoint)) {
      return "Cn";
    }

    this.#categoryRegexes ??= CATEGORY_CODES.match(/../g).map((code) => [
      code,
      new RegExp(`\\p{${code}}`, "u"),
    ]);

    const char = String.fromCodePoint(codePoint);

    return this.#categoryRegexes.find(([_code, regex]) => regex.test(char))[0];
  }

  #ccc(codePoint) {
    return Number(this.#entry("ccc", codePoint) ?? 0);
  }

  #compatTag(codePoint) {
    return Type.atom(
      (this.#fields.compat_tag && this.#entry("compat_tag", codePoint)) ??
        "compat",
    );
  }

  // Returns the code point the pair composes to, or the JS false.
  #composed(first, second) {
    this.#pairs ??= $.#decodePairs(this.#fields.compose.p);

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
        this.#fields.compose.h[0] &&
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
      return this.#fields.compose.h[1] && first + second - (HANGUL_T_FIRST - 1);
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

  // Returns the full decomposition as a list of {CCC, CodePoint} tuples, empty when there is none. An
  // unassigned character has none, and Hangul syllables have none here, since :unicode_util
  // decomposes them by formula.
  #decomposition(question, codePoint, browserFn) {
    const entry = this.#entry(question, codePoint);
    let codePoints = [];

    if (entry !== undefined) {
      codePoints = UnicodeRuns.codePoints(entry, codePoint);
    } else if (
      !$.#isSurrogate(codePoint) &&
      !(codePoint >= HANGUL_S_FIRST && codePoint <= HANGUL_S_LAST) &&
      !this.#isUnassigned(codePoint)
    ) {
      codePoints = $.#toCodePoints(browserFn(String.fromCodePoint(codePoint)));
    }

    return Type.list(
      codePoints.map((item) => Type.tuple([this.#ccc(item), item])),
    );
  }

  // Returns undefined when the field has no run with the character.
  #entry(field, codePoint) {
    this.#runs[field] ??= UnicodeRuns.decode(this.#fields[field]);

    return UnicodeRuns.find(this.#runs[field], codePoint);
  }

  #isUnassigned(codePoint) {
    return this.#entry("unassigned", codePoint) !== undefined;
  }

  // Returns the code point the character maps to, or the list of them when there are more. An
  // unassigned character maps to itself. A character the browser maps to an unassigned one maps to
  // itself too, since a newer Unicode version can give a new uppercase to an old character.
  // Decompositions never change that way.
  #mapping(question, codePoint, browserFn) {
    const entry = this.#entry(question, codePoint);
    let codePoints;

    if (entry !== undefined) {
      codePoints = UnicodeRuns.codePoints(entry, codePoint);
    } else if (this.#isUnassigned(codePoint)) {
      return codePoint;
    } else {
      codePoints = $.#toCodePoints(browserFn(String.fromCodePoint(codePoint)));

      if (
        codePoints.some(
          (mapped) => mapped !== codePoint && this.#isUnassigned(mapped),
        )
      ) {
        return codePoint;
      }
    }

    return codePoints.length === 1 ? codePoints[0] : Type.list(codePoints);
  }

  #remember(lookup, key, termFn) {
    const term = termFn();
    const memo = this.#memos[lookup];

    if (memo.size === MAX_REMEMBERED_TERMS) {
      memo.clear();
    }

    memo.set(key, term);

    return term;
  }
}

const $ = StringUnicode;
