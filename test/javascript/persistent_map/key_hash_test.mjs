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
import KeyHash from "../../../assets/js/persistent_map/key_hash.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const context = contextFixture();

const atom = Type.atom;
const float = Type.float;
const integer = Type.integer;
const list = Type.list;
const record = nativeRecordFixture;
const tuple = Type.tuple;

function assertDifferent(term1, term2) {
  assert.notEqual(KeyHash.hash(term1), KeyHash.hash(term2));
}

function assertSame(term1, term2) {
  assert.equal(KeyHash.hash(term1), KeyHash.hash(term2));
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

describe("KeyHash", () => {
  describe("hash()", () => {
    it("returns an unsigned 32-bit integer", () => {
      const terms = [
        integer(-1),
        integer(123),
        integer(2n ** 100n),
        float(-1.5),
        atom("a"),
        Type.bitstring("abc"),
        list([integer(1), integer(2)]),
        tuple([integer(1), atom("b")]),
        Type.map([[atom("a"), integer(1)]]),
        record(),
      ];

      for (const term of terms) {
        const hash = KeyHash.hash(term);

        assert.isTrue(Number.isInteger(hash));
        assert.isAtLeast(hash, 0);
        assert.isAtMost(hash, 2 ** 32 - 1);
      }
    });

    describe("hashes equal terms built separately equal", () => {
      it("atom", () => {
        assertSame(atom("a"), atom("a"));
      });

      it("integer", () => {
        assertSame(integer(123), integer(123));
        assertSame(integer(-7), integer(-7));
      });

      it("integers at the edges of the signed 32-bit range", () => {
        for (const value of [
          2n ** 31n - 1n,
          2n ** 31n,
          -(2n ** 31n),
          -(2n ** 31n) - 1n,
        ]) {
          assertSame(integer(value), integer(value));
        }
      });

      it("big integer", () => {
        assertSame(integer(2n ** 100n + 5n), integer(2n ** 100n + 5n));
        assertSame(integer(-(2n ** 40n)), integer(-(2n ** 40n)));
      });

      it("float", () => {
        assertSame(float(1.5), float(1.5));
      });

      it("text-backed and bytes-backed bitstring", () => {
        assertSame(Type.bitstring("abc"), Bitstring.fromBytes([97, 98, 99]));
      });

      it("bitstrings that differ only in bits past their end", () => {
        const bitstring1 = Bitstring.fromBits([1, 0, 1]);
        const bitstring2 = Bitstring.fromBytes([0b10111111], 3);

        assertSame(bitstring1, bitstring2);
      });

      it("proper list", () => {
        assertSame(
          list([integer(1), atom("a")]),
          list([integer(1), atom("a")]),
        );
      });

      it("improper list", () => {
        assertSame(
          Type.improperList([integer(1), integer(2)]),
          Type.improperList([integer(1), integer(2)]),
        );
      });

      it("tuple", () => {
        assertSame(
          tuple([integer(1), Type.bitstring("a")]),
          tuple([integer(1), Type.bitstring("a")]),
        );
      });

      it("native record", () => {
        assertSame(record(), record());
      });

      it("map built in two key orders", () => {
        assertSame(
          Type.map([
            [atom("a"), integer(1)],
            [integer(2), float(3.0)],
          ]),
          Type.map([
            [integer(2), float(3.0)],
            [atom("a"), integer(1)],
          ]),
        );
      });

      it("text-backed and bytes-backed bitstring nested in a tuple", () => {
        assertSame(
          tuple([Type.bitstring("abc")]),
          tuple([Bitstring.fromBytes([97, 98, 99])]),
        );
      });

      it("map with atom keys nested in a list, built in two key orders", () => {
        assertSame(
          list([
            Type.map([
              [atom("a"), integer(1)],
              [atom("b"), tuple([atom("c")])],
            ]),
          ]),
          list([
            Type.map([
              [atom("b"), tuple([atom("c")])],
              [atom("a"), integer(1)],
            ]),
          ]),
        );
      });

      it("pid", () => {
        assertSame(
          Type.pid("nonode@nohost", [0, 11, 222]),
          Type.pid("nonode@nohost", [0, 11, 222]),
        );
      });

      it("port", () => {
        assertSame(
          Type.port("nonode@nohost", [0, 11]),
          Type.port("nonode@nohost", [0, 11]),
        );
      });

      it("port with a BigInt ID", () => {
        assertSame(
          Type.port("nonode@nohost", [2n ** 53n + 1n, 0]),
          Type.port("nonode@nohost", [2n ** 53n + 1n, 0]),
        );
      });

      it("reference", () => {
        assertSame(
          Type.reference("nonode@nohost", 0, [3, 2, 1]),
          Type.reference("nonode@nohost", 0, [3, 2, 1]),
        );
      });

      it("captures of the same function", () => {
        assertSame(
          capture("Elixir.MyModule", "my_fun", 2),
          capture("Elixir.MyModule", "my_fun", 2),
        );
      });

      it("captures of the same function built in different modules", () => {
        assertSame(
          Type.functionCapture(
            "Elixir.MyModule",
            "my_fun",
            2,
            [],
            contextFixture({module: "Elixir.ModuleA"}),
          ),
          Type.functionCapture(
            "Elixir.MyModule",
            "my_fun",
            2,
            [],
            contextFixture({module: "Elixir.ModuleB"}),
          ),
        );
      });

      it("compiled funs with the same module, index, oldUniq, arity and env", () => {
        assertSame(
          compiled("Elixir.MyModule", 0, 123, [atom("a"), integer(1)]),
          compiled("Elixir.MyModule", 0, 123, [atom("a"), integer(1)]),
        );
      });

      it("compiled funs with equal newUniqs", () => {
        assertSame(
          compiled("Elixir.MyModule", 0, 123, [], 1, Type.bitstring("a")),
          compiled("Elixir.MyModule", 0, 123, [], 1, Type.bitstring("a")),
        );
      });

      it("the same non-capture fun", () => {
        const fun = Type.anonymousFunction(0, [], context);

        assertSame(fun, fun);
      });
    });

    it("hashes nested atoms through AtomOrder, numbering them", () => {
      const a = freshAtomName("a");
      const b = freshAtomName("b");

      KeyHash.hash(tuple([atom(b)]));

      // Number a first, so the assertion can't be what numbers b.
      const numberA = AtomOrder.number(a);

      assert.isBelow(AtomOrder.number(b), numberA);
    });

    describe("hashes different terms differently", () => {
      it("integer vs float", () => {
        assertDifferent(integer(1), float(1.0));
      });

      it("0.0 vs -0.0", () => {
        assertDifferent(float(0.0), float(-0.0));
      });

      it("proper vs improper list", () => {
        assertDifferent(
          list([integer(1), integer(2)]),
          Type.improperList([integer(1), integer(2)]),
        );
      });

      it("tuple vs list", () => {
        assertDifferent(
          tuple([integer(1), integer(2)]),
          list([integer(1), integer(2)]),
        );
      });

      it("native record vs tuple with the same values", () => {
        assertDifferent(record(), tuple([integer(1), integer(2)]));
      });

      it("native records with different modules", () => {
        assertDifferent(record(), record(undefined, {module: "other"}));
      });

      it("native records with different names", () => {
        assertDifferent(record(), record(undefined, {name: "other"}));
      });

      it("native records with different exports", () => {
        assertDifferent(record(), record(undefined, {isExported: false}));
      });

      it("native records with different field orders", () => {
        assertDifferent(record(), record(undefined, {fieldNames: ["y", "x"]}));
      });

      it("native records with different field counts", () => {
        assertDifferent(
          record([integer(1)], {fieldNames: ["x"]}),
          record([integer(1), integer(2)], {fieldNames: ["x", "y"]}),
        );
      });

      it("native records with different values", () => {
        assertDifferent(record(), record([integer(1), integer(3)]));
      });

      it("integers on either side of the signed 32-bit range edges", () => {
        assertDifferent(integer(2n ** 31n - 1n), integer(2n ** 31n));
        assertDifferent(integer(-(2n ** 31n)), integer(-(2n ** 31n) - 1n));
      });

      it("big integers of opposite signs", () => {
        assertDifferent(integer(2n ** 40n), integer(-(2n ** 40n)));
      });

      it("bitstrings of different bit lengths", () => {
        assertDifferent(Bitstring.fromBits([1]), Bitstring.fromBits([1, 0]));
      });

      it("captures of different functions", () => {
        assertDifferent(
          capture("Elixir.MyModule", "my_fun", 1),
          capture("Elixir.MyModule", "my_fun", 2),
        );
      });

      it("compiled funs with different env items", () => {
        assertDifferent(
          compiled("Elixir.MyModule", 0, 123, [integer(1)]),
          compiled("Elixir.MyModule", 0, 123, [integer(2)]),
        );
      });

      it("compiled funs with different newUniqs", () => {
        assertDifferent(
          compiled("Elixir.MyModule", 0, 123, [], 1, Type.bitstring("a")),
          compiled("Elixir.MyModule", 0, 123, [], 1, Type.bitstring("b")),
        );
      });

      it("compiled funs with and without a newUniq", () => {
        assertDifferent(
          compiled("Elixir.MyModule", 0, 123, [], 1, Type.bitstring("")),
          compiled("Elixir.MyModule", 0, 123, []),
        );
      });

      it("compiled funs with different indexes", () => {
        assertDifferent(
          compiled("Elixir.MyModule", 0, 123, []),
          compiled("Elixir.MyModule", 1, 123, []),
        );
      });

      it("compiled funs with different oldUniqs", () => {
        assertDifferent(
          compiled("Elixir.MyModule", 0, 123, []),
          compiled("Elixir.MyModule", 0, 124, []),
        );
      });

      it("compiled funs with different modules", () => {
        assertDifferent(
          compiled("Elixir.ModuleA", 0, 123, []),
          compiled("Elixir.ModuleB", 0, 123, []),
        );
      });

      it("different non-capture funs", () => {
        assertDifferent(
          Type.anonymousFunction(0, [], context),
          Type.anonymousFunction(0, [], context),
        );
      });

      it("ports with BigInt IDs that differ only in the low 32 bits", () => {
        assertDifferent(
          Type.port("nonode@nohost", [2n ** 60n + 1n, 0]),
          Type.port("nonode@nohost", [2n ** 60n + 2n, 0]),
        );
      });

      it("ports with BigInt IDs that differ only in the high 32 bits", () => {
        assertDifferent(
          Type.port("nonode@nohost", [2n ** 60n, 0]),
          Type.port("nonode@nohost", [2n ** 61n, 0]),
        );
      });

      it("references with different creations", () => {
        assertDifferent(
          Type.reference("nonode@nohost", 0, [3, 2, 1]),
          Type.reference("nonode@nohost", 1, [3, 2, 1]),
        );
      });

      // The references are equal (see KeyHash.#feedReference).
      it("references with different numbers of trailing zero ID words, copying the BEAM's quirk", () => {
        const ref1 = Type.reference("nonode@nohost", 0, [5]);
        const ref2 = Type.reference("nonode@nohost", 0, [5, 0]);

        assertDifferent(ref1, ref2);
        assertDifferent(tuple([ref1]), tuple([ref2]));
      });

      it("maps with swapped values", () => {
        assertDifferent(
          Type.map([
            [integer(1), integer(2)],
            [integer(2), integer(1)],
          ]),
          Type.map([
            [integer(1), integer(1)],
            [integer(2), integer(2)],
          ]),
        );
      });
    });

    describe("deeply nested terms", () => {
      for (const shape of DEEP_TERM_SHAPES) {
        it(`${shape}, equal terms`, () => {
          assertSame(deepTermFixture(shape), deepTermFixture(shape));
        });

        it(`${shape}, terms that differ at the bottom`, () => {
          assertDifferent(
            deepTermFixture(shape),
            deepTermFixture(shape, {leaf: integer(2)}),
          );
        });

        it(`${shape}, around the 100th level`, () => {
          for (const depth of [99, 100, 101, 102, 200, 201]) {
            const term = deepTermFixture(shape, {depth});
            const other = deepTermFixture(shape, {depth, leaf: integer(2)});

            assertSame(term, deepTermFixture(shape, {depth}));
            assertDifferent(term, other);
            assertDifferent(term, deepTermFixture(shape, {depth: depth + 1}));
          }
        });
      }

      it("empty list at the 100th level hashes as plain recursion would hash it", () => {
        const term = deepTermFixture("tuple", {depth: 100, leaf: list()});
        assert.equal(KeyHash.hash(term), 663142012);
      });

      it("empty containers at the 100th level", () => {
        const leaves = [list(), tuple([]), Type.map()];

        const hashes = leaves.map((leaf) =>
          KeyHash.hash(deepTermFixture("tuple", {depth: 100, leaf})),
        );

        assert.equal(new Set(hashes).size, 3);
      });
    });

    it("spreads integer keys over every low nibble", () => {
      const counts = new Array(16).fill(0);

      for (let i = 0; i < 1000; ++i) {
        ++counts[KeyHash.hash(integer(i)) & 0xf];
      }

      // 62.5 each on average
      for (const count of counts) {
        assert.isAtLeast(count, 40);
        assert.isAtMost(count, 85);
      }
    });
  });
});
