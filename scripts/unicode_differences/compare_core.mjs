"use strict";

// Finds the characters for which the client classes don't give the server's answer. It imports
// nothing from Node, so it can run in any browser.

import IdentifierUnicode from "../../assets/js/erts/unicode/identifier_unicode.mjs";
import RegexUnicode from "../../assets/js/erts/unicode/regex_unicode.mjs";
import StringUnicode from "../../assets/js/erts/unicode/string_unicode.mjs";
import Type from "../../assets/js/type.mjs";

const MAX_CODE_POINT = 0x10ffff;

// The elements of the tuple caseTable() gives.
const CASE_INDEXES = {uppercase: 0, lowercase: 1, titlecase: 2, casefold: 3};

const SURROGATES_FIRST = 0xd800;
const SURROGATES_LAST = 0xdfff;

// Every character but the surrogates, in ranges whose characters all take the same number of UTF-16
// units. U+FBFF and U+FC00 are apart because JavaScriptCore takes the two next to each other for a
// surrogate pair, which says nothing about its Unicode data.
const TEXT_RANGES = [
  [0, SURROGATES_FIRST - 1],
  [SURROGATES_LAST + 1, 0xfbff],
  [0xfc00, 0xffff],
  [0x10000, MAX_CODE_POINT],
];

const HANGUL_LV_FIRSTS = [0x10ff, 0x1100, 0x1112, 0x1113];
const HANGUL_LV_SECONDS = [0x1160, 0x1161, 0x1175, 0x1176];

const HANGUL_LVT_FIRSTS = [
  0xabff, 0xac00, 0xac01, 0xac1b, 0xac1c, 0xd788, 0xd789, 0xd7a3, 0xd7a4,
];

const HANGUL_LVT_SECONDS = [0x11a7, 0x11a8, 0x11c2, 0x11c3];

const COMPARERS = {
  identifiers: compareIdentifiers,
  regex: compareRegex,
  strings: compareStrings,
};

// Takes the server's answers by part, and the client literals. Returns the differences by part.
// Only the parts that have answers are compared.
export function compare({answers, literals}) {
  const differences = Object.entries(answers).map(([part, partAnswers]) => [
    part,
    COMPARERS[part](partAnswers, literals),
  ]);

  return Object.fromEntries(differences);
}

