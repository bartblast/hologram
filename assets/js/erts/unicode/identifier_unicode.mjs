"use strict";

import UnicodeRuns from "./runs.mjs";

// The scripts no browser knows, which stand for writing systems that mix several scripts. Their
// characters are the ones of the scripts listed here (UTS 39, 5.1).
const COMBINED_SCRIPTS = {
  "Han with Bopomofo": ["Han", "Bopomofo"],
  Japanese: ["Han", "Hiragana", "Katakana"],
  Korean: ["Han", "Hangul"],
};

const EVERY_SCRIPT_REGEX = /^[\p{scx=Common}\p{scx=Inherited}]/u;

// Answers what Elixir's String.Tokenizer asks about the characters of an identifier the way the
// server does, from what the browser knows and the literal Hologram.Compiler.UnicodeDifferences
// builds:
//   - identifiers:
//     - classes: the runs (see UnicodeRuns) of all the characters from U+0080 up an identifier can
//       have, each with its class.
//     - names: the names of the scripts, separated by commas, in the order the server writes them.
//     - normalizations: the characters the server replaces with another one, each with that one.
//       They have no class.
//     - scripts: the runs of the characters whose scripts a browser can get wrong, each with the
//       indexes of its scripts in names, as a number text (see UnicodeRuns), or an empty text for
//       every script.
//
// Characters below U+0080 have no answers here, since the server handles them in its code.
export default class IdentifierUnicode {
  // The browser's answers to scripts() by code point, kept because asking it is slow.
  #browserScripts = new Map();
  #classes;
  #names;
  #normalizations;
  #scriptRegexes;
  #scripts;

  constructor({identifiers}) {
    this.#classes = UnicodeRuns.decode(identifiers.classes);
    this.#normalizations = new Map(identifiers.normalizations);

    const names = identifiers.names.split(",");
    this.#names = names;

    this.#scriptRegexes = names.map((name) => [name, $.#scriptRegex(name)]);

    this.#scripts = UnicodeRuns.decode({
      k: identifiers.scripts.k.map((text) =>
        text === ""
          ? null
          : UnicodeRuns.numbers(text).map((index) => names[index]),
      ),
      r: identifiers.scripts.r,
    });
  }

  // Returns where the character can stand in an identifier, or null when it can't be in one:
  //   - "start": anywhere.
  //   - "atom": anywhere, but the identifier it starts is only good as an atom.
  //   - "continue": anywhere but at the start.
  classOf(codePoint) {
    return UnicodeRuns.find(this.#classes, codePoint) ?? null;
  }

  // Returns the code point the server puts in the identifier in place of the given one, which is the
  // given one for nearly every character.
  normalize(codePoint) {
    return this.#normalizations.get(codePoint) ?? codePoint;
  }

  // Returns the integer the server keeps the given script names as, or null for every script. Each
  // script has a bit, in the order of the names, starting from the lowest one.
  scriptMask(scripts) {
    return (scripts ?? this.#names).reduce(
      (mask, name) => mask | (1n << BigInt(this.#names.indexOf(name))),
      0n,
    );
  }

  // Returns the names of the character's scripts in the server's order, or null when it goes with
  // every script. Takes a character that has a class.
  scripts(codePoint) {
    const listed = UnicodeRuns.find(this.#scripts, codePoint);

    if (listed !== undefined) {
      return listed;
    }

    let scripts = this.#browserScripts.get(codePoint);

    if (scripts === undefined) {
      scripts = this.#askBrowser(codePoint);
      this.#browserScripts.set(codePoint, scripts);
    }

    return scripts;
  }

  #askBrowser(codePoint) {
    const char = String.fromCodePoint(codePoint);

    if (EVERY_SCRIPT_REGEX.test(char)) {
      return null;
    }

    return this.#scriptRegexes
      .filter(([_name, regex]) => regex?.test(char))
      .map(([name]) => name);
  }

  // Returns the regex that matches a character of the script, or null when the browser doesn't know
  // the script.
  static #scriptRegex(name) {
    const properties = (COMBINED_SCRIPTS[name] ?? [name]).map(
      (script) => `\\p{scx=${script}}`,
    );

    try {
      return new RegExp(`^[${properties.join("")}]`, "u");
    } catch {
      return null;
    }
  }
}

const $ = IdentifierUnicode;
