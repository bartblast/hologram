"use strict";

import {
  assert,
  assertBoxedError,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Crypto from "../../../assets/js/erlang/crypto.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/crypto_test.exs
// Always update both together.

describe("Erlang_Crypto", () => {
  describe("strong_rand_bytes_nif/1", () => {
    const strong_rand_bytes_nif = Erlang_Crypto["strong_rand_bytes_nif/1"];

    const assertBadarg = (arg) => {
      assertBoxedError(
        () => strong_rand_bytes_nif(arg),
        "ArgumentError",
        "argument error",
      );
    };

    it("returns a binary of the given size", () => {
      const result = strong_rand_bytes_nif(Type.integer(16));

      assert.isTrue(Type.isBinary(result));
      assert.equal(Bitstring.calculateBitCount(result), 16 * 8);
    });

    it("returns different bytes on each call", () => {
      const result1 = strong_rand_bytes_nif(Type.integer(16));
      const result2 = strong_rand_bytes_nif(Type.integer(16));

      assert.notDeepEqual(result1, result2);
    });

    it("returns an empty binary for size 0", () => {
      const result = strong_rand_bytes_nif(Type.integer(0));

      assert.isTrue(Type.isBinary(result));
      assert.equal(Bitstring.calculateBitCount(result), 0);
    });

    it("size above 65,536 bytes", () => {
      const result = strong_rand_bytes_nif(Type.integer(200_000));

      assert.isTrue(Type.isBinary(result));
      assert.equal(Bitstring.calculateBitCount(result), 200_000 * 8);

      const bytes = Bitstring.toBytes(result);

      // Client-only: the bytes are filled in parts of 65,536.
      for (let offset = 0; offset < 200_000; offset += 65_536) {
        const part = bytes.subarray(offset, offset + 65_536);

        assert.isTrue(part.some((byte) => byte !== 0));
      }
    });

    // Client-only: the BEAM can't be made to run out of memory in a test.
    it("returns false if the browser can't allocate the bytes", () => {
      for (const failure of [
        new RangeError("Array buffer allocation failed"),
        "out of memory",
      ]) {
        const stub = sinon.stub(globalThis, "Uint8Array").callsFake(() => {
          throw failure;
        });

        let result;

        try {
          result = strong_rand_bytes_nif(Type.integer(16));
        } finally {
          stub.restore();
        }

        assert.deepStrictEqual(result, Type.boolean(false));
      }
    });

    it("raises ArgumentError if the size is negative", () => {
      assertBadarg(Type.integer(-1));
    });

    it("raises ArgumentError if the size is above 2,147,483,647", () => {
      assertBadarg(Type.integer(2_147_483_648));
      assertBadarg(Type.integer(2n ** 64n));
    });

    it("raises ArgumentError if the size is not an integer", () => {
      assertBadarg(Type.float(1.0));
      assertBadarg(Type.atom("abc"));
      assertBadarg(Type.bitstring("abc"));
    });

    it("error frame carries args and no error_info", () => {
      const arg = Type.integer(-1);

      try {
        strong_rand_bytes_nif(arg);
        assert.fail("expected an error");
      } catch (error) {
        const [frame] = error.stacktrace;

        assert.strictEqual(frame.module, "crypto");
        assert.strictEqual(frame.function, "strong_rand_bytes_nif");
        assert.deepStrictEqual(frame.arityOrArgs, Type.list([arg]));
        assert.isNull(frame.errorInfo);
      }
    });
  });
});
