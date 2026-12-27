"use strict";

import {
  assert,
  assertBoxedError,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Crypto from "../../../assets/js/erlang/crypto.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/crypto_test.exs
// Always update both together.

// The bytes 0 to 250, over and over.
const buildData = (size) =>
  Bitstring.fromBytes(Uint8Array.from({length: size}, (_item, i) => i % 251));

const toHex = (binary) =>
  Buffer.from(Bitstring.toBytes(binary)).toString("hex");

// One byte more than the BEAM takes in one call. Reading the bytes would take seconds, but allocating
// them doesn't.
const buildTooLongData = () => Bitstring.fromBytes(new Uint8Array(2 ** 31));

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

  // Compared by identity, since a failed deep comparison would print the args, which can take 2 GB.
  const frameArgs = Type.listToArray(frame.arityOrArgs);

  assert.isTrue(
    frameArgs.length === args.length &&
      frameArgs.every((arg, i) => arg === args[i]),
    "expected the args of the NIF in its frame",
  );

  assert.isNull(frame.errorInfo);
};

// Asserts that a NIF raises the error, given as in _raise_error/3. The report of the error is put off,
// as by the try in crypto.erl that catches it, since the report prints the args, which can take 2 GB.
const assertNifRaises = (functionName, args, expected) => {
  HologramBoxedError.deferring = true;

  try {
    Erlang_Crypto[`${functionName}/${args.length}`](...args);
  } catch (error) {
    assertNifError(error, functionName, args, expected);
    return;
  } finally {
    HologramBoxedError.deferring = false;
  }

  assert.fail("expected an error");
};

// Asserts that a NIF of hash.c raises the error about its first argument.
const assertHashNifRaises = (functionName, args, line, message) =>
  assertNifRaises(functionName, args, {
    id: "badarg",
    file: "hash.c",
    line,
    arg: 0,
    message,
  });

