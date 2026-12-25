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

    it("SHA-512 of the NIST test vectors", () => {
      const expected = [
        [
          "",
          "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
        ],
        [
          "abc",
          "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
        ],
        [
          "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
          "8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909",
        ],
      ];

      for (const [text, digest] of expected) {
        assert.equal(hash("sha512", Type.bitstring(text)), digest);
      }
    });

    it("SHA-512 of data around the block size and of 20,000 bytes", () => {
      const expected = [
        [
          111,
          "a1a111449b198d9b1f538bad7f3fc1022b3a5b1a5e90a0bc860de8512746cbc31599e6c834de3a3235327af0b51ff57bf7acf1974a73014d9c3953812edc7c8d",
        ],
        [
          112,
          "c5fbd731d19d2ae1180f001be72c2c1aaba1d7b094b3748880e24593b8e117a750e11c1bd867cc2f96dace8c8b74abd2d5c4f236be444e77d30d1916174070b9",
        ],
        [
          119,
          "43e497279c2ce805903a33b54b746ea92d607f7c4807986c849823b81097a9099b5896ac7cc66df3a93edc8a91b6f3971d6c7f5688daf635737760bd080e27b3",
        ],
        [
          120,
          "9636708964c5ff6600510319e07bf3fcfcb1f4058fec278efb677964ba1e140c1632505452f802e99bcf09da3d456dc3868d149a0788a730e49d239ce7415145",
        ],
        [
          127,
          "eab89674feaa34e27aebeeff3c0a4d70070bb872d5e9f186cf1dbbdee517b6e35724d629ff025a5b07185e911ada7e3c8acf830aa0e4f71777bd2d44f504f7f0",
        ],
        [
          128,
          "1dffd5e3adb71d45d2245939665521ae001a317a03720a45732ba1900ca3b8351fc5c9b4ca513eba6f80bc7b1d1fdad4abd13491cb824d61b08d8c0e1561b3f7",
        ],
        [
          129,
          "1d9da57fbbdab09afb3506ab2d223d06109d65c1c8ad197f50138f714bc4c3f2fe5787922639c680acad1c651f955990425954ce2cba0c5cc83f2667d878eb0f",
        ],
        [
          20000,
          "654c1b4f6ba606d0af75799531862053ef3a506733bf758fe5508c00b92eb6a4c4fe61a993c1b60a8a836cbf19669a0ea02a602af3d63da9fbaaa2fc2d81b2f0",
        ],
      ];

      for (const [size, digest] of expected) {
        assert.equal(hash("sha512", buildData(size)), digest);
      }
    });

    it("SHA-384 of the NIST test vectors", () => {
      const expected = [
        [
          "",
          "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b",
        ],
        [
          "abc",
          "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7",
        ],
        [
          "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
          "09330c33f71147e83d192fc782cd1b4753111b173b3b05d22fa08086e3b0f712fcc7c71a557e2db966c3e9fa91746039",
        ],
      ];

      for (const [text, digest] of expected) {
        assert.equal(hash("sha384", Type.bitstring(text)), digest);
      }
    });

    it("SHA-384 of data around the block size and of 20,000 bytes", () => {
      const expected = [
        [
          111,
          "f5f9fe110d809d34029de262a01b208356caec6e054c7f926b2591f6c9780579d4b59f5578c6f531a84f158a33660cef",
        ],
        [
          112,
          "33ba080ec0ccb378e4e95fed3b26c23aa1a280476e007519ee47f60cd9c5c8a65d627259a9aa2fd33ca06d3c14ee5548",
        ],
        [
          119,
          "0c8d3031d85cefa23a09e13ce03623f0e648a030e43700c82aa1c8aa7e3ea9cecef3029a23815ad940cc39adb7747d2f",
        ],
        [
          120,
          "0577ad6090b2a39ffa1c4a25436f9e958890c55a5b23cf8cee8195a5984316d81d6cf0b5916c0ad8b1f512fb39826c6d",
        ],
        [
          127,
          "d5fcfe2fcf6b3ef375ede37c8123d9b78065fecc1d55197e2f7721e6e9a93d0ba4d7fd15f9b96dea2744df24141ba2ef",
        ],
        [
          128,
          "ca2385773319124534111a36d0581fc3f00815e907034b90cff9c3a861e126a741d5dfcff65a417b6d7296863ac0ec17",
        ],
        [
          129,
          "ef49ae5b9ad51433d00323528d81ea8d2e4d2b507dbd9f1cb84f952b66249a788b1c89fcdb77a0db9f1feb901d47fc73",
        ],
        [
          20000,
          "caadb600645ada82d1d9da7773f29bcf6dbd13da5731c5451b1e4eeb37a52e5438a5ffd9f31786cb5710ab30fa0f3256",
        ],
      ];

      for (const [size, digest] of expected) {
        assert.equal(hash("sha384", buildData(size)), digest);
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
