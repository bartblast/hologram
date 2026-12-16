"use strict";

import Bitstring from "./bitstring.mjs";
import Interpreter from "./interpreter.mjs";
import Type from "./type.mjs";

// A fixed set of literal terms that answers membership the way strict equality would, one literal
// at a time. Atoms are looked up as themselves, since each atom is one shared object, integers
// and floats by their value and binaries by their text, so a lookup takes the same time whatever
// the size of the set. Negative zero gets a float key of its own, since a JS Set treats it as 0
// while 0.0 and -0.0 are different terms. Terms of any other type are compared one by one.
//
// The literals come from the given function, which runs once, on the first lookup.
export default class LiteralSet {
  #atoms = new Set();
  #build;
  #floats = new Set();
  #integers = new Set();

  // Bitstrings that have no text: bytes that are not valid UTF-8, or a bit count that is not a
  // multiple of 8.
  #nonTextBitstrings = [];

  #others = [];
  #texts = new Set();

  constructor(build) {
    this.#build = build;
  }

  has(term) {
    if (this.#build !== null) {
      this.#populate();
    }

    switch (Type.typeOf(term)) {
      case "atom":
        return this.#atoms.has(term);

      case "bitstring":
        return this.#hasBitstring(term);

      case "float":
        return this.#floats.has($.#floatKey(Type.floatToNumber(term)));

      case "integer":
        return this.#integers.has(Type.integerToBigInt(term));

      default:
        return this.#others.some((literal) =>
          Interpreter.isStrictlyEqual(literal, term),
        );
    }
  }

  // The key a float is kept under in the set: a string for -0, which no number can clash with.
  static #floatKey(value) {
    return Object.is(value, -0) ? "-0" : value;
  }

  // Whether two bitstrings that both hold bytes are made of the same bits.
  static #haveSameBits(bitstring1, bitstring2) {
    if (
      Bitstring.leftoverBitCount(bitstring1) !==
      Bitstring.leftoverBitCount(bitstring2)
    ) {
      return false;
    }

    // Lengths first, so a long part compared with a short bitstring isn't
    // aligned (copied) just to find they differ.
    if (Bitstring.byteCount(bitstring1) !== Bitstring.byteCount(bitstring2)) {
      return false;
    }

    const bytes1 = Bitstring.toBytes(bitstring1);
    const bytes2 = Bitstring.toBytes(bitstring2);

    for (let i = 0; i < bytes1.length; i++) {
      if (bytes1[i] !== bytes2[i]) {
        return false;
      }
    }

    return true;
  }

  // A bitstring that has text can only equal a literal that has the same text. One that has none
  // can only equal a literal that has none either, and those are compared by their bits - never
  // by their text fields, which say the same thing for all of them.
  #hasBitstring(term) {
    const text = $.#textOf(term);

    if (text !== null) {
      return this.#texts.has(text);
    }

    return this.#nonTextBitstrings.some((literal) =>
      $.#haveSameBits(literal, term),
    );
  }

  #populate() {
    for (const literal of this.#build()) {
      switch (Type.typeOf(literal)) {
        case "atom":
          this.#atoms.add(literal);
          break;

        case "bitstring": {
          const text = $.#textOf(literal);

          if (text !== null) {
            this.#texts.add(text);
          } else {
            this.#nonTextBitstrings.push(literal);
          }

          break;
        }

        case "float":
          this.#floats.add($.#floatKey(Type.floatToNumber(literal)));
          break;

        case "integer":
          this.#integers.add(Type.integerToBigInt(literal));
          break;

        default:
          this.#others.push(literal);
      }
    }

    this.#build = null;
  }

  // The text of a binary whose bytes are valid UTF-8, null for any other bitstring. A binary that
  // holds only bytes is decoded once: the text stays on the term.
  static #textOf(bitstring) {
    if (Bitstring.leftoverBitCount(bitstring) !== 0) {
      return null;
    }

    Bitstring.maybeSetTextFromBytes(bitstring);

    return Bitstring.cachedText(bitstring);
  }
}

const $ = LiteralSet;
