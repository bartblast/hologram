"use strict";

// Finds the characters for which the client class doesn't give the server's answer. It imports
// nothing from Node, so it can run in any browser.

import StringUnicode from "../../assets/js/erts/unicode/string_unicode.mjs";

const MAX_CODE_POINT = 0x10ffff;

const HANGUL_LV_FIRSTS = [0x10ff, 0x1100, 0x1112, 0x1113];
const HANGUL_LV_SECONDS = [0x1160, 0x1161, 0x1175, 0x1176];

const HANGUL_LVT_FIRSTS = [
  0xabff, 0xac00, 0xac01, 0xac1b, 0xac1c, 0xd788, 0xd789, 0xd7a3, 0xd7a4,
];

const HANGUL_LVT_SECONDS = [0x11a7, 0x11a8, 0x11c2, 0x11c3];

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
        const range = ranges.at(-1);

        if (range?.[1] === codePoint - 1) {
          range[1] = codePoint;
        } else {
          ranges.push([codePoint, codePoint]);
        }
      }
    }
  }

  if (nextCodePoint !== MAX_CODE_POINT + 1) {
    throw new Error(`no ${question} answer for ${nextCodePoint}`);
  }

  return ranges;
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