describe("Erlang_Crypto", () => {
  const hash_final_nif = Erlang_Crypto["hash_final_nif/1"];
  const hash_init_nif = Erlang_Crypto["hash_init_nif/1"];
  const hash_update_nif = Erlang_Crypto["hash_update_nif/2"];
  const ng_crypto_final_nif = Erlang_Crypto["ng_crypto_final_nif/1"];
  const ng_crypto_get_data_nif = Erlang_Crypto["ng_crypto_get_data_nif/1"];
  const ng_crypto_init_nif = Erlang_Crypto["ng_crypto_init_nif/4"];
  const ng_crypto_one_time_nif = Erlang_Crypto["ng_crypto_one_time_nif/5"];
  const ng_crypto_update_nif = Erlang_Crypto["ng_crypto_update_nif/2"];

  const abcDigest =
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";

  const abcdDigest =
    "88d4266fd4e6338d13b845fcf289579d209c897823b9217da3e161936f031589";

  const emptyDigest =
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

  const key128 = "2b7e151628aed2a6abf7158809cf4f3c";

  const ctrIv = "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff";

  const plain =
    "6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51" +
    "30c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710";

  const emptyBinary = Type.bitstring("");

  const buildNonStates = () => [
    Type.atom("abc"),
    Type.bitstring("abc"),
    ERTS.uniqueReference(),
  ];

  const fromHex = (hex) =>
    Bitstring.fromBytes(Uint8Array.from(Buffer.from(hex, "hex")));

  const buildOptions = (options) =>
    Type.list(
      Object.entries(options).map(([name, value]) =>
        Type.tuple([Type.atom(name), Type.atom(value)]),
      ),
    );

  // The state of an AES-128 cipher that encrypts.
  const initCipher = (cipher) =>
    ng_crypto_init_nif(
      Type.atom(cipher),
      fromHex(key128),
      fromHex(ctrIv),
      Type.boolean(true),
    );

  // A private port behind the :crypto functions, so the Elixir side runs it through
  // :crypto.crypto_one_time/4 in ECB mode, which encrypts each block on its own.
  describe("_aes_cipher/1", () => {
    const fromHex = (hex) => Uint8Array.from(Buffer.from(hex, "hex"));

    // The key, a block, and the block encrypted, from FIPS-197, appendices B and C.
    const vectors = [
      [
        "2b7e151628aed2a6abf7158809cf4f3c",
        "3243f6a8885a308d313198a2e0370734",
        "3925841d02dc09fbdc118597196a0b32",
      ],
      [
        "000102030405060708090a0b0c0d0e0f",
        "00112233445566778899aabbccddeeff",
        "69c4e0d86a7b0430d8cdb78070b4c55a",
      ],
      [
        "000102030405060708090a0b0c0d0e0f1011121314151617",
        "00112233445566778899aabbccddeeff",
        "dda97ca4864cdfe06eaf70a0ec0d7191",
      ],
      [
        "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
        "00112233445566778899aabbccddeeff",
        "8ea2b7ca516745bfeafc49904b496089",
      ],
    ];

    const run = (functionName, key, blocks) => {
      const cipher = Erlang_Crypto["_aes_cipher/1"](fromHex(key));
      const input = Buffer.from(blocks.join(""), "hex");
      const output = Buffer.alloc(32);
      const words = new Int32Array(8);

      for (let i = 0; i < 8; i++) {
        words[2 * (i % 4) + (i >> 2)] = input.readInt32LE(4 * i);
      }

      cipher[functionName](words);

      for (let i = 0; i < 8; i++) {
        output.writeInt32LE(words[2 * (i % 4) + (i >> 2)], 4 * i);
      }

      const hex = output.toString("hex");

      return [hex.slice(0, 32), hex.slice(32)];
    };

    it("encrypts the FIPS-197 test vectors", () => {
      for (const [key, plain, encrypted] of vectors) {
        assert.deepStrictEqual(run("encryptBlocks", key, [plain, plain]), [
          encrypted,
          encrypted,
        ]);
      }
    });

    it("decrypts the FIPS-197 test vectors", () => {
      for (const [key, plain, encrypted] of vectors) {
        assert.deepStrictEqual(
          run("decryptBlocks", key, [encrypted, encrypted]),
          [plain, plain],
        );
      }
    });

    it("two different blocks", () => {
      const plain = [
        "00112233445566778899aabbccddeeff",
        "3243f6a8885a308d313198a2e0370734",
      ];

      const expected = [
        [
          vectors[1][0],
          [
            "69c4e0d86a7b0430d8cdb78070b4c55a",
            "89ed5e6a05ca76338135085fe21c40bd",
          ],
        ],
        [
          vectors[2][0],
          [
            "dda97ca4864cdfe06eaf70a0ec0d7191",
            "bc3aaab5d97baa7b325d7b8f69cd7ca8",
          ],
        ],
        [
          vectors[3][0],
          [
            "8ea2b7ca516745bfeafc49904b496089",
            "9a198830ff9a4e39ec1501547d4a6b1b",
          ],
        ],
      ];

      for (const [key, encrypted] of expected) {
        assert.deepStrictEqual(run("encryptBlocks", key, plain), encrypted);
        assert.deepStrictEqual(run("decryptBlocks", key, encrypted), plain);
      }
    });
  });

  describe("cipher_info_nif/1", () => {
    const cipher_info_nif = Erlang_Crypto["cipher_info_nif/1"];

    const buildInfo = (type, mode, keyLength, ivLength, blockSize) =>
      Type.map([
        [Type.atom("type"), type],
        [Type.atom("mode"), Type.atom(mode)],
        [Type.atom("prop_aead"), Type.boolean(false)],
        [Type.atom("key_length"), Type.integer(keyLength)],
        [Type.atom("iv_length"), Type.integer(ivLength)],
        [Type.atom("block_size"), Type.integer(blockSize)],
      ]);

    const assertInfoNifRaises = (type) => {
      assertBoxedError(
        () => cipher_info_nif(type),
        "ArgumentError",
        "argument error",
      );

      try {
        cipher_info_nif(type);
      } catch (error) {
        const [frame] = error.stacktrace;

        assert.strictEqual(frame.module, "crypto");
        assert.strictEqual(frame.function, "cipher_info_nif");
        assert.deepStrictEqual(frame.arityOrArgs, Type.list([type]));
        assert.isNull(frame.errorInfo);
      }
    };

    it("ciphers in CTR mode", () => {
      for (const [name, keyLength] of [
        ["aes_128_ctr", 16],
        ["aes_192_ctr", 24],
        ["aes_256_ctr", 32],
      ]) {
        assert.deepStrictEqual(
          cipher_info_nif(Type.atom(name)),
          buildInfo(Type.atom("undefined"), "ctr_mode", keyLength, 16, 1),
        );
      }
    });

    it("ciphers in ECB mode", () => {
      for (const [name, keyLength, type] of [
        ["aes_128_ecb", 16, 418],
        ["aes_192_ecb", 24, 422],
        ["aes_256_ecb", 32, 426],
      ]) {
        assert.deepStrictEqual(
          cipher_info_nif(Type.atom(name)),
          buildInfo(Type.integer(type), "ecb_mode", keyLength, 0, 16),
        );
      }
    });

    // The compiled :crypto.cipher_info/1 takes the error for an alias and calls the NIF again with a
    // full name, so on the Elixir side the aliases give the info of the ciphers with 16-byte keys.
    it("aliases", () => {
      for (const name of ["aes_ctr", "aes_ecb"]) {
        assertInfoNifRaises(Type.atom(name));
      }
    });

    it("raises ArgumentError if the cipher is unknown or not an atom", () => {
      for (const type of [
        Type.atom("aes_512_ctr"),
        Type.atom("toString"),
        Type.bitstring("aes_128_ctr"),
        Type.integer(128),
      ]) {
        assertInfoNifRaises(type);
      }
    });

    // Client-only: the BEAM has these ciphers.
    it("raises a not yet ported error for a cipher the client doesn't have", () => {
      for (const name of [
        "aes_128_cbc",
        "aes_128_ccm",
        "aes_128_cfb128",
        "aes_128_cfb8",
        "aes_128_gcm",
        "aes_128_ofb",
        "aes_192_cbc",
        "aes_192_ccm",
        "aes_192_cfb128",
        "aes_192_cfb8",
        "aes_192_gcm",
        "aes_192_ofb",
        "aes_256_cbc",
        "aes_256_ccm",
        "aes_256_cfb128",
        "aes_256_cfb8",
        "aes_256_gcm",
        "aes_256_ofb",
        "blowfish_cbc",
        "blowfish_cfb64",
        "blowfish_ecb",
        "blowfish_ofb64",
        "chacha20",
        "chacha20_poly1305",
        "des_cbc",
        "des_cfb",
        "des_ecb",
        "des_ede3_cbc",
        "des_ede3_cfb",
        "rc2_cbc",
        "rc4",
        "sm4_cbc",
        "sm4_ccm",
        "sm4_cfb",
        "sm4_ctr",
        "sm4_ecb",
        "sm4_gcm",
        "sm4_ofb",
      ]) {
        assert.throw(
          () => cipher_info_nif(Type.atom(name)),
          HologramInterpreterError,
          `Function :crypto.cipher_info_nif/1 is not yet ported for :${name}.`,
        );
      }
    });
  });

  describe("hash_final_nif/1", () => {
    it("state that has taken in no data", () => {
      const state = hash_init_nif(Type.atom("sha256"));

      assert.equal(toHex(hash_final_nif(state)), emptyDigest);
    });

    it("leaves the state as it is", () => {
      const state1 = hash_update_nif(
        hash_init_nif(Type.atom("sha256")),
        Type.bitstring("abc"),
      );

      assert.equal(toHex(hash_final_nif(state1)), abcDigest);
      assert.equal(toHex(hash_final_nif(state1)), abcDigest);

      const state2 = hash_update_nif(state1, Type.bitstring("d"));

      assert.equal(toHex(hash_final_nif(state2)), abcdDigest);
    });

    it("raises if the argument is not a state", () => {
      for (const term of buildNonStates()) {
        assertHashNifRaises("hash_final_nif", [term], 261, "Bad state");
      }
    });

    // Client-only: the registry of the states also holds the objects of Hologram.JS.
    it("raises if the argument is a reference to a JavaScript object", () => {
      const ref = ERTS.registerNativeObject({});

      assertHashNifRaises("hash_final_nif", [ref], 261, "Bad state");
    });
  });

  describe("hash_init_nif/1", () => {
    it("returns a different reference on each call", () => {
      const state1 = hash_init_nif(Type.atom("sha256"));
      const state2 = hash_init_nif(Type.atom("sha256"));

      assert.isTrue(Type.isReference(state1));
      assert.isTrue(Type.isReference(state2));
      assert.notDeepEqual(state1, state2);
    });

    it("raises if the type is unknown or not an atom", () => {
      for (const type of [
        Type.atom("sha257"),
        Type.atom("toString"),
        Type.bitstring("sha256"),
        Type.integer(256),
      ]) {
        assertHashNifRaises("hash_init_nif", [type], 183, "Bad digest type");
      }
    });

    // Client-only: the BEAM has the type.
    it("raises a not yet ported error for a type the client doesn't have", () => {
      assert.throw(
        () => hash_init_nif(Type.atom("sha")),
        HologramInterpreterError,
        "Function :crypto.hash_init_nif/1 is not yet ported for :sha.",
      );
    });
  });

  // The compiled :crypto.hash/2 turns the data into a binary before it calls the NIF, so the test with
  // iolists is only on the Elixir side.
  describe("hash_nif/2", () => {
    const hash_nif = Erlang_Crypto["hash_nif/2"];

    const hash = (type, data) => toHex(hash_nif(Type.atom(type), data));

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
        assertHashNifRaises("hash_nif", [type, data], 119, "Bad digest type");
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

  describe("hash_update_nif/2", () => {
    const hashParts = (type, data, partSizes) => {
      const bytes = Bitstring.toBytes(data);

      let state = hash_init_nif(Type.atom(type));
      let offset = 0;

      for (const size of partSizes) {
        const part = Bitstring.fromBytes(bytes.slice(offset, offset + size));
        state = hash_update_nif(state, part);
        offset += size;
      }

      assert.equal(offset, bytes.length);

      return hash_final_nif(state);
    };

    it("parts of uneven size", () => {
      const data = buildData(1_000);

      for (const type of ["sha224", "sha256", "sha384", "sha512"]) {
        assert.deepStrictEqual(
          hashParts(type, data, [0, 1, 62, 1, 65, 127, 0, 128, 300, 316]),
          Erlang_Crypto["hash_nif/2"](Type.atom(type), data),
        );
      }
    });

    // The compiled :crypto.hash/2 gives data of more than 20,000 bytes to the NIF in such parts.
    it("20,001 and 1,000,000 bytes in parts of 20,000 bytes", () => {
      const expected = [
        [
          "sha224",
          20_001,
          "0b9dbce9aef8439166103034741b603450e455df72fe4a6d0da402c0",
        ],
        [
          "sha224",
          1_000_000,
          "644a4c0306841f1c47d7e9d43740667b95f68242f6d7fd22e36624a9",
        ],
        [
          "sha256",
          20_001,
          "3eee5646666c9906dba5acca426f9924e1b999588be04b96cfe4c1012a507508",
        ],
        [
          "sha256",
          1_000_000,
          "2c030d49ec131bfbbb446ad21e7a2f12cdb4f2f4f3fda3ac709dd2e68a4646c7",
        ],
        [
          "sha384",
          20_001,
          "18f0a66e74b0f8bb0a276bbe3fd1d15e473a94aac779e5ed35b4b8ca400950790ca639c75ccc25f3bcade18f36231623",
        ],
        [
          "sha384",
          1_000_000,
          "6617ea3f5ceba4043c9543ff4210a9440a2f1f3a61d2f0d37bcc9beb5f65ba17ac25a71738d8d900899785c4859ad52e",
        ],
        [
          "sha512",
          20_001,
          "a9098036d6306b4f62b4d2d300c059a03c3d00deb45e9b1702b4e9ca4050359512b9d59b08ae61ffdb3e9879a7259fcfd08edffa0da58a8cf1bda4170f4ba3f4",
        ],
        [
          "sha512",
          1_000_000,
          "c64684a6d351bdb7e7e050d30d61ca838044c888d7a488142cc0001e56e86e8faec7ab8588dfa82243fecd146da30cce2625c494b1d0c2633fb044c3a2f9a0af",
        ],
      ];

      for (const [type, size, digest] of expected) {
        const partSizes = Array(Math.floor(size / 20_000)).fill(20_000);

        if (size % 20_000 > 0) {
          partSizes.push(size % 20_000);
        }

        assert.equal(
          toHex(hashParts(type, buildData(size), partSizes)),
          digest,
        );
      }
    });

    it("leaves the given state as it is", () => {
      const state1 = hash_init_nif(Type.atom("sha256"));
      const state2 = hash_update_nif(state1, Type.bitstring("abc"));
      const state3 = hash_update_nif(state2, Type.bitstring("d"));

      // Fills a block, so the hash words change too.
      hash_update_nif(state2, buildData(100));

      assert.equal(toHex(hash_final_nif(state1)), emptyDigest);
      assert.equal(toHex(hash_final_nif(state2)), abcDigest);
      assert.equal(toHex(hash_final_nif(state3)), abcdDigest);
    });

    it("raises if the first argument is not a state", () => {
      const data = Type.bitstring("abc");

      for (const term of buildNonStates()) {
        assertHashNifRaises("hash_update_nif", [term, data], 227, "Bad state");
      }
    });

    it("raises if the first argument is the state of a cipher", () => {
      assertHashNifRaises(
        "hash_update_nif",
        [initCipher("aes_128_ctr"), Type.bitstring("abc")],
        227,
        "Bad state",
      );
    });
  });

  describe("ng_crypto_final_nif/1", () => {
    const unfilledBlockError = {
      id: "error",
      file: "api_ng.c",
      line: 608,
      arg: -1,
      message: "Padding 'none' but unfilled last block",
    };

    const cantFinalizeError = {
      id: "error",
      file: "api_ng.c",
      line: 636,
      arg: -1,
      message: "Can't finalize",
    };

    // Asserts what a final gives: an empty binary, or the error, given as in _raise_error/3.
    const assertFinal = (state, error) => {
      if (error === null) {
        assert.deepStrictEqual(ng_crypto_final_nif(state), emptyBinary);
      } else {
        assertNifRaises("ng_crypto_final_nif", [state], error);
      }
    };

    // Takes in the plain text in two parts, the first one of the given size, with two finals after the
    // first part and one after the second. Asserts the results of the finals, given as the errors or
    // null, and that the outputs of the updates are those of a cipher that was never finished.
    const assertFinals = (
      name,
      options,
      partSize,
      outputSizes,
      expectedFinals,
    ) => {
      const cipher = Type.atom(name);
      const key = fromHex(key128);
      const iv = fromHex(ctrIv);
      const [error1, error2, error3] = expectedFinals;

      const state = ng_crypto_init_nif(cipher, key, iv, buildOptions(options));

      const output1 = toHex(
        ng_crypto_update_nif(state, fromHex(plain.slice(0, 2 * partSize))),
      );

      assertFinal(state, error1);
      assertFinal(state, error2);

      const output2 = toHex(
        ng_crypto_update_nif(state, fromHex(plain.slice(2 * partSize))),
      );

      assertFinal(state, error3);

      assert.deepStrictEqual(
        [output1.length / 2, output2.length / 2],
        outputSizes,
      );

      // Without the padding, since all the data is in whole blocks.
      const expected = ng_crypto_one_time_nif(
        cipher,
        key,
        iv,
        fromHex(plain),
        buildOptions({encrypt: options.encrypt}),
      );

      assert.equal(output1 + output2, toHex(expected));
    };

    const assertRaises = (term) =>
      assertNifRaises("ng_crypto_final_nif", [term], {
        id: "badarg",
        file: "api_ng.c",
        line: 771,
        arg: 0,
        message: "Bad State",
      });

    it("ECB mode keeps a partial block", () => {
      for (const encrypt of ["true", "false", "undefined"]) {
        assertFinals(
          "aes_128_ecb",
          {encrypt},
          20,
          [16, 48],
          [null, null, null],
        );
      }
    });

    it("ECB mode with padding :none and whole blocks", () => {
      for (const encrypt of ["true", "false", "undefined"]) {
        assertFinals(
          "aes_128_ecb",
          {encrypt, padding: "none"},
          16,
          [16, 48],
          [null, null, null],
        );
      }
    });

    it("ECB mode with padding :none raises for a partial block and keeps it", () => {
      for (const [encrypt, error] of [
        ["true", unfilledBlockError],
        ["false", cantFinalizeError],
        ["undefined", unfilledBlockError],
      ]) {
        assertFinals(
          "aes_128_ecb",
          {encrypt, padding: "none"},
          20,
          [16, 48],
          [error, error, null],
        );
      }
    });

    it("CTR mode goes on where it was, with every padding", () => {
      for (const encrypt of ["true", "false", "undefined"]) {
        for (const padding of [
          "none",
          "pkcs_padding",
          "random",
          "undefined",
          "zero",
        ]) {
          assertFinals(
            "aes_128_ctr",
            {encrypt, padding},
            20,
            [20, 44],
            [null, null, null],
          );
        }
      }
    });

    it("state that has taken in no data", () => {
      for (const name of ["aes_128_ctr", "aes_128_ecb"]) {
        assertFinal(initCipher(name), null);
      }
    });

    it("raises if the argument is not a state", () => {
      for (const term of buildNonStates()) {
        assertRaises(term);
      }
    });

    it("raises if the argument is the state of a hash", () => {
      assertRaises(hash_init_nif(Type.atom("sha256")));
    });
  });

  describe("ng_crypto_get_data_nif/1", () => {
    // Asserts the data of the state after each step: init, an update with 20 bytes, two finals, an update
    // with 12 bytes and a final. The finals raise for a partial block with padding :none.
    const assertData = (name, encrypt, padding, expectedPaddingSizes) => {
      const state = ng_crypto_init_nif(
        Type.atom(name),
        fromHex(key128),
        fromHex(ctrIv),
        buildOptions({encrypt, padding}),
      );

      const update = (size) => ng_crypto_update_nif(state, buildData(size));

      const tryFinal = () => {
        try {
          ng_crypto_final_nif(state);
        } catch (error) {
          assert.equal(padding, "none", error);
        }
      };

      const steps = [
        () => {},
        () => update(20),
        tryFinal,
        tryFinal,
        () => update(12),
        tryFinal,
      ];

      const data = steps.map((step) => {
        step();
        return ng_crypto_get_data_nif(state);
      });

      const expected = [0, 20, 20, 20, 32, 32].map((size, i) =>
        Type.map([
          [Type.atom("size"), Type.integer(size)],
          [Type.atom("padding_size"), Type.integer(expectedPaddingSizes[i])],
          [Type.atom("padding_type"), Type.atom(padding)],
          [Type.atom("encrypt"), Type.boolean(encrypt !== "false")],
        ]),
      );

      assert.deepStrictEqual(data, expected);
    };

    const assertRaises = (term) =>
      assertNifRaises("ng_crypto_get_data_nif", [term], {
        id: "badarg",
        file: "api_ng.c",
        line: 882,
        arg: 0,
        message: "Bad State",
      });

    it("ECB mode when encrypting", () => {
      for (const encrypt of ["true", "undefined"]) {
        for (const padding of ["none", "undefined"]) {
          assertData("aes_128_ecb", encrypt, padding, [-1, -1, 12, 12, 12, 0]);
        }
      }
    });

    it("ECB mode when decrypting", () => {
      for (const padding of ["none", "undefined"]) {
        assertData("aes_128_ecb", "false", padding, [-1, -1, -1, -1, -1, -1]);
      }
    });

    it("CTR mode when encrypting", () => {
      for (const encrypt of ["true", "undefined"]) {
        for (const padding of ["none", "random", "undefined", "zero"]) {
          assertData("aes_128_ctr", encrypt, padding, [-1, -1, 0, 0, 0, 0]);
        }

        assertData(
          "aes_128_ctr",
          encrypt,
          "pkcs_padding",
          [-1, -1, 1, 1, 1, 1],
        );
      }
    });

    it("CTR mode when decrypting", () => {
      for (const padding of [
        "none",
        "pkcs_padding",
        "random",
        "undefined",
        "zero",
      ]) {
        assertData("aes_128_ctr", "false", padding, [-1, -1, -1, -1, -1, -1]);
      }
    });

    it("raises if the argument is not a state", () => {
      for (const term of buildNonStates()) {
        assertRaises(term);
      }
    });

    it("raises if the argument is the state of a hash", () => {
      assertRaises(hash_init_nif(Type.atom("sha256")));
    });
  });

  // The checks are those of ng_crypto_one_time_nif/5, whose tests cover them in full. The compiled
  // :crypto.crypto_init/3 and :crypto.crypto_init/4 turn the aliases into full names.
  describe("ng_crypto_init_nif/4", () => {
    // Valid arguments with the given ones in place of some of them.
    const buildArgs = (changes) => {
      const {cipher, key, iv, options} = {
        cipher: Type.atom("aes_128_ctr"),
        key: fromHex(key128),
        iv: fromHex(ctrIv),
        options: Type.boolean(true),
        ...changes,
      };

      return [cipher, key, iv, options];
    };

    const assertRaises = (changes, line, arg, message, id = "badarg") =>
      assertNifRaises("ng_crypto_init_nif", buildArgs(changes), {
        id,
        file: "api_ng.c",
        line,
        arg,
        message,
      });

    const assertNotYetPorted = (changes, unportedCase) => {
      assert.throw(
        () => ng_crypto_init_nif(...buildArgs(changes)),
        HologramInterpreterError,
        `Function :crypto.ng_crypto_init_nif/4 is not yet ported for ${unportedCase}.`,
      );
    };

    it("returns a different reference on each call", () => {
      const state1 = ng_crypto_init_nif(...buildArgs({}));
      const state2 = ng_crypto_init_nif(...buildArgs({}));

      assert.isTrue(Type.isReference(state1));
      assert.isTrue(Type.isReference(state2));
      assert.notDeepEqual(state1, state2);
    });

    it("raises if the cipher is not an atom", () => {
      const wrong = Type.atom("abc");

      for (const cipher of [
        Type.bitstring("aes_128_ctr"),
        ERTS.uniqueReference(),
        hash_init_nif(Type.atom("sha256")),
      ]) {
        assertRaises({cipher}, 707, 0, "Expected cipher name atom");

        assertRaises(
          {cipher, key: wrong, iv: wrong, options: wrong},
          707,
          0,
          "Expected cipher name atom",
        );
      }
    });

    it("raises if the options are wrong", () => {
      assertRaises(
        {options: Type.nil()},
        122,
        3,
        "Options are not a boolean or a proper list",
      );

      assertRaises(
        {options: Type.list([Type.atom("encrypt")])},
        141,
        3,
        "Options must be a property list!",
      );

      const encrypt = Type.tuple([Type.atom("encrypt"), Type.boolean(true)]);
      const padding = Type.tuple([Type.atom("padding"), Type.atom("none")]);

      assertRaises(
        {options: Type.list([encrypt, encrypt])},
        146,
        3,
        "'encrypt' option is present more than once!",
      );

      assertRaises(
        {options: buildOptions({encrypt: "abc"})},
        154,
        3,
        "The 'encrypt' option must be a boolean!",
      );

      assertRaises(
        {options: Type.list([padding, padding])},
        159,
        3,
        "The 'padding' option is present more than once!",
      );

      assertRaises(
        {options: buildOptions({padding: "abc"})},
        170,
        3,
        "Bad 'padding' option value",
      );

      assertRaises(
        {options: buildOptions({abc: "true"})},
        176,
        3,
        "Bad tag in option: abc",
      );
    });

    it("raises if the key is not iodata", () => {
      assertRaises({key: Type.atom("abc")}, 230, 1, "Bad key");
    });

    // The compiled functions leave an alias as it is when the key has a wrong size.
    it("raises if the cipher is unknown", () => {
      const key = Type.bitstring("abc");

      for (const name of ["abc", "aes_ctr"]) {
        assertRaises({cipher: Type.atom(name), key}, 244, 0, "Unknown cipher");
      }
    });

    it("raises if the key has a wrong size", () => {
      assertRaises({key: buildData(24)}, 246, 1, "Bad key size");
    });

    it("raises if the IV is :undefined", () => {
      assertRaises(
        {iv: Type.atom("undefined")},
        295,
        -1,
        "Dynamic IV is not supported since OTP 27.0",
        "notsup",
      );
    });

    it("raises if the IV of a CTR cipher is not iodata", () => {
      assertRaises({iv: Type.atom("abc")}, 303, 2, "Bad iv type");
    });

    it("raises if the IV of a CTR cipher has a wrong size", () => {
      assertRaises({iv: buildData(15)}, 309, 2, "Bad iv size");
    });

    // Client-only: the BEAM changes the direction of the state.
    it("raises a not yet ported error for a state as the first argument", () => {
      assertNotYetPorted(
        {cipher: initCipher("aes_128_ctr")},
        "a state as the first argument",
      );
    });

    // Client-only: the BEAM has the cipher and the padding.
    it("raises a not yet ported error for what the client doesn't have", () => {
      assertNotYetPorted({cipher: Type.atom("aes_128_cbc")}, ":aes_128_cbc");

      assertNotYetPorted(
        {
          cipher: Type.atom("aes_128_ecb"),
          options: buildOptions({padding: "zero"}),
        },
        "padding: :zero in ECB mode",
      );
    });
  });

  // The aliases are only in the compiled :crypto.crypto_one_time/4 and :crypto.crypto_one_time/5, which
  // turn them into full names, so the tests of those are only on the Elixir side.
  describe("ng_crypto_one_time_nif/5", () => {
    // The cipher, the key, and the plain text encrypted, from NIST SP 800-38A, appendix F.1.
    const ecbVectors = [
      [
        "aes_128_ecb",
        key128,
        "3ad77bb40d7a3660a89ecaf32466ef97f5d3d58503b9699de785895a96fdbaaf" +
          "43b1cd7f598ece23881b00e3ed0306887b0c785e27e8ad3f8223207104725dd4",
      ],
      [
        "aes_192_ecb",
        "8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b",
        "bd334f1d6e45f25ff712a214571fa5cc974104846d0ad3ad7734ecb3ecee4eef" +
          "ef7afd2270e2e60adce0ba2face6444e9a4b41ba738d6c72fb16691603c18e0e",
      ],
      [
        "aes_256_ecb",
        "603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4",
        "f3eed1bdb5d2a03c064b5a7e3db181f8591ccb10d410ed26dc5ba74a31362870" +
          "b6ed21b99ca6f4f9f153e7b1beafed1d23304b7a39f9f3ff067d8d8f9e24ecc7",
      ],
    ];

    const encrypted128 = ecbVectors[0][2];

    // The same from appendix F.5, with the first counter block above.
    const ctrVectors = [
      [
        "aes_128_ctr",
        key128,
        "874d6191b620e3261bef6864990db6ce9806f66b7970fdff8617187bb9fffdff" +
          "5ae4df3edbd5d35e5b4f09020db03eab1e031dda2fbe03d1792170a0f3009cee",
      ],
      [
        "aes_192_ctr",
        "8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b",
        "1abc932417521ca24f2b0459fe7e6e0b090339ec0aa6faefd5ccc2c6f4ce8e94" +
          "1e36b26bd1ebc670d1bd1d665620abf74f78a7f6d29809585a97daec58c6b050",
      ],
      [
        "aes_256_ctr",
        "603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4",
        "601ec313775789a5b7a7f504bbf3d228f443e3ca4d62b59aca84e990cacaf5c5" +
          "2b0930daa23de94ce87017ba2d84988ddfc9c58db67aada613c2dd08457941a6",
      ],
    ];

    const ctrEncrypted128 = ctrVectors[0][2];

    const run = (cipher, key, data, options) =>
      toHex(
        ng_crypto_one_time_nif(
          Type.atom(cipher),
          fromHex(key),
          emptyBinary,
          fromHex(data),
          options,
        ),
      );

    // Runs the first bytes of the data through AES-128 in ECB mode.
    const run128 = (data, size, options) =>
      run("aes_128_ecb", key128, data.slice(0, 2 * size), options);

    const runCtr = (cipher, key, iv, data, options) =>
      toHex(
        ng_crypto_one_time_nif(
          Type.atom(cipher),
          fromHex(key),
          fromHex(iv),
          fromHex(data),
          options,
        ),
      );

    // Runs the first bytes of the data through AES-128 in CTR mode.
    const runCtr128 = (data, size, options) =>
      runCtr("aes_128_ctr", key128, ctrIv, data.slice(0, 2 * size), options);

    // Valid arguments with the given ones in place of some of them.
    const buildArgs = (changes) => {
      const {cipher, key, iv, input, options} = {
        cipher: Type.atom("aes_128_ecb"),
        key: fromHex(key128),
        iv: emptyBinary,
        input: fromHex(plain),
        options: Type.boolean(true),
        ...changes,
      };

      return [cipher, key, iv, input, options];
    };

    const assertRaises = (changes, line, arg, message, id = "badarg") => {
      assertNifRaises("ng_crypto_one_time_nif", buildArgs(changes), {
        id,
        file: "api_ng.c",
        line,
        arg,
        message,
      });
    };

    const assertNotYetPorted = (changes, unportedCase) => {
      assert.throw(
        () => ng_crypto_one_time_nif(...buildArgs(changes)),
        HologramInterpreterError,
        `Function :crypto.ng_crypto_one_time_nif/5 is not yet ported for ${unportedCase}.`,
      );
    };

    it("ECB mode with the NIST test vectors", () => {
      for (const [cipher, key, encrypted] of ecbVectors) {
        assert.equal(run(cipher, key, plain, Type.boolean(true)), encrypted);
        assert.equal(run(cipher, key, encrypted, Type.boolean(false)), plain);
      }
    });

    it("ECB mode drops a partial last block", () => {
      for (let size = 0; size <= 33; size++) {
        const hexSize = 32 * Math.floor(size / 16);

        assert.equal(
          run128(plain, size, Type.boolean(true)),
          encrypted128.slice(0, hexSize),
        );

        assert.equal(
          run128(encrypted128, size, Type.boolean(false)),
          plain.slice(0, hexSize),
        );
      }
    });

    it("ECB mode ignores the IV", () => {
      for (const iv of [Type.bitstring("abc"), Type.atom("abc")]) {
        assert.equal(
          toHex(ng_crypto_one_time_nif(...buildArgs({iv}))),
          encrypted128,
        );
      }
    });

    it("CTR mode with the NIST test vectors", () => {
      for (const [cipher, key, encrypted] of ctrVectors) {
        assert.equal(
          runCtr(cipher, key, ctrIv, plain, Type.boolean(true)),
          encrypted,
        );

        assert.equal(
          runCtr(cipher, key, ctrIv, encrypted, Type.boolean(false)),
          plain,
        );
      }
    });

    it("CTR mode with data of any size", () => {
      for (let size = 0; size <= 33; size++) {
        assert.equal(
          runCtr128(plain, size, Type.boolean(true)),
          ctrEncrypted128.slice(0, 2 * size),
        );
      }
    });

    it("CTR mode with a lot of data", () => {
      const encrypted = ng_crypto_one_time_nif(
        ...buildArgs({
          cipher: Type.atom("aes_128_ctr"),
          iv: fromHex(ctrIv),
          input: buildData(100_000),
        }),
      );

      const digest = Erlang_Crypto["hash_nif/2"](
        Type.atom("sha256"),
        encrypted,
      );

      assert.equal(
        toHex(digest),
        "5fe40deb99a7d73c0d003fb3d61958ea60469acaf4256643bc11d4d53e098b3b",
      );
    });

    it("CTR mode carries the counter over and wraps it around", () => {
      for (const [iv, next] of [
        [
          "000000000000000000000000ffffffff",
          "00000000000000000000000100000000",
        ],
        [
          "0000000000000000ffffffffffffffff",
          "00000000000000010000000000000000",
        ],
        [
          "00000000ffffffffffffffffffffffff",
          "00000001000000000000000000000000",
        ],
        [
          "ffffffffffffffffffffffffffffffff",
          "00000000000000000000000000000000",
        ],
      ]) {
        const zeros = "00".repeat(32);

        // Zeros give the encrypted counter blocks.
        assert.equal(
          runCtr("aes_128_ctr", key128, iv, zeros, Type.boolean(true)),
          run128(iv + next, 32, Type.boolean(true)),
        );
      }
    });

    it("CTR mode gives the same output with every padding", () => {
      for (const padding of [
        "none",
        "pkcs_padding",
        "random",
        "undefined",
        "zero",
      ]) {
        for (const size of [0, 16, 20]) {
          assert.equal(
            runCtr128(plain, size, buildOptions({padding})),
            ctrEncrypted128.slice(0, 2 * size),
          );

          assert.equal(
            runCtr128(
              ctrEncrypted128,
              size,
              buildOptions({encrypt: "false", padding}),
            ),
            plain.slice(0, 2 * size),
          );
        }
      }
    });

    it("CTR mode with an IV cut from a larger binary", () => {
      const bytes = Uint8Array.from(Buffer.from(`ab${ctrIv}cd`, "hex"));

      const args = buildArgs({
        cipher: Type.atom("aes_128_ctr"),
        iv: Bitstring.fromBytes(bytes.subarray(1, 17)),
      });

      assert.equal(toHex(ng_crypto_one_time_nif(...args)), ctrEncrypted128);
    });

    it("CTR mode with encrypt :undefined", () => {
      assert.equal(
        runCtr128(plain, 64, Type.atom("undefined")),
        ctrEncrypted128,
      );
    });

    it("iolists", () => {
      const toIolist = (hex) =>
        Type.list([
          Type.integer(parseInt(hex.slice(0, 2), 16)),
          Type.improperList([
            fromHex(hex.slice(2, 10)),
            fromHex(hex.slice(10)),
          ]),
        ]);

      const args = buildArgs({key: toIolist(key128), input: toIolist(plain)});

      assert.equal(toHex(ng_crypto_one_time_nif(...args)), encrypted128);

      const ctrArgs = buildArgs({
        cipher: Type.atom("aes_128_ctr"),
        iv: toIolist(ctrIv),
      });

      assert.equal(toHex(ng_crypto_one_time_nif(...ctrArgs)), ctrEncrypted128);
    });

    it("leaves the key, the IV and the data as they are", () => {
      for (const name of ["aes_128_ecb", "aes_128_ctr"]) {
        const changes = () => ({cipher: Type.atom(name), iv: fromHex(ctrIv)});
        const args = buildArgs(changes());
        ng_crypto_one_time_nif(...args);

        assert.deepStrictEqual(args, buildArgs(changes()));
      }
    });

    it("options as a list", () => {
      for (const options of [
        {},
        {encrypt: "true"},
        {padding: "undefined"},
        {padding: "undefined", encrypt: "true"},
      ]) {
        assert.equal(
          run128(plain, 20, buildOptions(options)),
          encrypted128.slice(0, 32),
        );
      }

      assert.equal(
        run128(encrypted128, 20, buildOptions({encrypt: "false"})),
        plain.slice(0, 32),
      );
    });

    it("padding :none with whole blocks", () => {
      for (const size of [0, 16]) {
        assert.equal(
          run128(plain, size, buildOptions({padding: "none"})),
          encrypted128.slice(0, 2 * size),
        );

        assert.equal(
          run128(
            encrypted128,
            size,
            buildOptions({encrypt: "false", padding: "none"}),
          ),
          plain.slice(0, 2 * size),
        );
      }
    });

    it("raises if a block is partial with padding :none", () => {
      const input = fromHex(plain.slice(0, 40));

      assertRaises(
        {input, options: buildOptions({padding: "none"})},
        608,
        -1,
        "Padding 'none' but unfilled last block",
        "error",
      );

      assertRaises(
        {input, options: buildOptions({encrypt: "false", padding: "none"})},
        636,
        -1,
        "Can't finalize",
        "error",
      );
    });

    // It decrypts, but raises the error of encrypting.
    it("encrypt :undefined", () => {
      for (const options of [
        Type.atom("undefined"),
        buildOptions({encrypt: "undefined"}),
      ]) {
        assert.equal(run128(encrypted128, 20, options), plain.slice(0, 32));
      }

      assertRaises(
        {
          input: fromHex(encrypted128.slice(0, 40)),
          options: buildOptions({encrypt: "undefined", padding: "none"}),
        },
        608,
        -1,
        "Padding 'none' but unfilled last block",
        "error",
      );
    });

    it("raises if the data is not iodata", () => {
      for (const input of [
        Type.atom("abc"),
        Type.bitstring([1, 0, 1]),
        Type.list([Type.integer(256)]),
      ]) {
        assertRaises({input}, 851, 3, "expected binary as data");
      }
    });

    // Client-only: on the BEAM the data would take 2 GB of real memory.
    it("raises if the data is too long", () => {
      const input = buildTooLongData();
      const wrong = Type.atom("abc");

      for (const changes of [
        {},
        {cipher: Type.atom("aes_128_ctr"), iv: fromHex(ctrIv)},
        {cipher: wrong},
        {key: wrong},
        {cipher: Type.atom("aes_128_ctr"), iv: wrong},
        {options: wrong},
      ]) {
        assertRaises({...changes, input}, 854, 3, "too long data");
      }
    });

    it("raises if the options are not a boolean or a proper list", () => {
      const pair = Type.tuple([Type.atom("encrypt"), Type.boolean(true)]);

      for (const options of [
        Type.nil(),
        Type.integer(1),
        Type.improperList([pair, Type.atom("abc")]),
      ]) {
        assertRaises(
          {options},
          122,
          4,
          "Options are not a boolean or a proper list",
        );
      }
    });

    it("raises if an option is wrong", () => {
      const encrypt = Type.atom("encrypt");
      const padding = Type.atom("padding");
      const pair = Type.tuple([encrypt, Type.boolean(true)]);

      for (const [items, line, message] of [
        [[encrypt], 141, "Options must be a property list!"],
        [
          [Type.tuple([encrypt, encrypt, encrypt])],
          141,
          "Options must be a property list!",
        ],
        [[pair, pair], 146, "'encrypt' option is present more than once!"],
        [
          [Type.tuple([encrypt, Type.integer(1)])],
          154,
          "The 'encrypt' option must be a boolean!",
        ],
        [
          [
            Type.tuple([padding, Type.atom("none")]),
            Type.tuple([padding, Type.atom("abc")]),
          ],
          159,
          "The 'padding' option is present more than once!",
        ],
        [
          [Type.tuple([padding, Type.atom("abc")])],
          170,
          "Bad 'padding' option value",
        ],
        [
          [Type.tuple([Type.atom("abc"), Type.integer(1)])],
          176,
          "Bad tag in option: abc",
        ],
        [
          [Type.tuple([Type.bitstring("ab".repeat(50)), Type.integer(1)])],
          176,
          'Bad tag in option: <<"ababababababababababababababababababababa',
        ],
      ]) {
        assertRaises({options: Type.list(items)}, line, 4, message);
      }
    });

    it("raises if the key is not iodata", () => {
      for (const key of [Type.atom("abc"), Type.bitstring([1, 0, 1])]) {
        assertRaises({key}, 230, 1, "Bad key");
      }
    });

    it("raises if the cipher is not an atom", () => {
      assertRaises(
        {cipher: Type.bitstring("aes_128_ecb")},
        237,
        0,
        "Cipher id is not an atom",
      );
    });

    // The compiled functions leave an alias as it is when the key has a wrong size.
    it("raises if the cipher is unknown", () => {
      const key = Type.bitstring("abc");

      for (const name of ["abc", "toString", "aes_ecb", "aes_cbc"]) {
        assertRaises({cipher: Type.atom(name), key}, 244, 0, "Unknown cipher");
      }
    });

    it("raises if the key has a wrong size", () => {
      for (const [cipher, size] of [
        ["aes_128_ecb", 0],
        ["aes_128_ecb", 24],
        ["aes_192_ecb", 16],
        ["aes_256_ecb", 33],
        ["aes_128_ctr", 15],
      ]) {
        assertRaises(
          {cipher: Type.atom(cipher), key: buildData(size)},
          246,
          1,
          "Bad key size",
        );
      }
    });

    it("raises if the IV is :undefined", () => {
      assertRaises(
        {iv: Type.atom("undefined")},
        295,
        -1,
        "Dynamic IV is not supported since OTP 27.0",
        "notsup",
      );
    });

    it("raises if the IV of a CTR cipher is not iodata", () => {
      for (const iv of [
        Type.atom("abc"),
        Type.bitstring([1, 0, 1]),
        Type.list([Type.integer(256)]),
      ]) {
        assertRaises(
          {cipher: Type.atom("aes_128_ctr"), iv},
          303,
          2,
          "Bad iv type",
        );
      }
    });

    it("raises if the IV of a CTR cipher has a wrong size", () => {
      for (const size of [0, 15, 17]) {
        assertRaises(
          {cipher: Type.atom("aes_128_ctr"), iv: buildData(size)},
          309,
          2,
          "Bad iv size",
        );
      }
    });

    it("raises the first error if two arguments are wrong", () => {
      const wrong = Type.atom("abc");
      const undefinedAtom = Type.atom("undefined");

      assertRaises(
        {input: wrong, options: wrong},
        851,
        3,
        "expected binary as data",
      );

      assertRaises(
        {options: wrong, key: wrong},
        122,
        4,
        "Options are not a boolean or a proper list",
      );

      assertRaises({key: wrong, cipher: Type.integer(1)}, 230, 1, "Bad key");
      assertRaises(
        {cipher: wrong, iv: undefinedAtom},
        244,
        0,
        "Unknown cipher",
      );

      assertRaises(
        {key: Type.bitstring("abc"), iv: undefinedAtom},
        246,
        1,
        "Bad key size",
      );

      assertRaises(
        {
          cipher: Type.atom("aes_128_ctr"),
          key: Type.bitstring("abc"),
          iv: wrong,
        },
        246,
        1,
        "Bad key size",
      );

      assertRaises(
        {iv: undefinedAtom, options: buildOptions({padding: "zero"})},
        295,
        -1,
        "Dynamic IV is not supported since OTP 27.0",
        "notsup",
      );

      assertRaises(
        {cipher: Type.atom("aes_128_ctr"), iv: undefinedAtom},
        295,
        -1,
        "Dynamic IV is not supported since OTP 27.0",
        "notsup",
      );
    });

    // Client-only: the BEAM has no JavaScript failures.
    it("passes on a JavaScript failure", () => {
      const failure = new RangeError("Array buffer allocation failed");
      const args = buildArgs({input: Type.list([Type.integer(1)])});
      const stub = sinon.stub(Bitstring, "concat").throws(failure);
      let caught;

      try {
        ng_crypto_one_time_nif(...args);
      } catch (error) {
        caught = error;
      } finally {
        stub.restore();
      }

      assert.strictEqual(caught, failure);
    });

    // Client-only: the BEAM has the ciphers.
    it("raises a not yet ported error for a cipher the client doesn't have", () => {
      for (const name of ["aes_128_cbc", "aes_128_gcm"]) {
        assertNotYetPorted({cipher: Type.atom(name)}, `:${name}`);
      }
    });

    // Client-only: the BEAM has the paddings.
    it("raises a not yet ported error for a padding the client doesn't have", () => {
      for (const padding of ["pkcs_padding", "random", "zero"]) {
        assertNotYetPorted(
          {options: buildOptions({padding})},
          `padding: :${padding} in ECB mode`,
        );
      }
    });
  });

  describe("ng_crypto_update_nif/2", () => {
    // Updates the state with parts of the data of the given sizes, and returns the outputs in hex.
    const updateParts = (state, data, partSizes) => {
      const bytes = Bitstring.toBytes(data);
      const outputs = [];

      let offset = 0;

      for (const size of partSizes) {
        const part = Bitstring.fromBytes(bytes.slice(offset, offset + size));
        outputs.push(toHex(ng_crypto_update_nif(state, part)));
        offset += size;
      }

      assert.equal(offset, bytes.length);

      return outputs;
    };

    const assertRaises = (args, line, arg, message) =>
      assertNifRaises("ng_crypto_update_nif", args, {
        id: "badarg",
        file: "api_ng.c",
        line,
        arg,
        message,
      });

    it("parts of uneven size", () => {
      const data = buildData(1_000);

      for (const mode of ["ctr", "ecb"]) {
        for (const keySize of [16, 24, 32]) {
          for (const encrypts of [true, false]) {
            const cipher = Type.atom(`aes_${8 * keySize}_${mode}`);
            const key = buildData(keySize);
            const iv = fromHex(ctrIv);
            const options = Type.boolean(encrypts);

            const outputs = updateParts(
              ng_crypto_init_nif(cipher, key, iv, options),
              data,
              [0, 1, 14, 1, 16, 17, 0, 31, 32, 33, 64, 100, 300, 391],
            );

            assert.equal(
              outputs.join(""),
              toHex(ng_crypto_one_time_nif(cipher, key, iv, data, options)),
            );
          }
        }
      }
    });

    it("ECB mode gives the output of a block once it's full", () => {
      const outputs = updateParts(
        initCipher("aes_128_ecb"),
        fromHex(plain),
        [10, 5, 1, 20, 28],
      );

      assert.deepStrictEqual(outputs, [
        "",
        "",
        "3ad77bb40d7a3660a89ecaf32466ef97",
        "f5d3d58503b9699de785895a96fdbaaf",
        "43b1cd7f598ece23881b00e3ed0306887b0c785e27e8ad3f8223207104725dd4",
      ]);
    });

    it("CTR mode gives the output of each byte", () => {
      const outputs = updateParts(
        initCipher("aes_128_ctr"),
        fromHex(plain),
        [10, 5, 1, 20, 28],
      );

      assert.deepStrictEqual(outputs, [
        "874d6191b620e3261bef",
        "6864990db6",
        "ce",
        "9806f66b7970fdff8617187bb9fffdff5ae4df3e",
        "dbd5d35e5b4f09020db03eab1e031dda2fbe03d1792170a0f3009cee",
      ]);
    });

    it("no data", () => {
      for (const name of ["aes_128_ctr", "aes_128_ecb"]) {
        const state = initCipher(name);

        assert.equal(toHex(ng_crypto_update_nif(state, emptyBinary)), "");
        assert.equal(toHex(ng_crypto_update_nif(state, Type.list())), "");
      }
    });

    it("two states at once", () => {
      for (const name of ["aes_128_ctr", "aes_128_ecb"]) {
        const data1 = buildData(60);
        const data2 = fromHex(plain.slice(0, 120));
        const state1 = initCipher(name);
        const state2 = initCipher(name);
        const outputs1 = [];
        const outputs2 = [];

        for (let offset = 0; offset < 60; offset += 20) {
          for (const [state, data, outputs] of [
            [state1, data1, outputs1],
            [state2, data2, outputs2],
          ]) {
            const part = Bitstring.toBytes(data).slice(offset, offset + 20);

            outputs.push(
              toHex(ng_crypto_update_nif(state, Bitstring.fromBytes(part))),
            );
          }
        }

        assert.equal(
          outputs1.join(""),
          updateParts(initCipher(name), data1, [60])[0],
        );

        assert.equal(
          outputs2.join(""),
          updateParts(initCipher(name), data2, [60])[0],
        );
      }
    });

    it("iolist", () => {
      const data = Type.list([
        Type.integer(0x6b),
        Type.improperList([
          fromHex(plain.slice(2, 10)),
          fromHex(plain.slice(10, 32)),
        ]),
      ]);

      assert.equal(
        toHex(ng_crypto_update_nif(initCipher("aes_128_ecb"), data)),
        "3ad77bb40d7a3660a89ecaf32466ef97",
      );
    });

    it("leaves the data as it is", () => {
      for (const name of ["aes_128_ctr", "aes_128_ecb"]) {
        const data = fromHex(plain);
        ng_crypto_update_nif(initCipher(name), data);

        assert.deepStrictEqual(data, fromHex(plain));
      }
    });

    it("raises if the data is not iodata", () => {
      for (const data of [
        Type.atom("abc"),
        Type.bitstring([1, 0, 1]),
        Type.list([Type.integer(256)]),
      ]) {
        assertRaises(
          [initCipher("aes_128_ctr"), data],
          745,
          1,
          "expected binary",
        );
      }
    });

    // Client-only: on the BEAM the data would take 2 GB of real memory.
    it("raises if the data is too long", () => {
      const data = buildTooLongData();

      for (const ref of [initCipher("aes_128_ctr"), Type.atom("abc")]) {
        assertRaises([ref, data], 748, 1, "too long data");
      }
    });

    it("raises if the first argument is not a state", () => {
      for (const term of buildNonStates()) {
        assertRaises([term, Type.bitstring("abc")], 729, 0, "Bad State");
      }
    });

    it("raises if the first argument is the state of a hash", () => {
      const state = hash_init_nif(Type.atom("sha256"));

      assertRaises([state, Type.bitstring("abc")], 729, 0, "Bad State");
    });

    it("raises the error about the data if both arguments are wrong", () => {
      const wrong = Type.atom("abc");

      assertRaises([wrong, wrong], 745, 1, "expected binary");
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
