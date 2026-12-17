/* eslint-disable hologram/no-term-field-access -- the class's own Map and iterator results, not terms */

"use strict";

import Bitstring from "../bitstring.mjs";
import Type from "../type.mjs";

// The client's OS environment, what :os.getenv/1, :os.putenv/2, :os.unsetenv/1 and :os.env/0 read
// and change. It starts empty, since nothing from the server's environment reaches the bundle, and
// lives as long as the page's runtime.
export default class OsEnv {
  // Name text -> value text (JS strings)
  // Public for easier testing
  static data = new Map();

  // Checks a name or value the way the BEAM does, in the order erl_kernel_errors names the
  // problem: returns {chars} with the text of an accepted term, or {error} with the fragment
  // erl_kernel_errors gives for a rejected one.
  static checkChars(term, isName) {
    if (!Type.isList(term)) {
      return {error: "not_list"};
    }

    const items = $.#flatten(term);

    if (items === null) {
      return {error: "not_proper_list"};
    }

    // One pass that notes each kind of problem, then answers with the first in the BEAM's order.
    // Appends one code point at a time, since String.fromCodePoint(...codePoints) overflows the
    // call stack on long values.
    let hasNonInteger = false;
    let hasInvalidChar = false;
    let hasZero = false;
    let hasEq = false;
    let chars = "";

    for (const item of items) {
      if (!Type.isInteger(item)) {
        hasNonInteger = true;
        continue;
      }

      // A BigInt is outside the safe integer range, so it becomes a number no code point is.
      const codePoint = Type.integerToNumber(item);

      if (!Bitstring.isUnicodeScalarValue(codePoint)) {
        hasInvalidChar = true;
        continue;
      }

      if (codePoint === 0) {
        hasZero = true;
      } else if (codePoint === 61) {
        // 61 = "="
        hasEq = true;
      }

      chars += String.fromCodePoint(codePoint);
    }

    if (hasNonInteger) {
      return {error: "not_charlist"};
    }

    if (hasInvalidChar) {
      return {error: "invalid_characters"};
    }

    if (hasZero) {
      return {error: "zero_in_list"};
    }

    if (isName && hasEq) {
      return {error: "eq_in_list"};
    }

    return {chars};
  }

  static clear() {
    $.data = new Map();
  }

  static delete(name) {
    $.data.delete(name);
  }

  // Sorted by code point, which is the UTF-8 byte order. JS < on strings orders by UTF-16 code
  // units, which puts astral names before U+E000..U+FFFF ones.
  static entries() {
    return Array.from($.data.entries()).sort(([name1], [name2]) =>
      $.#compareCodePoints(name1, name2),
    );
  }

  static get(name) {
    return $.data.get(name);
  }

  static put(name, value) {
    $.data.set(name, value);
  }

  static #compareCodePoints(string1, string2) {
    const codePoints1 = Array.from(string1, (char) => char.codePointAt(0));
    const codePoints2 = Array.from(string2, (char) => char.codePointAt(0));
    const length = Math.min(codePoints1.length, codePoints2.length);

    for (let i = 0; i < length; ++i) {
      if (codePoints1[i] !== codePoints2[i]) {
        return codePoints1[i] - codePoints2[i];
      }
    }

    return codePoints1.length - codePoints2.length;
  }

  // Returns the items of a deep list in order, or null when any list in it is improper. Walks
  // nested lists with an explicit stack, so deep nesting can't overflow the call stack.
  static #flatten(list) {
    if (!Type.isProperList(list)) {
      return null;
    }

    const items = [];
    const stack = [Type.listItems(list)];

    while (stack.length > 0) {
      const {value: item, done} = stack[stack.length - 1].next();

      if (done) {
        stack.pop();
      } else if (Type.isList(item)) {
        if (!Type.isProperList(item)) {
          return null;
        }

        stack.push(Type.listItems(item));
      } else {
        items.push(item);
      }
    }

    return items;
  }
}

const $ = OsEnv;
