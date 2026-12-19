"use strict";

// Finds the characters for which the client classes don't give the server's answer. It imports
// nothing from Node, so it can run in any browser.

import IdentifierUnicode from "../../assets/js/erts/unicode/identifier_unicode.mjs";
import RegexUnicode from "../../assets/js/erts/unicode/regex_unicode.mjs";
import StringUnicode from "../../assets/js/erts/unicode/string_unicode.mjs";

const MAX_CODE_POINT = 0x10ffff;

const SURROGATES_FIRST = 0xd800;
const SURROGATES_LAST = 0xdfff;
const SURROGATES_COUNT = SURROGATES_LAST - SURROGATES_FIRST + 1;

const HANGUL_LV_FIRSTS = [0x10ff, 0x1100, 0x1112, 0x1113];
const HANGUL_LV_SECONDS = [0x1160, 0x1161, 0x1175, 0x1176];

const HANGUL_LVT_FIRSTS = [
  0xabff, 0xac00, 0xac01, 0xac1b, 0xac1c, 0xd788, 0xd789, 0xd7a3, 0xd7a4,
];

const HANGUL_LVT_SECONDS = [0x11a7, 0x11a8, 0x11c2, 0x11c3];

// Takes the server's answers about identifiers, with its runs as [first, last, class, scripts] and
// its normalizations as [from, to], and the client literals {identifiers}. Returns the sorted ranges
// of the characters with another class, normalization or scripts. The scripts are compared only for
// the characters in the runs.
export function compareIdentifiers({runs, normalizations}, literals) {
  const client = new IdentifierUnicode(literals);
  const classes = new Map();
  const normalized = new Map(normalizations);
  const differences = {classes: [], normalizations: [], scripts: []};

  for (const [first, last, characterClass, scripts] of runs) {
    const scriptsText = JSON.stringify(scripts);

    for (let codePoint = first; codePoint <= last; codePoint++) {
      classes.set(codePoint, characterClass);

      if (JSON.stringify(client.scripts(codePoint)) !== scriptsText) {
        addToRanges(differences.scripts, codePoint);
      }
    }
  }

  for (let codePoint = 0; codePoint <= MAX_CODE_POINT; codePoint++) {
    if (client.classOf(codePoint) !== (classes.get(codePoint) ?? null)) {
      addToRanges(differences.classes, codePoint);
    }

    if (
      client.normalize(codePoint) !== (normalized.get(codePoint) ?? codePoint)
    ) {
      addToRanges(differences.normalizations, codePoint);
    }
  }

  return differences;
}

// Takes the server's ranges of characters by regex property, and the client literals
// {unassigned, regex}. Returns, by property, the sorted ranges of the characters that have the
// property for only one of the two. A property without any isn't there.
export function compareRegex(answers, literals) {
  const client = new RegexUnicode(literals);
  const text = everyCharacter();
  const unassignedRanges = client.unassignedRanges();
  const differences = {};

  for (const [property, ranges] of Object.entries(answers)) {
    const {isInBrowser, added, removed, unassigned} =
      client.differences(property);

    const actual = new Uint8Array(MAX_CODE_POINT + 1);
    const expected = new Uint8Array(MAX_CODE_POINT + 1);

    if (isInBrowser) {
      for (const match of text.matchAll(
        new RegExp(`\\p{${property}}+`, "gu"),
      )) {
        const lastIndex = match.index + match[0].length - 1;

        actual.fill(1, codePointAt(match.index), codePointAt(lastIndex) + 1);
      }
    }

    fill(actual, removed, 0);
    fill(actual, unassignedRanges, unassigned ? 1 : 0);
    fill(actual, added, 1);
    fill(expected, ranges, 1);

    // No text of the server has surrogates.
    actual.fill(0, SURROGATES_FIRST, SURROGATES_LAST + 1);
    expected.fill(0, SURROGATES_FIRST, SURROGATES_LAST + 1);

    const differing = [];

    for (let codePoint = 0; codePoint <= MAX_CODE_POINT; codePoint++) {
      if (actual[codePoint] !== expected[codePoint]) {
        addToRanges(differing, codePoint);
      }
    }

    if (differing.length > 0) {
      differences[property] = differing;
    }
  }

  return differences;
}

// Takes what Hologram.Compiler.StringUnicode.answers/0 gives, with lists in place of tuples, and
// the client literals {unassigned, strings}. Returns, by question, the sorted ranges of the
// characters answered differently, each as its first and last code point. For compose it returns
// the pairs.
export function compareStrings({compose, ...answers}, literals) {
  const client = new StringUnicode(literals);
  const differences = {compose: comparePairs(client, compose, answers)};

  for (const [question, runs] of Object.entries(answers)) {
    differences[question] = compareRuns(client, question, runs);
  }

  return differences;
}

