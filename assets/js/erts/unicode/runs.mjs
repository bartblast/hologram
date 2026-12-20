"use strict";

// The numbers below this one are written as one letter.
const LETTER_COUNT = 52;

// Reads the values of character runs, which Hologram.Compiler.UnicodeRuns writes as a literal
// {k, r}:
//   - k: the different value texts. A text is a word, or a comma-separated list of decimal
//     integers, where "@n" stands for the code point plus n. An empty text is an empty list.
//     A class can give its texts another meaning, which its own comment describes, and turn them
//     into other values before decode(). Then each() and find() give those values.
//   - r: the sorted runs, as a number text with three parts, one after another, each with one number
//     per run:
//     - the gaps. A gap is the difference between the run's first code point and the last one of the
//       previous run (0 for the first run).
//     - the lengths minus 1.
//     - the indexes of the runs' texts in k.
//
// A number text has no separators. A number below 52 is one letter, a-z and then A-Z. A bigger
// number n is the text of div(n - 52, 10) followed by the digit rem(n - 52, 10). So a letter starts
// a number, and each digit after it extends it: n = n * 10 + digit + 52.
export default class UnicodeRuns {
  // Returns the integers of a list text at the given code point.
  static codePoints(text, codePoint) {
    if (text === "") {
      return [];
    }

    return text
      .split(",")
      .map((item) =>
        item[0] === "@" ? codePoint + Number(item.slice(1)) : Number(item),
      );
  }

  // Turns a literal into the runs find() and each() take.
  static decode(literal) {
    const numbers = $.numbers(literal.r);
    const count = numbers.length / 3;
    const firsts = new Int32Array(count);
    const lasts = new Int32Array(count);
    const texts = [];
    let last = 0;

    for (let i = 0; i < count; i++) {
      firsts[i] = last + numbers[i];
      last = firsts[i] + numbers[count + i];
      lasts[i] = last;
      texts.push(literal.k[numbers[2 * count + i]]);
    }

    return {firsts, lasts, texts};
  }

  // Calls the function with the first code point, the last one and the text of each run, in order.
  static each(runs, fn) {
    runs.texts.forEach((text, index) =>
      fn(runs.firsts[index], runs.lasts[index], text),
    );
  }

  // Returns the text of the run the code point is in, or undefined when it's in none.
  static find(runs, codePoint) {
    let low = 0;
    let high = runs.firsts.length - 1;

    while (low <= high) {
      const middle = (low + high) >>> 1;

      if (codePoint < runs.firsts[middle]) {
        high = middle - 1;
      } else if (codePoint > runs.lasts[middle]) {
        low = middle + 1;
      } else {
        return runs.texts[middle];
      }
    }

    return undefined;
  }

  // Returns the integers of a number text.
  static numbers(text) {
    const numbers = [];

    for (const char of text) {
      if (char <= "9") {
        numbers.push(numbers.pop() * 10 + Number(char) + LETTER_COUNT);
      } else {
        numbers.push(parseInt(char, 36) - 10 + (char < "a" ? 26 : 0));
      }
    }

    return numbers;
  }
}

const $ = UnicodeRuns;
