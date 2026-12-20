"use strict";

import {
  assert,
  DEEP_NESTING,
  deepTermFixture,
  defineRuntimeGlobals,
} from "./support/helpers.mjs";

import createTermComparer from "../../assets/js/term_comparer.mjs";
import {MAX_DEPTH} from "../../assets/js/deep_walk.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

const atom = Type.atom;
const integer = Type.integer;
const tuple = Type.tuple;

// Builds a comparer of integers, tuples of one size and maps of one size, where an integer comes
// before a tuple, and a tuple before a map. An atom raises. The "descending" mode turns the order of
// integers around, apart from the ones in map keys. It logs the pairs its step runs on to calls.
function buildComparer(calls = []) {
  const rank = (term) => ["integer", "tuple", "map"].indexOf(Type.typeOf(term));

  const compareItems = (items1, items2, depth, mode) => {
    for (let i = 0; i < items1.length; ++i) {
      const order = step(items1[i], items2[i], depth + 1, mode);
      if (order !== 0) return order;
    }

    return 0;
  };

  const compareMaps = (map1, map2, depth, mode) => {
    if (comparer.isTooDeepToSort(depth)) {
      return comparer.deferMaps(map1, map2, depth, mode);
    }

    const [entries1, entries2] = [map1, map2].map((map) =>
      comparer.sortedEntries(map, Type.mapEntries(map), depth, "ascending"),
    );

    const [keys1, keys2] = [entries1, entries2].map((entries) =>
      entries.map(([key]) => key),
    );

    const [values1, values2] = [entries1, entries2].map((entries) =>
      entries.map(([_key, value]) => value),
    );

    return (
      compareItems(keys1, keys2, depth, "ascending") ||
      compareItems(values1, values2, depth, mode)
    );
  };

  const step = (term1, term2, depth, mode) => {
    calls.push([term1, term2]);

    if (term1 === term2) return 0;
    if (Type.isAtom(term1)) throw new Error("atom");

    if (rank(term1) !== rank(term2)) {
      return Math.sign(rank(term1) - rank(term2));
    }

    if (Type.isInteger(term1)) {
      const order = compareIntegers(term1, term2);
      return mode === "descending" ? -order : order;
    }

    if (comparer.mustDefer(depth)) return comparer.defer(term1, term2, mode);

    if (Type.isTuple(term1)) {
      return compareItems(
        Type.tupleToArray(term1),
        Type.tupleToArray(term2),
        depth,
        mode,
      );
    }

    return compareMaps(term1, term2, depth, mode);
  };

  const comparer = createTermComparer(step);

  return comparer;
}

function assertBefore(term1, term2, comparer = buildComparer()) {
  assert.equal(comparer.compare(term1, term2, "ascending"), -1);
  assert.equal(comparer.compare(term2, term1, "ascending"), 1);
}

function assertEqual(term1, term2, comparer = buildComparer()) {
  assert.equal(comparer.compare(term1, term2, "ascending"), 0);
  assert.equal(comparer.compare(term2, term1, "ascending"), 0);
}

function compareIntegers(integer1, integer2) {
  return Math.sign(
    Number(Type.integerToBigInt(integer1) - Type.integerToBigInt(integer2)),
  );
}

function nest(term, depth) {
  return deepTermFixture("tuple", {depth, leaf: term});
}

// Builds a map with the given number of container keys, whose last value is the given integer.
function wideMap(size, lastValue) {
  return Type.map(
    Array.from({length: size}, (_, i) => [
      tuple([integer(i)]),
      integer(i === size - 1 ? lastValue : i),
    ]),
  );
}

