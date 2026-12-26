"use strict";

import {
  assert,
  DEEP_NESTING,
  DEEP_TERM_SHAPES,
  deepTermFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
} from "./support/helpers.mjs";

import DeepWalk, {MAX_DEPTH} from "../../assets/js/deep_walk.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

const integer = Type.integer;
const tuple = Type.tuple;

// Builds a step that counts the levels of a term, and logs the terms it runs on to calls.
function levelsStep(calls = [], childrenOf = DeepWalk.childrenOf) {
  const step = (term, depth, results) => {
    const children = childrenOf(term);
    if (children === null) return 0;
    if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

    calls.push(term);
    let levels = 0;

    for (const child of children) {
      levels = Math.max(levels, step(child, depth + 1, results));
    }

    return levels + 1;
  };

  return step;
}

describe("DeepWalk", () => {
  describe("childrenOf()", () => {
    it("tuple", () => {
      const items = [integer(1), integer(2)];
      assert.deepStrictEqual([...DeepWalk.childrenOf(tuple(items))], items);
    });

    it("proper list", () => {
      const items = [integer(1), integer(2)];
      const result = DeepWalk.childrenOf(Type.list(items));

      assert.deepStrictEqual([...result], items);
    });

    it("improper list", () => {
      const items = [integer(1), integer(2)];
      const result = DeepWalk.childrenOf(Type.improperList(items));

      assert.deepStrictEqual([...result], items);
    });

    it("empty list", () => {
      assert.isNull(DeepWalk.childrenOf(Type.list()));
    });

    it("map, with a tuple as a key and as a value", () => {
      const key = tuple([integer(1), integer(2)]);
      const value = tuple([integer(3), integer(4)]);
      const result = DeepWalk.childrenOf(Type.map([[key, value]]));

      assert.equal(result.length, 2);
      assert.strictEqual(result[0], key);
      assert.strictEqual(result[1], value);
    });

    it("native record", () => {
      const values = [integer(1), integer(2)];
      const result = DeepWalk.childrenOf(nativeRecordFixture(values));

      assert.deepStrictEqual([...result], values);
    });

    it("compiled fun", () => {
      const env = [integer(1), integer(2)];
      const name = "-f/1-fun-0-";

      const fun = Type.compiledFunction(
        Type.atom("my_module"),
        name,
        1,
        0,
        123,
        env,
        () => null,
      );

      assert.deepStrictEqual([...DeepWalk.childrenOf(fun)], env);
    });

    it("capture", () => {
      const fun = Type.functionCapture("MyModule", "my_fun", 1, {
        module: "MyModule",
      });

      assert.isNull(DeepWalk.childrenOf(fun));
    });

    it("terms that hold no other terms", () => {
      for (const term of [
        Type.atom("a"),
        Type.bitstring("a"),
        Type.float(1.5),
        integer(1),
        Type.pid("nonode@nohost", [0, 1, 2]),
      ]) {
        assert.isNull(DeepWalk.childrenOf(term));
      }
    });
  });

  describe("fold()", () => {
    it("runs the step once on each term of a shallow term", () => {
      const calls = [];
      const inner = tuple([integer(1)]);
      const term = tuple([inner, integer(2)]);

      assert.equal(DeepWalk.fold(term, levelsStep(calls)), 2);
      assert.equal(calls.length, 2);
      assert.strictEqual(calls[0], term);
      assert.strictEqual(calls[1], inner);
    });

    it("gives the step's result for a term that isn't a container", () => {
      assert.equal(DeepWalk.fold(integer(1), levelsStep()), 0);
    });

    for (const shape of DEEP_TERM_SHAPES) {
      it(`deeply nested term, ${shape}`, () => {
        const term = deepTermFixture(shape);
        assert.equal(DeepWalk.fold(term, levelsStep()), DEEP_NESTING);
      });
    }

    it("terms nested around the 100th level", () => {
      for (const depth of [99, 100, 101, 102, 199, 200, 201, 202]) {
        const term = deepTermFixture("tuple", {depth});
        assert.equal(DeepWalk.fold(term, levelsStep()), depth);
      }
    });

    it("deeply nested terms side by side", () => {
      const term = tuple([
        deepTermFixture("tuple", {depth: 150}),
        deepTermFixture("list", {depth: 350}),
        deepTermFixture("mapKey", {depth: 250}),
      ]);

      assert.equal(DeepWalk.fold(term, levelsStep()), 351);
    });

    it("computes a nested term held in several places once", () => {
      const calls = [];
      const shared = deepTermFixture("tuple", {depth: 50});
      const branch = () =>
        deepTermFixture("tuple", {depth: MAX_DEPTH - 1, leaf: shared});

      const term = tuple([branch(), branch(), branch()]);

      assert.equal(DeepWalk.fold(term, levelsStep(calls)), 150);

      // The first run over the term is cut short before it gets to the shared term.
      assert.equal(calls.filter((call) => call === shared).length, 1);
    });

    // Searched once per path, the 16 doubling levels would take 65,536 searches of the leaf.
    it("searches a nested term held through many paths once per depth", () => {
      let shared = deepTermFixture("tuple", {depth: 50});

      for (let i = 0; i < 16; ++i) shared = tuple([shared, shared]);

      const term = deepTermFixture("tuple", {
        depth: MAX_DEPTH - 16,
        leaf: shared,
      });
      let searches = 0;

      const childrenOf = (nested) => {
        ++searches;
        return DeepWalk.childrenOf(nested);
      };

      assert.equal(DeepWalk.fold(term, levelsStep(), childrenOf), 150);
      assert.isBelow(searches, 1_000);
    });

    it("lists the nested terms of a term held many times at one depth once", () => {
      const shared = deepTermFixture("tuple", {depth: 50});

      const term = deepTermFixture("tuple", {
        depth: MAX_DEPTH - 1,
        leaf: tuple(Array(1_000).fill(shared)),
      });
      let listings = 0;

      const childrenOf = (nested) => {
        if (nested === shared) ++listings;
        return DeepWalk.childrenOf(nested);
      };

      assert.equal(DeepWalk.fold(term, levelsStep(), childrenOf), 150);
      // Once where the first run cut it, once when it's computed
      assert.equal(listings, 2);
    });

    it("a nested term held at different depths", () => {
      const shared = deepTermFixture("tuple", {depth: 250});

      const term = tuple([
        shared,
        deepTermFixture("tuple", {depth: 70, leaf: shared}),
        deepTermFixture("tuple", {depth: 130, leaf: shared}),
      ]);

      assert.equal(DeepWalk.fold(term, levelsStep()), 381);
    });

    it("a nested term two branches reach after its result is ready", () => {
      const shared = tuple([integer(1)]);
      const branch = () => deepTermFixture("tuple", {depth: 199, leaf: shared});

      assert.equal(
        DeepWalk.fold(tuple([branch(), branch()]), levelsStep()),
        201,
      );
    });

    it("raises on a value that contains itself", () => {
      const term = [];
      term.push(term);

      assert.throws(
        () => DeepWalk.fold(term, levelsStep()),
        TypeError,
        "cyclic value",
      );
    });

    // Following every combination of the branches would never end.
    it("raises on a value that contains itself in several branches", () => {
      const term = [];
      const inner = [term, term];
      const middle = [inner, inner];
      term.push(middle, middle);

      assert.throws(
        () => DeepWalk.fold(term, levelsStep()),
        TypeError,
        "cyclic value",
      );
    });

    it("raises on a value that contains itself more than 100 levels down", () => {
      const bottom = [];
      const term = deepTermFixture("tuple", {depth: 250, leaf: bottom});
      bottom.push(term);

      assert.throws(
        () => DeepWalk.fold(term, levelsStep()),
        TypeError,
        "cyclic value",
      );
    });

    it("lets an error the step raises through", () => {
      const step = (term, depth, results) => {
        if (term === 1) throw new RangeError("my error");
        if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

        return step(term[0], depth + 1, results);
      };

      for (const depth of [1, 250]) {
        assert.throws(
          () => DeepWalk.fold(deepTermFixture("tuple", {depth}), step),
          RangeError,
          "my error",
        );
      }
    });

    it("goes through the given children", () => {
      const childrenOf = (node) => (node.next === null ? null : [node.next]);
      let node = {next: null};

      for (let i = 0; i < DEEP_NESTING; ++i) {
        node = {next: node};
      }

      const result = DeepWalk.fold(
        node,
        levelsStep([], childrenOf),
        childrenOf,
      );

      assert.equal(result, DEEP_NESTING);
    });

    it("raises on a value nested deeper than the given limit", () => {
      const fold = (term) =>
        DeepWalk.fold(term, levelsStep(), DeepWalk.childrenOf, 1_000);

      assert.equal(fold(deepTermFixture("tuple", {depth: 900})), 900);

      // Only the levels count, not how many terms there are
      const wide = Array.from({length: 50}, () =>
        deepTermFixture("tuple", {depth: 800}),
      );

      assert.equal(fold(wide), 801);

      assert.throws(
        () => fold(deepTermFixture("tuple", {depth: 1_200})),
        RangeError,
        "value is nested too deeply",
      );
    });
  });

  describe("foldAfter()", () => {
    // Makes the first run of the step itself, as a caller of foldAfter() does.
    const foldAfter = (term, step, ...rest) => {
      try {
        return step(term, 0, null);
      } catch (error) {
        return DeepWalk.foldAfter(error, term, step, ...rest);
      }
    };

    it("deeply nested term", () => {
      const term = deepTermFixture("tuple");
      assert.equal(foldAfter(term, levelsStep()), DEEP_NESTING);
    });

    it("terms nested around the 100th level", () => {
      for (const depth of [99, 100, 101, 102, 199, 200, 201, 202]) {
        const term = deepTermFixture("tuple", {depth});
        assert.equal(foldAfter(term, levelsStep()), depth);
      }
    });

    it("goes through the given children, up to the given limit", () => {
      const childrenOf = (node) => (node.next === null ? null : [node.next]);
      let node = {next: null};

      for (let i = 0; i < 1_200; ++i) {
        node = {next: node};
      }

      assert.equal(
        foldAfter(node, levelsStep([], childrenOf), childrenOf),
        1_200,
      );

      assert.throws(
        () => foldAfter(node, levelsStep([], childrenOf), childrenOf, 1_000),
        RangeError,
        "value is nested too deeply",
      );
    });

    it("rethrows an error that isn't that of a term too deep", () => {
      const error = new RangeError("my error");

      assert.throws(
        () => DeepWalk.foldAfter(error, integer(1), levelsStep()),
        error,
      );
    });
  });
});
