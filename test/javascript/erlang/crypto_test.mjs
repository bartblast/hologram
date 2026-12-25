"use strict";

import {
  assert,
  assertBoxedError,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Crypto from "../../../assets/js/erlang/crypto.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/crypto_test.exs
// Always update both together.

// The bytes 0 to 250, over and over.
const buildData = (size) =>
  Bitstring.fromBytes(Uint8Array.from({length: size}, (_item, i) => i % 251));

// Asserts that a NIF raised the error, given as in _raise_error/3, on a frame of its own.
const assertNifError = (error, functionName, args, expected) => {
  const {id, file, line, arg, message} = expected;

  assert.deepStrictEqual(
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    error.value,
    Type.tuple([
      Type.atom(id),
      Type.map([
        [Type.atom("c_file_name"), Type.charlist(file)],
        [Type.atom("c_file_line_num"), Type.integer(line)],
        [Type.atom("c_function_arg_num"), Type.integer(arg)],
      ]),
      Type.charlist(message),
    ]),
  );

  const [frame] = error.stacktrace;

  assert.strictEqual(frame.module, "crypto");
  assert.strictEqual(frame.function, functionName);
  assert.deepStrictEqual(frame.arityOrArgs, Type.list(args));
  assert.isNull(frame.errorInfo);
};

describe("Erlang_Crypto", () => {
  // The compiled :crypto.hash/2 turns the data into a binary before it calls the NIF, so the test with
  // iolists is only on the Elixir side.
  describe("hash_nif/2", () => {
    const hash_nif = Erlang_Crypto["hash_nif/2"];

    const hash = (type, data) =>
      Buffer.from(Bitstring.toBytes(hash_nif(Type.atom(type), data))).toString(
        "hex",
      );

    it("SHA-256 of the NIST test vectors", () => {
      const expected = [
        [
          "",
          "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        ],
        [
          "abc",
          "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        ],
        [
          "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
          "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
        ],
      ];

      for (const [text, digest] of expected) {
        assert.equal(hash("sha256", Type.bitstring(text)), digest);
      }
    });

    it("SHA-256 of data around the block size and of 20,000 bytes", () => {
      const expected = [
        [
          55,
          "463eb28e72f82e0a96c0a4cc53690c571281131f672aa229e0d45ae59b598b59",
        ],
        [
          56,
          "da2ae4d6b36748f2a318f23e7ab1dfdf45acdc9d049bd80e59de82a60895f562",
        ],
        [
          63,
          "29af2686fd53374a36b0846694cc342177e428d1647515f078784d69cdb9e488",
        ],
        [
          64,
          "fdeab9acf3710362bd2658cdc9a29e8f9c757fcf9811603a8c447cd1d9151108",
        ],
        [
          65,
          "4bfd2c8b6f1eec7a2afeb48b934ee4b2694182027e6d0fc075074f2fabb31781",
        ],
        [
          20000,
          "93a6015a3874a774dd59fdd5db19414b301525381eb5ddcc265cdcc68bb9d350",
        ],
      ];

      for (const [size, digest] of expected) {
        assert.equal(hash("sha256", buildData(size)), digest);
      }
    });

    it("SHA-224 of the NIST test vectors", () => {
      const expected = [
        ["", "d14a028c2a3a2bc9476102bb288234c415a2b01f828ea62ac5b3e42f"],
        ["abc", "23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7"],
        [
          "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
          "75388b16512776cc5dba5da1fd890150b0c6455cb4f58b1952522525",
        ],
      ];

      for (const [text, digest] of expected) {
        assert.equal(hash("sha224", Type.bitstring(text)), digest);
      }
    });

    it("SHA-224 of data around the block size and of 20,000 bytes", () => {
      const expected = [
        [55, "8991dfba74284e04dc7581c7c3e4068ff6cb7a63733361429834bb56"],
        [56, "2b2cd637c16ad7290bb067ad7d8fd04e204fa43a84366afc7130f4ef"],
        [63, "049e8dd7eab3378ce9f823bfb569e5b270235d4b7f9623606971998f"],
        [64, "c37b88a3522dbf7ac30d1c68ea397ac11d4773571aed01ddab73531e"],
        [65, "114b5fd665736a96585c5d5837d35250aed73c725252cbf7f8b121f6"],
        [20000, "564ca6079b1186aa7e0ec9ba3e981c0cf9672823602a776af8257a8e"],
      ];

      for (const [size, digest] of expected) {
        assert.equal(hash("sha224", buildData(size)), digest);
      }
    });

    it("leaves the data as it is", () => {
      const data = buildData(65);
      hash("sha256", data);

      assert.deepStrictEqual(data, buildData(65));
    });

    it("raises if the type is unknown or not an atom", () => {
      const data = Type.bitstring("abc");

      for (const type of [
        Type.atom("sha257"),
        Type.atom("toString"),
        Type.bitstring("sha256"),
        Type.integer(256),
      ]) {
        try {
          hash_nif(type, data);
        } catch (error) {
          assertNifError(error, "hash_nif", [type, data], {
            id: "badarg",
            file: "hash.c",
            line: 119,
            arg: 0,
            message: "Bad digest type",
          });

          continue;
        }

        assert.fail("expected an error");
      }
    });

    // Client-only: the BEAM has these types.
    it("raises a not yet ported error for a type the client doesn't have", () => {
      for (const type of ["blake2b", "md5", "sha", "sha3_256"]) {
        assert.throw(
          () => hash(type, Type.bitstring("abc")),
          HologramInterpreterError,
          `Function :crypto.hash_nif/2 is not yet ported for :${type}.`,
        );
      }
    });
  });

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