function addToRanges(ranges, codePoint) {
  const range = ranges.at(-1);

  if (range?.[1] === codePoint - 1) {
    range[1] = codePoint;
  } else {
    ranges.push([codePoint, codePoint]);
  }
}

// Returns the code point the UTF-16 unit at the given index of everyCharacter() is a part of.
function codePointAt(index) {
  if (index < SURROGATES_FIRST) {
    return index;
  }

  const astralIndex = 0x10000 - SURROGATES_COUNT;

  return index < astralIndex
    ? index + SURROGATES_COUNT
    : 0x10000 + ((index - astralIndex) >> 1);
}

// Every pair made of a part of one of the server's pairs or a character with a canonical
// decomposition, and the Hangul parts at the edges of their ranges.
function comparePairs(client, {pairs, hangul}, {canonical}) {
  const expected = new Map(
    pairs.map(([first, second, composed]) => [`${first} ${second}`, composed]),
  );

  const firsts = new Set(pairs.map(([first]) => first));
  const seconds = new Set(pairs.map(([_first, second]) => second));

  for (const [first, last, offsets] of canonical) {
    if (offsets.length > 0) {
      for (let codePoint = first; codePoint <= last; codePoint++) {
        firsts.add(codePoint);
        seconds.add(codePoint);
      }
    }
  }

  const differences = [];

  const compare = (first, second, answer) => {
    if (client.compose(first, second) !== answer) {
      differences.push([first, second]);
    }
  };

  for (const first of firsts) {
    for (const second of seconds) {
      compare(first, second, expected.get(`${first} ${second}`) ?? false);
    }
  }

  for (const first of HANGUL_LV_FIRSTS) {
    for (const second of HANGUL_LV_SECONDS) {
      const composes =
        hangul.lv &&
        first >= 0x1100 &&
        first <= 0x1112 &&
        second >= 0x1161 &&
        second <= 0x1175;

      compare(first, second, composes && normalizedPair(first, second));
    }
  }

  for (const first of HANGUL_LVT_FIRSTS) {
    for (const second of HANGUL_LVT_SECONDS) {
      const composes =
        hangul.lvt &&
        [0xac00, 0xac1c, 0xd788].includes(first) &&
        second >= 0x11a8 &&
        second <= 0x11c2;

      compare(first, second, composes && normalizedPair(first, second));
    }
  }

  return differences.sort(
    ([first1, second1], [first2, second2]) =>
      first1 - first2 || second1 - second2,
  );
}

function compareRuns(client, question, runs) {
  const method = question.replace(/_(.)/g, (_match, char) =>
    char.toUpperCase(),
  );

  const ranges = [];
  let nextCodePoint = 0;

  for (const [first, last, answer] of runs) {
    if (first !== nextCodePoint) {
      throw new Error(`no ${question} answer for ${nextCodePoint}`);
    }

    nextCodePoint = last + 1;

    for (let codePoint = first; codePoint <= last; codePoint++) {
      if (!isSameAnswer(client[method](codePoint), answer, codePoint)) {
        addToRanges(ranges, codePoint);
      }
    }
  }

  if (nextCodePoint !== MAX_CODE_POINT + 1) {
    throw new Error(`no ${question} answer for ${nextCodePoint}`);
  }

  return ranges;
}

// Returns the text of every character but the surrogates, in order.
function everyCharacter() {
  const chars = [];

  for (let codePoint = 0; codePoint <= MAX_CODE_POINT; codePoint++) {
    if (codePoint < SURROGATES_FIRST || codePoint > SURROGATES_LAST) {
      chars.push(String.fromCodePoint(codePoint));
    }
  }

  return chars.join("");
}

function fill(characters, ranges, value) {
  for (const [first, last] of ranges) {
    characters.fill(value, first, last + 1);
  }
}

// The server's answer is a word, or a list of code points given as distances from the character.
function isSameAnswer(clientAnswer, answer, codePoint) {
  return Array.isArray(answer)
    ? clientAnswer.length === answer.length &&
        answer.every((offset, index) => {
          return clientAnswer[index] === codePoint + offset;
        })
    : String(clientAnswer) === answer;
}

function normalizedPair(first, second) {
  return String.fromCodePoint(first, second).normalize("NFC").codePointAt(0);
}
