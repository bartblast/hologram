"use strict";

import {
  assert,
  assertBoxedFalse,
  assertBoxedStrictEqual,
  assertBoxedTrue,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Type from "../../../assets/js/type.mjs";
import UnicodeTables from "../../../assets/js/erts/unicode_tables.mjs";

defineRuntimeGlobals();

const atom = Type.atom;
const int = Type.integer;
const list = Type.list;
const tuple = Type.tuple;

// Runs: 0..9 false, 10..14 true, 15..0x10FFEF false, 0x10FFF0..0x10FFFF true.
const booleanTable = UnicodeTables.decode({
  k: ["false", "true"],
  s: [0, 10, 5, 0x10fff0 - 15],
  v: [0, 1, 0, 1],
  o: [0],
});

// Runs: 0..64 {CP, CP}, 65..90 {CP, CP + 32}, 91..99 a decomposition-like value,
// 100..0x10FFFF {other, control}.
const relativeTable = UnicodeTables.decode({
  k: ["{@,@}", "{3,[{0,@},{230,@}],{compat,[]},-5}", "{other,control}"],
  s: [0, 65, 26, 9],
  v: [0, 0, 0, 0, 0, 32, 1, -10, 7, 2],
  o: [0, 0, 0],
});

const quotedTable = UnicodeTables.decode({
  k: ["{'Quoted atom','it\\'s','a,b}',noBreak,x@y,{}}"],
  s: [0],
  v: [0],
  o: [0],
});

// Out of range: {out, CP + 7}, a skeleton other than the first with its own offset.
const outOfRangeTable = UnicodeTables.decode({
  k: ["true", "{out,@}"],
  s: [0],
  v: [0],
  o: [1, 7],
});

const composeLiteral = {
  p: [0x41, 0x300, 0xc0, 0, 0x301, 0xc1, 0x45 - 0x41, 0x301, 0xc9],
  h: [true, true],
};

const composeTable = UnicodeTables.decode(composeLiteral);

const noHangulTable = UnicodeTables.decode({
  p: composeLiteral.p,
  h: [false, false],
});

const lvOnlyTable = UnicodeTables.decode({
  p: composeLiteral.p,
  h: [true, false],
});

const lvtOnlyTable = UnicodeTables.decode({
  p: composeLiteral.p,
  h: [false, true],
});

describe("UnicodeTables", () => {
  describe("lookup()", () => {
    it("at the first run's start", () => {
      assertBoxedFalse(UnicodeTables.lookup(booleanTable, 0));
    });

    it("between a run's start and end", () => {
      assertBoxedFalse(UnicodeTables.lookup(booleanTable, 5));
      assertBoxedTrue(UnicodeTables.lookup(booleanTable, 12));
    });

    it("at a run's end", () => {
      assertBoxedFalse(UnicodeTables.lookup(booleanTable, 9));
      assertBoxedTrue(UnicodeTables.lookup(booleanTable, 14));
      assertBoxedFalse(UnicodeTables.lookup(booleanTable, 0x10ffef));
    });

    it("at a run's start", () => {
      assertBoxedTrue(UnicodeTables.lookup(booleanTable, 10));
      assertBoxedFalse(UnicodeTables.lookup(booleanTable, 15));
    });

    it("at the last run's start", () => {
      assertBoxedTrue(UnicodeTables.lookup(booleanTable, 0x10fff0));
    });

    it("at the last code point", () => {
      assertBoxedTrue(UnicodeTables.lookup(booleanTable, 0x10ffff));
    });

    it("relative integers in a tuple", () => {
      assertBoxedStrictEqual(
        UnicodeTables.lookup(relativeTable, 0),
        tuple([int(0), int(0)]),
      );

      assertBoxedStrictEqual(
        UnicodeTables.lookup(relativeTable, 64),
        tuple([int(64), int(64)]),
      );

      assertBoxedStrictEqual(
        UnicodeTables.lookup(relativeTable, 65),
        tuple([int(65), int(97)]),
      );

      assertBoxedStrictEqual(
        UnicodeTables.lookup(relativeTable, 90),
        tuple([int(90), int(122)]),
      );
    });

    it("relative integers among fixed ones in nested lists and tuples", () => {
      assertBoxedStrictEqual(
        UnicodeTables.lookup(relativeTable, 95),
        tuple([
          int(3),
          list([tuple([int(0), int(85)]), tuple([int(230), int(102)])]),
          tuple([atom("compat"), list()]),
          int(-5),
        ]),
      );
    });

    it("value with no relative integers", () => {
      assertBoxedStrictEqual(
        UnicodeTables.lookup(relativeTable, 100),
        tuple([atom("other"), atom("control")]),
      );
    });

    it("reuses the term of a value with no relative integers", () => {
      const first = UnicodeTables.lookup(relativeTable, 100);

      assert.strictEqual(UnicodeTables.lookup(relativeTable, 100), first);
      assert.strictEqual(UnicodeTables.lookup(relativeTable, 0x10ffff), first);
    });

    it("builds a new term for each value with relative integers", () => {
      assert.notStrictEqual(
        UnicodeTables.lookup(relativeTable, 65),
        UnicodeTables.lookup(relativeTable, 65),
      );
    });

    it("bare and quoted atoms", () => {
      assertBoxedStrictEqual(
        UnicodeTables.lookup(quotedTable, 0),
        tuple([
          atom("Quoted atom"),
          atom("it's"),
          atom("a,b}"),
          atom("noBreak"),
          atom("x@y"),
          tuple(),
        ]),
      );
    });

    it("negative integer", () => {
      assertBoxedStrictEqual(
        UnicodeTables.lookup(relativeTable, -1),
        tuple([int(-1), int(-1)]),
      );
    });

    it("integer above the last code point", () => {
      assertBoxedStrictEqual(
        UnicodeTables.lookup(relativeTable, 0x110000),
        tuple([int(0x110000), int(0x110000)]),
      );
    });

    it("bigint integer", () => {
      const integer = int(2n ** 70n);

      assertBoxedStrictEqual(
        UnicodeTables.lookup(relativeTable, integer),
        tuple([integer, integer]),
      );
    });

    it("out of range value from its own skeleton and offsets", () => {
      assertBoxedStrictEqual(
        UnicodeTables.lookup(outOfRangeTable, -1),
        tuple([atom("out"), int(6)]),
      );

      assertBoxedTrue(UnicodeTables.lookup(outOfRangeTable, 0));
    });

    it("out of range relative integer past the safe integer range", () => {
      assertBoxedStrictEqual(
        UnicodeTables.lookup(outOfRangeTable, Number.MAX_SAFE_INTEGER),
        tuple([atom("out"), int(BigInt(Number.MAX_SAFE_INTEGER) + 7n)]),
      );
    });

    it("out of range value with no relative integers", () => {
      assertBoxedFalse(UnicodeTables.lookup(booleanTable, -1));
      assertBoxedFalse(UnicodeTables.lookup(booleanTable, int(-(2n ** 70n))));
    });
  });

  describe("decode()", () => {
    const decodeSkeleton = (skeleton) =>
      UnicodeTables.decode({k: [skeleton], s: [0], v: [0], o: [0]});

    it("unterminated quoted atom", () => {
      assert.throws(
        () => decodeSkeleton("{'abc}"),
        Error,
        "invalid Unicode table skeleton: {'abc}",
      );
    });

    it("item followed by something other than a separator", () => {
      assert.throws(
        () => decodeSkeleton("{a;b}"),
        Error,
        "invalid Unicode table skeleton: {a;b}",
      );
    });

    it("unknown token", () => {
      assert.throws(
        () => decodeSkeleton("{a,#}"),
        Error,
        "invalid Unicode table skeleton: {a,#}",
      );
    });

    it("text after the term", () => {
      assert.throws(
        () => decodeSkeleton("{a}b"),
        Error,
        "invalid Unicode table skeleton: {a}b",
      );
    });
  });

  describe("compose()", () => {
    it("first pair", () => {
      assertBoxedStrictEqual(
        UnicodeTables.compose(composeTable, 0x41, 0x300),
        int(0xc0),
      );
    });

    it("pair with the same first code point as the one before", () => {
      assertBoxedStrictEqual(
        UnicodeTables.compose(composeTable, 0x41, 0x301),
        int(0xc1),
      );
    });

    it("last pair", () => {
      assertBoxedStrictEqual(
        UnicodeTables.compose(composeTable, 0x45, 0x301),
        int(0xc9),
      );
    });

    it("pair not in the table", () => {
      assertBoxedFalse(UnicodeTables.compose(composeTable, 0x45, 0x300));
      assertBoxedFalse(UnicodeTables.compose(composeTable, 0x300, 0x41));
    });

    it("integers out of range", () => {
      assertBoxedFalse(UnicodeTables.compose(composeTable, -1, 0x300));
      assertBoxedFalse(UnicodeTables.compose(composeTable, 0x41, 0x110000));
    });

    it("bigint integers", () => {
      assertBoxedFalse(
        UnicodeTables.compose(composeTable, int(2n ** 70n), 0x300),
      );
      assertBoxedFalse(
        UnicodeTables.compose(composeTable, 0x41, int(2n ** 70n)),
      );
    });

    describe("Hangul L+V", () => {
      it("first L and first V", () => {
        assertBoxedStrictEqual(
          UnicodeTables.compose(composeTable, 0x1100, 0x1161),
          int(0xac00),
        );
      });

      it("last L and last V", () => {
        assertBoxedStrictEqual(
          UnicodeTables.compose(composeTable, 0x1112, 0x1175),
          int(0xd788),
        );
      });

      it("neighbours outside the group", () => {
        assertBoxedFalse(UnicodeTables.compose(composeTable, 0x10ff, 0x1161));
        assertBoxedFalse(UnicodeTables.compose(composeTable, 0x1113, 0x1161));
        assertBoxedFalse(UnicodeTables.compose(composeTable, 0x1100, 0x1160));
        assertBoxedFalse(UnicodeTables.compose(composeTable, 0x1100, 0x1176));
      });

      it("group flag off", () => {
        assertBoxedFalse(UnicodeTables.compose(noHangulTable, 0x1100, 0x1161));
        assertBoxedFalse(UnicodeTables.compose(noHangulTable, 0x1112, 0x1175));
      });

      it("only this group's flag on", () => {
        assertBoxedStrictEqual(
          UnicodeTables.compose(lvOnlyTable, 0x1100, 0x1161),
          int(0xac00),
        );
      });

      it("only the LV+T group's flag on", () => {
        assertBoxedFalse(UnicodeTables.compose(lvtOnlyTable, 0x1100, 0x1161));
      });
    });

    describe("Hangul LV+T", () => {
      it("first LV and first T", () => {
        assertBoxedStrictEqual(
          UnicodeTables.compose(composeTable, 0xac00, 0x11a8),
          int(0xac01),
        );
      });

      it("last LV and last T", () => {
        assertBoxedStrictEqual(
          UnicodeTables.compose(composeTable, 0xd788, 0x11c2),
          int(0xd7a3),
        );
      });

      it("neighbours outside the group", () => {
        assertBoxedFalse(UnicodeTables.compose(composeTable, 0xabe4, 0x11a8));
        assertBoxedFalse(UnicodeTables.compose(composeTable, 0xac01, 0x11a8));
        assertBoxedFalse(UnicodeTables.compose(composeTable, 0xd7a4, 0x11a8));
        assertBoxedFalse(UnicodeTables.compose(composeTable, 0xac00, 0x11a7));
        assertBoxedFalse(UnicodeTables.compose(composeTable, 0xac00, 0x11c3));
      });

      it("group flag off", () => {
        assertBoxedFalse(UnicodeTables.compose(noHangulTable, 0xac00, 0x11a8));
        assertBoxedFalse(UnicodeTables.compose(noHangulTable, 0xd788, 0x11c2));
      });

      it("only this group's flag on", () => {
        assertBoxedStrictEqual(
          UnicodeTables.compose(lvtOnlyTable, 0xac00, 0x11a8),
          int(0xac01),
        );
      });

      it("only the L+V group's flag on", () => {
        assertBoxedFalse(UnicodeTables.compose(lvOnlyTable, 0xac00, 0x11a8));
      });
    });
  });
});
