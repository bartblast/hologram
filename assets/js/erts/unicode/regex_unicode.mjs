"use strict";

import UnicodeRuns from "./runs.mjs";

// The last code point of plane 3. The planes after it have no characters that only some Unicode
// versions assign.
const PLANE_3_LAST = 0x3ffff;

// Gives the characters that have a regex property (\p{...}) the way the server's PCRE2 does, from
// what the browser knows and the literals Hologram.Compiler.UnicodeDifferences builds:
//   - unassigned: the runs of the characters unassigned on the server (see UnicodeRuns).
//   - regex:
//     - listed: the runs of the characters a browser can get wrong.
//     - groups: the properties, in two groups. The first one has the categories and the binary
//       properties, the second one the scripts. Each has:
//       - names: the properties, separated by spaces. A script stands for two properties: with n
//         scripts, the one at index i is sc=... at index i and scx=... at index i + n.
//       - runs: which of the properties each listed character has on the server. The runs cover the
//         positions of the listed characters, counted from 0. The text of a run is a number text
//         with the gap before each index, which is how many indexes it skips after the previous one.
//     - bidi: the runs of all characters with their bidi class, like "AL". No browser knows the
//       bidi classes.
//     - unassignedProperties: the properties of an unassigned character that isn't listed, separated
//       by spaces.
//     - whole: by name, the runs of all the characters of each other property no browser has. These
//       properties aren't in groups.
//     - unassigned: when PCRE2 lacks more characters than the first literal has, the runs of those.
//
// A property is named as in parsed regexes, like "Lu", "sc=Grek", "scx=Grek" or "bidiAL". Any other
// name, or one the server doesn't know, raises an error. Of the special properties only "Any" has data,
// the others, like "Xan", don't.
export default class RegexUnicode {
  #charSets = new Map();
  // The index of each property in its group, and the runs of the group with the Sets of indexes.
  #entries = new Map();
  #listed;
  #newlyAssigned;
  #regex;
  #unassigned;
  #unassignedProperties;

  constructor({unassigned, regex}) {
    const [properties, scripts] = regex.groups;
    const scriptNames = $.#split(scripts.names);

    this.#addEntries($.#split(properties.names), properties.runs);

    this.#addEntries(
      ["sc", "scx"].flatMap((prefix) =>
        scriptNames.map((name) => `${prefix}=${name}`),
      ),
      scripts.runs,
    );

    this.#listed = $.#ranges(regex.listed);
    this.#regex = regex;

    this.#unassigned = [unassigned, regex.unassigned]
      .filter((literal) => literal !== undefined)
      .flatMap((literal) => $.#ranges(literal))
      .sort(([first1], [first2]) => first1 - first2);

    this.#unassignedProperties = new Set($.#split(regex.unassignedProperties));
  }

  // Returns the characters that have any of the given properties, as two texts for the inside of a
  // JS character class in a regex with the u flag:
  //   - content: the properties the browser knows, and the characters it lacks.
  //   - removed: the characters in content that have none of the properties on the server.
  // Characters are there only when this browser gets them wrong.
  charSet(properties) {
    const key = properties.join(" ");
    let charSet = this.#charSets.get(key);

    if (charSet === undefined) {
      charSet = this.#buildCharSet(properties);
      this.#charSets.set(key, charSet);
    }

    return charSet;
  }

  // Tells whether charSet() can take the property.
  hasProperty(property) {
    // The first check saves reading the runs again
    return (
      this.#charSets.has(property) ||
      this.#entries.has(property) ||
      this.#wholeRanges(property) !== null
    );
  }

  // Returns the sorted ranges of the unassigned characters that aren't listed, each as its first and
  // last code point. All of them have the same properties.
  unassignedRanges() {
    return $.#subtract(this.#unassigned, this.#listed);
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

  static #classContent(ranges) {
    const escape = (codePoint) => `\\u{${codePoint.toString(16)}}`;

    return ranges
      .map(([first, last]) =>
        first === last ? escape(first) : `${escape(first)}-${escape(last)}`,
      )
      .join("");
  }

  // Returns the Set of the indexes a text of a group's runs stands for.
  static #indexes(text) {
    let nextIndex = 0;

