"use strict";

import nodeZlib from "node:zlib";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Zlib from "../../../assets/js/erlang/zlib.mjs";

defineRuntimeGlobals();

// The ports tested here are private, so they have no Elixir consistency tests.

describe("Erlang_Zlib", () => {
  const adler32 = Erlang_Zlib["_adler32/1"];
  const inflate = Erlang_Zlib["_inflate/2"];

  const textBytes = (text) => new TextEncoder().encode(text);

  // Bytes that don't compress, the same on each run.
  const randomBytes = (size) => {
    let state = 1;

    return Uint8Array.from({length: size}, () => {
      state = (Math.imul(state, 1103515245) + 12345) >>> 0;
      return state >>> 24;
    });
  };

  describe("_adler32/1", () => {
    it("no bytes", () => {
      assert.equal(adler32(new Uint8Array()), 1);
    });

    it("short text", () => {
      assert.equal(adler32(textBytes("Wikipedia")), 0x11e60398);
    });

    it("the highest bytes, over many chunks", () => {
      const bytes = new Uint8Array(100_000).fill(255);
      const stream = nodeZlib.deflateSync(bytes);

      assert.equal(adler32(bytes), stream.readUInt32BE(stream.length - 4));
    });
  });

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
      checksum.setUint32(0, adler32(output));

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
      const result = inflate(stream, expected.length);

      assert.instanceOf(result, Uint8Array);
      assert.equal(result.length, expected.length);
      assert.equal(Buffer.compare(result, expected), 0);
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
});
