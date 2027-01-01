"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/bitstring_test.exs
// Always update both together.
describe("Bitstring", () => {
  // The segments below are the ones the Elixir compiler gives for the related Elixir test, in the
  // form compiled code passes them to Bitstring.build().

  // A binary or bitstring segment that comes first and takes the whole value.
  const append = (value, unit = 8) => ["append", 1, unit, false, value, null];

  const binary = (index, value, size, unit = 8) => [
    "binary",
    index,
    unit,
    false,
    value,
    Type.integer(size),
  ];

  const float = (index, value, size = 64) => [
    "float",
    index,
    1,
    false,
    value,
    Type.integer(size),
  ];

  const integer = (index, value, size = 8) => [
    "integer",
    index,
    1,
    false,
    Type.integer(value),
    Type.integer(size),
  ];

  // A binary constant.
  const string = (value) => ["string", 0, 8, false, value, null];

  const assertBuildsBits = (segments, bits) => {
    assertBoxedStrictEqual(Bitstring.build(segments), Type.bitstring(bits));
  };

  const assertBuildsBytes = (segments, bytes) => {
    assertBoxedStrictEqual(
      Bitstring.build(segments),
      Bitstring.fromBytes(bytes),
    );
  };

  const assertBuildError = (segments, details) => {
    assertBoxedError(
      () => Bitstring.build(segments),
      "ArgumentError",
      `construction of binary failed: ${details}`,
    );
  };

  describe("number and structure of segments", () => {
    it("builds empty bitstring without segments", () => {
      assertBuildsBits([], []);
    });

    it("builds single-segment bitstring", () => {
      assertBuildsBits([integer(1, 1, 1)], [1]);
    });

    it("builds multiple-segment bitstring", () => {
      assertBuildsBits([integer(1, 1, 1), integer(2, 1, 1)], [1, 1]);
    });
  });

  describe("defaults", () => {
    it("for bitstring value", () => {
      assertBuildsBits([append(Type.bitstring([1, 0, 1, 0]), 1)], [1, 0, 1, 0]);
    });

    it("for float value", () => {
      const segments = [float(1, Type.float(123.45))];

      assertBuildsBytes(segments, [64, 94, 220, 204, 204, 204, 204, 205]);

      // 64 == 0b01000000
      // 94 == 0b01011110
      // 220 == 0b11011100
      // 204 == 0b11001100
      // 204 == 0b11001100
      // 204 == 0b11001100
      // 204 == 0b11001100
      // 205 == 0b11001101

      // prettier-ignore
      assertBuildsBits(segments, [
        0, 1, 0, 0, 0, 0, 0, 0,
        0, 1, 0, 1, 1, 1, 1, 0,
        1, 1, 0, 1, 1, 1, 0, 0,
        1, 1, 0, 0, 1, 1, 0, 0,
        1, 1, 0, 0, 1, 1, 0, 0,
        1, 1, 0, 0, 1, 1, 0, 0,
        1, 1, 0, 0, 1, 1, 0, 0,
        1, 1, 0, 0, 1, 1, 0, 1,
      ]);
    });

    it("for positive integer value that fits in 8 bits", () => {
      // 170 == 0b10101010
      assertBuildsBits([integer(1, 170)], [1, 0, 1, 0, 1, 0, 1, 0]);
    });

    it("for negative integer value that fits in 8 bits", () => {
      // -22 == 0b11101010
      // 234 == 0b11101010

      assertBuildsBytes([integer(1, -22)], [234]);
      assertBuildsBits([integer(1, -22)], [1, 1, 1, 0, 1, 0, 1, 0]);
    });

    it("for positive integer value that fits in 12 bits", () => {
      // 4010 == 0b111110101010
      // 170 == 0b10101010

      assertBuildsBytes([integer(1, 4010)], [170]);
      assertBuildsBits([integer(1, 4010)], [1, 0, 1, 0, 1, 0, 1, 0]);
    });

    it("for negative integer value that fits in 12 bits", () => {
      // -86 == 0b111110101010
      // 170 == 0b10101010

      assertBuildsBytes([integer(1, -86)], [170]);
      assertBuildsBits([integer(1, -86)], [1, 0, 1, 0, 1, 0, 1, 0]);
    });

    it("for string value", () => {
      const segments = [string(Type.bitstring("全息图"))];

      assertBuildsBytes(
        segments,
        [229, 133, 168, 230, 129, 175, 229, 155, 190],
      );

      // 229 == 0b11100101
      // 133 == 0b10000101
      // 168 == 0b10101000
      // 230 == 0b11100110
      // 129 == 0b10000001
      // 175 == 0b10101111
      // 229 == 0b11100101
      // 155 == 0b10011011
      // 190 == 0b10111110

      // prettier-ignore
      assertBuildsBits(segments, [
        1, 1, 1, 0, 0, 1, 0, 1,
        1, 0, 0, 0, 0, 1, 0, 1,
        1, 0, 1, 0, 1, 0, 0, 0,
        1, 1, 1, 0, 0, 1, 1, 0,
        1, 0, 0, 0, 0, 0, 0, 1,
        1, 0, 1, 0, 1, 1, 1, 1,
        1, 1, 1, 0, 0, 1, 0, 1,
        1, 0, 0, 1, 1, 0, 1, 1,
        1, 0, 1, 1, 1, 1, 1, 0,
      ]);
    });
  });

  describe("binary type modifier", () => {
    it("with bitstring value when number of bits is divisible by 8", () => {
      const bits = [1, 0, 1, 0, 1, 0, 1, 0];

      assertBuildsBits([append(Type.bitstring(bits))], bits);
    });

    it("with bitstring value when number of bits is not divisible by 8", () => {
      // 5 == 0b101

      assertBuildError(
        [append(Type.bitstring([1, 0, 1]))],
        "segment 1 of type 'binary': the size of the value <<5::size(3)>> is not a multiple of the unit for the segment",
      );
    });

    it("with float value", () => {
      assertBuildError(
        [append(Type.float(123.45))],
        "segment 1 of type 'binary': expected a binary but got: 123.45",
      );
    });

    it("with integer value", () => {
      assertBuildError(
        [append(Type.integer(170))],
        "segment 1 of type 'binary': expected a binary but got: 170",
      );
    });

    it("with atom value", () => {
      assertBuildError(
        [append(Type.atom("a"))],
        "segment 1 of type 'binary': expected a binary but got: :a",
      );
    });

    it("with bitstring value not a multiple of unit 16", () => {
      assertBuildError(
        [append(Type.bitstring("abc"), 16)],
        "segment 1 of type 'binary': the size of the value \"abc\" is not a multiple of the unit for the segment",
      );
    });

    it("with bitstring value shorter than the size", () => {
      assertBuildError(
        [binary(1, Type.bitstring("abc"), 4)],
        "segment 1 of type 'binary': the value \"abc\" is shorter than the size of the segment",
      );
    });

    it("with string value", () => {
      // See the defaults test for string value.
      assertBuildsBytes(
        [append(Type.bitstring("全息图"))],
        [229, 133, 168, 230, 129, 175, 229, 155, 190],
      );
    });

    it("error frame carries the failure cause in its error_info", () => {
      let caught;

      try {
        Bitstring.build([append(Type.integer(170))]);
      } catch (error) {
        caught = error;
      }

      assert.isDefined(caught, "expected the build to raise");

      assertBoxedStrictEqual(
        caught.stacktrace[0].errorInfo,
        Type.map([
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
      );
    });
  });

  describe("bitstring type modifier", () => {
    it("with bitstring value", () => {
      // See the defaults test for bitstring value.
      assertBuildsBits([append(Type.bitstring([1, 0, 1, 0]), 1)], [1, 0, 1, 0]);
    });

    it("with float value", () => {
      assertBuildError(
        [append(Type.float(123.45), 1)],
        "segment 1 of type 'binary': expected a binary but got: 123.45",
      );
    });

    it("with integer value", () => {
      assertBuildError(
        [append(Type.integer(170), 1)],
        "segment 1 of type 'binary': expected a binary but got: 170",
      );
    });

    it("with atom value", () => {
      assertBuildError(
        [append(Type.atom("a"), 1)],
        "segment 1 of type 'binary': expected a binary but got: :a",
      );
    });

    it("with bitstring value shorter than the size", () => {
      assertBuildError(
        [binary(1, Type.bitstring("abc"), 32, 1)],
        "segment 1 of type 'binary': the value \"abc\" is shorter than the size of the segment",
      );
    });

    it("with string value", () => {
      // See the defaults test for string value.
      assertBuildsBytes(
        [append(Type.bitstring("全息图"), 1)],
        [229, 133, 168, 230, 129, 175, 229, 155, 190],
      );
    });
  });

  describe("float type modifier", () => {
    it("with bitstring value", () => {
      assertBuildError(
        [float(1, Type.bitstring([1, 0, 1]))],
        "segment 1 of type 'float': expected a float or an integer but got: <<5::size(3)>>",
      );
    });

    it("with float value", () => {
      // See the defaults test for float value.
      assertBuildsBytes(
        [float(1, Type.float(123.45))],
        [64, 94, 220, 204, 204, 204, 204, 205],
      );
    });

    it("with float value when size doesn't result in 16, 32 or 64", () => {
      assertBuildError(
        [float(1, Type.float(123.45), 24)],
        "segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 24",
      );
    });

    it("with float value when size is 8", () => {
      assertBuildError(
        [float(1, Type.float(1.5), 8)],
        "segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 8",
      );
    });

    it("with integer value when size is 8", () => {
      assertBuildError(
        [float(1, Type.integer(1), 8)],
        "segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 8",
      );
    });

    it("with float value when size is 0", () => {
      assertBuildError(
        [float(1, Type.float(1.5), 0)],
        "segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 0",
      );
    });

    it("with integer value when size is 0", () => {
      assertBuildError(
        [float(1, Type.integer(1), 0)],
        "segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 0",
      );
    });

    it("with atom value", () => {
      assertBuildError(
        [float(1, Type.atom("a"))],
        "segment 1 of type 'float': expected a float or an integer but got: :a",
      );
    });

    it("with list value", () => {
      assertBuildError(
        [float(1, Type.list([Type.integer(1)]))],
        "segment 1 of type 'float': expected a float or an integer but got: [1]",
      );
    });

    it("with tuple value", () => {
      assertBuildError(
        [float(1, Type.tuple([Type.integer(1)]))],
        "segment 1 of type 'float': expected a float or an integer but got: {1}",
      );
    });

    it("with string value in a later segment", () => {
      assertBuildError(
        [string(Bitstring.fromBytes([1])), float(2, Type.bitstring("abc"))],
        "segment 2 of type 'float': expected a float or an integer but got: \"abc\"",
      );
    });

    it("with integer value", () => {
      const segments = [float(1, Type.integer(1234567890123456789n))];

      assertBoxedStrictEqual(
        Bitstring.build(segments),
        Bitstring.build([float(1, Type.float(Number(1234567890123456789n)))]),
      );

      assertBuildsBytes(segments, [67, 177, 34, 16, 244, 125, 233, 129]);

      // 67 == 0b01000011
      // 177 == 0b10110001
      // 34 == 0b00100010
      // 16 == 0b00010000
      // 244 == 0b11110100
      // 125 == 0b01111101
      // 233 == 0b11101001
      // 129 == 0b10000001

      // prettier-ignore
      assertBuildsBits(segments, [
        0, 1, 0, 0, 0, 0, 1, 1,
        1, 0, 1, 1, 0, 0, 0, 1,
        0, 0, 1, 0, 0, 0, 1, 0,
        0, 0, 0, 1, 0, 0, 0, 0,
        1, 1, 1, 1, 0, 1, 0, 0,
        0, 1, 1, 1, 1, 1, 0, 1,
        1, 1, 1, 0, 1, 0, 0, 1,
        1, 0, 0, 0, 0, 0, 0, 1,
      ]);
    });

    it("with integer variable value, 64-bit size", () => {
      assertBuildsBytes(
        [float(1, Type.integer(1), 64)],
        [63, 240, 0, 0, 0, 0, 0, 0],
      );
    });

    it("with integer variable value, 32-bit size", () => {
      assertBuildsBytes([float(1, Type.integer(1), 32)], [63, 128, 0, 0]);
    });

    it("with integer variable value, 16-bit size", () => {
      assertBuildsBytes([float(1, Type.integer(1), 16)], [60, 0]);
    });

    it("with negative integer variable value", () => {
      assertBuildsBytes(
        [float(1, Type.integer(-3), 64)],
        [192, 8, 0, 0, 0, 0, 0, 0],
      );
    });

    it("with positive integer value too big for a float", () => {
      const big = 2n ** 1100n;

      assertBuildError(
        [float(1, Type.integer(big))],
        `segment 1 of type 'float': the value ${big} is outside the range expressible as a float`,
      );
    });

    it("with negative integer value too big for a float", () => {
      const big = -(2n ** 1100n);

      assertBuildError(
        [float(1, Type.integer(big))],
        `segment 1 of type 'float': the value ${big} is outside the range expressible as a float`,
      );
    });

    it("with integer value too big for a float in a later segment", () => {
      const big = 2n ** 1100n;

      assertBuildError(
        [string(Bitstring.fromBytes([1])), float(2, Type.integer(big))],
        `segment 2 of type 'float': the value ${big} is outside the range expressible as a float`,
      );
    });

    it("with integer value too big for 32 bits but not for a float", () => {
      assertBuildsBytes(
        [float(1, Type.integer(2n ** 200n), 32)],
        [127, 128, 0, 0],
      );
    });

    it("with integer value of 2^64 or more, converted the way the BEAM does", () => {
      const segments = [float(1, Type.integer(2n ** 120n + 2n ** 67n + 1n))];

      assertBoxedStrictEqual(
        Bitstring.build(segments),
        Bitstring.build([float(1, Type.float(1.3292279957849162e36))]),
      );

      assertBuildsBytes(segments, [71, 112, 0, 0, 0, 0, 0, 1]);
    });

    it("with integer value of 2^64 or more in a 32-bit segment, converted the way the BEAM does", () => {
      assertBuildsBytes(
        [float(1, Type.integer(151115736459027918356481n), 32)],
        [102, 0, 0, 1],
      );
    });

    it("with positive integer value too big for 16 bits", () => {
      assertBuildsBytes([float(1, Type.integer(1000000000), 16)], [124, 0]);
    });

    it("with negative integer value too big for 16 bits", () => {
      assertBuildsBytes([float(1, Type.integer(-1000000000), 16)], [252, 0]);
    });

    it("with float value that rounds up past the 16-bit range", () => {
      assertBuildsBytes([float(1, Type.float(65520.0), 16)], [124, 0]);
    });

    it("with float value that rounds down to the largest 16-bit float", () => {
      assertBuildsBytes([float(1, Type.float(65519.0), 16)], [123, 255]);
    });

    it("with string value consisting of a single ASCI character", () => {
      assertBuildError(
        [float(1, Type.bitstring("a"))],
        "segment 1 of type 'float': expected a float or an integer but got: \"a\"",
      );
    });

    it("with string value consisting of multiple ASCI characters", () => {
      assertBuildError(
        [float(1, Type.bitstring("abc"))],
        "segment 1 of type 'float': expected a float or an integer but got: \"abc\"",
      );
    });
  });
});
