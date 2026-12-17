"use strict";

import {
  assert,
  contextFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import MemorySize from "../../assets/js/memory_size.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

const FLOAT_SIZE = 56;

describe("MemorySize", () => {
  describe("estimate()", () => {
    const estimate = (...terms) => MemorySize.estimate(terms);

    const integerEntries = (count) =>
      Array.from({length: count}, (_elem, index) => [
        Type.integer(index),
        Type.integer(index),
      ]);

    it("no terms", () => {
      assert.equal(estimate(), 0);
    });

    it("adds up the given terms", () => {
      assert.equal(estimate(Type.float(1.5), Type.tuple()), FLOAT_SIZE + 48);
    });

    it("leaves the given array unchanged", () => {
      const terms = [Type.float(1.5), Type.tuple()];
      MemorySize.estimate(terms);

      assert.deepStrictEqual(terms, [Type.float(1.5), Type.tuple()]);
    });

    it("atom", () => {
      assert.equal(estimate(Type.atom("abc")), 0);
    });

    describe("integer", () => {
      it("in the safe range", () => {
        assert.equal(estimate(Type.integer(Number.MAX_SAFE_INTEGER)), 0);
      });

      it("outside the safe range, up to 64 bits", () => {
        assert.equal(estimate(Type.integer(2n ** 64n - 1n)), 24);
      });

      it("outside the safe range, over 64 bits", () => {
        assert.equal(estimate(Type.integer(2n ** 64n)), 32);
      });

      it("outside the safe range, negative", () => {
        assert.equal(estimate(Type.integer(-(2n ** 64n - 1n))), 24);
      });
    });

    it("float", () => {
      assert.equal(estimate(Type.float(1.5)), FLOAT_SIZE);
    });

    describe("tuple", () => {
      it("empty", () => {
        assert.equal(estimate(Type.tuple()), 48);
      });

      it("non-empty", () => {
        const tuple = Type.tuple([Type.integer(1), Type.float(1.5)]);

        assert.equal(estimate(tuple), 48 + 2 * 8 + FLOAT_SIZE);
      });
    });

    describe("list", () => {
      it("empty", () => {
        assert.equal(estimate(Type.list()), 0);
      });

      it("proper", () => {
        const list = Type.list([Type.integer(1), Type.float(1.5)]);

        assert.equal(estimate(list), 2 * 64 + FLOAT_SIZE);
      });

      it("improper", () => {
        const list = Type.improperList([
          Type.integer(1),
          Type.integer(2),
          Type.float(1.5),
        ]);

        assert.equal(estimate(list), 2 * 64 + FLOAT_SIZE);
      });
    });

    describe("map", () => {
      it("empty", () => {
        assert.equal(estimate(Type.map()), 184);
      });

      it("counts keys and values", () => {
        const map = Type.map([
          [Type.float(1.5), Type.float(2.5)],
          [Type.atom("a"), Type.integer(1)],
        ]);

        assert.equal(estimate(map), 184 + 2 * 16 + 2 * FLOAT_SIZE);
      });

      it("32 keys", () => {
        assert.equal(estimate(Type.map(integerEntries(32))), 184 + 32 * 16);
      });

      it("33 keys", () => {
        const entries = integerEntries(32).concat([
          [Type.float(1.5), Type.float(2.5)],
        ]);

        assert.equal(estimate(Type.map(entries)), 33 * 104 + 2 * FLOAT_SIZE);
      });
    });

    describe("bitstring", () => {
      it("text only", () => {
        assert.equal(estimate(Type.bitstring("abc")), 72 + 24 + 8);
      });

      it("text with a wide character", () => {
        // 5 characters of 2 bytes
        assert.equal(estimate(Type.bitstring("abcdż")), 72 + 24 + 16);
      });

      it("bytes only", () => {
        const bitstring = Bitstring.fromBytes(new Uint8Array(10));

        assert.equal(estimate(bitstring), 72 + 200 + 10);
      });

      it("bytes that aren't valid UTF-8, after a decoding attempt", () => {
        const bitstring = Bitstring.fromBytes(new Uint8Array([255, 255]));
        Bitstring.maybeSetTextFromBytes(bitstring);

        assert.equal(estimate(bitstring), 72 + 200 + 2);
      });

      it("text, bytes and hex", () => {
        const bitstring = Bitstring.fromBytes(
          new Uint8Array([97, 98, 99, 100, 101]),
        );

        Bitstring.maybeSetTextFromBytes(bitstring);
        Bitstring.maybeResolveHex(bitstring);

        // 5 characters of text and 10 of hex
        assert.equal(estimate(bitstring), 72 + (24 + 8) + (24 + 16) + 200 + 5);
      });

      it("a view counts its whole buffer", () => {
        const bytes = new Uint8Array(1000);
        const bitstring = Bitstring.fromBytes(bytes.subarray(10, 12));

        assert.equal(estimate(bitstring), 72 + 200 + 1000);
      });

      it("two views of one buffer count the buffer once", () => {
        const bytes = new Uint8Array(1000);

        const size = estimate(
          Bitstring.fromBytes(bytes.subarray(10, 12)),
          Bitstring.fromBytes(bytes.subarray(20, 22)),
        );

        assert.equal(size, 2 * (72 + 200) + 1000);
      });

      it("doesn't fill the caches", () => {
        const textBitstring = Type.bitstring("abc");
        const bytesBitstring = Bitstring.fromBytes(new Uint8Array([97, 98]));

        estimate(textBitstring, bytesBitstring);

        assert.deepStrictEqual(textBitstring, Type.bitstring("abc"));

        assert.deepStrictEqual(
          bytesBitstring,
          Bitstring.fromBytes(new Uint8Array([97, 98])),
        );
      });
    });

    describe("native record", () => {
      const recordSize = 96 + 2 * 8;
      const definitionSize = 264 + 2 * 40;

      it("counts the values and the definition", () => {
        const record = nativeRecordFixture([Type.integer(1), Type.float(1.5)]);

        assert.equal(
          estimate(record),
          recordSize + definitionSize + FLOAT_SIZE,
        );
      });

      it("counts a shared definition once", () => {
        const record1 = nativeRecordFixture();

        const record2 = Type.nativeRecord(
          Type.nativeRecordDefinitionOf(record1),
          [Type.integer(3), Type.integer(4)],
        );

        assert.equal(
          estimate(record1, record2),
          2 * recordSize + definitionSize,
        );
      });

      it("counts each definition that isn't shared", () => {
        assert.equal(
          estimate(nativeRecordFixture(), nativeRecordFixture()),
          2 * (recordSize + definitionSize),
        );
      });
    });

    it("pid", () => {
      assert.equal(estimate(Type.pid("my_node@my_host", [1, 2, 3])), 120);
    });

    it("port", () => {
      assert.equal(estimate(Type.port("my_node@my_host", [1, 2])), 120);
    });

    it("reference", () => {
      assert.equal(
        estimate(Type.reference("my_node@my_host", 0, [1, 2, 3])),
        128,
      );
    });

    describe("anonymous function", () => {
      it("with variables in scope", () => {
        const context = contextFixture({
          vars: {a: Type.integer(1), b: Type.float(1.5)},
        });

        const fun = Type.anonymousFunction(1, [], context);

        assert.equal(estimate(fun), 264 + 2 * 8 + FLOAT_SIZE);
      });

      it("with a stacktrace in scope", () => {
        const context = contextFixture({
          stacktrace: Type.list([Type.float(1.5)]),
        });

        const fun = Type.anonymousFunction(1, [], context);

        assert.equal(estimate(fun), 264 + 64 + FLOAT_SIZE);
      });

      it("with a variable entry that isn't a term", () => {
        const context = contextFixture({
          vars: {a: Type.integer(1), __matched__: {b: Type.float(1.5)}},
        });

        const fun = Type.anonymousFunction(1, [], context);

        assert.equal(estimate(fun), 264 + 2 * 8);
      });

      it("compiled, with captured values", () => {
        const fun = Type.compiledFunction(
          Type.atom("my_module"),
          "my_fun",
          1,
          0,
          0,
          [Type.integer(1), Type.float(1.5)],
          () => null,
        );

        assert.equal(estimate(fun), 264 + 2 * 8 + FLOAT_SIZE);
      });
    });

    it("not a term", () => {
      const size = estimate(
        null,
        undefined,
        "abc",
        true,
        1.5,
        NaN,
        {a: 1},
        () => null,
        Symbol("abc"),
        Type.variablePattern("x"),
      );

      assert.equal(size, 0);
    });

    it("counts a value used twice once", () => {
      const float = Type.float(1.5);

      assert.equal(
        estimate(Type.tuple([float, float]), float),
        48 + 2 * 8 + FLOAT_SIZE,
      );
    });

    it("counts a shared list tail once", () => {
      const tail = Type.list([Type.integer(1), Type.integer(2)]);

      const size = estimate(
        Type.cons(Type.integer(3), tail),
        Type.cons(Type.integer(4), tail),
      );

      assert.equal(size, 4 * 64);
    });

    it("deeply shared terms", () => {
      let tuple = Type.tuple();

      // 2^100 paths lead to the innermost tuple
      for (let i = 0; i < 100; i++) {
        tuple = Type.tuple([tuple, tuple]);
      }

      assert.equal(estimate(tuple), 48 + 100 * (48 + 2 * 8));
    });

    it("long list", () => {
      const list = Type.list(new Array(200_000).fill(Type.integer(1)));

      assert.equal(estimate(list), 200_000 * 64);
    });

    it("deeply nested term", () => {
      let tuple = Type.tuple();

      for (let i = 0; i < 200_000; i++) {
        tuple = Type.tuple([tuple]);
      }

      assert.equal(estimate(tuple), 48 + 200_000 * (48 + 8));
    });

    it("huge tuple", () => {
      const tuple = Type.tuple(new Array(200_000).fill(Type.integer(1)));

      assert.equal(estimate(tuple), 48 + 200_000 * 8);
    });
  });

  describe("stringSize()", () => {
    it("empty", () => {
      assert.equal(MemorySize.stringSize(""), 24);
    });

    it("rounds up to 8 bytes", () => {
      assert.equal(MemorySize.stringSize("12345678"), 32);
      assert.equal(MemorySize.stringSize("123456789"), 40);
    });

    it("characters up to U+00FF take 1 byte", () => {
      assert.equal(MemorySize.stringSize("\u00ff".repeat(8)), 32);
    });

    it("a character past U+00FF makes every character take 2 bytes", () => {
      assert.equal(MemorySize.stringSize("1234567\u0100"), 40);
    });

    it("a character past U+FFFF counts as 2 characters", () => {
      assert.equal(MemorySize.stringSize("123456\u{1f600}"), 40);
    });
  });
});
