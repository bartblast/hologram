"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  defineRuntimeGlobals,
} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import CallStack from "../../assets/js/erts/call_stack.mjs";
import HologramBoxedError from "../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import KeyHash from "../../assets/js/persistent_map/key_hash.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

// A bitstring holding the bits of the given bytes (the last one holding leftoverBitCount bits when
// that isn't 0), starting at bit bitOffset of its first byte, the way a part shares the bytes of
// the bitstring it was taken from. The bits around them are set to 1.
function bitstringView(bytes, bitOffset, leftoverBitCount = 0) {
  const bitCount =
    8 * bytes.length - (leftoverBitCount === 0 ? 0 : 8 - leftoverBitCount);

  const viewBytes = new Uint8Array(Math.ceil((bitOffset + bitCount) / 8));
  viewBytes.fill(0xff);

  for (let i = 0; i < bitCount; i++) {
    const bit = (bytes[Math.floor(i / 8)] >>> (7 - (i % 8))) & 1;
    const j = bitOffset + i;

    if (bit === 0) {
      viewBytes[Math.floor(j / 8)] &= ~(0x80 >>> (j % 8));
    }
  }

  return {
    type: "bitstring",
    text: null,
    bytes: viewBytes,
    bitOffset,
    leftoverBitCount,
    hex: null,
  };
}

function assertSameBits(bitstring, expected) {
  assert.deepStrictEqual(
    Bitstring.toBytes(bitstring),
    Bitstring.toBytes(expected),
  );

  assert.strictEqual(bitstring.leftoverBitCount, expected.leftoverBitCount);
}

