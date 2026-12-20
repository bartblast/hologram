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

function numberText(number) {
  if (number < 52) {
    return "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"[number];
  }

  return numberText(Math.floor((number - 52) / 10)) + ((number - 52) % 10);
}
