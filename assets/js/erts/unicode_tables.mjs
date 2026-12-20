"use strict";

import Type from "../type.mjs";

const MAX_CODE_POINT = 0x10ffff;

// Hangul composition, done by formula in two clause groups of compose_pair/2 (OTP 29+).
const HANGUL_L_FIRST = 0x1100;
const HANGUL_L_LAST = 0x1112;
const HANGUL_V_FIRST = 0x1161;
const HANGUL_V_LAST = 0x1175;
const HANGUL_T_FIRST = 0x11a8;
const HANGUL_T_LAST = 0x11c2;
const HANGUL_S_FIRST = 0xac00;
const HANGUL_S_LAST = 0xd7a3;

// Searches the tables that the compiled table lookups of :unicode_util use in place of their
// thousands of clauses. The compiler builds the tables from the server's own unicode_util and
// emits each one as a literal, which decode() turns into what lookup() and compose() search.
//
// A lookup table literal is {k, s, v, o}:
//   - k: the value skeletons, each the text of an Erlang term with "@" for every integer that is
//     relative to the code point: integers, atoms (bare, or quoted as 'name' with \ escaping the
//     next character), {tuples} and [lists], items separated by ",". The value at a code point
//     is its run's skeleton with each "@" replaced by the code point plus the hole's offset.
//   - s: the runs' starts, each as the difference from the previous start, the first one from 0.
//     A run covers code points up to the next run's start, the last one up to 0x10FFFF.
//   - v: for each run, the index of its skeleton in k, then the offset of each of its holes.
//   - o: the same for the value of an integer outside 0..0x10FFFF: the skeleton index, then the
//     offsets, which are added to that integer.
//
// A compose_pair/2 table literal is {p, h}:
//   - p: the composing pairs outside the Hangul groups, sorted, as three numbers each: the first
//     code point as the difference from the previous pair's first, the second code point and the
//     composed one.
//   - h: whether the Hangul L+V group composes, then whether the LV+T group does.
//   Every other pair, and any integer outside 0..0x10FFFF, gives false.
export default class UnicodeTables {
  // Returns the composed code point of the given integer terms as an integer term, or false.
  static compose(table, first, second) {
    if (!$.#isCodePoint(first) || !$.#isCodePoint(second)) {
      return Type.boolean(false);
    }

    if (
      table.hangulLv &&
      first >= HANGUL_L_FIRST &&
      first <= HANGUL_L_LAST &&
      second >= HANGUL_V_FIRST &&
      second <= HANGUL_V_LAST
    ) {
      return Type.integer(
        HANGUL_S_FIRST +
          (first - HANGUL_L_FIRST) * 588 +
          (second - HANGUL_V_FIRST) * 28,
      );
    }

    if (
      table.hangulLvt &&
      first >= HANGUL_S_FIRST &&
      first <= HANGUL_S_LAST &&
      (first - HANGUL_S_FIRST) % 28 === 0 &&
      second >= HANGUL_T_FIRST &&
      second <= HANGUL_T_LAST
    ) {
      return Type.integer(first + second - (HANGUL_T_FIRST - 1));
    }

    const composed = table.pairs.get($.#pairKey(first, second));

    return composed === undefined
      ? Type.boolean(false)
      : Type.integer(composed);
  }

  // Turns a table literal into the table lookup() or compose() searches.
  static decode(literal) {
    return "p" in literal
      ? $.#decodeCompose(literal)
      : $.#decodeLookup(literal);
  }

  // Returns the value of the given integer term in the given lookup table, as a term.
  static lookup(table, codePoint) {
    if (!$.#isCodePoint(codePoint)) {
      return $.#build(
        table.outOfRange.skeleton,
        codePoint,
        table.outOfRange.offsets,
        0,
      );
    }

    const run = $.#findRun(table.starts, codePoint);

    return $.#build(
      table.skeletons[table.runSkeletons[run]],
      codePoint,
      table.offsets,
      table.runOffsets[run],
    );
  }

  // Skeletons with no holes give the same term at every code point, so it's built once.
  static #build(skeleton, codePoint, offsets, offsetIndex) {
    if (skeleton.holeCount === 0) {
      skeleton.constant ??= $.#buildNode(skeleton.node, codePoint, offsets, {
        index: offsetIndex,
      });

      return skeleton.constant;
    }

    return $.#buildNode(skeleton.node, codePoint, offsets, {
      index: offsetIndex,
    });
  }

  static #buildNode(node, codePoint, offsets, cursor) {
    switch (node.kind) {
      case "hole":
        return $.#relative(codePoint, offsets[cursor.index++]);

      case "list":
        return Type.list(
          node.items.map((item) =>
            $.#buildNode(item, codePoint, offsets, cursor),
          ),
        );

      case "term":
        return node.term;

      case "tuple":
        return Type.tuple(
          node.items.map((item) =>
            $.#buildNode(item, codePoint, offsets, cursor),
          ),
        );
    }
  }

  static #countHoles(node) {
    switch (node.kind) {
      case "hole":
        return 1;

      case "term":
        return 0;

      default:
        return node.items.reduce(
          (count, item) => count + $.#countHoles(item),
          0,
        );
    }
  }

  static #decodeCompose(literal) {
    const pairs = new Map();
    let first = 0;

    for (let i = 0; i < literal.p.length; i += 3) {
      first += literal.p[i];
      pairs.set($.#pairKey(first, literal.p[i + 1]), literal.p[i + 2]);
    }

    return {pairs, hangulLv: literal.h[0], hangulLvt: literal.h[1]};
  }

  static #decodeLookup(literal) {
    const skeletons = literal.k.map((text) => {
      const node = $.#parseSkeleton(text);

      return {node, holeCount: $.#countHoles(node), constant: undefined};
    });

    const runCount = literal.s.length;
    const starts = new Int32Array(runCount);
    const runSkeletons = new Int32Array(runCount);
    const runOffsets = new Int32Array(runCount);
    let start = 0;
    let valueIndex = 0;

    for (let run = 0; run < runCount; ++run) {
      start += literal.s[run];
      starts[run] = start;
      runSkeletons[run] = literal.v[valueIndex];
      runOffsets[run] = valueIndex + 1;
      valueIndex += 1 + skeletons[runSkeletons[run]].holeCount;
    }

    return {
      starts,
      skeletons,
      runSkeletons,
      runOffsets,
      offsets: literal.v,
      outOfRange: {
        skeleton: skeletons[literal.o[0]],
        offsets: literal.o.slice(1),
      },
    };
  }

  // The index of the last run starting at or before the code point. The first run starts at 0.
  static #findRun(starts, codePoint) {
    let low = 0;
    let high = starts.length - 1;

    while (low < high) {
      const middle = (low + high + 1) >>> 1;

      if (starts[middle] <= codePoint) {
        low = middle;
      } else {
        high = middle - 1;
      }
    }

    return low;
  }

  // Integer terms of code point size are numbers, so a bigint is never a code point.
  static #isCodePoint(term) {
    return typeof term === "number" && term >= 0 && term <= MAX_CODE_POINT;
  }

  static #pairKey(first, second) {
    return first * (MAX_CODE_POINT + 1) + second;
  }

  static #parseAtom(text, cursor) {
    if (text[cursor.index] !== "'") {
      return $.#parseToken(/^[A-Za-z][A-Za-z0-9_@]*/, text, cursor);
    }

    let name = "";
    ++cursor.index;

    while (text[cursor.index] !== "'") {
      if (text[cursor.index] === "\\") {
        ++cursor.index;
      }

      if (cursor.index >= text.length) {
        $.#raiseInvalidSkeleton(text);
      }

      name += text[cursor.index++];
    }

    ++cursor.index;

    return name;
  }

  static #parseItems(text, cursor, closing) {
    const items = [];
    ++cursor.index;

    if (text[cursor.index] === closing) {
      ++cursor.index;
      return items;
    }

    while (true) {
      items.push($.#parseNode(text, cursor));

      const separator = text[cursor.index++];

      if (separator === closing) {
        return items;
      }

      if (separator !== ",") {
        $.#raiseInvalidSkeleton(text);
      }
    }
  }

  static #parseNode(text, cursor) {
    const char = text[cursor.index];

    if (char === "@") {
      ++cursor.index;
      return {kind: "hole"};
    }

    if (char === "{") {
      return {kind: "tuple", items: $.#parseItems(text, cursor, "}")};
    }

    if (char === "[") {
      return {kind: "list", items: $.#parseItems(text, cursor, "]")};
    }

    if (char === "-" || (char >= "0" && char <= "9")) {
      const digits = $.#parseToken(/^-?[0-9]+/, text, cursor);

      return {kind: "term", term: Type.integer(BigInt(digits))};
    }

    return {kind: "term", term: Type.atom($.#parseAtom(text, cursor))};
  }

  static #parseSkeleton(text) {
    const cursor = {index: 0};
    const node = $.#parseNode(text, cursor);

    if (cursor.index !== text.length) {
      $.#raiseInvalidSkeleton(text);
    }

    return node;
  }

  static #parseToken(regex, text, cursor) {
    const match = regex.exec(text.slice(cursor.index));

    if (match === null) {
      $.#raiseInvalidSkeleton(text);
    }

    cursor.index += match[0].length;

    return match[0];
  }

  // Only the compiler writes skeletons, so a bad one is a bug there, not an Erlang error.
  static #raiseInvalidSkeleton(text) {
    throw new Error(`invalid Unicode table skeleton: ${text}`);
  }

  // Out of range, the code point can be a bigint or too big for number arithmetic with the offset.
  static #relative(codePoint, offset) {
    if (typeof codePoint === "number") {
      const sum = codePoint + offset;

      if (Number.isSafeInteger(sum)) {
        return sum;
      }
    }

    return Type.integer(BigInt(codePoint) + BigInt(offset));
  }
}

const $ = UnicodeTables;
