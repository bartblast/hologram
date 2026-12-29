"use strict";

// The functions here are written apart from the Elixir code that builds the real literals, so the
// tests can state runs instead of encoded text.

// Returns the literal UnicodeRuns.decodeCovering() takes for the given runs, each as the number of
// its characters and its text.
export function coveringRunsLiteral(runs) {
  const texts = distinct(runs.map(([_count, text]) => text));
  const extraLengths = runs.map(([count]) => count - 1);
  const textIndexes = runs.map(([_count, text]) => texts.indexOf(text));

  return `${texts.join(";")} ${numbersText([...extraLengths, ...textIndexes])}`;
}

// Returns the listed and groups fields of the regex literal RegexUnicode takes, for the names of the
// properties, the names of the scripts and the given sorted runs, each as its first code point, its
// last one and the names of its properties.
export function listedLiterals(properties, scripts, runs) {
  const groups = [
    [properties, properties],
    [
      scripts,
      ["sc", "scx"].flatMap((prefix) =>
        scripts.map((script) => `${prefix}=${script}`),
      ),
    ],
  ].map(([names, propertyNames]) => ({
    names: names.join(" "),
    runs: coveringRunsLiteral(
      runs.map(([first, last, runNames]) => [
        last - first + 1,
        gapsText(propertyNames, runNames),
      ]),
    ),
  }));

  return {
    groups,
    listed: runsLiteral(runs.map(([first, last]) => [first, last, ""])),
  };
}

// Returns the number text of the given integers.
export function numbersText(numbers) {
  return numbers.map(numberText).join("");
}

// Returns the literal UnicodeRuns.decode() takes for the given sorted runs, each as its first code
// point, its last one and its text.
export function runsLiteral(runs) {
  const texts = distinct(runs.map(([_first, _last, text]) => text));

  const gaps = runs.map(([first], index) =>
    index === 0 ? first : first - runs[index - 1][1],
  );

  const extraLengths = runs.map(([first, last]) => last - first);
  const textIndexes = runs.map(([_first, _last, text]) => texts.indexOf(text));

  return `${texts.join(";")} ${numbersText([...gaps, ...extraLengths, ...textIndexes])}`;
}

function distinct(texts) {
  return [...new Set(texts)];
}

function gapsText(groupNames, runNames) {
  const indexes = groupNames.flatMap((name, index) =>
    runNames.includes(name) ? [index] : [],
  );

  return numbersText(
    indexes.map((index, i) => (i === 0 ? index : index - indexes[i - 1] - 1)),
  );
}

function numberText(number) {
  if (number < 52) {
    return "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"[number];
  }

  return numberText(Math.floor((number - 52) / 10)) + ((number - 52) % 10);
}
