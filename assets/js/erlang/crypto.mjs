"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Crypto = {
  // Returns the state of the given kind, "hash" or "cipher", that the term refers to, or null if it
  // doesn't refer to one. The registry also holds the objects of Hologram.JS, which have no kind.
  // Start _get_state/2
  "_get_state/2": (term, kind) => {
    if (!Type.isReference(term)) {
      return null;
    }

    const object = ERTS.nativeObjectRegistry.get(term);

    return object?.[Symbol.for("hologram.crypto_state")] === kind
      ? object
      : null;
  },
  // End _get_state/2
  // Deps: []

  // Returns the digest of the data the hash state has taken in, as a binary. The state stays as it is.
  // Start _hash_final/1
  "_hash_final/1": (state) => {
    const {blockSize, buffer, byteCount, digestSize} = state;

    // The pending bytes, a 0x80 byte, zeros, and the bit count, which takes an eighth of a block. Only
    // its last 8 bytes can be other than zero.
    const paddedSize = buffer.length + 1 + blockSize / 8;

    const padded = new Uint8Array(
      blockSize * Math.ceil(paddedSize / blockSize),
    );

    padded.set(buffer);
    padded[buffer.length] = 0x80;

    // The setters keep the lowest 32 bits.
    const paddedView = new DataView(padded.buffer);
    paddedView.setUint32(padded.length - 8, Math.floor(byteCount / 2 ** 29));
    paddedView.setUint32(padded.length - 4, byteCount * 8);

    const words = state.words.slice();

    if (blockSize === 64) {
      Erlang_Crypto["_sha256_hash_blocks/2"](words, padded);
    } else {
      Erlang_Crypto["_sha512_hash_blocks/2"](words, padded);
    }

    const digest = new Uint8Array(digestSize);
    const digestView = new DataView(digest.buffer);

    for (let offset = 0; offset < digestSize; offset += 4) {
      digestView.setInt32(offset, words[offset / 4]);
    }

    return Bitstring.fromBytes(digest);
  },
  // End _hash_final/1
  // Deps: [:crypto._sha256_hash_blocks/2, :crypto._sha512_hash_blocks/2]

  // Returns the state of a hash that has taken in no data yet. The call is the NIF call to raise
  // the errors for, as {functionName, args, line}, with the line of hash.c that checks the type.
  // Start _hash_init/2
  "_hash_init/2": (type, call) => {
    const {args, functionName, line} = call;
    const hashType = Type.isAtom(type) ? Type.atomToString(type) : null;

    let digestSize, words;

    switch (hashType) {
      case "sha224":
        digestSize = 28;
        words = [
          0xc1059ed8, 0x367cd507, 0x3070dd17, 0xf70e5939, 0xffc00b31,
          0x68581511, 0x64f98fa7, 0xbefa4fa4,
        ];
        break;

      case "sha256":
        digestSize = 32;
        words = [
          0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f,
          0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
        ];
        break;

      // The words of SHA-384 and SHA-512 are pairs, the high word first.
      case "sha384":
        digestSize = 48;
        words = [
          0xcbbb9d5d, 0xc1059ed8, 0x629a292a, 0x367cd507, 0x9159015a,
          0x3070dd17, 0x152fecd8, 0xf70e5939, 0x67332667, 0xffc00b31,
          0x8eb44a87, 0x68581511, 0xdb0c2e0d, 0x64f98fa7, 0x47b5481d,
          0xbefa4fa4,
        ];
        break;

      case "sha512":
        digestSize = 64;
        words = [
          0x6a09e667, 0xf3bcc908, 0xbb67ae85, 0x84caa73b, 0x3c6ef372,
          0xfe94f82b, 0xa54ff53a, 0x5f1d36f1, 0x510e527f, 0xade682d1,
          0x9b05688c, 0x2b3e6c1f, 0x1f83d9ab, 0xfb41bd6b, 0x5be0cd19,
          0x137e2179,
        ];
        break;

      // The types the BEAM has and the client doesn't.
      case "blake2b":
      case "blake2s":
      case "md4":
      case "md5":
      case "ripemd160":
      case "sha":
      case "sha3_224":
      case "sha3_256":
      case "sha3_384":
      case "sha3_512":
      case "sha512_224":
      case "sha512_256":
      case "shake128":
      case "shake256":
      case "sm3":
        Interpreter.raiseNotYetPortedError(
          "crypto",
          functionName,
          args.length,
          `:${hashType}`,
        );
        break;

      default:
        Erlang_Crypto["_raise_error/3"](functionName, args, {
          id: "badarg",
          file: "hash.c",
          line,
          arg: 0,
          message: "Bad digest type",
        });
    }

    return {
      [Symbol.for("hologram.crypto_state")]: "hash",
      blockSize: 8 * words.length,
      digestSize,
      words: Int32Array.from(words),
      buffer: new Uint8Array(0),
      byteCount: 0,
    };
  },
  // End _hash_init/2
  // Deps: [:crypto._raise_error/3]

  // Returns the hash state after taking in the bytes, a Uint8Array. The given state stays as it is,
  // since the BEAM's hash_update/2 copies its context. The buffer of a state holds the bytes that
  // don't fill a block yet.
  // Start _hash_update/2
  "_hash_update/2": (state, bytes) => {
    const {blockSize, buffer} = state;

    const pending = new Uint8Array(buffer.length + bytes.length);
    pending.set(buffer);
    pending.set(bytes, buffer.length);

    const hashedCount = pending.length - (pending.length % blockSize);
    const blocks = pending.subarray(0, hashedCount);

    const words = state.words.slice();

    if (blockSize === 64) {
      Erlang_Crypto["_sha256_hash_blocks/2"](words, blocks);
    } else {
      Erlang_Crypto["_sha512_hash_blocks/2"](words, blocks);
    }

    return {
      ...state,
      words,
      buffer: pending.slice(hashedCount),
      byteCount: state.byteCount + bytes.length,
    };
  },
  // End _hash_update/2
  // Deps: [:crypto._sha256_hash_blocks/2, :crypto._sha512_hash_blocks/2]

  // Raises the error of a :crypto NIF, which the compiled code of :crypto turns into the final one.
  // The error is {id, file, line, arg, message}: the position in OTP's C code, the 0-based number of
  // the wrong argument (-1 for none) and the message. The lines are those of OTP 29.2.
  // Start _raise_error/3
  "_raise_error/3": (functionName, args, error) => {
    const info = Type.map([
      [Type.atom("c_file_line_num"), Type.integer(error.line)],
      [Type.atom("c_file_name"), Type.charlist(error.file)],
      [Type.atom("c_function_arg_num"), Type.integer(error.arg)],
    ]);

    Interpreter.raiseBifError(
      [error.id, info, Type.charlist(error.message)],
      "crypto",
      functionName,
      args,
      null,
    );
  },
  // End _raise_error/3
  // Deps: []

  // Returns the 80 round constants of SHA-512 as pairs of 32-bit words, the high word first. The
  // high words of the first 64 are the round constants of SHA-256.
  // Start _sha2_constants/0
  "_sha2_constants/0": () => {
    // prettier-ignore
    return [
      0x428a2f98, 0xd728ae22, 0x71374491, 0x23ef65cd,
      0xb5c0fbcf, 0xec4d3b2f, 0xe9b5dba5, 0x8189dbbc,
      0x3956c25b, 0xf348b538, 0x59f111f1, 0xb605d019,
      0x923f82a4, 0xaf194f9b, 0xab1c5ed5, 0xda6d8118,
      0xd807aa98, 0xa3030242, 0x12835b01, 0x45706fbe,
      0x243185be, 0x4ee4b28c, 0x550c7dc3, 0xd5ffb4e2,
      0x72be5d74, 0xf27b896f, 0x80deb1fe, 0x3b1696b1,
      0x9bdc06a7, 0x25c71235, 0xc19bf174, 0xcf692694,
      0xe49b69c1, 0x9ef14ad2, 0xefbe4786, 0x384f25e3,
      0x0fc19dc6, 0x8b8cd5b5, 0x240ca1cc, 0x77ac9c65,
      0x2de92c6f, 0x592b0275, 0x4a7484aa, 0x6ea6e483,
      0x5cb0a9dc, 0xbd41fbd4, 0x76f988da, 0x831153b5,
      0x983e5152, 0xee66dfab, 0xa831c66d, 0x2db43210,
      0xb00327c8, 0x98fb213f, 0xbf597fc7, 0xbeef0ee4,
      0xc6e00bf3, 0x3da88fc2, 0xd5a79147, 0x930aa725,
      0x06ca6351, 0xe003826f, 0x14292967, 0x0a0e6e70,
      0x27b70a85, 0x46d22ffc, 0x2e1b2138, 0x5c26c926,
      0x4d2c6dfc, 0x5ac42aed, 0x53380d13, 0x9d95b3df,
      0x650a7354, 0x8baf63de, 0x766a0abb, 0x3c77b2a8,
      0x81c2c92e, 0x47edaee6, 0x92722c85, 0x1482353b,
      0xa2bfe8a1, 0x4cf10364, 0xa81a664b, 0xbc423001,
      0xc24b8b70, 0xd0f89791, 0xc76c51a3, 0x0654be30,
      0xd192e819, 0xd6ef5218, 0xd6990624, 0x5565a910,
      0xf40e3585, 0x5771202a, 0x106aa070, 0x32bbd1b8,
      0x19a4c116, 0xb8d2d0c8, 0x1e376c08, 0x5141ab53,
      0x2748774c, 0xdf8eeb99, 0x34b0bcb5, 0xe19b48a8,
      0x391c0cb3, 0xc5c95a63, 0x4ed8aa4a, 0xe3418acb,
      0x5b9cca4f, 0x7763e373, 0x682e6ff3, 0xd6b2b8a3,
      0x748f82ee, 0x5defb2fc, 0x78a5636f, 0x43172f60,
      0x84c87814, 0xa1f0ab72, 0x8cc70208, 0x1a6439ec,
      0x90befffa, 0x23631e28, 0xa4506ceb, 0xde82bde9,
      0xbef9a3f7, 0xb2c67915, 0xc67178f2, 0xe372532b,
      0xca273ece, 0xea26619c, 0xd186b8c7, 0x21c0c207,
      0xeada7dd6, 0xcde0eb1e, 0xf57d4f7f, 0xee6ed178,
      0x06f067aa, 0x72176fba, 0x0a637dc5, 0xa2c898a6,
      0x113f9804, 0xbef90dae, 0x1b710b35, 0x131c471b,
      0x28db77f5, 0x23047d84, 0x32caab7b, 0x40c72493,
      0x3c9ebe0a, 0x15c9bebc, 0x431d67c4, 0x9c100d4c,
      0x4cc5d4be, 0xcb3e42b6, 0x597f299c, 0xfc657e2a,
      0x5fcb6fab, 0x3ad6faec, 0x6c44198c, 0x4a475817,
    ];
  },
  // End _sha2_constants/0
  // Deps: []

  // Runs the block transform of SHA-256 over the blocks, a Uint8Array whose length is a multiple of
  // 64, and updates the hash words, an Int32Array of 8, in place. The tables are built on each call,
  // so pass all blocks at once.
  // Start _sha256_hash_blocks/2
  "_sha256_hash_blocks/2": (words, blocks) => {
    const constants = Erlang_Crypto["_sha2_constants/0"]();
    const schedule = new Int32Array(64);

    const blocksView = new DataView(
      blocks.buffer,
      blocks.byteOffset,
      blocks.byteLength,
    );

    const rotate = (word, bits) => (word >>> bits) | (word << (32 - bits));

    for (let offset = 0; offset < blocks.length; offset += 64) {
      for (let i = 0; i < 16; i++) {
        schedule[i] = blocksView.getInt32(offset + 4 * i);
      }

      for (let i = 16; i < 64; i++) {
        const word15 = schedule[i - 15];
        const word2 = schedule[i - 2];

        const sigma0 = rotate(word15, 7) ^ rotate(word15, 18) ^ (word15 >>> 3);
        const sigma1 = rotate(word2, 17) ^ rotate(word2, 19) ^ (word2 >>> 10);

        schedule[i] = schedule[i - 16] + sigma0 + schedule[i - 7] + sigma1;
      }

      let [a, b, c, d, e, f, g, h] = words;

      for (let i = 0; i < 64; i++) {
        const sum1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25);
        const choice = g ^ (e & (f ^ g));
        const temp1 = (h + sum1 + choice + constants[2 * i] + schedule[i]) | 0;

        const sum0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22);
        const majority = (a & b) | (c & (a | b));

        h = g;
        g = f;
        f = e;
        e = (d + temp1) | 0;
        d = c;
        c = b;
        b = a;
        a = (temp1 + sum0 + majority) | 0;
      }

      words[0] += a;
      words[1] += b;
      words[2] += c;
      words[3] += d;
      words[4] += e;
      words[5] += f;
      words[6] += g;
      words[7] += h;
    }
  },
  // End _sha256_hash_blocks/2
  // Deps: [:crypto._sha2_constants/0]

  // Runs the block transform of SHA-512 over the blocks, a Uint8Array whose length is a multiple of
  // 128, and updates the hash words, an Int32Array of 16, in place. A 64-bit word is a pair of 32-bit
  // ones, the high word first, since BigInt is much slower. The tables are built on each call, so pass
  // all blocks at once.
  // Start _sha512_hash_blocks/2
  "_sha512_hash_blocks/2": (words, blocks) => {
    const constants = Erlang_Crypto["_sha2_constants/0"]();
    const schedule = new Int32Array(160);

    const blocksView = new DataView(
      blocks.buffer,
      blocks.byteOffset,
      blocks.byteLength,
    );

    // Shifts the word right and fills it from the left with the lowest bits of the other word. With
    // (high, low) it gives the high word of a rotation by the bits, and with (low, high) the low word.
    // The other way round it's a rotation by 32 bits more.
    const shift = (word, otherWord, bits) =>
      (word >>> bits) | (otherWord << (32 - bits));

    // What a sum of unsigned low words carries over to the high word.
    const carry = (lowSum) => Math.floor(lowSum / 2 ** 32);

    for (let offset = 0; offset < blocks.length; offset += 128) {
      for (let i = 0; i < 32; i++) {
        schedule[i] = blocksView.getInt32(offset + 4 * i);
      }

      for (let i = 32; i < 160; i += 2) {
        const high15 = schedule[i - 30];
        const low15 = schedule[i - 29];
        const high2 = schedule[i - 4];
        const low2 = schedule[i - 3];

        const sigma0High =
          shift(high15, low15, 1) ^ shift(high15, low15, 8) ^ (high15 >>> 7);

        const sigma0Low =
          shift(low15, high15, 1) ^
          shift(low15, high15, 8) ^
          shift(low15, high15, 7);

        const sigma1High =
          shift(high2, low2, 19) ^ shift(low2, high2, 29) ^ (high2 >>> 6);

        const sigma1Low =
          shift(low2, high2, 19) ^
          shift(high2, low2, 29) ^
          shift(low2, high2, 6);

        const lowSum =
          (schedule[i - 31] >>> 0) +
          (sigma0Low >>> 0) +
          (schedule[i - 13] >>> 0) +
          (sigma1Low >>> 0);

        schedule[i] =
          schedule[i - 32] +
          sigma0High +
          schedule[i - 14] +
          sigma1High +
          carry(lowSum);

        schedule[i + 1] = lowSum;
      }

      let [
        aHigh,
        aLow,
        bHigh,
        bLow,
        cHigh,
        cLow,
        dHigh,
        dLow,
        eHigh,
        eLow,
        fHigh,
        fLow,
        gHigh,
        gLow,
        hHigh,
        hLow,
      ] = words;

      for (let i = 0; i < 160; i += 2) {
        const sum1High =
          shift(eHigh, eLow, 14) ^
          shift(eHigh, eLow, 18) ^
          shift(eLow, eHigh, 9);

        const sum1Low =
          shift(eLow, eHigh, 14) ^
          shift(eLow, eHigh, 18) ^
          shift(eHigh, eLow, 9);

        const choiceHigh = gHigh ^ (eHigh & (fHigh ^ gHigh));
        const choiceLow = gLow ^ (eLow & (fLow ^ gLow));

        const temp1LowSum =
          (hLow >>> 0) +
          (sum1Low >>> 0) +
          (choiceLow >>> 0) +
          constants[i + 1] +
          (schedule[i + 1] >>> 0);

        const temp1Low = temp1LowSum | 0;

        const temp1High =
          (hHigh +
            sum1High +
            choiceHigh +
            constants[i] +
            schedule[i] +
            carry(temp1LowSum)) |
          0;

        const sum0High =
          shift(aHigh, aLow, 28) ^
          shift(aLow, aHigh, 2) ^
          shift(aLow, aHigh, 7);

        const sum0Low =
          shift(aLow, aHigh, 28) ^
          shift(aHigh, aLow, 2) ^
          shift(aHigh, aLow, 7);

        const majorityHigh = (aHigh & bHigh) | (cHigh & (aHigh | bHigh));
        const majorityLow = (aLow & bLow) | (cLow & (aLow | bLow));

        const eLowSum = (dLow >>> 0) + (temp1Low >>> 0);

        const aLowSum =
          (temp1Low >>> 0) + (sum0Low >>> 0) + (majorityLow >>> 0);

        hHigh = gHigh;
        hLow = gLow;
        gHigh = fHigh;
        gLow = fLow;
        fHigh = eHigh;
        fLow = eLow;
        eHigh = (dHigh + temp1High + carry(eLowSum)) | 0;
        eLow = eLowSum | 0;
        dHigh = cHigh;
        dLow = cLow;
        cHigh = bHigh;
        cLow = bLow;
        bHigh = aHigh;
        bLow = aLow;
        aHigh = (temp1High + sum0High + majorityHigh + carry(aLowSum)) | 0;
        aLow = aLowSum | 0;
      }

      // prettier-ignore
      const results = [
        aHigh, aLow, bHigh, bLow, cHigh, cLow, dHigh, dLow,
        eHigh, eLow, fHigh, fLow, gHigh, gLow, hHigh, hLow,
      ];

      for (let i = 0; i < 16; i += 2) {
        const lowSum = (words[i + 1] >>> 0) + (results[i + 1] >>> 0);

        words[i] += results[i] + carry(lowSum);
        words[i + 1] = lowSum;
      }
    }
  },
  // End _sha512_hash_blocks/2
  // Deps: [:crypto._sha2_constants/0]

  // The NIF behind :crypto.hash_final/1, which is compiled.
  // Start hash_final_nif/1
  "hash_final_nif/1": (ref) => {
    const state = Erlang_Crypto["_get_state/2"](ref, "hash");

    if (state === null) {
      Erlang_Crypto["_raise_error/3"]("hash_final_nif", [ref], {
        id: "badarg",
        file: "hash.c",
        line: 261,
        arg: 0,
        message: "Bad state",
      });
    }

    return Erlang_Crypto["_hash_final/1"](state);
  },
  // End hash_final_nif/1
  // Deps: [:crypto._get_state/2, :crypto._hash_final/1, :crypto._raise_error/3]

  // The NIF behind :crypto.hash_init/1, which is compiled.
  // Start hash_init_nif/1
  "hash_init_nif/1": (type) => {
    const state = Erlang_Crypto["_hash_init/2"](type, {
      functionName: "hash_init_nif",
      args: [type],
      line: 183,
    });

    return ERTS.registerNativeObject(state);
  },
  // End hash_init_nif/1
  // Deps: [:crypto._hash_init/2]

  // The NIF behind :crypto.hash/2, which is compiled and always gives it a binary.
  // Start hash_nif/2
  "hash_nif/2": (type, data) => {
    const state = Erlang_Crypto["_hash_init/2"](type, {
      functionName: "hash_nif",
      args: [type, data],
      line: 119,
    });

    return Erlang_Crypto["_hash_final/1"](
      Erlang_Crypto["_hash_update/2"](state, Bitstring.toBytes(data)),
    );
  },
  // End hash_nif/2
  // Deps: [:crypto._hash_final/1, :crypto._hash_init/2, :crypto._hash_update/2]

  // The NIF behind :crypto.hash_update/2, which is compiled and always gives it a binary.
  // Start hash_update_nif/2
  "hash_update_nif/2": (ref, data) => {
    const state = Erlang_Crypto["_get_state/2"](ref, "hash");

    if (state === null) {
      Erlang_Crypto["_raise_error/3"]("hash_update_nif", [ref, data], {
        id: "badarg",
        file: "hash.c",
        line: 227,
        arg: 0,
        message: "Bad state",
      });
    }

    return ERTS.registerNativeObject(
      Erlang_Crypto["_hash_update/2"](state, Bitstring.toBytes(data)),
    );
  },
  // End hash_update_nif/2
  // Deps: [:crypto._get_state/2, :crypto._hash_update/2, :crypto._raise_error/3]

  // The NIF behind :crypto.strong_rand_bytes/1, which is compiled. The BEAM raises with no error_info.
  // Start strong_rand_bytes_nif/1
  "strong_rand_bytes_nif/1": (size) => {
    // The BEAM reads the size as a C int, so 2,147,483,647 is the largest one.
    if (
      !Type.isInteger(size) ||
      Type.integerToBigInt(size) < 0n ||
      Type.integerToBigInt(size) > 2_147_483_647n
    ) {
      Interpreter.raiseBifError(
        "badarg",
        "crypto",
        "strong_rand_bytes_nif",
        [size],
        null,
      );
    }

    // The BEAM returns false when it can't make the binary, and :crypto.strong_rand_bytes/1 turns that
    // into a low_entropy error. A native error would get past the rescue of the code that called it.
    // Any error counts, since Firefox throws the plain string "out of memory".
    let bytes;

    try {
      bytes = new Uint8Array(Type.integerToNumber(size));
    } catch {
      return Type.boolean(false);
    }

    // One getRandomValues() call fills at most 65,536 bytes and throws for more.
    const maxPartSize = 65_536;

    for (let offset = 0; offset < bytes.length; offset += maxPartSize) {
      crypto.getRandomValues(bytes.subarray(offset, offset + maxPartSize));
    }

    return Bitstring.fromBytes(bytes);
  },
  // End strong_rand_bytes_nif/1
  // Deps: []
};

export default Erlang_Crypto;
