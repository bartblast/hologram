"use strict";

import UnicodeRuns from "./runs.mjs";

// Answers which characters have a regex property (\p{...}) the way the server's PCRE2 does, from what
// the browser knows and the literals Hologram.Compiler.UnicodeDifferences builds:
//   - unassigned: the runs of the characters unassigned on the server (see UnicodeRuns).
//   - regex:
//     - names: the properties, separated by spaces.
//     - runs: the characters a browser can get wrong, each with the indexes in names of all its
//       properties on the server.
//     - unassignedProperties: the properties of an unassigned character that isn't in runs, separated
//       by spaces.
//     - whole: by name, the runs of all the characters of each property no browser has. These
//       properties aren't in names.
//     - unassigned: when PCRE2 lacks more characters than the first literal has, the runs of those.
//
// An answer comes from the first of these that has one: the property's whole runs, the character's
// run, the answer every unassigned character gets, the browser. A property the browser doesn't know
// has no characters there.
//
// A property is named as in Hologram.Compiler.RegexUnicode.property_names/0, like "Lu", "sc=Grek" or
// "scx=Grek". Any other name, or one the server doesn't know, raises an error.
export default class RegexUnicode {
  #browserRegexes = new Map();
  #indexes;
  #propertyIndexes;
  #runs;
  #unassigned;
  #unassignedProperties;
  #whole = new Map();

  constructor({unassigned, regex}) {
    this.#indexes = new Map(
      $.#split(regex.names).map((name, index) => [name, index]),
    );

    // The indexes by the text of a run, since many runs have the same text.
    this.#propertyIndexes = new Map(
      regex.runs.k.map((text) => [
        text,
        new Set(UnicodeRuns.codePoints(text, 0)),
      ]),
    );

    this.#runs = UnicodeRuns.decode(regex.runs);

    this.#unassigned = [unassigned, regex.unassigned]
      .filter((literal) => literal !== undefined)
      .map((literal) => UnicodeRuns.decode(literal));

    this.#unassignedProperties = new Set($.#split(regex.unassignedProperties));

    for (const [property, literal] of Object.entries(regex.whole)) {
      this.#whole.set(property, UnicodeRuns.decode(literal));
    }
  }

  // Returns how the property's characters on the server differ from the browser's:
  //   - isInBrowser: whether to start from the browser's characters. If not, because the browser
  //     doesn't know the property or it's a whole one, start from none.
  //   - added, removed: the sorted ranges of the characters to add and to leave out, each as its
  //     first and last code point.
  //   - unassigned: whether to add the characters of unassignedRanges() or to leave them out.
  // A character in added is added even when it's in unassignedRanges().
  differences(property) {
    this.#validate(property);

    const added = [];
    const removed = [];
    const whole = this.#whole.get(property);

    if (whole) {
      UnicodeRuns.each(whole, (first, last) => added.push([first, last]));
    } else {
      const index = this.#indexes.get(property);

      UnicodeRuns.each(this.#runs, (first, last, text) => {
        $.#addRange(
          this.#propertyIndexes.get(text).has(index) ? added : removed,
          first,
          last,
        );
      });
    }

    return {
      isInBrowser: !whole && this.#browserRegex(property) !== null,
      added,
      removed,
      unassigned: this.#unassignedProperties.has(property),
    };
  }

  // Tells whether the character has the property. Takes a code point in 0..0x10FFFF.
  matches(property, codePoint) {
    this.#validate(property);

    const whole = this.#whole.get(property);

    if (whole) {
      return UnicodeRuns.find(whole, codePoint) !== undefined;
    }

    const text = UnicodeRuns.find(this.#runs, codePoint);

    if (text !== undefined) {
      return this.#propertyIndexes.get(text).has(this.#indexes.get(property));
    }

    if (
      this.#unassigned.some(
        (runs) => UnicodeRuns.find(runs, codePoint) !== undefined,
      )
    ) {
      return this.#unassignedProperties.has(property);
    }

    const regex = this.#browserRegex(property);

    return regex !== null && regex.test(String.fromCodePoint(codePoint));
  }

  // Returns the sorted ranges of the unassigned characters that have no run of their own, which are
  // the same for every property.
  unassignedRanges() {
    const ranges = [];

    for (const runs of this.#unassigned) {
      UnicodeRuns.each(runs, (first, last) => ranges.push([first, last]));
    }

    ranges.sort(([first1], [first2]) => first1 - first2);

    const listed = [];
    UnicodeRuns.each(this.#runs, (first, last) => listed.push([first, last]));

    return $.#subtract(ranges, listed);
  }

  // Adds a range after the others, joined with the last one when they touch.
  static #addRange(ranges, first, last) {
    const previous = ranges.at(-1);

    if (previous?.[1] === first - 1) {
      previous[1] = last;
    } else {
      ranges.push([first, last]);
    }
  }

  static #split(text) {
    return text === "" ? [] : text.split(" ");
  }

  // Both lists are sorted, and the ranges of each don't overlap.
  static #subtract(ranges, subtracted) {
    const result = [];
    let index = 0;

    for (const [first, last] of ranges) {
      let nextFirst = first;

      while (index < subtracted.length && subtracted[index][1] < first) {
        index++;
      }

      // The last subtracted range can go into the next range too, so the index stays on it.
      for (let i = index; subtracted[i]?.[0] <= last; i++) {
        if (subtracted[i][0] > nextFirst) {
          $.#addRange(result, nextFirst, subtracted[i][0] - 1);
        }

        nextFirst = subtracted[i][1] + 1;
      }

      if (nextFirst <= last) {
        $.#addRange(result, nextFirst, last);
      }
    }

    return result;
  }

  // Returns the regex that matches a character with the property, or null when the browser doesn't
  // know the property.
  #browserRegex(property) {
    let regex = this.#browserRegexes.get(property);

    if (regex === undefined) {
      try {
        regex = new RegExp(`^\\p{${property}}`, "u");
      } catch {
        regex = null;
      }

      this.#browserRegexes.set(property, regex);
    }

    return regex;
  }

  #validate(property) {
    if (!this.#indexes.has(property) && !this.#whole.has(property)) {
      throw new Error(`unknown regex property: ${property}`);
    }
  }
}

const $ = RegexUnicode;