    return new Set(
      UnicodeRuns.numbers(text).map((gap) => {
        const index = nextIndex + gap;
        nextIndex = index + 1;

        return index;
      }),
    );
  }

  static #isInBrowser(property) {
    try {
      RegExp(`\\p{${property}}`, "u");
      return true;
    } catch {
      return false;
    }
  }

  static #ranges(literal) {
    const ranges = [];

    UnicodeRuns.each(UnicodeRuns.decode(literal), (first, last) =>
      ranges.push([first, last]),
    );

    return ranges;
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

  #addEntries(names, literal) {
    const runs = UnicodeRuns.decodeCovering(literal, $.#indexes);

    names.forEach((name, index) => this.#entries.set(name, {index, runs}));
  }

  #buildCharSet(properties) {
    const added = [];
    const removed = [];

    const whole = [];
    const inBrowser = [];

    // Which listed characters have any of the properties, by position.
    const listedAnswers = [];

    let isUnassignedInBrowser = false;
    let isUnassignedOnServer = false;

    for (const property of properties) {
      const wholeRanges = this.#wholeRanges(property);

      if (wholeRanges) {
        whole.push(...wholeRanges);
        continue;
      }

      const {index, runs} = this.#entry(property);
      const isKnown = $.#isInBrowser(property);

      UnicodeRuns.each(runs, (first, last, indexes) => {
        if (indexes.has(index)) {
          for (let position = first; position <= last; position++) {
            listedAnswers[position] = true;
          }
        }
      });

      if (isKnown) {
        inBrowser.push(`\\p{${property}}`);
      }

      if (this.#unassignedProperties.has(property)) {
        isUnassignedOnServer = true;
        isUnassignedInBrowser ||= isKnown;
      }
    }

    const browserContent = inBrowser.join("");
    const browserRegex = new RegExp(`[${browserContent}]`, "u");

    const compare = (codePoint, isOnServer) => {
      if (browserRegex.test(String.fromCodePoint(codePoint)) !== isOnServer) {
        if (isOnServer) {
          $.#addRange(added, codePoint, codePoint);
        } else if (
          !whole.some(
            ([first, last]) => first <= codePoint && codePoint <= last,
          )
        ) {
          $.#addRange(removed, codePoint, codePoint);
        }
      }
    };

    let position = 0;

    for (const [first, last] of this.#listed) {
      for (let codePoint = first; codePoint <= last; codePoint++) {
        compare(codePoint, listedAnswers[position++] === true);
      }
    }

    // A character unassigned in the browser too needs no comparison: when its properties differ, it's
    // among the listed ones, at least for the browsers the list was built with.
    if (isUnassignedOnServer && !isUnassignedInBrowser) {
      added.push(...this.unassignedRanges());
    } else {
      for (const codePoint of this.#newlyAssignedCodePoints()) {
        compare(codePoint, isUnassignedOnServer);
      }
    }

    return {
      content: browserContent + $.#classContent([...added, ...whole]),
      removed: $.#classContent(removed),
    };
  }

  #entry(property) {
    const entry = this.#entries.get(property);

    if (entry === undefined) {
      throw new Error(`unknown regex property: ${property}`);
    }

    return entry;
  }

  // Returns the code points of unassignedRanges() that are assigned in the browser.
  #newlyAssignedCodePoints() {
    if (this.#newlyAssigned === undefined) {
      this.#newlyAssigned = [];

      for (const [first, last] of this.unassignedRanges()) {
        for (
          let codePoint = first;
          codePoint <= Math.min(last, PLANE_3_LAST);
          codePoint++
        ) {
          if (/\P{Cn}/u.test(String.fromCodePoint(codePoint))) {
            this.#newlyAssigned.push(codePoint);
          }
        }
      }
    }

    return this.#newlyAssigned;
  }

  // Returns the ranges of a property whose characters are all in the data, or null for another one.
  #wholeRanges(property) {
    if (Object.hasOwn(this.#regex.whole, property)) {
      return $.#ranges(this.#regex.whole[property]);
    }

    const ranges = [];

    if (property.startsWith("bidi")) {
      UnicodeRuns.each(
        UnicodeRuns.decodeCovering(this.#regex.bidi),
        (first, last, bidiClass) => {
          if (property === `bidi${bidiClass}`) {
            ranges.push([first, last]);
          }
        },
      );
    }

    return ranges.length === 0 ? null : ranges;
  }
}

const $ = RegexUnicode;
