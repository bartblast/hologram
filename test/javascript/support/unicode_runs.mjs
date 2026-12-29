"use strict";

// Returns the literal UnicodeRuns.decode() takes for the given sorted runs, each as its first code
// point, its last one and its text. It's written apart from the Elixir code that builds the real
// literals, so the tests can state runs instead of encoded text.
export function runsLiteral(runs) {
  const texts = [...new Set(runs.map(([_first, _last, text]) => text))];

  const gaps = runs.map(([first], index) =>
    index === 0 ? first : first - runs[index - 1][1],
  );

  const extraLengths = runs.map(([first, last]) => last - first);
  const textIndexes = runs.map(([_first, _last, text]) => texts.indexOf(text));

  const numbers = [...gaps, ...extraLengths, ...textIndexes];

  return `${texts.join(";")} ${numbers.map(numberText).join("")}`;
}

// The server's answers about the characters the tests use. The port of the tokenizer and
// ERTS.graphemes read ERTS.unicodeLiterals once, on the first use, and the whole suite runs in one
// process, so every test that needs the answers sets these.
export const UNICODE_LITERALS = {
  graphemes: {
    classes: runsLiteral([
      [0x00, 0x1f, "c"],
      [0x7f, 0x9f, "c"],
      [0x0300, 0x036f, "e"],
      [0x0600, 0x0600, "p"],
      [0x0915, 0x0939, "i"],
      [0x093f, 0x093f, "s"],
      [0x094d, 0x094d, "k"],
      [0x1100, 0x115f, "L"],
      [0x1160, 0x11a7, "V"],
      [0x11a8, 0x11ff, "T"],
      [0x200d, 0x200d, "z"],
      [0x2764, 0x2764, "x"],
      [0x1f1e6, 0x1f1ff, "r"],
      [0x1f468, 0x1f469, "x"],
    ]),
    zwjJoins: true,
  },
  identifiers: {
    classes: runsLiteral([
      [0xb7, 0xb7, "continue"],
      [0xe9, 0xe9, "start"],
      [0x0301, 0x0301, "continue"],
      [0x03a9, 0x03a9, "atom"],
      [0x03bc, 0x03bc, "start"],
      [0x0431, 0x0431, "start"],
      [0x65e5, 0x65e5, "start"],
      [0x672c, 0x672c, "start"],
      [0x72d0, 0x72d0, "start"],
      [0x8a9e, 0x8a9e, "start"],
      [0x11301, 0x11301, "continue"],
    ]),
    names:
      "Latin,Avestan,Carian,Coptic,Cyrillic,Duployan,Elbasan,Georgian,Glagolitic,Gothic,Grantha,Greek,Gunjala_Gondi,Han,Han with Bopomofo,Japanese,Korean,Lydian,Mahajani,Old_Permic,Shavian,Tamil",
    normalizations: [[0xb5, 0x03bc]],
    scripts: runsLiteral([
      // All the names but Cyrillic, Grantha and Tamil.
      [0xb7, 0xb7, "abcdfghijlmnopqrstu"],
      // Every script.
      [0x03bc, 0x03bc, ""],
    ]),
  },
};

function numberText(number) {
  if (number < 52) {
    return "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"[number];
  }

  return numberText(Math.floor((number - 52) / 10)) + ((number - 52) % 10);
}
