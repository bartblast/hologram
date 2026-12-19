"use strict";

// Reads the values of character runs, which Hologram.Compiler.UnicodeRuns writes as a literal
// {k, r, v}, with the numbers in r and v in base 36:
//   - k: the different value texts. A text is a word, or a comma-separated list of decimal
//     integers, where "@n" stands for the code point plus n. An empty text is an empty list.
//     A class can give its texts another meaning, which its own comment describes.
//   - r: the runs, sorted and separated by spaces, each as "gap.length". The gap is the difference
//     between the run's first code point and the last one of the previous run (0 for the first
//     run). The length is left out, with its dot, when the run has one character.
//   - v: for each run, the index of its text in k, separated by spaces.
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
    const ranges = $.#split(literal.r);
    const firsts = new Int32Array(ranges.length);
    const lasts = new Int32Array(ranges.length);
    let last = 0;

    ranges.forEach((range, index) => {
      const [gap, length = "1"] = range.split(".");

      firsts[index] = last + parseInt(gap, 36);
      last = firsts[index] + parseInt(length, 36) - 1;
      lasts[index] = last;
    });

    const texts = $.#split(literal.v).map(
      (index) => literal.k[parseInt(index, 36)],
    );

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

  static #split(text) {
    return text === "" ? [] : text.split(" ");
  }
}

const $ = UnicodeRuns;
