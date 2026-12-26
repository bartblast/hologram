"use strict";

import {
  assert,
  contextFixture,
  DEEP_TERM_SHAPES,
  deepTermFixture,
  defineRuntimeGlobals,
  freshAtomName,
  nativeRecordFixture,
} from "../support/helpers.mjs";

import AtomOrder from "../../../assets/js/persistent_map/atom_order.mjs";
import Bitstring from "../../../assets/js/bitstring.mjs";
import KeyOrder from "../../../assets/js/persistent_map/key_order.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const context = contextFixture();

const atom = Type.atom;
const float = Type.float;
const integer = Type.integer;
const list = Type.list;
const record = nativeRecordFixture;
const tuple = Type.tuple;

function assertBefore(term1, term2) {
  assert.equal(KeyOrder.compare(term1, term2), -1);
  assert.equal(KeyOrder.compare(term2, term1), 1);
}

function assertEqual(term1, term2) {
  assert.equal(KeyOrder.compare(term1, term2), 0);
  assert.equal(KeyOrder.compare(term2, term1), 0);
}

function assertInOrder(terms) {
  for (let i = 0; i < terms.length - 1; ++i) {
    assertBefore(terms[i], terms[i + 1]);
  }
}

function capture(module, fun, arity) {
  return Type.functionCapture(module, fun, arity, [], context);
}

function compiled(module, index, oldUniq, env, arity = 1, newUniq = null) {
  return Type.compiledFunction(
    Type.atom(module),
    "-f/1-fun-0-",
    arity,
    index,
    oldUniq,
    env,
    () => null,
    newUniq,
  );
}

function closure(arity) {
  return Type.anonymousFunction(arity, [], context);
}