// Takes the server's answers about identifiers, with its runs as [first, last, class, scripts] and
// its normalizations as [from, to], and the client literals {identifiers}. Returns the sorted ranges
// of the characters with another class, normalization or scripts. The scripts are compared only for
// the characters in the runs.
function compareIdentifiers({runs, normalizations}, literals) {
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
//
// The characters unassigned on the server that aren't in the list must also have the properties the
// literal gives them on the server, whatever this browser says. A newer browser can assign them, and
// the client relies on the literal then.
function compareRegex(answers, literals) {
  const client = new RegexUnicode(literals);
  const texts = TEXT_RANGES.map(([first, last]) => textOf(first, last));
  const isUnassigned = new Uint8Array(MAX_CODE_POINT + 1);

  const unassignedProperties = new Set(
    literals.regex.unassignedProperties.split(" "),
  );

  const differences = {};

  fill(isUnassigned, client.unassignedRanges(), 1);

  // No text of the server has surrogates.
  isUnassigned.fill(0, SURROGATES_FIRST, SURROGATES_LAST + 1);

  for (const [property, ranges] of Object.entries(answers)) {
    const {content, removed} = client.charSet([property]);

    const actual = new Uint8Array(MAX_CODE_POINT + 1);
    const expected = new Uint8Array(MAX_CODE_POINT + 1);

    fillMatches(actual, texts, content, 1);

    if (removed !== "") {
      fillMatches(actual, texts, removed, 0);
    }

    fill(expected, ranges, 1);
    expected.fill(0, SURROGATES_FIRST, SURROGATES_LAST + 1);

    // The data has all the characters of these, so it says nothing else about the unassigned ones.
    const isWhole =
      property in literals.regex.whole || property.startsWith("bidi");

    const unassignedAnswer = unassignedProperties.has(property) ? 1 : 0;
    const differing = [];

    for (let codePoint = 0; codePoint <= MAX_CODE_POINT; codePoint++) {
      if (
        actual[codePoint] !== expected[codePoint] ||
        (!isWhole &&
          isUnassigned[codePoint] === 1 &&
          expected[codePoint] !== unassignedAnswer)
      ) {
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
// the client literals {strings}. Returns, by question, the sorted ranges of the characters answered
// differently, each as its first and last code point. For compose it returns the pairs.
function compareStrings({compose, ...answers}, literals) {
  const client = new StringUnicode(literals.strings);
  const differences = {compose: comparePairs(client, compose, answers)};

  // The server's combining class of each character.
  const classes = new Uint8Array(MAX_CODE_POINT + 1);

  for (const [first, last, ccc] of answers.ccc) {
    classes.fill(Number(ccc), first, last + 1);
  }

  for (const [question, runs] of Object.entries(answers)) {
    differences[question] = compareRuns(
      question,
      runs,
      answerReader(question, client, literals.strings.categories, classes),
    );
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

// Returns the function that reads the client's answer to the question about a character out of the
// terms. The answer has the form of the server's one, with absolute code points, or is null when a
// term can't be the server's one. The function also takes the server's answer, which only the
// compatibility tag needs.
function answerReader(question, client, categories, classes) {
  if (question in CASE_INDEXES) {
    return (codePoint) => {
      const mapping = client.caseTable(codePoint)[CASE_INDEXES[question]];

      return Type.isList(mapping) ? Type.listToArray(mapping) : [mapping];
    };
  }

  switch (question) {
    case "canonical":
      return (codePoint) =>
        decomposedCodePoints(client.unicodeTable(codePoint)[1], classes);

    case "category": {
      const codes = new Map(
        categories.split(",").map((item) => {
          const [code, ...names] = item.split(" ");

          return [names.join(" "), code];
        }),
      );

      return (codePoint) => {
        const category = client.lookupCategory(codePoint);
        const atoms = Type.isTuple(category) ? category : [category];

        return (
          codes.get(atoms.map((atom) => Type.atomToString(atom)).join(" ")) ??
          null
        );
      };
    }

    case "ccc":
      return (codePoint) => String(client.unicodeTable(codePoint)[0]);

    case "compat":
      return (codePoint) => {
        const compat = client.unicodeTable(codePoint)[2];

        return Type.isList(compat)
          ? []
          : decomposedCodePoints(compat[1], classes);
      };

    // The tag is read out of the decomposition. When only one of the two has a decomposition, the
    // character is among the differences of compat, so it isn't one of the tag's too.
    case "compat_tag":
      return (codePoint, answer) => {
        const compat = client.unicodeTable(codePoint)[2];

        return Type.isList(compat) || answer === ""
          ? answer
          : Type.atomToString(compat[0]);
      };

    default:
      return (codePoint) => Type.atomToString(client.is(question, codePoint));
  }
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
    const composed = client.composePair(first, second);

    if ((Type.isFalse(composed) ? false : composed) !== answer) {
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

function compareRuns(question, runs, answerFn) {
  const ranges = [];
  let nextCodePoint = 0;

  for (const [first, last, answer] of runs) {
    if (first !== nextCodePoint) {
      throw new Error(`no ${question} answer for ${nextCodePoint}`);
    }

    nextCodePoint = last + 1;

    for (let codePoint = first; codePoint <= last; codePoint++) {
      if (!isSameAnswer(answerFn(codePoint, answer), answer, codePoint)) {
        addToRanges(ranges, codePoint);
      }
    }
  }

  if (nextCodePoint !== MAX_CODE_POINT + 1) {
    throw new Error(`no ${question} answer for ${nextCodePoint}`);
  }

  return ranges;
}

// Returns the code points of a decomposition term, or null when a combining class in it isn't the
// server's one.
function decomposedCodePoints(decomposition, classes) {
  const items = Type.listToArray(decomposition);

  return items.every(([ccc, codePoint]) => ccc === classes[codePoint])
    ? items.map(([_ccc, codePoint]) => codePoint)
    : null;
}

function fill(characters, ranges, value) {
  for (const [first, last] of ranges) {
    characters.fill(value, first, last + 1);
  }
}

// Gives the value to the characters of the texts of TEXT_RANGES that match the class content.
function fillMatches(characters, texts, content, value) {
  const regex = new RegExp(`[${content}]+`, "gu");

  TEXT_RANGES.forEach(([textFirst], index) => {
    const unitsPerCharacter = textFirst > 0xffff ? 2 : 1;

    for (const match of texts[index].matchAll(regex)) {
      const first = textFirst + match.index / unitsPerCharacter;

      characters.fill(
        value,
        first,
        first + match[0].length / unitsPerCharacter,
      );
    }
  });
}

// The server's answer is a word, or a list of code points given as distances from the character.
function isSameAnswer(clientAnswer, answer, codePoint) {
  return Array.isArray(answer)
    ? clientAnswer?.length === answer.length &&
        answer.every((offset, index) => {
          return clientAnswer[index] === codePoint + offset;
        })
    : clientAnswer === answer;
}

function normalizedPair(first, second) {
  return String.fromCodePoint(first, second).normalize("NFC").codePointAt(0);
}

// Returns the text of the characters from the first to the last one, in order.
function textOf(first, last) {
  const chars = [];

  for (let codePoint = first; codePoint <= last; codePoint++) {
    chars.push(String.fromCodePoint(codePoint));
  }

  return chars.join("");
}