describe("createTermComparer()", () => {
  describe("compare()", () => {
    it("runs the step once on each pair of terms that aren't deeply nested", () => {
      const calls = [];
      const comparer = buildComparer(calls);

      const term1 = tuple([integer(1), tuple([integer(2)])]);
      const term2 = tuple([integer(1), tuple([integer(3)])]);

      assert.equal(comparer.compare(term1, term2, "ascending"), -1);
      assert.lengthOf(calls, 4);
    });

    for (const shape of ["tuple", "mapValue", "mapKey"]) {
      it(`${shape}, deeply nested terms`, () => {
        const term = deepTermFixture(shape);

        assertEqual(term, deepTermFixture(shape));
        assertBefore(term, deepTermFixture(shape, {leaf: integer(2)}));
      });

      it(`${shape}, around the levels where pairs are put off`, () => {
        for (const depth of [49, 50, 51, 52, 99, 100, 101, 102, 200, 201]) {
          const term = deepTermFixture(shape, {depth});

          assertEqual(term, deepTermFixture(shape, {depth}));
          assertBefore(term, deepTermFixture(shape, {depth, leaf: integer(2)}));
        }
      });
    }

    it("decides by a deep difference that comes before a shallow one", () => {
      assertBefore(
        tuple([nest(integer(1), 150), integer(2)]),
        tuple([nest(integer(2), 150), integer(1)]),
      );
    });

    it("decides by a shallow difference that comes before a deep one", () => {
      assertBefore(
        tuple([integer(1), nest(integer(2), 150)]),
        tuple([integer(2), nest(integer(1), 150)]),
      );
    });

    it("decides by a shallow difference when the deep terms before it are equal", () => {
      assertBefore(
        tuple([nest(integer(1), 350), integer(1)]),
        tuple([nest(integer(1), 350), integer(2)]),
      );
    });

    it("decides by the first of several differences put off at the same level", () => {
      // At 2 * MAX_DEPTH they're put off while a pair put off before is compared
      for (const level of [MAX_DEPTH, 2 * MAX_DEPTH]) {
        const build = (first, second, third) =>
          nest(
            tuple([first, second, third].map((term) => tuple([term]))),
            level - 1,
          );

        assertBefore(
          build(integer(0), integer(1), integer(2)),
          build(integer(0), integer(2), integer(1)),
        );
      }
    });

    it("decides by a difference put off again over a later one", () => {
      const build = (first, second, third, fourth) =>
        nest(
          tuple([
            tuple([nest(first, 250), nest(second, 250), third]),
            tuple([fourth]),
          ]),
          MAX_DEPTH - 1,
        );

      assertBefore(
        build(integer(0), integer(1), integer(2), integer(2)),
        build(integer(0), integer(2), integer(1), integer(1)),
      );
    });

    it("compares a pair put off in the mode it was met in", () => {
      const comparer = buildComparer();
      const term1 = nest(integer(1), 150);
      const term2 = nest(integer(2), 150);

      const map1 = Type.map([[term1, integer(0)]]);
      const map2 = Type.map([[term2, integer(0)]]);

      assert.equal(comparer.compare(term1, term2, "ascending"), -1);
      assert.equal(comparer.compare(term1, term2, "descending"), 1);
      assert.equal(comparer.compare(map1, map2, "descending"), -1);
    });

    it("stops at the first difference of terms that hold the same nested term many times", () => {
      // Going through all the pairs would take 2^300 steps
      const build = (value) => {
        let term = integer(value);

        for (let i = 0; i < 300; ++i) {
          term = tuple([term, term]);
        }

        return term;
      };

      const calls = [];
      assertBefore(build(1), build(2), buildComparer(calls));

      const map = (value1, value2) =>
        Type.map([
          [build(value1), integer(1)],
          [build(value2), integer(2)],
        ]);

      assertBefore(map(1, 2), map(3, 4), buildComparer(calls));
      assert.isBelow(calls.length, 10_000);
    });

    it("sorts map keys that differ only deep inside", () => {
      const build = (value1, value2, value3) =>
        Type.map([
          [nest(integer(1), 150), integer(value1)],
          [nest(integer(2), 150), integer(value2)],
          [nest(integer(3), 150), integer(value3)],
        ]);

      assertEqual(build(1, 2, 3), build(1, 2, 3));
      assertBefore(build(1, 2, 3), build(1, 3, 2));
    });

    it("sorts map keys that are maps too deep to sort their own keys", () => {
      // Each key holds its own copy of the map, so that no pair is settled by identity
      const build = (value1, value2, depth) =>
        Type.map([
          [nest(wideMap(3, 1), depth), integer(value1)],
          [nest(wideMap(3, 2), depth), integer(value2)],
        ]);

      for (const depth of [48, 49, 50, 51, 99, 100, 101, 350]) {
        assertEqual(build(1, 2, depth), build(1, 2, depth));
        assertBefore(build(1, 2, depth), build(1, 3, depth));
        assertBefore(build(1, 2, depth), build(2, 1, depth));
      }
    });

    it("sorts the keys of maps nested deeply as keys of each other", () => {
      const build = (leaf) => {
        let term = leaf;

        for (let i = 0; i < 1_000; ++i) {
          term = Type.map([
            [term, integer(1)],
            [Type.map([[integer(i), integer(1)]]), integer(2)],
          ]);
        }

        return term;
      };

      assertEqual(build(integer(1)), build(integer(1)));
      assertBefore(build(integer(1)), build(integer(2)));
    });

    it("compares a wide map with container keys at the 99th level in one go", () => {
      const size = 1_000;
      const term1 = nest(wideMap(size, -2), MAX_DEPTH - 1);
      const term2 = nest(wideMap(size, -1), MAX_DEPTH - 1);

      const calls = [];
      const comparer = buildComparer(calls);

      assertBefore(term1, term2, comparer);

      // Sorting the keys takes about 10 comparisons of a key each, for 2 maps in 2 comparisons
      assert.isBelow(calls.length, size * 100);
    });

    it("compares a wide map with container keys nested as a key at the 99th level", () => {
      const build = (lastValue) =>
        deepTermFixture("mapKey", {
          depth: MAX_DEPTH - 1,
          leaf: wideMap(1_000, lastValue),
        });

      const calls = [];
      const comparer = buildComparer(calls);

      assertEqual(build(-1), build(-1), comparer);
      assertBefore(build(-2), build(-1), comparer);
      assert.isBelow(calls.length, 1_000 * 200);
    });

    it("compares a map with many maps as keys at any level in one go", () => {
      const size = 200;

      for (const depth of [0, 49, 50, 51, 99]) {
        const build = (lastValue) =>
          nest(
            Type.map(
              Array.from({length: size}, (_, i) => [
                wideMap(3, i),
                integer(i === size - 1 ? lastValue : i),
              ]),
            ),
            depth,
          );

        const calls = [];
        assertBefore(build(-2), build(-1), buildComparer(calls));
        assert.isBelow(calls.length, size * 1_000);
      }
    });

    it("works again after a comparison whose step threw", () => {
      const comparer = buildComparer();

      // The last item is still put off when the atoms raise
      const build = (item) =>
        tuple([nest(integer(1), 150), tuple([item]), nest(integer(1), 150)]);

      assert.throws(
        () => comparer.compare(build(atom("a")), build(atom("b")), "ascending"),
        "atom",
      );

      assertEqual(nest(integer(1), 150), nest(integer(1), 150), comparer);
      assertBefore(nest(integer(1), 150), nest(integer(2), 150), comparer);
    });

    it("works again after a comparison whose step threw in a sort started again", () => {
      const comparer = buildComparer();

      // Maps nested as keys of each other past the level where a sort has to start again
      const buildKeys = () => {
        let term = integer(0);

        for (let i = 0; i < 200; ++i) {
          term = Type.map([
            [term, integer(1)],
            [Type.map([[integer(i), integer(1)]]), integer(2)],
          ]);
        }

        return term;
      };

      const build = (last) => tuple([buildKeys(), last]);

      assert.throws(
        () => comparer.compare(build(atom("a")), build(atom("b")), "ascending"),
        "atom",
      );

      assertEqual(build(integer(1)), build(integer(1)), comparer);
      assertBefore(build(integer(1)), build(integer(2)), comparer);
    });
  });

  describe("orderAt()", () => {
    it("gives the order of a pair put off inside it", () => {
      const term1 = nest(integer(1), DEEP_NESTING);
      const term2 = nest(integer(2), DEEP_NESTING);

      // Counts a nested order as decisive, the way a sort does
      const step = (left, right, depth) => {
        if (Type.isInteger(left)) {
          return compareIntegers(left, right);
        }

        if (comparer.mustDefer(depth)) return comparer.defer(left, right);

        const [[item1], [item2]] = [left, right].map(Type.tupleToArray);

        return depth === 0 && left === term1
          ? -comparer.orderAt(item1, item2, depth + 1)
          : step(item1, item2, depth + 1);
      };

      const comparer = createTermComparer(step);

      assert.equal(comparer.compare(term1, term2), 1);
    });

    it("keeps the pairs after a put off one put off too", () => {
      const build = (value) => {
        let term = integer(value);

        for (let i = 0; i < 300; ++i) {
          term = tuple([term, integer(0), term]);
        }

        return term;
      };

      let stepCount = 0;

      const step = (left, right, depth) => {
        // Going through all the pairs would take 2^300 steps
        if (++stepCount > 10_000) throw new Error("too many steps");

        if (Type.isInteger(left)) return compareIntegers(left, right);
        if (comparer.mustDefer(depth)) return comparer.defer(left, right);

        const [items1, items2] = [left, right].map(Type.tupleToArray);

        return (
          step(items1[0], items2[0], depth + 1) ||
          comparer.orderAt(items1[1], items2[1], depth + 1) ||
          step(items1[2], items2[2], depth + 1)
        );
      };

      const comparer = createTermComparer(step);

      assert.equal(comparer.compare(build(1), build(2)), -1);
    });
  });
});
