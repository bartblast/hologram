"use strict";

// The numbers below this one are written as one letter.
const LETTER_COUNT = 52;

// Reads the values of character runs, which Hologram.Compiler.UnicodeRuns writes as one string, like
// "Lu;Cn abcdab". It has two parts with a space between them:
//   - the different value texts, separated by semicolons. A text is a word, or a comma-separated
//     list of decimal integers, each the difference between a code point and the run's character.
//     An empty text is an empty list. A class can give its texts another meaning, which its own
//     comment describes, and have decode() turn them into other values.
//   - the sorted runs, as a number text with three parts, one after another, each with one number
//     per run:
//     - the gaps. A gap is the difference between the run's first code point and the last one of the
//       previous run (0 for the first run).
//     - the lengths minus 1.
//     - the indexes of the runs' texts.
// Without runs the string is a space.
//
// When the runs cover everything from 0 to the end of the last one, the number text can leave the
// gaps out. decodeCovering() reads such a string.
//
// A number text has no separators. A number below 52 is one letter, a-z and then A-Z. A bigger
// number n is the text of div(n - 52, 10) followed by the digit rem(n - 52, 10). So a letter starts
// a number, and each digit after it extends it: n = n * 10 + digit + 52.
export default class UnicodeRuns {
  // Returns the integers of a list text, each added to the given code point.
  static codePoints(text, codePoint) {
    if (text === "") {
      return [];
    }

    return text.split(",").map((item) => codePoint + Number(item));
  }

  // Turns a literal into the runs find() and each() take, which give what toValue() returns for a
  // run's text. It's called once for each different text, so runs with equal texts share the value.
  // Without runs it's called with an empty text.
  static decode(literal, toValue) {
    return $.#decode(literal, true, toValue);
  }

  // Does what decode() does, for a literal without gaps.
  static decodeCovering(literal, toValue) {
    return $.#decode(literal, false, toValue);
  }

  // Calls the function with the first code point, the last one and the value of each run, in order.
  static each(runs, fn) {
    runs.values.forEach((value, index) =>
      fn(runs.firsts[index], runs.lasts[index], value),
    );
  }

  // Returns the value of the run the code point is in, or undefined when it's in none.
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
        return runs.values[middle];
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

  static #decode(literal, hasGaps, toValue = (text) => text) {
    const [textsPart, numbersPart] = literal.split(" ");
    const textValues = textsPart.split(";").map((text) => toValue(text));
    const numbers = $.numbers(numbersPart);
    const count = numbers.length / (hasGaps ? 3 : 2);
    const lengthsStart = hasGaps ? count : 0;
    const firsts = new Int32Array(count);
    const lasts = new Int32Array(count);
    const values = [];
    let last = hasGaps ? 0 : -1;

    for (let i = 0; i < count; i++) {
      firsts[i] = last + (hasGaps ? numbers[i] : 1);
      last = firsts[i] + numbers[lengthsStart + i];
      lasts[i] = last;
      values.push(textValues[numbers[lengthsStart + count + i]]);
    }

    return {firsts, lasts, values};
  }
}

const $ = UnicodeRuns;
