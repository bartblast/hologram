"use strict";

import {createHash} from "node:crypto";
import nodeZlib from "node:zlib";

import {
  assert,
  assertBoxedError,
  buildArgumentErrorMsg,
  buildErlangErrorMsg,
  defineRuntimeGlobals,
  raiseWithFrames,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Zlib from "../../../assets/js/erlang/zlib.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/zlib_test.exs
// Always update both together.

describe("Erlang_Zlib", () => {
  const adler32 = Erlang_Zlib["_adler32/2"];
  const deflate = Erlang_Zlib["_deflate/2"];
  const deflateBlocks = Erlang_Zlib["_deflate_blocks/4"];
  const huffmanCodeLengths = Erlang_Zlib["_huffman_code_lengths/2"];
  const inflate = Erlang_Zlib["_inflate/2"];
  const inflateBlocks = Erlang_Zlib["_inflate_blocks/5"];

  const textBytes = (text) => new TextEncoder().encode(text);

  // Bytes that don't compress, the same on each run.
  const randomBytes = (size) => {
    let state = 1;

    return Uint8Array.from({length: size}, () => {
      state = (Math.imul(state, 1103515245) + 12345) >>> 0;
      return state >>> 24;
    });
  };

  // Client-only: a private function of the port.
  describe("_adler32/2", () => {
    it("no bytes", () => {
      assert.equal(adler32(new Uint8Array(), 1), 1);
    });

    it("short text", () => {
      assert.equal(adler32(textBytes("Wikipedia"), 1), 0x11e60398);
    });

    it("start sum", () => {
      const start = adler32(textBytes("Wiki"), 1);

      assert.equal(adler32(textBytes("pedia"), start), 0x11e60398);
    });

    it("the highest bytes, over many chunks", () => {
      const bytes = new Uint8Array(100_000).fill(255);
      const stream = nodeZlib.deflateSync(bytes);

      assert.equal(adler32(bytes, 1), stream.readUInt32BE(stream.length - 4));
    });
  });

  // Client-only: a private function of the port.
  describe("_deflate/2", () => {
    // Words of a small vocabulary, the first ones more often.
    const textLikeBytes = (size) => {
      const random = randomBytes(size * 2);
      const words = [];
      let length = 0;

      for (let i = 0; length < size; i += 2) {
        const word = `word${(random[i] * random[i + 1]) >> 4} `;
        words.push(word);
        length += word.length;
      }

      return textBytes(words.join("")).subarray(0, size);
    };

    // Parts copied from many distances, up to more than a window back, with new bytes between them.
    const copiedBytes = (size) => {
      const random = randomBytes(size * 2);
      const bytes = new Uint8Array(size);
      let offset = 0;

      for (let i = 0; offset < size; i += 4) {
        const distance = ((random[i] << 8) | random[i + 1]) >> (i % 16);
        const length = random[i + 2] >> (i % 5);

        for (let j = 0; j < length && offset < size; j++) {
          bytes[offset] =
            distance > 0 && distance <= offset
              ? bytes[offset - distance]
              : random[i + j];

          offset++;
        }

        if (offset < size) bytes[offset++] = random[i + 3];
      }

      return bytes;
    };

    // Bytes with 64 values, so they compress but have few matches.
    const plainBytes = (size) => randomBytes(size).map((byte) => byte & 63);

    // Plain bytes with the same run of other bytes at two offsets.
    const repeatedRun = (size, offset1, offset2, length) => {
      const bytes = plainBytes(size);

      for (let i = 0; i < length; i++) {
        bytes[offset1 + i] = 100 + i;
        bytes[offset2 + i] = 100 + i;
      }

      return bytes;
    };

    // Plain bytes with rare ones among them, each about 1.65 times more frequent than the one before
    // it, which makes the optimal codes longer than allowed.
    const skewedBytes = () => {
      const frequencies = Array.from({length: 12}, (_item, i) =>
        Math.round(2 * 1.65 ** i),
      );

      const bytes = [
        ...plainBytes(12_000),
        ...frequencies.flatMap((frequency, i) =>
          new Array(frequency).fill(200 + i),
        ),
      ];

      const random = randomBytes(bytes.length * 2);

      for (let i = bytes.length - 1; i > 0; i--) {
        const j = ((random[i * 2] << 8) | random[i * 2 + 1]) % (i + 1);
        [bytes[i], bytes[j]] = [bytes[j], bytes[i]];
      }

      return Uint8Array.from(bytes);
    };

    const concat = (...parts) => new Uint8Array(Buffer.concat(parts));

    // Each input with the length and the SHA-1 of what unmodified zlib 1.2.11 gives for it, at
    // levels 1 to 9. Node's zlib is a modified one and gives other bytes.
    const testCases = [
      {
        name: "no input",
        input: () => new Uint8Array(),
        expected: [
          [8, "1f1bd25b2b81dd5a4446ac2d4b872de1291b0913"],
          [8, "2c236cd7af285c4db93bb6e449bbeed432fb04ce"],
          [8, "2c236cd7af285c4db93bb6e449bbeed432fb04ce"],
          [8, "2c236cd7af285c4db93bb6e449bbeed432fb04ce"],
          [8, "2c236cd7af285c4db93bb6e449bbeed432fb04ce"],
          [8, "e8ec3d88b62ebf526e4e5a4ff6162a3aa48a6b78"],
          [8, "9a39f2dd186749fea11b84e53cfa77194eed88d3"],
          [8, "9a39f2dd186749fea11b84e53cfa77194eed88d3"],
          [8, "9a39f2dd186749fea11b84e53cfa77194eed88d3"],
        ],
      },
      {
        name: "short",
        input: () => textBytes("hello hello hello"),
        expected: [
          [16, "97d6be14aeaf8227c72daa624715ab2a125860ac"],
          [16, "7f56076a1fa5c39dbf1faef070fe9a0df0432f98"],
          [16, "7f56076a1fa5c39dbf1faef070fe9a0df0432f98"],
          [16, "7f56076a1fa5c39dbf1faef070fe9a0df0432f98"],
          [16, "7f56076a1fa5c39dbf1faef070fe9a0df0432f98"],
          [16, "fb8e03ed12c91f6e0fc706bae25766c0d04ff002"],
          [16, "b9e1c59295bfa9fd86b7c87475a0bf9ee7b6990c"],
          [16, "b9e1c59295bfa9fd86b7c87475a0bf9ee7b6990c"],
          [16, "b9e1c59295bfa9fd86b7c87475a0bf9ee7b6990c"],
        ],
      },
      {
        name: "long runs",
        input: () =>
          concat(new Uint8Array(100_000), new Uint8Array(700).fill(1)),
        expected: [
          [464, "79aa872ddb31b1c9fae5f1365f2bc884aefedb36"],
          [464, "b6713ee6e1354bf896a6ca16260be36613db9310"],
          [464, "b6713ee6e1354bf896a6ca16260be36613db9310"],
          [123, "dc099830a28f04e680ea0c4ebb1f5486ddce0eca"],
          [123, "dc099830a28f04e680ea0c4ebb1f5486ddce0eca"],
          [123, "5009509df8e65fd766a09343293374950fb6314d"],
          [123, "535dbaf51cad162ebb2d93943b69616cb509ab45"],
          [123, "535dbaf51cad162ebb2d93943b69616cb509ab45"],
          [123, "535dbaf51cad162ebb2d93943b69616cb509ab45"],
        ],
      },
      {
        name: "bytes that don't compress",
        input: () => randomBytes(100_000),
        expected: [
          [100041, "6275c18fdaba59e2990f21bed7dc486a6dde9df9"],
          [100041, "18709f3b87f81a1acabe8c1d214c66e021449668"],
          [100041, "18709f3b87f81a1acabe8c1d214c66e021449668"],
          [100041, "7235ce186219ecf58965cfbc35f5ed3768ba0d64"],
          [100041, "7235ce186219ecf58965cfbc35f5ed3768ba0d64"],
          [100041, "eb16b1d31700aa89e6f2896f88f3d75ff1d21a2a"],
          [100041, "f05919d3e0753892e91eea7c2da3b56e5cce2821"],
          [100041, "f05919d3e0753892e91eea7c2da3b56e5cce2821"],
          [100041, "f05919d3e0753892e91eea7c2da3b56e5cce2821"],
        ],
      },
      {
        name: "text-like",
        input: () => textLikeBytes(50_000),
        expected: [
          [14899, "7ee8fe0fff537c2e77a64bdc8f8951fd4504af89"],
          [14518, "b7af05195f9a47874fce4680bff9ab314f10de8a"],
          [14168, "9c26b4e97a516e62a3e791c93df34b2e56e51f48"],
          [13037, "0ee5e88598f910c69019ca6a73829b7d74d68dbe"],
          [12946, "9d0703a1289dcc58017b614f96f1f8bae74a1fb3"],
          [12760, "9e59e9cbb7b597d16043d25c86f635729e690d90"],
          [12710, "f708fe4f2b02693c59662557198523a206cf0c7d"],
          [12541, "cee26ac9d2e0c1950793992d76f0d89adee0f7a3"],
          [12532, "7f29161797c3d2016d0681e080b05474e550a4eb"],
        ],
      },
      {
        name: "optimal codes over the maximum length",
        input: () => skewedBytes(),
        expected: [
          [10304, "b7ff6581744ecb81cf76e7b63f3e8f3e69c15061"],
          [10304, "ac7e5655b71ed13c6a6807baa3266f740fb07d1c"],
          [10304, "ac7e5655b71ed13c6a6807baa3266f740fb07d1c"],
          [10252, "0694f1f7fb49e566f0613812ce8df4d83fd99012"],
          [10252, "0694f1f7fb49e566f0613812ce8df4d83fd99012"],
          [10252, "40b55a82d37a0c3a53471cc7c5deb8b850860992"],
          [10252, "3c646a9422ae236d823640e8f179085959c5a9b2"],
          [10252, "3c646a9422ae236d823640e8f179085959c5a9b2"],
          [10252, "3c646a9422ae236d823640e8f179085959c5a9b2"],
        ],
      },
      {
        name: "stored and fixed block of the same size",
        input: () => randomBytes(30),
        expected: [
          [41, "4f75a73db840a856321e5614402803aae5252b95"],
          [41, "a4723e18b205d636987c1d84f0c5d16241ea22bd"],
          [41, "a4723e18b205d636987c1d84f0c5d16241ea22bd"],
          [41, "a4723e18b205d636987c1d84f0c5d16241ea22bd"],
          [41, "a4723e18b205d636987c1d84f0c5d16241ea22bd"],
          [41, "ca177658b14d44658d24c1f1e48991d9f4253a9c"],
          [41, "25b94cd952b4655060023cab5e87b851a8843730"],
          [41, "25b94cd952b4655060023cab5e87b851a8843730"],
          [41, "25b94cd952b4655060023cab5e87b851a8843730"],
        ],
      },
      {
        name: "fixed and dynamic block of the same size",
        input: () => textLikeBytes(85),
        expected: [
          [60, "997ff35f102ed6e17ce16a22caaef8d8c56f56fb"],
          [60, "f12b9b4bc0dec98db0f05c152d4aa1d901053172"],
          [59, "3d13d4194553efc2ad5439f50cd2dd7bd43789a6"],
          [59, "3d13d4194553efc2ad5439f50cd2dd7bd43789a6"],
          [59, "3d13d4194553efc2ad5439f50cd2dd7bd43789a6"],
          [59, "811a18c752704c51fddc2ce05a4720c064549a2a"],
          [59, "74581f53b56824237c804eb96cfcc75123eaa70b"],
          [59, "74581f53b56824237c804eb96cfcc75123eaa70b"],
          [59, "74581f53b56824237c804eb96cfcc75123eaa70b"],
        ],
      },
      {
        name: "match of 3 bytes from as far back as it pays off",
        input: () => repeatedRun(5_000, 10, 4_106, 3),
        expected: [
          [3802, "8766040ca93b754c4ca574c00d542336aa119d6c"],
          [3802, "185eccfa000b0f6ec3e1d399d3c43ed03b78823a"],
          [3802, "185eccfa000b0f6ec3e1d399d3c43ed03b78823a"],
          [3802, "185eccfa000b0f6ec3e1d399d3c43ed03b78823a"],
          [3802, "185eccfa000b0f6ec3e1d399d3c43ed03b78823a"],
          [3802, "1f162453a4967ed00d03937cbb2947ebd4ebf720"],
          [3802, "14fb7e97cfb9d320d3bf6cdd2da4f059a095eddd"],
          [3802, "14fb7e97cfb9d320d3bf6cdd2da4f059a095eddd"],
          [3802, "14fb7e97cfb9d320d3bf6cdd2da4f059a095eddd"],
        ],
      },
      {
        name: "match of 3 bytes from farther back",
        input: () => repeatedRun(5_000, 10, 4_107, 3),
        expected: [
          [3804, "f981dfabc816f8ca19190a40a2f3fe16e68c33f7"],
          [3804, "7abfd9069f4dc573907bfe546870bce80065f417"],
          [3804, "7abfd9069f4dc573907bfe546870bce80065f417"],
          [3804, "80a9a55d6428dacd1a1ec01ddc6d638476cf5ef0"],
          [3804, "80a9a55d6428dacd1a1ec01ddc6d638476cf5ef0"],
          [3804, "c53412d89821fdf2c5736e72860a5e35efee713e"],
          [3804, "a801a30fb2758e38a8c09c74310ab6f1adcbfd49"],
          [3804, "a801a30fb2758e38a8c09c74310ab6f1adcbfd49"],
          [3804, "a801a30fb2758e38a8c09c74310ab6f1adcbfd49"],
        ],
      },
      {
        name: "longest distance",
        input: () => repeatedRun(65_574, 32_768, 65_274, 50),
        expected: [
          [50586, "675fc993cae0ade1315bb028ee4d61de798f8b71"],
          [50585, "79a7af11e1daafc494b21fa3929cdf2ae9bcee10"],
          [50585, "79a7af11e1daafc494b21fa3929cdf2ae9bcee10"],
          [49687, "5d5c87cef4e416cf59a439ed0a5d28cc91028dc1"],
          [49687, "5d5c87cef4e416cf59a439ed0a5d28cc91028dc1"],
          [49687, "aeaed93778490e9181e5d472bce8e29af35722cc"],
          [49687, "d11a85e4daaa93d7d5eea1d899d5dd0dbf0bedf0"],
          [49687, "d11a85e4daaa93d7d5eea1d899d5dd0dbf0bedf0"],
          [49687, "d11a85e4daaa93d7d5eea1d899d5dd0dbf0bedf0"],
        ],
      },
      {
        name: "longest distance, at the moment zlib moves its window",
        input: () => repeatedRun(65_374, 32_768, 65_274, 50),
        expected: [
          [50437, "c7cb1e8441f0c4cef464fdf9cee4f4b6e146f7f0"],
          [50436, "2d857d5062fc0fcd9568039121b0675dd6c113db"],
          [50436, "2d857d5062fc0fcd9568039121b0675dd6c113db"],
          [49542, "7190ea592574a791e6baf836fc51933d1f54d531"],
          [49542, "7190ea592574a791e6baf836fc51933d1f54d531"],
          [49542, "46dcd7da35c4c585d3d8aef507cdf5571266b7c5"],
          [49542, "4426929e0f1d55837ed33c8af14952db24b1d74f"],
          [49542, "4426929e0f1d55837ed33c8af14952db24b1d74f"],
          [49542, "4426929e0f1d55837ed33c8af14952db24b1d74f"],
        ],
      },
      {
        name: "over the longest distance",
        input: () => repeatedRun(65_574, 32_767, 65_274, 50),
        expected: [
          [50677, "052264c6b5b263dbcb6897184ede48a9c1143841"],
          [50676, "2dff0a627164f68b1222be67b191c6a7f68ad369"],
          [50676, "2dff0a627164f68b1222be67b191c6a7f68ad369"],
          [49777, "53b186bd5f30f6c14a6d800a4803bacfdd783e28"],
          [49777, "53b186bd5f30f6c14a6d800a4803bacfdd783e28"],
          [49777, "92e330e533aee6b0576224cd78f63fd9151c95f0"],
          [49777, "9dfbd815e24c475dc48d669b902037643f564927"],
          [49777, "9dfbd815e24c475dc48d669b902037643f564927"],
          [49777, "9dfbd815e24c475dc48d669b902037643f564927"],
        ],
      },
      {
        name: "matches from many distances, over 64 KB",
        input: () => copiedBytes(100_000),
        expected: [
          [17411, "5a1663b2c75b4278be73acee0285af17b62e4be2"],
          [17057, "9e92e26e1478219200360f7a947dd0e5d42ff0b5"],
          [16820, "909bc70ddf24d9e1dd3e1391b9668e04b131e55f"],
          [13854, "9dd4737fae28a818d66fed001be910d415a81f44"],
          [13236, "3c25abfc3ac5e36a4d74b5819c934a129f455478"],
          [12776, "35b69a28473394059ebc08e7cb14cd77eb685a56"],
          [12758, "4bd667c1d5f64d0b78890d76e3906cad67998a9f"],
          [12739, "9364f21825c0d338c560aac81faf3a1f3cacc4f1"],
          [12739, "9364f21825c0d338c560aac81faf3a1f3cacc4f1"],
        ],
      },
      {
        name: "different parts, over 256 KB",
        input: () =>
          concat(
            textLikeBytes(90_000),
            randomBytes(70_000),
            new Uint8Array(40_000),
            copiedBytes(100_000),
          ),
        expected: [
          [115707, "5843760fdec7ad39ad4bcd065b0a829f1b112d61"],
          [114718, "e52240c37f4e10d9f7b16c6a7e888ea7df8fce52"],
          [113936, "dabc2a0ee1aef50bcd5fddc16c73397d99b79e5f"],
          [108845, "b43a8fa8a9822515abccd93e6850bf0bc3bb8120"],
          [108090, "9b6bcd23ec29b44612c5192eefacc95e45f73134"],
          [107317, "ff834d86632a7979c4344dbb371208c187a6ef42"],
          [107200, "2a89b8560b89820a1e6d8c0dc197fdbf72692b70"],
          [106800, "b5fa6f2b99d789ba964e2602f890b2c3f5c6534a"],
          [106684, "bfe1b83ad6a4f29f0232d22052b3848811f03640"],
        ],
      },
    ];

    testCases.forEach(({name, input, expected}) => {
      it(name, () => {
        const bytes = input();

        const streams = expected.map((_, index) => deflate(bytes, index + 1));

        assert.deepStrictEqual(
          streams.map((stream) => [
            stream.length,
            createHash("sha1").update(stream).digest("hex"),
          ]),
          expected,
        );

        for (const stream of streams) {
          const {output} = inflate(stream, bytes.length);
          assert.equal(Buffer.compare(output, bytes), 0);
        }
      });
    });

    it("returns a Uint8Array", () => {
      assert.deepStrictEqual(
        deflate(textBytes("a"), 6),
        Uint8Array.from([120, 156, 75, 4, 0, 0, 98, 0, 98]),
      );
    });

    it("reads a view into a longer buffer", () => {
      const bytes = textBytes("hello hello hello");
      const buffer = concat(textBytes("hello"), bytes, textBytes("hello"));

      assert.deepStrictEqual(
        deflate(buffer.subarray(5, 5 + bytes.length), 6),
        deflate(bytes, 6),
      );
    });
  });

  // Client-only: a private function of the port.
  describe("_deflate_blocks/4", () => {
    const levels = [1, 2, 3, 4, 5, 6, 7, 8, 9];

    // Stored, fixed and dynamic blocks
    const inputs = [
      randomBytes(5_000),
      textBytes("hello hello hello"),
      randomBytes(5_000).map((byte) => byte & 63),
    ];

    // Compresses the bytes into an output with only the room the function asks for.
    const deflateTight = (bytes, level) => {
      const output = new Uint8Array(bytes.length * 1.001 + 14);
      const end = deflateBlocks(bytes, level, output, 0);

      // Writes after the end of a typed array are ignored, so they show only in the offset.
      assert.isAtMost(end, output.length);

      return output.subarray(0, end);
    };

    const assertInflates = (stream, bytes) =>
      assert.equal(Buffer.compare(nodeZlib.inflateRawSync(stream), bytes), 0);

    // Matches of 258 bytes from far back, with 40 random bytes between them, so a block takes more
    // input than zlib keeps.
    const farMatchesBytes = (size) => {
      const random = randomBytes(size);
      const bytes = random.slice();

      for (let i = 30_000; i + 298 <= size; i += 298) {
        bytes.copyWithin(i, i - 29_800, i - 29_800 + 258);
      }

      return bytes;
    };

    it("writes from the offset on, returns the offset after the blocks, and leaves the other bytes", () => {
      for (const bytes of inputs) {
        const blocks = deflateTight(bytes, 6);
        const output = new Uint8Array(bytes.length + 100).fill(7);
        const end = deflateBlocks(bytes, 6, output, 3);

        assert.equal(end, 3 + blocks.length);

        const expected = new Uint8Array(output.length).fill(7);
        expected.set(blocks, 3);

        assert.equal(Buffer.compare(output, expected), 0);
      }
    });

    it("gives the stream inside the one of _deflate/2", () => {
      for (const bytes of inputs) {
        for (const level of [1, 6, 9]) {
          assert.deepStrictEqual(
            deflateTight(bytes, level),
            deflate(bytes, level).subarray(2, -4),
          );
        }
      }
    });

    it("fits in the promised room if the data doesn't compress", () => {
      for (const size of [0, 1, 16_383, 16_384, 200_000]) {
        const bytes = randomBytes(size);

        for (const level of levels) {
          assertInflates(deflateTight(bytes, level), bytes);
        }
      }
    });

    it("fits in the promised room if there are blocks that can't be stored", () => {
      const bytes = farMatchesBytes(400_000);
      const createWriter = Erlang_Zlib["_deflate_writer/2"];
      let unstorableCount = 0;

      Erlang_Zlib["_deflate_writer/2"] = (...args) => {
        const writer = createWriter(...args);

        return {
          ...writer,
          writeBlock: (distances, lengths, input, isLast) => {
            if (input === null) unstorableCount++;
            writer.writeBlock(distances, lengths, input, isLast);
          },
        };
      };

      try {
        for (const level of levels) {
          unstorableCount = 0;
          const stream = deflateTight(bytes, level);

          assert.isAbove(unstorableCount, 0, `level ${level}`);
          assertInflates(stream, bytes);
        }
      } finally {
        Erlang_Zlib["_deflate_writer/2"] = createWriter;
      }
    });
  });

  // Client-only: a private function of the port.
  describe("_huffman_code_lengths/2", () => {
    const codeLengths = (frequencies, maxLength) =>
      Array.from(huffmanCodeLengths(frequencies, maxLength));

    it("shorter codes for more frequent symbols", () => {
      assert.deepStrictEqual(
        codeLengths([1, 5, 2, 0, 20], 15),
        [3, 2, 3, 0, 1],
      );
    });

    it("equal frequencies", () => {
      assert.deepStrictEqual(codeLengths([3, 3, 3, 3], 15), [2, 2, 2, 2]);
    });

    it("no used symbol", () => {
      assert.deepStrictEqual(codeLengths([0, 0, 0, 0], 15), [1, 1, 0, 0]);
    });

    it("only the first symbol used", () => {
      assert.deepStrictEqual(codeLengths([7, 0, 0, 0], 15), [1, 1, 0, 0]);
    });

    it("only a later symbol used", () => {
      assert.deepStrictEqual(codeLengths([0, 0, 0, 7], 15), [1, 0, 0, 1]);
    });

    it("codes cut to the maximum length", () => {
      const frequencies = [1, 1, 2, 3, 5, 8];

      assert.deepStrictEqual(codeLengths(frequencies, 15), [5, 5, 4, 3, 2, 1]);
      assert.deepStrictEqual(codeLengths(frequencies, 4), [4, 4, 4, 4, 2, 1]);
      assert.deepStrictEqual(codeLengths(frequencies, 3), [3, 3, 3, 3, 2, 2]);
    });
  });

  // Client-only: a private function of the port.
  describe("_inflate/2", () => {
    const HEADER = [120, 156];
    const END_OF_FIXED_BLOCK = "0000000";

    // A number as a deflate stream holds it, with the lowest bit first.
    const bits = (value, count) =>
      Array.from({length: count}, (_, i) => (value >> i) & 1).join("");

    // A Huffman code of a symbol, which a deflate stream holds with the highest bit first.
    const code = (value, length) => value.toString(2).padStart(length, "0");

    // A code of a literal below 144 in a fixed block.
    const literal = (text) => code(48 + text.charCodeAt(0), 8);

    const blockStart = (type, isLast = true) => bits(isLast ? 1 : 0, 1) + type;

    const FIXED = bits(1, 2);
    const DYNAMIC = bits(2, 2);

    // Packs bits into bytes, after the header and before the checksum of the given output.
    const buildStream = (data, output = new Uint8Array()) => {
      const bytes = data
        .match(/.{1,8}/g)
        .map((byte) => parseInt([...byte].reverse().join(""), 2));

      const checksum = new DataView(new ArrayBuffer(4));
      checksum.setUint32(0, adler32(output, 1));

      return Uint8Array.from([
        ...HEADER,
        ...bytes,
        ...new Uint8Array(checksum.buffer),
      ]);
    };

    // The start of a dynamic block: the symbol counts, then the code length of each code length
    // symbol, given by symbol.
    const buildDynamicStart = (
      codeLengthLengths,
      {literalCount = 257, distanceCount = 1} = {},
    ) => {
      const order = [
        16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
      ];

      return (
        blockStart(DYNAMIC) +
        bits(literalCount - 257, 5) +
        bits(distanceCount - 1, 5) +
        bits(order.length - 4, 4) +
        order.map((symbol) => bits(codeLengthLengths[symbol] ?? 0, 3)).join("")
      );
    };

    // The start of a dynamic block that gives the code length of each literal and distance symbol
    // on its own. Each of the code length symbols 0-15 has a 4-bit code.
    const buildDynamicTables = (literalLengths, distanceLengths) => {
      const allLiteralLengths = Array.from(
        {length: 258},
        (_, symbol) => literalLengths[symbol] ?? 0,
      );

      const start = buildDynamicStart(
        Object.fromEntries(Array.from({length: 16}, (_, i) => [i, 4])),
        {literalCount: 258, distanceCount: distanceLengths.length},
      );

      return (
        start +
        [...allLiteralLengths, ...distanceLengths]
          .map((length) => code(length, 4))
          .join("")
      );
    };

    const assertInflates = (stream, expected) => {
      const {output} = inflate(stream, expected.length);

      assert.instanceOf(output, Uint8Array);
      assert.equal(output.length, expected.length);
      assert.equal(Buffer.compare(output, expected), 0);
    };

    const assertFails = (stream, size, reason) => {
      assert.throws(
        () => inflate(Uint8Array.from(stream), size),
        RangeError,
        `invalid zlib stream: ${reason}`,
      );
    };

    describe("blocks", () => {
      it("no output", () => {
        assertInflates(
          nodeZlib.deflateSync(new Uint8Array()),
          new Uint8Array(),
        );
      });

      it("stored", () => {
        const bytes = textBytes("hello");

        assertInflates(nodeZlib.deflateSync(bytes, {level: 0}), bytes);
      });

      it("many stored", () => {
        const bytes = randomBytes(200_000);

        assertInflates(nodeZlib.deflateSync(bytes, {level: 0}), bytes);
      });

      it("over 32 MiB, in stored blocks and matches", () => {
        const bytes = new Uint8Array(33 * 1024 * 1024);
        bytes.set(randomBytes(100_000));

        assertInflates(nodeZlib.deflateSync(bytes), bytes);
      });

      it("over 32 MiB, in stored blocks only", () => {
        const bytes = new Uint8Array(33 * 1024 * 1024);
        bytes.set(randomBytes(100_000));

        assertInflates(nodeZlib.deflateSync(bytes, {level: 0}), bytes);
      });

      it("fixed", () => {
        // "abcabcabc": 3 literals and a match that overlaps its own output
        const data =
          blockStart(FIXED) +
          literal("a") +
          literal("b") +
          literal("c") +
          // Length 6, distance 3
          code(4, 7) +
          code(2, 5) +
          END_OF_FIXED_BLOCK;

        const expected = textBytes("abcabcabc");

        assertInflates(buildStream(data, expected), expected);
      });

      it("fixed, with every byte and match length", () => {
        const bytes = Uint8Array.from(
          Array.from({length: 300}, (_, i) => [
            i % 256,
            ...new Array(i).fill(255 - (i % 256)),
          ]).flat(),
        );

        const stream = nodeZlib.deflateSync(bytes, {
          strategy: nodeZlib.constants.Z_FIXED,
        });

        assertInflates(stream, bytes);
      });

      it("dynamic", () => {
        const bytes = textBytes(
          Array.from({length: 5_000}, (_, i) => `item ${i * i}`).join(", "),
        );

        assertInflates(nodeZlib.deflateSync(bytes), bytes);
      });

      it("dynamic, with a single distance code", () => {
        // a: "0", end of block: "10", length 3: "11", distance 1: "0"
        const data =
          buildDynamicTables({97: 1, 256: 2, 257: 2}, [1]) +
          "0" +
          "11" +
          "0" +
          "10";

        const expected = textBytes("aaaa");

        assertInflates(buildStream(data, expected), expected);
      });

      it("dynamic, with no distance codes", () => {
        // a: "0", end of block: "1"
        const data = buildDynamicTables({97: 1, 256: 1}, [0]) + "0" + "1";
        const expected = textBytes("a");

        assertInflates(buildStream(data, expected), expected);
      });

      it("different types in one stream", () => {
        const data =
          blockStart(FIXED, false) +
          literal("a") +
          END_OF_FIXED_BLOCK +
          blockStart(bits(0, 2), false) +
          // 21 bits used in the first 3 bytes, so 3 are dropped
          bits(0, 3) +
          bits(1, 16) +
          bits(0xfffe, 16) +
          bits(98, 8) +
          blockStart(FIXED) +
          literal("c") +
          END_OF_FIXED_BLOCK;

        const expected = textBytes("abc");

        assertInflates(buildStream(data, expected), expected);
      });
    });

    describe("long output", () => {
      it("match as far back as possible", () => {
        const bytes = randomBytes(32_768);

        const data =
          blockStart(bits(0, 2), false) +
          bits(0, 5) +
          bits(32_768, 16) +
          bits(32_767, 16) +
          Array.from(bytes, (byte) => bits(byte, 8)).join("") +
          blockStart(FIXED) +
          // Length 3, distance 24577 + 8191
          code(1, 7) +
          code(29, 5) +
          bits(8_191, 13) +
          END_OF_FIXED_BLOCK;

        const expected = Uint8Array.from([...bytes, ...bytes.subarray(0, 3)]);

        assertInflates(buildStream(data, expected), expected);
      });

      it("matches across many windows", () => {
        const part = randomBytes(30_000);
        const bytes = Buffer.concat([part, part, part, part, part]);

        assertInflates(nodeZlib.deflateSync(bytes), bytes);
      });

      it("highest possible ratio", () => {
        const bytes = new Uint8Array(5_000_000);

        assertInflates(nodeZlib.deflateSync(bytes, {level: 9}), bytes);
      });
    });

    it("ignores bytes after the stream", () => {
      const bytes = textBytes("hello");

      const stream = Buffer.concat([
        nodeZlib.deflateSync(bytes),
        textBytes("more"),
      ]);

      assertInflates(stream, bytes);
    });

    describe("bytesRead", () => {
      const bytes = textBytes("hello".repeat(100));

      // Stored, fixed and dynamic blocks end at different places within a byte
      const streams = [
        nodeZlib.deflateSync(bytes, {level: 0}),
        nodeZlib.deflateSync(bytes, {strategy: nodeZlib.constants.Z_FIXED}),
        nodeZlib.deflateSync(textBytes("abcdefgh".repeat(500)), {level: 9}),
        nodeZlib.deflateSync(randomBytes(5_000)),
      ];

      const sizes = [500, 500, 4_000, 5_000];

      it("is the length of the stream", () => {
        streams.forEach((stream, i) => {
          assert.equal(inflate(stream, sizes[i]).bytesRead, stream.length);
        });
      });

      it("doesn't count the bytes after the stream", () => {
        streams.forEach((stream, i) => {
          for (const count of [1, 2, 20]) {
            const longer = Buffer.concat([stream, new Uint8Array(count)]);

            assert.equal(inflate(longer, sizes[i]).bytesRead, stream.length);
          }
        });
      });

      it("is the length of the shortest stream", () => {
        const stream = nodeZlib.deflateSync(new Uint8Array());

        assert.equal(inflate(stream, 0).bytesRead, 8);
      });
    });

    it("reads a view into a longer buffer", () => {
      const bytes = textBytes("hello");
      const stream = nodeZlib.deflateSync(bytes);
      const buffer = Uint8Array.from([1, 2, 3, ...stream, 4, 5]);

      assertInflates(buffer.subarray(3, 3 + stream.length), bytes);
    });

    describe("errors", () => {
      it("truncated anywhere", () => {
        const bytes = textBytes(
          Array.from({length: 100}, (_, i) => `item ${i * i}`).join(", "),
        );

        for (const level of [0, 9]) {
          const stream = nodeZlib.deflateSync(bytes, {level});

          for (let length = 0; length < stream.length; length++) {
            assertFails(
              stream.subarray(0, length),
              bytes.length,
              "truncated input",
            );
          }
        }
      });

      it("wrong header check bits", () => {
        assertFails([120, 157, 3, 0, 0, 0, 0, 1], 0, "invalid header");
      });

      it("unknown compression method", () => {
        assertFails(
          [119, 9, 3, 0, 0, 0, 0, 1],
          0,
          "unknown compression method",
        );
      });

      it("too big window", () => {
        assertFails([136, 28, 3, 0, 0, 0, 0, 1], 0, "invalid window size");
      });

      it("preset dictionary", () => {
        assertFails([120, 32, 3, 0, 0, 0, 0, 1], 0, "preset dictionary");
      });

      it("invalid block type", () => {
        assertFails(
          buildStream(blockStart(bits(3, 2))),
          0,
          "invalid block type",
        );
      });

      it("stored length that doesn't match its complement", () => {
        const stream = nodeZlib.deflateSync(textBytes("hello"), {level: 0});
        stream[5] ^= 1;

        assertFails(stream, 5, "invalid stored length");
      });

      it("length symbol that stands for nothing", () => {
        // Symbol 286
        const data = blockStart(FIXED) + literal("a") + code(198, 8);

        assertFails(buildStream(data), 10, "invalid length");
      });

      it("distance symbol that stands for nothing", () => {
        const data =
          blockStart(FIXED) + literal("a") + code(1, 7) + code(30, 5);

        assertFails(buildStream(data), 10, "invalid distance");
      });

      it("distance before the start of the output", () => {
        // Length 3, distance 2
        const data =
          blockStart(FIXED) +
          literal("a") +
          code(1, 7) +
          code(1, 5) +
          END_OF_FIXED_BLOCK;

        assertFails(buildStream(data), 4, "distance too far back");
      });

      it("too many literal symbols", () => {
        const data = buildDynamicStart({}, {literalCount: 287});

        assertFails(buildStream(data), 10, "too many symbols");
      });

      it("too many distance symbols", () => {
        const data = buildDynamicStart({}, {distanceCount: 31});

        assertFails(buildStream(data), 10, "too many symbols");
      });

      it("over-subscribed code", () => {
        const data = buildDynamicStart({0: 1, 1: 1, 2: 1});

        assertFails(buildStream(data), 10, "over-subscribed code");
      });

      it("code length code with a single symbol", () => {
        const data = buildDynamicStart({0: 1});

        assertFails(buildStream(data), 10, "incomplete code");
      });

      it("code length code with no symbols", () => {
        assertFails(buildStream(buildDynamicStart({})), 10, "incomplete code");
      });

      it("incomplete literal code", () => {
        const data = buildDynamicTables({97: 1, 256: 2}, [1]);

        assertFails(buildStream(data), 10, "incomplete code");
      });

      it("incomplete distance code", () => {
        const data = buildDynamicTables({97: 1, 256: 1}, [1, 2]);

        assertFails(buildStream(data), 10, "incomplete code");
      });

      it("code that no symbol has", () => {
        // a: "0", end of block: "10", length 3: "11", distance 1: "0"
        const data =
          buildDynamicTables({97: 1, 256: 2, 257: 2}, [1]) + "0" + "11" + "1";

        assertFails(buildStream(data), 10, "invalid code");
      });

      it("match in a block with no distance codes", () => {
        // a: "0", end of block: "10", length 3: "11"
        const data =
          buildDynamicTables({97: 1, 256: 2, 257: 2}, [0]) + "0" + "11" + "0";

        assertFails(buildStream(data), 10, "invalid code");
      });

      it("repeat of the previous code length at the start", () => {
        // 16: "0", 17: "1"
        const data = buildDynamicStart({16: 1, 17: 1}) + "0" + bits(0, 2);

        assertFails(buildStream(data), 10, "no code length to repeat");
      });

      it("repeat past the last code length", () => {
        // 0: "0", 18: "1", repeated 138 times each
        const data =
          buildDynamicStart({0: 1, 18: 1}) +
          ("1" + bits(127, 7)) +
          ("1" + bits(127, 7));

        assertFails(buildStream(data), 10, "too many code lengths");
      });

      it("no code for the end of the block", () => {
        // 0: "0", 18: "1", repeated 138 and 120 times
        const data =
          buildDynamicStart({0: 1, 18: 1}) +
          ("1" + bits(127, 7)) +
          ("1" + bits(109, 7));

        assertFails(buildStream(data), 10, "no end-of-block code");
      });

      it("wrong checksum", () => {
        const stream = nodeZlib.deflateSync(textBytes("hello"));
        stream[stream.length - 1] ^= 1;

        assertFails(stream, 5, "wrong checksum");
      });

      it("output shorter than a size over 32 MiB", () => {
        // Random bytes don't compress, so the size passes the ratio check.
        const stream = nodeZlib.deflateSync(randomBytes(1024 * 1024));

        assertFails(stream, 32 * 1024 * 1024 + 1, "too little output");
      });

      it("output shorter than expected", () => {
        const stream = nodeZlib.deflateSync(textBytes("hello"));

        assertFails(stream, 6, "too little output");
      });

      it("output longer than expected", () => {
        const bytes = textBytes("hello".repeat(100));

        const streams = [
          // Ends in a stored block
          nodeZlib.deflateSync(bytes, {level: 0}),
          // Ends in a match
          nodeZlib.deflateSync(bytes),
          // Ends in a literal
          nodeZlib.deflateSync(bytes, {
            strategy: nodeZlib.constants.Z_HUFFMAN_ONLY,
          }),
        ];

        for (const stream of streams) {
          assertFails(stream, bytes.length - 1, "too much output");
        }
      });

      it("expected size that no stream of this length can hold", () => {
        const stream = nodeZlib.deflateSync(textBytes("hello"));

        assertFails(stream, 0xffffffff, "truncated input");
      });
    });
  });

  // Client-only: a private function of the port.
  describe("_inflate_blocks/5", () => {
    const hello = textBytes("hello hello hello");
    const text = textBytes("abcdefgh".repeat(500));
    const noise = randomBytes(5_000);

    const failToGrow = () => {
      throw new Error("no room");
    };

    // Stored, fixed and dynamic blocks, which end at different places within a byte
    const streams = [
      [hello, nodeZlib.deflateRawSync(hello, {level: 0})],
      [hello, nodeZlib.deflateRawSync(hello)],
      [text, nodeZlib.deflateRawSync(text, {level: 9})],
      [noise, nodeZlib.deflateRawSync(noise)],
    ];

    it("reads from the offset on and returns the offset after the stream", () => {
      for (const [expected, stream] of streams) {
        for (const count of [0, 1, 20]) {
          const bytes = Buffer.concat([
            textBytes("abc"),
            stream,
            new Uint8Array(count).fill(255),
          ]);

          const output = new Uint8Array(expected.length);
          const result = inflateBlocks(bytes, 3, output, 0, failToGrow);

          assert.equal(result.output, output);
          assert.equal(result.outputOffset, expected.length);
          assert.equal(result.offset, 3 + stream.length);
          assert.equal(Buffer.compare(output, expected), 0);
        }
      }
    });

    it("writes after the bytes the output already holds, and leaves the rest", () => {
      for (const [expected, stream] of streams) {
        const output = new Uint8Array(expected.length + 5).fill(7);
        const result = inflateBlocks(stream, 0, output, 2, failToGrow);

        assert.equal(result.outputOffset, 2 + expected.length);

        assert.equal(
          Buffer.compare(output, Buffer.from([7, 7, ...expected, 7, 7, 7])),
          0,
        );
      }
    });

    it("raises RangeError if a distance reaches before the start of the stream", () => {
      // The stream starts with a match in the dictionary.
      const stream = nodeZlib.deflateRawSync(hello, {dictionary: hello});
      const output = new Uint8Array(100);
      output.set(hello);

      assert.throws(
        () => inflateBlocks(stream, 0, output, hello.length, failToGrow),
        RangeError,
        "invalid zlib stream: distance too far back",
      );
    });

    it("grows the output when it has no room", () => {
      for (const [expected, stream] of streams) {
        let growCount = 0;

        const grow = (output, neededSize) => {
          assert.isAbove(neededSize, output.length);
          growCount++;

          const grown = new Uint8Array(neededSize);
          grown.set(output);

          return grown;
        };

        const result = inflateBlocks(
          stream,
          0,
          Uint8Array.from([1, 2]),
          2,
          grow,
        );

        assert.isAbove(growCount, 0);
        assert.equal(result.outputOffset, 2 + expected.length);

        assert.equal(
          Buffer.compare(result.output, Buffer.from([1, 2, ...expected])),
          0,
        );
      }
    });

    it("lets through the error that grow throws", () => {
      for (const [expected, stream] of streams) {
        const output = new Uint8Array(expected.length - 1);

        assert.throws(
          () => inflateBlocks(stream, 0, output, 0, failToGrow),
          Error,
          "no room",
        );
      }
    });

    it("raises RangeError if the stream is truncated anywhere", () => {
      for (const [expected, stream] of streams.slice(0, 3)) {
        for (let size = 0; size < stream.length; ++size) {
          assert.throws(
            () =>
              inflateBlocks(
                stream.subarray(0, size),
                0,
                new Uint8Array(expected.length),
                0,
                failToGrow,
              ),
            RangeError,
            "invalid zlib stream: truncated input",
          );
        }
      }
    });
  });

  // Runs the function with onAllocate called with the size of each Uint8Array made from a size.
  const withAllocations = (onAllocate, fun) => {
    const original = globalThis.Uint8Array;

    globalThis.Uint8Array = new Proxy(original, {
      construct(target, args) {
        if (typeof args[0] === "number") onAllocate(args[0]);

        return Reflect.construct(target, args);
      },
    });

    try {
      return fun();
    } finally {
      globalThis.Uint8Array = original;
    }
  };

  const recordAllocations = (fun) => {
    const sizes = [];
    withAllocations((size) => sizes.push(size), fun);

    return sizes;
  };

  const withAllocationLimit = (limit, failure, fun) =>
    withAllocations((size) => {
      if (size >= limit) throw failure;
    }, fun);

  // Returns what the port raises when the ports it calls have call stack frames, as in a page.
  const raiseInPorts = (name, data) => {
    const sandbox = sinon.createSandbox();

    for (const [module, ports, key] of [
      ["erlang", Erlang, "iolist_to_iovec/1"],
      ["zlib", Erlang_Zlib, name],
      ["zlib", Erlang_Zlib, "_compress/5"],
      ["zlib", Erlang_Zlib, "_decompress/4"],
      ["zlib", Erlang_Zlib, "_deflate_blocks/4"],
      ["zlib", Erlang_Zlib, "_inflate_blocks/5"],
    ]) {
      const [functionName, arity] = key.split("/");

      const port = Interpreter.defineErlangFunction(
        module,
        functionName,
        Number(arity),
        ports[key],
        false,
      );

      sandbox.replace(ports, key, port);
    }

    try {
      return raiseWithFrames(() => Erlang_Zlib[name](data));
    } finally {
      sandbox.restore();
    }
  };

  // What engines throw when they can't allocate: Firefox a plain string, the others a RangeError
  const allocationFailures = [
    ["string", "out of memory"],
    ["RangeError", new RangeError("Array buffer allocation failed")],
  ];

  const assertSystemLimit = (name, data, error) => {
    assertBoxedError(
      () => {
        throw error;
      },
      "SystemLimitError",
      "a system limit has been reached",
    );

    // Raised by the public function, with none of the frames of the private ports
    assert.deepStrictEqual(
      error.stacktrace.map((frame) => [
        frame.module,
        frame.function,
        frame.arityOrArgs,
      ]),
      [["zlib", name.split("/")[0], Type.list([data])]],
    );
  };

  // Not iodata
  const invalidTerms = [
    Type.atom("abc"),
    Type.integer(1),
    Type.bitstring([1]),
    Type.list([Type.integer(256)]),
    Type.list([Type.bitstring("abc"), Type.atom("abc")]),
  ];

  // The cases of the functions that decompress with the same expected result, given the function,
  // the Node.js function that compresses for it, and the size of the checksum after the blocks.
  const testDecompression = (name, compress, checksumSize) => {
    const testedFun = Erlang_Zlib[name];
    const text = "item 1, item 4, item 9, ".repeat(20);

    const assertDataError = (bytes) =>
      assertBoxedError(
        () => testedFun(Bitstring.fromBytes(bytes)),
        "ErlangError",
        buildErlangErrorMsg(":data_error"),
      );

    const assertDecompresses = (data, expected) => {
      const result = testedFun(data);

      assert.isTrue(Type.isBinary(result));
      assert.equal(Buffer.compare(Bitstring.toBytes(result), expected), 0);
    };

    for (const [title, content, options] of [
      ["empty output", ""],
      ["text", "Hologram"],
      ["output much larger than the input", "a".repeat(1_000_000)],
      ["stored blocks", "ab".repeat(50_000), {level: 0}],
      ["fixed block", "abcabcabc"],
      ["dynamic block", text.repeat(50), {level: 9}],
    ]) {
      it(title, () => {
        const stream = compress(content, options);

        assertDecompresses(Bitstring.fromBytes(stream), textBytes(content));
      });
    }

    it("iolist", () => {
      const [first, second, ...rest] = compress(text);

      const data = Type.improperList([
        Type.integer(first),
        Type.list([Type.integer(second), Type.bitstring("")]),
        Bitstring.fromBytes(rest),
      ]);

      assertDecompresses(data, textBytes(text));
    });

    it("raises ErlangError if there are no bytes", () => {
      assertDataError([]);

      assertBoxedError(
        () => testedFun(Type.list()),
        "ErlangError",
        buildErlangErrorMsg(":data_error"),
      );
    });

    it("raises ErlangError if the stream is truncated anywhere", () => {
      for (const level of [0, 9]) {
        const stream = compress(text, {level});

        for (let size = 1; size < stream.length; ++size) {
          assertDataError(stream.subarray(0, size));
        }
      }
    });

    it("raises ErlangError if the data is damaged", () => {
      const start = [...compress("")].slice(0, -2 - checksumSize);
      const checksum = new Array(checksumSize).fill(0);

      for (const blocks of [
        // Unknown block type
        [7, 0, 0, 0, 0, 0],
        // Stored block with a wrong complement of its length
        [1, 1, 0, 0, 0, 97],
        // Match that reaches before the start of the output
        [3, 2, 0, 0, 0, 0],
      ]) {
        assertDataError([...start, ...blocks, ...checksum]);
      }
    });

    // Client-only: the BEAM's buffers can't be seen from Elixir.
    it("doubles the output's buffer when it grows, also for a large output", () => {
      const content = "a".repeat(5_000_000);
      const data = Bitstring.fromBytes(compress(content));

      const sizes = recordAllocations(() => testedFun(data)).filter(
        (size) => size >= 100_000,
      );

      assert.isAtLeast(sizes.length, 2);
      assert.isAtMost(sizes.length, 8);
      assert.isAtLeast(sizes.at(-1), content.length);
    });

    // Client-only: the BEAM's VM stops when it can't allocate.
    describe("raises SystemLimitError if the engine can't allocate", () => {
      const content = "a".repeat(1_000_000);
      const data = Bitstring.fromBytes(compress(content));

      for (const [title, failure] of allocationFailures) {
        it(`the first buffer, ${title} thrown`, () => {
          const initialSize = Bitstring.toBytes(data).length * 4;

          assertSystemLimit(
            name,
            data,
            withAllocationLimit(initialSize, failure, () =>
              raiseInPorts(name, data),
            ),
          );
        });

        it(`a bigger buffer, ${title} thrown`, () => {
          assertSystemLimit(
            name,
            data,
            withAllocationLimit(100_000, failure, () =>
              raiseInPorts(name, data),
            ),
          );
        });

        it(`the returned copy, ${title} thrown`, () => {
          const stub = sinon
            .stub(Uint8Array.prototype, "slice")
            .throws(() => failure);

          try {
            assertSystemLimit(name, data, raiseInPorts(name, data));
          } finally {
            stub.restore();
          }
        });
      }
    });
  };

  // Bytes of over 64 KB that don't compress. Their checksums and size have bytes above 127.
  const longBytes = randomBytes(65_669);

  // The cases of the public functions that compress, given the function, the bytes it gives for "ab"
  // and for empty data, the client function and the Node.js one that unpack its output, and the sizes
  // of what it puts before and after the blocks.
  const testCompression = (
    name,
    {shortOutput, emptyOutput, unpack, nodeUnpack, headerSize, trailerSize},
  ) => {
    const testedFun = Erlang_Zlib[name];
    const text = "item 1, item 4, item 9, ".repeat(20);

    const assertBytes = (binary, expected) => {
      assert.isTrue(Type.isBinary(binary));

      assert.equal(
        Buffer.compare(Bitstring.toBytes(binary), Uint8Array.from(expected)),
        0,
      );
    };

    it("short text", () => {
      assertBytes(testedFun(Type.bitstring("ab")), shortOutput);
    });

    it("empty data", () => {
      assertBytes(testedFun(Type.bitstring("")), emptyOutput);
      assertBytes(testedFun(Type.list()), emptyOutput);
    });

    it("the matching function unpacks it", () => {
      for (const bytes of [new Uint8Array(), textBytes(text), longBytes]) {
        const packed = testedFun(Bitstring.fromBytes(bytes));

        assertBytes(Erlang_Zlib[unpack](packed), bytes);
      }
    });

    it("iolist", () => {
      const [first, second, ...rest] = textBytes(text);

      const data = Type.improperList([
        Type.integer(first),
        Type.list([Type.integer(second), Type.bitstring("")]),
        Bitstring.fromBytes(rest),
      ]);

      const expected = testedFun(Type.bitstring(text));

      assertBytes(testedFun(data), Bitstring.toBytes(expected));
    });

    it("raises ArgumentError if the argument is not iodata", () => {
      for (const term of invalidTerms) {
        assertBoxedError(
          () => testedFun(term),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not an iodata term"),
        );
      }
    });

    // Client-only: the BEAM's trace has frames of internal functions of :zlib.
    it("has no frame of a private port in the trace of an ArgumentError", () => {
      const error = raiseInPorts(name, Type.atom("abc"));

      assert.deepStrictEqual(
        error.stacktrace.map((frame) => [frame.module, frame.function]),
        [
          ["erlang", "iolist_to_iovec"],
          ["zlib", name.split("/")[0]],
        ],
      );
    });

    // Client-only: what the BEAM compresses to depends on the zlib it's linked to.
    it("has the same stream as _deflate/2 at level 6", () => {
      // No other level gives the same stream as level 6 for these.
      const twoValues = randomBytes(5_000).map((byte) => byte & 1);

      for (const bytes of [textBytes(text), longBytes, twoValues]) {
        const packed = Bitstring.toBytes(testedFun(Bitstring.fromBytes(bytes)));
        const stream = packed.slice(headerSize, packed.length - trailerSize);

        assert.deepStrictEqual(stream, deflate(bytes, 6).slice(2, -4));
      }
    });

    // Client-only: Node.js has no counterpart in Elixir.
    it("Node.js unpacks it", () => {
      for (const bytes of [new Uint8Array(), textBytes(text), longBytes]) {
        const packed = Bitstring.toBytes(testedFun(Bitstring.fromBytes(bytes)));

        assert.equal(Buffer.compare(nodeUnpack(packed), bytes), 0);
      }
    });

    // Client-only: the BEAM's buffers can't be seen from Elixir.
    it("doesn't keep a longer buffer", () => {
      const packed = Bitstring.toBytes(testedFun(Type.bitstring(text)));

      assert.equal(packed.buffer.byteLength, packed.length);
    });

    // Client-only: the BEAM's VM stops when it can't allocate.
    describe("raises SystemLimitError if the engine can't allocate", () => {
      const data = Bitstring.fromBytes(longBytes);

      for (const [title, failure] of allocationFailures) {
        it(`the output, ${title} thrown`, () => {
          assertSystemLimit(
            name,
            data,
            withAllocationLimit(longBytes.length, failure, () =>
              raiseInPorts(name, data),
            ),
          );
        });

        it(`the returned copy, ${title} thrown`, () => {
          const original = Uint8Array.prototype.slice;

          // Only the output is longer than the data. _huffman_code_lengths/2 calls slice too.
          const stub = sinon
            .stub(Uint8Array.prototype, "slice")
            .callsFake(function (...args) {
              if (this.length > longBytes.length) throw failure;

              return original.apply(this, args);
            });

          try {
            assertSystemLimit(name, data, raiseInPorts(name, data));
          } finally {
            stub.restore();
          }
        });
      }
    });
  };

  describe("compress/1", () => {
    testCompression("compress/1", {
      shortOutput: [0x78, 0x9c, 0x4b, 0x4c, 2, 0, 0x01, 0x26, 0x00, 0xc4],
      emptyOutput: [0x78, 0x9c, 3, 0, 0, 0, 0, 1],
      unpack: "uncompress/1",
      nodeUnpack: nodeZlib.inflateSync,
      headerSize: 2,
      trailerSize: 4,
    });

    it("header and checksum of long data", () => {
      const result = Erlang_Zlib["compress/1"](Bitstring.fromBytes(longBytes));
      const packed = Buffer.from(Bitstring.toBytes(result));
      const checksum = adler32(longBytes, 1);

      assert.isAbove(checksum, 0x7fffffff);
      assert.equal(packed.readUInt16BE(0), 0x789c);
      assert.equal(packed.readUInt32BE(packed.length - 4), checksum);
    });
  });

  describe("gunzip/1", () => {
    const gunzip = Erlang_Zlib["gunzip/1"];

    // Little-endian
    const intBytes = (value, size) =>
      Array.from(
        {length: size},
        (_item, index) => (value >>> (8 * index)) & 255,
      );

    // A gzip stream with the given flags and optional fields, and a right header checksum when the
    // flags have one.
    const gzip = (flags, fields, text) => {
      const header = [31, 139, 8, flags, 0, 0, 0, 0, 0, 3, ...fields];

      if (flags & 2) {
        header.push(...intBytes(nodeZlib.crc32(new Uint8Array(header)), 2));
      }

      return [
        ...header,
        ...nodeZlib.deflateRawSync(text),
        ...intBytes(nodeZlib.crc32(text), 4),
        ...intBytes(text.length, 4),
      ];
    };

    const assertDataError = (bytes) =>
      assertBoxedError(
        () => gunzip(Bitstring.fromBytes(bytes)),
        "ErlangError",
        buildErlangErrorMsg(":data_error"),
      );

    const extra = [3, 0, 1, 0, 2];
    const name = [...textBytes("name"), 0];
    const comment = [...textBytes("comment"), 0];

    const plain = gzip(0, [], "abc");
    const empty = gzip(0, [], "");
    const withAllFields = gzip(0x1f, [...extra, ...name, ...comment], "def");

    testDecompression("gunzip/1", nodeZlib.gzipSync, 8);

    describe("gzip headers, trailers and joined streams", () => {
      for (const [title, bytes, expected] of [
        ["joined streams", [...plain, ...gzip(0, [], "def")], "abcdef"],
        ["empty streams", [...empty, ...plain, ...empty, ...empty], "abc"],
        ["only empty streams", [...empty, ...empty], ""],
        ["text flag", gzip(1, [], "abc"), "abc"],
        ["header checksum", gzip(2, [], "abc"), "abc"],
        ["extra field", gzip(4, extra, "abc"), "abc"],
        ["empty extra field", gzip(4, [0, 0], "abc"), "abc"],
        ["file name", gzip(8, name, "abc"), "abc"],
        ["comment", gzip(16, comment, "abc"), "abc"],
        ["all fields, second stream", [...plain, ...withAllFields], "abcdef"],
      ]) {
        it(title, () => {
          const result = gunzip(Bitstring.fromBytes(bytes));

          assert.equal(Bitstring.toText(result), expected);
        });
      }

      it("joined streams with output much larger than the input", () => {
        const text = "a".repeat(100_000);
        const bytes = [...plain, ...gzip(0, [], text), ...plain];
        const result = gunzip(Bitstring.fromBytes(bytes));

        assert.isTrue(Bitstring.toText(result) === `abc${text}abc`);
      });

      it("joined streams in an iolist", () => {
        const data = Type.improperList([
          Bitstring.fromBytes(plain),
          Type.list([Bitstring.fromBytes(withAllFields.slice(0, 5))]),
          Bitstring.fromBytes(withAllFields.slice(5)),
        ]);

        assert.equal(Bitstring.toText(gunzip(data)), "abcdef");
      });

      for (const [title, bytes] of [
        ["wrong first magic byte", plain.with(0, 0)],
        ["wrong second magic byte", plain.with(1, 0)],
        ["unknown method", plain.with(2, 7)],
        ["reserved flag 0x20", plain.with(3, 0x20)],
        ["reserved flag 0x40", plain.with(3, 0x40)],
        ["reserved flag 0x80", plain.with(3, 0x80)],
        // The time isn't used, so only the checksum of the header can tell.
        ["wrong header checksum", withAllFields.with(4, 1)],
        ["wrong checksum", plain.with(plain.length - 8, 0)],
        ["wrong size", plain.with(plain.length - 4, 4)],
        ["zero byte after the stream", [...plain, 0]],
        ["zlib stream", nodeZlib.deflateSync("abc")],
        [
          "match that reaches into the stream before",
          // A match of 3 bytes at distance 1, with the checksum and size of "ccc"
          [
            ...plain,
            ...plain.slice(0, 10),
            ...[3, 2, 0],
            ...intBytes(nodeZlib.crc32("ccc"), 4),
            ...intBytes(3, 4),
          ],
        ],
      ]) {
        it(`raises ErlangError: ${title}`, () => {
          assertDataError(bytes);
        });
      }

      it("raises ErlangError if a stream with all fields is truncated anywhere", () => {
        for (let size = 1; size < withAllFields.length; ++size) {
          const cut = withAllFields.slice(0, size);

          assertDataError(cut);
          assertDataError([...plain, ...cut]);
        }
      });
    });
  });

  describe("gzip/1", () => {
    const header = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3];

    testCompression("gzip/1", {
      shortOutput: [
        ...header,
        ...[0x4b, 0x4c, 2, 0],
        ...[0x6d, 0x48, 0x83, 0x9e],
        ...[2, 0, 0, 0],
      ],
      emptyOutput: [...header, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0],
      unpack: "gunzip/1",
      nodeUnpack: nodeZlib.gunzipSync,
      headerSize: 10,
      trailerSize: 8,
    });

    it("header, checksum and size of long data", () => {
      const result = Erlang_Zlib["gzip/1"](Bitstring.fromBytes(longBytes));
      const packed = Buffer.from(Bitstring.toBytes(result));
      const checksum = Erlang_Zlib["_crc32/2"](longBytes, 0);

      assert.isAbove(checksum, 0x7fffffff);
      assert.deepStrictEqual([...packed.subarray(0, 10)], header);
      assert.equal(packed.readUInt32LE(packed.length - 8), checksum);
      assert.equal(packed.readUInt32LE(packed.length - 4), longBytes.length);
    });
  });

  describe("uncompress/1", () => {
    const uncompress = Erlang_Zlib["uncompress/1"];

    testDecompression("uncompress/1", nodeZlib.deflateSync, 4);

    describe("zlib header and checksum", () => {
      it("smaller window", () => {
        const stream = nodeZlib.deflateSync("Hologram", {windowBits: 9});
        const result = uncompress(Bitstring.fromBytes(stream));

        assert.equal(stream[0], 0x18);
        assert.equal(Bitstring.toText(result), "Hologram");
      });

      for (const [title, bytes, reason] of [
        ["under 8 bytes", [120, 32, 0, 0, 0, 5, 0], ":data_error"],
        ["wrong check bits", [120, 157, 3, 0, 0, 0, 0, 1], ":data_error"],
        ["unknown method", [119, 9, 3, 0, 0, 0, 0, 1], ":data_error"],
        ["too big window", [136, 28, 3, 0, 0, 0, 0, 1], ":data_error"],
        ["wrong checksum", [120, 156, 3, 0, 0, 0, 0, 2], ":data_error"],
        [
          "preset dictionary with a small id",
          [120, 32, 0, 0, 0, 5, 0, 0],
          "{:need_dictionary, 5}",
        ],
        [
          "preset dictionary with a high id",
          [120, 32, 255, 2, 3, 4, 0, 0],
          "{:need_dictionary, 4278321924}",
        ],
        [
          "preset dictionary and too big window",
          [136, 60, 0, 0, 0, 5, 0, 0],
          ":data_error",
        ],
        [
          "preset dictionary and wrong check bits",
          [120, 33, 0, 0, 0, 5, 0, 0],
          ":data_error",
        ],
      ]) {
        it(`raises ErlangError: ${title}`, () => {
          assertBoxedError(
            () => uncompress(Bitstring.fromBytes(bytes)),
            "ErlangError",
            buildErlangErrorMsg(reason),
          );
        });
      }
    });

    it("raises ArgumentError if the argument is not iodata", () => {
      for (const term of invalidTerms) {
        assertBoxedError(
          () => uncompress(term),
          "ArgumentError",
          "argument error",
        );
      }
    });

    // Client-only: there are no JavaScript errors on the BEAM.
    it("doesn't change a JavaScript error thrown while the iodata is read", () => {
      const stub = sinon
        .stub(Erlang, "iolist_to_iovec/1")
        .throws(new TypeError("abc"));

      try {
        assert.throw(() => uncompress(Type.list()), TypeError, "abc");
      } finally {
        stub.restore();
      }
    });
  });

  describe("unzip/1", () => {
    testDecompression("unzip/1", nodeZlib.deflateRawSync, 0);
  });

  describe("zip/1", () => {
    testCompression("zip/1", {
      shortOutput: [0x4b, 0x4c, 2, 0],
      emptyOutput: [3, 0],
      unpack: "unzip/1",
      nodeUnpack: nodeZlib.inflateRawSync,
      headerSize: 0,
      trailerSize: 0,
    });
  });

  for (const [name, compress] of [
    ["uncompress/1", nodeZlib.deflateSync],
    ["unzip/1", nodeZlib.deflateRawSync],
  ]) {
    it(`${name}, ignores bytes after the stream, also a second stream`, () => {
      const stream = compress("Hologram");

      for (const rest of [[0], textBytes("abc"), stream]) {
        const data = Bitstring.fromBytes([...stream, ...rest]);
        const result = Erlang_Zlib[name](data);

        assert.equal(Bitstring.toText(result), "Hologram");
      }
    });
  }

  for (const name of ["gunzip/1", "unzip/1"]) {
    it(`${name}, raises ArgumentError if the argument is not iodata`, () => {
      for (const term of invalidTerms) {
        assertBoxedError(
          () => Erlang_Zlib[name](term),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not an iodata term"),
        );
      }
    });
  }
});