describe("Bitstring", () => {
  describe("build()", () => {
    const atomA = Type.atom("a");
    const atomB = Type.atom("b");

    const integer = (index, value, size, unit = 1, little = false) => [
      "integer",
      index,
      unit,
      little,
      value,
      size,
    ];

    const float = (index, value, size, unit = 1, little = false) => [
      "float",
      index,
      unit,
      little,
      value,
      size,
    ];

    const binary = (index, value, size = null, unit = 8) => [
      "binary",
      index,
      unit,
      false,
      value,
      size,
    ];

    const append = (value, unit = 8) => ["append", 1, unit, false, value, null];

    const utf = (type, index, codePoint, little = false) => [
      type,
      index,
      1,
      little,
      Type.integer(codePoint),
      null,
    ];

    const assertBuilds = (segments, expected) => {
      assertBoxedStrictEqual(Bitstring.build(segments), expected);
    };

    const assertBuildsBytes = (segments, bytes, leftoverBitCount = 0) => {
      assertBuilds(
        segments,
        Bitstring.fromBytes(new Uint8Array(bytes), leftoverBitCount),
      );
    };

    // The reason and the error_info cause the build raises with.
    const assertBuildError = (segments, reason, cause) => {
      let caught;

      try {
        Bitstring.build(segments);
      } catch (error) {
        caught = error;
      }

      assert.isDefined(caught, "expected the build to raise");

      assertBoxedStrictEqual(caught.value, Type.atom(reason));

      assertBoxedStrictEqual(
        Type.mapGet(caught.stacktrace[0].errorInfo, Type.atom("cause")),
        Type.tuple([
          Type.integer(cause[0]),
          Type.atom(cause[1]),
          Type.atom(cause[2]),
          cause[3],
        ]),
      );
    };

    beforeEach(() => {
      CallStack.reset();
    });

    describe("encoding", () => {
      it("no segments", () => {
        assertBuilds([], Type.bitstring(""));
      });

      it("integer, big-endian", () => {
        assertBuildsBytes(
          [integer(1, Type.integer(0xabc), Type.integer(12))],
          [0xab, 0xc0],
          4,
        );
      });

      it("integer, little-endian", () => {
        assertBuildsBytes(
          [integer(1, Type.integer(0xabc), Type.integer(12), 1, true)],
          [0xbc, 0xa0],
          4,
        );
      });

      it("negative integer", () => {
        assertBuildsBytes(
          [integer(1, Type.integer(-1), Type.integer(12))],
          [0xff, 0xf0],
          4,
        );
      });

      it("integer too large for its size keeps the low bits", () => {
        assertBuildsBytes(
          [integer(1, Type.integer(2n ** 64n + 0x102n), Type.integer(16))],
          [0x01, 0x02],
        );
      });

      it("integer of size 0", () => {
        assertBuilds(
          [integer(1, Type.integer(1), Type.integer(0))],
          Type.bitstring(""),
        );
      });

      it("integer with a unit", () => {
        assertBuildsBytes(
          [integer(1, Type.integer(1), Type.integer(2), 8)],
          [0x00, 0x01],
        );
      });

      it("float, 64 bits", () => {
        assertBuildsBytes(
          [float(1, Type.float(1.5), Type.integer(64))],
          [0x3f, 0xf8, 0, 0, 0, 0, 0, 0],
        );
      });

      it("float, 32 bits, little-endian", () => {
        assertBuildsBytes(
          [float(1, Type.float(1.5), Type.integer(32), 1, true)],
          [0, 0, 0xc0, 0x3f],
        );
      });

      it("float, 16 bits, little-endian", () => {
        assertBuildsBytes(
          [float(1, Type.float(1.5), Type.integer(16), 1, true)],
          [0x00, 0x3e],
        );
      });

      it("float overflowing 32 bits encodes as infinity", () => {
        assertBuildsBytes(
          [float(1, Type.float(1.0e300), Type.integer(32))],
          [0x7f, 0x80, 0, 0],
        );
      });

      it("float with a unit", () => {
        assertBuildsBytes(
          [float(1, Type.float(1.5), Type.integer(2), 32)],
          [0x3f, 0xf8, 0, 0, 0, 0, 0, 0],
        );
      });

      it("integer in a float segment", () => {
        assertBuildsBytes(
          [float(1, Type.integer(1), Type.integer(64))],
          [0x3f, 0xf0, 0, 0, 0, 0, 0, 0],
        );
      });

      it("binary taking the whole value", () => {
        assertBuilds([binary(1, Type.bitstring("abc"))], Type.bitstring("abc"));
      });

      it("bitstring taking the whole value", () => {
        const value = Bitstring.fromBytes(new Uint8Array([0xa0]), 3);

        assertBuilds([binary(1, value, null, 1)], value);
      });

      it("binary with a size", () => {
        assertBuildsBytes(
          [
            binary(
              1,
              Bitstring.fromBytes(new Uint8Array([1, 2, 3])),
              Type.integer(2),
            ),
          ],
          [1, 2],
        );
      });

      it("bitstring with a size", () => {
        assertBuildsBytes(
          [
            binary(
              1,
              Bitstring.fromBytes(new Uint8Array([1, 0xff])),
              Type.integer(12),
              1,
            ),
          ],
          [1, 0xf0],
          4,
        );
      });

      it("string", () => {
        assertBuilds(
          [["string", 1, 8, false, Type.bitstring("abc"), null]],
          Type.bitstring("abc"),
        );
      });

      it("append", () => {
        assertBuildsBytes(
          [
            append(Bitstring.fromBytes(new Uint8Array([0xa0]), 3), 1),
            integer(2, Type.integer(0xff), Type.integer(8)),
          ],
          [0xbf, 0xe0],
          3,
        );
      });

      it("several segments, unaligned", () => {
        assertBuildsBytes(
          [
            integer(1, Type.integer(1), Type.integer(8)),
            integer(2, Type.integer(0xf), Type.integer(4)),
            binary(3, Type.bitstring("a")),
          ],
          [0x01, 0xf6, 0x10],
          4,
        );
      });

      describe("utf8", () => {
        [
          [0, [0x00]],
          [0x7f, [0x7f]],
          [0x80, [0xc2, 0x80]],
          [0x7ff, [0xdf, 0xbf]],
          [0x800, [0xe0, 0xa0, 0x80]],
          [0xffff, [0xef, 0xbf, 0xbf]],
          [0x10000, [0xf0, 0x90, 0x80, 0x80]],
          [0x10ffff, [0xf4, 0x8f, 0xbf, 0xbf]],
        ].forEach(([codePoint, bytes]) => {
          it(`code point 0x${codePoint.toString(16)}`, () => {
            assertBuildsBytes([utf("utf8", 1, codePoint)], bytes);
          });
        });
      });

      describe("utf16", () => {
        [
          [0, [0x00, 0x00]],
          [0x7f, [0x00, 0x7f]],
          [0x80, [0x00, 0x80]],
          [0x7ff, [0x07, 0xff]],
          [0x800, [0x08, 0x00]],
          [0xffff, [0xff, 0xff]],
          [0x10000, [0xd8, 0x00, 0xdc, 0x00]],
          [0x10437, [0xd8, 0x01, 0xdc, 0x37]],
          [0x10ffff, [0xdb, 0xff, 0xdf, 0xff]],
        ].forEach(([codePoint, bytes]) => {
          it(`code point 0x${codePoint.toString(16)}`, () => {
            assertBuildsBytes([utf("utf16", 1, codePoint)], bytes);
          });
        });

        it("little-endian", () => {
          assertBuildsBytes(
            [utf("utf16", 1, 0x10437, true)],
            [0x01, 0xd8, 0x37, 0xdc],
          );
        });
      });

      describe("utf32", () => {
        [
          [0, [0, 0, 0, 0]],
          [0xffff, [0, 0, 0xff, 0xff]],
          [0x10437, [0, 0x01, 0x04, 0x37]],
          [0x10ffff, [0, 0x10, 0xff, 0xff]],
        ].forEach(([codePoint, bytes]) => {
          it(`code point 0x${codePoint.toString(16)}`, () => {
            assertBuildsBytes([utf("utf32", 1, codePoint)], bytes);
          });
        });

        it("little-endian", () => {
          assertBuildsBytes(
            [utf("utf32", 1, 0x10437, true)],
            [0x37, 0x04, 0x01, 0x00],
          );
        });
      });
    });

    describe("errors", () => {
      const bits3 = Bitstring.fromBytes(new Uint8Array([0x20]), 3);

      it("<<A:8, B/binary>>, A = a, B = b", () => {
        assertBuildError(
          [integer(1, atomA, Type.integer(8)), binary(2, atomB)],
          "badarg",
          [2, "binary", "type", atomB],
        );
      });

      it("<<1, X:2/binary, 1:a>>, X = <<1>>", () => {
        assertBuildError(
          [
            integer(1, Type.integer(1), Type.integer(8)),
            binary(
              2,
              Bitstring.fromBytes(new Uint8Array([1])),
              Type.integer(2),
            ),
            integer(3, Type.integer(1), atomA),
          ],
          "badarg",
          [3, "integer", "size", atomA],
        );
      });

      it("<<Y/binary, 1:a>>, Y = <<1:3>>", () => {
        assertBuildError(
          [append(bits3), integer(2, Type.integer(1), atomA)],
          "badarg",
          [2, "integer", "size", atomA],
        );
      });

      it("<<a/binary, 1:a>>", () => {
        assertBuildError(
          [append(atomA), integer(2, Type.integer(1), atomA)],
          "badarg",
          [2, "integer", "size", atomA],
        );
      });

      it("<<a:N/float>>, N = 24", () => {
        assertBuildError([float(1, atomA, Type.integer(24))], "badarg", [
          1,
          "float",
          "invalid",
          Type.integer(24),
        ]);
      });

      it("<<A:8, 1.0:N/float>>, A = a, N = 24", () => {
        assertBuildError(
          [
            integer(1, atomA, Type.integer(8)),
            float(2, Type.float(1.0), Type.integer(24)),
          ],
          "badarg",
          [1, "integer", "type", atomA],
        );
      });

      it("<<a:8, V/utf16>>, V = a", () => {
        assertBuildError(
          [
            integer(1, atomA, Type.integer(8)),
            ["utf16", 2, 1, false, atomA, null],
          ],
          "badarg",
          [1, "integer", "type", atomA],
        );
      });

      it("<<16#D800/utf16, a/utf8>>", () => {
        assertBuildError(
          [utf("utf16", 1, 0xd800), ["utf8", 2, 1, false, atomA, null]],
          "badarg",
          [2, "utf8", "type", atomA],
        );
      });

      it("<<1:N/unit:8>>, N = 1 bsl 59", () => {
        const size = Type.integer(2n ** 59n);

        assertBuildError(
          [integer(1, Type.integer(1), size, 8)],
          "system_limit",
          [1, "integer", "size", size],
        );
      });

      it("too large float size", () => {
        const size = Type.integer(2n ** 59n);

        assertBuildError([float(1, Type.float(1.0), size)], "system_limit", [
          1,
          "float",
          "size",
          size,
        ]);
      });

      it("<<B:N/binary>>, N = 1 bsl 52, the BEAM's limit with a unit above 1 on ARM", () => {
        const size = Type.integer(2n ** 52n);

        assertBuildError(
          [binary(1, Type.bitstring("a"), size)],
          "system_limit",
          [1, "binary", "size", size],
        );
      });

      it("segment over 2^32 bytes, which the BEAM tries to allocate", () => {
        const size = Type.integer(2n ** 40n);

        assertBuildError([integer(1, Type.integer(1), size)], "system_limit", [
          1,
          "integer",
          "size",
          size,
        ]);
      });

      it("<<1:N, 1:S>>, N = 2^35 + 1, S = a: the size check of a later segment comes first", () => {
        assertBuildError(
          [
            integer(1, Type.integer(1), Type.integer(2n ** 35n + 1n)),
            integer(2, Type.integer(1), atomA),
          ],
          "badarg",
          [2, "integer", "size", atomA],
        );
      });

      it("<<1:N, 1:S>>, N = 1 bsl 59, S = a: the BEAM's limit comes first", () => {
        const size = Type.integer(2n ** 59n);

        assertBuildError(
          [
            integer(1, Type.integer(1), size),
            integer(2, Type.integer(1), atomA),
          ],
          "system_limit",
          [1, "integer", "size", size],
        );
      });

      it("segment of 2^32 + 1 bytes", () => {
        const size = Type.integer(2n ** 32n + 1n);

        assertBuildError(
          [binary(1, Type.bitstring("a"), size)],
          "system_limit",
          [1, "binary", "size", size],
        );
      });

      // A short value fails after the size checks, before anything is allocated.
      it("segment of 2^32 bytes passes the size check", () => {
        const value = Type.bitstring("a");

        assertBuildError(
          [binary(1, value, Type.integer(2n ** 32n))],
          "badarg",
          [1, "binary", "short", value],
        );
      });

      it("negative size", () => {
        assertBuildError(
          [integer(1, Type.integer(1), Type.integer(-1))],
          "badarg",
          [1, "integer", "size", Type.integer(-1)],
        );
      });

      it("float size", () => {
        assertBuildError(
          [integer(1, Type.integer(1), Type.float(8.0))],
          "badarg",
          [1, "integer", "size", Type.float(8.0)],
        );
      });

      it("sized binary with a non-integer size", () => {
        assertBuildError([binary(1, Type.bitstring("a"), atomA)], "badarg", [
          1,
          "binary",
          "size",
          atomA,
        ]);
      });

      it("integer segment with a non-integer value", () => {
        assertBuildError(
          [integer(1, Type.float(1.0), Type.integer(8))],
          "badarg",
          [1, "integer", "type", Type.float(1.0)],
        );
      });

      it("float segment with a non-number value", () => {
        assertBuildError([float(1, atomA, Type.integer(64))], "badarg", [
          1,
          "float",
          "type",
          atomA,
        ]);
      });

      it("float segment with an integer too large for a double", () => {
        const value = Type.integer(2n ** 1100n);

        assertBuildError([float(1, value, Type.integer(64))], "badarg", [
          1,
          "float",
          "no_float",
          value,
        ]);
      });

      it("float invalid comes before the value's type", () => {
        assertBuildError([float(1, atomA, Type.integer(8))], "badarg", [
          1,
          "float",
          "invalid",
          Type.integer(8),
        ]);
      });

      it("whole binary with a non-bitstring value", () => {
        assertBuildError([binary(1, atomA)], "badarg", [
          1,
          "binary",
          "type",
          atomA,
        ]);
      });

      it("whole binary type comes before an earlier segment's value type", () => {
        assertBuildError(
          [integer(1, atomA, Type.integer(8)), binary(2, atomB)],
          "badarg",
          [2, "binary", "type", atomB],
        );
      });

      it("whole binary with bits not a multiple of the unit", () => {
        assertBuildError([binary(1, bits3)], "badarg", [
          1,
          "binary",
          "unit",
          bits3,
        ]);
      });

      it("sized binary with a non-bitstring value", () => {
        assertBuildError([binary(1, atomA, Type.integer(1))], "badarg", [
          1,
          "binary",
          "type",
          atomA,
        ]);
      });

      it("sized binary shorter than its size", () => {
        const value = Bitstring.fromBytes(new Uint8Array([1, 2]));

        assertBuildError([binary(1, value, Type.integer(3))], "badarg", [
          1,
          "binary",
          "short",
          value,
        ]);
      });

      it("append with a non-bitstring value", () => {
        assertBuildError(
          [append(atomA), integer(2, Type.integer(1), Type.integer(8))],
          "badarg",
          [1, "binary", "type", atomA],
        );
      });

      it("append with bits not a multiple of the unit", () => {
        assertBuildError(
          [append(bits3), integer(2, Type.integer(1), Type.integer(8))],
          "badarg",
          [1, "binary", "unit", bits3],
        );
      });

      it("append comes after a later segment's utf8 code point", () => {
        assertBuildError(
          [append(bits3), ["utf8", 2, 1, false, atomA, null]],
          "badarg",
          [2, "utf8", "type", atomA],
        );
      });

      it("append comes before a later segment's value type", () => {
        assertBuildError(
          [append(bits3), integer(2, atomA, Type.integer(8))],
          "badarg",
          [1, "binary", "unit", bits3],
        );
      });

      ["utf8", "utf16", "utf32"].forEach((type) => {
        describe(`${type} with an invalid code point`, () => {
          [-1, 0xd800, 0xdfff, 0x110000].forEach((codePoint) => {
            it(`${codePoint}`, () => {
              assertBuildError([utf(type, 1, codePoint)], "badarg", [
                1,
                type,
                "type",
                Type.integer(codePoint),
              ]);
            });
          });

          it("non-integer", () => {
            assertBuildError(
              [[type, 1, 1, false, Type.float(65.0), null]],
              "badarg",
              [1, type, "type", Type.float(65.0)],
            );
          });
        });
      });
    });

    describe("append growth", () => {
      const byte = (index, value) =>
        integer(index, Type.integer(value), Type.integer(8));

      const bits = (index, value, size) =>
        integer(index, Type.integer(value), Type.integer(size));

      const appendBuild = (acc, ...parts) =>
        Bitstring.build([
          append(acc, 1),
          ...parts.map((part, i) => {
            part[1] = i + 2;
            return part;
          }),
        ]);

      // The bits a bitstring holds, read in place without aligning it, as a string of 0s and 1s.
      const rawBits = (bitstring) => {
        Bitstring.maybeSetBytesFromText(bitstring);

        const bitCount = Bitstring.calculateBitCount(bitstring);
        let result = "";

        for (let i = 0; i < bitCount; i++) {
          const position = bitstring.bitOffset + i;

          result +=
            (bitstring.bytes[Math.floor(position / 8)] >>>
              (7 - (position % 8))) &
            1;
        }

        return result;
      };

      const bitsString = (bytes, bitCount = 8 * bytes.length) =>
        Array.from(bytes, (b) => b.toString(2).padStart(8, "0"))
          .join("")
          .slice(0, bitCount);

      const fresh = (bitString) =>
        Bitstring.fromBits(Array.from(bitString, Number));

      const assertHoldsBits = (bitstring, bitString) => {
        assert.strictEqual(rawBits(bitstring), bitString);

        assert.strictEqual(
          bitsString(Bitstring.toBytes(bitstring)),
          bitString.padEnd(8 * Math.ceil(bitString.length / 8), "0"),
        );

        assert.strictEqual(Bitstring.compare(bitstring, fresh(bitString)), 0);
      };

      it("a byte loop grows in place, moving to a new buffer only to double", () => {
        let acc = Type.bitstring("");
        const buffers = new Set();
        let inPlaceStepCount = 0;

        for (let i = 0; i < 1000; i++) {
          const next = appendBuild(acc, byte(2, i % 256));

          if (next.bytes.buffer === acc.bytes.buffer) inPlaceStepCount++;

          buffers.add(next.bytes.buffer);
          acc = next;
        }

        assert.deepStrictEqual(
          Bitstring.toBytes(acc),
          Uint8Array.from({length: 1000}, (_, i) => i % 256),
        );

        assert.isBelow(buffers.size, 20);
        assert.isAbove(inPlaceStepCount, 900);
      });

      it("a lone append segment returns the accumulator itself", () => {
        const acc = Type.bitstring("abc");

        assert.strictEqual(Bitstring.build([append(acc)]), acc);
        assert.strictEqual(acc.text, "abc");
      });

      it("an append with an empty part returns the accumulator itself", () => {
        const acc = Type.bitstring("abc");

        assert.strictEqual(
          Bitstring.build([append(acc), binary(2, Type.bitstring(""))]),
          acc,
        );

        assert.strictEqual(acc.text, "abc");
      });

      it("appends a view not starting at bit 0 to itself", () => {
        const acc = Bitstring.takeChunk(
          Bitstring.fromBytes(new Uint8Array([0xab])),
          4,
          4,
        );

        assertBuildsBytes(
          [append(acc, 1), ["binary", 2, 1, false, acc, null]],
          [0xbb],
        );
      });

      it("appends a byte-aligned bitstring to itself", () => {
        let acc = appendBuild(Type.bitstring(""), byte(2, 0xab));
        acc = appendBuild(acc, byte(2, 0xcd));

        const result = Bitstring.build([append(acc), binary(2, acc)]);

        assert.deepStrictEqual(
          Bitstring.toBytes(result),
          new Uint8Array([0xab, 0xcd, 0xab, 0xcd]),
        );

        assert.deepStrictEqual(
          Bitstring.toBytes(acc),
          new Uint8Array([0xab, 0xcd]),
        );
      });

      it("appends to a text-only accumulator", () => {
        assertBuildsBytes(
          [append(Type.bitstring("abc")), byte(2, 0x64)],
          [0x61, 0x62, 0x63, 0x64],
        );
      });

      it("appends a utf8 part", () => {
        const acc = appendBuild(Type.bitstring("a"), byte(2, 0x62));

        const result = Bitstring.build([
          append(acc),
          ["utf8", 2, 1, false, Type.integer(0x263a), null],
        ]);

        assert.strictEqual(Bitstring.toText(result), "ab\u263a");
      });

      it("a second append to the same accumulator copies", () => {
        let acc = appendBuild(Type.bitstring(""), byte(2, 1));
        acc = appendBuild(acc, byte(2, 2));

        const first = appendBuild(acc, byte(2, 3));
        const second = appendBuild(acc, byte(2, 4));

        assert.strictEqual(first.bytes.buffer, acc.bytes.buffer);
        assert.notStrictEqual(second.bytes.buffer, acc.bytes.buffer);

        assert.deepStrictEqual(Bitstring.toBytes(acc), new Uint8Array([1, 2]));

        assert.deepStrictEqual(
          Bitstring.toBytes(first),
          new Uint8Array([1, 2, 3]),
        );

        assert.deepStrictEqual(
          Bitstring.toBytes(second),
          new Uint8Array([1, 2, 4]),
        );
      });

      it("moves to a new buffer past the capacity", () => {
        let acc = appendBuild(Type.bitstring(""), byte(2, 1));
        acc = appendBuild(acc, byte(2, 2));

        const capacity = acc.bytes.buffer.byteLength;
        const expected = [1, 2];
        const fillCount = capacity - acc.bytes.length;

        for (let i = 0; i < fillCount; i++) {
          expected.push(expected.length + 1);
          acc = appendBuild(acc, byte(2, expected.length));
        }

        assert.strictEqual(acc.bytes.length, capacity);

        const buffer = acc.bytes.buffer;
        expected.push(expected.length + 1);

        const result = appendBuild(acc, byte(2, expected.length));

        assert.notStrictEqual(result.bytes.buffer, buffer);
        assert.deepStrictEqual(
          Bitstring.toBytes(result),
          new Uint8Array(expected),
        );
      });

      // Firefox throws the plain string for a buffer it can't allocate.
      for (const [errorName, error] of [
        ["a RangeError", new RangeError("Array buffer allocation failed")],
        ["a string", "out of memory"],
      ]) {
        it(`reserves less room when doubling the buffer fails with ${errorName}`, () => {
          let acc = appendBuild(Type.bitstring(""), byte(2, 1));
          acc = appendBuild(acc, byte(2, 2));

          const capacity = acc.bytes.buffer.byteLength;
          const fillCount = capacity - acc.bytes.length;

          for (let i = 0; i < fillCount; i++) {
            acc = appendBuild(acc, byte(2, 3));
          }

          assert.strictEqual(acc.bytes.length, capacity);

          const neededByteCount = acc.bytes.length + 1;
          const RealArrayBuffer = globalThis.ArrayBuffer;

          globalThis.ArrayBuffer = class extends RealArrayBuffer {
            constructor(byteLength) {
              if (byteLength >= 2 * neededByteCount) {
                throw error;
              }

              super(byteLength);
            }
          };

          let result;

          try {
            result = appendBuild(acc, byte(2, 4));
          } finally {
            globalThis.ArrayBuffer = RealArrayBuffer;
          }

          assert.strictEqual(
            result.bytes.buffer.byteLength,
            Math.ceil(1.25 * neededByteCount),
          );

          const next = appendBuild(result, byte(2, 5));

          assert.strictEqual(next.bytes.buffer, result.bytes.buffer);
        });
      }

      it("a view ending where its buffer's written bits end grows in place", () => {
        let grown = appendBuild(Type.bitstring(""), byte(2, 1));
        grown = appendBuild(grown, byte(2, 2), byte(3, 3));

        const context = Bitstring.startMatch(grown);
        Bitstring.matchInteger(context, 8, false, false);
        const tail = Bitstring.matchTail(context);

        const result = appendBuild(tail, byte(2, 4));

        assert.strictEqual(result.bytes.buffer, grown.bytes.buffer);
        assert.deepStrictEqual(
          Bitstring.toBytes(result),
          new Uint8Array([2, 3, 4]),
        );

        assert.deepStrictEqual(
          Bitstring.toBytes(grown),
          new Uint8Array([1, 2, 3]),
        );
      });

      it("an accumulator not starting at bit 0 that ends on a byte boundary", () => {
        let grown = appendBuild(Type.bitstring(""), byte(2, 0xab));
        grown = appendBuild(grown, byte(2, 0xcd));

        const acc = Bitstring.takeChunk(grown, 4, 12);
        const result = appendBuild(acc, byte(2, 0xef));

        assertHoldsBits(result, "1011" + "11001101" + "11101111");
        assertHoldsBits(grown, "1010101111001101");
      });

      [1, 4].forEach((size) => {
        it(`a loop of ${size}-bit appends grows in place`, () => {
          let acc = Type.bitstring("");
          let expected = "";
          let inPlaceStepCount = 0;

          for (let i = 0; i < 200; i++) {
            const value = (i * 7) % 2 ** size;
            const next = appendBuild(acc, bits(2, value, size));

            if (next.bytes.buffer === acc.bytes.buffer) inPlaceStepCount++;

            expected += value.toString(2).padStart(size, "0");
            acc = next;
          }

          assert.isAbove(inPlaceStepCount, 180);
          assertHoldsBits(acc, expected);
        });
      });

      it("a prefix ending mid-byte copies, and the full byte keeps its bits", () => {
        let full = appendBuild(Type.bitstring(""), byte(2, 0x12));
        full = appendBuild(full, byte(2, 0xab));

        const prefix = Bitstring.takeChunk(full, 0, 12);
        const result = appendBuild(prefix, bits(2, 0, 4));

        assert.notStrictEqual(result.bytes.buffer, full.bytes.buffer);
        assertHoldsBits(result, "000100101010" + "0000");
        assertHoldsBits(full, "0001001010101011");
      });

      it("a value ending mid-byte keeps its bits when appended to in place", () => {
        let value = appendBuild(Type.bitstring(""), byte(2, 0x12));
        value = appendBuild(value, bits(2, 0xa, 4));

        const copy = fresh("000100101010");
        const keyBefore = Bitstring.encodeMapKey(value);
        const hashBefore = KeyHash.hash(value);
        const printedBefore = Interpreter.inspect(value);

        const result = appendBuild(value, bits(2, 0xf, 4));

        assert.strictEqual(result.bytes.buffer, value.bytes.buffer);
        assertHoldsBits(result, "0001001010101111");

        // Each reader gets its own view of the value, so each one meets the byte the append wrote
        // into, rather than a clean copy an earlier reader left on the term.
        const view = () => Bitstring.takeChunk(result, 0, 12);

        assertHoldsBits(view(), "000100101010");
        assert.strictEqual(Interpreter.compareTerms(view(), copy), 0);
        assert.isTrue(Interpreter.isStrictlyEqual(view(), copy));
        assert.strictEqual(Bitstring.encodeMapKey(view()), keyBefore);
        assert.strictEqual(KeyHash.hash(view()), hashBefore);
        assert.strictEqual(Interpreter.inspect(view()), printedBefore);
        assertHoldsBits(value, "000100101010");
      });

      it("appends a value ending mid-byte to itself in place", () => {
        const acc = appendBuild(Type.bitstring(""), bits(2, 0b110, 3));
        const result = Bitstring.build([
          append(acc, 1),
          ["binary", 2, 1, false, acc, null],
        ]);

        assert.strictEqual(result.bytes.buffer, acc.bytes.buffer);
        assertHoldsBits(result, "110110");
        assertHoldsBits(acc, "110");
      });

      it("a match context opened before an in-place append reads the old last bits", () => {
        let value = appendBuild(Type.bitstring(""), byte(2, 0x12));
        value = appendBuild(value, bits(2, 0xa, 4));

        const context = Bitstring.startMatch(value);
        Bitstring.matchInteger(context, 8, false, false);

        const result = appendBuild(value, bits(2, 0xf, 4));

        assert.strictEqual(result.bytes.buffer, value.bytes.buffer);

        assert.deepStrictEqual(
          Bitstring.matchInteger(context, 4, false, false),
          Type.integer(0xa),
        );

        assert.strictEqual(context.offset, context.bitCount);
      });

      it("random builds over shared values hold their bits", () => {
        // mulberry32, seeded so a failure reproduces
        let seed = 2432;

        const random = (n) => {
          seed = (seed + 0x6d2b79f5) | 0;
          let t = seed;
          t = Math.imul(t ^ (t >>> 15), t | 1);
          t ^= t + Math.imul(t ^ (t >>> 7), t | 61);

          return Math.floor((((t ^ (t >>> 14)) >>> 0) / 4294967296) * n);
        };

        for (let round = 0; round < 1000; round++) {
          const pool = [[Type.bitstring(""), ""]];

          for (let step = 0; step < 40; step++) {
            const [value, expected] =
              pool[random(3) ? pool.length - 1 : random(pool.length)];

            if (random(4) === 0 && expected.length > 0) {
              const offset = random(expected.length);
              const size = random(expected.length - offset + 1);

              pool.push([
                Bitstring.takeChunk(value, offset, size),
                expected.slice(offset, offset + size),
              ]);

              continue;
            }

            const parts = [];
            let resultExpected = expected;

            for (let i = 0, count = 1 + random(2); i < count; i++) {
              const [other, otherExpected] = pool[random(pool.length)];

              if (random(3) === 0 && otherExpected.length < 400) {
                parts.push(["binary", 0, 1, false, other, null]);
                resultExpected += otherExpected;
              } else {
                const size = 1 + random(20);
                const integerValue = random(2 ** size);

                parts.push(bits(0, integerValue, size));
                resultExpected += integerValue.toString(2).padStart(size, "0");
              }
            }

            if (resultExpected.length > 4000) break;

            pool.push([appendBuild(value, ...parts), resultExpected]);

            if (random(5) === 0) {
              Bitstring.toBytes(pool[random(pool.length)][0]);
            }
          }

          for (const [value, expected] of pool) {
            assertHoldsBits(value, expected);
          }
        }
      });

      it("a failed append leaves the next one growing in place", () => {
        let acc = appendBuild(Type.bitstring(""), byte(2, 1));
        acc = appendBuild(acc, byte(2, 2));

        assert.throws(() =>
          Bitstring.build([append(acc), integer(2, atomA, Type.integer(8))]),
        );

        const result = appendBuild(acc, byte(2, 3));

        assert.strictEqual(result.bytes.buffer, acc.bytes.buffer);
        assert.deepStrictEqual(
          Bitstring.toBytes(result),
          new Uint8Array([1, 2, 3]),
        );
      });
    });
  });

  describe("buildInGuard()", () => {
    const atomA = Type.atom("a");

    const segment = (type, value, size = null, unit = 1, index = 1) => [
      type,
      index,
      unit,
      false,
      value,
      size,
    ];

    const byte = Type.integer(8);

    beforeEach(() => {
      CallStack.reset();
    });

    it("returns the built bitstring", () => {
      assertBoxedStrictEqual(
        Bitstring.buildInGuard([
          segment("integer", Type.integer(1), byte),
          segment("binary", Bitstring.fromBytes([2, 3]), null, 8, 2),
        ]),
        Bitstring.fromBytes([1, 2, 3]),
      );
    });

    // One case for each check build() raises on, in the order build() makes them.
    const failures = {
      "a size that isn't an integer": [
        segment("integer", Type.integer(1), atomA),
      ],
      "a negative size": [
        segment("integer", Type.integer(1), Type.integer(-1)),
      ],
      "a size past the BEAM's limit": [
        segment("integer", Type.integer(1), Type.integer(2n ** 59n)),
      ],
      "a whole binary that isn't a bitstring": [
        segment("binary", atomA, null, 8),
      ],
      "a utf8 code point that isn't one": [
        segment("utf8", Type.integer(0xd800)),
      ],
      "an append value that isn't a bitstring": [
        segment("append", atomA, null, 8),
      ],
      "an append value that isn't whole units": [
        segment("append", Bitstring.fromBits([1, 0, 1]), null, 8),
      ],
      "a size past the browser's limit": [
        segment("integer", Type.integer(1), Type.integer(2n ** 35n + 1n)),
      ],
      "a whole binary that isn't whole units": [
        segment("binary", Bitstring.fromBits([1, 0, 1]), null, 8),
      ],
      "a sized binary that isn't a bitstring": [segment("binary", atomA, byte)],
      "a sized binary that is too short": [
        segment("binary", Bitstring.fromBytes([1]), Type.integer(2), 8),
      ],
      "a float of an invalid size": [segment("float", Type.float(1.0), byte)],
      "a float that isn't a number": [
        segment("float", atomA, Type.integer(64)),
      ],
      "an integer too big for a float": [
        segment("float", Type.integer(2n ** 1100n), Type.integer(64)),
      ],
      "an integer that isn't one": [segment("integer", atomA, byte)],
      "a utf16 code point that isn't one": [
        segment("utf16", Type.integer(0xd800)),
      ],
    };

    for (const [name, segments] of Object.entries(failures)) {
      it(`returns null for ${name}, building no error`, () => {
        const original = Interpreter.raiseBitstringConstructionError;

        Interpreter.raiseBitstringConstructionError = () => {
          throw new Error("built an error");
        };

        try {
          assert.isNull(Bitstring.buildInGuard(segments));
        } finally {
          Interpreter.raiseBitstringConstructionError = original;
        }

        assert.throws(
          () => Bitstring.build(segments),
          HologramBoxedError,
          null,
          "build() raises for the same segments",
        );
      });
    }

    it("lets a later build() raise the full error after a failure", () => {
      const segments = [segment("integer", atomA, byte)];

      Bitstring.buildInGuard(segments);

      let caught;

      try {
        Bitstring.build(segments);
      } catch (error) {
        caught = error;
      }

      assert.instanceOf(caught, HologramBoxedError);
      assertBoxedStrictEqual(caught.value, Type.atom("badarg"));

      assertBoxedStrictEqual(
        Type.mapGet(caught.stacktrace[0].errorInfo, Type.atom("cause")),
        Type.tuple([
          Type.integer(1),
          Type.atom("integer"),
          Type.atom("type"),
          atomA,
        ]),
      );
    });

    it("lets a JS error that isn't boxed escape, and resets after it", () => {
      assert.throws(
        () => Bitstring.buildInGuard([segment("binary", null, null, 8)]),
        TypeError,
      );

      assert.throws(
        () => Bitstring.build([segment("integer", atomA, byte)]),
        HologramBoxedError,
      );
    });
  });

  describe("byteCount()", () => {
    it("bitstring made from text fills its bytes", () => {
      const bitstring = Bitstring.fromText("aż");

      assert.strictEqual(Bitstring.byteCount(bitstring), 3);
      assert.deepStrictEqual(bitstring.bytes, new Uint8Array([97, 197, 188]));
    });

    it("bitstring made from bytes", () => {
      const bitstring = Bitstring.fromBytes([1, 2, 3]);
      assert.strictEqual(Bitstring.byteCount(bitstring), 3);
    });

    it("bitstring with leftover bits", () => {
      const bitstring = Bitstring.fromBytes([1, 2, 0b10100000], 3);
      assert.strictEqual(Bitstring.byteCount(bitstring), 3);
    });

    it("empty bitstring", () => {
      assert.strictEqual(Bitstring.byteCount(Bitstring.fromText("")), 0);
      assert.strictEqual(Bitstring.byteCount(Bitstring.fromBytes([])), 0);
    });

    describe("view not starting at bit 0", () => {
      const testByteCount = (bytes, bitOffset, leftoverBitCount, expected) => {
        const bitstring = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array(bytes),
          bitOffset,
          leftoverBitCount,
          hex: null,
        };

        const viewBytes = bitstring.bytes;

        assert.strictEqual(Bitstring.byteCount(bitstring), expected);
        assert.strictEqual(bitstring.bytes, viewBytes);
        assert.strictEqual(bitstring.bitOffset, bitOffset);
      };

      it("offset 1, without leftover bits, spanning 2 bytes", () => {
        testByteCount([1, 2], 1, 0, 1);
      });

      it("offset 1, with leftover bits, spanning 1 byte", () => {
        testByteCount([0xff], 1, 7, 1);
      });

      it("offset 1, with leftover bits, spanning 3 bytes", () => {
        testByteCount([1, 2, 3], 1, 3, 3);
      });

      it("offset 7, without leftover bits, spanning 3 bytes", () => {
        testByteCount([1, 2, 3], 7, 0, 2);
      });

      it("offset 7, with leftover bits, spanning 3 bytes", () => {
        testByteCount([1, 2, 3], 7, 3, 2);
      });
    });
  });

  describe("cachedText()", () => {
    it("bitstring made from text", () => {
      const bitstring = Bitstring.fromText("abc");
      assert.strictEqual(Bitstring.cachedText(bitstring), "abc");
    });

    it("bitstring made from bytes, before decoding", () => {
      const bitstring = Bitstring.fromBytes([97, 98, 99]);

      assert.isNull(Bitstring.cachedText(bitstring));
      assert.isNull(bitstring.text);
    });

    it("bitstring made from bytes, after decoding", () => {
      const bitstring = Bitstring.fromBytes([97, 98, 99]);
      Bitstring.maybeSetTextFromBytes(bitstring);

      assert.strictEqual(Bitstring.cachedText(bitstring), "abc");
    });

    it("bytes that are not valid UTF-8, after decoding", () => {
      const bitstring = Bitstring.fromBytes([255]);
      Bitstring.maybeSetTextFromBytes(bitstring);

      assert.isNull(Bitstring.cachedText(bitstring));
    });
  });

  describe("calculateBitCount()", () => {
    it("calculates bit count for bitstring with bytes and no leftover bits", () => {
      const bitstring = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([1, 2, 3]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.equal(Bitstring.calculateBitCount(bitstring), 24);
    });

    it("calculates bit count for bitstring with bytes and leftover bits", () => {
      const bitstring = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([1, 2, 224]),
        bitOffset: 0,
        leftoverBitCount: 3,
        hex: null,
      };

      assert.equal(Bitstring.calculateBitCount(bitstring), 19);
    });

    it("calculates bit count for bitstring with ASCII text", () => {
      const bitstring = {
        type: "bitstring",
        text: "abc",
        bytes: null,
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.equal(Bitstring.calculateBitCount(bitstring), 24);
    });

    it("calculates bit count for bitstring with Unicode text", () => {
      const bitstring = {
        type: "bitstring",
        text: "全息图",
        bytes: null,
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.equal(Bitstring.calculateBitCount(bitstring), 72);
    });

    it("fills the bytes of a bitstring made from text", () => {
      const bitstring = Bitstring.fromText("aż");

      assert.equal(Bitstring.calculateBitCount(bitstring), 24);
      assert.deepStrictEqual(bitstring.bytes, new Uint8Array([97, 197, 188]));
    });

    describe("view not starting at bit 0", () => {
      const testBitCount = (bytes, bitOffset, leftoverBitCount, expected) => {
        const bitstring = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array(bytes),
          bitOffset,
          leftoverBitCount,
          hex: null,
        };

        const viewBytes = bitstring.bytes;

        assert.strictEqual(Bitstring.calculateBitCount(bitstring), expected);
        assert.strictEqual(bitstring.bytes, viewBytes);
        assert.strictEqual(bitstring.bitOffset, bitOffset);
      };

      it("offset 1, without leftover bits, spanning 2 bytes", () => {
        testBitCount([1, 2], 1, 0, 8);
      });

      it("offset 1, with leftover bits, spanning 1 byte", () => {
        testBitCount([0xff], 1, 7, 7);
      });

      it("offset 1, with leftover bits, spanning 3 bytes", () => {
        testBitCount([1, 2, 3], 1, 3, 19);
      });

      it("offset 7, without leftover bits, spanning 3 bytes", () => {
        testBitCount([1, 2, 3], 7, 0, 16);
      });

      it("offset 7, with leftover bits, spanning 3 bytes", () => {
        testBitCount([1, 2, 3], 7, 3, 11);
      });
    });
  });

  describe("calculateSegmentBitCount()", () => {
    it("calculates bit count when size and unit are explicitly specified", () => {
      const segment = Type.bitstringSegment(Type.integer(123), {
        type: "integer",
        size: Type.integer(16),
        unit: 2n,
      });

      assert.equal(Bitstring.calculateSegmentBitCount(segment), 32);
    });

    it("calculates bit count when size and unit are not specified", () => {
      const segment = Type.bitstringSegment(Type.integer(123), {
        type: "integer",
      });

      assert.equal(Bitstring.calculateSegmentBitCount(segment), 8);
    });

    it("returns null when segment size can't be determined", () => {
      const value = Type.bitstring("hello");

      // This will cause resolveSegmentSize() to return null
      const segment = Type.bitstringSegment(value, {
        type: "bitstring",
      });

      assert.equal(Bitstring.calculateSegmentBitCount(segment), null);
    });
  });

  it("calculateTextByteCount()", () => {
    assert.equal(Bitstring.calculateTextByteCount("全息图"), 9);
  });

  describe("compare()", () => {
    describe("text-based comparison fast path", () => {
      it("returns 0 for identical text with no leftover bits", () => {
        const bitstring1 = Type.bitstring("hello");
        const bitstring2 = Type.bitstring("hello");
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 0);
      });

      it("falls through to byte comparison for different text", () => {
        const bitstring1 = Type.bitstring("abc");
        const bitstring2 = Type.bitstring("abd");
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });

      it("falls through when one bitstring has no text yet", () => {
        const bitstring1 = Type.bitstring("abc");
        const bitstring2 = Bitstring.fromBytes([97, 98, 99]); // "abc" in bytes
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 0);
      });

      it("tells a decoded binary starting with a byte order mark from the text without it", () => {
        const bitstring1 = Bitstring.fromBytes([0xef, 0xbb, 0xbf, 97]);
        Bitstring.toText(bitstring1);

        const bitstring2 = Type.bitstring("a");
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 1);
      });

      it("handles Unicode text comparison", () => {
        const bitstring1 = Type.bitstring("全"); // Unicode character
        const bitstring2 = Type.bitstring("息"); // Different Unicode character
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });

      it("falls through when both decoded as not text", () => {
        const bitstring1 = Bitstring.fromBytes([0xff]);
        Bitstring.maybeSetTextFromBytes(bitstring1);

        const bitstring2 = Bitstring.fromBytes([0xfe]);
        Bitstring.maybeSetTextFromBytes(bitstring2);

        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 1);
      });

      it("falls through when both decoded as not text and lengths differ", () => {
        const bitstring1 = Bitstring.fromBytes([0xff]);
        Bitstring.maybeSetTextFromBytes(bitstring1);

        const bitstring2 = Bitstring.fromBytes([0xff, 0x00, 0xff, 0x00]);
        Bitstring.maybeSetTextFromBytes(bitstring2);

        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });
    });

    describe("byte-aligned comparison (no leftover bits)", () => {
      it("returns 0 for equal byte arrays", () => {
        const bitstring1 = Bitstring.fromBytes([1, 2, 3]);
        const bitstring2 = Bitstring.fromBytes([1, 2, 3]);
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 0);
      });

      it("returns -1 when first byte is smaller", () => {
        const bitstring1 = Bitstring.fromBytes([1, 2, 3]);
        const bitstring2 = Bitstring.fromBytes([2, 2, 3]);
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });

      it("returns 1 when first byte is larger", () => {
        const bitstring1 = Bitstring.fromBytes([2, 2, 3]);
        const bitstring2 = Bitstring.fromBytes([1, 2, 3]);
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 1);
      });

      it("returns -1 when second byte is smaller", () => {
        const bitstring1 = Bitstring.fromBytes([1, 1, 3]);
        const bitstring2 = Bitstring.fromBytes([1, 2, 3]);
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });

      it("returns 1 when second byte is larger", () => {
        const bitstring1 = Bitstring.fromBytes([1, 3, 3]);
        const bitstring2 = Bitstring.fromBytes([1, 2, 3]);
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 1);
      });

      it("returns -1 when first bitstring is shorter", () => {
        const bitstring1 = Bitstring.fromBytes([1, 2]);
        const bitstring2 = Bitstring.fromBytes([1, 2, 3]);
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });

      it("returns 1 when first bitstring is longer", () => {
        const bitstring1 = Bitstring.fromBytes([1, 2, 3]);
        const bitstring2 = Bitstring.fromBytes([1, 2]);
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 1);
      });

      it("handles empty bitstrings", () => {
        const bitstring1 = Bitstring.fromBytes([]);
        const bitstring2 = Bitstring.fromBytes([]);
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 0);
      });

      it("handles empty vs non-empty", () => {
        const bitstring1 = Bitstring.fromBytes([]);
        const bitstring2 = Bitstring.fromBytes([1]);
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });

      it("optimizes comparison with unrolled loop for longer arrays", () => {
        // Test with array longer than 4 bytes to trigger unrolled loop
        const bitstring1 = Bitstring.fromBytes([1, 2, 3, 4, 5, 6, 7, 8]);
        const bitstring2 = Bitstring.fromBytes([1, 2, 3, 4, 5, 6, 7, 9]);
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });

      it("compares byte arrays with unrolled loop optimization - first chunk differs", () => {
        const bitstring1 = Bitstring.fromBytes([1, 2, 3, 4, 5]);
        const bitstring2 = Bitstring.fromBytes([1, 2, 2, 4, 5]); // third byte differs
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 1);
      });
    });

    describe("leftover bits comparison", () => {
      it("compares bitstrings where first has no leftover bits, second has leftover bits", () => {
        const bitstring1 = Bitstring.fromBytes([1, 2]); // 2 complete bytes, no leftover

        const bitstring2 = Type.bitstring([
          1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0,
        ]); // 2 complete bytes + 2 leftover bits

        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });

      it("compares bitstrings where first has leftover bits, second has no leftover bits", () => {
        const bitstring1 = Type.bitstring([
          1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0,
        ]); // 2 complete bytes + 2 leftover bits

        const bitstring2 = Bitstring.fromBytes([1, 2]); // 2 complete bytes, no leftover

        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 1);
      });

      it("compares bitstrings with same number of complete bytes and different leftover bits", () => {
        const bitstring1 = Type.bitstring([1, 0, 0, 0, 0, 0, 0, 0, 1, 1]); // 1 complete byte + 2 leftover bits (11xx xxxx)
        const bitstring2 = Type.bitstring([1, 0, 0, 0, 0, 0, 0, 0, 1, 0]); // 1 complete byte + 2 leftover bits (10xx xxxx)
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 1);
      });

      it("compares bitstrings with same leftover bit values but different counts", () => {
        const bitstring1 = Type.bitstring([1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1]); // 1 complete byte + 3 leftover bits
        const bitstring2 = Type.bitstring([1, 0, 0, 0, 0, 0, 0, 0, 1, 0]); // 1 complete byte + 2 leftover bits
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 1);
      });

      it("returns 0 for bitstrings with identical leftover bits", () => {
        const bitstring1 = Type.bitstring([1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1]); // 1 complete byte + 3 leftover bits
        const bitstring2 = Type.bitstring([1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1]); // 1 complete byte + 3 leftover bits
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 0);
      });
    });

    describe("different complete byte counts with leftover bits", () => {
      it("compares when first has more complete bytes and second has leftover bits", () => {
        const bitstring1 = Bitstring.fromBytes([1, 2, 3]); // 3 complete bytes

        const bitstring2 = Type.bitstring([
          1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0,
        ]); // 2 complete bytes + leftover

        const result = Bitstring.compare(bitstring1, bitstring2);

        // Should compare byte 3 (value 3) with leftover bits of second bitstring
        // Second bitstring's leftover bits: 10 (which is 128 when left-aligned)
        assert.equal(result, -1); // 3 < 128
      });

      it("compares when second has more complete bytes and first has leftover bits", () => {
        const bitstring1 = Type.bitstring([
          1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0,
        ]); // 2 complete bytes + leftover

        const bitstring2 = Bitstring.fromBytes([1, 2, 3]); // 3 complete bytes

        const result = Bitstring.compare(bitstring1, bitstring2);

        // Should compare leftover bits of first bitstring with byte 3 (value 3)
        // First bitstring's leftover bits: 10 (which is 128 when left-aligned)
        assert.equal(result, 1); // 128 > 3
      });

      it("handles case where longer bitstring byte equals shorter leftover bits", () => {
        // Create a bitstring where the next byte from longer equals the leftover masked bits from shorter
        const bitstring1 = Type.bitstring([
          1, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0,
        ]); // bytes: [1, 192], leftover: 0

        const bitstring2 = Type.bitstring([1, 0, 0, 0, 0, 0, 0, 0, 1, 1]); // bytes: [1, 192], leftover: 2

        const result = Bitstring.compare(bitstring1, bitstring2);

        // First has more complete bytes, second has leftover
        // Next byte from first (192) should equal leftover masked bits from second (11xx xxxx = 192)
        // Since they're equal up to leftover bits, longer one wins
        assert.equal(result, 1);
      });

      it("compares when shorter has no leftover bits", () => {
        const bitstring1 = Bitstring.fromBytes([1, 2]); // 2 complete bytes, no leftover
        const bitstring2 = Bitstring.fromBytes([1, 2, 3]); // 3 complete bytes
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });
    });

    describe("edge cases", () => {
      it("handles single bit comparison", () => {
        const bitstring1 = Type.bitstring([1]); // single bit: 1
        const bitstring2 = Type.bitstring([0]); // single bit: 0
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, 1);
      });

      it("handles comparison with large byte values", () => {
        const bitstring1 = Bitstring.fromBytes([255, 254]);
        const bitstring2 = Bitstring.fromBytes([255, 255]);
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });

      it("handles text vs bytes comparison", () => {
        const bitstring1 = Type.bitstring("A"); // ASCII 65
        const bitstring2 = Bitstring.fromBytes([66]); // ASCII 66 ("B")
        const result = Bitstring.compare(bitstring1, bitstring2);

        assert.equal(result, -1);
      });
    });

    it("view not starting at bit 0", () => {
      const view = bitstringView([0xab, 0xf8], 3, 5);

      assert.strictEqual(
        Bitstring.compare(view, Bitstring.fromBytes([0xab, 0xf8], 5)),
        0,
      );

      assert.strictEqual(
        Bitstring.compare(view, Bitstring.fromBytes([0xac], 0)),
        -1,
      );
    });
  });

  describe("concat()", () => {
    it("handles empty array of bitstrings", () => {
      const result = Bitstring.concat([]);

      const expected = {
        type: "bitstring",
        text: "",
        bytes: null,
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("returns the single bitstring when the bitstrings array length is 1", () => {
      const bitstring = Bitstring.fromText("abc");
      const result = Bitstring.concat([bitstring]);

      assert.strictEqual(result, bitstring);
    });

    it("concatenates text-only bitstrings", () => {
      const bs1 = Bitstring.fromText("Hello");
      const bs2 = Bitstring.fromText(" ");
      const bs3 = Bitstring.fromText("World");

      const result = Bitstring.concat([bs1, bs2, bs3]);

      const expected = {
        type: "bitstring",
        text: "Hello World",
        bytes: null,
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("joins the bits of bitstrings with leftover bits whose text was already read", () => {
      const bs1 = Bitstring.fromBytes([0x40], 4);
      const bs2 = Bitstring.fromBytes([0x40], 4);

      assert.equal(Bitstring.toText(bs1), "@");
      assert.equal(Bitstring.toText(bs2), "@");

      const result = Bitstring.concat([bs1, bs2]);

      assert.deepStrictEqual(result, Bitstring.fromBytes([0x44]));
    });

    it("joins the bits of a text and a bitstring with leftover bits whose text was already read", () => {
      const bs1 = Bitstring.fromText("a");
      const bs2 = Bitstring.fromBytes([0x40], 4);

      assert.equal(Bitstring.toText(bs2), "@");

      const result = Bitstring.concat([bs1, bs2]);

      assert.deepStrictEqual(result, Bitstring.fromBytes([97, 0x40], 4));
    });

    it("keeps the byte order mark of a bitstring whose text was decoded from its bytes", () => {
      const bs1 = Bitstring.fromBytes([0xef, 0xbb, 0xbf, 97]);
      Bitstring.maybeSetTextFromBytes(bs1);

      const bs2 = Bitstring.fromText("b");

      const result = Bitstring.concat([bs1, bs2]);
      Bitstring.maybeSetBytesFromText(result);

      assert.deepStrictEqual(
        Bitstring.toBytes(result),
        new Uint8Array([0xef, 0xbb, 0xbf, 97, 98]),
      );
    });

    it("keeps the byte order mark of a bitstring built from text starting with it", () => {
      const bs1 = Bitstring.fromText("\uFEFFa");
      const bs2 = Bitstring.fromText("b");

      const result = Bitstring.concat([bs1, bs2]);

      assert.equal(Bitstring.toText(result), "\uFEFFab");

      assert.deepStrictEqual(
        Bitstring.toBytes(result),
        new Uint8Array([0xef, 0xbb, 0xbf, 97, 98]),
      );
    });

    describe("lone surrogates", () => {
      const expectedBytes = new Uint8Array([
        0xef, 0xbf, 0xbd, 0xef, 0xbf, 0xbd,
      ]);

      let high, low;

      beforeEach(() => {
        high = Bitstring.fromText("\uD83D");
        low = Bitstring.fromText("\uDE00");
      });

      it("doesn't join two halves of a surrogate pair", () => {
        const result = Bitstring.concat([high, low]);

        assert.equal(result.text, "\uFFFD\uFFFD");
        assert.deepStrictEqual(Bitstring.toBytes(result), expectedBytes);
      });

      it("doesn't join two halves with an empty string between them", () => {
        const result = Bitstring.concat([high, Bitstring.fromText(""), low]);

        assert.deepStrictEqual(Bitstring.toBytes(result), expectedBytes);
      });

      it("doesn't join two halves when the bytes of one were made first", () => {
        Bitstring.maybeSetBytesFromText(high);

        const result = Bitstring.concat([high, low]);

        assert.deepStrictEqual(Bitstring.toBytes(result), expectedBytes);
      });

      it("doesn't join two halves when the bytes of both were made first", () => {
        Bitstring.maybeSetBytesFromText(high);
        Bitstring.maybeSetBytesFromText(low);

        const result = Bitstring.concat([high, low]);

        assert.deepStrictEqual(Bitstring.toBytes(result), expectedBytes);
      });
    });

    it("skips empty bitstrings with no bits", () => {
      const bs1 = Bitstring.fromBytes([1, 2]);
      const bs2 = Bitstring.fromBytes([]);
      const bs3 = Bitstring.fromBytes([3, 4]);

      const result = Bitstring.concat([bs1, bs2, bs3]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([1, 2, 3, 4]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("concatenates byte-aligned bitstrings with no leftover bits", () => {
      const bs1 = Bitstring.fromBytes([1, 2, 3]);
      const bs2 = Bitstring.fromBytes([4, 5]);
      const bs3 = Bitstring.fromBytes([6]);

      const result = Bitstring.concat([bs1, bs2, bs3]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([1, 2, 3, 4, 5, 6]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("converts text bitstring to bytes when concatenating with byte bitstring without leftover bits", () => {
      const bs1 = Bitstring.fromText("ab");
      const bs2 = Bitstring.fromBytes([99, 100]); // "cd" in ASCII

      const result = Bitstring.concat([bs1, bs2]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([97, 98, 99, 100]), // "abcd" in ASCII
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("converts text bitstring to bytes when concatenating with byte bitstring with leftover bits", () => {
      const bs1 = Bitstring.fromText("ab");

      const bs2 = Bitstring.fromBytes([99, 255]);
      bs2.leftoverBitCount = 3;

      const result = Bitstring.concat([bs1, bs2]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([97, 98, 99, 224]),
        bitOffset: 0,
        leftoverBitCount: 3,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("concatenates binary that isn't valid UTF-8, text already read, with text bitstring", () => {
      const bs1 = Bitstring.fromBytes([255, 254]);
      Bitstring.maybeSetTextFromBytes(bs1);
      assert.isFalse(bs1.text);

      const bs2 = Bitstring.fromText("a");

      const result = Bitstring.concat([bs1, bs2]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([255, 254, 97]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    describe("handles bitstrings with leftover bits", () => {
      it("when leftover bits are in the first single-byte bitstring", () => {
        // 10101 (5 bits)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xa8]), // 10101000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 10111011 (full byte)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xbb]), // 10111011
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 11001100 (full byte)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xcc]), // 11001100
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3]);

        // Expected: 10101101 11011110 01100000
        // Which is: [0xAD, 0xDE, 0x60] with 5 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xad, 0xde, 0x60]),
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when leftover bits are in the first multi-byte bitstring", () => {
        // 10101010, 10111 (5 bits in the second byte)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xb8]), // 10101010, 10111000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 11001100, 11011101 (full bytes)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xcc, 0xdd]), // 11001100, 11011101
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 11101110, 11111111 (full bytes)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xee, 0xff]), // 11101110, 11111111
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3]);

        // Expected: 10101010, 10111110, 01100110, 11101111, 01110111, 11111000
        // Which is: [0xAA, 0xBE, 0x66, 0xEF, 0x77, 0xF8] with 5 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xbe, 0x66, 0xef, 0x77, 0xf8]),
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when leftover bits are in the middle single-byte bitstring", () => {
        // 10101010 (full byte)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa]), // 10101010
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 10111 (5 bits)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xb8]), // 10111000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 11001100 (full byte)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xcc]), // 11001100
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3]);

        // Expected: 10101010 10111110 01100000
        // Which is: [0xAA, 0xBE, 0x60] with 5 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xbe, 0x60]),
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when leftover bits are in the middle multi-byte bitstring", () => {
        // 10101010, 10111011 (full bytes)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xbb]), // 10101010, 10111011
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 11001100, 11011 (5 bits in the second byte)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xcc, 0xd8]), // 11001100, 11011000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 11101110, 11111111 (full bytes)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xee, 0xff]), // 11101110, 11111111
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3]);

        // Expected: 10101010, 10111011, 11001100, 11011111, 01110111, 11111000
        // Which is: [0xaa, 0xbb, 0xcc, 0xdf, 0x77, 0xf8] with 5 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdf, 0x77, 0xf8]),
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when leftover bits are in the last single-byte bitstring", () => {
        // 10101010 (full byte)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa]), // 10101010
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 10111011 (full byte)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xbb]), // 10111011
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 11001 (5 bits)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xc8]), // 11001000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3]);

        // Expected: 10101010, 10111011, 11001000
        // Which is: [0xAA, 0xBB, 0xC8] with 5 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xbb, 0xc8]),
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when leftover bits are in the last multi-byte bitstring", () => {
        // 10101010, 10111011 (full bytes)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xbb]), // 10101010, 10111011
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 11001100, 11011101 (full bytes)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xcc, 0xdd]), // 11001100, 11011101
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 11101110, 11111 (5 bits in the second byte)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xee, 0xf8]), // 11101110, 11111000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3]);

        // Expected: 10101010, 10111011, 11001100, 11011101, 11101110, 11111000
        // Which is: [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xF8] with 5 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xf8]),
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when all single-byte bitstrings have leftover bits", () => {
        // 10101 (5 bits)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xa8]), // 10101000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 1101 (4 bits)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xd0]), // 11010000
          bitOffset: 0,
          leftoverBitCount: 4,
          hex: null,
        };

        // 111 (3 bits)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xe0]), // 11100000
          bitOffset: 0,
          leftoverBitCount: 3,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3]);

        // Expected: 10101110, 11110000
        // Which is: [0xAE, 0xF0] with 4 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xae, 0xf0]),
          bitOffset: 0,
          leftoverBitCount: 4,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when all multi-byte bitstrings have leftover bits", () => {
        // 10101010, 10101 (5 bits in the second byte)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xa8]), // 10101010, 10101000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 10111011, 1101 (4 bits in the second byte)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xbb, 0xd0]), // 10111011, 11010000
          bitOffset: 0,
          leftoverBitCount: 4,
          hex: null,
        };

        // 11001100, 111 (3 bits in the second byte)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xcc, 0xe0]), // 11001100, 11100000
          bitOffset: 0,
          leftoverBitCount: 3,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3]);

        // Expected: 10101010, 10101101, 11011110, 11100110 01110000
        // Which is: [0xAA, 0xAD, 0xDE, 0xE6, 0x70] with 4 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xad, 0xde, 0xe6, 0x70]),
          bitOffset: 0,
          leftoverBitCount: 4,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when leftover bits are in the first and the one before last single-byte bitstring", () => {
        // 10101 (5 bits)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xa8]), // 10101000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 10111011 (full byte)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xbb]), // 10111011
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 11001 (5 bits)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xc8]), // 11001000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 11011101 (full byte)
        const bs4 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xdd]), // 11011101
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3, bs4]);

        // Expected: 10101101, 11011110, 01110111, 01000000
        // Which is: [0xAD, 0xDE, 0x77, 0x40] with 2 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xad, 0xde, 0x77, 0x40]),
          bitOffset: 0,
          leftoverBitCount: 2,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when leftover bits are in the first and the one before last multi-byte bitstring", () => {
        // 10101010, 10111 (5 bits in the second byte)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xb8]), // 10101010, 10111000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 11001100, 11011101 (full bytes)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xcc, 0xdd]), // 11001100, 11011101
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 11101110, 11111 (5 bits in the second byte)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xee, 0xf8]), // 11101110, 11111000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 10001000, 10011001 (full bytes)
        const bs4 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0x88, 0x99]), // 10001000, 10011001
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3, bs4]);

        // Expected: 10101010, 10111110, 01100110, 11101111, 01110111, 11100010, 00100110, 01000000
        // Which is: [0xAA, 0xBE, 0x66, 0xEF, 0x77, 0xE2, 0x26, 0x40] with 2 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([
            0xaa, 0xbe, 0x66, 0xef, 0x77, 0xe2, 0x26, 0x40,
          ]),
          bitOffset: 0,
          leftoverBitCount: 2,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when leftover bits are in the second and last single-byte bitstring", () => {
        // 10101010 (full byte)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa]), // 10101010
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 10111 (5 bits)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xb8]), // 10111000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 11001100 (full byte)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xcc]), // 11001100
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 11011 (5 bits)
        const bs4 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xd8]), // 11011000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3, bs4]);

        // Expected: 10101010, 10111110, 01100110, 11000000
        // Which is: [0xAA, 0xBE, 0x66, 0xC0] with 2 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xbe, 0x66, 0xc0]),
          bitOffset: 0,
          leftoverBitCount: 2,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when leftover bits are in the second and last multi-byte bitstring", () => {
        // 10101010, 10111011 (full bytes)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xbb]), // 10101010, 10111011
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 11001100, 11011 (5 bits in the second byte)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xcc, 0xd8]), // 11001100, 11011000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        // 11101110, 11111111 (full bytes)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xee, 0xff]), // 11101110, 11111111
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        // 10001000, 10011 (5 bits in the second byte)
        const bs4 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0x88, 0x98]), // 10001000, 10011000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3, bs4]);

        // Expected: 10101010, 10111011 11001100, 11011111, 01110111, 11111100, 01000100, 11000000
        // Which is: [0xAA, 0xBB, 0xCC, 0xDF, 0x77, 0xFC, 0x44, 0xC0] with 2 bits in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([
            0xaa, 0xbb, 0xcc, 0xdf, 0x77, 0xfc, 0x44, 0xc0,
          ]),
          bitOffset: 0,
          leftoverBitCount: 2,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("when the number of result bytes is smaller than the number of bitstrings", () => {
        // 1 (1 bit)
        const bs1 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0x80]), // 10000000
          bitOffset: 0,
          leftoverBitCount: 1,
          hex: null,
        };

        // 101 (3 bits)
        const bs2 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xa0]), // 10100000
          bitOffset: 0,
          leftoverBitCount: 3,
          hex: null,
        };

        // 10101 (5 bits)
        const bs3 = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xa8]), // 10101000
          bitOffset: 0,
          leftoverBitCount: 5,
          hex: null,
        };

        const result = Bitstring.concat([bs1, bs2, bs3]);

        // Expected: 11011010, 10000000
        // Which is: [0xDA, 0x80] with 1 bit in the last byte
        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xda, 0x80]),
          bitOffset: 0,
          leftoverBitCount: 1,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });
    });

    describe("views not starting at bit 0", () => {
      it("without leftover bits", () => {
        const result = Bitstring.concat([
          bitstringView([0xab], 3),
          bitstringView([0xcd, 0xef], 5),
        ]);

        assertSameBits(result, Bitstring.fromBytes([0xab, 0xcd, 0xef]));
      });

      it("with leftover bits", () => {
        const result = Bitstring.concat([
          bitstringView([0xab, 0xf8], 3, 5),
          bitstringView([0x01], 6),
        ]);

        const expected = Bitstring.concat([
          Bitstring.fromBytes([0xab, 0xf8], 5),
          Bitstring.fromBytes([0x01]),
        ]);

        assertSameBits(result, expected);
      });
    });
  });

  describe("decodeJoinedText()", () => {
    const join = (...chunks) =>
      Bitstring.decodeJoinedText(
        chunks
          .map((bytes) => Bitstring.toJoinableText(Bitstring.fromBytes(bytes)))
          .join(""),
      );

    it("valid text", () => {
      assert.equal(Bitstring.decodeJoinedText("aé😀"), "aé😀");
    });

    it("invalid byte between valid texts", () => {
      assert.equal(join([97], [0xff], [98]), "a\uFFFDb");
    });

    it("character split between two binaries", () => {
      assert.equal(join([97, 0xc3], [0xa9, 98]), "aéb");
    });

    it("character split between four binaries", () => {
      assert.equal(join([0xf0], [0x9f], [0x98], [0x80]), "😀");
    });

    it("halves that don't fit together", () => {
      assert.equal(join([0xe2, 0x82], [0xc3]), "\uFFFD\uFFFD");
    });

    it("invalid byte next to a surrogate pair", () => {
      const emoji = [0xf0, 0x9f, 0x98, 0x80];

      assert.equal(join(emoji, [0xff], emoji), "😀\uFFFD😀");
    });

    it("split byte order mark", () => {
      assert.equal(join([0xef, 0xbb], [0xbf, 97]), "\uFEFFa");
    });
  });

  describe("decodeSegmentChunk()", () => {
    describe("binary segment type", () => {
      it("returns the chunk unchanged", () => {
        const chunk = Type.bitstring("abc");

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "binary",
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.strictEqual(result, chunk);
      });
    });

    describe("bitstring segment type", () => {
      it("returns the chunk unchanged", () => {
        const chunk = Type.bitstring("abc");

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "bitstring",
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.strictEqual(result, chunk);
      });
    });

    describe("float segment type", () => {
      it("decodes a float with default big-endian modifier", () => {
        const chunk = Bitstring.fromBytes([64, 94, 221, 47, 26, 159, 190, 119]);

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.float(123.456));
      });

      it("decodes a float with explicit big-endian modifier", () => {
        const chunk = Bitstring.fromBytes([64, 94, 221, 47, 26, 159, 190, 119]);

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          endianness: "big",
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.float(123.456));
      });

      it("decodes a float with little-endian modifier", () => {
        const chunk = Bitstring.fromBytes([119, 190, 159, 26, 47, 221, 94, 64]);

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          endianness: "little",
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.float(123.456));
      });

      it("gives null for NaN bits", () => {
        const chunk = Bitstring.fromBytes([0x7f, 0xf8, 0, 0, 0, 0, 0, 0]);

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.isNull(result);
      });
    });

    describe("integer segment type", () => {
      it("decodes an integer with default (signedness and endianness) modifiers", () => {
        const chunk = Bitstring.fromBytes([0xaa, 0xbb]);

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "integer",
          size: Type.integer(16n),
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.integer(43707n));
      });

      it("decodes an integer with unsigned and big-endian modifiers", () => {
        const chunk = Bitstring.fromBytes([0xaa, 0xbb]);

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "integer",
          size: Type.integer(16n),
          signedness: "unsigned",
          endianness: "big",
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.integer(43707n));
      });

      it("decodes an integer with unsigned and little-endian modifiers", () => {
        const chunk = Bitstring.fromBytes([0xaa, 0xbb]);

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "integer",
          size: Type.integer(16n),
          signedness: "unsigned",
          endianness: "little",
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.integer(48042n));
      });

      it("decodes an integer with signed and big-endian modifiers", () => {
        const chunk = Bitstring.fromBytes([0xaa, 0xbb]);

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "integer",
          size: Type.integer(16n),
          signedness: "signed",
          endianness: "big",
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.integer(-21829n));
      });

      it("decodes an integer with signed and little-endian modifiers", () => {
        const chunk = Bitstring.fromBytes([0xaa, 0xbb]);

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "integer",
          size: Type.integer(16n),
          signedness: "signed",
          endianness: "little",
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.integer(-17494n));
      });

      it("decodes the largest integer the BEAM holds", () => {
        const chunk = Bitstring.fromBytes(new Uint8Array(524_280).fill(0xff));

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "integer",
          size: Type.integer(4_194_240),
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        // isTrue keeps the huge integer out of the failure message.
        assert.isTrue(Type.integerToBigInt(result) === (1n << 4_194_240n) - 1n);
      });

      it("gives null for a value too big for the BEAM", () => {
        const chunk = Bitstring.fromBytes(
          new Uint8Array(524_281).fill(0xff),
          1,
        );

        const segment = Type.bitstringSegment(Type.variablePattern("value"), {
          type: "integer",
          size: Type.integer(4_194_241),
        });

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.isTrue(result === null);
      });
    });

    describe("utf8 segment type", () => {
      const segment = Type.bitstringSegment(Type.variablePattern("value"), {
        type: "utf8",
      });

      it("decodes a 1-byte sequence", () => {
        const chunk = Bitstring.fromBytes([0x61]);

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.integer(0x61));
      });

      it("decodes a 2-byte sequence", () => {
        const chunk = Bitstring.fromBytes([0xc5, 0xbc]);

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.integer(0x17c));
      });

      it("decodes a 3-byte sequence", () => {
        const chunk = Bitstring.fromBytes([0xe2, 0x82, 0xac]);

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.integer(0x20ac));
      });

      it("decodes a 4-byte sequence", () => {
        const chunk = Bitstring.fromBytes([0xf0, 0x9f, 0x98, 0x80]);

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.integer(0x1f600));
      });

      it("decodes a byte order mark taken after a byte", () => {
        const bitstring = Bitstring.fromBytes([0x61, 0xef, 0xbb, 0xbf]);
        const chunk = Bitstring.takeChunk(bitstring, 8, 24);

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.integer(65279));
      });

      it("view not starting at bit 0", () => {
        const chunk = bitstringView([0xc5, 0xbc], 2);

        const result = Bitstring.decodeSegmentChunk(segment, chunk);

        assert.deepStrictEqual(result, Type.integer(0x17c));
      });
    });

    it("raises error if the used type modifier is not yet implemented in Hologram", () => {
      const chunk = Bitstring.fromBytes([0, 97]);

      const segment = Type.bitstringSegment(Type.variablePattern("value"), {
        type: "utf16",
      });

      const expectedMessage =
        "utf16 segment type modifier is not yet implemented in Hologram";

      assert.throw(
        () => Bitstring.decodeSegmentChunk(segment, chunk),
        HologramInterpreterError,
        expectedMessage,
      );
    });
  });

  describe("decodeUtf8CodePoint()", () => {
    it("decodes 1-byte UTF-8 sequence (ASCII)", () => {
      // 'A' = 0x41 = U+0041
      const bytes = new Uint8Array([0x41]);

      const result = Bitstring.decodeUtf8CodePoint(bytes, 0, 1);

      assert.equal(result, 0x41);
    });

    it("decodes 2-byte UTF-8 sequence", () => {
      // '£' = 0xC2 0xA3 = U+00A3 (pound sign)
      const bytes = new Uint8Array([0xc2, 0xa3]);

      const result = Bitstring.decodeUtf8CodePoint(bytes, 0, 2);

      assert.equal(result, 0xa3);
    });

    it("decodes 3-byte UTF-8 sequence", () => {
      // '€' = 0xE2 0x82 0xAC = U+20AC (euro sign)
      const bytes = new Uint8Array([0xe2, 0x82, 0xac]);

      const result = Bitstring.decodeUtf8CodePoint(bytes, 0, 3);

      assert.equal(result, 0x20ac);
    });

    it("decodes 4-byte UTF-8 sequence", () => {
      // '𐍈' = 0xF0 0x90 0x8D 0x88 = U+10348 (Gothic letter hwair)
      const bytes = new Uint8Array([0xf0, 0x90, 0x8d, 0x88]);

      const result = Bitstring.decodeUtf8CodePoint(bytes, 0, 4);

      assert.equal(result, 0x10348);
    });

    it("decodes from non-zero start position", () => {
      // Test decoding '£' starting at position 2
      const bytes = new Uint8Array([0x41, 0x42, 0xc2, 0xa3]);

      const result = Bitstring.decodeUtf8CodePoint(bytes, 2, 2);

      assert.equal(result, 0xa3);
    });
  });

  describe("encodeMapKey()", () => {
    it("binary that is not a valid string", () => {
      const bitstring = Bitstring.fromBytes([255]);
      const result = Bitstring.encodeMapKey(bitstring);

      assert.equal(result, "b0ff");
    });

    it("bitstring with leftover bits", () => {
      const bitstring = Bitstring.fromBytes([1, 52, 103]);
      bitstring.leftoverBitCount = 5;

      const result = Bitstring.encodeMapKey(bitstring);

      assert.equal(result, "b5013460");
    });

    it("view not starting at bit 0 that is not a valid string", () => {
      const result = Bitstring.encodeMapKey(bitstringView([0xab, 0xf8], 3, 5));

      assert.equal(result, "b5abf8");
    });

    it("view not starting at bit 0 that is a valid string", () => {
      const result = Bitstring.encodeMapKey(bitstringView([97], 3));

      assert.equal(result, "s1:a");
    });

    it("string", () => {
      const bitstring = Type.bitstring("Hologram");
      const result = Bitstring.encodeMapKey(bitstring);

      assert.equal(result, "s8:Hologram");
    });

    it("string, beyond ASCII", () => {
      const bitstring = Type.bitstring("zażółć 🎉");
      const result = Bitstring.encodeMapKey(bitstring);

      assert.equal(result, "s9:zażółć 🎉");
    });

    it("string, built from bytes", () => {
      const bitstring = Bitstring.fromBytes([72, 111, 108, 111]);
      const result = Bitstring.encodeMapKey(bitstring);

      assert.equal(result, "s4:Holo");
    });

    it("string, empty", () => {
      const bitstring = Type.bitstring("");
      const result = Bitstring.encodeMapKey(bitstring);

      assert.equal(result, "s0:");
    });

    it("string holding commas, parentheses and a colon", () => {
      const bitstring = Type.bitstring("a,sb),s1:c");
      const result = Bitstring.encodeMapKey(bitstring);

      assert.equal(result, "s10:a,sb),s1:c");
    });

    // Half of a surrogate pair is not valid text in any encoding, so the string holds U+FFFD in its
    // place.
    it("string holding a lone surrogate", () => {
      const bitstring = Type.bitstring("a\uD800b");
      const result = Bitstring.encodeMapKey(bitstring);

      assert.equal(result, "s3:a\uFFFDb");
    });

    it("string starting with a byte order mark", () => {
      const bitstring = Type.bitstring("\uFEFFA");
      const result = Bitstring.encodeMapKey(bitstring);

      assert.equal(result, "s2:\uFEFFA");
    });

    // The text taken from the bytes keeps the mark, which is data in a binary.
    it("string starting with a byte order mark, built from bytes", () => {
      const bitstring = Bitstring.fromBytes([0xef, 0xbb, 0xbf, 0x41]);
      const result = Bitstring.encodeMapKey(bitstring);

      assert.equal(result, "s2:\uFEFFA");
    });
  });

  describe("findSegmentFailure()", () => {
    it("valid segment", () => {
      const segment = Type.bitstringSegment(Type.integer(1), {type: "integer"});

      assert.isNull(Bitstring.findSegmentFailure(segment));
    });

    it("failing segment", () => {
      const segment = Type.bitstringSegment(Type.float(1.5), {type: "integer"});

      assert.deepStrictEqual(Bitstring.findSegmentFailure(segment), {
        reason: "badarg",
        segmentType: "integer",
        tag: "type",
        value: Type.float(1.5),
      });
    });

    it("float segment with an atom size", () => {
      const segment = Type.bitstringSegment(Type.float(1.5), {
        type: "float",
        size: Type.atom("a"),
      });

      assert.deepStrictEqual(Bitstring.findSegmentFailure(segment), {
        reason: "badarg",
        segmentType: "float",
        tag: "size",
        value: Type.atom("a"),
      });
    });

    it("size too large", () => {
      const segment = Type.bitstringSegment(Type.integer(1), {
        type: "integer",
        size: Type.integer(1n << 59n),
      });

      assert.deepStrictEqual(Bitstring.findSegmentFailure(segment), {
        reason: "system_limit",
        segmentType: "integer",
        tag: "size",
        value: Type.integer(1n << 59n),
      });
    });
  });

  describe("fromBits()", () => {
    it("empty", () => {
      const result = Bitstring.fromBits([]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array(0),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("single byte, byte-aligned", () => {
      const result = Bitstring.fromBits([1, 0, 1, 0, 1, 0, 1, 0]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([170]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("single byte, not byte-aligned", () => {
      const result = Bitstring.fromBits([1, 0, 1, 0]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([160]),
        bitOffset: 0,
        leftoverBitCount: 4,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("multiple bytes, byte-aligned", () => {
      // prettier-ignore
      const result = Bitstring.fromBits([
        1, 0, 1, 0, 1, 0, 1, 0,
        0, 1, 0, 1, 0, 1, 0, 1
      ]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([170, 85]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("multiple bytes, not byte-aligned", () => {
      // prettier-ignore
      const result = Bitstring.fromBits([
        1, 0, 1, 0, 1, 0, 1, 0,
        0, 1, 0, 1, 0, 1, 0, 1,
        1, 0, 1, 0
      ]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([170, 85, 160]),
        bitOffset: 0,
        leftoverBitCount: 4,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("fromBytes()", () => {
    it("creates bitstring from Uint8Array", () => {
      const bytes = new Uint8Array([1, 2, 3]);
      const result = Bitstring.fromBytes(bytes);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: bytes,
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
      assert.strictEqual(result.bytes, bytes);
    });

    it("creates bitstring from regular array", () => {
      const bytes = [1, 2, 3];
      const result = Bitstring.fromBytes(bytes);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([1, 2, 3]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("handles empty array", () => {
      const result = Bitstring.fromBytes([]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("creates bitstring with leftover bits", () => {
      const result = Bitstring.fromBytes([1, 0b10100000], 3);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([1, 0b10100000]),
        bitOffset: 0,
        leftoverBitCount: 3,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("fromHex()", () => {
    it("reads one byte", () => {
      const result = Bitstring.fromHex("f0");

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([240]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("reads many bytes, the lowest and highest values among them", () => {
      const result = Bitstring.fromHex("00f0ff");

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([0, 240, 255]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("reads every lowercase digit", () => {
      const result = Bitstring.fromHex("0123456789abcdef");

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([1, 35, 69, 103, 137, 171, 205, 239]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("reads every uppercase digit", () => {
      const result = Bitstring.fromHex("ABCDEF");

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([171, 205, 239]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("reads no bytes from an empty string", () => {
      const result = Bitstring.fromHex("");

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("reads bytes with leftover bits", () => {
      const result = Bitstring.fromHex("01a0", 3);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([1, 160]),
        bitOffset: 0,
        leftoverBitCount: 3,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("fromSegments()", () => {
    it("returns an empty bitstring for an empty array of segments", () => {
      assert.deepStrictEqual(Bitstring.fromSegments([]), Type.bitstring(""));
    });

    it("creates a bitstring from a single bitstring-valued segment", () => {
      const value = Type.bitstring("Hologram");

      const segments = [Type.bitstringSegment(value, {type: "bitstring"})];
      const result = Bitstring.fromSegments(segments);

      assert.equal(result, value);
    });

    it("creates a bitstring from a single float-valued segment", () => {
      const segments = [
        Type.bitstringSegment(Type.float(1.23), {type: "float"}),
      ];

      const result = Bitstring.fromSegments(segments);

      const expected = Bitstring.fromBytes([
        63, 243, 174, 20, 122, 225, 71, 174,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    describe("float type modifier", () => {
      const buildFromIntegerValue = (value, size) =>
        Bitstring.fromSegments([
          Type.bitstringSegment(Type.integer(value), {
            type: "float",
            size: Type.integer(size),
          }),
        ]);

      it("with integer variable value, 64-bit size", () => {
        assert.deepStrictEqual(
          buildFromIntegerValue(1, 64),
          Bitstring.fromBytes([63, 240, 0, 0, 0, 0, 0, 0]),
        );
      });

      it("with integer variable value, 32-bit size", () => {
        assert.deepStrictEqual(
          buildFromIntegerValue(1, 32),
          Bitstring.fromBytes([63, 128, 0, 0]),
        );
      });

      it("with integer variable value, 16-bit size", () => {
        assert.deepStrictEqual(
          buildFromIntegerValue(1, 16),
          Bitstring.fromBytes([60, 0]),
        );
      });

      it("with negative integer variable value", () => {
        assert.deepStrictEqual(
          buildFromIntegerValue(-3, 64),
          Bitstring.fromBytes([192, 8, 0, 0, 0, 0, 0, 0]),
        );
      });
    });

    it("creates a bitstring from a single integer-valued segment", () => {
      const segments = [
        Type.bitstringSegment(Type.integer(3425778934n), {
          type: "integer",
          size: Type.integer(32),
        }),
      ];

      const result = Bitstring.fromSegments(segments);
      const expected = Bitstring.fromBytes([204, 49, 60, 246]);

      assert.deepStrictEqual(result, expected);
    });

    it("creates a bitstring from a single integer-valued float segment", () => {
      const segments = [
        Type.bitstringSegment(Type.integer(123), {type: "float"}),
      ];

      const result = Bitstring.fromSegments(segments);
      const expected = Bitstring.fromBytes([64, 94, 192, 0, 0, 0, 0, 0]);

      assert.deepStrictEqual(result, expected);
    });

    it("creates a bitstring from a single string-valued segment", () => {
      const segments = [
        Type.bitstringSegment(Type.string("Hologram"), {type: "binary"}),
      ];

      const result = Bitstring.fromSegments(segments);

      assert.deepStrictEqual(result, Type.bitstring("Hologram"));
    });

    it("creates a bitstring from multiple segments that have different value types", () => {
      const segments = [
        Type.bitstringSegment(Type.integer(123), {type: "integer"}),
        Type.bitstringSegment(Type.string("Hologram"), {type: "binary"}),
        Type.bitstringSegment(Type.float(1.23), {type: "float"}),
      ];

      const result = Bitstring.fromSegments(segments);

      const expected = Bitstring.fromBytes([
        123, 72, 111, 108, 111, 103, 114, 97, 109, 63, 243, 174, 20, 122, 225,
        71, 174,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("creates a bitstring from a segment with binary that isn't valid UTF-8, text already read, and a string-valued segment", () => {
      const value = Bitstring.fromBytes([255, 254]);
      Bitstring.maybeSetTextFromBytes(value);
      assert.isFalse(value.text);

      const segments = [
        Type.bitstringSegment(value, {type: "binary"}),
        Type.bitstringSegment(Type.string("a"), {type: "binary"}),
      ];

      const result = Bitstring.fromSegments(segments);

      assert.deepStrictEqual(result, Bitstring.fromBytes([255, 254, 97]));
    });

    describe("segments the BEAM can't build", () => {
      const seg = (value, modifiers) => Type.bitstringSegment(value, modifiers);

      const assertConstructionError = (
        segments,
        segmentType,
        detail,
        errorName = "ArgumentError",
        index = 1,
      ) => {
        assertBoxedError(
          () => Bitstring.fromSegments(segments),
          errorName,
          `construction of binary failed: segment ${index} of type '${segmentType}': ${detail}`,
        );
      };

      describe("binary type", () => {
        it("bitstring value whose bit count isn't divisible by 8", () => {
          assertConstructionError(
            [seg(Type.bitstring([1, 0, 1]), {type: "binary"})],
            "binary",
            "the size of the value <<5::size(3)>> is not a multiple of the unit for the segment",
          );
        });

        it("bitstring value not a multiple of unit 16", () => {
          assertConstructionError(
            [seg(Type.bitstring("abc"), {type: "binary", unit: 16n})],
            "binary",
            `the size of the value "abc" is not a multiple of the unit for the segment`,
          );
        });

        it("bitstring value shorter than the size", () => {
          assertConstructionError(
            [
              seg(Type.bitstring("abc"), {
                type: "binary",
                size: Type.integer(4),
              }),
            ],
            "binary",
            `the value "abc" is shorter than the size of the segment`,
          );
        });

        it("float value", () => {
          assertConstructionError(
            [seg(Type.float(123.45), {type: "binary"})],
            "binary",
            "expected a binary but got: 123.45",
          );
        });

        it("integer value", () => {
          assertConstructionError(
            [seg(Type.integer(170), {type: "binary"})],
            "binary",
            "expected a binary but got: 170",
          );
        });

        it("atom value", () => {
          assertConstructionError(
            [seg(Type.atom("a"), {type: "binary"})],
            "binary",
            "expected a binary but got: :a",
          );
        });
      });

      describe("bitstring type", () => {
        it("bitstring value shorter than the size", () => {
          assertConstructionError(
            [
              seg(Type.bitstring("abc"), {
                type: "bitstring",
                size: Type.integer(32),
              }),
            ],
            "binary",
            `the value "abc" is shorter than the size of the segment`,
          );
        });

        it("float value", () => {
          assertConstructionError(
            [seg(Type.float(123.45), {type: "bitstring"})],
            "binary",
            "expected a binary but got: 123.45",
          );
        });

        it("integer value", () => {
          assertConstructionError(
            [seg(Type.integer(170), {type: "bitstring"})],
            "binary",
            "expected a binary but got: 170",
          );
        });

        it("atom value", () => {
          assertConstructionError(
            [seg(Type.atom("a"), {type: "bitstring"})],
            "binary",
            "expected a binary but got: :a",
          );
        });
      });

      describe("float type", () => {
        it("bitstring value", () => {
          assertConstructionError(
            [seg(Type.bitstring([1, 0, 1]), {type: "float"})],
            "float",
            "expected a float or an integer but got: <<5::size(3)>>",
          );
        });

        it("runtime string value consisting of a single ASCII character", () => {
          assertConstructionError(
            [seg(Type.bitstring("a"), {type: "float"})],
            "float",
            `expected a float or an integer but got: "a"`,
          );
        });

        it("runtime string value consisting of multiple ASCII characters", () => {
          assertConstructionError(
            [seg(Type.bitstring("abc"), {type: "float"})],
            "float",
            `expected a float or an integer but got: "abc"`,
          );
        });

        it("atom value", () => {
          assertConstructionError(
            [seg(Type.atom("a"), {type: "float"})],
            "float",
            "expected a float or an integer but got: :a",
          );
        });

        it("list value", () => {
          assertConstructionError(
            [seg(Type.list([Type.integer(1)]), {type: "float"})],
            "float",
            "expected a float or an integer but got: [1]",
          );
        });

        it("tuple value", () => {
          assertConstructionError(
            [seg(Type.tuple([Type.integer(1)]), {type: "float"})],
            "float",
            "expected a float or an integer but got: {1}",
          );
        });

        it("float value with size 24", () => {
          assertConstructionError(
            [
              seg(Type.float(123.45), {
                type: "float",
                size: Type.integer(24),
              }),
            ],
            "float",
            "expected one of the supported sizes 16, 32, or 64 but got: 24",
          );
        });

        it("float value with size 8", () => {
          assertConstructionError(
            [seg(Type.float(1.5), {type: "float", size: Type.integer(8)})],
            "float",
            "expected one of the supported sizes 16, 32, or 64 but got: 8",
          );
        });

        it("integer value with size 8", () => {
          assertConstructionError(
            [seg(Type.integer(1), {type: "float", size: Type.integer(8)})],
            "float",
            "expected one of the supported sizes 16, 32, or 64 but got: 8",
          );
        });

        it("float value with size 0", () => {
          assertConstructionError(
            [seg(Type.float(1.5), {type: "float", size: Type.integer(0)})],
            "float",
            "expected one of the supported sizes 16, 32, or 64 but got: 0",
          );
        });

        it("integer value with size 0", () => {
          assertConstructionError(
            [seg(Type.integer(1), {type: "float", size: Type.integer(0)})],
            "float",
            "expected one of the supported sizes 16, 32, or 64 but got: 0",
          );
        });

        it("positive integer value too big for a float", () => {
          const big = 1n << 1100n;

          assertConstructionError(
            [seg(Type.integer(big), {type: "float"})],
            "float",
            `the value ${big} is outside the range expressible as a float`,
          );
        });

        it("negative integer value too big for a float", () => {
          const big = -(1n << 1100n);

          assertConstructionError(
            [seg(Type.integer(big), {type: "float"})],
            "float",
            `the value ${big} is outside the range expressible as a float`,
          );
        });

        it("integer value too big for a float in a later segment", () => {
          const big = 1n << 1100n;

          assertConstructionError(
            [
              seg(Type.integer(1), {type: "integer"}),
              seg(Type.integer(big), {type: "float"}),
            ],
            "float",
            `the value ${big} is outside the range expressible as a float`,
            "ArgumentError",
            2,
          );
        });
      });

      describe("integer type", () => {
        it("bitstring value", () => {
          assertConstructionError(
            [seg(Type.bitstring([1, 0, 1]), {type: "integer"})],
            "integer",
            "expected an integer but got: <<5::size(3)>>",
          );
        });

        it("bitstring value with signedness", () => {
          assertConstructionError(
            [
              seg(Type.bitstring([1, 0, 1, 0]), {
                type: "integer",
                signedness: "signed",
              }),
            ],
            "integer",
            "expected an integer but got: <<10::size(4)>>",
          );
        });

        it("float value", () => {
          assertConstructionError(
            [seg(Type.float(1.5), {type: "integer"})],
            "integer",
            "expected an integer but got: 1.5",
          );
        });

        it("float value with a size", () => {
          assertConstructionError(
            [
              seg(Type.float(123.45), {
                type: "integer",
                size: Type.integer(7),
              }),
            ],
            "integer",
            "expected an integer but got: 123.45",
          );
        });

        it("float value with a size and a unit", () => {
          assertConstructionError(
            [
              seg(Type.float(123.45), {
                type: "integer",
                size: Type.integer(7),
                unit: 2n,
              }),
            ],
            "integer",
            "expected an integer but got: 123.45",
          );
        });

        it("runtime string value consisting of a single ASCII character", () => {
          assertConstructionError(
            [seg(Type.bitstring("a"), {type: "integer"})],
            "integer",
            `expected an integer but got: "a"`,
          );
        });

        it("runtime string value consisting of multiple ASCII characters", () => {
          assertConstructionError(
            [seg(Type.bitstring("abc"), {type: "integer"})],
            "integer",
            `expected an integer but got: "abc"`,
          );
        });

        it("atom value", () => {
          assertConstructionError(
            [seg(Type.atom("a"), {type: "integer"})],
            "integer",
            "expected an integer but got: :a",
          );
        });

        it("list value", () => {
          assertConstructionError(
            [
              seg(Type.list([Type.integer(1), Type.integer(2)]), {
                type: "integer",
              }),
            ],
            "integer",
            "expected an integer but got: [1, 2]",
          );
        });

        it("tuple value", () => {
          assertConstructionError(
            [
              seg(Type.tuple([Type.integer(1), Type.integer(2)]), {
                type: "integer",
              }),
            ],
            "integer",
            "expected an integer but got: {1, 2}",
          );
        });
      });

      describe("utf types", () => {
        it("utf8 with runtime bitstring value", () => {
          assertConstructionError(
            [seg(Type.bitstring("a"), {type: "utf8"})],
            "utf8",
            `expected a non-negative integer encodable as utf8 but got: "a"`,
          );
        });

        it("utf8 with runtime string value", () => {
          assertConstructionError(
            [seg(Type.bitstring("abc"), {type: "utf8"})],
            "utf8",
            `expected a non-negative integer encodable as utf8 but got: "abc"`,
          );
        });

        it("utf8 with float value", () => {
          assertConstructionError(
            [seg(Type.float(123.45), {type: "utf8"})],
            "utf8",
            "expected a non-negative integer encodable as utf8 but got: 123.45",
          );
        });

        it("utf8 with atom value", () => {
          assertConstructionError(
            [seg(Type.atom("a"), {type: "utf8"})],
            "utf8",
            "expected a non-negative integer encodable as utf8 but got: :a",
          );
        });

        it("utf8 with integer above the last code point", () => {
          assertConstructionError(
            [seg(Type.integer(1114113), {type: "utf8"})],
            "utf8",
            "expected a non-negative integer encodable as utf8 but got: 1114113",
          );
        });

        it("utf8 with negative integer", () => {
          assertConstructionError(
            [seg(Type.integer(-1), {type: "utf8"})],
            "utf8",
            "expected a non-negative integer encodable as utf8 but got: -1",
          );
        });

        it("utf8 with surrogate", () => {
          assertConstructionError(
            [seg(Type.integer(0xd800), {type: "utf8"})],
            "utf8",
            "expected a non-negative integer encodable as utf8 but got: 55296",
          );
        });

        it("utf16 with runtime bitstring value", () => {
          assertConstructionError(
            [seg(Type.bitstring("a"), {type: "utf16"})],
            "utf16",
            `expected a non-negative integer encodable as utf16 but got: "a"`,
          );
        });

        it("utf16 with runtime string value", () => {
          assertConstructionError(
            [seg(Type.bitstring("abc"), {type: "utf16"})],
            "utf16",
            `expected a non-negative integer encodable as utf16 but got: "abc"`,
          );
        });

        it("utf16 with integer above the last code point", () => {
          assertConstructionError(
            [seg(Type.integer(1114113), {type: "utf16"})],
            "utf16",
            "expected a non-negative integer encodable as utf16 but got: 1114113",
          );
        });

        it("utf32 with runtime string value", () => {
          assertConstructionError(
            [seg(Type.bitstring("abc"), {type: "utf32"})],
            "utf32",
            `expected a non-negative integer encodable as utf32 but got: "abc"`,
          );
        });
      });

      describe("size", () => {
        it("negative size", () => {
          assertConstructionError(
            [seg(Type.integer(1), {type: "integer", size: Type.integer(-8)})],
            "integer",
            "expected a non-negative integer as size but got: -8",
          );
        });

        it("negative size on binary", () => {
          assertConstructionError(
            [
              seg(Type.bitstring("abc"), {
                type: "binary",
                size: Type.integer(-8),
              }),
            ],
            "binary",
            "expected a non-negative integer as size but got: -8",
          );
        });

        it("unit 1 size too large", () => {
          assertConstructionError(
            [
              seg(Type.integer(1), {
                type: "integer",
                size: Type.integer(1n << 59n),
              }),
            ],
            "integer",
            "the size 576460752303423488 is too large",
            "SystemLimitError",
          );
        });

        it("unit 256 size too large", () => {
          assertConstructionError(
            [
              seg(Type.bitstring("abc"), {
                type: "binary",
                size: Type.integer(1n << 55n),
                unit: 256n,
              }),
            ],
            "binary",
            "the size 36028797018963968 is too large",
            "SystemLimitError",
          );
        });

        it("size too large wins over the value", () => {
          assertConstructionError(
            [
              seg(Type.atom("a"), {
                type: "float",
                size: Type.integer(1n << 59n),
              }),
            ],
            "float",
            "the size 576460752303423488 is too large",
            "SystemLimitError",
          );
        });

        it("size too large in a later segment", () => {
          assertConstructionError(
            [
              seg(Type.integer(1), {type: "integer"}),
              seg(Type.integer(1), {
                type: "integer",
                size: Type.integer(1n << 59n),
              }),
            ],
            "integer",
            "the size 576460752303423488 is too large",
            "SystemLimitError",
            2,
          );
        });
      });

      it("names the position of a failing later segment", () => {
        assertConstructionError(
          [
            seg(Type.integer(1), {type: "integer"}),
            seg(Type.bitstring("abc"), {type: "float"}),
          ],
          "float",
          `expected a float or an integer but got: "abc"`,
          "ArgumentError",
          2,
        );
      });

      // The BEAM checks sizes, utf8 and utf32 values, and the value types of unsized binary
      // segments after the first one while working out the binary's size, before it writes and
      // checks anything else.
      describe("several failing segments", () => {
        it("a later unsized binary segment's value type wins over an earlier value", () => {
          assertConstructionError(
            [
              seg(Type.float(1.5), {type: "integer"}),
              seg(Type.atom("y"), {type: "binary"}),
            ],
            "binary",
            "expected a binary but got: :y",
            "ArgumentError",
            2,
          );
        });

        it("a later size wins over an earlier value", () => {
          assertConstructionError(
            [
              seg(Type.float(1.5), {type: "integer"}),
              seg(Type.integer(1), {type: "integer", size: Type.integer(-8)}),
            ],
            "integer",
            "expected a non-negative integer as size but got: -8",
            "ArgumentError",
            2,
          );
        });

        it("a later utf8 value wins over an earlier value", () => {
          assertConstructionError(
            [
              seg(Type.float(1.5), {type: "integer"}),
              seg(Type.atom("a"), {type: "utf8"}),
            ],
            "utf8",
            "expected a non-negative integer encodable as utf8 but got: :a",
            "ArgumentError",
            2,
          );
        });

        it("a later utf32 code point wins over an earlier value", () => {
          assertConstructionError(
            [
              seg(Type.float(1.5), {type: "integer"}),
              seg(Type.integer(0xd800), {type: "utf32"}),
            ],
            "utf32",
            "expected a non-negative integer encodable as utf32 but got: 55296",
            "ArgumentError",
            2,
          );
        });

        it("an earlier value wins over a later utf16 value", () => {
          assertConstructionError(
            [
              seg(Type.float(1.5), {type: "integer"}),
              seg(Type.atom("a"), {type: "utf16"}),
            ],
            "integer",
            "expected an integer but got: 1.5",
            "ArgumentError",
            1,
          );
        });

        it("an earlier value wins over a later sized binary segment's value type", () => {
          assertConstructionError(
            [
              seg(Type.float(1.5), {type: "integer"}),
              seg(Type.atom("y"), {type: "binary", size: Type.integer(1)}),
            ],
            "integer",
            "expected an integer but got: 1.5",
            "ArgumentError",
            1,
          );
        });

        it("an earlier value wins over a later binary value not a multiple of the unit", () => {
          assertConstructionError(
            [
              seg(Type.float(1.5), {type: "integer"}),
              seg(Type.bitstring([0, 0, 0, 1]), {type: "binary"}),
            ],
            "integer",
            "expected an integer but got: 1.5",
            "ArgumentError",
            1,
          );
        });

        it("an earlier value wins over a later unsupported float size", () => {
          assertConstructionError(
            [
              seg(Type.float(1.5), {type: "integer"}),
              seg(Type.float(1.0), {type: "float", size: Type.integer(8)}),
            ],
            "integer",
            "expected an integer but got: 1.5",
            "ArgumentError",
            1,
          );
        });

        it("a later size wins over the value type of an unsized binary first segment", () => {
          assertConstructionError(
            [
              seg(Type.atom("y"), {type: "binary"}),
              seg(Type.integer(1), {type: "integer", size: Type.integer(-8)}),
            ],
            "integer",
            "expected a non-negative integer as size but got: -8",
            "ArgumentError",
            2,
          );
        });

        it("the value type of an unsized binary first segment wins over a later value", () => {
          assertConstructionError(
            [
              seg(Type.atom("y"), {type: "binary"}),
              seg(Type.float(1.5), {type: "integer"}),
            ],
            "binary",
            "expected a binary but got: :y",
            "ArgumentError",
            1,
          );
        });

        it("an earlier failure found while sizing wins over a later one", () => {
          assertConstructionError(
            [
              seg(Type.integer(1), {type: "integer"}),
              seg(Type.atom("y"), {type: "binary"}),
              seg(Type.integer(1), {type: "integer", size: Type.integer(-8)}),
            ],
            "binary",
            "expected a binary but got: :y",
            "ArgumentError",
            2,
          );
        });
      });
    });
  });

  describe("fromSegmentWithBitstringValue()", () => {
    it("when size is not specified", () => {
      const value = Type.bitstring("Hologram");
      const segment = Type.bitstringSegment(value, {type: "bitstring"});
      const result = Bitstring.fromSegmentWithBitstringValue(segment);

      assert.equal(result, value);
    });

    it("bitstring segment with size", () => {
      const value = Bitstring.fromBytes([0xaa, 0xbb, 0xcc]); // 10101010, 10111011, 11001100

      const segment = Type.bitstringSegment(value, {
        type: "bitstring",
        size: Type.integer(12),
      });

      const result = Bitstring.fromSegmentWithBitstringValue(segment);

      // 10101010, 10110000
      assertSameBits(result, Bitstring.fromBytes([0xaa, 0xb0], 4));
    });

    it("binary segment with size, value with bytes", () => {
      const value = Bitstring.fromBytes([0xaa, 0xbb, 0xcc]);

      const segment = Type.bitstringSegment(value, {
        type: "binary",
        size: Type.integer(2),
      });

      const result = Bitstring.fromSegmentWithBitstringValue(segment);

      assert.deepStrictEqual(result, Bitstring.fromBytes([0xaa, 0xbb]));
    });

    it("binary segment with size and explicit unit", () => {
      const value = Bitstring.fromBytes([0xaa, 0xbb, 0xcc, 0xdd]);

      const segment = Type.bitstringSegment(value, {
        type: "binary",
        size: Type.integer(1),
        unit: 16n,
      });

      const result = Bitstring.fromSegmentWithBitstringValue(segment);

      assert.deepStrictEqual(result, Bitstring.fromBytes([0xaa, 0xbb]));
    });

    it("binary segment with size, value with text only", () => {
      const value = Type.bitstring("abc");

      const segment = Type.bitstringSegment(value, {
        type: "binary",
        size: Type.integer(1),
      });

      const result = Bitstring.fromSegmentWithBitstringValue(segment);

      assertBoxedStrictEqual(result, Type.bitstring("a"));
    });
  });

  describe("fromSegmentWithFloatValue()", () => {
    describe("64-bit", () => {
      describe("float value", () => {
        describe("positive", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(123.45), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([64, 94, 220, 204, 204, 204, 204, 205]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(123.45), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([205, 204, 204, 204, 204, 220, 94, 64]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("negative", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-123.45), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([192, 94, 220, 204, 204, 204, 204, 205]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-123.45), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([205, 204, 204, 204, 204, 220, 94, 192]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("+0", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(0.0), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(0.0), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("-0", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-0.0), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([128, 0, 0, 0, 0, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-0.0), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 128]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });
      });

      describe("integer value", () => {
        describe("positive", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(123), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([64, 94, 192, 0, 0, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(123), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 0, 0, 192, 94, 64]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("negative", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(-123), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([192, 94, 192, 0, 0, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(-123), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 0, 0, 192, 94, 192]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("0", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(0), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(0), {
              type: "float",
              size: Type.integer(32),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        it("of 2^64 or more, converted the way the BEAM does", () => {
          const integer = (1n << 120n) + (1n << 67n) + 1n;

          const segment = Type.bitstringSegment(Type.integer(integer), {
            type: "float",
          });

          const result = Bitstring.fromSegmentWithFloatValue(segment);

          const expected = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([71, 112, 0, 0, 0, 0, 0, 1]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          assert.deepStrictEqual(result, expected);
        });
      });
    });

    describe("32-bit", () => {
      describe("float value", () => {
        describe("positive", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(123.45), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([66, 246, 230, 102]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(123.45), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([102, 230, 246, 66]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("negative", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-123.45), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([194, 246, 230, 102]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-123.45), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([102, 230, 246, 194]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("+0", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(0.0), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(0.0), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("-0", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-0.0), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([128, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-0.0), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 128]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });
      });

      describe("integer value", () => {
        describe("positive", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(123), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([66, 246, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(123), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 246, 66]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("negative", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(-123), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([194, 246, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(-123), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 246, 194]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("0", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(0), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(0), {
              type: "float",
              size: Type.integer(16),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0, 0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        it("of 2^64 or more, converted the way the BEAM does", () => {
          const segment = Type.bitstringSegment(
            Type.integer(151115736459027918356481n),
            {type: "float", size: Type.integer(32)},
          );

          const result = Bitstring.fromSegmentWithFloatValue(segment);

          const expected = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([102, 0, 0, 1]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          assert.deepStrictEqual(result, expected);
        });

        // Boundary check, passes without the overflow fix: the integer fits a double, so the
        // segment gets infinity's bytes, like a float too big for 32 bits does.
        it("too big for 32 bits but not for a float", () => {
          const segment = Type.bitstringSegment(Type.integer(1n << 200n), {
            type: "float",
            size: Type.integer(32),
          });

          const result = Bitstring.fromSegmentWithFloatValue(segment);

          const expected = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([127, 128, 0, 0]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          assert.deepStrictEqual(result, expected);
        });
      });
    });

    describe("16-bit", () => {
      describe("float value", () => {
        describe("positive", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(123.45), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([87, 183]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(123.45), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([183, 87]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("negative", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-123.45), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([215, 183]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-123.45), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([183, 215]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("+0", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(0.0), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(0.0), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("-0", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-0.0), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([128, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.float(-0.0), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 128]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });
      });

      describe("integer value", () => {
        describe("positive", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(123), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([87, 176]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(123), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([176, 87]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("negative", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(-123), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([215, 176]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(-123), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([176, 215]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("0", () => {
          it("big-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(0), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "big",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });

          it("little-endian", () => {
            const segment = Type.bitstringSegment(Type.integer(0), {
              type: "float",
              size: Type.integer(8),
              unit: 2n,
              endianness: "little",
            });

            const result = Bitstring.fromSegmentWithFloatValue(segment);

            const expected = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0, 0]),
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            assert.deepStrictEqual(result, expected);
          });
        });
      });

      describe("rounding to the BEAM's bits", () => {
        const encode = (value) => {
          const segment = Type.bitstringSegment(Type.float(value), {
            type: "float",
            size: Type.integer(16),
            unit: 1n,
            endianness: "big",
          });

          return Bitstring.fromSegmentWithFloatValue(segment).bytes;
        };

        it("overflows a too large value to infinity", () => {
          assert.deepStrictEqual(encode(1.0e300), new Uint8Array([0x7c, 0x00]));
        });

        it("overflows a value rounding past the largest finite one to infinity", () => {
          assert.deepStrictEqual(encode(65520.0), new Uint8Array([0x7c, 0x00]));
        });

        it("overflows a negative value to negative infinity", () => {
          assert.deepStrictEqual(
            encode(-1.0e300),
            new Uint8Array([0xfc, 0x00]),
          );
        });

        it("writes the largest finite value", () => {
          assert.deepStrictEqual(encode(65504.0), new Uint8Array([0x7b, 0xff]));
        });

        it("writes a subnormal value", () => {
          assert.deepStrictEqual(encode(1.0e-7), new Uint8Array([0x00, 0x02]));
        });

        it("writes the smallest subnormal value", () => {
          assert.deepStrictEqual(
            encode(2 ** -24),
            new Uint8Array([0x00, 0x01]),
          );
        });

        it("carries a rounded up fraction into the exponent", () => {
          assert.deepStrictEqual(encode(1.9999), new Uint8Array([0x40, 0x00]));
        });

        it("rounds a tie to even", () => {
          assert.deepStrictEqual(
            encode(1.00048828125),
            new Uint8Array([0x3c, 0x00]),
          );
        });

        it("writes -0.0", () => {
          assert.deepStrictEqual(encode(-0.0), new Uint8Array([0x80, 0x00]));
        });

        it("writes NaN", () => {
          assert.deepStrictEqual(encode(NaN), new Uint8Array([0x7e, 0x00]));
        });
      });

      it("positive integer value too big for 16 bits", () => {
        const segment = Type.bitstringSegment(Type.integer(1_000_000_000), {
          type: "float",
          size: Type.integer(16),
        });

        const result = Bitstring.fromSegmentWithFloatValue(segment);

        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([124, 0]),
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("negative integer value too big for 16 bits", () => {
        const segment = Type.bitstringSegment(Type.integer(-1_000_000_000), {
          type: "float",
          size: Type.integer(16),
        });

        const result = Bitstring.fromSegmentWithFloatValue(segment);

        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([252, 0]),
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      it("float value that rounds up past the 16-bit range", () => {
        const segment = Type.bitstringSegment(Type.float(65520.0), {
          type: "float",
          size: Type.integer(16),
        });

        const result = Bitstring.fromSegmentWithFloatValue(segment);

        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([124, 0]),
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });

      // Boundary check, passes without the overflow fix.
      it("float value that rounds down to the largest 16-bit float", () => {
        const segment = Type.bitstringSegment(Type.float(65519.0), {
          type: "float",
          size: Type.integer(16),
        });

        const result = Bitstring.fromSegmentWithFloatValue(segment);

        const expected = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([123, 255]),
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        assert.deepStrictEqual(result, expected);
      });
    });

    it("converts an integer the way the BEAM does", () => {
      const segment = Type.bitstringSegment(
        Type.integer(630918205588208619497209109652036999327n),
        {type: "float", size: Type.integer(64), unit: 1n, endianness: "big"},
      );

      const result = Bitstring.fromSegmentWithFloatValue(segment);

      assert.deepStrictEqual(
        result.bytes,
        new Uint8Array([0x47, 0xfd, 0xaa, 0x66, 0xd2, 0xc7, 0xdd, 0xf7]),
      );
    });
  });

  describe("fromSegmentWithIntegerValue()", () => {
    describe("integer type segment", () => {
      describe("segment much wider than its value", () => {
        const build = (value, size, endianness) => {
          const segment = Type.bitstringSegment(Type.integer(value), {
            type: "integer",
            size: Type.integer(size),
            endianness,
          });

          return Bitstring.fromSegmentWithIntegerValue(segment);
        };

        const assertBuilds = (value, size, endianness, bytes) => {
          const expected = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array(bytes),
            bitOffset: 0,
            leftoverBitCount: size % 8,
            hex: null,
          };

          assert.deepStrictEqual(build(value, size, endianness), expected);
        };

        it("positive, big-endian", () => {
          assertBuilds(258, 80, "big", [0, 0, 0, 0, 0, 0, 0, 0, 1, 2]);
        });

        it("positive, little-endian", () => {
          assertBuilds(258, 80, "little", [2, 1, 0, 0, 0, 0, 0, 0, 0, 0]);
        });

        it("negative, big-endian", () => {
          const bytes = [255, 255, 255, 255, 255, 255, 255, 255, 254, 254];

          assertBuilds(-258, 80, "big", bytes);
        });

        it("negative, little-endian", () => {
          const bytes = [254, 254, 255, 255, 255, 255, 255, 255, 255, 255];

          assertBuilds(-258, 80, "little", bytes);
        });

        it("positive, big-endian, with leftover bits", () => {
          assertBuilds(258, 76, "big", [0, 0, 0, 0, 0, 0, 0, 0, 16, 32]);
        });

        it("positive, little-endian, with leftover bits", () => {
          assertBuilds(258, 76, "little", [2, 1, 0, 0, 0, 0, 0, 0, 0, 0]);
        });

        it("negative, big-endian, with leftover bits", () => {
          const bytes = [255, 255, 255, 255, 255, 255, 255, 255, 239, 224];

          assertBuilds(-258, 76, "big", bytes);
        });

        it("negative, little-endian, with leftover bits", () => {
          const bytes = [254, 254, 255, 255, 255, 255, 255, 255, 255, 240];

          assertBuilds(-258, 76, "little", bytes);
        });

        // Runs past the timeout when each byte takes a BigInt operation.
        it("doesn't work out each byte of a 128 MB segment", () => {
          const result = build(1, 2 ** 30, "big");

          assert.equal(result.bytes.length, 2 ** 27);
          assert.equal(result.bytes.at(-1), 1);
        });
      });

      describe("integers within Number range", () => {
        describe("byte-aligned", () => {
          describe("stored in 8 bits", () => {
            describe("within 8 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 4 bits
                  const segment = Type.bitstringSegment(Type.integer(10), {
                    type: "integer",
                    size: Type.integer(4),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([10]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 4 bits
                  const segment = Type.bitstringSegment(Type.integer(10), {
                    type: "integer",
                    size: Type.integer(4),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([10]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 4 bits
                  const segment = Type.bitstringSegment(Type.integer(-246), {
                    type: "integer",
                    size: Type.integer(4),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([10]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 4 bits
                  const segment = Type.bitstringSegment(Type.integer(-246), {
                    type: "integer",
                    size: Type.integer(4),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([10]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("outside 8 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 12 bits
                  const segment = Type.bitstringSegment(Type.integer(2730), {
                    type: "integer",
                    size: Type.integer(4),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 12 bits
                  const segment = Type.bitstringSegment(Type.integer(2730), {
                    type: "integer",
                    size: Type.integer(4),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 12 bits
                  const segment = Type.bitstringSegment(Type.integer(-62806), {
                    type: "integer",
                    size: Type.integer(4),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 12 bits
                  const segment = Type.bitstringSegment(Type.integer(-62806), {
                    type: "integer",
                    size: Type.integer(4),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });

          describe("stored in 16 bits", () => {
            describe("within 16 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 12 bits
                  const segment = Type.bitstringSegment(Type.integer(2730), {
                    type: "integer",
                    size: Type.integer(8),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([10, 170]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 12 bits
                  const segment = Type.bitstringSegment(Type.integer(2730), {
                    type: "integer",
                    size: Type.integer(8),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170, 10]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 12 bits
                  const segment = Type.bitstringSegment(Type.integer(-62806), {
                    type: "integer",
                    size: Type.integer(8),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([10, 170]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 12 bits
                  const segment = Type.bitstringSegment(Type.integer(-62806), {
                    type: "integer",
                    size: Type.integer(8),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170, 10]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("outside 16 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 20 bits
                  const segment = Type.bitstringSegment(Type.integer(879450), {
                    type: "integer",
                    size: Type.integer(8),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([107, 90]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 20 bits
                  const segment = Type.bitstringSegment(Type.integer(879450), {
                    type: "integer",
                    size: Type.integer(8),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([90, 107]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 20 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-15897766),
                    {
                      type: "integer",
                      size: Type.integer(8),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([107, 90]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 20 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-15897766),
                    {
                      type: "integer",
                      size: Type.integer(8),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([90, 107]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });

          describe("stored in 32 bits", () => {
            describe("within 32 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 28 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(225139414),
                    {
                      type: "integer",
                      size: Type.integer(16),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([13, 107, 90, 214]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 28 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(225139414),
                    {
                      type: "integer",
                      size: Type.integer(16),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([214, 90, 107, 13]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 28 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-4069827882),
                    {
                      type: "integer",
                      size: Type.integer(16),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([13, 107, 90, 214]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 28 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-4069827882),
                    {
                      type: "integer",
                      size: Type.integer(16),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([214, 90, 107, 13]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("outside 32 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 36 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(57635690165),
                    {
                      type: "integer",
                      size: Type.integer(16),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([107, 90, 214, 181]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 36 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(57635690165),
                    {
                      type: "integer",
                      size: Type.integer(16),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([181, 214, 90, 107]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 36 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-1041875937611),
                    {
                      type: "integer",
                      size: Type.integer(16),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([107, 90, 214, 181]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 36 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-1041875937611),
                    {
                      type: "integer",
                      size: Type.integer(16),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([181, 214, 90, 107]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });

          describe("stored in 40 bits (more than 32 bits)", () => {
            describe("within 40 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 36 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(57635690165),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([13, 107, 90, 214, 181]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 36 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(57635690165),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([181, 214, 90, 107, 13]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 36 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-1041875937611),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([13, 107, 90, 214, 181]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 36 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-1041875937611),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([181, 214, 90, 107, 13]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("outside 40 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 44 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(14754736682413),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([107, 90, 214, 181, 173]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 44 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(14754736682413),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([173, 181, 214, 90, 107]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 44 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-266720240028243),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([107, 90, 214, 181, 173]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 44 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-266720240028243),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([173, 181, 214, 90, 107]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("value under 2^32", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  const segment = Type.bitstringSegment(
                    Type.integer(305419896),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([0, 18, 52, 86, 120]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  const segment = Type.bitstringSegment(
                    Type.integer(305419896),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([120, 86, 52, 18, 0]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  const segment = Type.bitstringSegment(
                    Type.integer(-305419896),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([255, 237, 203, 169, 136]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  const segment = Type.bitstringSegment(
                    Type.integer(-305419896),
                    {
                      type: "integer",
                      size: Type.integer(20),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([136, 169, 203, 237, 255]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });

          describe("stored in 64 bits", () => {
            describe("value under 2^32", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  const segment = Type.bitstringSegment(Type.integer(1), {
                    type: "integer",
                    size: Type.integer(32),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 1]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  const segment = Type.bitstringSegment(Type.integer(1), {
                    type: "integer",
                    size: Type.integer(32),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([1, 0, 0, 0, 0, 0, 0, 0]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  const segment = Type.bitstringSegment(Type.integer(-1), {
                    type: "integer",
                    size: Type.integer(32),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      255, 255, 255, 255, 255, 255, 255, 255,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  const segment = Type.bitstringSegment(Type.integer(-1), {
                    type: "integer",
                    size: Type.integer(32),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      255, 255, 255, 255, 255, 255, 255, 255,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });

          describe("stored in 1032 bits (divisor past 2^1023)", () => {
            describe("negative", () => {
              describe("big-endian", () => {
                it("-1", () => {
                  const segment = Type.bitstringSegment(Type.integer(-1), {
                    type: "integer",
                    size: Type.integer(516),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array(129).fill(255),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("-2^32", () => {
                  const segment = Type.bitstringSegment(
                    Type.integer(-4294967296),
                    {
                      type: "integer",
                      size: Type.integer(516),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      ...new Array(125).fill(255),
                      0,
                      0,
                      0,
                      0,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });
        });

        describe("non-byte-aligned", () => {
          describe("stored in 4 bits", () => {
            describe("within 4 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 2 bits
                  const segment = Type.bitstringSegment(Type.integer(2), {
                    type: "integer",
                    size: Type.integer(2),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([32]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 2 bits
                  const segment = Type.bitstringSegment(Type.integer(2), {
                    type: "integer",
                    size: Type.integer(2),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([32]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 2 bits
                  const segment = Type.bitstringSegment(Type.integer(-254), {
                    type: "integer",
                    size: Type.integer(2),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([32]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 2 bits
                  const segment = Type.bitstringSegment(Type.integer(-254), {
                    type: "integer",
                    size: Type.integer(2),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([32]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("outside 4 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 6 bits
                  const segment = Type.bitstringSegment(Type.integer(58), {
                    type: "integer",
                    size: Type.integer(2),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 6 bits
                  const segment = Type.bitstringSegment(Type.integer(58), {
                    type: "integer",
                    size: Type.integer(2),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 6 bits
                  const segment = Type.bitstringSegment(Type.integer(-198), {
                    type: "integer",
                    size: Type.integer(2),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 6 bits
                  const segment = Type.bitstringSegment(Type.integer(-198), {
                    type: "integer",
                    size: Type.integer(2),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });

          describe("stored in 12 bits", () => {
            describe("within 12 bits range", () => {
              describe("positive", () => {
                // 10 bits
                it("big-endian", () => {
                  const segment = Type.bitstringSegment(Type.integer(682), {
                    type: "integer",
                    size: Type.integer(6),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([42, 160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 10 bits
                  const segment = Type.bitstringSegment(Type.integer(682), {
                    type: "integer",
                    size: Type.integer(6),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170, 32]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 10 bits
                  const segment = Type.bitstringSegment(Type.integer(-64854), {
                    type: "integer",
                    size: Type.integer(6),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([42, 160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 10 bits
                  const segment = Type.bitstringSegment(Type.integer(-64854), {
                    type: "integer",
                    size: Type.integer(6),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170, 32]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("outside 12 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 14 bits
                  const segment = Type.bitstringSegment(Type.integer(10922), {
                    type: "integer",
                    size: Type.integer(6),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170, 160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 14 bits
                  const segment = Type.bitstringSegment(Type.integer(10922), {
                    type: "integer",
                    size: Type.integer(6),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170, 160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 14 bits
                  const segment = Type.bitstringSegment(Type.integer(-54614), {
                    type: "integer",
                    size: Type.integer(6),
                    unit: 2n,
                    endianness: "big",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170, 160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 14 bits
                  const segment = Type.bitstringSegment(Type.integer(-54614), {
                    type: "integer",
                    size: Type.integer(6),
                    unit: 2n,
                    endianness: "little",
                  });

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([170, 160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });

          describe("stored in 28 bits", () => {
            describe("within 28 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 26 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(47625645),
                    {
                      type: "integer",
                      size: Type.integer(14),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([45, 107, 90, 208]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 26 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(47625645),
                    {
                      type: "integer",
                      size: Type.integer(14),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([173, 181, 214, 32]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 26 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-4247341651),
                    {
                      type: "integer",
                      size: Type.integer(14),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([45, 107, 90, 208]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 26 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-4247341651),
                    {
                      type: "integer",
                      size: Type.integer(14),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([173, 181, 214, 32]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("outside 28 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 30 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(900557658),
                    {
                      type: "integer",
                      size: Type.integer(14),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([90, 214, 181, 160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 30 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(900557658),
                    {
                      type: "integer",
                      size: Type.integer(14),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([90, 107, 173, 80]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 30 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-3394409638),
                    {
                      type: "integer",
                      size: Type.integer(14),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([90, 214, 181, 160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 30 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-3394409638),
                    {
                      type: "integer",
                      size: Type.integer(14),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([90, 107, 173, 80]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });

          describe("stored in 44 bits (more than 32 bits)", () => {
            describe("within 44 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  const segment = Type.bitstringSegment(
                    // 42 bits
                    Type.integer(3121194298202),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([45, 107, 90, 214, 181, 160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  const segment = Type.bitstringSegment(
                    // 42 bits
                    Type.integer(3121194298202),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([90, 107, 173, 181, 214, 32]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 42 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-278353782412454),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([45, 107, 90, 214, 181, 160]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 42 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-278353782412454),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([90, 107, 173, 181, 214, 32]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("outside 44 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 46 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(49939108771245),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([214, 181, 173, 107, 90, 208]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 46 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(49939108771245),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([173, 181, 214, 90, 107, 208]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  const segment = Type.bitstringSegment(
                    // 46 bits
                    Type.integer(-231535867939411),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([214, 181, 173, 107, 90, 208]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  const segment = Type.bitstringSegment(
                    // 46 bits
                    Type.integer(-231535867939411),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([173, 181, 214, 90, 107, 208]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("value under 2^32", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  const segment = Type.bitstringSegment(
                    Type.integer(305419896),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([0, 1, 35, 69, 103, 128]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  const segment = Type.bitstringSegment(
                    Type.integer(305419896),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([120, 86, 52, 18, 0, 0]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  const segment = Type.bitstringSegment(
                    Type.integer(-305419896),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([255, 254, 220, 186, 152, 128]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  const segment = Type.bitstringSegment(
                    Type.integer(-305419896),
                    {
                      type: "integer",
                      size: Type.integer(22),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([136, 169, 203, 237, 255, 240]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });
        });
      });

      describe("integers outside Number range", () => {
        describe("byte-aligned", () => {
          describe("stored in 64 bits", () => {
            describe("within 64 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 60 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(966966423218645850n),
                    {
                      type: "integer",
                      size: Type.integer(32),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      13, 107, 90, 214, 181, 173, 107, 90,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 60 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(966966423218645850n),
                    {
                      type: "integer",
                      size: Type.integer(32),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      90, 107, 173, 181, 214, 90, 107, 13,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 60 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-17479777650490905766n),
                    {
                      type: "integer",
                      size: Type.integer(32),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      13, 107, 90, 214, 181, 173, 107, 90,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 60 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-17479777650490905766n),
                    {
                      type: "integer",
                      size: Type.integer(32),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      90, 107, 173, 181, 214, 90, 107, 13,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("outside 64 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 68 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(247543404343973337814n),
                    {
                      type: "integer",
                      size: Type.integer(32),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      107, 90, 214, 181, 173, 107, 90, 214,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 68 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(247543404343973337814n),
                    {
                      type: "integer",
                      size: Type.integer(32),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      214, 90, 107, 173, 181, 214, 90, 107,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 68 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-4474823078525671875882n),
                    {
                      type: "integer",
                      size: Type.integer(32),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      107, 90, 214, 181, 173, 107, 90, 214,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 68 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-4474823078525671875882n),
                    {
                      type: "integer",
                      size: Type.integer(32),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      214, 90, 107, 173, 181, 214, 90, 107,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });

          describe("stored in 72 bits", () => {
            describe("within 72 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 68 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(247543404343973337814n),
                    {
                      type: "integer",
                      size: Type.integer(36),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      13, 107, 90, 214, 181, 173, 107, 90, 214,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 68 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(247543404343973337814n),
                    {
                      type: "integer",
                      size: Type.integer(36),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      214, 90, 107, 173, 181, 214, 90, 107, 13,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 68 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-4474823078525671875882n),
                    {
                      type: "integer",
                      size: Type.integer(36),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      13, 107, 90, 214, 181, 173, 107, 90, 214,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 68 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-4474823078525671875882n),
                    {
                      type: "integer",
                      size: Type.integer(36),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      214, 90, 107, 173, 181, 214, 90, 107, 13,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("outside 72 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 76 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(63371111512057174480565n),
                    {
                      type: "integer",
                      size: Type.integer(36),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      107, 90, 214, 181, 173, 107, 90, 214, 181,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 76 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(63371111512057174480565n),
                    {
                      type: "integer",
                      size: Type.integer(36),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      181, 214, 90, 107, 173, 181, 214, 90, 107,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 76 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-1145554708102572000225611n),
                    {
                      type: "integer",
                      size: Type.integer(36),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      107, 90, 214, 181, 173, 107, 90, 214, 181,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 76 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-1145554708102572000225611n),
                    {
                      type: "integer",
                      size: Type.integer(36),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      181, 214, 90, 107, 173, 181, 214, 90, 107,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 0,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });
        });

        describe("non-byte-aligned", () => {
          describe("stored in 68 bits", () => {
            describe("within 68 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 66 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(61885851085993334453n),
                    {
                      type: "integer",
                      size: Type.integer(34),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      53, 173, 107, 90, 214, 181, 173, 107, 80,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 66 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(61885851085993334453n),
                    {
                      type: "integer",
                      size: Type.integer(34),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      181, 214, 90, 107, 173, 181, 214, 90, 48,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 66 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-4660480631783651879243n),
                    {
                      type: "integer",
                      size: Type.integer(34),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      53, 173, 107, 90, 214, 181, 173, 107, 80,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 66 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-4660480631783651879243n),
                    {
                      type: "integer",
                      size: Type.integer(34),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      181, 214, 90, 107, 173, 181, 214, 90, 48,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });

            describe("outside 68 bits range", () => {
              describe("positive", () => {
                it("big-endian", () => {
                  // 70 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(990173617375893351258n),
                    {
                      type: "integer",
                      size: Type.integer(34),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      90, 214, 181, 173, 107, 90, 214, 181, 160,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 70 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(990173617375893351258n),
                    {
                      type: "integer",
                      size: Type.integer(34),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      90, 107, 173, 181, 214, 90, 107, 173, 80,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });

              describe("negative", () => {
                it("big-endian", () => {
                  // 70 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-3732192865493751862438n),
                    {
                      type: "integer",
                      size: Type.integer(34),
                      unit: 2n,
                      endianness: "big",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      90, 214, 181, 173, 107, 90, 214, 181, 160,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });

                it("little-endian", () => {
                  // 70 bits
                  const segment = Type.bitstringSegment(
                    Type.integer(-3732192865493751862438n),
                    {
                      type: "integer",
                      size: Type.integer(34),
                      unit: 2n,
                      endianness: "little",
                    },
                  );

                  const result = Bitstring.fromSegmentWithIntegerValue(segment);

                  const expected = {
                    type: "bitstring",
                    text: null,
                    bytes: new Uint8Array([
                      90, 107, 173, 181, 214, 90, 107, 173, 80,
                    ]),
                    bitOffset: 0,
                    leftoverBitCount: 4,
                    hex: null,
                  };

                  assert.deepStrictEqual(result, expected);
                });
              });
            });
          });
        });
      });
    });

    it("utf8 type segment", () => {
      const segment = Type.bitstringSegment(Type.integer(97), {
        type: "utf8",
      });

      const result = Bitstring.fromSegmentWithIntegerValue(segment);

      const expected = {
        type: "bitstring",
        text: "a",
        bytes: null,
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("fromSegmentWithStringValue()", () => {
    describe("binary type segment", () => {
      describe("ASCII", () => {
        it("without size or unit specified", () => {
          const segment = Type.bitstringSegment(Type.string("abc"), {
            type: "binary",
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: "abc",
            bytes: null,
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          });
        });

        it("with size * unit matching the complete string", () => {
          const segment = Type.bitstringSegment(Type.string("abc"), {
            type: "binary",
            size: Type.integer(3),
            unit: 8,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: "abc",
            bytes: null,
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          });
        });

        it("with size * unit matching part of the string but complete bytes", () => {
          const segment = Type.bitstringSegment(Type.string("abc"), {
            type: "binary",
            size: Type.integer(2),
            unit: 8,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([97, 98]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          });
        });

        it("with leftover bits, size * unit taking up 1 byte", () => {
          const segment = Type.bitstringSegment(Type.string("abc"), {
            type: "binary",
            size: Type.integer(3),
            unit: 2,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);
          const expectedBytes = new Uint8Array([96]);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: null,
            bytes: expectedBytes,
            bitOffset: 0,
            leftoverBitCount: 6,
            hex: null,
          });
        });

        it("with leftover bits, size * unit taking up 2 bytes", () => {
          const segment = Type.bitstringSegment(Type.string("abc"), {
            type: "binary",
            size: Type.integer(7),
            unit: 2,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);
          const expectedBytes = new Uint8Array([97, 96]);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: null,
            bytes: expectedBytes,
            bitOffset: 0,
            leftoverBitCount: 6,
            hex: null,
          });
        });

        it("with leftover bits, size * unit taking up 3 bytes", () => {
          const segment = Type.bitstringSegment(Type.string("abcdef"), {
            type: "binary",
            size: Type.integer(11),
            unit: 2,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);
          const expectedBytes = new Uint8Array([97, 98, 96]);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: null,
            bytes: expectedBytes,
            bitOffset: 0,
            leftoverBitCount: 6,
            hex: null,
          });
        });

        it("with leftover bits, size * unit taking up 10 (many) bytes", () => {
          const segment = Type.bitstringSegment(Type.string("abcdefghijklmn"), {
            type: "binary",
            size: Type.integer(39),
            unit: 2,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);

          const expectedBytes = new Uint8Array([
            97, 98, 99, 100, 101, 102, 103, 104, 105, 104,
          ]);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: null,
            bytes: expectedBytes,
            bitOffset: 0,
            leftoverBitCount: 6,
            hex: null,
          });
        });
      });

      describe("lone surrogate", () => {
        const expected = {
          type: "bitstring",
          text: "a\uFFFD",
          bytes: null,
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        it("without size or unit specified", () => {
          const segment = Type.bitstringSegment(Type.string("a\uD83D"), {
            type: "binary",
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);

          assert.deepStrictEqual(result, expected);
        });

        it("with size * unit matching the complete string", () => {
          const segment = Type.bitstringSegment(Type.string("a\uD83D"), {
            type: "binary",
            size: Type.integer(4),
            unit: 8,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);

          assert.deepStrictEqual(result, expected);
        });
      });

      describe("Unicode", () => {
        it("without size or unit specified", () => {
          const segment = Type.bitstringSegment(Type.string("全息图"), {
            type: "binary",
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: "全息图",
            bytes: null,
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          });
        });

        it("with size * unit matching the complete string", () => {
          const segment = Type.bitstringSegment(Type.string("全息图"), {
            type: "binary",
            size: Type.integer(9),
            unit: 8,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: "全息图",
            bytes: null,
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          });
        });

        it("with size * unit matching part of the string but complete bytes, and on char boundaries", () => {
          const segment = Type.bitstringSegment(Type.string("全息图"), {
            type: "binary",
            size: Type.integer(6),
            unit: 8,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([229, 133, 168, 230, 129, 175]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          });
        });

        it("with size * unit matching part of the string but complete bytes, and on not on char boundaries", () => {
          const segment = Type.bitstringSegment(Type.string("全息图"), {
            type: "binary",
            size: Type.integer(5),
            unit: 8,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([229, 133, 168, 230, 129]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          });
        });

        it("with leftover bits, size * unit taking up 1 byte", () => {
          const segment = Type.bitstringSegment(Type.string("全息图"), {
            type: "binary",
            size: Type.integer(3),
            unit: 2,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);
          const expectedBytes = new Uint8Array([228]);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: null,
            bytes: expectedBytes,
            bitOffset: 0,
            leftoverBitCount: 6,
            hex: null,
          });
        });

        it("with leftover bits, size * unit taking up 2 bytes", () => {
          const segment = Type.bitstringSegment(Type.string("全息图"), {
            type: "binary",
            size: Type.integer(7),
            unit: 2,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);
          const expectedBytes = new Uint8Array([229, 132]);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: null,
            bytes: expectedBytes,
            bitOffset: 0,
            leftoverBitCount: 6,
            hex: null,
          });
        });

        it("with leftover bits, size * unit taking up 3 bytes", () => {
          const segment = Type.bitstringSegment(Type.string("全息图"), {
            type: "binary",
            size: Type.integer(11),
            unit: 2,
          });

          const result = Bitstring.fromSegmentWithStringValue(segment);
          const expectedBytes = new Uint8Array([229, 133, 168]);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: null,
            bytes: expectedBytes,
            bitOffset: 0,
            leftoverBitCount: 6,
            hex: null,
          });
        });

        it("with leftover bits, size * unit taking up 10 (many) bytes", () => {
          const segment = Type.bitstringSegment(
            Type.string("全息图全息图全息图"),
            {
              type: "binary",
              size: Type.integer(39),
              unit: 2,
            },
          );

          const result = Bitstring.fromSegmentWithStringValue(segment);

          const expectedBytes = new Uint8Array([
            229, 133, 168, 230, 129, 175, 229, 155, 190, 228,
          ]);

          assert.deepStrictEqual(result, {
            type: "bitstring",
            text: null,
            bytes: expectedBytes,
            bitOffset: 0,
            leftoverBitCount: 6,
            hex: null,
          });
        });
      });
    });
  });

  describe("fromText()", () => {
    it("well-formed text", () => {
      const result = Bitstring.fromText("Hologram");

      const expected = {
        type: "bitstring",
        text: "Hologram",
        bytes: null,
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("whole surrogate pair", () => {
      const result = Bitstring.fromText("a\uD83D\uDE00");

      assert.equal(result.text, "a😀");
    });

    it("lone high surrogate", () => {
      const result = Bitstring.fromText("a\uD83D");

      assert.equal(result.text, "a\uFFFD");

      assert.deepStrictEqual(
        Bitstring.toBytes(result),
        new Uint8Array([97, 0xef, 0xbf, 0xbd]),
      );
    });

    it("lone low surrogate", () => {
      const result = Bitstring.fromText("\uDE00a");

      assert.equal(result.text, "\uFFFDa");

      assert.deepStrictEqual(
        Bitstring.toBytes(result),
        new Uint8Array([0xef, 0xbf, 0xbd, 97]),
      );
    });

    it("text starting with a byte order mark and holding a lone surrogate", () => {
      const result = Bitstring.fromText("\uFEFF\uD83Da");

      assert.equal(result.text, "\uFEFF\uFFFDa");
    });
  });

  describe("fromUtf8Runs()", () => {
    it("no runs", () => {
      const result = Bitstring.fromUtf8Runs([]);

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("text and byte runs", () => {
      const result = Bitstring.fromUtf8Runs([
        "aÉ",
        new Uint8Array([255, 254]),
        "b",
      ]);

      Bitstring.maybeSetBytesFromText(result);

      assert.deepStrictEqual(
        result.bytes,
        new Uint8Array([97, 0xc3, 0x89, 255, 254, 98]),
      );
    });
  });

  it("fromWellFormedText()", () => {
    const result = Bitstring.fromWellFormedText("a😀");

    const expected = {
      type: "bitstring",
      text: "a😀",
      bytes: null,
      bitOffset: 0,
      leftoverBitCount: 0,
      hex: null,
    };

    assert.deepStrictEqual(result, expected);
  });

  describe("getUtf8SequenceLength()", () => {
    it("returns 1 for 0x41 (ASCII)", () => {
      assert.equal(Bitstring.getUtf8SequenceLength(0x41), 1);
    });

    it("returns 2 for 0xC2 (2-byte leader)", () => {
      assert.equal(Bitstring.getUtf8SequenceLength(0xc2), 2);
    });

    it("returns 3 for 0xE0 (3-byte leader)", () => {
      assert.equal(Bitstring.getUtf8SequenceLength(0xe0), 3);
    });

    it("returns 4 for 0xF0 (4-byte leader)", () => {
      assert.equal(Bitstring.getUtf8SequenceLength(0xf0), 4);
    });

    it("returns false for 0xC0 (invalid: overlong encoding)", () => {
      assert.equal(Bitstring.getUtf8SequenceLength(0xc0), false);
    });

    it("returns false for 0xF5 (invalid: > U+10FFFF)", () => {
      assert.equal(Bitstring.getUtf8SequenceLength(0xf5), false);
    });

    it("returns false for 0x80 (invalid: continuation byte)", () => {
      assert.equal(Bitstring.getUtf8SequenceLength(0x80), false);
    });
  });

  describe("indexOfBytes()", () => {
    const subject = Bitstring.fromBytes([97, 255, 98, 255, 98]);

    it("found at the start", () => {
      const pattern = Bitstring.fromBytes([97, 255]);

      assert.equal(Bitstring.indexOfBytes(subject, pattern, 0), 0);
    });

    it("found later", () => {
      const pattern = Bitstring.fromBytes([255, 98]);

      assert.equal(Bitstring.indexOfBytes(subject, pattern, 0), 1);
    });

    it("not found", () => {
      const pattern = Bitstring.fromBytes([98, 97]);

      assert.equal(Bitstring.indexOfBytes(subject, pattern, 0), -1);
    });

    it("fromByte skips an earlier match", () => {
      const pattern = Bitstring.fromBytes([255, 98]);

      assert.equal(Bitstring.indexOfBytes(subject, pattern, 2), 3);
    });

    it("pattern longer than the subject", () => {
      const shortSubject = Bitstring.fromBytes([97, 255]);
      const pattern = Bitstring.fromBytes([97, 255, 98]);

      assert.equal(Bitstring.indexOfBytes(shortSubject, pattern, 0), -1);
    });

    it("text-only inputs", () => {
      const textSubject = Type.bitstring("aÉbÉ");
      textSubject.bytes = null;

      const pattern = Type.bitstring("bÉ");
      pattern.bytes = null;

      assert.equal(Bitstring.indexOfBytes(textSubject, pattern, 0), 3);
    });

    it("views not starting at bit 0", () => {
      const view = bitstringView([97, 255, 98, 255, 98], 5);
      const pattern = bitstringView([255, 98], 1);

      assert.equal(Bitstring.indexOfBytes(view, pattern, 2), 3);
    });
  });

  describe("isEmpty()", () => {
    describe("empty", () => {
      it("with text field", () => {
        const bitstring = Type.bitstring("");
        bitstring.bytes = null;

        assert.isTrue(Bitstring.isEmpty(bitstring));
      });

      it("with bytes field", () => {
        const bitstring = Type.bitstring([]);
        bitstring.text = null;

        assert.isTrue(Bitstring.isEmpty(bitstring));
      });
    });

    describe("non-empty", () => {
      it("with text field", () => {
        const bitstring = Type.bitstring("abc");
        bitstring.bytes = null;

        assert.isFalse(Bitstring.isEmpty(bitstring));
      });

      it("with bytes field", () => {
        const bitstring = Type.bitstring([1, 0, 1]);
        bitstring.text = null;

        assert.isFalse(Bitstring.isEmpty(bitstring));
      });

      it("decoded byte order mark", () => {
        const bitstring = Bitstring.fromBytes([0xef, 0xbb, 0xbf]);
        Bitstring.toText(bitstring);

        assert.isFalse(Bitstring.isEmpty(bitstring));
      });
    });
  });

  describe("isMatchContext()", () => {
    it("match context", () => {
      const context = Bitstring.startMatch(Bitstring.fromBytes([1, 2]));

      assert.isTrue(Bitstring.isMatchContext(context));
    });

    it("bitstring", () => {
      assert.isFalse(Bitstring.isMatchContext(Bitstring.fromBytes([1, 2])));
    });
  });

  describe("isPrintableCodePoint()", () => {
    it("code point in range 0x20..0x7E", () => {
      assert.isTrue(Bitstring.isPrintableCodePoint(40));
    });

    it("code point not in range 0x20..0x7E", () => {
      assert.isFalse(Bitstring.isPrintableCodePoint(128));
    });

    it("code point in range 0xA0..0xD7FF", () => {
      assert.isTrue(Bitstring.isPrintableCodePoint(170));
    });

    it("code point not in range 0xA0..0xD7FF", () => {
      assert.isFalse(Bitstring.isPrintableCodePoint(55296));
    });

    it("code point in range 0xE000..0xFFFD", () => {
      assert.isTrue(Bitstring.isPrintableCodePoint(58000));
    });

    it("code point not in range 0xE000..0xFFFD", () => {
      assert.isFalse(Bitstring.isPrintableCodePoint(65534));
    });

    it("code point in range 0x10000..0x10FFFF", () => {
      assert.isTrue(Bitstring.isPrintableCodePoint(66000));
    });

    it("code point not in range 0x10000..0x10FFFF", () => {
      assert.isFalse(Bitstring.isPrintableCodePoint(1114112));
    });

    it("one of special printable chars", () => {
      assert.isTrue(Bitstring.isPrintableCodePoint(10));
    });

    it("not one of special printable chars", () => {
      assert.isFalse(Bitstring.isPrintableCodePoint(14));
    });
  });

  describe("isText()", () => {
    describe("based on text field", () => {
      it("empty text", () => {
        const bitstring = Type.bitstring("");
        assert.isTrue(Bitstring.isText(bitstring));
      });

      it("ASCII text", () => {
        const bitstring = Type.bitstring("abc");
        assert.isTrue(Bitstring.isText(bitstring));
      });

      it("Unicode text", () => {
        const bitstring = Type.bitstring("全息图");
        assert.isTrue(Bitstring.isText(bitstring));
      });
    });

    describe("based on bytes field", () => {
      it("empty text", () => {
        const bitstring = Type.bitstring([]);
        assert.isTrue(Bitstring.isText(bitstring));
      });

      it("ASCII text", () => {
        const bitstring = Bitstring.fromBytes([97, 98, 99]);
        assert.isTrue(Bitstring.isText(bitstring));
      });

      it("Unicode text", () => {
        const bitstring = Bitstring.fromBytes([
          229, 133, 168, 230, 129, 175, 229, 155, 190,
        ]);

        assert.isTrue(Bitstring.isText(bitstring));
      });

      it("not bitstring", () => {
        const term = Type.integer(123);
        assert.isFalse(Bitstring.isText(term));
      });

      it("non-binary bitstring", () => {
        const bitstring = Type.bitstring([1, 0, 1]);
        assert.isFalse(Bitstring.isText(bitstring));
      });

      it("with invalid code point", () => {
        const bitstring = Bitstring.fromBytes([255]);
        assert.isFalse(Bitstring.isText(bitstring));
      });
    });

    it("view not starting at bit 0", () => {
      const view = bitstringView([97, 98], 3);

      assert.isTrue(Bitstring.isText(view));
      assert.strictEqual(Bitstring.toText(view), "ab");
      assert.isFalse(Bitstring.isText(bitstringView([97, 255], 3)));
    });
  });

  describe("isUnicodeScalarValue()", () => {
    it("integer that is a scalar value", () => {
      // a = 97
      assert.isTrue(Bitstring.isUnicodeScalarValue(97));
    });

    it("integer below the surrogate range", () => {
      assert.isTrue(Bitstring.isUnicodeScalarValue(0xd7ff));
    });

    it("integer at the start of the surrogate range", () => {
      assert.isFalse(Bitstring.isUnicodeScalarValue(0xd800));
    });

    it("integer at the end of the surrogate range", () => {
      assert.isFalse(Bitstring.isUnicodeScalarValue(0xdfff));
    });

    it("integer above the surrogate range", () => {
      assert.isTrue(Bitstring.isUnicodeScalarValue(0xe000));
    });

    it("bigint in the surrogate range", () => {
      assert.isFalse(Bitstring.isUnicodeScalarValue(0xd800n));
    });

    it("integer that is not a valid code point", () => {
      // Max Unicode code point value is 1,114,112
      assert.isFalse(Bitstring.isUnicodeScalarValue(1114113));
    });

    it("not an integer or a bigint", () => {
      assert.isFalse(Bitstring.isUnicodeScalarValue("abc"));
    });
  });

  describe("leadingUtf8Runs()", () => {
    it("text-backed", () => {
      const bitstring = Type.bitstring("abcdef");

      assert.deepStrictEqual(Bitstring.leadingUtf8Runs(bitstring, 2), ["abcd"]);
      assert.isNull(bitstring.bytes);
    });

    it("text-backed, characters of 2 UTF-16 code units", () => {
      const bitstring = Type.bitstring("😀😁😂");

      assert.deepStrictEqual(Bitstring.leadingUtf8Runs(bitstring, 2), ["😀😁"]);
    });

    it("bytes-backed", () => {
      const bitstring = Bitstring.fromBytes([97, 98, 99, 100, 101, 102]);

      assert.deepStrictEqual(Bitstring.leadingUtf8Runs(bitstring, 1), ["abcd"]);
      assert.isNull(bitstring.text);
    });

    it("bytes-backed, not starting at bit 0", () => {
      const bitstring = bitstringView([97, 255, 98, 99, 100, 101], 5);

      assert.deepStrictEqual(Bitstring.leadingUtf8Runs(bitstring, 1), [
        "a",
        new Uint8Array([255]),
        "bc",
      ]);
    });

    it("bytes-backed, known not to be text", () => {
      const bitstring = Bitstring.fromBytes([97, 98, 99, 100, 255]);
      Bitstring.markNotText(bitstring);

      assert.deepStrictEqual(Bitstring.leadingUtf8Runs(bitstring, 1), ["abcd"]);
    });

    it("invalid bytes", () => {
      const bitstring = Bitstring.fromBytes([255, 97, 254, 253, 98]);

      assert.deepStrictEqual(Bitstring.leadingUtf8Runs(bitstring, 1), [
        new Uint8Array([255]),
        "a",
        new Uint8Array([254, 253]),
      ]);
    });

    it("character cut at the end of the part", () => {
      // "全😀"
      const bytes = [0xe5, 0x85, 0xa8, 0xf0, 0x9f, 0x98, 0x80];

      assert.deepStrictEqual(
        Bitstring.leadingUtf8Runs(Type.bitstring("a😀b"), 1),
        ["a\uD83D"],
      );

      assert.deepStrictEqual(
        Bitstring.leadingUtf8Runs(Bitstring.fromBytes(bytes), 1),
        ["全", new Uint8Array([0xf0])],
      );
    });

    it("count past the end", () => {
      const bytes = [97, 98, 255];

      for (const count of [3, 100, Infinity]) {
        assert.deepStrictEqual(
          Bitstring.leadingUtf8Runs(Type.bitstring("abc"), count),
          ["abc"],
        );

        assert.deepStrictEqual(
          Bitstring.leadingUtf8Runs(Bitstring.fromBytes(bytes), count),
          ["ab", new Uint8Array([255])],
        );
      }
    });

    it("no characters", () => {
      for (const [bitstring, count] of [
        [Type.bitstring("abc"), 0],
        [Bitstring.fromBytes([97, 98]), 0],
        [Type.bitstring(""), 1],
        [Bitstring.fromBytes([]), 1],
      ]) {
        assert.deepStrictEqual(Bitstring.leadingUtf8Runs(bitstring, count), []);
      }
    });
  });

  describe("leftoverBitCount()", () => {
    it("binary", () => {
      const bitstring = Bitstring.fromBytes([1, 2]);
      assert.strictEqual(Bitstring.leftoverBitCount(bitstring), 0);
    });

    it("bitstring that is not a binary", () => {
      const bitstring = Type.bitstring([1, 0, 1]);
      assert.strictEqual(Bitstring.leftoverBitCount(bitstring), 3);
    });
  });

  describe("markNotText()", () => {
    it("makes toText() give false without decoding", () => {
      const bitstring = Bitstring.fromBytes([97, 98]);
      Bitstring.markNotText(bitstring);

      assert.isFalse(Bitstring.toText(bitstring));
    });
  });

  describe("matchBitstring()", () => {
    const bitstring = Bitstring.fromBytes([0xa5, 0x3c, 0xf0]);

    it("aligned", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 8;

      const result = Bitstring.matchBitstring(context, 12);

      assert.deepStrictEqual(result, Bitstring.fromBytes([0x3c, 0xf0], 4));
      assert.strictEqual(context.offset, 20);
    });

    it("unaligned", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 3;

      const result = Bitstring.matchBitstring(context, 16);

      assert.strictEqual(result.bytes.buffer, bitstring.bytes.buffer);
      assertSameBits(result, Bitstring.fromBytes([0x29, 0xe7]));
      assert.strictEqual(context.offset, 19);
    });

    it("empty", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 5;

      const result = Bitstring.matchBitstring(context, 0);

      assert.deepStrictEqual(result, Bitstring.fromBytes([]));
      assert.strictEqual(context.offset, 5);
    });

    it("whole", () => {
      const context = Bitstring.startMatch(bitstring);

      const result = Bitstring.matchBitstring(context, 24);

      assert.strictEqual(result, bitstring);
      assert.strictEqual(context.offset, 24);
    });
  });

  describe("matchContextBitSize()", () => {
    const bitstring = Bitstring.fromBytes([0xa5, 0x3c]);

    it("0 remaining bits", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 16;

      assert.deepStrictEqual(
        Bitstring.matchContextBitSize(context),
        Type.integer(0),
      );
    });

    it("4 remaining bits", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 12;

      assert.deepStrictEqual(
        Bitstring.matchContextBitSize(context),
        Type.integer(4),
      );
    });

    it("12 remaining bits", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 4;

      assert.deepStrictEqual(
        Bitstring.matchContextBitSize(context),
        Type.integer(12),
      );
    });
  });

  describe("matchContextByteSize()", () => {
    const bitstring = Bitstring.fromBytes([0xa5, 0x3c]);

    it("0 remaining bits", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 16;

      assert.deepStrictEqual(
        Bitstring.matchContextByteSize(context),
        Type.integer(0),
      );
    });

    it("4 remaining bits", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 12;

      assert.deepStrictEqual(
        Bitstring.matchContextByteSize(context),
        Type.integer(1),
      );
    });

    it("12 remaining bits", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 4;

      assert.deepStrictEqual(
        Bitstring.matchContextByteSize(context),
        Type.integer(2),
      );
    });
  });

  describe("matchEquals()", () => {
    const data = Bitstring.fromBytes([0xa5, 0x3c, 0xf0, 0x0f, 0x81]);

    it("equal", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 3;

      assert.isTrue(Bitstring.matchEquals(context, 5, 5));
      assert.strictEqual(context.offset, 8);
    });

    it("not equal", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 3;

      assert.isFalse(Bitstring.matchEquals(context, 5, 6));
      assert.strictEqual(context.offset, 8);
    });

    it("31 bits at offset 0", () => {
      const context = Bitstring.startMatch(data);

      assert.isTrue(Bitstring.matchEquals(context, 31, 1386117127));
      assert.strictEqual(context.offset, 31);
    });

    it("9 bits at offset 31", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 31;

      assert.isTrue(Bitstring.matchEquals(context, 9, 385));
      assert.strictEqual(context.offset, 40);
    });

    it("31 bits at offset 7 with the top bits set", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x81, 0xfe, 0xdc, 0xba, 0x98]),
      );

      context.offset = 7;

      assert.isTrue(Bitstring.matchEquals(context, 31, 2142711462));
      assert.strictEqual(context.offset, 38);
    });

    it("view not starting at bit 0 isn't aligned", () => {
      const view = bitstringView([0xa5, 0x3c, 0xf0], 3);
      const viewBytes = view.bytes;
      const context = Bitstring.startMatch(view);
      context.offset = 3;

      assert.isTrue(Bitstring.matchEquals(context, 13, 0x053c));
      assert.isTrue(Bitstring.matchEquals(context, 8, 0xf0));
      assert.strictEqual(view.bytes, viewBytes);
      assert.strictEqual(view.bitOffset, 3);
    });
  });

  describe("matchFloat()", () => {
    const data = Bitstring.fromBytes([
      0x3f, 0xf8, 0, 0, 0, 0, 0, 0, 0xc0, 0x10, 0, 0, 0x3e, 0, 0x07,
    ]);

    const nonFinite = [
      ["16-bit infinity", [0x7c, 0x00]],
      ["16-bit -infinity", [0xfc, 0x00]],
      ["16-bit NaN", [0x7c, 0x01]],
      ["32-bit infinity", [0x7f, 0x80, 0, 0]],
      ["32-bit -infinity", [0xff, 0x80, 0, 0]],
      ["32-bit NaN", [0x7f, 0xc0, 0, 0]],
      ["64-bit infinity", [0x7f, 0xf0, 0, 0, 0, 0, 0, 0]],
      ["64-bit -infinity", [0xff, 0xf0, 0, 0, 0, 0, 0, 0]],
      ["64-bit NaN", [0x7f, 0xf8, 0, 0, 0, 0, 0, 0]],
    ];

    it("0 bits", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 5;

      const result = Bitstring.matchFloat(context, 0, false);

      assert.deepStrictEqual(result, Type.float(0));
      assert.strictEqual(context.offset, 5);
    });

    it("16 bits, big-endian", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 96;

      const result = Bitstring.matchFloat(context, 16, false);

      assert.deepStrictEqual(result, Type.float(1.5));
      assert.strictEqual(context.offset, 112);
    });

    it("16 bits, little-endian", () => {
      const context = Bitstring.startMatch(Bitstring.fromBytes([0x00, 0x3e]));

      const result = Bitstring.matchFloat(context, 16, true);

      assert.deepStrictEqual(result, Type.float(1.5));
      assert.strictEqual(context.offset, 16);
    });

    it("32 bits, big-endian", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 64;

      const result = Bitstring.matchFloat(context, 32, false);

      assert.deepStrictEqual(result, Type.float(-2.25));
      assert.strictEqual(context.offset, 96);
    });

    it("32 bits, little-endian", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0, 0, 0x10, 0xc0]),
      );

      const result = Bitstring.matchFloat(context, 32, true);

      assert.deepStrictEqual(result, Type.float(-2.25));
      assert.strictEqual(context.offset, 32);
    });

    it("64 bits, big-endian", () => {
      const context = Bitstring.startMatch(data);

      const result = Bitstring.matchFloat(context, 64, false);

      assert.deepStrictEqual(result, Type.float(1.5));
      assert.strictEqual(context.offset, 64);
    });

    it("64 bits, little-endian", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0, 0, 0, 0, 0, 0, 0xf8, 0x3f]),
      );

      const result = Bitstring.matchFloat(context, 64, true);

      assert.deepStrictEqual(result, Type.float(1.5));
      assert.strictEqual(context.offset, 64);
    });

    it("unaligned", () => {
      // 1.5 as a 64-bit float, after 3 zero bits.
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x07, 0xff, 0, 0, 0, 0, 0, 0, 0]),
      );

      context.offset = 3;

      const result = Bitstring.matchFloat(context, 64, false);

      assert.deepStrictEqual(result, Type.float(1.5));
      assert.strictEqual(context.offset, 67);
    });

    it("8 bits", () => {
      const context = Bitstring.startMatch(data);

      assert.isNull(Bitstring.matchFloat(context, 8, false));
      assert.strictEqual(context.offset, 0);
    });

    it("24 bits", () => {
      const context = Bitstring.startMatch(data);

      assert.isNull(Bitstring.matchFloat(context, 24, false));
      assert.strictEqual(context.offset, 0);
    });

    for (const [name, bytes] of nonFinite) {
      it(`${name}, big-endian`, () => {
        const context = Bitstring.startMatch(
          Bitstring.fromBytes([...bytes, 7]),
        );

        assert.isNull(Bitstring.matchFloat(context, bytes.length * 8, false));
        assert.strictEqual(context.offset, 0);
      });

      it(`${name}, little-endian`, () => {
        const context = Bitstring.startMatch(
          Bitstring.fromBytes([...bytes].reverse()),
        );

        assert.isNull(Bitstring.matchFloat(context, bytes.length * 8, true));
        assert.strictEqual(context.offset, 0);
      });
    }
  });

  describe("matchInteger()", () => {
    const data = Bitstring.fromBytes([
      0xa5, 0x3c, 0xf0, 0x0f, 0x81, 0x7e, 0xc3, 0x5a, 0x99, 0x66, 0xff, 0x01,
      0x80, 0x12, 0x34,
    ]);

    const topBitsData = Bitstring.fromBytes([0x7f, 0xfe, 0xdc, 0xba, 0x98]);
    const spanData = Bitstring.fromBytes([0x81, 0xfe, 0xdc, 0xba, 0x98, 0x76]);

    it("size 0", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 0, false, false);

      assert.deepStrictEqual(result, Type.integer(0n));
      assert.strictEqual(context.offset, 0);
    });

    it("size 1", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 1, false, false);

      assert.deepStrictEqual(result, Type.integer(1n));
      assert.strictEqual(context.offset, 1);
    });

    it("size 7, unaligned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 1;

      const result = Bitstring.matchInteger(context, 7, false, false);

      assert.deepStrictEqual(result, Type.integer(37n));
      assert.strictEqual(context.offset, 8);
    });

    it("size 8, unsigned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 8, false, false);

      assert.deepStrictEqual(result, Type.integer(165n));
      assert.strictEqual(context.offset, 8);
    });

    it("size 8, signed", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 8, true, false);

      assert.deepStrictEqual(result, Type.integer(-91n));
      assert.strictEqual(context.offset, 8);
    });

    it("size 16, big, unsigned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 16, false, false);

      assert.deepStrictEqual(result, Type.integer(42300n));
      assert.strictEqual(context.offset, 16);
    });

    it("size 16, big, signed", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 16, true, false);

      assert.deepStrictEqual(result, Type.integer(-23236n));
      assert.strictEqual(context.offset, 16);
    });

    it("size 16, little, unsigned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 16, false, true);

      assert.deepStrictEqual(result, Type.integer(15525n));
      assert.strictEqual(context.offset, 16);
    });

    it("size 16, little, signed", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 16, true, true);

      assert.deepStrictEqual(result, Type.integer(15525n));
      assert.strictEqual(context.offset, 16);
    });

    it("size 16, unaligned, big, unsigned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 3;

      const result = Bitstring.matchInteger(context, 16, false, false);

      assert.deepStrictEqual(result, Type.integer(10727n));
      assert.strictEqual(context.offset, 19);
    });

    it("size 16, unaligned, little, signed", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 3;

      const result = Bitstring.matchInteger(context, 16, true, true);

      assert.deepStrictEqual(result, Type.integer(-6359n));
      assert.strictEqual(context.offset, 19);
    });

    it("size 24, unaligned, little, signed", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 5;

      const result = Bitstring.matchInteger(context, 24, true, true);

      assert.deepStrictEqual(result, Type.integer(106151n));
      assert.strictEqual(context.offset, 29);
    });

    it("size 32, big, signed", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 32, true, false);

      assert.deepStrictEqual(result, Type.integer(-1522733041n));
      assert.strictEqual(context.offset, 32);
    });

    it("size 32, little, unsigned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 32, false, true);

      assert.deepStrictEqual(result, Type.integer(267402405n));
      assert.strictEqual(context.offset, 32);
    });

    it("size 32 at offset 1 with the top bits set, unsigned", () => {
      const context = Bitstring.startMatch(topBitsData);
      context.offset = 1;

      const result = Bitstring.matchInteger(context, 32, false, false);

      assert.deepStrictEqual(result, Type.integer(4294818165n));
      assert.strictEqual(context.offset, 33);
    });

    it("size 32 at offset 1 with the top bits set, signed", () => {
      const context = Bitstring.startMatch(topBitsData);
      context.offset = 1;

      const result = Bitstring.matchInteger(context, 32, true, false);

      assert.deepStrictEqual(result, Type.integer(-149131n));
      assert.strictEqual(context.offset, 33);
    });

    it("size 32 at offset 7 with the top bits set, unsigned", () => {
      const context = Bitstring.startMatch(spanData);
      context.offset = 7;

      const result = Bitstring.matchInteger(context, 32, false, false);

      assert.deepStrictEqual(result, Type.integer(4285422924n));
      assert.strictEqual(context.offset, 39);
    });

    it("size 32 at offset 7 with the top bits set, signed", () => {
      const context = Bitstring.startMatch(spanData);
      context.offset = 7;

      const result = Bitstring.matchInteger(context, 32, true, false);

      assert.deepStrictEqual(result, Type.integer(-9544372n));
      assert.strictEqual(context.offset, 39);
    });

    it("size 32 at offset 7, little", () => {
      const context = Bitstring.startMatch(spanData);
      context.offset = 7;

      const result = Bitstring.matchInteger(context, 32, false, true);

      assert.deepStrictEqual(result, Type.integer(1281191679n));
      assert.strictEqual(context.offset, 39);
    });

    it("size 33", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 33, false, false);

      assert.deepStrictEqual(result, Type.integer(5544468511n));
      assert.strictEqual(context.offset, 33);
    });

    it("size 64, unaligned, big, unsigned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 3;

      const result = Bitstring.matchInteger(context, 64, false, false);

      assert.deepStrictEqual(result, Type.integer(3019523345440185044n));
      assert.strictEqual(context.offset, 67);
    });

    it("size 64, unaligned, little, signed", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 3;

      const result = Bitstring.matchInteger(context, 64, true, true);

      assert.deepStrictEqual(result, Type.integer(-3162945259080456407n));
      assert.strictEqual(context.offset, 67);
    });

    it("size 70, big, unsigned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 4;

      const result = Bitstring.matchInteger(context, 70, false, false);

      assert.deepStrictEqual(result, Type.integer(386498988216343685733n));
      assert.strictEqual(context.offset, 74);
    });

    it("size 70, little, signed", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 2;

      const result = Bitstring.matchInteger(context, 70, true, true);

      assert.deepStrictEqual(result, Type.integer(468810641985402631060n));
      assert.strictEqual(context.offset, 72);
    });

    it("size 100, unsigned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 5;

      const result = Bitstring.matchInteger(context, 100, false, false);

      assert.deepStrictEqual(
        result,
        Type.integer(830000257163142751460976886528n),
      );
      assert.strictEqual(context.offset, 105);
    });

    it("size 100, signed", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 5;

      const result = Bitstring.matchInteger(context, 100, true, false);

      assert.deepStrictEqual(
        result,
        Type.integer(-437650343065086650035726318848n),
      );
      assert.strictEqual(context.offset, 105);
    });

    it("size 12, little, unsigned, aligned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 0;

      const result = Bitstring.matchInteger(context, 12, false, true);

      assert.deepStrictEqual(result, Type.integer(933n));
      assert.strictEqual(context.offset, 12);
    });

    it("size 12, little, unsigned, unaligned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 3;

      const result = Bitstring.matchInteger(context, 12, false, true);

      assert.deepStrictEqual(result, Type.integer(3625n));
      assert.strictEqual(context.offset, 15);
    });

    it("size 12, little, signed, aligned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 8;

      const result = Bitstring.matchInteger(context, 12, true, true);

      assert.deepStrictEqual(result, Type.integer(-196n));
      assert.strictEqual(context.offset, 20);
    });

    it("size 12, little, signed, unaligned", () => {
      const context = Bitstring.startMatch(data);
      context.offset = 4;

      const result = Bitstring.matchInteger(context, 12, true, true);

      assert.deepStrictEqual(result, Type.integer(-941n));
      assert.strictEqual(context.offset, 16);
    });

    it("text-backed binary", () => {
      const context = Bitstring.startMatch(Type.bitstring("żółw"));
      context.offset = 8;

      const result = Bitstring.matchInteger(context, 16, false, false);

      assert.deepStrictEqual(result, Type.integer(0xbcc3n));
      assert.strictEqual(context.offset, 24);
    });

    describe("view not starting at bit 0", () => {
      const viewOfData = () =>
        bitstringView([0xa5, 0x3c, 0xf0, 0x0f, 0x81, 0x7e], 3);

      it("big-endian, isn't aligned", () => {
        const view = viewOfData();
        const viewBytes = view.bytes;
        const context = Bitstring.startMatch(view);
        context.offset = 4;

        const result = Bitstring.matchInteger(context, 12, false, false);

        assert.deepStrictEqual(result, Type.integer(0x53cn));
        assert.strictEqual(context.offset, 16);
        assert.strictEqual(view.bytes, viewBytes);
        assert.strictEqual(view.bitOffset, 3);
      });

      it("little-endian, isn't aligned", () => {
        const view = viewOfData();
        const viewBytes = view.bytes;
        const context = Bitstring.startMatch(view);

        const result = Bitstring.matchInteger(context, 16, true, true);

        assert.deepStrictEqual(result, Type.integer(0x3ca5n));
        assert.strictEqual(context.offset, 16);
        assert.strictEqual(view.bytes, viewBytes);
        assert.strictEqual(view.bitOffset, 3);
      });

      it("over 32 bits", () => {
        const context = Bitstring.startMatch(viewOfData());
        context.offset = 4;

        const result = Bitstring.matchInteger(context, 40, false, false);

        assert.deepStrictEqual(result, Type.integer(0x53cf00f817n));
        assert.strictEqual(context.offset, 44);
      });

      it("after the source was aligned during the match", () => {
        const view = viewOfData();
        const context = Bitstring.startMatch(view);
        const contextBytes = context.bytes;

        // Something else reads the source's bytes, which aligns it
        Bitstring.toBytes(view);

        assert.strictEqual(view.bitOffset, 0);

        context.offset = 4;
        const result = Bitstring.matchInteger(context, 12, false, false);

        assert.deepStrictEqual(result, Type.integer(0x53cn));
        assert.strictEqual(context.bytes, contextBytes);
        assert.strictEqual(context.bytesBitOffset, 3);
      });
    });
  });

  describe("matchIntegerChecked()", () => {
    // 4194241 bits: one more than the largest magnitude the BEAM's integers hold.
    const byteCount = 524281;
    const limit = 1n << 4194240n;

    const ones = Bitstring.fromBytes(new Uint8Array(byteCount).fill(0xff), 1);
    const zeros = Bitstring.fromBytes(new Uint8Array(byteCount), 1);

    const oneThenZeros = Bitstring.fromBytes(
      new Uint8Array(byteCount).fill(0x80, 0, 1),
      1,
    );

    const oneZerosOne = Bitstring.fromBytes(
      new Uint8Array(byteCount).fill(0x80, 0, 1).fill(0x80, byteCount - 1),
      1,
    );

    it("small size", () => {
      const context = Bitstring.startMatch(Bitstring.fromBytes([0xa5, 0x3c]));
      context.offset = 4;

      const result = Bitstring.matchIntegerChecked(context, 8, true, false);

      assert.deepStrictEqual(result, Type.integer(0x53n));
      assert.strictEqual(context.offset, 12);
    });

    it("largest magnitude, unsigned", () => {
      const context = Bitstring.startMatch(ones);

      const result = Bitstring.matchIntegerChecked(
        context,
        4194240,
        false,
        false,
      );

      assert.deepStrictEqual(result, Type.integer(limit - 1n));
      assert.strictEqual(context.offset, 4194240);
    });

    it("magnitude too big, unsigned", () => {
      const context = Bitstring.startMatch(ones);

      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        false,
        false,
      );

      assert.isNull(result);
      assert.strictEqual(context.offset, 0);
    });

    it("magnitude too big, little", () => {
      const context = Bitstring.startMatch(ones);

      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        false,
        true,
      );

      assert.isNull(result);
      assert.strictEqual(context.offset, 0);
    });

    it("small value from a size past the limit, unsigned", () => {
      const context = Bitstring.startMatch(zeros);

      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        false,
        false,
      );

      assert.deepStrictEqual(result, Type.integer(0n));
      assert.strictEqual(context.offset, 4194241);
    });

    it("small value from a size past the limit, signed", () => {
      const context = Bitstring.startMatch(ones);

      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        true,
        false,
      );

      assert.deepStrictEqual(result, Type.integer(-1n));
      assert.strictEqual(context.offset, 4194241);
    });

    it("largest negative magnitude, signed", () => {
      const context = Bitstring.startMatch(oneZerosOne);

      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        true,
        false,
      );

      assert.deepStrictEqual(result, Type.integer(1n - limit));
      assert.strictEqual(context.offset, 4194241);
    });

    it("small negative value from a size past the limit, signed", () => {
      const bytes = new Uint8Array(byteCount).fill(0xff);
      bytes[byteCount - 2] = 0xfd;
      const context = Bitstring.startMatch(Bitstring.fromBytes(bytes, 1));

      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        true,
        false,
      );

      // The last 9 bits are 1_1111_1101 0... read as 11111101_1, so -5 in 9 bits.
      assert.deepStrictEqual(result, Type.integer(-5n));
      assert.strictEqual(context.offset, 4194241);
    });

    it("small value from a size past the limit, little", () => {
      const bytes = new Uint8Array(byteCount);
      bytes[0] = 0x05;
      const context = Bitstring.startMatch(Bitstring.fromBytes(bytes, 1));

      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        false,
        true,
      );

      assert.deepStrictEqual(result, Type.integer(5n));
      assert.strictEqual(context.offset, 4194241);
    });

    it("small negative value from a size past the limit, little signed", () => {
      const bytes = new Uint8Array(byteCount).fill(0xff);
      bytes[0] = 0xfb;
      const context = Bitstring.startMatch(Bitstring.fromBytes(bytes, 1));

      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        true,
        true,
      );

      assert.deepStrictEqual(result, Type.integer(-5n));
      assert.strictEqual(context.offset, 4194241);
    });

    it("negative magnitude too big, little signed", () => {
      const bytes = new Uint8Array(byteCount);
      bytes[byteCount - 1] = 0x80;
      const context = Bitstring.startMatch(Bitstring.fromBytes(bytes, 1));

      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        true,
        true,
      );

      assert.isNull(result);
      assert.strictEqual(context.offset, 0);
    });

    it("extra bits not all the sign bit, signed", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes(new Uint8Array(byteCount + 1).fill(0x40, 0, 1)),
      );

      const result = Bitstring.matchIntegerChecked(
        context,
        4194242,
        true,
        false,
      );

      assert.isNull(result);
      assert.strictEqual(context.offset, 0);
    });

    it("from an unaligned position", () => {
      const bytes = new Uint8Array(byteCount + 1);
      bytes[byteCount - 1] = 0x80;
      const context = Bitstring.startMatch(Bitstring.fromBytes(bytes, 4));
      context.offset = 3;

      // Reads bits 3 to 4194243, all zeros but bit 4194240, the fourth from the end.
      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        false,
        false,
      );

      assert.deepStrictEqual(result, Type.integer(8n));
      assert.strictEqual(context.offset, 4194244);
    });

    it("negative magnitude too big, signed", () => {
      const context = Bitstring.startMatch(oneThenZeros);

      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        true,
        false,
      );

      assert.isNull(result);
      assert.strictEqual(context.offset, 0);
    });
    it("view not starting at bit 0", () => {
      const context = Bitstring.startMatch(
        bitstringView(new Uint8Array(byteCount), 3, 1),
      );

      const result = Bitstring.matchIntegerChecked(
        context,
        4194241,
        false,
        false,
      );

      assert.deepStrictEqual(result, Type.integer(0n));
      assert.strictEqual(context.offset, 4194241);
    });
  });

  describe("matchSize()", () => {
    const bitstring = Bitstring.fromBytes([0xa5, 0x3c, 0xf0]);

    it("fits", () => {
      const context = Bitstring.startMatch(bitstring);
      assert.strictEqual(Bitstring.matchSize(context, Type.integer(5), 1), 5);
    });

    it("exactly the bits left", () => {
      const context = Bitstring.startMatch(bitstring);
      assert.strictEqual(Bitstring.matchSize(context, Type.integer(24), 1), 24);
    });

    it("one more than the bits left", () => {
      const context = Bitstring.startMatch(bitstring);
      assert.strictEqual(Bitstring.matchSize(context, Type.integer(25), 1), -1);
    });

    it("unit above 1", () => {
      const context = Bitstring.startMatch(bitstring);
      assert.strictEqual(Bitstring.matchSize(context, Type.integer(3), 8), 24);
      assert.strictEqual(Bitstring.matchSize(context, Type.integer(4), 7), -1);
    });

    it("size 0", () => {
      const context = Bitstring.startMatch(bitstring);
      assert.strictEqual(Bitstring.matchSize(context, Type.integer(0), 8), 0);
    });

    it("negative", () => {
      const context = Bitstring.startMatch(bitstring);
      assert.strictEqual(Bitstring.matchSize(context, Type.integer(-1), 1), -1);
    });

    it("huge", () => {
      const context = Bitstring.startMatch(bitstring);

      assert.strictEqual(
        Bitstring.matchSize(context, Type.integer(1n << 70n), 1),
        -1,
      );
    });

    it("float", () => {
      const context = Bitstring.startMatch(bitstring);
      assert.strictEqual(Bitstring.matchSize(context, Type.float(8.0), 1), -1);
    });

    it("atom", () => {
      const context = Bitstring.startMatch(bitstring);
      assert.strictEqual(Bitstring.matchSize(context, Type.atom("all"), 1), -1);
    });

    it("from a non-zero offset", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 5;

      assert.strictEqual(Bitstring.matchSize(context, Type.integer(19), 1), 19);
      assert.strictEqual(Bitstring.matchSize(context, Type.integer(20), 1), -1);
    });
  });

  describe("matchString()", () => {
    // "ab" followed by 101 in the top bits of a third byte, 19 bits in all.
    const string = Bitstring.fromBytes([0x61, 0x62, 0xa0]);

    it("aligned match", () => {
      const context = Bitstring.startMatch(Type.bitstring("abc"));

      assert.isTrue(Bitstring.matchString(context, 16, Type.bitstring("ab")));
      assert.strictEqual(context.offset, 16);
    });

    it("unaligned match", () => {
      // 3 zero bits, then "ab" and 101, then 2 more bits.
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x0c, 0x2c, 0x55]),
      );

      context.offset = 3;

      assert.isTrue(Bitstring.matchString(context, 19, string));
      assert.strictEqual(context.offset, 22);
    });

    it("view not starting at bit 0", () => {
      const context = Bitstring.startMatch(
        bitstringView([0x61, 0x62, 0xa0], 3, 3),
      );

      assert.isTrue(Bitstring.matchString(context, 19, string));
      assert.strictEqual(context.offset, 19);
    });

    it("text string", () => {
      const context = Bitstring.startMatch(Bitstring.fromBytes([0x61, 0x62]));

      assert.isTrue(Bitstring.matchString(context, 16, Type.bitstring("ab")));
      assert.strictEqual(context.offset, 16);
    });

    it("mismatch in the first byte", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x60, 0x62, 0xa0]),
      );

      assert.isFalse(Bitstring.matchString(context, 19, string));
      assert.strictEqual(context.offset, 0);
    });

    it("mismatch in the last whole byte", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x61, 0x63, 0xa0]),
      );

      assert.isFalse(Bitstring.matchString(context, 19, string));
      assert.strictEqual(context.offset, 0);
    });

    it("mismatch in the leftover bits only", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x61, 0x62, 0xc0]),
      );

      assert.isFalse(Bitstring.matchString(context, 19, string));
      assert.strictEqual(context.offset, 0);
    });

    it("ignores the bits after the leftover bits", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x61, 0x62, 0xbf]),
      );

      assert.isTrue(Bitstring.matchString(context, 19, string));
      assert.strictEqual(context.offset, 19);
    });

    it("too few bits left", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x61, 0x62, 0xa0], 2),
      );

      assert.isFalse(Bitstring.matchString(context, 19, string));
      assert.strictEqual(context.offset, 0);
    });

    it("0 bits", () => {
      const context = Bitstring.startMatch(Bitstring.fromBytes([0x61]));
      context.offset = 8;

      assert.isTrue(Bitstring.matchString(context, 0, Type.bitstring("")));
      assert.strictEqual(context.offset, 8);
    });

    it("mismatch from a non-zero offset leaves the offset", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x0c, 0x2c, 0x5d]),
      );
      context.offset = 3;

      assert.isFalse(Bitstring.matchString(context, 19, string));
      assert.strictEqual(context.offset, 3);
    });
  });

  describe("matchTail()", () => {
    const bitstring = Bitstring.fromBytes([0xa5, 0x3c], 4);

    it("at position 0", () => {
      const context = Bitstring.startMatch(bitstring);

      assert.strictEqual(Bitstring.matchTail(context), bitstring);
      assert.strictEqual(context.offset, 0);
    });

    it("mid-byte", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 3;

      const result = Bitstring.matchTail(context);

      assert.strictEqual(result.bytes.buffer, bitstring.bytes.buffer);
      assertSameBits(result, Bitstring.fromBytes([0x29, 0x80], 1));
      assert.strictEqual(context.offset, 3);
    });

    it("empty", () => {
      const context = Bitstring.startMatch(bitstring);
      context.offset = 12;

      assert.deepStrictEqual(
        Bitstring.matchTail(context),
        Bitstring.fromBytes([]),
      );

      assert.strictEqual(context.offset, 12);
    });
  });

  describe("matchUtf16()", () => {
    it("BMP unit, big-endian", () => {
      const context = Bitstring.startMatch(Bitstring.fromBytes([0x20, 0xac]));

      const result = Bitstring.matchUtf16(context, false);

      assert.deepStrictEqual(result, Type.integer(0x20ac));
      assert.strictEqual(context.offset, 16);
    });

    it("BMP unit, little-endian", () => {
      const context = Bitstring.startMatch(Bitstring.fromBytes([0xac, 0x20]));

      const result = Bitstring.matchUtf16(context, true);

      assert.deepStrictEqual(result, Type.integer(0x20ac));
      assert.strictEqual(context.offset, 16);
    });

    it("surrogate pair, big-endian", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0xd8, 0x3d, 0xde, 0x00, 0x41]),
      );

      const result = Bitstring.matchUtf16(context, false);

      assert.deepStrictEqual(result, Type.integer(0x1f600));
      assert.strictEqual(context.offset, 32);
    });

    it("surrogate pair, little-endian", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x3d, 0xd8, 0x00, 0xde]),
      );

      const result = Bitstring.matchUtf16(context, true);

      assert.deepStrictEqual(result, Type.integer(0x1f600));
      assert.strictEqual(context.offset, 32);
    });

    it("highest surrogate pair", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0xdb, 0xff, 0xdf, 0xff]),
      );

      const result = Bitstring.matchUtf16(context, false);

      assert.deepStrictEqual(result, Type.integer(0x10ffff));
      assert.strictEqual(context.offset, 32);
    });

    it("unit just past the surrogates", () => {
      const context = Bitstring.startMatch(Bitstring.fromBytes([0xe0, 0x00]));

      const result = Bitstring.matchUtf16(context, false);

      assert.deepStrictEqual(result, Type.integer(0xe000));
      assert.strictEqual(context.offset, 16);
    });

    it("unaligned position", () => {
      // 3 bits, then D83D DE00, then 5 bits.
      const context = Bitstring.startMatch(
        Bitstring.fromBytes(bitstringView([0xd8, 0x3d, 0xde, 0x00], 3).bytes),
      );

      context.offset = 3;

      const result = Bitstring.matchUtf16(context, false);

      assert.deepStrictEqual(result, Type.integer(0x1f600));
      assert.strictEqual(context.offset, 35);
    });

    it("view not starting at bit 0", () => {
      const context = Bitstring.startMatch(bitstringView([0xac, 0x20], 3));

      const result = Bitstring.matchUtf16(context, true);

      assert.deepStrictEqual(result, Type.integer(0x20ac));
      assert.strictEqual(context.offset, 16);
    });

    it("failures leave the offset", () => {
      const cases = [
        ["lone low surrogate", [0xdc, 0x00, 0x00, 0x41], false],
        ["lone low surrogate, little-endian", [0x00, 0xdc, 0x41, 0x00], true],
        ["high surrogate at the end", [0xd8, 0x3d], false],
        [
          "high surrogate and 15 bits",
          Bitstring.fromBytes([0xd8, 0x3d, 0xde, 0x00], 7),
          false,
        ],
        ["high surrogate and a non-low unit", [0xd8, 0x3d, 0x00, 0x41], false],
        [
          "high surrogate and another high one",
          [0xd8, 0x3d, 0xd8, 0x3d],
          false,
        ],
        [
          "high surrogate and a non-low unit, little-endian",
          [0x3d, 0xd8, 0x41, 0x00],
          true,
        ],
        ["15 bits", Bitstring.fromBytes([0x00, 0x41], 7), false],
        ["empty", [], false],
      ];

      for (const [name, bytes, isLittle] of cases) {
        const bitstring = Array.isArray(bytes)
          ? Bitstring.fromBytes([0xff, ...bytes])
          : Bitstring.concat([Bitstring.fromBytes([0xff]), bytes]);

        const context = Bitstring.startMatch(bitstring);
        context.offset = 8;

        assert.isNull(Bitstring.matchUtf16(context, isLittle), name);
        assert.strictEqual(context.offset, 8, name);
      }
    });
  });

  describe("matchUtf32()", () => {
    it("big-endian", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x00, 0x01, 0xf6, 0x00, 0x41]),
      );

      const result = Bitstring.matchUtf32(context, false);

      assert.deepStrictEqual(result, Type.integer(0x1f600));
      assert.strictEqual(context.offset, 32);
    });

    it("little-endian", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x00, 0xf6, 0x01, 0x00]),
      );

      const result = Bitstring.matchUtf32(context, true);

      assert.deepStrictEqual(result, Type.integer(0x1f600));
      assert.strictEqual(context.offset, 32);
    });

    it("0x10FFFF", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x00, 0x10, 0xff, 0xff]),
      );

      const result = Bitstring.matchUtf32(context, false);

      assert.deepStrictEqual(result, Type.integer(0x10ffff));
      assert.strictEqual(context.offset, 32);
    });

    it("unaligned position", () => {
      // 3 bits, then U+1F600, then 5 bits.
      const context = Bitstring.startMatch(
        Bitstring.fromBytes(bitstringView([0x00, 0x01, 0xf6, 0x00], 3).bytes),
      );

      context.offset = 3;

      const result = Bitstring.matchUtf32(context, false);

      assert.deepStrictEqual(result, Type.integer(0x1f600));
      assert.strictEqual(context.offset, 35);
    });

    it("view not starting at bit 0", () => {
      const context = Bitstring.startMatch(
        bitstringView([0x00, 0xf6, 0x01, 0x00], 3),
      );

      const result = Bitstring.matchUtf32(context, true);

      assert.deepStrictEqual(result, Type.integer(0x1f600));
      assert.strictEqual(context.offset, 32);
    });

    it("failures leave the offset", () => {
      const cases = [
        ["surrogate", [0x00, 0x00, 0xd8, 0x00], false],
        ["surrogate, little-endian", [0xff, 0xdf, 0x00, 0x00], true],
        ["0x110000", [0x00, 0x11, 0x00, 0x00], false],
        ["0x110000, little-endian", [0x00, 0x00, 0x11, 0x00], true],
        ["0xFFFFFFFF", [0xff, 0xff, 0xff, 0xff], false],
        ["31 bits", Bitstring.fromBytes([0x00, 0x00, 0x00, 0x41], 7), false],
        ["empty", [], false],
      ];

      for (const [name, bytes, isLittle] of cases) {
        const bitstring = Array.isArray(bytes)
          ? Bitstring.fromBytes([0xff, ...bytes])
          : Bitstring.concat([Bitstring.fromBytes([0xff]), bytes]);

        const context = Bitstring.startMatch(bitstring);
        context.offset = 8;

        assert.isNull(Bitstring.matchUtf32(context, isLittle), name);
        assert.strictEqual(context.offset, 8, name);
      }
    });
  });

  describe("matchUtf8()", () => {
    const widths = [
      ["1 byte", [0x41], 0x41],
      ["2 bytes", [0xc3, 0xa9], 0xe9],
      ["3 bytes", [0xe2, 0x82, 0xac], 0x20ac],
      ["4 bytes", [0xf0, 0x9f, 0x98, 0x80], 0x1f600],
      ["0x10FFFF", [0xf4, 0x8f, 0xbf, 0xbf], 0x10ffff],
    ];

    for (const [name, bytes, codePoint] of widths) {
      it(name, () => {
        const context = Bitstring.startMatch(
          Bitstring.fromBytes([...bytes, 0x41]),
        );

        const result = Bitstring.matchUtf8(context);

        assert.deepStrictEqual(result, Type.integer(codePoint));
        assert.strictEqual(context.offset, bytes.length * 8);
      });
    }

    it("non-zero position", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x41, 0xc3, 0xa9]),
      );

      context.offset = 8;

      const result = Bitstring.matchUtf8(context);

      assert.deepStrictEqual(result, Type.integer(0xe9));
      assert.strictEqual(context.offset, 24);
    });

    it("leaves the bits after the code point", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0xf4, 0x8f, 0xbf, 0xbf, 0x20], 3),
      );

      const result = Bitstring.matchUtf8(context);

      assert.deepStrictEqual(result, Type.integer(0x10ffff));
      assert.strictEqual(context.offset, 32);
    });

    it("ASCII before leftover bits", () => {
      const context = Bitstring.startMatch(
        Bitstring.fromBytes([0x41, 0x20], 3),
      );

      const result = Bitstring.matchUtf8(context);

      assert.deepStrictEqual(result, Type.integer(0x41));
      assert.strictEqual(context.offset, 8);
    });

    it("unaligned position", () => {
      // 3 bits, then U+20AC, then 5 bits.
      const context = Bitstring.startMatch(
        Bitstring.fromBytes(bitstringView([0xe2, 0x82, 0xac], 3).bytes),
      );

      context.offset = 3;

      const result = Bitstring.matchUtf8(context);

      assert.deepStrictEqual(result, Type.integer(0x20ac));
      assert.strictEqual(context.offset, 27);
    });

    it("view not starting at bit 0", () => {
      const context = Bitstring.startMatch(
        bitstringView([0xf0, 0x9f, 0x98, 0x80], 3),
      );

      const result = Bitstring.matchUtf8(context);

      assert.deepStrictEqual(result, Type.integer(0x1f600));
      assert.strictEqual(context.offset, 32);
    });

    it("failures leave the offset", () => {
      const cases = [
        ["empty", []],
        ["7 bits", Bitstring.fromBytes([0x41], 7)],
        ["continuation byte as lead", [0x80, 0x80]],
        ["0xFF", [0xff, 0x80]],
        ["0xC1", [0xc1, 0xbf]],
        ["0xF5", [0xf5, 0x80, 0x80, 0x80]],
        ["overlong 2 bytes", [0xc0, 0x80]],
        ["overlong 3 bytes", [0xe0, 0x80, 0x80]],
        ["overlong 4 bytes", [0xf0, 0x80, 0x80, 0x80]],
        ["surrogate", [0xed, 0xa0, 0x80]],
        ["past 0x10FFFF", [0xf4, 0x90, 0x80, 0x80]],
        ["cut short", [0xe2, 0x82]],
        [
          "cut short by leftover bits",
          Bitstring.fromBytes([0xe2, 0x82, 0xac], 7),
        ],
        ["broken continuation", [0xe2, 0x41, 0x41]],
      ];

      for (const [name, bytes] of cases) {
        const bitstring = Array.isArray(bytes)
          ? Bitstring.fromBytes([0x41, ...bytes])
          : Bitstring.concat([Bitstring.fromBytes([0x41]), bytes]);

        const context = Bitstring.startMatch(bitstring);
        context.offset = 8;

        assert.isNull(Bitstring.matchUtf8(context), name);
        assert.strictEqual(context.offset, 8, name);
      }
    });
  });

  describe("maybeResolveHex()", () => {
    it("when hex field is already set", () => {
      const bitstring = Type.bitstring("Hologram");
      bitstring.hex = "already_set";

      Bitstring.maybeResolveHex(bitstring);

      assert.equal(bitstring.hex, "already_set");
    });

    it("for empty bitstring", () => {
      const bitstring = Type.bitstring("");

      Bitstring.maybeResolveHex(bitstring);

      assert.equal(bitstring.hex, "");
    });

    it("for non-empty bitstring", () => {
      const bitstring = Type.bitstring("Hologram");

      Bitstring.maybeResolveHex(bitstring);

      assert.equal(bitstring.hex, "486f6c6f6772616d");
    });
  });

  describe("maybeSetBytesFromText()", () => {
    it("sets bytes when bytes is null", () => {
      const bitstring = Type.bitstring("abc");

      Bitstring.maybeSetBytesFromText(bitstring);
      assert.deepStrictEqual(bitstring.bytes, new Uint8Array([97, 98, 99]));
    });

    it("does nothing when bytes is already set", () => {
      const bitstring = Type.bitstring("abc");

      const existingBytes = new Uint8Array([1, 2, 3]);
      bitstring.bytes = existingBytes;

      Bitstring.maybeSetBytesFromText(bitstring);
      assert.strictEqual(bitstring.bytes, existingBytes);
    });

    it("handles empty string", () => {
      const bitstring = Type.bitstring("");

      Bitstring.maybeSetBytesFromText(bitstring);
      assert.deepStrictEqual(bitstring.bytes, new Uint8Array([]));
    });

    it("handles Unicode characters", () => {
      const bitstring = Type.bitstring("全息图");

      Bitstring.maybeSetBytesFromText(bitstring);

      assert.deepStrictEqual(
        bitstring.bytes,
        new Uint8Array([229, 133, 168, 230, 129, 175, 229, 155, 190]),
      );
    });
  });

  describe("maybeSetTextFromBytes()", () => {
    it("does nothing when text is already set to a string", () => {
      const bitstring = Type.bitstring("existing text");
      bitstring.bytes = new Uint8Array([97, 98, 99]); // "abc"

      Bitstring.maybeSetTextFromBytes(bitstring);
      assert.equal(bitstring.text, "existing text");
    });

    it("does nothing when text is already set to false", () => {
      const bitstring = Bitstring.fromBytes([97, 98, 99]); // "abc"
      bitstring.text = false;

      Bitstring.maybeSetTextFromBytes(bitstring);
      assert.isFalse(bitstring.text);
    });

    it("sets text from valid UTF-8 bytes", () => {
      const bitstring = Bitstring.fromBytes([97, 98, 99]); // "abc"

      Bitstring.maybeSetTextFromBytes(bitstring);
      assert.equal(bitstring.text, "abc");
    });

    it("keeps a leading byte order mark", () => {
      const bitstring = Bitstring.fromBytes([0xef, 0xbb, 0xbf, 97]);

      assert.equal(Bitstring.toText(bitstring), "\uFEFFa");
    });

    it("sets text to false for invalid UTF-8 bytes", () => {
      const bitstring = Bitstring.fromBytes([255, 255]); // Invalid UTF-8 sequence

      Bitstring.maybeSetTextFromBytes(bitstring);
      assert.isFalse(bitstring.text);
    });

    it("keeps a leading byte order mark", () => {
      const bitstring = Bitstring.fromBytes([0xef, 0xbb, 0xbf, 0x61]);

      Bitstring.maybeSetTextFromBytes(bitstring);
      assert.equal(bitstring.text, "\uFEFFa");
    });

    it("keeps a lone byte order mark", () => {
      const bitstring = Bitstring.fromBytes([0xef, 0xbb, 0xbf]);

      Bitstring.maybeSetTextFromBytes(bitstring);
      assert.equal(bitstring.text, "\uFEFF");
    });
  });

  describe("referencedByteCount()", () => {
    const testReferencedByteCount = (bitstring, expected) =>
      assert.strictEqual(Bitstring.referencedByteCount(bitstring), expected);

    it("bitstring made from text", () => {
      testReferencedByteCount(Bitstring.fromText("aż"), 3);
    });

    it("empty bitstring", () => {
      testReferencedByteCount(Bitstring.fromText(""), 0);
      testReferencedByteCount(Bitstring.fromBytes([]), 0);
    });

    it("bitstring with its own bytes", () => {
      testReferencedByteCount(Bitstring.fromBytes([1, 2, 3]), 3);
    });

    it("part of a larger bitstring", () => {
      const whole = Bitstring.fromBytes(new Uint8Array(100));

      testReferencedByteCount(Bitstring.takeChunk(whole, 8, 16), 100);
    });

    it("part that doesn't start at bit 0 stays unaligned", () => {
      const whole = Bitstring.fromBytes(new Uint8Array(100));

      // Spans all 100 bytes, but holds 99
      const part = Bitstring.takeChunk(whole, 1, 8 * 99);
      const partBytes = part.bytes;

      testReferencedByteCount(part, 100);

      assert.strictEqual(part.bytes, partBytes);
      assert.strictEqual(part.bitOffset, 1);
    });

    it("leftover bits, up to 512 bits", () => {
      testReferencedByteCount(Bitstring.fromBytes([0b10100000], 3), 0);
      testReferencedByteCount(Bitstring.fromBytes(new Uint8Array(64), 7), 63);
    });

    it("512 bits", () => {
      testReferencedByteCount(Bitstring.fromBytes(new Uint8Array(64)), 64);
    });

    it("leftover bits, above 512 bits", () => {
      testReferencedByteCount(Bitstring.fromBytes(new Uint8Array(65), 1), 65);
    });
  });

  describe("resolveSegmentSize()", () => {
    it("returns explicit size when size is specified", () => {
      const segment = Type.bitstringSegment(Type.integer(123), {
        type: "integer",
        size: Type.integer(16),
      });

      assert.equal(Bitstring.resolveSegmentSize(segment), 16);
    });

    it("calculates size for binary segment with string value", () => {
      const segment = Type.bitstringSegment(Type.string("全息图"), {
        type: "binary",
      });

      assert.equal(Bitstring.resolveSegmentSize(segment), 9);
    });

    it("calculates size for binary segment with bitstring value having not null text field", () => {
      const segment = Type.bitstringSegment(Type.bitstring("全息图"), {
        type: "binary",
      });

      assert.equal(Bitstring.resolveSegmentSize(segment), 9);
    });

    it("calculates size for binary segment with bitstring value having null text field", () => {
      const segment = Type.bitstringSegment(Bitstring.fromBytes([97, 98, 99]), {
        type: "binary",
      });

      assert.equal(Bitstring.resolveSegmentSize(segment), 3);
    });

    it("calculates size for binary segment with bitstring value that isn't valid UTF-8, text already read", () => {
      const value = Bitstring.fromBytes([255, 254]);
      Bitstring.maybeSetTextFromBytes(value);
      assert.isFalse(value.text);

      const segment = Type.bitstringSegment(value, {type: "binary"});

      assert.equal(Bitstring.resolveSegmentSize(segment), 2);
    });

    it("returns 64 for float segments by default", () => {
      const segment = Type.bitstringSegment(Type.float(123.45), {
        type: "float",
      });

      assert.equal(Bitstring.resolveSegmentSize(segment), 64);
    });

    it("returns 8 for integer segments by default", () => {
      const segment = Type.bitstringSegment(Type.integer(123), {
        type: "integer",
      });

      assert.equal(Bitstring.resolveSegmentSize(segment), 8);
    });

    it("returns null for segments of type that don't have default size", () => {
      const segment = Type.bitstringSegment(Type.bitstring("abc"), {
        type: "bitstring",
      });

      assert.isNull(Bitstring.resolveSegmentSize(segment));
    });

    it("calculates size for binary segment with decoded bitstring value starting with a byte order mark", () => {
      const bitstring = Bitstring.fromBytes([0xef, 0xbb, 0xbf, 97]);
      Bitstring.toText(bitstring);

      const segment = Type.bitstringSegment(bitstring, {type: "binary"});

      assert.equal(Bitstring.resolveSegmentSize(segment), 4);
    });

    it("calculates size for binary segment with bitstring value not starting at bit 0", () => {
      const view = bitstringView([97, 98, 99], 5);
      const viewBytes = view.bytes;
      const segment = Type.bitstringSegment(view, {type: "binary"});

      assert.equal(Bitstring.resolveSegmentSize(segment), 3);
      assert.strictEqual(view.bytes, viewBytes);
    });
  });

  describe("resolveSegmentUnit()", () => {
    it("returns explicit unit when it is specified", () => {
      const segment = Type.bitstringSegment(Type.integer(123), {
        type: "integer",
        unit: 16n,
      });

      assert.equal(Bitstring.resolveSegmentUnit(segment), 16);
    });

    it("returns 8 for binary segments by default", () => {
      const segment = Type.bitstringSegment(Type.bitstring("abc"), {
        type: "binary",
      });

      assert.equal(Bitstring.resolveSegmentUnit(segment), 8);
    });

    it("returns 1 for bitstring segments by default", () => {
      const segment = Type.bitstringSegment(Type.bitstring("abc"), {
        type: "bitstring",
      });

      assert.equal(Bitstring.resolveSegmentUnit(segment), 1);
    });

    it("returns 1 for float segments by default", () => {
      const segment = Type.bitstringSegment(Type.float(123.45), {
        type: "float",
      });

      assert.equal(Bitstring.resolveSegmentUnit(segment), 1);
    });

    it("returns 1 for integer segments by default", () => {
      const segment = Type.bitstringSegment(Type.integer(123), {
        type: "integer",
      });

      assert.equal(Bitstring.resolveSegmentUnit(segment), 1);
    });
  });

  describe("serialize()", () => {
    it("binary that is not a valid string", () => {
      const bitstring = Bitstring.fromBytes([255]);
      const result = Bitstring.serialize(bitstring);

      assert.equal(result, "b0ff");
    });

    it("bitstring with leftover bits", () => {
      const bitstring = Bitstring.fromBytes([1, 52, 103]);
      bitstring.leftoverBitCount = 5;

      const result = Bitstring.serialize(bitstring);

      assert.equal(result, "b5013460");
    });

    it("view not starting at bit 0 that is not a valid string", () => {
      const result = Bitstring.serialize(bitstringView([0xab, 0xf8], 3, 5));

      assert.equal(result, "b5abf8");
    });

    it("view not starting at bit 0 that is a valid string", () => {
      const result = Bitstring.serialize(bitstringView([97], 3));

      assert.equal(result, "sa");
    });

    it("string", () => {
      const bitstring = Type.bitstring("Hologram");
      const result = Bitstring.serialize(bitstring);

      assert.equal(result, "sHologram");
    });

    it("string, beyond ASCII", () => {
      const bitstring = Type.bitstring("zażółć 🎉");
      const result = Bitstring.serialize(bitstring);

      assert.equal(result, "szażółć 🎉");
    });

    it("string, built from bytes", () => {
      const bitstring = Bitstring.fromBytes([72, 111, 108, 111]);
      const result = Bitstring.serialize(bitstring);

      assert.equal(result, "sHolo");
    });

    it("string, empty", () => {
      const bitstring = Type.bitstring("");
      const result = Bitstring.serialize(bitstring);

      assert.equal(result, "s");
    });

    // Half of a surrogate pair is not valid text in any encoding, so the string holds U+FFFD in its
    // place.
    it("string holding a lone surrogate", () => {
      const bitstring = Type.bitstring("a\uD800b");
      const result = Bitstring.serialize(bitstring);

      assert.equal(result, "sa\uFFFDb");
    });

    it("string starting with a byte order mark", () => {
      const bitstring = Type.bitstring("\uFEFFA");
      const result = Bitstring.serialize(bitstring);

      assert.equal(result, "s\uFEFFA");
    });

    // The text taken from the bytes keeps the mark, which is data in a binary.
    it("string starting with a byte order mark, built from bytes", () => {
      const bitstring = Bitstring.fromBytes([0xef, 0xbb, 0xbf, 0x41]);
      const result = Bitstring.serialize(bitstring);

      assert.equal(result, "s\uFEFFA");
    });
  });

  describe("startMatch()", () => {
    it("binary", () => {
      const bitstring = Bitstring.fromBytes([1, 2, 3]);
      const context = Bitstring.startMatch(bitstring);

      assert.isTrue(Bitstring.isMatchContext(context));
      assert.strictEqual(context.bitstring, bitstring);
      assert.deepStrictEqual(context.bytes, new Uint8Array([1, 2, 3]));
      assert.strictEqual(context.bitCount, 24);
      assert.strictEqual(context.offset, 0);
    });

    it("bitstring with leftover bits", () => {
      const bitstring = Bitstring.fromBytes([1, 0xa0], 3);
      const context = Bitstring.startMatch(bitstring);

      assert.isTrue(Bitstring.isMatchContext(context));
      assert.strictEqual(context.bitstring, bitstring);
      assert.strictEqual(context.bitCount, 11);
      assert.strictEqual(context.offset, 0);
    });

    it("text-backed binary", () => {
      const bitstring = Type.bitstring("żółw");
      const context = Bitstring.startMatch(bitstring);

      assert.isTrue(Bitstring.isMatchContext(context));
      assert.strictEqual(context.bitstring, bitstring);

      assert.deepStrictEqual(
        context.bytes,
        new Uint8Array([0xc5, 0xbc, 0xc3, 0xb3, 0xc5, 0x82, 0x77]),
      );

      assert.strictEqual(context.bitCount, 56);
      assert.strictEqual(context.offset, 0);
    });

    it("match context", () => {
      const context = Bitstring.startMatch(Bitstring.fromBytes([1, 2, 3]));
      context.offset = 5;

      const result = Bitstring.startMatch(context);

      assert.strictEqual(result, context);
      assert.strictEqual(result.offset, 5);
    });

    it("non-bitstring", () => {
      assert.isNull(Bitstring.startMatch(Type.atom("abc")));
    });

    it("view not starting at bit 0 isn't aligned", () => {
      const view = bitstringView([0xab, 0xf8], 3, 5);
      const viewBytes = view.bytes;
      const context = Bitstring.startMatch(view);

      assert.strictEqual(context.bitstring, view);
      assert.strictEqual(context.bytes, viewBytes);
      assert.strictEqual(context.bytesBitOffset, 3);
      assert.strictEqual(context.bitCount, 13);
      assert.strictEqual(context.offset, 0);
      assert.strictEqual(view.bytes, viewBytes);
      assert.strictEqual(view.bitOffset, 3);
    });
  });

  describe("takeChunk()", () => {
    // Checks the part's bits, and that it is a view on the source's bytes
    const assertPart = (part, source, expectedBytes, leftoverBitCount) => {
      const expectedBitCount =
        8 * expectedBytes.length -
        (leftoverBitCount === 0 ? 0 : 8 - leftoverBitCount);

      assert.strictEqual(part.bytes.buffer, source.bytes.buffer);
      assert.strictEqual(Bitstring.calculateBitCount(part), expectedBitCount);
      assert.strictEqual(part.leftoverBitCount, leftoverBitCount);

      assert.deepStrictEqual(
        Bitstring.toBytes(part),
        new Uint8Array(expectedBytes),
      );
    };

    describe("take entire bitstring", () => {
      it("when text-based", () => {
        const original = {
          type: "bitstring",
          text: "abc",
          bytes: null,
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.takeChunk(original, 0, 24);
        assert.strictEqual(result, original); // Should return exact same object
      });

      it("when byte-based", () => {
        const original = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([97, 98, 99]),
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.takeChunk(original, 0, 24);
        assert.strictEqual(result, original); // Should return exact same object
      });
    });

    describe("byte-aligned offset", () => {
      it("zero-length chunk", () => {
        const bitstring = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xbb]),
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.takeChunk(bitstring, 8, 0);

        assert.deepStrictEqual(result, {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([]),
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        });
      });

      describe("single-bit chunk", () => {
        it("taken from the first byte", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0x80]), // 10000000
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 0, 1);

          assertPart(result, bitstring, [0x80], 1); // 10000000
        });

        it("taken from non-first byte", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0x00, 0x80]), // 00000000, 10000000
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 8, 1);

          assertPart(result, bitstring, [0x80], 1); // 10000000
        });
      });

      describe("single-byte chunk", () => {
        it("without leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([97, 98, 99]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 8, 8);

          assertPart(result, bitstring, [98], 0);
        });

        it("with leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0xaa, 0xbb, 0xcc]), // 10101010, 10111011, 11001100
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 8, 4);

          assertPart(result, bitstring, [0xb0], 4); // 10110000
        });
      });

      describe("two-byte chunk", () => {
        it("without leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd]), // 10101010, 10111011, 11001100, 11011101
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 8, 16);

          assertPart(result, bitstring, [0xbb, 0xcc], 0); // 10111011, 11001100
        });

        it("with leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0xaa, 0xbb, 0xff]), // 10101010, 10111011, 11111111
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 8, 12);

          assertPart(result, bitstring, [0xbb, 0xf0], 4); // 10111011, 11110000
        });
      });

      describe("rightmost bits chunk", () => {
        it("when there are no leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0xaa, 0xbb]), // 10101010, 10111011
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 8, 8);

          assertPart(result, bitstring, [0xbb], 0); // 10111011
        });

        it("when there are leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0xaa, 0xb0]), // 10101010, 10110000
            bitOffset: 0,
            leftoverBitCount: 4,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 8, 4);

          assertPart(result, bitstring, [0xb0], 4); // 10110000
        });
      });

      it("converts text to bytes when needed", () => {
        const bitstring = {
          type: "bitstring",
          text: "abc",
          bytes: null,
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.takeChunk(bitstring, 8, 8);

        assertPart(result, bitstring, [98], 0);
      });
    });

    describe("non-byte-aligned offset", () => {
      it("zero-length chunk", () => {
        const bitstring = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xaa, 0xbb]),
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.takeChunk(bitstring, 4, 0);

        assert.deepStrictEqual(result, {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([]),
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        });
      });

      describe("single-bit chunk", () => {
        it("taken from the first byte", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0x08]), // 00001000
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 4, 1);

          assertPart(result, bitstring, [0x80], 1); // 10000000
        });

        it("taken from non-first byte", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0x00, 0x08]), // 00000000, 00001000
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 12, 1);

          assertPart(result, bitstring, [0x80], 1); // 10000000
        });
      });

      describe("single-byte chunk", () => {
        it("without leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0xaa, 0xbb, 0xcc]), // 10101010, 10111011, 11001100
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 4, 8);

          assertPart(result, bitstring, [0xab], 0); // 10101011
        });

        it("with leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0xaa, 0xff]), // 10101010, 11111111
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 6, 4);

          assertPart(result, bitstring, [0xb0], 4); // 10110000
        });
      });

      describe("two-byte chunk", () => {
        it("with leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0xaa, 0xbb, 0xcc]), // 10101010, 10111011, 11001100
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 4, 12);

          assertPart(result, bitstring, [0xab, 0xb0], 4); // 10101011, 10110000
        });

        it("without leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0xaa, 0xbb, 0x5f]), // 10101010, 10111011, 01011111
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 4, 16);

          assertPart(result, bitstring, [0xab, 0xb5], 0); // 10101011, 10110101
        });
      });

      describe("rightmost bits chunk", () => {
        it("when there are no leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0xaa, 0xfb]), // 10101010, 11111011
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 12, 4);

          assertPart(result, bitstring, [0xb0], 4); // 10110000
        });

        it("when there are leftover bits", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0xaa, 0xa8]), // 10101010, 10101000
            bitOffset: 0,
            leftoverBitCount: 5,
            hex: null,
          };

          const result = Bitstring.takeChunk(bitstring, 10, 3);

          assertPart(result, bitstring, [0xa0], 3); // 10100000
        });
      });

      it("converts text to bytes when needed", () => {
        const bitstring = {
          type: "bitstring",
          text: "abc", // 01100001, 01100010, 01100011
          bytes: null,
          bitOffset: 0,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.takeChunk(bitstring, 12, 8);

        assertPart(result, bitstring, [38], 0); // 00100110
      });
    });

    it("view not starting at bit 0", () => {
      const result = Bitstring.takeChunk(
        bitstringView([0xab, 0xcd, 0xef], 3),
        4,
        12,
      );

      const expected = Bitstring.takeChunk(
        Bitstring.fromBytes([0xab, 0xcd, 0xef]),
        4,
        12,
      );

      assertSameBits(result, expected);
    });

    it("unaligned part shares the source's bytes and leaves them unchanged", () => {
      const source = Bitstring.fromBytes([0xaa, 0xbb, 0xcc]); // 10101010, 10111011, 11001100
      const sourceBytes = source.bytes;

      const part = Bitstring.takeChunk(source, 4, 12);

      assert.strictEqual(part.bytes.buffer, sourceBytes.buffer);
      assert.strictEqual(part.bytes.byteOffset, 0);
      assert.strictEqual(part.bytes.length, 2);
      assert.strictEqual(part.bitOffset, 4);

      // 10101011, 10110000
      assert.deepStrictEqual(
        Bitstring.toBytes(part),
        new Uint8Array([0xab, 0xb0]),
      );

      assert.strictEqual(source.bytes, sourceBytes);
      assert.strictEqual(source.bitOffset, 0);
      assert.deepStrictEqual(sourceBytes, new Uint8Array([0xaa, 0xbb, 0xcc]));
    });

    it("byte-aligned part with leftover bits is a view", () => {
      const source = Bitstring.fromBytes([0xaa, 0xbb, 0xcc]);
      const part = Bitstring.takeChunk(source, 8, 4);

      assert.strictEqual(part.bytes.buffer, source.bytes.buffer);
      assert.strictEqual(part.bytes.byteOffset, 1);
      assert.strictEqual(part.bytes.length, 1);
      assert.strictEqual(part.bitOffset, 0);
      assert.strictEqual(part.leftoverBitCount, 4);
    });

    it("part of a part points into the first bytes", () => {
      // 10101010, 10111011, 11001100, 11011101
      const source = Bitstring.fromBytes([0xaa, 0xbb, 0xcc, 0xdd]);

      const part = Bitstring.takeChunk(source, 3, 26);
      const partBytes = part.bytes;

      // Bits 10 to 19 of the source: 1110111100
      const partOfPart = Bitstring.takeChunk(part, 7, 10);

      assert.strictEqual(partOfPart.bytes.buffer, source.bytes.buffer);
      assert.strictEqual(partOfPart.bytes.byteOffset, 1);
      assert.strictEqual(partOfPart.bytes.length, 2);
      assert.strictEqual(partOfPart.bitOffset, 2);
      assert.strictEqual(Bitstring.calculateBitCount(partOfPart), 10);

      // 11101111, 00000000
      assert.deepStrictEqual(
        Bitstring.toBytes(partOfPart),
        new Uint8Array([0xef, 0x00]),
      );

      assert.strictEqual(partOfPart.leftoverBitCount, 2);

      assert.strictEqual(part.bytes, partBytes);
      assert.strictEqual(part.bitOffset, 3);
    });

    it("zero-size part of a view at an unaligned offset", () => {
      const part = Bitstring.takeChunk(bitstringView([0xab, 0xcd], 3), 5, 0);

      assert.deepStrictEqual(part.bytes, new Uint8Array(0));
      assert.strictEqual(part.bitOffset, 0);
      assert.strictEqual(part.leftoverBitCount, 0);
      assert.isTrue(Bitstring.isEmpty(part));
    });
  });

  describe("toBytes()", () => {
    it("bitstring made from text builds its bytes", () => {
      const bitstring = Bitstring.fromText("aż");
      const result = Bitstring.toBytes(bitstring);

      assert.deepStrictEqual(result, new Uint8Array([97, 197, 188]));
      assert.strictEqual(bitstring.bytes, result);
    });

    it("bitstring made from bytes", () => {
      const bytes = new Uint8Array([1, 2, 3]);
      const bitstring = Bitstring.fromBytes(bytes);

      assert.strictEqual(Bitstring.toBytes(bitstring), bytes);
    });

    it("bitstring with leftover bits", () => {
      const bitstring = Type.bitstring([1, 0, 1]);

      assert.deepStrictEqual(
        Bitstring.toBytes(bitstring),
        new Uint8Array([0b10100000]),
      );
    });

    describe("view not starting at bit 0 or with trailing bits set", () => {
      it("without leftover bits gives the shifted bytes", () => {
        const bitstring = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0b10110101, 0b01100000]),
          bitOffset: 3,
          leftoverBitCount: 0,
          hex: null,
        };

        assert.deepStrictEqual(
          Bitstring.toBytes(bitstring),
          new Uint8Array([0b10101011]),
        );
      });

      it("with leftover bits gives the shifted, masked bytes", () => {
        const bitstring = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0b10110101, 0b01111111]),
          bitOffset: 3,
          leftoverBitCount: 5,
          hex: null,
        };

        assert.deepStrictEqual(
          Bitstring.toBytes(bitstring),
          new Uint8Array([0b10101011, 0b11111000]),
        );
      });

      it("trailing bits set at bit offset 0 get masked", () => {
        const bitstring = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0xff, 0xff]),
          bitOffset: 0,
          leftoverBitCount: 3,
          hex: null,
        };

        assert.deepStrictEqual(
          Bitstring.toBytes(bitstring),
          new Uint8Array([0xff, 0b11100000]),
        );
      });

      it("caches the aligned bytes on the term", () => {
        const bitstring = {
          type: "bitstring",
          text: null,
          bytes: new Uint8Array([0b10110101, 0b01100000]),
          bitOffset: 3,
          leftoverBitCount: 0,
          hex: null,
        };

        const result = Bitstring.toBytes(bitstring);

        assert.strictEqual(bitstring.bytes, result);
        assert.strictEqual(bitstring.bitOffset, 0);
        assert.strictEqual(Bitstring.toBytes(bitstring), result);
      });

      it("doesn't change the bytes the view was built on", () => {
        const sourceBytes = new Uint8Array([0b10110101, 0b01111111, 0xff]);

        const bitstring = {
          type: "bitstring",
          text: null,
          bytes: sourceBytes.subarray(0, 2),
          bitOffset: 3,
          leftoverBitCount: 5,
          hex: null,
        };

        Bitstring.toBytes(bitstring);

        assert.deepStrictEqual(
          sourceBytes,
          new Uint8Array([0b10110101, 0b01111111, 0xff]),
        );
      });
    });

    it("bitstring with leftover bits and trailing bits not set returns its own bytes", () => {
      const bytes = new Uint8Array([1, 0b10100000]);
      const bitstring = Bitstring.fromBytes(bytes, 3);

      assert.strictEqual(Bitstring.toBytes(bitstring), bytes);
    });
  });

  describe("toCodepoints()", () => {
    describe("single codepoint", () => {
      it("$ (1 byte)", () => {
        const bitstring = Type.bitstring("$");
        const result = Bitstring.toCodepoints(bitstring);
        const expected = Type.list([Type.integer(36)]);

        assert.deepStrictEqual(result, expected);
      });

      it("£ (2 bytes)", () => {
        const bitstring = Type.bitstring("£");
        const result = Bitstring.toCodepoints(bitstring);
        const expected = Type.list([Type.integer(163)]);

        assert.deepStrictEqual(result, expected);
      });

      it("€ (3 bytes)", () => {
        const bitstring = Type.bitstring("€");
        const result = Bitstring.toCodepoints(bitstring);
        const expected = Type.list([Type.integer(8364)]);

        assert.deepStrictEqual(result, expected);
      });

      it("𐍈 (4 bytes)", () => {
        const bitstring = Type.bitstring("𐍈");
        const result = Bitstring.toCodepoints(bitstring);
        const expected = Type.list([Type.integer(66376)]);

        assert.deepStrictEqual(result, expected);
      });
    });

    it("multiple codepoints", () => {
      const bitstring = Type.bitstring("$£€𐍈");
      const result = Bitstring.toCodepoints(bitstring);

      const expected = Type.list([
        Type.integer(36),
        Type.integer(163),
        Type.integer(8364),
        Type.integer(66376),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("converts bytes to text when needed", () => {
      const bitstring = Bitstring.fromBytes([97, 98, 99]);
      const result = Bitstring.toCodepoints(bitstring);

      const expected = Type.list([
        Type.integer(97),
        Type.integer(98),
        Type.integer(99),
      ]);

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("toDisplayText()", () => {
    const displayText = (bytes) =>
      Bitstring.toDisplayText(Bitstring.fromBytes(bytes));

    it("valid text", () => {
      assert.equal(Bitstring.toDisplayText(Type.bitstring("aé😀")), "aé😀");
      assert.equal(displayText([97, 0xc3, 0xa9]), "aé");
    });

    it("invalid byte", () => {
      assert.equal(displayText([97, 0xff, 98]), "a\uFFFDb");
    });

    it("cut-off character at the end", () => {
      assert.equal(displayText([99, 97, 102, 0xc3]), "caf\uFFFD");
    });

    it("cut-off 4-byte character followed by an ASCII one", () => {
      assert.equal(displayText([0xf0, 0x9f, 0x98, 97]), "\uFFFDa");
    });

    it("keeps a leading byte order mark", () => {
      assert.equal(displayText([0xef, 0xbb, 0xbf, 97]), "\uFEFFa");
      assert.equal(displayText([0xef, 0xbb, 0xbf, 0xff]), "\uFEFF\uFFFD");
    });

    it("isn't kept on the term", () => {
      const binary = Bitstring.fromBytes([97, 0xff]);
      Bitstring.toDisplayText(binary);

      assert.isFalse(Bitstring.toText(binary));

      assert.deepStrictEqual(
        Bitstring.toBytes(binary),
        new Uint8Array([97, 0xff]),
      );
    });
  });

  describe("toFloat()", () => {
    describe("big-endian", () => {
      describe("64-bit", () => {
        it("non-zero", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([64, 94, 221, 47, 26, 159, 190, 119]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "big");
          const expected = Type.float(123.456);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, negative", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([128, 0, 0, 0, 0, 0, 0, 0]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "big");
          const expected = Type.float(-0.0);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, positive", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "big");
          const expected = Type.float(+0.0);

          assert.deepStrictEqual(result, expected);
        });
      });

      describe("32-bit", () => {
        it("non-zero", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([66, 246, 233, 121]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "big");
          const expected = Type.float(123.45600128173828);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, negative", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([128, 0, 0, 0]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "big");
          const expected = Type.float(-0.0);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, positive", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0, 0, 0, 0]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "big");
          const expected = Type.float(+0.0);

          assert.deepStrictEqual(result, expected);
        });
      });

      describe("16-bit", () => {
        it("non-zero, normalized number", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([87, 183]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "big");
          const expected = Type.float(123.4375);

          assert.deepStrictEqual(result, expected);
        });

        it("non-zero, denormalized number", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0, 1]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "big");
          const expected = Type.float(5.960464477539063e-8);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, negative", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([128, 0]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "big");
          const expected = Type.float(-0.0);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, positive", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0, 0]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "big");
          const expected = Type.float(+0.0);

          assert.deepStrictEqual(result, expected);
        });
      });
    });

    describe("little-endian", () => {
      describe("64-bit", () => {
        it("non-zero", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([119, 190, 159, 26, 47, 221, 94, 64]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "little");
          const expected = Type.float(123.456);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, negative", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 128]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "little");
          const expected = Type.float(-0.0);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, positive", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "little");
          const expected = Type.float(+0.0);

          assert.deepStrictEqual(result, expected);
        });
      });

      describe("32-bit", () => {
        it("non-zero", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([121, 233, 246, 66]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "little");
          const expected = Type.float(123.45600128173828);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, negative", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0, 0, 0, 128]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "little");
          const expected = Type.float(-0.0);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, positive", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0, 0, 0, 0]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "little");
          const expected = Type.float(+0.0);

          assert.deepStrictEqual(result, expected);
        });
      });

      describe("16-bit", () => {
        it("non-zero, normalized number", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([183, 87]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "little");
          const expected = Type.float(123.4375);

          assert.deepStrictEqual(result, expected);
        });

        it("non-zero, denormalized number", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([1, 0]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "little");
          const expected = Type.float(5.960464477539063e-8);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, negative", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0, 128]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "little");
          const expected = Type.float(-0.0);

          assert.deepStrictEqual(result, expected);
        });

        it("signed zero, positive", () => {
          const bitstring = {
            type: "bitstring",
            text: null,
            bytes: new Uint8Array([0, 0]),
            bitOffset: 0,
            leftoverBitCount: 0,
            hex: null,
          };

          const result = Bitstring.toFloat(bitstring, "little");
          const expected = Type.float(+0.0);

          assert.deepStrictEqual(result, expected);
        });
      });
    });

    it("view not starting at bit 0", () => {
      const view = bitstringView([0x3f, 0xc0, 0x00, 0x00], 4);

      assert.deepStrictEqual(Bitstring.toFloat(view, "big"), Type.float(1.5));
    });

    it("empty bitstring", () => {
      const result = Bitstring.toFloat(Bitstring.fromBytes([]), "big");
      assert.deepStrictEqual(result, Type.float(0.0));
    });

    describe("bits that don't encode a finite float", () => {
      const cases = [
        ["64-bit, positive infinity", [0x7f, 0xf0, 0, 0, 0, 0, 0, 0], "big"],
        ["64-bit, negative infinity", [0xff, 0xf0, 0, 0, 0, 0, 0, 0], "big"],
        ["64-bit, NaN", [0x7f, 0xf8, 0, 0, 0, 0, 0, 0], "big"],
        ["32-bit, positive infinity", [0x7f, 0x80, 0, 0], "big"],
        ["32-bit, negative infinity", [0xff, 0x80, 0, 0], "big"],
        ["32-bit, NaN", [0x7f, 0xc0, 0, 0], "big"],
        ["16-bit big-endian, positive infinity", [0x7c, 0x00], "big"],
        ["16-bit big-endian, negative infinity", [0xfc, 0x00], "big"],
        ["16-bit big-endian, NaN", [0x7e, 0x00], "big"],
        ["16-bit little-endian, positive infinity", [0x00, 0x7c], "little"],
        ["16-bit little-endian, negative infinity", [0x00, 0xfc], "little"],
        ["16-bit little-endian, NaN", [0x01, 0x7c], "little"],
      ];

      cases.forEach(([name, bytes, endianness]) => {
        it(`${name} gives null`, () => {
          const result = Bitstring.toFloat(
            Bitstring.fromBytes(bytes),
            endianness,
          );

          assert.isNull(result);
        });
      });
    });

    it("16-bit, largest finite float", () => {
      const result = Bitstring.toFloat(
        Bitstring.fromBytes([0x7b, 0xff]),
        "big",
      );
      assert.deepStrictEqual(result, Type.float(65504.0));
    });
  });

  describe("toInteger()", () => {
    it("empty bitstring", () => {
      const bitstring = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([]),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };

      const result = Bitstring.toInteger(bitstring, "signed", "big");
      const expected = Type.integer(0n);

      assert.deepStrictEqual(result, expected);
    });

    describe("without leftover bits", () => {
      describe("signed", () => {
        describe("big-endian", () => {
          it("1 byte", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa]), // 10101010
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "big");
            const expected = Type.integer(-86n);

            assert.deepStrictEqual(result, expected);
          });

          it("2 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb]), // 10101010, 10111011
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "big");
            const expected = Type.integer(-21829n);

            assert.deepStrictEqual(result, expected);
          });

          it("3 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc]), // 10101010, 10111011, 11001100
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "big");
            const expected = Type.integer(-5588020n);

            assert.deepStrictEqual(result, expected);
          });

          it("4 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd]), // 10101010, 10111011, 11001100, 11011101
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "big");
            const expected = Type.integer(-1430532899n);

            assert.deepStrictEqual(result, expected);
          });

          it("5 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd, 0xee]), // 10101010, 10111011, 11001100, 11011101, 11101110
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "big");
            const expected = Type.integer(-366216421906n);

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("little-endian", () => {
          it("1 byte", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa]), // 10101010
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "little");
            const expected = Type.integer(-86n);

            assert.deepStrictEqual(result, expected);
          });

          it("2 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb]), // 10101010, 10111011
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "little");
            const expected = Type.integer(-17494n);

            assert.deepStrictEqual(result, expected);
          });

          it("3 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc]), // 10101010, 10111011, 11001100
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "little");
            const expected = Type.integer(-3359830n);

            assert.deepStrictEqual(result, expected);
          });

          it("4 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd]), // 10101010, 10111011, 11001100, 11011101
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "little");
            const expected = Type.integer(-573785174n);

            assert.deepStrictEqual(result, expected);
          });

          it("5 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd, 0xee]), // 10101010, 10111011, 11001100, 11011101, 11101110
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "little");
            const expected = Type.integer(-73588229206n);

            assert.deepStrictEqual(result, expected);
          });
        });
      });

      describe("unsigned", () => {
        describe("big-endian", () => {
          it("1 byte", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa]), // 10101010
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "big");
            const expected = Type.integer(170n);

            assert.deepStrictEqual(result, expected);
          });

          it("2 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb]), // 10101010, 10111011
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "big");
            const expected = Type.integer(43707n);

            assert.deepStrictEqual(result, expected);
          });

          it("3 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc]), // 10101010, 10111011, 11001100
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "big");
            const expected = Type.integer(11189196n);

            assert.deepStrictEqual(result, expected);
          });

          it("4 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd]), // 10101010, 10111011, 11001100, 11011101
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "big");
            const expected = Type.integer(2864434397n);

            assert.deepStrictEqual(result, expected);
          });

          it("5 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd, 0xee]), // 10101010, 10111011, 11001100, 11011101, 11101110
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "big");
            const expected = Type.integer(733295205870n);

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("little-endian", () => {
          it("1 byte", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa]), // 10101010
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "little");

            const expected = Type.integer(170n);

            assert.deepStrictEqual(result, expected);
          });

          it("2 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb]), // 10101010, 10111011
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "little");

            const expected = Type.integer(48042n);

            assert.deepStrictEqual(result, expected);
          });

          it("3 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc]), // 10101010, 10111011, 11001100
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "little");

            const expected = Type.integer(13417386n);

            assert.deepStrictEqual(result, expected);
          });

          it("4 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd]), // 10101010, 10111011, 11001100, 11011101
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "little");

            const expected = Type.integer(3721182122n);

            assert.deepStrictEqual(result, expected);
          });

          it("5 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd, 0xee]), // 10101010, 10111011, 11001100, 11011101, 11101110
              bitOffset: 0,
              leftoverBitCount: 0,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "little");

            const expected = Type.integer(1025923398570n);

            assert.deepStrictEqual(result, expected);
          });
        });
      });
    });

    describe("with leftover bits", () => {
      describe("signed", () => {
        describe("big-endian", () => {
          it("1 byte", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xe0]), // 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "big");
            const expected = Type.integer(-1n);

            assert.deepStrictEqual(result, expected);
          });

          it("2 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xe0]), // 10101010, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "big");
            const expected = Type.integer(-681n);

            assert.deepStrictEqual(result, expected);
          });

          it("3 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xe0]), // 10101010, 10111011, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "big");
            const expected = Type.integer(-174625n);

            assert.deepStrictEqual(result, expected);
          });

          it("4 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xe0]), // 10101010, 10111011, 11001100, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "big");
            const expected = Type.integer(-44704153n);

            assert.deepStrictEqual(result, expected);
          });

          it("5 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd, 0xe0]), // 10101010, 10111011, 11001100, 11011101, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "big");
            const expected = Type.integer(-11444263185n);

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("little-endian", () => {
          it("1 byte", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xe0]), // 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "little");
            const expected = Type.integer(-1n);

            assert.deepStrictEqual(result, expected);
          });

          it("2 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xe0]), // 10101010, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "little");
            const expected = Type.integer(-86n);

            assert.deepStrictEqual(result, expected);
          });

          it("3 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xe0]), // 10101010, 10111011, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "little");
            const expected = Type.integer(-17494n);

            assert.deepStrictEqual(result, expected);
          });

          it("4 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xe0]), // 10101010, 10111011, 11001100, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "little");
            const expected = Type.integer(-3359830n);

            assert.deepStrictEqual(result, expected);
          });

          it("5 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd, 0xe0]), // 10101010, 10111011, 11001100, 11011101, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "signed", "little");
            const expected = Type.integer(-573785174n);

            assert.deepStrictEqual(result, expected);
          });
        });
      });

      describe("unsigned", () => {
        describe("big-endian", () => {
          it("1 byte", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xe0]), // 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "big");
            const expected = Type.integer(7n);

            assert.deepStrictEqual(result, expected);
          });

          it("2 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xe0]), // 10101010, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "big");
            const expected = Type.integer(1367n);

            assert.deepStrictEqual(result, expected);
          });

          it("3 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xe0]), // 10101010, 10111011, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "big");
            const expected = Type.integer(349663n);

            assert.deepStrictEqual(result, expected);
          });

          it("4 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xe0]), // 10101010, 10111011, 11001100, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "big");
            const expected = Type.integer(89513575n);

            assert.deepStrictEqual(result, expected);
          });

          it("5 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd, 0xe0]), // 10101010, 10111011, 11001100, 11011101, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "big");
            const expected = Type.integer(22915475183n);

            assert.deepStrictEqual(result, expected);
          });
        });

        describe("little-endian", () => {
          it("1 byte", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xe0]), // 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "little");

            const expected = Type.integer(7n);

            assert.deepStrictEqual(result, expected);
          });

          it("2 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xe0]), // 10101010, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "little");

            const expected = Type.integer(1962n);

            assert.deepStrictEqual(result, expected);
          });

          it("3 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xe0]), // 10101010, 10111011, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "little");

            const expected = Type.integer(506794n);

            assert.deepStrictEqual(result, expected);
          });

          it("4 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xe0]), // 10101010, 10111011, 11001100, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "little");

            const expected = Type.integer(130857898n);

            assert.deepStrictEqual(result, expected);
          });

          it("5 bytes", () => {
            const bitstring = {
              type: "bitstring",
              text: null,
              bytes: new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd, 0xe0]), // 10101010, 10111011, 11001100, 11011101, 11100000
              bitOffset: 0,
              leftoverBitCount: 3,
              hex: null,
            };

            const result = Bitstring.toInteger(bitstring, "unsigned", "little");

            const expected = Type.integer(33785953194n);

            assert.deepStrictEqual(result, expected);
          });
        });
      });
    });

    describe("over 8 bytes, without leftover bits", () => {
      const bitstring = Bitstring.fromBytes([
        0xf1, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x0a, 0x81,
      ]);

      it("unsigned, big-endian", () => {
        const result = Bitstring.toInteger(bitstring, "unsigned", "big");
        assert.deepStrictEqual(result, Type.integer(4445665884713955363457n));
      });

      it("signed, big-endian", () => {
        const result = Bitstring.toInteger(bitstring, "signed", "big");
        assert.deepStrictEqual(result, Type.integer(-276700598155689850239n));
      });

      it("unsigned, little-endian", () => {
        const result = Bitstring.toInteger(bitstring, "unsigned", "little");
        assert.deepStrictEqual(result, Type.integer(2380350561448911569137n));
      });

      it("signed, little-endian", () => {
        const result = Bitstring.toInteger(bitstring, "signed", "little");
        assert.deepStrictEqual(result, Type.integer(-2342015921420733644559n));
      });
    });

    describe("over 8 bytes, with leading zero bytes", () => {
      const bitstring = Bitstring.fromBytes([
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02,
      ]);

      it("unsigned, big-endian", () => {
        const result = Bitstring.toInteger(bitstring, "unsigned", "big");
        assert.deepStrictEqual(result, Type.integer(258n));
      });

      it("unsigned, little-endian", () => {
        const result = Bitstring.toInteger(bitstring, "unsigned", "little");
        assert.deepStrictEqual(result, Type.integer(0x0201n << 56n));
      });
    });

    describe("over 8 bytes, all zero", () => {
      const bitstring = Bitstring.fromBytes(new Uint8Array(9));

      it("unsigned, big-endian", () => {
        const result = Bitstring.toInteger(bitstring, "unsigned", "big");
        assert.deepStrictEqual(result, Type.integer(0n));
      });

      it("signed, little-endian", () => {
        const result = Bitstring.toInteger(bitstring, "signed", "little");
        assert.deepStrictEqual(result, Type.integer(0n));
      });
    });

    describe("over 8 bytes, with leading zero bytes and leftover bits", () => {
      const bitstring = Bitstring.fromBytes(
        [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x30],
        4,
      );

      it("unsigned, big-endian", () => {
        const result = Bitstring.toInteger(bitstring, "unsigned", "big");
        assert.deepStrictEqual(result, Type.integer(3n));
      });
    });

    describe("over 8 bytes, with leftover bits", () => {
      const bitstring = Bitstring.fromBytes(
        [0xf1, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x0a, 0x80],
        4,
      );

      it("unsigned, big-endian", () => {
        const result = Bitstring.toInteger(bitstring, "unsigned", "big");
        assert.deepStrictEqual(result, Type.integer(277854117794622210216n));
      });

      it("signed, big-endian", () => {
        const result = Bitstring.toInteger(bitstring, "signed", "big");
        assert.deepStrictEqual(result, Type.integer(-17293787384730615640n));
      });

      it("unsigned, little-endian", () => {
        const result = Bitstring.toInteger(bitstring, "unsigned", "little");
        assert.deepStrictEqual(result, Type.integer(148294528530055823601n));
      });

      it("signed, little-endian", () => {
        const result = Bitstring.toInteger(bitstring, "signed", "little");
        assert.deepStrictEqual(result, Type.integer(-146853376649297002255n));
      });
    });

    describe("view not starting at bit 0", () => {
      it("without leftover bits", () => {
        const view = bitstringView([0xab], 3);

        assert.deepStrictEqual(
          Bitstring.toInteger(view, "signed", "big"),
          Type.integer(-85n),
        );
      });

      it("with leftover bits", () => {
        const view = bitstringView([0xab, 0xf8], 3, 5);

        assert.deepStrictEqual(
          Bitstring.toInteger(view, "unsigned", "big"),
          Type.integer(0x157fn),
        );
      });
    });
  });

  describe("toJoinableText()", () => {
    it("valid text", () => {
      assert.equal(Bitstring.toJoinableText(Type.bitstring("aé😀")), "aé😀");
    });

    it("keeps each invalid byte as a lone surrogate", () => {
      const binary = Bitstring.fromBytes([97, 0xc3, 0xff, 0xc3, 0xa9]);

      assert.equal(Bitstring.toJoinableText(binary), "a\uDCC3\uDCFFé");
      assert.isFalse(Bitstring.toText(binary));
    });
  });

  it("toText()", () => {
    const bitstring = Bitstring.fromBytes([97, 98, 99]);
    const result = Bitstring.toText(bitstring);

    assert.equal(bitstring.text, "abc");
    assert.equal(result, "abc");
  });

  describe("toUtf8Runs()", () => {
    const runsOf = (bytes, swallowPrefixes) =>
      Bitstring.toUtf8Runs(Bitstring.fromBytes(bytes), swallowPrefixes);

    it("empty binary", () => {
      assert.deepStrictEqual(runsOf([]), []);
    });

    it("valid UTF-8 only", () => {
      assert.deepStrictEqual(runsOf([97, 0xc3, 0x89, 98]), ["aÉb"]);
    });

    it("invalid bytes only", () => {
      assert.deepStrictEqual(runsOf([255, 254]), [new Uint8Array([255, 254])]);
    });

    it("invalid byte at the start", () => {
      assert.deepStrictEqual(runsOf([255, 97, 98]), [
        new Uint8Array([255]),
        "ab",
      ]);
    });

    it("invalid byte in the middle", () => {
      assert.deepStrictEqual(runsOf([97, 255, 98]), [
        "a",
        new Uint8Array([255]),
        "b",
      ]);
    });

    it("invalid byte at the end", () => {
      assert.deepStrictEqual(runsOf([97, 98, 255]), [
        "ab",
        new Uint8Array([255]),
      ]);
    });

    it("truncated multibyte sequence", () => {
      assert.deepStrictEqual(runsOf([97, 0xe2, 0x80]), [
        "a",
        new Uint8Array([0xe2, 0x80]),
      ]);
    });

    it("overlong 2-byte sequence", () => {
      assert.deepStrictEqual(runsOf([0xc0, 0x80]), [
        new Uint8Array([0xc0, 0x80]),
      ]);
    });

    it("overlong 3-byte sequence", () => {
      assert.deepStrictEqual(runsOf([0xe0, 0x80, 0x80]), [
        new Uint8Array([0xe0, 0x80, 0x80]),
      ]);
    });

    it("surrogate", () => {
      assert.deepStrictEqual(runsOf([0xed, 0xa0, 0x80]), [
        new Uint8Array([0xed, 0xa0, 0x80]),
      ]);
    });

    it("code point above U+10FFFF", () => {
      assert.deepStrictEqual(runsOf([0xf4, 0x90, 0x80, 0x80]), [
        new Uint8Array([0xf4, 0x90, 0x80, 0x80]),
      ]);
    });

    it("4-byte character", () => {
      assert.deepStrictEqual(runsOf([255, 0xf0, 0x9f, 0x98, 0x80]), [
        new Uint8Array([255]),
        "😀",
      ]);
    });

    it("keeps a byte order mark after an invalid byte", () => {
      assert.deepStrictEqual(runsOf([255, 0xef, 0xbb, 0xbf, 97]), [
        new Uint8Array([255]),
        "\uFEFFa",
      ]);
    });

    it("binary built from text", () => {
      const bitstring = Bitstring.fromText("aÉ");

      assert.deepStrictEqual(Bitstring.toUtf8Runs(bitstring), ["aÉ"]);
    });

    describe("with swallowPrefixes", () => {
      const prefixes = new Set(["c3", "e1b8"]);

      it("1-byte prefix swallows the next byte", () => {
        assert.deepStrictEqual(runsOf([0xc3, 0x41, 0x42], prefixes), [
          new Uint8Array([0xc3, 0x41]),
          "B",
        ]);
      });

      it("2-byte prefix swallows the next byte", () => {
        assert.deepStrictEqual(runsOf([0xe1, 0xb8, 0x41], prefixes), [
          new Uint8Array([0xe1, 0xb8, 0x41]),
        ]);
      });

      it("prefix at the end", () => {
        assert.deepStrictEqual(runsOf([0x41, 0xc3], prefixes), [
          "A",
          new Uint8Array([0xc3]),
        ]);
      });

      it("invalid byte that isn't a prefix", () => {
        assert.deepStrictEqual(runsOf([0xdc, 0x41], prefixes), [
          new Uint8Array([0xdc]),
          "A",
        ]);
      });
    });

    it("view not starting at bit 0", () => {
      const view = bitstringView([97, 255, 98], 5);

      assert.deepStrictEqual(Bitstring.toUtf8Runs(view), [
        "a",
        new Uint8Array([255]),
        "b",
      ]);
    });
  });

  describe("utf8SegmentBitCount()", () => {
    it("valid sequence", () => {
      const bitstring = Bitstring.fromBytes([97, 0xc5, 0xbc]);

      assert.strictEqual(Bitstring.utf8SegmentBitCount(bitstring, 8), 16);
    });

    it("invalid sequence", () => {
      const bitstring = Bitstring.fromBytes([97, 0xc5, 0x41]);

      assert.isNull(Bitstring.utf8SegmentBitCount(bitstring, 8));
    });

    it("too few bits left", () => {
      const bitstring = Bitstring.fromBytes([97, 0xc5]);

      assert.isNull(Bitstring.utf8SegmentBitCount(bitstring, 8));
    });

    it("view not starting at bit 0, sequence not on a byte boundary", () => {
      const view = bitstringView([0b00011000, 0b10110111, 0b10000000], 3, 3);

      assert.strictEqual(Bitstring.utf8SegmentBitCount(view, 3), 16);
    });
  });

  describe("validateCodePoint()", () => {
    it("integer that is a valid code point", () => {
      // a = 97
      assert.isTrue(Bitstring.validateCodePoint(97));
    });

    it("integer that is not a valid code point", () => {
      // Max Unicode code point value is 1,114,112
      assert.isFalse(Bitstring.validateCodePoint(1114113));
    });

    it("bigint that is a valid code point", () => {
      // a = 97
      assert.isTrue(Bitstring.validateCodePoint(97n));
    });

    it("bigint that is not a valid code point", () => {
      // Max Unicode code point value is 1,114,112
      assert.isFalse(Bitstring.validateCodePoint(1114113n));
    });

    it("negative integer", () => {
      assert.isFalse(Bitstring.validateCodePoint(-1));
    });

    it("largest code point", () => {
      // 0x10FFFF = 1114111
      assert.isTrue(Bitstring.validateCodePoint(1114111));
    });

    it("integer past the largest code point", () => {
      // 0x110000 = 1114112
      assert.isFalse(Bitstring.validateCodePoint(1114112));
    });

    it("float", () => {
      assert.isFalse(Bitstring.validateCodePoint(97.5));
    });

    it("not an integer or a bigint", () => {
      assert.isFalse(Bitstring.validateCodePoint("abc"));
    });
  });

  describe("validateSegment()", () => {
    const assertConstructionError = (segment, segmentType, detail) => {
      assertBoxedError(
        () => Bitstring.validateSegment(segment, 1),
        "ArgumentError",
        `construction of binary failed: segment 1 of type '${segmentType}': ${detail}`,
      );
    };

    it("names the segment's index", () => {
      const segment = Type.bitstringSegment(Type.float(1.5), {type: "integer"});

      assertBoxedError(
        () => Bitstring.validateSegment(segment, 3),
        "ArgumentError",
        "construction of binary failed: segment 3 of type 'integer': expected an integer but got: 1.5",
      );
    });

    it("error frame carries the failure cause in its error_info", () => {
      const segment = Type.bitstringSegment(Type.integer(170), {
        type: "binary",
      });

      const enclosingFrame = {
        module: "MyModule",
        function: "my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      };

      CallStack.reset();
      CallStack.push(enclosingFrame);

      let caught;

      try {
        Bitstring.validateSegment(segment, 1);
      } catch (error) {
        caught = error;
      } finally {
        CallStack.reset();
      }

      // The construction runs inline in the enclosing function's body, so
      // the error_info decorates that function's own frame.
      assert.deepStrictEqual(caught.stacktrace, [
        {
          ...enclosingFrame,
          errorInfo: Type.map([
            [
              Type.atom("cause"),
              Type.tuple([
                Type.integer(1),
                Type.atom("binary"),
                Type.atom("type"),
                Type.integer(170),
              ]),
            ],
            [Type.atom("function"), Type.atom("format_bs_fail")],
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    });

    describe("size", () => {
      it("negative size on integer", () => {
        const segment = Type.bitstringSegment(Type.integer(1), {
          type: "integer",
          size: Type.integer(-8),
        });

        assertConstructionError(
          segment,
          "integer",
          "expected a non-negative integer as size but got: -8",
        );
      });
      it("atom size on integer", () => {
        const segment = Type.bitstringSegment(Type.integer(1), {
          type: "integer",
          size: Type.atom("a"),
        });

        assertConstructionError(
          segment,
          "integer",
          "expected a non-negative integer as size but got: :a",
        );
      });
      it("negative size on float", () => {
        const segment = Type.bitstringSegment(Type.float(1.0), {
          type: "float",
          size: Type.integer(-8),
        });

        assertConstructionError(
          segment,
          "float",
          "expected a non-negative integer as size but got: -8",
        );
      });
      it("atom size on float", () => {
        const segment = Type.bitstringSegment(Type.float(1.0), {
          type: "float",
          size: Type.atom("a"),
        });

        assertConstructionError(
          segment,
          "float",
          "expected a non-negative integer as size but got: :a",
        );
      });
      it("negative size on binary", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "binary",
          size: Type.integer(-8),
        });

        assertConstructionError(
          segment,
          "binary",
          "expected a non-negative integer as size but got: -8",
        );
      });
      it("atom size on binary", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "binary",
          size: Type.atom("a"),
        });

        assertConstructionError(
          segment,
          "binary",
          "expected a non-negative integer as size but got: :a",
        );
      });
      it("negative size on bitstring reports binary", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "bitstring",
          size: Type.integer(-8),
        });

        assertConstructionError(
          segment,
          "binary",
          "expected a non-negative integer as size but got: -8",
        );
      });
      it("atom size on bitstring reports binary", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "bitstring",
          size: Type.atom("a"),
        });

        assertConstructionError(
          segment,
          "binary",
          "expected a non-negative integer as size but got: :a",
        );
      });
      it("size error wins over a wrong-type value", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {
          type: "integer",
          size: Type.integer(-8),
        });

        assertConstructionError(
          segment,
          "integer",
          "expected a non-negative integer as size but got: -8",
        );
      });
      it("size error wins over the float 16/32/64 rule", () => {
        const segment = Type.bitstringSegment(Type.float(1.0), {
          type: "float",
          size: Type.integer(-8),
        });

        assertConstructionError(
          segment,
          "float",
          "expected a non-negative integer as size but got: -8",
        );
      });

      it("unit 1 size just below the limit", () => {
        const segment = Type.bitstringSegment(Type.integer(1), {
          type: "integer",
          size: Type.integer((1n << 59n) - 1n),
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });

      it("unit 1 size at the limit", () => {
        const segment = Type.bitstringSegment(Type.integer(1), {
          type: "integer",
          size: Type.integer(1n << 59n),
        });

        assertBoxedError(
          () => Bitstring.validateSegment(segment, 1),
          "SystemLimitError",
          "construction of binary failed: segment 1 of type 'integer': the size 576460752303423488 is too large",
        );
      });

      it("unit 1 float size at the limit wins over the value and the 16/32/64 rule", () => {
        const segment = Type.bitstringSegment(Type.atom("a"), {
          type: "float",
          size: Type.integer(1n << 59n),
        });

        assertBoxedError(
          () => Bitstring.validateSegment(segment, 1),
          "SystemLimitError",
          "construction of binary failed: segment 1 of type 'float': the size 576460752303423488 is too large",
        );
      });

      it("unit 1 bitstring size at the limit reports binary", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "bitstring",
          size: Type.integer(1n << 59n),
        });

        assertBoxedError(
          () => Bitstring.validateSegment(segment, 1),
          "SystemLimitError",
          "construction of binary failed: segment 1 of type 'binary': the size 576460752303423488 is too large",
        );
      });

      it("unit 8 size just below the limit", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "binary",
          size: Type.integer((1n << 52n) - 1n),
        });

        assertConstructionError(
          segment,
          "binary",
          `the value "abc" is shorter than the size of the segment`,
        );
      });

      it("unit 8 size at the limit", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "binary",
          size: Type.integer(1n << 52n),
        });

        assertBoxedError(
          () => Bitstring.validateSegment(segment, 1),
          "SystemLimitError",
          "construction of binary failed: segment 1 of type 'binary': the size 4503599627370496 is too large",
        );
      });

      it("unit 1 integer size at the limit wins over the value", () => {
        const segment = Type.bitstringSegment(Type.atom("a"), {
          type: "integer",
          size: Type.integer(1n << 59n),
        });

        assertBoxedError(
          () => Bitstring.validateSegment(segment, 1),
          "SystemLimitError",
          "construction of binary failed: segment 1 of type 'integer': the size 576460752303423488 is too large",
        );
      });

      it("unit 1 binary size at the limit", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "binary",
          size: Type.integer(1n << 59n),
          unit: 1n,
        });

        assertBoxedError(
          () => Bitstring.validateSegment(segment, 1),
          "SystemLimitError",
          "construction of binary failed: segment 1 of type 'binary': the size 576460752303423488 is too large",
        );
      });

      it("unit 8 size at the limit wins over the value", () => {
        const segment = Type.bitstringSegment(Type.atom("a"), {
          type: "binary",
          size: Type.integer(1n << 52n),
        });

        assertBoxedError(
          () => Bitstring.validateSegment(segment, 1),
          "SystemLimitError",
          "construction of binary failed: segment 1 of type 'binary': the size 4503599627370496 is too large",
        );
      });

      it("unit 16 integer size at the limit", () => {
        const segment = Type.bitstringSegment(Type.integer(1), {
          type: "integer",
          size: Type.integer(1n << 52n),
          unit: 16n,
        });

        assertBoxedError(
          () => Bitstring.validateSegment(segment, 1),
          "SystemLimitError",
          "construction of binary failed: segment 1 of type 'integer': the size 4503599627370496 is too large",
        );
      });

      it("unit 256 binary size at the limit", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "binary",
          size: Type.integer(1n << 52n),
          unit: 256n,
        });

        assertBoxedError(
          () => Bitstring.validateSegment(segment, 1),
          "SystemLimitError",
          "construction of binary failed: segment 1 of type 'binary': the size 4503599627370496 is too large",
        );
      });
    });

    describe("integer segments", () => {
      it("integer value", () => {
        const segment = Type.bitstringSegment(Type.integer(123), {
          type: "integer",
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("float value", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {
          type: "integer",
        });

        assertConstructionError(
          segment,
          "integer",
          "expected an integer but got: 1.5",
        );
      });
      it("bitstring value", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "integer",
        });

        assertConstructionError(
          segment,
          "integer",
          `expected an integer but got: "abc"`,
        );
      });
      it("atom value", () => {
        const segment = Type.bitstringSegment(Type.atom("a"), {
          type: "integer",
        });

        assertConstructionError(
          segment,
          "integer",
          "expected an integer but got: :a",
        );
      });
    });

    describe("float segments", () => {
      it("float value", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {type: "float"});

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("integer value", () => {
        const segment = Type.bitstringSegment(Type.integer(123), {
          type: "float",
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("size 16", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {
          type: "float",
          size: Type.integer(16),
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("size 32", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {
          type: "float",
          size: Type.integer(32),
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("size 8 with unit 8", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {
          type: "float",
          size: Type.integer(8),
          unit: 8n,
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("bitstring value", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "float",
        });

        assertConstructionError(
          segment,
          "float",
          `expected a float or an integer but got: "abc"`,
        );
      });
      it("atom value", () => {
        const segment = Type.bitstringSegment(Type.atom("a"), {type: "float"});

        assertConstructionError(
          segment,
          "float",
          "expected a float or an integer but got: :a",
        );
      });
      it("list value", () => {
        const segment = Type.bitstringSegment(Type.list([Type.integer(1)]), {
          type: "float",
        });

        assertConstructionError(
          segment,
          "float",
          "expected a float or an integer but got: [1]",
        );
      });
      it("size 0", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {
          type: "float",
          size: Type.integer(0),
        });

        assertConstructionError(
          segment,
          "float",
          "expected one of the supported sizes 16, 32, or 64 but got: 0",
        );
      });
      it("size 8", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {
          type: "float",
          size: Type.integer(8),
        });

        assertConstructionError(
          segment,
          "float",
          "expected one of the supported sizes 16, 32, or 64 but got: 8",
        );
      });
      it("size 24", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {
          type: "float",
          size: Type.integer(24),
        });

        assertConstructionError(
          segment,
          "float",
          "expected one of the supported sizes 16, 32, or 64 but got: 24",
        );
      });
      it("unsupported size wins over a wrong-type value", () => {
        const segment = Type.bitstringSegment(Type.atom("a"), {
          type: "float",
          size: Type.integer(8),
        });

        assertConstructionError(
          segment,
          "float",
          "expected one of the supported sizes 16, 32, or 64 but got: 8",
        );
      });
      it("integer too big for a double", () => {
        const big = 1n << 1100n;

        const segment = Type.bitstringSegment(Type.integer(big), {
          type: "float",
        });

        assertConstructionError(
          segment,
          "float",
          `the value ${big} is outside the range expressible as a float`,
        );
      });
    });

    describe("binary segments", () => {
      it("bitstring value", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "binary",
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("string literal value", () => {
        const segment = Type.bitstringSegment(Type.string("abc"), {
          type: "binary",
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("value with leftover bits and unit 1", () => {
        const segment = Type.bitstringSegment(
          Bitstring.fromBits([0, 0, 0, 1]),
          {type: "binary", unit: 1n},
        );

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("value with leftover bits and a size", () => {
        const segment = Type.bitstringSegment(
          Bitstring.fromBits([0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0]),
          {type: "binary", size: Type.integer(1)},
        );

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("value as long as the size", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "binary",
          size: Type.integer(3),
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("integer value", () => {
        const segment = Type.bitstringSegment(Type.integer(1), {
          type: "binary",
        });

        assertConstructionError(
          segment,
          "binary",
          "expected a binary but got: 1",
        );
      });
      it("float value", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {
          type: "binary",
        });

        assertConstructionError(
          segment,
          "binary",
          "expected a binary but got: 1.5",
        );
      });
      it("atom value", () => {
        const segment = Type.bitstringSegment(Type.atom("a"), {type: "binary"});

        assertConstructionError(
          segment,
          "binary",
          "expected a binary but got: :a",
        );
      });
      it("value with leftover bits", () => {
        const segment = Type.bitstringSegment(
          Bitstring.fromBits([0, 0, 0, 1]),
          {type: "binary"},
        );

        assertConstructionError(
          segment,
          "binary",
          "the size of the value <<1::size(4)>> is not a multiple of the unit for the segment",
        );
      });
      it("value not a multiple of unit 16", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "binary",
          unit: 16n,
        });

        assertConstructionError(
          segment,
          "binary",
          `the size of the value "abc" is not a multiple of the unit for the segment`,
        );
      });
      it("value shorter than the size", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "binary",
          size: Type.integer(5),
        });

        assertConstructionError(
          segment,
          "binary",
          `the value "abc" is shorter than the size of the segment`,
        );
      });
      it("multi-byte text value as long as the size", () => {
        const segment = Type.bitstringSegment(Type.bitstring("ąb"), {
          type: "binary",
          size: Type.integer(3),
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("multi-byte text value shorter than the size", () => {
        const segment = Type.bitstringSegment(Type.bitstring("ąb"), {
          type: "binary",
          size: Type.integer(4),
        });

        assertConstructionError(
          segment,
          "binary",
          `the value "ąb" is shorter than the size of the segment`,
        );
      });

      describe("doesn't encode text it doesn't need to measure", () => {
        const calculateTextByteCount = Bitstring.calculateTextByteCount;

        beforeEach(() => {
          Bitstring.calculateTextByteCount = () => {
            throw new Error("text was encoded");
          };
        });

        afterEach(() => {
          Bitstring.calculateTextByteCount = calculateTextByteCount;
        });

        it("text value with no size", () => {
          const segment = Type.bitstringSegment(Type.bitstring("abc"), {
            type: "binary",
          });

          assert.isTrue(Bitstring.validateSegment(segment, 1));
        });

        it("string literal value with no size", () => {
          const segment = Type.bitstringSegment(Type.string("abc"), {
            type: "binary",
          });

          assert.isTrue(Bitstring.validateSegment(segment, 1));
        });

        it("text value with unit 1 and no size", () => {
          const segment = Type.bitstringSegment(Type.bitstring("abc"), {
            type: "binary",
            unit: 1n,
          });

          assert.isTrue(Bitstring.validateSegment(segment, 1));
        });

        it("text value with at least as many code units as the size", () => {
          const segment = Type.bitstringSegment(Type.bitstring("abc"), {
            type: "binary",
            size: Type.integer(3),
          });

          assert.isTrue(Bitstring.validateSegment(segment, 1));
        });
      });
    });

    describe("bitstring segments", () => {
      it("bitstring value", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "bitstring",
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("value with leftover bits", () => {
        const segment = Type.bitstringSegment(
          Bitstring.fromBits([0, 0, 0, 1]),
          {type: "bitstring"},
        );

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("size", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "bitstring",
          size: Type.integer(8),
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("integer value", () => {
        const segment = Type.bitstringSegment(Type.integer(1), {
          type: "bitstring",
        });

        assertConstructionError(
          segment,
          "binary",
          "expected a binary but got: 1",
        );
      });
      it("float value", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {
          type: "bitstring",
        });

        assertConstructionError(
          segment,
          "binary",
          "expected a binary but got: 1.5",
        );
      });
      it("atom value", () => {
        const segment = Type.bitstringSegment(Type.atom("a"), {
          type: "bitstring",
        });

        assertConstructionError(
          segment,
          "binary",
          "expected a binary but got: :a",
        );
      });
      it("value shorter than the size", () => {
        const segment = Type.bitstringSegment(Type.bitstring("abc"), {
          type: "bitstring",
          size: Type.integer(32),
        });

        assertConstructionError(
          segment,
          "binary",
          `the value "abc" is shorter than the size of the segment`,
        );
      });
    });

    describe("utf8 segments", () => {
      it("integer code point", () => {
        const segment = Type.bitstringSegment(Type.integer(97), {type: "utf8"});

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("string literal", () => {
        const segment = Type.bitstringSegment(Type.string("abc"), {
          type: "utf8",
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("atom value", () => {
        const segment = Type.bitstringSegment(Type.atom("a"), {type: "utf8"});

        assertConstructionError(
          segment,
          "utf8",
          "expected a non-negative integer encodable as utf8 but got: :a",
        );
      });
      it("float value", () => {
        const segment = Type.bitstringSegment(Type.float(1.5), {type: "utf8"});

        assertConstructionError(
          segment,
          "utf8",
          "expected a non-negative integer encodable as utf8 but got: 1.5",
        );
      });
      it("runtime bitstring value", () => {
        const segment = Type.bitstringSegment(Type.bitstring("a"), {
          type: "utf8",
        });

        assertConstructionError(
          segment,
          "utf8",
          `expected a non-negative integer encodable as utf8 but got: "a"`,
        );
      });
      it("negative integer", () => {
        const segment = Type.bitstringSegment(Type.integer(-1), {type: "utf8"});

        assertConstructionError(
          segment,
          "utf8",
          "expected a non-negative integer encodable as utf8 but got: -1",
        );
      });
      it("integer above the last code point", () => {
        const segment = Type.bitstringSegment(Type.integer(0x110000), {
          type: "utf8",
        });

        assertConstructionError(
          segment,
          "utf8",
          "expected a non-negative integer encodable as utf8 but got: 1114112",
        );
      });
      it("surrogate", () => {
        const segment = Type.bitstringSegment(Type.integer(0xd800), {
          type: "utf8",
        });

        assertConstructionError(
          segment,
          "utf8",
          "expected a non-negative integer encodable as utf8 but got: 55296",
        );
      });
    });

    describe("utf16 segments", () => {
      it("integer code point", () => {
        const segment = Type.bitstringSegment(Type.integer(97), {
          type: "utf16",
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("atom value", () => {
        const segment = Type.bitstringSegment(Type.atom("a"), {type: "utf16"});

        assertConstructionError(
          segment,
          "utf16",
          "expected a non-negative integer encodable as utf16 but got: :a",
        );
      });
    });

    describe("utf32 segments", () => {
      it("integer code point", () => {
        const segment = Type.bitstringSegment(Type.integer(97), {
          type: "utf32",
        });

        assert.isTrue(Bitstring.validateSegment(segment, 1));
      });
      it("atom value", () => {
        const segment = Type.bitstringSegment(Type.atom("a"), {type: "utf32"});

        assertConstructionError(
          segment,
          "utf32",
          "expected a non-negative integer encodable as utf32 but got: :a",
        );
      });
    });
  });

  describe("wellFormedText()", () => {
    it("returns the text of a bitstring created from text", () => {
      assert.equal(Bitstring.wellFormedText(Type.bitstring("aé")), "aé");
    });

    it("decodes a bitstring created from bytes and keeps its text", () => {
      const bitstring = Bitstring.fromBytes([0x61, 0xc3, 0xa9]);

      assert.equal(Bitstring.wellFormedText(bitstring), "aé");
      assert.equal(Bitstring.cachedText(bitstring), "aé");
    });

    it("returns null for invalid UTF-8", () => {
      assert.isNull(Bitstring.wellFormedText(Bitstring.fromBytes([0xff])));
    });

    it("returns null for a bitstring with leftover bits", () => {
      assert.isNull(Bitstring.wellFormedText(Type.bitstring([1, 0, 1])));
    });
  });
});
