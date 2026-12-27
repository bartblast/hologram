"use strict";

import Bitstring from "../bitstring.mjs";
import Erlang from "./erlang.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Crypto = {
  // Creates the AES block cipher for the key, a Uint8Array of 16, 24 or 32 bytes. Returns an object with
  // these functions, which work in place on two blocks at once:
  // - encryptBlocks(words)
  // - decryptBlocks(words)
  //
  // The words are an Int32Array of 8 that holds the blocks side by side: word i of block b is
  // words[2 * i + b], read as little-endian.
  //
  // It's bitsliced, as aes_ct in BearSSL, and not based on tables, which would be faster. The time of a
  // table lookup depends on what the CPU has in its cache, so lookups by secret data can leak the key.
  // Here the S-box is a circuit of XOR and AND, in the key schedule too, and nothing is looked up by
  // secret data.
  // Start _aes_cipher/1
  "_aes_cipher/1": (key) => {
    const ROUND_CONSTANTS = [1, 2, 4, 8, 16, 32, 64, 128, 27, 54];

    const keyWordCount = key.length / 4;
    const roundCount = keyWordCount + 6;

    const rotate = (word, bits) => (word >>> bits) | (word << (32 - bits));

    // Swaps the bits of the word at index2 under the mask with the bits of the word at index1 that are
    // the given number of places higher.
    const swapBits = (words, index1, index2, places, mask) => {
      const word1 = words[index1];
      const word2 = words[index2];

      words[index1] = (word1 & mask) | ((word2 & mask) << places);
      words[index2] = ((word1 >>> places) & mask) | (word2 & (mask << places));
    };

    // Turns the words of two blocks into bit slices: slice i holds bit i of each of the 32 bytes. Turns
    // slices back into words, too.
    const transpose = (words) => {
      for (const i of [0, 2, 4, 6]) {
        swapBits(words, i, i + 1, 1, 0x55555555);
      }

      for (const i of [0, 1, 4, 5]) {
        swapBits(words, i, i + 2, 2, 0x33333333);
      }

      for (const i of [0, 1, 2, 3]) {
        swapBits(words, i, i + 4, 4, 0x0f0f0f0f);
      }
    };

    // The S-box circuit of Boyar and Peralta, with their names. Their bit 0 is the highest one.
    const substituteBytes = (slices) => {
      const x0 = slices[7];
      const x1 = slices[6];
      const x2 = slices[5];
      const x3 = slices[4];
      const x4 = slices[3];
      const x5 = slices[2];
      const x6 = slices[1];
      const x7 = slices[0];

      // The top linear part.
      const y14 = x3 ^ x5;
      const y13 = x0 ^ x6;
      const y9 = x0 ^ x3;
      const y8 = x0 ^ x5;
      const t0 = x1 ^ x2;
      const y1 = t0 ^ x7;
      const y4 = y1 ^ x3;
      const y12 = y13 ^ y14;
      const y2 = y1 ^ x0;
      const y5 = y1 ^ x6;
      const y3 = y5 ^ y8;
      const t1 = x4 ^ y12;
      const y15 = t1 ^ x5;
      const y20 = t1 ^ x1;
      const y6 = y15 ^ x7;
      const y10 = y15 ^ t0;
      const y11 = y20 ^ y9;
      const y7 = x7 ^ y11;
      const y17 = y10 ^ y11;
      const y19 = y10 ^ y8;
      const y16 = t0 ^ y11;
      const y21 = y13 ^ y16;
      const y18 = x0 ^ y16;

      // The nonlinear part, an inversion in GF(2^8).
      const t2 = y12 & y15;
      const t3 = y3 & y6;
      const t4 = t3 ^ t2;
      const t5 = y4 & x7;
      const t6 = t5 ^ t2;
      const t7 = y13 & y16;
      const t8 = y5 & y1;
      const t9 = t8 ^ t7;
      const t10 = y2 & y7;
      const t11 = t10 ^ t7;
      const t12 = y9 & y11;
      const t13 = y14 & y17;
      const t14 = t13 ^ t12;
      const t15 = y8 & y10;
      const t16 = t15 ^ t12;
      const t17 = t4 ^ t14;
      const t18 = t6 ^ t16;
      const t19 = t9 ^ t14;
      const t20 = t11 ^ t16;
      const t21 = t17 ^ y20;
      const t22 = t18 ^ y19;
      const t23 = t19 ^ y21;
      const t24 = t20 ^ y18;
      const t25 = t21 ^ t22;
      const t26 = t21 & t23;
      const t27 = t24 ^ t26;
      const t28 = t25 & t27;
      const t29 = t28 ^ t22;
      const t30 = t23 ^ t24;
      const t31 = t22 ^ t26;
      const t32 = t31 & t30;
      const t33 = t32 ^ t24;
      const t34 = t23 ^ t33;
      const t35 = t27 ^ t33;
      const t36 = t24 & t35;
      const t37 = t36 ^ t34;
      const t38 = t27 ^ t36;
      const t39 = t29 & t38;
      const t40 = t25 ^ t39;
      const t41 = t40 ^ t37;
      const t42 = t29 ^ t33;
      const t43 = t29 ^ t40;
      const t44 = t33 ^ t37;
      const t45 = t42 ^ t41;
      const z0 = t44 & y15;
      const z1 = t37 & y6;
      const z2 = t33 & x7;
      const z3 = t43 & y16;
      const z4 = t40 & y1;
      const z5 = t29 & y7;
      const z6 = t42 & y11;
      const z7 = t45 & y17;
      const z8 = t41 & y10;
      const z9 = t44 & y12;
      const z10 = t37 & y3;
      const z11 = t33 & y4;
      const z12 = t43 & y13;
      const z13 = t40 & y5;
      const z14 = t29 & y2;
      const z15 = t42 & y9;
      const z16 = t45 & y14;
      const z17 = t41 & y8;

      // The bottom linear part.
      const t46 = z15 ^ z16;
      const t47 = z10 ^ z11;
      const t48 = z5 ^ z13;
      const t49 = z9 ^ z10;
      const t50 = z2 ^ z12;
      const t51 = z2 ^ z5;
      const t52 = z7 ^ z8;
      const t53 = z0 ^ z3;
      const t54 = z6 ^ z7;
      const t55 = z16 ^ z17;
      const t56 = z12 ^ t48;
      const t57 = t50 ^ t53;
      const t58 = z4 ^ t46;
      const t59 = z3 ^ t54;
      const t60 = t46 ^ t57;
      const t61 = z14 ^ t57;
      const t62 = t52 ^ t58;
      const t63 = t49 ^ t58;
      const t64 = z4 ^ t59;
      const t65 = t61 ^ t62;
      const t66 = z1 ^ t63;
      const s0 = t59 ^ t63;
      const s6 = t56 ^ ~t62;
      const s7 = t48 ^ ~t60;
      const t67 = t64 ^ t65;
      const s3 = t53 ^ t66;
      const s4 = t51 ^ t66;
      const s5 = t47 ^ t65;
      const s1 = t64 ^ ~s3;
      const s2 = t55 ^ ~t67;

      slices[7] = s0;
      slices[6] = s1;
      slices[5] = s2;
      slices[4] = s3;
      slices[3] = s4;
      slices[2] = s5;
      slices[1] = s6;
      slices[0] = s7;
    };

    // The inverse of the affine step, which is the last step of the S-box.
    const invertAffineStep = (slices) => {
      const [q0, q1, q2, q3, q4, q5, q6, q7] = slices;

      slices[0] = ~(q2 ^ q5 ^ q7);
      slices[1] = q3 ^ q6 ^ q0;
      slices[2] = ~(q4 ^ q7 ^ q1);
      slices[3] = q5 ^ q0 ^ q2;
      slices[4] = q6 ^ q1 ^ q3;
      slices[5] = q7 ^ q2 ^ q4;
      slices[6] = q0 ^ q3 ^ q5;
      slices[7] = q1 ^ q4 ^ q6;
    };

    // The S-box is an inversion in GF(2^8), which undoes itself, and then the affine step. So the
    // circuit between two inverse affine steps gives the inversion after the first one.
    const invertSubstituteBytes = (slices) => {
      invertAffineStep(slices);
      substituteBytes(slices);
      invertAffineStep(slices);
    };

    // Byte i of a slice holds the bits of row i, two for each column.
    const shiftRows = (slices) => {
      for (let i = 0; i < 8; i++) {
        const slice = slices[i];

        slices[i] =
          (slice & 0x000000ff) |
          ((slice & 0x0000fc00) >>> 2) |
          ((slice & 0x00000300) << 6) |
          ((slice & 0x00f00000) >>> 4) |
          ((slice & 0x000f0000) << 4) |
          ((slice & 0xc0000000) >>> 6) |
          ((slice & 0x3f000000) << 2);
      }
    };

    const invertShiftRows = (slices) => {
      for (let i = 0; i < 8; i++) {
        const slice = slices[i];

        slices[i] =
          (slice & 0x000000ff) |
          ((slice & 0x00003f00) << 2) |
          ((slice & 0x0000c000) >>> 6) |
          ((slice & 0x000f0000) << 4) |
          ((slice & 0x00f00000) >>> 4) |
          ((slice & 0x03000000) << 6) |
          ((slice & 0xfc000000) >>> 2);
      }
    };

    // Each byte becomes 2 * (byte + next1) + next1 + next2 + next3 in GF(2^8), where next1 to next3 are
    // the bytes below it in the column. The doubling moves the slices up by one, and adds the highest
    // one to slices 0, 1, 3 and 4.
    const mixColumns = (slices) => {
      const [q0, q1, q2, q3, q4, q5, q6, q7] = slices;

      const r0 = rotate(q0, 8);
      const r1 = rotate(q1, 8);
      const r2 = rotate(q2, 8);
      const r3 = rotate(q3, 8);
      const r4 = rotate(q4, 8);
      const r5 = rotate(q5, 8);
      const r6 = rotate(q6, 8);
      const r7 = rotate(q7, 8);

      const s0 = q0 ^ r0;
      const s1 = q1 ^ r1;
      const s2 = q2 ^ r2;
      const s3 = q3 ^ r3;
      const s4 = q4 ^ r4;
      const s5 = q5 ^ r5;
      const s6 = q6 ^ r6;
      const s7 = q7 ^ r7;

      slices[0] = s7 ^ r0 ^ rotate(s0, 16);
      slices[1] = s0 ^ s7 ^ r1 ^ rotate(s1, 16);
      slices[2] = s1 ^ r2 ^ rotate(s2, 16);
      slices[3] = s2 ^ s7 ^ r3 ^ rotate(s3, 16);
      slices[4] = s3 ^ s7 ^ r4 ^ rotate(s4, 16);
      slices[5] = s4 ^ r5 ^ rotate(s5, 16);
      slices[6] = s5 ^ r6 ^ rotate(s6, 16);
      slices[7] = s6 ^ r7 ^ rotate(s7, 16);
    };

    // The matrix of the inverse is the one of mixColumns() times a simpler one, which adds
    // 4 * (byte + next2) to each byte.
    const invertMixColumns = (slices) => {
      const [q0, q1, q2, q3, q4, q5, q6, q7] = slices;

      const s0 = q0 ^ rotate(q0, 16);
      const s1 = q1 ^ rotate(q1, 16);
      const s2 = q2 ^ rotate(q2, 16);
      const s3 = q3 ^ rotate(q3, 16);
      const s4 = q4 ^ rotate(q4, 16);
      const s5 = q5 ^ rotate(q5, 16);
      const s6 = q6 ^ rotate(q6, 16);
      const s7 = q7 ^ rotate(q7, 16);

      slices[0] ^= s6;
      slices[1] ^= s6 ^ s7;
      slices[2] ^= s0 ^ s7;
      slices[3] ^= s1 ^ s6;
      slices[4] ^= s2 ^ s6 ^ s7;
      slices[5] ^= s3 ^ s7;
      slices[6] ^= s4;
      slices[7] ^= s5;

      mixColumns(slices);
    };

    // The S-box on the four bytes of a word of the key schedule.
    const substituteWord = (word) => {
      const slices = new Int32Array(8);
      slices[0] = word;

      transpose(slices);
      substituteBytes(slices);
      transpose(slices);

      return slices[0];
    };

    const keyView = new DataView(key.buffer, key.byteOffset, key.byteLength);
    const schedule = new Int32Array(4 * (roundCount + 1));

    for (let i = 0; i < schedule.length; i++) {
      if (i < keyWordCount) {
        schedule[i] = keyView.getInt32(4 * i, true);
        continue;
      }

      let word = schedule[i - 1];

      if (i % keyWordCount === 0) {
        word =
          substituteWord(rotate(word, 8)) ^
          ROUND_CONSTANTS[i / keyWordCount - 1];
      } else if (keyWordCount === 8 && i % 8 === 4) {
        word = substituteWord(word);
      }

      schedule[i] = schedule[i - keyWordCount] ^ word;
    }

    // The round keys as slices, 8 for each, with the same key for both blocks.
    const roundKeys = new Int32Array(2 * schedule.length);

    for (let offset = 0; offset < roundKeys.length; offset += 8) {
      const roundKey = roundKeys.subarray(offset, offset + 8);

      for (let i = 0; i < 8; i++) {
        roundKey[i] = schedule[(offset >> 1) + (i >> 1)];
      }

      transpose(roundKey);
    }

    const addRoundKey = (slices, round) => {
      for (let i = 0; i < 8; i++) {
        slices[i] ^= roundKeys[8 * round + i];
      }
    };

    const encryptBlocks = (words) => {
      transpose(words);
      addRoundKey(words, 0);

      for (let round = 1; round < roundCount; round++) {
        substituteBytes(words);
        shiftRows(words);
        mixColumns(words);
        addRoundKey(words, round);
      }

      substituteBytes(words);
      shiftRows(words);
      addRoundKey(words, roundCount);
      transpose(words);
    };

    const decryptBlocks = (words) => {
      transpose(words);
      addRoundKey(words, roundCount);

      for (let round = roundCount - 1; round > 0; round--) {
        invertShiftRows(words);
        invertSubstituteBytes(words);
        addRoundKey(words, round);
        invertMixColumns(words);
      }

      invertShiftRows(words);
      invertSubstituteBytes(words);
      addRoundKey(words, 0);
      transpose(words);
    };

    return {encryptBlocks, decryptBlocks};
  },
  // End _aes_cipher/1
  // Deps: []

  // Finishes the data the cipher state has taken in, and returns the binary that comes after the output
  // of _cipher_update/2. It's always empty: the paddings that add or remove bytes in ECB mode aren't
  // ported, and in CTR mode there's nothing to pad. It sets the state's paddingSize when encrypting, even
  // if it then raises. The call is the NIF call to raise the errors for, as {functionName, args}.
  // Start _cipher_final/2
  "_cipher_final/2": (state, call) => {
    const {buffer, mode, padding, takesEncryptPath} = state;

    if (takesEncryptPath) {
      // A CTR cipher has blocks of 1 byte, and pkcs_padding stands for a whole block when none is missing.
      // The buffer is empty in CTR mode.
      state.paddingSize =
        mode === "ctr" && padding === "pkcs_padding"
          ? 1
          : (16 - buffer.length) % 16;
    }

    if (padding === "none" && buffer.length > 0) {
      const [line, message] = takesEncryptPath
        ? [608, "Padding 'none' but unfilled last block"]
        : [636, "Can't finalize"];

      Erlang_Crypto["_raise_error/3"](call.functionName, call.args, {
        id: "error",
        file: "api_ng.c",
        line,
        arg: -1,
        message,
      });
    }

    return Type.bitstring("");
  },
  // End _cipher_final/2
  // Deps: [:crypto._raise_error/3]

  // Returns the properties of the cipher as {mode, keyLength, ivLength, blockSize, nid}, or null if the
  // BEAM's NIFs don't know it. They don't know the aliases like :aes_ctr either, which crypto.erl turns
  // into full names. The mode is "ctr" or "ecb". The nid is what OpenSSL's EVP_CIPHER_type() gives, and
  // null when that's NID_undef. The function name and the arity are those of the NIF to raise the not
  // yet ported error for.
  // Start _cipher_info/3
  "_cipher_info/3": (cipher, functionName, arity) => {
    const name = Type.isAtom(cipher) ? Type.atomToString(cipher) : "";
    const match = name.match(/^aes_(128|192|256)_(ctr|ecb)$/);

    if (match) {
      const [, keyBits, mode] = match;
      const keyLength = Number(keyBits) / 8;

      return mode === "ctr"
        ? {mode, keyLength, ivLength: 16, blockSize: 1, nid: null}
        : {
            mode,
            keyLength,
            ivLength: 0,
            blockSize: 16,
            nid: {16: 418, 24: 422, 32: 426}[keyLength],
          };
    }

    // The ciphers the BEAM has and the client doesn't.
    const isNotPorted = [
      /^aes_(128|192|256)_(cbc|ccm|cfb128|cfb8|gcm|ofb)$/,
      /^blowfish_(cbc|cfb64|ecb|ofb64)$/,
      /^chacha20(_poly1305)?$/,
      /^des_(cbc|cfb|ecb|ede3_cbc|ede3_cfb)$/,
      /^(rc2_cbc|rc4)$/,
      /^sm4_(cbc|ccm|cfb|ctr|ecb|gcm|ofb)$/,
    ].some((pattern) => pattern.test(name));

    if (isNotPorted) {
      Interpreter.raiseNotYetPortedError(
        "crypto",
        functionName,
        arity,
        `:${name}`,
      );
    }

    return null;
  },
  // End _cipher_info/3
  // Deps: []

  // Returns the state of a cipher that has taken in no data yet, after the checks of get_init_args() in
  // api_ng.c, in the same order. The options' argument number differs between the NIFs. The call is the
  // NIF call to raise the errors for, as {functionName, args}.
  //
  // The buffer of a state holds the bytes that don't fill a block yet, in ECB mode only. In CTR mode the
  // counter is a DataView of the next counter block, and the keystream holds two encrypted counter blocks,
  // used up to the keystreamOffset. The paddingSize is -1 until _cipher_final/2 sets it.
  // Start _cipher_init/6
  "_cipher_init/6": (cipher, key, iv, options, optionsArg, call) => {
    const {args, functionName} = call;

    const raise = (line, arg, message, id = "badarg") =>
      Erlang_Crypto["_raise_error/3"](functionName, args, {
        id,
        file: "api_ng.c",
        line,
        arg,
        message,
      });

    const atomName = (term) =>
      Type.isAtom(term) ? Type.atomToString(term) : null;

    const encryptValues = ["true", "false", "undefined"];

    let encrypt = null;
    let padding = null;

    if (encryptValues.includes(atomName(options))) {
      encrypt = atomName(options);
    } else if (Type.isProperList(options)) {
      for (const option of Type.listItems(options)) {
        if (!Type.isTupleOfSize(option, 2)) {
          raise(141, optionsArg, "Options must be a property list!");
        }

        const tag = Type.tupleGet(option, 0);
        const value = atomName(Type.tupleGet(option, 1));

        switch (atomName(tag)) {
          case "encrypt":
            if (encrypt !== null) {
              raise(
                146,
                optionsArg,
                "'encrypt' option is present more than once!",
              );
            }

            if (!encryptValues.includes(value)) {
              raise(154, optionsArg, "The 'encrypt' option must be a boolean!");
            }

            encrypt = value;
            break;

          case "padding":
            if (padding !== null) {
              raise(
                159,
                optionsArg,
                "The 'padding' option is present more than once!",
              );
            }

            if (
              !["none", "pkcs_padding", "random", "undefined", "zero"].includes(
                value,
              )
            ) {
              raise(170, optionsArg, "Bad 'padding' option value");
            }

            padding = value;
            break;

          default:
            // The BEAM writes the message to a buffer of 64 bytes, the last one for the null. It prints
            // some tags in another way, like floats, maps and atoms or binaries with special characters.
            raise(
              176,
              optionsArg,
              `Bad tag in option: ${ERTS.erlangTermPrinter.print(tag)}`.slice(
                0,
                63,
              ),
            );
        }
      }
    } else {
      raise(122, optionsArg, "Options are not a boolean or a proper list");
    }

    encrypt ??= "true";
    padding ??= "undefined";

    const keyBytes = Erlang_Crypto["_iodata_to_bytes/1"](key);

    if (keyBytes === null) {
      raise(230, 1, "Bad key");
    }

    if (!Type.isAtom(cipher)) {
      raise(237, 0, "Cipher id is not an atom");
    }

    const info = Erlang_Crypto["_cipher_info/3"](
      cipher,
      functionName,
      args.length,
    );

    if (info === null) {
      raise(244, 0, "Unknown cipher");
    }

    if (keyBytes.length !== info.keyLength) {
      raise(246, 1, "Bad key size");
    }

    if (atomName(iv) === "undefined") {
      raise(295, -1, "Dynamic IV is not supported since OTP 27.0", "notsup");
    }

    let counter = null;

    if (info.mode === "ctr") {
      const ivBytes = Erlang_Crypto["_iodata_to_bytes/1"](iv);

      if (ivBytes === null) {
        raise(303, 2, "Bad iv type");
      }

      if (ivBytes.length !== info.ivLength) {
        raise(309, 2, "Bad iv size");
      }

      // A copy, since the counter changes and the bytes can be the term's own storage.
      counter = new DataView(ivBytes.slice().buffer);
    } else if (padding !== "undefined" && padding !== "none") {
      Interpreter.raiseNotYetPortedError(
        "crypto",
        functionName,
        args.length,
        `padding: :${padding} in ECB mode`,
      );
    }

    return {
      [Symbol.for("hologram.crypto_state")]: "cipher",
      aes: Erlang_Crypto["_aes_cipher/1"](keyBytes),
      mode: info.mode,
      // For :undefined OpenSSL decrypts, but the BEAM ends the data as if it encrypted.
      encrypts: encrypt === "true",
      takesEncryptPath: encrypt !== "false",
      padding,
      paddingSize: -1,
      size: 0,
      buffer: new Uint8Array(0),
      counter,
      keystream: new Uint8Array(32),
      keystreamOffset: 32,
    };
  },
  // End _cipher_init/6
  // Deps: [:crypto._aes_cipher/1, :crypto._cipher_info/3, :crypto._iodata_to_bytes/1, :crypto._raise_error/3]

  // Encrypts or decrypts the bytes, a Uint8Array, and returns the output as a Uint8Array: in CTR mode for
  // each byte, in ECB mode for the blocks they fill. Changes the state, as the BEAM's crypto_update/2
  // does.
  // Start _cipher_update/2
  "_cipher_update/2": (state, bytes) => {
    const {aes, buffer, counter, encrypts, keystream, mode} = state;

    // Two blocks side by side, as _aes_cipher/1 takes them.
    const words = new Int32Array(8);

    state.size += bytes.length;

    // The data is XORed with the encrypted counter blocks, so encrypting and decrypting are the same.
    if (mode === "ctr") {
      const output = new Uint8Array(bytes.length);
      const keystreamView = new DataView(keystream.buffer);

      for (let i = 0; i < bytes.length; i++) {
        if (state.keystreamOffset === 32) {
          for (const block of [0, 1]) {
            for (let j = 0; j < 4; j++) {
              words[2 * j + block] = counter.getInt32(4 * j, true);
            }

            // Counts up as one big-endian number of 128 bits, which wraps around.
            for (let offset = 12; offset >= 0; offset -= 4) {
              const word = (counter.getUint32(offset) + 1) >>> 0;
              counter.setUint32(offset, word);

              if (word !== 0) {
                break;
              }
            }
          }

          aes.encryptBlocks(words);

          for (let j = 0; j < 8; j++) {
            keystreamView.setInt32(4 * j, words[2 * (j % 4) + (j >> 2)], true);
          }

          state.keystreamOffset = 0;
        }

        output[i] = bytes[i] ^ keystream[state.keystreamOffset];
        state.keystreamOffset++;
      }

      return output;
    }

    const pending = new Uint8Array(buffer.length + bytes.length);
    pending.set(buffer);
    pending.set(bytes, buffer.length);

    const outputSize = pending.length - (pending.length % 16);
    const output = new Uint8Array(outputSize);

    const pendingView = new DataView(pending.buffer);
    const outputView = new DataView(output.buffer);

    // A last block without a pair goes with what the words hold from before, and only its own output is
    // read.
    for (let offset = 0; offset < outputSize; offset += 32) {
      const wordCount = Math.min(8, (outputSize - offset) / 4);

      for (let i = 0; i < wordCount; i++) {
        words[2 * (i % 4) + (i >> 2)] = pendingView.getInt32(
          offset + 4 * i,
          true,
        );
      }

      if (encrypts) {
        aes.encryptBlocks(words);
      } else {
        aes.decryptBlocks(words);
      }

      for (let i = 0; i < wordCount; i++) {
        outputView.setInt32(
          offset + 4 * i,
          words[2 * (i % 4) + (i >> 2)],
          true,
        );
      }
    }

    state.buffer = pending.slice(outputSize);

    return output;
  },
  // End _cipher_update/2
  // Deps: []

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

  // Returns the bytes of the iodata as a Uint8Array, or null if the term isn't iodata. They can be the
  // term's own storage, so don't change them.
  // Start _iodata_to_bytes/1
  "_iodata_to_bytes/1": (term) => {
    let binary;

    try {
      binary = Erlang["iolist_to_binary/1"](term);
    } catch (error) {
      if (HologramBoxedError.isError(error)) {
        return null;
      }

      // A JavaScript failure, like one to allocate the bytes, is passed on
      throw error;
    }

    return Bitstring.toBytes(binary);
  },
  // End _iodata_to_bytes/1
  // Deps: [:erlang.iolist_to_binary/1]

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

  // The NIF behind :crypto.cipher_info/1, which is compiled. The BEAM raises with no error_info.
  // Start cipher_info_nif/1
  "cipher_info_nif/1": (type) => {
    const info = Erlang_Crypto["_cipher_info/3"](type, "cipher_info_nif", 1);

    if (info === null) {
      Interpreter.raiseBifError(
        "badarg",
        "crypto",
        "cipher_info_nif",
        [type],
        null,
      );
    }

    const {blockSize, ivLength, keyLength, mode, nid} = info;

    return Type.map([
      [Type.atom("block_size"), Type.integer(blockSize)],
      [Type.atom("iv_length"), Type.integer(ivLength)],
      [Type.atom("key_length"), Type.integer(keyLength)],
      [Type.atom("mode"), Type.atom(`${mode}_mode`)],
      [Type.atom("prop_aead"), Type.boolean(false)],
      [
        Type.atom("type"),
        nid === null ? Type.atom("undefined") : Type.integer(nid),
      ],
    ]);
  },
  // End cipher_info_nif/1
  // Deps: [:crypto._cipher_info/3]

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

  // The NIF behind :crypto.crypto_final/1, which is compiled. The state can still be used after it, as on
  // the BEAM.
  // Start ng_crypto_final_nif/1
  "ng_crypto_final_nif/1": (ref) => {
    const functionName = "ng_crypto_final_nif";
    const args = [ref];
    const state = Erlang_Crypto["_get_state/2"](ref, "cipher");

    if (state === null) {
      Erlang_Crypto["_raise_error/3"](functionName, args, {
        id: "badarg",
        file: "api_ng.c",
        line: 771,
        arg: 0,
        message: "Bad State",
      });
    }

    return Erlang_Crypto["_cipher_final/2"](state, {functionName, args});
  },
  // End ng_crypto_final_nif/1
  // Deps: [:crypto._cipher_final/2, :crypto._get_state/2, :crypto._raise_error/3]

  // The NIF behind :crypto.crypto_get_data/1, which is compiled.
  // Start ng_crypto_get_data_nif/1
  "ng_crypto_get_data_nif/1": (ref) => {
    const state = Erlang_Crypto["_get_state/2"](ref, "cipher");

    if (state === null) {
      Erlang_Crypto["_raise_error/3"]("ng_crypto_get_data_nif", [ref], {
        id: "badarg",
        file: "api_ng.c",
        line: 882,
        arg: 0,
        message: "Bad State",
      });
    }

    return Type.map([
      [Type.atom("size"), Type.integer(state.size)],
      [Type.atom("padding_size"), Type.integer(state.paddingSize)],
      [Type.atom("padding_type"), Type.atom(state.padding)],
      [Type.atom("encrypt"), Type.boolean(state.takesEncryptPath)],
    ]);
  },
  // End ng_crypto_get_data_nif/1
  // Deps: [:crypto._get_state/2, :crypto._raise_error/3]

  // The NIF behind :crypto.crypto_init/3 and :crypto.crypto_init/4, which are compiled. On the BEAM the
  // cipher can also be a state, to change its direction, but no documented function passes one.
  // Start ng_crypto_init_nif/4
  "ng_crypto_init_nif/4": (cipher, key, iv, options) => {
    const functionName = "ng_crypto_init_nif";
    const args = [cipher, key, iv, options];

    if (!Type.isAtom(cipher)) {
      if (Erlang_Crypto["_get_state/2"](cipher, "cipher") !== null) {
        Interpreter.raiseNotYetPortedError(
          "crypto",
          functionName,
          args.length,
          "a state as the first argument",
        );
      }

      Erlang_Crypto["_raise_error/3"](functionName, args, {
        id: "badarg",
        file: "api_ng.c",
        line: 707,
        arg: 0,
        message: "Expected cipher name atom",
      });
    }

    const state = Erlang_Crypto["_cipher_init/6"](cipher, key, iv, options, 3, {
      functionName,
      args,
    });

    return ERTS.registerNativeObject(state);
  },
  // End ng_crypto_init_nif/4
  // Deps: [:crypto._cipher_init/6, :crypto._get_state/2, :crypto._raise_error/3]

  // The NIF behind :crypto.crypto_one_time/4 and :crypto.crypto_one_time/5, which are compiled.
  // Start ng_crypto_one_time_nif/5
  "ng_crypto_one_time_nif/5": (cipher, key, iv, data, options) => {
    const functionName = "ng_crypto_one_time_nif";
    const args = [cipher, key, iv, data, options];
    const dataBytes = Erlang_Crypto["_iodata_to_bytes/1"](data);

    if (dataBytes === null) {
      Erlang_Crypto["_raise_error/3"](functionName, args, {
        id: "badarg",
        file: "api_ng.c",
        line: 851,
        arg: 3,
        message: "expected binary as data",
      });
    }

    if (dataBytes.length > 2_147_483_647) {
      Erlang_Crypto["_raise_error/3"](functionName, args, {
        id: "badarg",
        file: "api_ng.c",
        line: 854,
        arg: 3,
        message: "too long data",
      });
    }

    const call = {functionName, args};

    const state = Erlang_Crypto["_cipher_init/6"](
      cipher,
      key,
      iv,
      options,
      4,
      call,
    );

    const output = Erlang_Crypto["_cipher_update/2"](state, dataBytes);

    // Called for its errors, since what it returns is always empty.
    Erlang_Crypto["_cipher_final/2"](state, call);

    return Bitstring.fromBytes(output);
  },
  // End ng_crypto_one_time_nif/5
  // Deps: [:crypto._cipher_final/2, :crypto._cipher_init/6, :crypto._cipher_update/2, :crypto._iodata_to_bytes/1, :crypto._raise_error/3]

  // The NIF behind :crypto.crypto_update/2, which is compiled. Changes the state in place, as the BEAM
  // does.
  // Start ng_crypto_update_nif/2
  "ng_crypto_update_nif/2": (ref, data) => {
    const raise = (line, arg, message) =>
      Erlang_Crypto["_raise_error/3"]("ng_crypto_update_nif", [ref, data], {
        id: "badarg",
        file: "api_ng.c",
        line,
        arg,
        message,
      });

    const dataBytes = Erlang_Crypto["_iodata_to_bytes/1"](data);

    if (dataBytes === null) {
      raise(745, 1, "expected binary");
    }

    if (dataBytes.length > 2_147_483_647) {
      raise(748, 1, "too long data");
    }

    const state = Erlang_Crypto["_get_state/2"](ref, "cipher");

    if (state === null) {
      raise(729, 0, "Bad State");
    }

    return Bitstring.fromBytes(
      Erlang_Crypto["_cipher_update/2"](state, dataBytes),
    );
  },
  // End ng_crypto_update_nif/2
  // Deps: [:crypto._cipher_update/2, :crypto._get_state/2, :crypto._iodata_to_bytes/1, :crypto._raise_error/3]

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
