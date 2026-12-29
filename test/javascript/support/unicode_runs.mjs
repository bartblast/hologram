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

function numberText(number) {
  if (number < 52) {
    return "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"[number];
  }

  return numberText(Math.floor((number - 52) / 10)) + ((number - 52) % 10);
}