describe("KeyOrder", () => {
  describe("compare()", () => {
    it("orders the types by rank", () => {
      assertInOrder([
        integer(1),
        float(1.0),
        atom("a"),
        Type.reference("nonode@nohost", 0, [3, 2, 1]),
        closure(0),
        Type.port("nonode@nohost", [0, 11]),
        Type.pid("nonode@nohost", [0, 11, 222]),
        tuple([]),
        record(),
        Type.map([]),
        list([]),
        Type.bitstring(""),
      ]);
    });

    it("puts every integer before every float", () => {
      assertBefore(integer(10000000000000000000000n), float(-1.0));
      assertBefore(integer(2), float(1.5));
    });

    it("orders integers by value", () => {
      assertInOrder([
        integer(-10000000000000000000000n),
        integer(-1),
        integer(0),
        integer(10000000000000000000000n),
      ]);
    });

    it("orders floats by value", () => {
      assertInOrder([float(-1.5), float(0.5), float(2.0)]);
    });

    it("puts -0.0 before 0.0", () => {
      assertBefore(float(-0.0), float(0.0));
      assertBefore(tuple([float(-0.0)]), tuple([float(0.0)]));
    });

    it("orders top-level atoms by when they're first seen", () => {
      const a = atom(freshAtomName("a"));
      const b = atom(freshAtomName("b"));
      const c = atom(freshAtomName("c"));

      assert.equal(KeyOrder.compare(c, a), -1);
      assert.equal(KeyOrder.compare(a, b), -1);
      assert.equal(KeyOrder.compare(c, b), -1);

      assert.equal(KeyOrder.compare(b, c), 1);
    });

    it("orders atoms nested in a key by name", () => {
      const a = atom(freshAtomName("a"));
      const b = atom(freshAtomName("b"));

      KeyOrder.compare(b, a);

      assertBefore(tuple([a]), tuple([b]));
      assertBefore(list([a]), list([b]));

      assertBefore(Type.map([[a, integer(1)]]), Type.map([[b, integer(1)]]));
    });

    it("orders atoms nested in a map value by name", () => {
      const a = atom(freshAtomName("a"));
      const b = atom(freshAtomName("b"));

      KeyOrder.compare(b, a);

      assertBefore(Type.map([[integer(1), a]]), Type.map([[integer(1), b]]));
    });

    // Probed on OTP 29: with :zz created before :aa,
    // %{zz: 1, aa: 2} > %{zz: 2, aa: 1}
    it("compares a nested map's atom keys in name order", () => {
      const zz = atom(freshAtomName("zz"));
      const aa = atom(freshAtomName("aa"));

      KeyOrder.compare(zz, aa);

      assertBefore(
        Type.map([
          [zz, integer(2)],
          [aa, integer(1)],
        ]),
        Type.map([
          [zz, integer(1)],
          [aa, integer(2)],
        ]),
      );
    });

    it("compares nested numbers in exact order", () => {
      assertInOrder([
        tuple([integer(1), integer(2)]),
        tuple([integer(1), float(1.5)]),
        tuple([integer(1), float(2.0)]),
      ]);
    });

    // Probed on OTP 29
    it("orders bitstrings", () => {
      assertInOrder([
        Type.bitstring(""),
        Bitstring.fromBytes([0]),
        Bitstring.fromBytes([0, 1]),
        Bitstring.fromBits([1]),
      ]);
    });

    // Probed on OTP 29
    it("orders lists, proper and improper", () => {
      assertInOrder([
        list([]),
        Type.improperList([integer(0), integer(5)]),
        Type.improperList([integer(1), integer(2)]),
        list([integer(1)]),
        list([integer(1), integer(2)]),
      ]);
    });

    it("compares an improper tail with the elements left in a longer list", () => {
      assertBefore(
        Type.improperList([integer(1), atom("a")]),
        list([integer(1), integer(2)]),
      );

      assertBefore(
        list([integer(1), integer(2)]),
        Type.improperList([integer(1), Type.bitstring("a")]),
      );
    });

    it("compares an improper tail with the empty tail of a proper list", () => {
      assertBefore(
        Type.improperList([integer(1), atom("a")]),
        list([integer(1)]),
      );

      assertBefore(
        list([integer(1)]),
        Type.improperList([integer(1), Type.bitstring("a")]),
      );
    });

    it("compares two improper tails", () => {
      assertBefore(
        Type.improperList([integer(1), integer(2)]),
        Type.improperList([integer(1), integer(3)]),
      );
    });

    it("orders tuples by size, then elements", () => {
      assertInOrder([
        tuple([integer(9)]),
        tuple([integer(1), integer(1)]),
        tuple([integer(1), integer(2)]),
      ]);
    });

    // Probed on OTP 29
    it("orders native records by module, then name, then export", () => {
      const a = freshAtomName("a");
      const b = freshAtomName("b");
      const z = freshAtomName("z");

      // Numbers the atoms against their name order, so ordering by number would fail
      AtomOrder.number(z);
      AtomOrder.number(b);
      AtomOrder.number(a);

      assertInOrder([
        record(undefined, {module: a, name: z}),
        record(undefined, {module: b, name: a}),
        record(undefined, {module: b, name: b, isExported: false}),
        record(undefined, {module: b, name: b, isExported: true}),
      ]);
    });

    // Probed on OTP 29
    it("orders native records by field count, then field names, then values", () => {
      assertInOrder([
        record([integer(9)], {fieldNames: ["z"]}),
        record([integer(9), integer(9)], {fieldNames: ["a", "b"]}),
        record([integer(1), integer(1)], {fieldNames: ["a", "c"]}),
        record([integer(1), integer(2)], {fieldNames: ["a", "c"]}),
      ]);
    });

    it("compares native record values in exact order", () => {
      assertBefore(
        record([integer(1)], {fieldNames: ["x"]}),
        record([float(1.0)], {fieldNames: ["x"]}),
      );
    });

    // Probed on OTP 29
    it("orders maps by size, then keys, then values", () => {
      assertInOrder([
        Type.map([[integer(1), integer(1)]]),
        Type.map([[integer(1), integer(2)]]),
        Type.map([[integer(2), integer(1)]]),
        Type.map([[float(1.0), integer(1)]]),
        Type.map([
          [integer(0), integer(0)],
          [integer(1), integer(0)],
        ]),
      ]);
    });

    it("compares map keys in key order, not stored order", () => {
      assertBefore(
        Type.map([
          [integer(3), integer(0)],
          [integer(1), integer(0)],
        ]),
        Type.map([
          [integer(2), integer(0)],
          [integer(3), integer(0)],
        ]),
      );
    });

    it("compares a nested map's atom keys in name order among keys of other types", () => {
      const zz = atom(freshAtomName("zz"));
      const aa = atom(freshAtomName("aa"));

      KeyOrder.compare(zz, aa);

      const build = (zzValue, aaValue) =>
        Type.map([
          [tuple([]), integer(0)],
          [zz, integer(zzValue)],
          [integer(1), integer(0)],
          [aa, integer(aaValue)],
        ]);

      assertBefore(build(2, 1), build(1, 2));
    });

    it("compares the keys of maps of more than 32 keys in key order", () => {
      const build = (missingKey) =>
        Type.map(
          Array.from({length: 41}, (_, i) => i)
            .filter((i) => i !== missingKey)
            .map((i) => [integer(i), integer(0)]),
        );

      // The smallest key that only one of the maps has decides, so the map that has it comes first
      assertBefore(build(30), build(5));
    });

    it("compares map values in key order", () => {
      assertBefore(
        Type.map([
          [integer(2), integer(9)],
          [integer(1), integer(1)],
        ]),
        Type.map([
          [integer(1), integer(2)],
          [integer(2), integer(0)],
        ]),
      );
    });

    it("compares maps keyed by separately built captures of one function as equal", () => {
      const capture1 = capture("Enum", "reverse", 1);
      const capture2 = capture("Enum", "reverse", 1);

      assertEqual(
        Type.map([[capture1, integer(1)]]),
        Type.map([[capture2, integer(1)]]),
      );
    });

    it("puts captures before other funs", () => {
      assertBefore(capture("Enum", "reverse", 1), closure(1));
    });

    it("orders captures by module, function and arity", () => {
      assertInOrder([
        capture("Enum", "reverse", 1),
        capture("Enum", "reverse", 2),
        capture("Enum", "zip", 1),
        capture("List", "first", 1),
      ]);
    });

    // Each test builds its funs last to first, so an order by creation fails it.
    it("puts compiled funs after captures and before other funs", () => {
      const otherFun = closure(1);
      const compiledFun = compiled("Elixir.MyModule", 0, 123, []);

      assertInOrder([capture("Enum", "reverse", 1), compiledFun, otherFun]);
    });

    it("orders compiled funs by module, index, oldUniq, arity, env length, then env", () => {
      const funs = [
        compiled("Elixir.B", 1, 1, [integer(1)], 1),
        compiled("Elixir.B", 1, 1, [integer(0)], 1),
        compiled("Elixir.B", 1, 1, [], 1),
        compiled("Elixir.B", 1, 1, [integer(9)], 0),
        compiled("Elixir.B", 1, 0, [integer(9)], 9),
        compiled("Elixir.B", 0, 9, [integer(9)], 9),
        compiled("Elixir.A", 9, 9, [integer(9)], 9),
      ];

      assertInOrder(funs.reverse());
    });

    it("orders compiled funs by newUniq after arity, one without it first", () => {
      const funs = [
        compiled("Elixir.B", 1, 1, [], 1, Type.bitstring("b")),
        compiled("Elixir.B", 1, 1, [integer(9)], 1, Type.bitstring("a")),
        compiled("Elixir.B", 1, 1, [integer(9)], 1),
      ];

      assertInOrder(funs.reverse());
    });

    it("compares compiled funs with equal newUniqs as the same key", () => {
      assert.equal(
        KeyOrder.compare(
          compiled("Elixir.B", 1, 1, [], 1, Type.bitstring("a")),
          compiled("Elixir.B", 1, 1, [], 1, Type.bitstring("a")),
        ),
        0,
      );
    });

    it("orders atoms in a compiled fun's env by name", () => {
      const a = freshAtomName("a");
      const b = freshAtomName("b");

      AtomOrder.number(b);
      AtomOrder.number(a);

      const funB = compiled("Elixir.MyModule", 0, 123, [atom(b)]);
      const funA = compiled("Elixir.MyModule", 0, 123, [atom(a)]);

      assertBefore(funA, funB);
    });

    it("orders other funs by when they were created", () => {
      assertBefore(closure(1), closure(1));
    });

    it("orders pids by their segments, from the last one", () => {
      assertInOrder([
        Type.pid("nonode@nohost", [9, 9, 1]),
        Type.pid("nonode@nohost", [0, 0, 2]),
        Type.pid("nonode@nohost", [0, 1, 2]),
      ]);
    });

    it("orders pids with equal segments by node", () => {
      assertInOrder([
        Type.pid("a@host", [0, 1, 2]),
        Type.pid("b@host", [0, 1, 2]),
      ]);
    });

    it("orders ports by their segments, from the last one", () => {
      assertInOrder([
        Type.port("nonode@nohost", [9, 1]),
        Type.port("nonode@nohost", [0, 2]),
        Type.port("nonode@nohost", [1, 2]),
      ]);
    });

    it("orders ports with equal segments by node", () => {
      assertBefore(Type.port("a@host", [0, 1]), Type.port("b@host", [0, 1]));
    });

    it("orders references by node, creation, then id words from the last", () => {
      assertInOrder([
        Type.reference("a@host", 9, [9, 9, 9]),
        Type.reference("b@host", 0, [9, 9, 9]),
        Type.reference("b@host", 1, [9, 9, 1]),
        Type.reference("b@host", 1, [0, 0, 2]),
        Type.reference("b@host", 1, [1, 0, 2]),
      ]);
    });

    it("treats references that differ only by trailing zero id words as equal", () => {
      const ref = Type.reference("a@host", 0, [5]);

      assertEqual(ref, Type.reference("a@host", 0, [5, 0]));
      assertEqual(ref, Type.reference("a@host", 0, [5, 0, 0, 0, 0]));
    });

    it("orders references with fewer id words first, not counting trailing zeros", () => {
      assertInOrder([
        Type.reference("a@host", 0, [1, 2, 0]),
        Type.reference("a@host", 0, [9, 9]),
        Type.reference("a@host", 0, [0, 0, 1]),
      ]);
    });

    it("orders references with different id word counts transitively", () => {
      const a = Type.reference("a@host", 0, [1, 0]);
      const b = Type.reference("a@host", 0, [0, 0, 2]);
      const c = Type.reference("a@host", 0, [2, 0, 1]);

      assertInOrder([a, c, b]);
      assertBefore(a, b);
    });

    describe("deeply nested terms", () => {
      for (const shape of DEEP_TERM_SHAPES) {
        it(`${shape}, equal terms`, () => {
          assertEqual(deepTermFixture(shape), deepTermFixture(shape));
        });

        it(`${shape}, terms that differ at the bottom`, () => {
          assertBefore(
            deepTermFixture(shape),
            deepTermFixture(shape, {leaf: integer(2)}),
          );
        });

        it(`${shape}, around the 100th level`, () => {
          for (const depth of [99, 100, 101, 102, 200, 201]) {
            const term = deepTermFixture(shape, {depth});

            assertEqual(term, deepTermFixture(shape, {depth}));

            assertBefore(
              term,
              deepTermFixture(shape, {depth, leaf: integer(2)}),
            );
          }
        });
      }

      it("decides by the first difference, however deep it is", () => {
        const nest = (value) =>
          deepTermFixture("tuple", {depth: 150, leaf: integer(value)});

        assertBefore(
          tuple([nest(1), integer(2)]),
          tuple([nest(2), integer(1)]),
        );

        assertBefore(
          tuple([integer(1), nest(2)]),
          tuple([integer(2), nest(1)]),
        );

        assertBefore(
          tuple([nest(1), integer(1)]),
          tuple([nest(1), integer(2)]),
        );
      });

      it("compares map keys before map values, however deep the keys are", () => {
        const nest = (value) =>
          deepTermFixture("tuple", {depth: 150, leaf: integer(value)});

        assertBefore(
          Type.map([[nest(1), integer(2)]]),
          Type.map([[nest(2), integer(1)]]),
        );
      });

      // Going through all the pairs would take 2^300 steps
      it("stops at the first difference of terms that hold the same nested term many times", () => {
        const build = (value) => {
          let term = integer(value);

          for (let i = 0; i < 300; ++i) {
            term = tuple([term, term]);
          }

          return term;
        };

        assertBefore(build(1), build(2));
      });

      // Without putting the maps off, their keys would be compared at the 100th level, where a pair
      // is put off forever
      it("maps of more than 32 container keys at the 99th level", () => {
        const build = (lastValue) =>
          deepTermFixture("tuple", {
            depth: 99,
            leaf: Type.map(
              Array.from({length: 40}, (_, i) => [
                tuple([integer(i)]),
                integer(i === 39 ? lastValue : 0),
              ]),
            ),
          });

        assertEqual(build(1), build(1));
        assertBefore(build(1), build(2));
      });

      // Maps of more than 32 keys don't keep them in key order
      it("maps of more than 32 keys", () => {
        const wrap = (term, lastValue) =>
          Type.map(
            Array.from({length: 33}, (_, i) => [
              tuple([integer(i), i === 0 ? term : integer(0)]),
              integer(i === 32 ? lastValue : 0),
            ]),
          );

        const build = (leaf, lastValue) => {
          let term = leaf;

          for (let i = 0; i < 120; ++i) {
            term = wrap(term, lastValue);
          }

          return term;
        };

        const term = build(integer(1), 2);

        assertEqual(term, build(integer(1), 2));
        assertBefore(term, build(integer(2), 1));
      });
    });

    describe("compares equal terms built separately as equal", () => {
      it("integer", () => {
        assertEqual(integer(5), integer(5));
      });

      it("float", () => {
        assertEqual(float(1.5), float(1.5));
      });

      it("negative zero float", () => {
        assertEqual(float(-0.0), float(-0.0));
      });

      it("atom", () => {
        assertEqual(atom("a"), atom("a"));
      });

      it("text-backed and bytes-backed bitstrings", () => {
        assertEqual(Type.bitstring("ab"), Bitstring.fromBytes([97, 98]));
      });

      it("bitstrings with leftover bits", () => {
        assertEqual(
          Bitstring.fromBits([1, 0, 1]),
          Bitstring.fromBits([1, 0, 1]),
        );
      });

      it("proper list", () => {
        assertEqual(
          list([integer(1), atom("a")]),
          list([integer(1), atom("a")]),
        );
      });

      it("improper list", () => {
        assertEqual(
          Type.improperList([integer(1), atom("a")]),
          Type.improperList([integer(1), atom("a")]),
        );
      });

      it("tuple", () => {
        assertEqual(
          tuple([integer(1), tuple([float(2.0)])]),
          tuple([integer(1), tuple([float(2.0)])]),
        );
      });

      it("map built in two key orders", () => {
        assertEqual(
          Type.map([
            [atom("a"), integer(1)],
            [integer(2), list([])],
          ]),
          Type.map([
            [integer(2), list([])],
            [atom("a"), integer(1)],
          ]),
        );
      });

      it("capture", () => {
        assertEqual(
          capture("Enum", "reverse", 1),
          capture("Enum", "reverse", 1),
        );
      });

      it("compiled fun", () => {
        assertEqual(
          compiled("Elixir.MyModule", 0, 123, [atom("a"), integer(1)]),
          compiled("Elixir.MyModule", 0, 123, [atom("a"), integer(1)]),
        );
      });

      it("other fun with itself", () => {
        const fun = closure(1);

        assertEqual(fun, fun);
      });

      it("pid", () => {
        assertEqual(
          Type.pid("nonode@nohost", [0, 11, 222]),
          Type.pid("nonode@nohost", [0, 11, 222]),
        );
      });

      it("port", () => {
        assertEqual(
          Type.port("nonode@nohost", [0, 11]),
          Type.port("nonode@nohost", [0, 11]),
        );
      });

      it("reference", () => {
        assertEqual(
          Type.reference("nonode@nohost", 0, [3, 2, 1]),
          Type.reference("nonode@nohost", 0, [3, 2, 1]),
        );
      });

      it("native record", () => {
        assertEqual(record(), record());
      });
    });
  });

  describe("compareNested()", () => {
    it("orders atoms by name", () => {
      const a = atom(freshAtomName("a"));
      const b = atom(freshAtomName("b"));

      KeyOrder.compare(b, a);

      assert.equal(KeyOrder.compareNested(a, b), -1);
      assert.equal(KeyOrder.compareNested(b, a), 1);
    });

    it("compares other types the way compare() does", () => {
      assert.equal(KeyOrder.compareNested(integer(1), float(0.5)), -1);
      assert.equal(KeyOrder.compareNested(tuple([]), tuple([])), 0);
    });
  });
});
