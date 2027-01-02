"use strict";

import {
  assert,
  assertBoxedStrictEqual,
  clauseFunFixture,
  contextFixture,
  defineRuntimeGlobals,
} from "../../support/helpers.mjs";

import {defineModule1Fixture} from "../../support/fixtures/ex_js_consistency/match_operator/module_1.mjs";

import Bitstring from "../../../../assets/js/bitstring.mjs";
import Erlang from "../../../../assets/js/erlang/erlang.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();
defineModule1Fixture();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/interpreter/match_operator_test.exs
// Always update both together.
// A failed match returns false here, and raises MatchError in the Elixir test.
//
// left and right args are not stored in temporary variables but used directly in matchOperator() call,
// to make the test as close as possible to real behaviour in which the matchOperator() call is encoded as a whole.
describe("matchOperator()", () => {
  const varsWithEmptyMatchedValues = {a: Type.integer(9), __matched__: {}};

  let context;

  beforeEach(() => {
    context = contextFixture({vars: {a: Type.integer(9)}});
  });

  describe("atom type", () => {
    // :abc = :abc
    it("left atom == right atom", () => {
      const result = Interpreter.matchOperator(
        Type.atom("abc"),
        Type.atom("abc"),
        context,
      );

      assert.deepStrictEqual(result, Type.atom("abc"));
      assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
    });

    // :abc = :xyz
    it("left atom != right atom", () => {
      const myAtom = Type.atom("xyz");

      const result = Interpreter.matchOperator(
        myAtom,
        Type.atom("abc"),
        context,
      );

      assert.isFalse(result);
    });

    // :abc = 2
    it("left atom != right non-atom", () => {
      const myInteger = Type.integer(2);

      const result = Interpreter.matchOperator(
        myInteger,
        Type.atom("abc"),
        context,
      );

      assert.isFalse(result);
    });
  });

  describe("bitstring type", () => {
    const emptyBitstringPattern = Type.bitstringPattern([]);
    const emptyBitstringValue = Type.bitstring([]);

    const multiSegmentBitstringValue = Type.bitstring([
      Type.bitstringSegment(Type.integer(1), {type: "integer"}),
      Type.bitstringSegment(Type.integer(2), {type: "integer"}),
    ]);

    // <<>> = <<>>
    it("left empty bitstring == right empty bitstring", () => {
      const result = Interpreter.matchOperator(
        emptyBitstringValue,
        emptyBitstringPattern,
        context,
      );

      assertBoxedStrictEqual(result, emptyBitstringValue);
    });

    // <<>> = <<1::1, 0::1>>
    it("left empty bitstring != right non-empty bitstring", () => {
      const myBitstring = Type.bitstring([1, 0]);

      const result = Interpreter.matchOperator(
        myBitstring,
        emptyBitstringPattern,
        context,
      );

      assert.isFalse(result);
    });

    // <<>> = :abc
    it("left empty bitstring != right non-bitstring", () => {
      const myAtom = Type.atom("abc");

      const result = Interpreter.matchOperator(
        myAtom,
        emptyBitstringPattern,
        context,
      );

      assert.isFalse(result);
    });

    it("left literal single-segment bitstring == right literal single-segment bitstring", () => {
      const result = Interpreter.matchOperator(
        Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        ]),
        Type.bitstringPattern([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        ]),
        context,
      );

      const expected = Type.bitstring([
        Type.bitstringSegment(Type.integer(1), {type: "integer"}),
      ]);

      assertBoxedStrictEqual(result, expected);
    });

    it("left literal single-segment bitstring != right literal single-segment bitstring", () => {
      const myBitstring = Type.bitstring([
        Type.bitstringSegment(Type.integer(2), {type: "integer"}),
      ]);

      const result = Interpreter.matchOperator(
        myBitstring,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        ]),
        context,
      );

      assert.isFalse(result);
    });

    it("left literal single-segment bitstring != right non-bitstring", () => {
      const myAtom = Type.atom("abc");

      const result = Interpreter.matchOperator(
        myAtom,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        ]),
        context,
      );

      assert.isFalse(result);
    });

    it("multiple literal bitstring segments", () => {
      const result = Interpreter.matchOperator(
        Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {
            type: "integer",
            size: Type.integer(1),
          }),
          Type.bitstringSegment(Type.integer(0), {
            type: "integer",
            size: Type.integer(1),
          }),
        ]),
        Type.bitstringPattern([
          Type.bitstringSegment(Type.integer(1), {
            type: "integer",
            size: Type.integer(1),
          }),
          Type.bitstringSegment(Type.integer(0), {
            type: "integer",
            size: Type.integer(1),
          }),
        ]),
        context,
      );

      const expected = Type.bitstring([
        Type.bitstringSegment(Type.integer(1), {
          type: "integer",
          size: Type.integer(1),
        }),
        Type.bitstringSegment(Type.integer(0), {
          type: "integer",
          size: Type.integer(1),
        }),
      ]);

      assertBoxedStrictEqual(result, expected);
    });

    it("multiple literal float segments", () => {
      const result = Interpreter.matchOperator(
        Type.bitstring([
          Type.bitstringSegment(Type.float(1.0), {type: "float"}),
          Type.bitstringSegment(Type.float(2.0), {type: "float"}),
        ]),
        Type.bitstringPattern([
          Type.bitstringSegment(Type.float(1.0), {type: "float"}),
          Type.bitstringSegment(Type.float(2.0), {type: "float"}),
        ]),
        context,
      );

      const expected = Type.bitstring([
        Type.bitstringSegment(Type.float(1.0), {type: "float"}),
        Type.bitstringSegment(Type.float(2.0), {type: "float"}),
      ]);

      assertBoxedStrictEqual(result, expected);
    });

    // <<1.1::float-size(32)>> = <<1.1::float-size(32)>>
    it("float segment with a literal value that doesn't fit 32 bits", () => {
      const myBitstring = Type.bitstring([
        Type.bitstringSegment(Type.float(1.1), {
          type: "float",
          size: Type.integer(32),
        }),
      ]);

      const result = Interpreter.matchOperator(
        myBitstring,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.float(1.1), {
            type: "float",
            size: Type.integer(32),
          }),
        ]),
        context,
      );

      assert.isFalse(result);
    });

    // <<1.1::float-size(16)>> = <<1.1::float-size(16)>>
    it("float segment with a literal value that doesn't fit 16 bits", () => {
      const myBitstring = Type.bitstring([
        Type.bitstringSegment(Type.float(1.1), {
          type: "float",
          size: Type.integer(16),
        }),
      ]);

      const result = Interpreter.matchOperator(
        myBitstring,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.float(1.1), {
            type: "float",
            size: Type.integer(16),
          }),
        ]),
        context,
      );

      assert.isFalse(result);
    });

    // <<-0.0::float-size(16)>> = <<0::16>>
    it("literal negative zero float segment against positive zero", () => {
      const myBitstring = Type.bitstring([
        Type.bitstringSegment(Type.integer(0), {
          type: "integer",
          size: Type.integer(16),
        }),
      ]);

      const result = Interpreter.matchOperator(
        myBitstring,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.float(-0.0), {
            type: "float",
            size: Type.integer(16),
          }),
        ]),
        context,
      );

      assert.isFalse(result);
    });

    // <<1::float>> = <<1.0::float>>
    // (the compiler turns the integer literal into a float)
    it("literal integer float segment", () => {
      const result = Interpreter.matchOperator(
        Type.bitstring([
          Type.bitstringSegment(Type.float(1.0), {type: "float"}),
        ]),
        Type.bitstringPattern([
          Type.bitstringSegment(Type.float(1.0), {type: "float"}),
        ]),
        context,
      );

      const expected = Type.bitstring([
        Type.bitstringSegment(Type.float(1.0), {type: "float"}),
      ]);

      assertBoxedStrictEqual(result, expected);
    });

    // <<-1::float>> = <<-1.0::float>>
    // (the compiler turns the integer literal into a float)
    it("literal negative integer float segment", () => {
      const result = Interpreter.matchOperator(
        Type.bitstring([
          Type.bitstringSegment(Type.float(-1.0), {type: "float"}),
        ]),
        Type.bitstringPattern([
          Type.bitstringSegment(Type.float(-1.0), {type: "float"}),
        ]),
        context,
      );

      const expected = Type.bitstring([
        Type.bitstringSegment(Type.float(-1.0), {type: "float"}),
      ]);

      assertBoxedStrictEqual(result, expected);
    });

    // x = 0; <<^x::float>> = <<0.0::float>>
    it("pinned integer float segment", () => {
      const myBitstring = Type.bitstring([
        Type.bitstringSegment(Type.float(0.0), {type: "float"}),
      ]);

      const result = Interpreter.matchOperator(
        myBitstring,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.integer(0), {type: "float"}),
        ]),
        context,
      );

      assert.isFalse(result);
    });

    describe("integer segment wider than the BEAM's integers", () => {
      const matchValue = (right, signedness) => {
        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "integer",
            size: Type.integer(4_194_241),
            signedness,
          }),
        ]);

        return Interpreter.matchOperator(right, left, context);
      };

      // <<value::size(4_194_241)>> = <<0::1, -1::size(4_194_240)>>
      it("value that fits", () => {
        const bytes = new Uint8Array(524_281).fill(0xff);
        bytes[0] = 0x7f;

        const right = Bitstring.fromBytes(bytes, 1);

        assert.isTrue(matchValue(right, "unsigned") === right);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        const matched = Type.integerToBigInt(context.vars.__matched__.value);

        // isTrue keeps the huge integer out of the failure message.
        assert.isTrue(matched === (1n << 4_194_240n) - 1n);
      });

      // <<value::size(4_194_241)>> = <<-1::size(4_194_241)>>
      it("unsigned value past the limit", () => {
        const right = Bitstring.fromBytes(
          new Uint8Array(524_281).fill(0xff),
          1,
        );

        assert.isTrue(matchValue(right, "unsigned") === false);
      });

      // <<value::signed-size(4_194_241)>> = <<1::1, 0::size(4_194_240)>>
      it("signed value past the limit", () => {
        const bytes = new Uint8Array(524_281);
        bytes[0] = 0x80;

        const right = Bitstring.fromBytes(bytes, 1);

        assert.isTrue(matchValue(right, "signed") === false);
      });

      const matchBeforeRest = (value) => {
        const bytes = new Uint8Array(524_283).fill(0xff);
        bytes[524_281] = 1;
        bytes[524_282] = 2;

        const right = Bitstring.fromBytes(bytes);

        const left = Type.bitstringPattern([
          Type.bitstringSegment(value, {
            type: "integer",
            size: Type.integer(4_194_248),
          }),
          Type.bitstringSegment(Type.variablePattern("r"), {type: "binary"}),
        ]);

        return Interpreter.matchOperator(right, left, context);
      };

      // <<_h::size(4_194_248), r::binary>> = <<-1::size(4_194_248), 1, 2>>
      it("value past the limit, read variable with a leading underscore", () => {
        const result = matchBeforeRest(Type.variablePattern("_h"));

        assert.isTrue(result === false);
      });

      // <<_::size(4_194_248), r::binary>> = <<0::size(4_194_248), 1, 2>>
      it("value that fits, match placeholder", () => {
        const bytes = new Uint8Array(524_283);
        bytes[524_281] = 1;
        bytes[524_282] = 2;

        const right = Bitstring.fromBytes(bytes);

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.matchPlaceholder(), {
            type: "integer",
            size: Type.integer(4_194_248),
          }),
          Type.bitstringSegment(Type.variablePattern("r"), {type: "binary"}),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isTrue(result === right);

        assert.deepStrictEqual(
          Bitstring.toBytes(context.vars.__matched__.r),
          new Uint8Array([1, 2]),
        );
      });

      // <<_::size(4_194_248), r::binary>> = <<-1::size(4_194_248), 1, 2>>
      it("value past the limit, match placeholder", () => {
        const result = matchBeforeRest(Type.matchPlaceholder());

        assert.isTrue(result === false);
      });
    });

    // <<_value::float-size(64)>> = <<0x7FF0000000000000::64>>
    it("float segment with infinity bits at 64 bits", () => {
      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(0x7ff0000000000000n), {
          type: "integer",
          size: Type.integer(64),
        }),
      ]);

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(64),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // <<_value::float-size(32)>> = <<0x7F800000::32>>
    it("float segment with infinity bits at 32 bits", () => {
      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(0x7f800000), {
          type: "integer",
          size: Type.integer(32),
        }),
      ]);

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(32),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // <<_value::float-size(16)>> = <<0x7C00::16>>
    it("float segment with infinity bits at 16 bits", () => {
      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(0x7c00), {
          type: "integer",
          size: Type.integer(16),
        }),
      ]);

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(16),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // <<_value::float-size(16)>> = <<0xFC00::16>>
    it("float segment with negative infinity bits at 16 bits", () => {
      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(0xfc00), {
          type: "integer",
          size: Type.integer(16),
        }),
      ]);

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(16),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // <<_value::float-size(32)>> = <<0x7FC00000::32>>
    it("float segment with NaN bits at 32 bits", () => {
      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(0x7fc00000), {
          type: "integer",
          size: Type.integer(32),
        }),
      ]);

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(32),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // <<_value::float-size(16)>> = <<0x7E00::16>>
    it("float segment with NaN bits at 16 bits", () => {
      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(0x7e00), {
          type: "integer",
          size: Type.integer(16),
        }),
      ]);

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(16),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // <<_::float-size(32)>> = <<0x7F800000::32>>
    it("match placeholder float segment with infinity bits at 32 bits", () => {
      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(0x7f800000), {
          type: "integer",
          size: Type.integer(32),
        }),
      ]);

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.matchPlaceholder(), {
          type: "float",
          size: Type.integer(32),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // <<value::float-size(16)>> = <<0x7BFF::16>>
    it("16-bit float segment with the largest finite float", () => {
      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(0x7bff), {
          type: "integer",
          size: Type.integer(16),
        }),
      ]);

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(16),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {value: Type.float(65504.0)},
      });
    });

    // <<value::float-size(0)>> = <<>>
    it("float segment of size 0", () => {
      const right = Type.bitstring("");

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(0),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {value: Type.float(+0.0)},
      });

      assert.isFalse(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Object.is(Type.floatToNumber(context.vars.__matched__.value), -0),
      );
    });

    // <<+0.0::float-size(0)>> = <<>>
    it("literal +0.0 float segment of size 0", () => {
      const right = Type.bitstring("");

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.float(+0.0), {
          type: "float",
          size: Type.integer(0),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);
    });

    // <<1.5::float-size(0)>> = <<>>
    it("literal 1.5 float segment of size 0", () => {
      const right = Type.bitstring("");

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.float(1.5), {
          type: "float",
          size: Type.integer(0),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // <<_::float-size(0)>> = <<>>
    it("match placeholder float segment of size 0", () => {
      const right = Type.bitstring("");

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.matchPlaceholder(), {
          type: "float",
          size: Type.integer(0),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);
    });

    // <<value::float-size(0), rest::binary>> = "ab"
    it("float segment of size 0 followed by another segment", () => {
      const right = Type.bitstring("ab");

      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(0),
        }),
        Type.bitstringSegment(Type.variablePattern("rest"), {
          type: "binary",
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        context.vars.__matched__.value,
        Type.float(+0.0),
      );

      assertBoxedStrictEqual(
        context.vars.__matched__.rest,
        Type.bitstring("ab"),
      );
    });

    it("multiple literal integer segments", () => {
      const result = Interpreter.matchOperator(
        Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
          Type.bitstringSegment(Type.integer(2), {type: "integer"}),
        ]),
        Type.bitstringPattern([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
          Type.bitstringSegment(Type.integer(2), {type: "integer"}),
        ]),
        context,
      );

      const expected = Type.bitstring([
        Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        Type.bitstringSegment(Type.integer(2), {type: "integer"}),
      ]);

      assertBoxedStrictEqual(result, expected);
    });

    it("multiple literal string segments", () => {
      const result = Interpreter.matchOperator(
        Type.bitstring([
          Type.bitstringSegment(Type.string("aaa"), {type: "binary"}),
          Type.bitstringSegment(Type.string("bbb"), {type: "binary"}),
        ]),
        Type.bitstringPattern([
          Type.bitstringSegment(Type.string("aaa"), {type: "binary"}),
          Type.bitstringSegment(Type.string("bbb"), {type: "binary"}),
        ]),
        context,
      );

      const expected = Type.bitstring([
        Type.bitstringSegment(Type.string("aaa"), {type: "binary"}),
        Type.bitstringSegment(Type.string("bbb"), {type: "binary"}),
      ]);

      assertBoxedStrictEqual(result, expected);
    });

    // <<x::integer>> = <<1>>
    it("left single-segment bitstring with variable pattern == right bitstring", () => {
      const myBitstring = Type.bitstring([
        Type.bitstringSegment(Type.integer(1), {type: "integer"}),
      ]);

      const result = Interpreter.matchOperator(
        myBitstring,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("x"), {type: "integer"}),
        ]),
        context,
      );

      assertBoxedStrictEqual(result, myBitstring);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
        },
      });
    });

    // <<x::integer, y::integer>> = <<1, 2>>
    it("left multiple-segment bitstring with variable patterns == right bitstring", () => {
      const result = Interpreter.matchOperator(
        multiSegmentBitstringValue,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("x"), {type: "integer"}),
          Type.bitstringSegment(Type.variablePattern("y"), {type: "integer"}),
        ]),
        context,
      );

      assertBoxedStrictEqual(result, multiSegmentBitstringValue);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
          y: Type.integer(2),
        },
      });
    });

    const repeatedVarPattern = Type.tuple([
      Type.variablePattern("x"),
      Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("x"), {type: "float"}),
      ]),
    ]);

    const buildRepeatedVarTerm = (first, second) =>
      Type.tuple([
        Type.float(first),
        Type.bitstring([
          Type.bitstringSegment(Type.float(second), {type: "float"}),
        ]),
      ]);

    // {x, <<x::float>>}, matched against {1.0, <<1.0::float>>} without raising
    it("variable repeated in a segment, same value", () => {
      const term = buildRepeatedVarTerm(1.0, 1.0);
      const result = Interpreter.matchOperator(
        term,
        repeatedVarPattern,
        context,
      );

      assertBoxedStrictEqual(result, term);
    });

    // {x, <<x::float>>}, matched against {1.0, <<2.0::float>>} without raising
    it("variable repeated in a segment, different value", () => {
      const result = Interpreter.matchOperator(
        buildRepeatedVarTerm(1.0, 2.0),
        repeatedVarPattern,
        context,
      );

      assert.isFalse(result);
    });

    // {x, <<x::float>>}, matched against {0.0, <<-0.0::float>>} without raising
    it("variable repeated in a segment, float zeros of different signs", () => {
      const result = Interpreter.matchOperator(
        buildRepeatedVarTerm(0.0, -0.0),
        repeatedVarPattern,
        context,
      );

      assert.isFalse(result);
    });

    describe("literal integer segment", () => {
      const matchLiteral = (right, value, opts) =>
        Interpreter.matchOperator(
          right,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(value), {
              type: "integer",
              ...opts,
            }),
          ]),
          context,
        );

      // <<5::2>> = <<1::2>>
      it("value that doesn't fit the segment", () => {
        const result = matchLiteral(Type.bitstring([0, 1]), 5, {
          size: Type.integer(2),
        });

        assert.isFalse(result);
      });

      // <<-1::8>> = <<255>>
      it("negative value in an unsigned segment", () => {
        const result = matchLiteral(Bitstring.fromBytes([255]), -1, {});

        assert.isFalse(result);
      });

      // <<-1::signed-8>> = <<255>>
      it("negative value in a signed segment", () => {
        const right = Bitstring.fromBytes([255]);
        const result = matchLiteral(right, -1, {signedness: "signed"});

        assertBoxedStrictEqual(result, right);
      });

      // <<255::signed-8>> = <<255>>
      it("value past the largest one of a signed segment", () => {
        const result = matchLiteral(Bitstring.fromBytes([255]), 255, {
          signedness: "signed",
        });

        assert.isFalse(result);
      });

      // <<1::little-16>> = <<1, 0>>
      it("little-endian segment", () => {
        const right = Bitstring.fromBytes([1, 0]);

        const result = matchLiteral(right, 1, {
          size: Type.integer(16),
          endianness: "little",
        });

        assertBoxedStrictEqual(result, right);
      });

      // <<0::size(4_194_241)>> = <<-1::size(4_194_241)>>
      it("chunk whose integer is too big for the BEAM", () => {
        const right = Bitstring.fromBytes(
          new Uint8Array(524_281).fill(0xff),
          1,
        );

        const result = matchLiteral(right, 0, {
          size: Type.integer(4_194_241),
        });

        assert.isTrue(result === false);
      });
    });

    describe("pinned value the BEAM can't build into the segment", () => {
      const matchPinned = (right, segmentValue, opts) =>
        Interpreter.matchOperator(
          right,
          Type.bitstringPattern([Type.bitstringSegment(segmentValue, opts)]),
          context,
        );

      // x = 1.5; <<^x::integer>>, matched against <<1>> without raising
      it("float value in an integer segment", () => {
        const result = matchPinned(Bitstring.fromBytes([1]), Type.float(1.5), {
          type: "integer",
        });

        assert.isFalse(result);
      });

      // x = "abc"; <<^x::float>>, matched against <<0::64>> without raising
      it("binary value in a float segment", () => {
        const result = matchPinned(
          Bitstring.fromBytes([0, 0, 0, 0, 0, 0, 0, 0]),
          Type.bitstring("abc"),
          {type: "float"},
        );

        assert.isFalse(result);
      });

      // x = :a; <<^x::utf8>>, matched against "a" without raising
      it("atom value in a utf8 segment", () => {
        const result = matchPinned(Type.bitstring("a"), Type.atom("a"), {
          type: "utf8",
        });

        assert.isFalse(result);
      });

      // x = 2 ** 1100; <<^x::float>>, matched against <<0::64>> without raising
      it("integer too big for a double in a float segment", () => {
        const result = matchPinned(
          Bitstring.fromBytes([0, 0, 0, 0, 0, 0, 0, 0]),
          Type.integer(2n ** 1100n),
          {type: "float"},
        );

        assert.isFalse(result);
      });

      // n = -1; <<^x::integer-size(^n)>> with x = 1, matched against <<1>> without raising
      it("negative size", () => {
        const result = matchPinned(Bitstring.fromBytes([1]), Type.integer(1), {
          type: "integer",
          size: Type.integer(-1),
        });

        assert.isFalse(result);
      });

      // n = 2 ** 60; <<^x::integer-size(^n)>> with x = 1, matched against <<1>> without raising
      it("size too large to build", () => {
        const result = matchPinned(Bitstring.fromBytes([1]), Type.integer(1), {
          type: "integer",
          size: Type.integer(2n ** 60n),
        });

        assert.isFalse(result);
      });
    });

    // <<3, y::integer>> = <<1, 2>>
    it("first segment in left multi-segment bitstring doesn't match", () => {
      const result = Interpreter.matchOperator(
        multiSegmentBitstringValue,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.integer(3), {type: "integer"}),
          Type.bitstringSegment(Type.variablePattern("y"), {
            type: "integer",
          }),
        ]),
        context,
      );

      assert.isFalse(result);
    });

    // <<1, 2::size(7)>> = <<1, 2>>
    it("last segment in left multi-segment bitstring doesn't match, because there are too few bits", () => {
      const result = Interpreter.matchOperator(
        multiSegmentBitstringValue,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
          Type.bitstringSegment(Type.integer(2), {
            type: "integer",
            size: Type.integer(7),
          }),
        ]),
        context,
      );

      assert.isFalse(result);
    });

    // <<1, 2::size(9)>> = <<1, 2>>
    it("last segment in left multi-segment bitstring doesn't match, because there are too many bits", () => {
      const result = Interpreter.matchOperator(
        multiSegmentBitstringValue,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
          Type.bitstringSegment(Type.integer(2), {
            type: "integer",
            size: Type.integer(9),
          }),
        ]),
        context,
      );

      assert.isFalse(result);
    });

    // Client-only: no Elixir code builds this segment (a pinned binary gets size(byte_size(x))), so it's built by hand.
    it("binary segment without size before the last segment, value that isn't valid UTF-8, text already read", () => {
      const segmentValue = Bitstring.fromBytes([255, 254]);
      Bitstring.maybeSetTextFromBytes(segmentValue);
      assert.isFalse(Bitstring.toText(segmentValue));

      const myBitstring = Bitstring.fromBytes([255, 254, 1]);

      const result = Interpreter.matchOperator(
        myBitstring,
        Type.bitstringPattern([
          Type.bitstringSegment(segmentValue, {type: "binary"}),
          Type.bitstringSegment(Type.variablePattern("rest"), {
            type: "binary",
          }),
        ]),
        context,
      );

      assertBoxedStrictEqual(result, myBitstring);

      assertBoxedStrictEqual(
        context.vars.__matched__.rest,
        Bitstring.fromBytes([1]),
      );
    });

    // s = -1
    // <<x::size(^s), rest::bits>> = <<1, 2>>
    it("segment with a negative size doesn't match", () => {
      const myBitstring = Bitstring.fromBytes([1, 2]);

      const result = Interpreter.matchOperator(
        myBitstring,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("x"), {
            type: "integer",
            size: Type.integer(-1),
          }),
          Type.bitstringSegment(Type.variablePattern("rest"), {
            type: "bitstring",
          }),
        ]),
        context,
      );

      assert.isFalse(result);
    });

    // x = "ab"
    // <<^x::binary-size(2), rest::binary>> = "abc"
    it("sized binary segment takes its size in bytes", () => {
      const myBitstring = Type.bitstring("abc");

      const result = Interpreter.matchOperator(
        myBitstring,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.bitstring("ab"), {
            type: "binary",
            size: Type.integer(2),
          }),
          Type.bitstringSegment(Type.variablePattern("rest"), {
            type: "binary",
          }),
        ]),
        context,
      );

      assertBoxedStrictEqual(result, myBitstring);

      assertBoxedStrictEqual(
        context.vars.__matched__.rest,
        Type.bitstring("c"),
      );

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          rest: context.vars.__matched__.rest,
        },
      });
    });

    describe("last segment matching", () => {
      // <<prefix::size(8), rest::binary>> = "hello"
      it("last binary segment without size consumes all remaining bits", () => {
        const myBitstring = Type.bitstring("hello");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("prefix"), {
              type: "integer",
              size: Type.integer(8),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring("ello"),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            prefix: Type.integer(104),
            rest: context.vars.__matched__.rest,
          },
        });
      });

      // <<prefix::size(8), rest::bitstring>> = "hello"
      it("last bitstring segment without size consumes all remaining bits", () => {
        const myBitstring = Type.bitstring("hello");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("prefix"), {
              type: "integer",
              size: Type.integer(8),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "bitstring",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring("ello"),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            prefix: Type.integer(104),
            rest: context.vars.__matched__.rest,
          },
        });
      });

      // <<prefix::size(12), rest::bitstring>> = <<1, 2, 3>>
      it("last bitstring segment without size consumes remaining bits even when not byte-aligned", () => {
        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
          Type.bitstringSegment(Type.integer(2), {type: "integer"}),
          Type.bitstringSegment(Type.integer(3), {type: "integer"}),
        ]);

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("prefix"), {
              type: "integer",
              size: Type.integer(12),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "bitstring",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring([
            Type.bitstringSegment(Type.integer(32), {type: "integer"}),
            Type.bitstringSegment(Type.integer(3), {
              type: "integer",
              size: Type.integer(4),
            }),
          ]),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            prefix: Type.integer(16),
            rest: context.vars.__matched__.rest,
          },
        });
      });

      // <<prefix::size(8), rest::binary>> = "h"
      it("last binary segment without size handles empty remaining bits", () => {
        const myBitstring = Type.bitstring("h");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("prefix"), {
              type: "integer",
              size: Type.integer(8),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring(""),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            prefix: Type.integer(104),
            rest: context.vars.__matched__.rest,
          },
        });
      });

      // <<prefix::size(8), rest::bitstring>> = "h"
      it("last bitstring segment without size handles empty remaining bits", () => {
        const myBitstring = Type.bitstring("h");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("prefix"), {
              type: "integer",
              size: Type.integer(8),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "bitstring",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring(""),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            prefix: Type.integer(104),
            rest: context.vars.__matched__.rest,
          },
        });
      });

      // <<rest::binary>> = "hello"
      it("single last binary segment without size consumes entire bitstring", () => {
        const myBitstring = Type.bitstring("hello");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring("hello"),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            rest: context.vars.__matched__.rest,
          },
        });
      });

      // <<rest::bitstring>> = "hello"
      it("single last bitstring segment without size consumes entire bitstring", () => {
        const myBitstring = Type.bitstring("hello");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "bitstring",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring("hello"),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            rest: context.vars.__matched__.rest,
          },
        });
      });

      // <<rest::bitstring>> = <<1::1, 0::1, 1::1>>
      it("single last bitstring segment without size consumes entire non-byte-aligned bitstring", () => {
        const myBitstring = Type.bitstring([1, 0, 1]);

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "bitstring",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(context.vars.__matched__.rest, myBitstring);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            rest: context.vars.__matched__.rest,
          },
        });
      });

      // <<rest::binary>> = ""
      it("single last binary segment without size consumes empty bitstring", () => {
        const myBitstring = Type.bitstring("");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring(""),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            rest: context.vars.__matched__.rest,
          },
        });
      });

      // <<rest::bitstring>> = ""
      it("single last bitstring segment without size consumes empty bitstring", () => {
        const myBitstring = Type.bitstring("");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "bitstring",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring(""),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            rest: context.vars.__matched__.rest,
          },
        });
      });

      describe("rest that isn't a whole number of units", () => {
        const matchRest = (right, opts) =>
          Interpreter.matchOperator(
            right,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.matchPlaceholder(), {
                type: "integer",
              }),
              Type.bitstringSegment(Type.variablePattern("rest"), opts),
            ]),
            context,
          );

        // <<1, 2, 1::1>>
        const offByte = Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
          Type.bitstringSegment(Type.integer(2), {type: "integer"}),
          Type.bitstringSegment(Type.integer(1), {
            type: "integer",
            size: Type.integer(1),
          }),
        ]);

        // <<_, rest::binary>> = <<1, 2, 1::1>>
        it("binary", () => {
          assert.isFalse(matchRest(offByte, {type: "binary"}));
        });

        // <<_, rest::binary-unit(16)>> = <<1, 2>>
        it("binary with a unit of 16", () => {
          const result = matchRest(Bitstring.fromBytes([1, 2]), {
            type: "binary",
            unit: 16n,
          });

          assert.isFalse(result);
        });

        // <<_, rest::binary-unit(16)>> = <<1, 2, 3>>
        it("binary with a unit of 16, whole number of units", () => {
          const right = Bitstring.fromBytes([1, 2, 3]);
          const result = matchRest(right, {type: "binary", unit: 16n});

          assertBoxedStrictEqual(result, right);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Bitstring.fromBytes([2, 3]),
          );
        });

        // <<_, rest::bitstring>> = <<1, 2, 1::1>>
        it("bitstring", () => {
          const result = matchRest(offByte, {type: "bitstring"});

          assertBoxedStrictEqual(result, offByte);
          assert.equal(
            Bitstring.calculateBitCount(context.vars.__matched__.rest),
            9,
          );
        });
      });

      // This won't compile
      // <<first::binary, second::size(8)>> = "hello"
      // it("non-last binary segment without size fails normally")

      // This won't compile
      // <<first::bitstring, second::size(8)>> = "hello"
      // it("non-last bitstring segment without size fails normally")

      // <<prefix::size(8), rest::binary-size(4)>> = "hello"
      it("last binary segment with explicit size uses normal size calculation", () => {
        const myBitstring = Type.bitstring("hello");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("prefix"), {
              type: "integer",
              size: Type.integer(8),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
              size: Type.integer(4),
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring("ello"),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            prefix: Type.integer(104),
            rest: context.vars.__matched__.rest,
          },
        });
      });

      // <<prefix::size(8), rest::bitstring-size(4 * 8)>> = "hello"
      it("last bitstring segment with explicit size uses normal size calculation", () => {
        const myBitstring = Type.bitstring("hello");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("prefix"), {
              type: "integer",
              size: Type.integer(8),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "bitstring",
              size: Type.integer(4 * 8),
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring("ello"),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            prefix: Type.integer(104),
            rest: context.vars.__matched__.rest,
          },
        });
      });

      // <<prefix::size(8), rest::binary-size(40)>> = "hello"
      it("last binary segment with size larger than remaining bits fails", () => {
        const myBitstring = Type.bitstring("hello");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("prefix"), {
              type: "integer",
              size: Type.integer(8),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
              size: Type.integer(40),
            }),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      // <<prefix::size(8), rest::bitstring-size(40)>> = "hello"
      it("last bitstring segment with size larger than remaining bits fails", () => {
        const myBitstring = Type.bitstring("hello");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("prefix"), {
              type: "integer",
              size: Type.integer(8),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "bitstring",
              size: Type.integer(40),
            }),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      // <<prefix::size(8), rest::integer>> = "hello"
      it("last integer segment without size uses normal size calculation and fails due to leftover bits", () => {
        const myBitstring = Type.bitstring("hello");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("prefix"), {
              type: "integer",
              size: Type.integer(8),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "integer",
            }),
          ]),
          context,
        );

        assert.isFalse(result);
      });
    });

    // Matches <<value::modifiers, rest::binary>> with the given bytes and returns the bound variables,
    // or false when they don't match.
    const matchCodePoint = (bytes, value, modifiers) => {
      const context = contextFixture();

      const result = Interpreter.matchOperator(
        Bitstring.fromBytes(bytes),
        Type.bitstringPattern([
          Type.bitstringSegment(value, modifiers),
          Type.bitstringSegment(Type.variablePattern("rest"), {
            type: "binary",
          }),
        ]),
        context,
      );

      if (result === false) {
        return false;
      }

      Interpreter.updateVarsToMatchedValues(context);

      return context.vars;
    };

    const assertNoCodePointMatch = (bytes, value, modifiers) => {
      assert.isFalse(matchCodePoint(bytes, value, modifiers));
    };

    // IMPORTANT!
    // Each test here has a related Elixir consistency test in
    // test/elixir/hologram/ex_js_consistency/interpreter/match_operator_test.exs ("bitstring type, utf8 type modifier" section).
    describe("utf8 type modifier", () => {
      const matchUtf8 = (value) =>
        Interpreter.matchOperator(
          value,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          contextFixture(),
        );

      // <<x::utf8, rest::binary>> = "abc"
      it("one-byte code point", () => {
        const context = contextFixture();

        Interpreter.matchOperator(
          Type.bitstring("abc"),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        Interpreter.updateVarsToMatchedValues(context);

        assert.deepStrictEqual(context.vars.x, Type.integer(97));
        assertBoxedStrictEqual(context.vars.rest, Type.bitstring("bc"));
      });

      // <<x::utf8, rest::binary>> = "élo"
      it("two-byte code point", () => {
        const context = contextFixture();

        Interpreter.matchOperator(
          Type.bitstring("élo"),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        Interpreter.updateVarsToMatchedValues(context);

        assert.deepStrictEqual(context.vars.x, Type.integer(233));
        assertBoxedStrictEqual(context.vars.rest, Type.bitstring("lo"));
      });

      // <<x::utf8, rest::binary>> = "日本"
      it("three-byte code point", () => {
        const context = contextFixture();

        Interpreter.matchOperator(
          Type.bitstring("日本"),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        Interpreter.updateVarsToMatchedValues(context);

        assert.deepStrictEqual(context.vars.x, Type.integer(26085));
        assertBoxedStrictEqual(context.vars.rest, Type.bitstring("本"));
      });

      // <<x::utf8, rest::binary>> = "😀a"
      it("four-byte code point", () => {
        const context = contextFixture();

        Interpreter.matchOperator(
          Type.bitstring("😀a"),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        Interpreter.updateVarsToMatchedValues(context);

        assert.deepStrictEqual(context.vars.x, Type.integer(128512));
        assertBoxedStrictEqual(context.vars.rest, Type.bitstring("a"));
      });

      // <<x::utf8, y::utf8, rest::binary>> = "héllo"
      it("multiple utf8 segments", () => {
        const context = contextFixture();

        Interpreter.matchOperator(
          Type.bitstring("héllo"),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
            Type.bitstringSegment(Type.variablePattern("y"), {type: "utf8"}),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        Interpreter.updateVarsToMatchedValues(context);

        assert.deepStrictEqual(context.vars.x, Type.integer(104));
        assert.deepStrictEqual(context.vars.y, Type.integer(233));
        assertBoxedStrictEqual(context.vars.rest, Type.bitstring("llo"));
      });

      // <<?a::utf8, rest::binary>> = "abc"
      it("literal code point that matches", () => {
        const context = contextFixture();

        Interpreter.matchOperator(
          Type.bitstring("abc"),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(97), {type: "utf8"}),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        Interpreter.updateVarsToMatchedValues(context);

        assertBoxedStrictEqual(context.vars.rest, Type.bitstring("bc"));
      });

      // <<x::utf8, _rest::bitstring>> = <<1::1, "a">>
      it("a sequence needs no byte alignment", () => {
        const context = contextFixture();

        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {
            type: "integer",
            size: Type.integer(1),
          }),
          Type.bitstringSegment(Type.bitstring("a"), {type: "binary"}),
        ]);

        Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(1), {
              type: "integer",
              size: Type.integer(1),
            }),
            Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
            Type.bitstringSegment(Type.matchPlaceholder(), {
              type: "bitstring",
            }),
          ]),
          context,
        );

        Interpreter.updateVarsToMatchedValues(context);

        assert.deepStrictEqual(context.vars.x, Type.integer(97));
      });

      // <<?a::utf8, x::utf8>> = <<"a", 0xEF, 0xBB, 0xBF>>
      it("byte order mark after a byte", () => {
        const context = contextFixture();

        Interpreter.matchOperator(
          Bitstring.fromBytes([0x61, 0xef, 0xbb, 0xbf]),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(97), {type: "utf8"}),
            Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
          ]),
          context,
        );

        Interpreter.updateVarsToMatchedValues(context);

        assert.deepStrictEqual(context.vars.x, Type.integer(65279));
      });

      // <<?z::utf8, rest::binary>> = "abc"
      it("literal code point that doesn't match", () => {
        const myBitstring = Type.bitstring("abc");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(122), {type: "utf8"}),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          contextFixture(),
        );

        assert.isFalse(result);
      });

      // <<x::utf8, rest::binary>> = <<0xFF, 0xFE>>
      it("invalid utf8 bytes", () => {
        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.integer(0xff), {type: "integer"}),
          Type.bitstringSegment(Type.integer(0xfe), {type: "integer"}),
        ]);

        assert.isFalse(matchUtf8(myBitstring));
      });

      // <<x::utf8, rest::binary>> = ""
      it("empty bitstring", () => {
        const myBitstring = Type.bitstring("");

        assert.isFalse(matchUtf8(myBitstring));
      });

      // <<x::utf8, rest::binary>> = <<0xC3>>
      it("truncated sequence", () => {
        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.integer(0xc3), {type: "integer"}),
        ]);

        assert.isFalse(matchUtf8(myBitstring));
      });

      // <<x::utf8, rest::binary>> = <<0xED, 0xA0, 0x80>>
      it("surrogate is invalid", () => {
        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.integer(0xed), {type: "integer"}),
          Type.bitstringSegment(Type.integer(0xa0), {type: "integer"}),
          Type.bitstringSegment(Type.integer(0x80), {type: "integer"}),
        ]);

        assert.isFalse(matchUtf8(myBitstring));
      });

      // <<x::utf8, rest::binary>> = <<0xC0, 0xAF>>
      it("overlong encoding is invalid", () => {
        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.integer(0xc0), {type: "integer"}),
          Type.bitstringSegment(Type.integer(0xaf), {type: "integer"}),
        ]);

        assert.isFalse(matchUtf8(myBitstring));
      });

      // <<x::utf8>> = "ab"
      it("leftover bits after the sequence", () => {
        const myBitstring = Type.bitstring("ab");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("x"), {
              type: "utf8",
            }),
          ]),
          contextFixture(),
        );

        assert.isFalse(result);
      });
    });

    describe("utf16 type modifier", () => {
      // <<x::utf16, rest::binary>> = <<0, 97, 1>>
      it("variable", () => {
        const vars = matchCodePoint(
          [0x00, 0x61, 0x01],
          Type.variablePattern("x"),
          {type: "utf16"},
        );

        assert.deepStrictEqual(vars.x, Type.integer(97));
        assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
      });

      // <<?a::utf16, rest::binary>> = <<0, 97, 1>>
      it("literal code point that matches", () => {
        const vars = matchCodePoint([0x00, 0x61, 0x01], Type.integer(97), {
          type: "utf16",
        });

        assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
      });

      // <<?z::utf16, rest::binary>> = <<0, 97, 1>>
      it("literal code point that doesn't match", () => {
        assertNoCodePointMatch([0x00, 0x61, 0x01], Type.integer(122), {
          type: "utf16",
        });
      });

      // <<x::utf16-little, rest::binary>> = <<97, 0, 1>>
      it("little-endian", () => {
        const vars = matchCodePoint(
          [0x61, 0x00, 0x01],
          Type.variablePattern("x"),
          {type: "utf16", endianness: "little"},
        );

        assert.deepStrictEqual(vars.x, Type.integer(97));
        assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
      });

      // <<x::utf16, rest::binary>> = <<0xD8, 0x3D, 0xDE, 0x00, 1>>
      it("surrogate pair", () => {
        const vars = matchCodePoint(
          [0xd8, 0x3d, 0xde, 0x00, 0x01],
          Type.variablePattern("x"),
          {type: "utf16"},
        );

        assert.deepStrictEqual(vars.x, Type.integer(0x1f600));
        assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
      });

      // <<x::utf16, rest::binary>> = <<0xD8, 0x3D, 0, 97>>
      it("lone surrogate", () => {
        assertNoCodePointMatch(
          [0xd8, 0x3d, 0x00, 0x61],
          Type.variablePattern("x"),
          {type: "utf16"},
        );
      });

      // <<x::utf16, rest::binary>> = <<0>>
      it("too few bits", () => {
        assertNoCodePointMatch([0x00], Type.variablePattern("x"), {
          type: "utf16",
        });
      });

      // <<1::1, x::utf16, _::bitstring>> = <<1::1, 0, 97>>
      it("a code point needs no byte alignment", () => {
        const context = contextFixture();

        Interpreter.matchOperator(
          Type.bitstring([
            Type.bitstringSegment(Type.integer(1), {
              type: "integer",
              size: Type.integer(1),
            }),
            Type.bitstringSegment(Type.integer(0), {type: "integer"}),
            Type.bitstringSegment(Type.integer(97), {type: "integer"}),
          ]),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(1), {
              type: "integer",
              size: Type.integer(1),
            }),
            Type.bitstringSegment(Type.variablePattern("x"), {type: "utf16"}),
            Type.bitstringSegment(Type.matchPlaceholder(), {
              type: "bitstring",
            }),
          ]),
          context,
        );

        Interpreter.updateVarsToMatchedValues(context);

        assert.deepStrictEqual(context.vars.x, Type.integer(97));
      });

      // <<_::utf16, rest::binary>> = <<0, 97, 1>>
      it("placeholder", () => {
        const vars = matchCodePoint(
          [0x00, 0x61, 0x01],
          Type.matchPlaceholder(),
          {type: "utf16"},
        );

        assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
      });
    });

    describe("utf32 type modifier", () => {
      // <<x::utf32, rest::binary>> = <<0, 0, 0, 97, 1>>
      it("variable", () => {
        const vars = matchCodePoint(
          [0x00, 0x00, 0x00, 0x61, 0x01],
          Type.variablePattern("x"),
          {type: "utf32"},
        );

        assert.deepStrictEqual(vars.x, Type.integer(97));
        assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
      });

      // <<?a::utf32, rest::binary>> = <<0, 0, 0, 97, 1>>
      it("literal code point that matches", () => {
        const vars = matchCodePoint(
          [0x00, 0x00, 0x00, 0x61, 0x01],
          Type.integer(97),
          {type: "utf32"},
        );

        assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
      });

      // <<?z::utf32, rest::binary>> = <<0, 0, 0, 97, 1>>
      it("literal code point that doesn't match", () => {
        assertNoCodePointMatch(
          [0x00, 0x00, 0x00, 0x61, 0x01],
          Type.integer(122),
          {type: "utf32"},
        );
      });

      // <<x::utf32-little, rest::binary>> = <<97, 0, 0, 0, 1>>
      it("little-endian", () => {
        const vars = matchCodePoint(
          [0x61, 0x00, 0x00, 0x00, 0x01],
          Type.variablePattern("x"),
          {type: "utf32", endianness: "little"},
        );

        assert.deepStrictEqual(vars.x, Type.integer(97));
        assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
      });

      // <<x::utf32, rest::binary>> = <<0, 0x11, 0, 0>>
      it("code point past 0x10FFFF", () => {
        assertNoCodePointMatch(
          [0x00, 0x11, 0x00, 0x00],
          Type.variablePattern("x"),
          {type: "utf32"},
        );
      });

      // <<x::utf32, rest::binary>> = <<0, 0, 97>>
      it("too few bits", () => {
        assertNoCodePointMatch([0x00, 0x00, 0x61], Type.variablePattern("x"), {
          type: "utf32",
        });
      });
    });
  });

  describe("bitstring pattern, computed segment size", () => {
    const matchComputedSize = (bytes, valueName, modifiers, context) =>
      Interpreter.matchOperator(
        Bitstring.fromBytes(bytes),
        Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("n"), {type: "integer"}),
          Type.bitstringSegment(Type.variablePattern(valueName), modifiers),
          Type.bitstringSegment(Type.matchPlaceholder(), {
            type: "bitstring",
          }),
        ]),
        context,
      );

    const readN = (context) => context.vars.n;

    // <<n, x::binary-size(n), _::bitstring>> = <<2, 3, 4, 5>>
    it("variable of the same pattern, binary segment", () => {
      const modifiers = {type: "binary", size: readN};
      matchComputedSize([2, 3, 4, 5], "x", modifiers, context);

      assertBoxedStrictEqual(
        context.vars.__matched__.x,
        Bitstring.fromBytes([3, 4]),
      );
    });

    // <<n, x::size(n)-unit(8), _::bitstring>> = <<2, 1, 2, 5>>
    it("variable of the same pattern, integer segment with a unit", () => {
      const modifiers = {type: "integer", size: readN, unit: 8n};
      matchComputedSize([2, 1, 2, 5], "x", modifiers, context);

      assert.deepStrictEqual(context.vars.__matched__.x, Type.integer(258));
    });

    // <<n, x::float-size(n), _::bitstring>> = <<32, 1.0::float-32>>
    it("variable of the same pattern, float segment", () => {
      const modifiers = {type: "float", size: readN};
      matchComputedSize([32, 0x3f, 0x80, 0, 0], "x", modifiers, context);

      assert.deepStrictEqual(context.vars.__matched__.x, Type.float(1.0));
    });

    // <<n, x::binary-size(n + 1), _::bitstring>> = <<1, 3, 4, 5>>
    it("expression", () => {
      const size = (context) => Erlang["+/2"](context.vars.n, Type.integer(1));

      matchComputedSize([1, 3, 4, 5], "x", {type: "binary", size}, context);

      assertBoxedStrictEqual(
        context.vars.__matched__.x,
        Bitstring.fromBytes([3, 4]),
      );
    });

    it("fails the match when the size can't be used", () => {
      const sizes = {
        raises: (context) => Erlang["div/2"](context.vars.n, Type.integer(0)),
        negative: (_context) => Type.integer(-1),
        "not an integer": (_context) => Type.float(1.0),
        "past the end": (_context) => Type.integer(4),
      };

      for (const [name, size] of Object.entries(sizes)) {
        assert.isFalse(
          matchComputedSize(
            [1, 3, 4, 5],
            "x",
            {type: "binary", size},
            contextFixture(),
          ),
          name,
        );
      }
    });

    // Client-only: it checks the pattern object of the interpreter, which Elixir code can't read.
    it("doesn't change the pattern", () => {
      // <<n, x::binary-size(n)>>
      const pattern = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("n"), {type: "integer"}),
        Type.bitstringSegment(Type.variablePattern("x"), {
          type: "binary",
          size: readN,
        }),
      ]);

      for (const bytes of [
        [1, 3],
        [2, 3, 4],
      ]) {
        const right = Bitstring.fromBytes(bytes);

        assertBoxedStrictEqual(
          Interpreter.matchOperator(right, pattern, contextFixture()),
          right,
        );
      }

      assert.equal(pattern.segments[1].size, readN);
    });
  });

  describe("bitstring segment decoding, signed modifier", () => {
    // <<value::signed>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
    // The test would be the same as "integer type modifier", because the compiler always specifies the segment's type.
    // it("no type modifier")

    // <<value::binary-signed>> won't compile
    // it("binary type modifier")

    // <<value::bitstring-signed>> won't compile
    // it("bitstring type modifier")

    // <<value::float-size(64)-signed>> = <<123.45::size(64)>>
    it("float type modifier, 64-bit size modifier", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(64),
          signedness: "signed",
        }),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.float(123.45), {
          type: "float",
          size: Type.integer(64),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {value: Type.float(123.45)},
      });
    });

    // <<value::float-size(32)-signed>> = <<123.45::size(32)>>
    it("float type modifier, 32-bit size modifier", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(32),
          signedness: "signed",
        }),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.float(123.45), {
          type: "float",
          size: Type.integer(32),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {value: Type.float(123.44999694824219)},
      });
    });

    // <<value::float-size(16)-signed>> = <<123.45::size(16)>>
    it("float type modifier, 16-bit size modifier", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(16),
          signedness: "signed",
        }),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.float(123.45), {
          type: "float",
          size: Type.integer(16),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {value: Type.float(123.4375)},
      });
    });

    // <<_value::float-size(size)-signed>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
    it("float type modifier, unsupported size modifier", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(8),
          signedness: "signed",
        }),
      ]);

      // 170 == 0b10101010
      const right = Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // <<value::integer-signed>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
    it("integer type modifier", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "integer",
          signedness: "signed",
        }),
      ]);

      // 170 == 0b10101010
      const right = Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {value: Type.integer(-86)},
      });
    });

    // <value::utf8-signed>> won't compile
    // it("utf8 type modifier")

    // <value::utf16-signed>> won't compile
    // it("utf16 type modifier")

    // <value::utf32-signed>> won't compile
    // it("utf32 type modifier")
  });

  describe("bitstring segment decoding, unsigned modifier", () => {
    // <<value::unsigned>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
    // The test would be the same as "integer type modifier", because the compiler always specifies the segment's type.
    // it("no type modifier")

    // <<value::binary-unsigned>> won't compile
    // it("binary type modifier")

    // <<value::bitstring-unsigned>> won't compile
    // it("bitstring type modifier")

    // <<value::float-size(64)-unsigned>> = <<123.45::size(64)>>
    it("float type modifier, 64-bit size modifier", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(64),
          signedness: "unsigned",
        }),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.float(123.45), {
          type: "float",
          size: Type.integer(64),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {value: Type.float(123.45)},
      });
    });

    // <<value::float-size(32)-unsigned>> = <<123.45::size(32)>>
    it("float type modifier, 32-bit size modifier", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(32),
          signedness: "unsigned",
        }),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.float(123.45), {
          type: "float",
          size: Type.integer(32),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {value: Type.float(123.44999694824219)},
      });
    });

    // <<value::float-size(16)-unsigned>> = <<123.45::size(16)>>
    it("float type modifier, 16-bit size modifier", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(16),
          signedness: "unsigned",
        }),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.float(123.45), {
          type: "float",
          size: Type.integer(16),
        }),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {value: Type.float(123.4375)},
      });
    });

    // <<_value::float-size(size)-unsigned>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
    it("float type modifier, unsupported size modifier", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "float",
          size: Type.integer(8),
          signedness: "unsigned",
        }),
      ]);

      // 170 == 0b10101010
      const right = Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // <<value::integer-unsigned>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
    it("integer type modifier", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("value"), {
          type: "integer",
          signedness: "unsigned",
        }),
      ]);

      // 170 == 0b10101010
      const right = Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0]);

      const result = Interpreter.matchOperator(right, left, context);

      assertBoxedStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {value: Type.integer(170)},
      });
    });

    // <value::utf8-unsigned>> won't compile
    // it("utf8 type modifier")

    // <value::utf16-unsigned>> won't compile
    // it("utf16 type modifier")

    // <value::utf32-unsigned>> won't compile
    // it("utf32 type modifier")
  });

  describe("case", () => {
    // case <<1, 2>> do
    //   <<y, y>> -> {:matched, y}
    //   _fallback -> :no_match
    // end
    it("bitstring pattern with a repeated variable that gets different values", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("y"), {type: "integer"}),
        Type.bitstringSegment(Type.variablePattern("y"), {type: "integer"}),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        Type.bitstringSegment(Type.integer(2), {type: "integer"}),
      ]);

      assert.isFalse(Interpreter.isMatched(left, right, context));
    });

    // case <<1, 1>> do
    //   <<y, y>> -> {:matched, y}
    //   _fallback -> :no_match
    // end
    it("bitstring pattern with a repeated variable that gets the same value", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("y"), {type: "integer"}),
        Type.bitstringSegment(Type.variablePattern("y"), {type: "integer"}),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        Type.bitstringSegment(Type.integer(1), {type: "integer"}),
      ]);

      assert.isTrue(Interpreter.isMatched(left, right, context));
      assert.deepStrictEqual(context.vars.__matched__, {y: Type.integer(1)});
    });

    // case <<1.0::float-size(32), 2.0::float-size(32)>> do
    //   <<y::float-size(32), y::float-size(32)>> -> {:matched, y}
    //   _fallback -> :no_match
    // end
    it("bitstring pattern with a repeated float variable that gets different values", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("y"), {
          type: "float",
          size: Type.integer(32),
        }),
        Type.bitstringSegment(Type.variablePattern("y"), {
          type: "float",
          size: Type.integer(32),
        }),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.float(1.0), {
          type: "float",
          size: Type.integer(32),
        }),
        Type.bitstringSegment(Type.float(2.0), {
          type: "float",
          size: Type.integer(32),
        }),
      ]);

      assert.isFalse(Interpreter.isMatched(left, right, context));
    });
  });

  // TODO: finish overhaul, remember about Elixir consistency tests
  // describe("cons pattern", () => {
  //   describe("[h | t]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(
  //         Type.variablePattern("h"),
  //         Type.variablePattern("t"),
  //       );
  //     });
  //     it("[h | t] = 1", () => {
  //       const right = Type.integer(1);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | t] = []", () => {
  //       const right = Type.list();
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | t] = [1]", () => {
  //       const right = Type.list([Type.integer(1)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         h: Type.integer(1),
  //         t: Type.list(),
  //       });
  //     });
  //     it("[h | t] = [1, 2]", () => {
  //       const right = Type.list([Type.integer(1), Type.integer(2)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         h: Type.integer(1),
  //         t: Type.list([Type.integer(2)]),
  //       });
  //     });
  //     it("[h | t] = [1 | 2]", () => {
  //       const right = Type.improperList([Type.integer(1), Type.integer(2)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         h: Type.integer(1),
  //         t: Type.integer(2),
  //       });
  //     });
  //     it("[h | t] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         h: Type.integer(1),
  //         t: Type.list([Type.integer(2), Type.integer(3)]),
  //       });
  //     });
  //     it("[h | t] = [1, 2 | 3]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         h: Type.integer(1),
  //         t: Type.improperList([Type.integer(2), Type.integer(3)]),
  //       });
  //     });
  //   });
  //   describe("[1 | t]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(Type.integer(1), Type.variablePattern("t"));
  //     });
  //     it("[1 | t] = 1", () => {
  //       const right = Type.integer(1);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[1 | t] = []", () => {
  //       const right = Type.list();
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[1 | t] = [1]", () => {
  //       const right = Type.list([Type.integer(1)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         t: Type.list(),
  //       });
  //     });
  //     it("[1 | t] = [5]", () => {
  //       const right = Type.list([Type.integer(5)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[1 | t] = [1, 2]", () => {
  //       const right = Type.list([Type.integer(1), Type.integer(2)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         t: Type.list([Type.integer(2)]),
  //       });
  //     });
  //     it("[1 | t] = [5, 2]", () => {
  //       const right = Type.list([Type.integer(5), Type.integer(2)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[1 | t] = [1 | 2]", () => {
  //       const right = Type.improperList([Type.integer(1), Type.integer(2)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         t: Type.integer(2),
  //       });
  //     });
  //     it("[1 | t] = [5 | 2]", () => {
  //       const right = Type.improperList([Type.integer(5), Type.integer(2)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[1 | t] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         t: Type.list([Type.integer(2), Type.integer(3)]),
  //       });
  //     });
  //     it("[1 | t] = [5, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(5),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[1 | t] = [1, 2 | 3]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         t: Type.improperList([Type.integer(2), Type.integer(3)]),
  //       });
  //     });
  //     it("[1 | t] = [5, 2 | 3]", () => {
  //       const right = Type.improperList([
  //         Type.integer(5),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //   });
  //   describe("[h | 3]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(Type.variablePattern("h"), Type.integer(3));
  //     });
  //     it("[h | 3] = 3", () => {
  //       const right = Type.integer(3);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | 3] = []", () => {
  //       const right = Type.list();
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | 3] = [3]", () => {
  //       const right = Type.list([Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | 3] = [2, 3]", () => {
  //       const right = Type.list([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | 3] = [2 | 3]", () => {
  //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         h: Type.integer(2),
  //       });
  //     });
  //     it("[h | 3] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | 3] = [1, 2 | 3]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //   });
  //   describe("[h | []]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(Type.variablePattern("h"), Type.list());
  //     });
  //     it("[h | []] = 3", () => {
  //       const right = Type.integer(3);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | []] = []", () => {
  //       const right = Type.list();
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | []] = [3]", () => {
  //       const right = Type.list([Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         h: Type.integer(3),
  //       });
  //     });
  //     it("[h | []] = [2, 3]", () => {
  //       const right = Type.list([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | []] = [2 | 3]", () => {
  //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | []] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | []] = [1, 2 | 3]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //   });
  //   describe("[h | [3]]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(
  //         Type.variablePattern("h"),
  //         Type.list([Type.integer(3)]),
  //       );
  //     });
  //     it("[h | [3]] = 3", () => {
  //       const right = Type.integer(3);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [3]] = []", () => {
  //       const right = Type.list();
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [3]] = [3]", () => {
  //       const right = Type.list([Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [3]] = [2, 3]", () => {
  //       const right = Type.list([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         h: Type.integer(2),
  //       });
  //     });
  //     it("[h | [3]] = [2 | 3]", () => {
  //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [3]] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [3]] = [1, 2 | 3]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //   });
  //   describe("[h | [2, 3]]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(
  //         Type.variablePattern("h"),
  //         Type.list([Type.integer(2), Type.integer(3)]),
  //       );
  //     });
  //     it("[h | [2, 3]] = 3", () => {
  //       const right = Type.integer(3);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [2, 3]] = []", () => {
  //       const right = Type.list();
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [2, 3]] = [3]", () => {
  //       const right = Type.list([Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [2, 3]] = [2, 3]", () => {
  //       const right = Type.list([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [2, 3]] = [2 | 3]", () => {
  //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [2, 3]] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         h: Type.integer(1),
  //       });
  //     });
  //     it("[h | [2, 3]] = [1, 2 | 3]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //   });
  //   describe("[h | [2 | 3]]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(
  //         Type.variablePattern("h"),
  //         Type.consPattern(Type.integer(2), Type.integer(3)),
  //       );
  //     });
  //     it("[h | [2 | 3]] = 3", () => {
  //       const right = Type.integer(3);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [2 | 3]] = []", () => {
  //       const right = Type.list();
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [2 | 3]] = [3]", () => {
  //       const right = Type.list([Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [2 | 3]] = [2, 3]", () => {
  //       const right = Type.list([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [2 | 3]] = [2 | 3]", () => {
  //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [2 | 3]] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [2 | 3]] = [1, 2 | 3]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {
  //         a: Type.integer(9),
  //         h: Type.integer(1),
  //       });
  //     });
  //   });
  //   describe("[h | [1, 2, 3]]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(
  //         Type.variablePattern("h"),
  //         Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
  //       );
  //     });
  //     it("[h | [1, 2, 3]] = 3", () => {
  //       const right = Type.integer(3);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2, 3]] = []", () => {
  //       const right = Type.list();
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2, 3]] = [3]", () => {
  //       const right = Type.list([Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2, 3]] = [2, 3]", () => {
  //       const right = Type.list([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2, 3]] = [2 | 3]", () => {
  //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2, 3]] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2, 3]] = [1, 2 | 3]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //   });
  //   describe("[h | [1, 2 | 3]]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(
  //         Type.variablePattern("h"),
  //         Type.consPattern(
  //           Type.integer(1),
  //           Type.consPattern(Type.integer(2), Type.integer(3)),
  //         ),
  //       );
  //     });
  //     it("[h | [1, 2 | 3]] = 3", () => {
  //       const right = Type.integer(3);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2 | 3]] = []", () => {
  //       const right = Type.list();
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2 | 3]] = [3]", () => {
  //       const right = Type.list([Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2 | 3]] = [2, 3]", () => {
  //       const right = Type.list([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2 | 3]] = [2 | 3]", () => {
  //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2 | 3]] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[h | [1, 2 | 3]] = [1, 2 | 3]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //   });
  //   describe("[1 | [2 | [3 | []]]]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(
  //         Type.integer(1),
  //         Type.consPattern(
  //           Type.integer(2),
  //           Type.consPattern(Type.integer(3), Type.list()),
  //         ),
  //       );
  //     });
  //     it("[1 | [2 | [3 | []]]] = [1, 2, 3, 4]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //         Type.integer(4),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[1 | [2 | [3 | []]]] = [1, 2, 3 | 4]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //         Type.integer(4),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[1 | [2 | [3 | []]]] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {a: Type.integer(9)});
  //     });
  //   });
  //   describe("[1 | [2 | [3 | 4]]]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(
  //         Type.integer(1),
  //         Type.consPattern(
  //           Type.integer(2),
  //           Type.consPattern(Type.integer(3), Type.integer(4)),
  //         ),
  //       );
  //     });
  //     it("[1 | [2 | [3 | 4]]] = [1, 2, 3, 4]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //         Type.integer(4),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[1 | [2 | [3 | 4]]] = [1, 2, 3 | 4]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //         Type.integer(4),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {a: Type.integer(9)});
  //     });
  //     it("[1 | [2 | [3 | 4]]] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //   });
  //   describe("[1 | [2 | [3 | [4]]]]", () => {
  //     let left;
  //     beforeEach(() => {
  //       left = Type.consPattern(
  //         Type.integer(1),
  //         Type.consPattern(
  //           Type.integer(2),
  //           Type.consPattern(Type.integer(3), Type.list([Type.integer(4)])),
  //         ),
  //       );
  //     });
  //     it("[1 | [2 | [3 | [4]]]] = [1, 2, 3, 4]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //         Type.integer(4),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.deepStrictEqual(result, right);
  //       assert.deepStrictEqual(vars, {a: Type.integer(9)});
  //     });
  //     it("[1 | [2 | [3 | [4]]]] = [1, 2, 3 | 4]", () => {
  //       const right = Type.improperList([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //         Type.integer(4),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //     it("[1 | [2 | [3 | [4]]]] = [1, 2, 3]", () => {
  //       const right = Type.list([
  //         Type.integer(1),
  //         Type.integer(2),
  //         Type.integer(3),
  //       ]);
  //       const result = Interpreter.matchOperator(right, left, vars);
  //       assert.isFalse(result);
  //     });
  //   });
  // });

  describe("float and integer literals", () => {
    // 1 = 1.0
    it("left integer != right float with the same value", () => {
      const myFloat = Type.float(1.0);

      const result = Interpreter.matchOperator(
        myFloat,
        Type.integer(1),
        context,
      );

      assert.isFalse(result);
    });

    // 1.0 = 1
    it("left float != right integer with the same value", () => {
      const myInteger = Type.integer(1);

      const result = Interpreter.matchOperator(
        myInteger,
        Type.float(1.0),
        context,
      );

      assert.isFalse(result);
    });
  });

  describe("float zero", () => {
    // -0.0 = -0.0
    it("left negative zero float == right negative zero float", () => {
      const result = Interpreter.matchOperator(
        Type.float(-0.0),
        Type.float(-0.0),
        context,
      );

      assertBoxedStrictEqual(result, Type.float(-0.0));
      assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
    });

    // -0.0 = 0.0
    it("left negative zero float != right positive zero float", () => {
      const myFloat = Type.float(0.0);

      const result = Interpreter.matchOperator(
        myFloat,
        Type.float(-0.0),
        context,
      );

      assert.isFalse(result);
    });

    // +0.0 = -0.0
    it("left positive zero float != right negative zero float", () => {
      const myFloat = Type.float(-0.0);

      const result = Interpreter.matchOperator(
        myFloat,
        Type.float(0.0),
        context,
      );

      assert.isFalse(result);
    });
  });

  // TODO: finish overhaul, remember about Elixir consistency tests
  // describe("float type", () => {
  //   it("left float == right float", () => {
  //     // 2.0 = 2.0
  //     const result = Interpreter.matchOperator(
  //       Type.float(2.0),
  //       Type.float(2.0),
  //       vars,
  //     );
  //     assert.deepStrictEqual(result, Type.float(2.0));
  //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
  //   });
  //   it("left float != right float", () => {
  //     const myFloat = Type.float(3.0);
  //     // 2.0 = 3.0
  //     const result = Interpreter.matchOperator(myFloat, Type.float(2.0), vars);
  //     assert.isFalse(result);
  //   });
  //   it("left float != right non-float", () => {
  //     const myAtom = Type.atom("abc");
  //     // 2.0 = :abc
  //     const result = Interpreter.matchOperator(myAtom, Type.float(2.0), vars);
  //     assert.isFalse(result);
  //   });
  // });

  // TODO: finish overhaul, remember about Elixir consistency tests
  // describe("integer type", () => {
  //   it("left integer == right integer", () => {
  //     // 2 = 2
  //     const result = Interpreter.matchOperator(
  //       Type.integer(2),
  //       Type.integer(2),
  //       vars,
  //     );
  //     assert.deepStrictEqual(result, Type.integer(2));
  //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
  //   });
  //   it("left integer != right integer", () => {
  //     const myInteger = Type.integer(3);
  //     // 2 = 3
  //     const result = Interpreter.matchOperator(myInteger, Type.integer(2), vars);
  //     assert.isFalse(result);
  //   });
  //   it("left integer != right non-integer", () => {
  //     const myAtom = Type.atom("abc");
  //     // 2 = :abc
  //     const result = Interpreter.matchOperator(myAtom, Type.integer(2), vars);
  //     assert.isFalse(result);
  //   });
  // });

  // TODO: finish overhaul, remember about Elixir consistency tests
  // describe("list type", () => {
  //   let list1;
  //   beforeEach(() => {
  //     list1 = Type.list([Type.integer(1), Type.integer(2)]);
  //   });
  //   it("[1, 2] = [1, 2]", () => {
  //     const result = Interpreter.matchOperator(list1, list1, vars);
  //     assert.deepStrictEqual(result, list1);
  //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
  //   });
  //   it("[1, 2] = [1, 3]", () => {
  //     const list2 = Type.list([Type.integer(1), Type.integer(3)]);
  //     const result = Interpreter.matchOperator(list2, list1, vars);
  //     assert.isFalse(result);
  //   });
  //   it("[1, 2] = [1 | 2]", () => {
  //     const list2 = Type.improperList([Type.integer(1), Type.integer(2)]);
  //     const result = Interpreter.matchOperator(list2, list1, vars);
  //     assert.isFalse(result);
  //   });
  //   it("[1, 2] = :abc", () => {
  //     const myAtom = Type.atom("abc");
  //     const result = Interpreter.matchOperator(myAtom, list1, vars);
  //     assert.isFalse(result);
  //   });
  //   it("[] = [1, 2]", () => {
  //     const result = Interpreter.matchOperator(list1, Type.list(), vars);
  //     assert.isFalse(result);
  //   });
  //   it("[1, 2] = []", () => {
  //     const emptyList = Type.list();
  //     const result = Interpreter.matchOperator(emptyList, list1, vars);
  //     assert.isFalse(result);
  //   });
  //   it("[] = []", () => {
  //     const emptyList = Type.list();
  //     const result = Interpreter.matchOperator(emptyList, emptyList, vars);
  //     assert.deepStrictEqual(result, emptyList);
  //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
  //   });
  //   it("[x, 2, y] = [1, 2, 3]", () => {
  //     const left = Type.list([
  //       Type.variablePattern("x"),
  //       Type.integer(2),
  //       Type.variablePattern("y"),
  //     ]);
  //     const right = Type.list([
  //       Type.integer(1),
  //       Type.integer(2),
  //       Type.integer(3),
  //     ]);
  //     const result = Interpreter.matchOperator(right, left, vars);
  //     assert.deepStrictEqual(result, right);
  //     const expectedVars = {
  //       a: Type.integer(9),
  //       x: Type.integer(1),
  //       y: Type.integer(3),
  //     };
  //     assert.deepStrictEqual(vars, expectedVars);
  //   });
  // });

  describe("list and tuple shapes", () => {
    const x = Type.variablePattern("x");
    const y = Type.variablePattern("y");

    const integer1 = Type.integer(1);
    const integer2 = Type.integer(2);
    const integer3 = Type.integer(3);

    // [x, y] = [1, 2]
    it("list with the same shape", () => {
      const right = Type.list([integer1, integer2]);

      const result = Interpreter.matchOperator(
        right,
        Type.list([x, y]),
        context,
      );

      assert.deepStrictEqual(result, right);

      assert.deepStrictEqual(context.vars.__matched__, {
        x: integer1,
        y: integer2,
      });
    });

    // [x, y] = [1, 2, 3]
    it("list length mismatch", () => {
      const result = Interpreter.matchOperator(
        Type.list([integer1, integer2, integer3]),
        Type.list([x, y]),
        context,
      );

      assert.isFalse(result);
      assert.deepStrictEqual(context.vars.__matched__, {});
    });

    // Client-only: no Elixir code builds an improper list pattern with variables, since the compiler encodes
    // [x | y] as a cons pattern.
    it("improper list pattern against a proper list with the same items", () => {
      const result = Interpreter.matchOperator(
        Type.list([integer1, integer2]),
        Type.improperList([x, y]),
        context,
      );

      assert.isFalse(result);
      assert.deepStrictEqual(context.vars.__matched__, {});
    });

    // [x, y] = [1 | 2]
    it("proper list pattern against an improper list with the same items", () => {
      const result = Interpreter.matchOperator(
        Type.improperList([integer1, integer2]),
        Type.list([x, y]),
        context,
      );

      assert.isFalse(result);
      assert.deepStrictEqual(context.vars.__matched__, {});
    });

    // [x, 2] = [1, 3]
    it("list element mismatch", () => {
      const result = Interpreter.matchOperator(
        Type.list([integer1, integer3]),
        Type.list([x, integer2]),
        context,
      );

      assert.isFalse(result);
    });

    // {x, y} = {1, 2}
    it("tuple with the same shape", () => {
      const right = Type.tuple([integer1, integer2]);

      const result = Interpreter.matchOperator(
        right,
        Type.tuple([x, y]),
        context,
      );

      assert.deepStrictEqual(result, right);

      assert.deepStrictEqual(context.vars.__matched__, {
        x: integer1,
        y: integer2,
      });
    });

    // {x, y} = {1, 2, 3}
    it("tuple size mismatch", () => {
      const result = Interpreter.matchOperator(
        Type.tuple([integer1, integer2, integer3]),
        Type.tuple([x, y]),
        context,
      );

      assert.isFalse(result);
      assert.deepStrictEqual(context.vars.__matched__, {});
    });

    // {x, 2} = {1, 3}
    it("tuple element mismatch", () => {
      const result = Interpreter.matchOperator(
        Type.tuple([integer1, integer3]),
        Type.tuple([x, integer2]),
        context,
      );

      assert.isFalse(result);
    });
  });

  describe("map type", () => {
    const map = Type.map([
      [Type.atom("x"), Type.integer(1)],
      [Type.atom("y"), Type.integer(2)],
    ]);

    const emptyMap = Type.map();

    // %{x: 1, y: 2} = %{x: 1, y: 2}
    it("left and right maps have the same items", () => {
      const left = map;

      const right = Type.map([
        [Type.atom("x"), Type.integer(1)],
        [Type.atom("y"), Type.integer(2)],
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.deepStrictEqual(result, right);
      assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
    });

    // %{x: 1, y: 2} = %{x: 1, y: 2, z: 3}
    it("right map has all the same items as the left map plus additional ones", () => {
      const left = map;

      const right = Type.map([
        [Type.atom("x"), Type.integer(1)],
        [Type.atom("y"), Type.integer(2)],
        [Type.atom("z"), Type.integer(3)],
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.deepStrictEqual(result, right);
      assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
    });

    // %{x: 1, y: 2, z: 3} = %{x: 1, y: 2}
    it("right map is missing some some keys from the left map", () => {
      const left = Type.map([
        [Type.atom("x"), Type.integer(1)],
        [Type.atom("y"), Type.integer(2)],
        [Type.atom("z"), Type.integer(3)],
      ]);

      const right = map;

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // %{x: 1, y: 2} = %{x: 1, y: 3}
    it("some values in the left map don't match values in the right map", () => {
      const left = map;

      const right = Type.map([
        [Type.atom("x"), Type.integer(1)],
        [Type.atom("y"), Type.integer(3)],
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // %{x: 1, y: 2} = :abc
    it("left map != right non-map", () => {
      const left = map;
      const right = Type.atom("abc");

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // {k: x, m: 2, n: z} = %{k: 1, m: 2, n: 3}
    it("left map has variables", () => {
      const left = Type.map([
        [Type.atom("k"), Type.variablePattern("x")],
        [Type.atom("m"), Type.integer(2)],
        [Type.atom("n"), Type.variablePattern("z")],
      ]);

      const right = Type.map([
        [Type.atom("k"), Type.integer(1)],
        [Type.atom("m"), Type.integer(2)],
        [Type.atom("n"), Type.integer(3)],
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.deepStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
          z: Type.integer(3),
        },
      });
    });

    // %{x: 1, y: 2} = %{}
    it("left is a non-empty map, right is an empty map", () => {
      const left = map;
      const right = emptyMap;

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // %{} = %{x: 1, y: 2}
    it("left is an empty map, right is a non-empty map", () => {
      const left = emptyMap;
      const right = map;
      const result = Interpreter.matchOperator(right, left, context);

      assert.deepStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
    });

    // %{} = %{}
    it("both left and right maps are empty", () => {
      const left = emptyMap;
      const right = emptyMap;
      const result = Interpreter.matchOperator(right, left, context);

      assert.deepStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
    });
  });

  // A match inside a pattern constrains the term from both sides, so a
  // variable on either side binds to the term rather than to what stands
  // opposite it.
  describe("match pattern", () => {
    const term = Type.map([
      [Type.atom("a"), Type.integer(1)],
      [Type.atom("b"), Type.integer(2)],
    ]);

    const constraint = Type.map([[Type.atom("a"), Type.integer(1)]]);

    // %{a: 1} = x = %{a: 1, b: 2}
    it("binds a variable standing on the right of the match", () => {
      const pattern = Type.matchPattern(constraint, Type.variablePattern("x"));

      const result = Interpreter.matchOperator(term, pattern, context);

      assert.deepStrictEqual(result, term);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {x: term},
      });
    });

    // x = %{a: 1} = %{a: 1, b: 2}
    it("binds a variable standing on the left of the match", () => {
      const pattern = Type.matchPattern(Type.variablePattern("x"), constraint);

      const result = Interpreter.matchOperator(term, pattern, context);

      assert.deepStrictEqual(result, term);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {x: term},
      });
    });

    // x = %{a: 3}, matched against %{a: 1, b: 2} without raising
    it("fails on a constraint standing on the right of the match", () => {
      const pattern = Type.matchPattern(
        Type.variablePattern("x"),
        Type.map([[Type.atom("a"), Type.integer(3)]]),
      );

      const result = Interpreter.matchOperator(term, pattern, context);

      assert.isFalse(result);
    });

    // %{a: 3} = x, matched against %{a: 1, b: 2} without raising
    it("fails on a constraint standing on the left of the match", () => {
      const pattern = Type.matchPattern(
        Type.map([[Type.atom("a"), Type.integer(3)]]),
        Type.variablePattern("x"),
      );

      const result = Interpreter.matchOperator(term, pattern, context);

      assert.isFalse(result);
    });
  });

  describe("match placeholder", () => {
    it("on the left", () => {
      // _placeholder = 2
      const result = Interpreter.matchOperator(
        Type.integer(2),
        Type.matchPlaceholder(),
        context,
      );

      assert.deepStrictEqual(result, Type.integer(2));

      // Verify no variable was bound from the placeholder
      assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
    });

    it("on the right", () => {
      const expectedVars = {...varsWithEmptyMatchedValues};
      delete expectedVars.__matched__;

      // fn 2 = _placeholder -> :ok end
      const fun = clauseFunFixture(
        1,
        [
          {
            params: (_context) => [
              Type.matchPattern(Type.integer(2), Type.matchPlaceholder()),
            ],
            guards: [],
            body: (context) => {
              // Unlike "on the left" which tests matchOperator() directly, this test uses
              // callAnonymousFunction() which calls updateVarsToMatchedValues() after matching,
              // deleting __matched__ from context.vars.
              // Verify no variable was bound from the placeholder.
              assert.deepStrictEqual(context.vars, expectedVars);

              return Type.atom("ok");
            },
          },
        ],
        context,
      );

      const result = Interpreter.callAnonymousFunction(fun, [Type.integer(2)]);

      assert.deepStrictEqual(result, Type.atom("ok"));
    });

    // <<prefix::size(8), _rest::binary>> = "hello"
    it("last bitstring segment", () => {
      const myBitstring = Type.bitstring("hello");

      const result = Interpreter.matchOperator(
        myBitstring,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("prefix"), {
            type: "integer",
            size: Type.integer(8),
          }),
          Type.bitstringSegment(Type.matchPlaceholder(), {
            type: "binary",
          }),
        ]),
        context,
      );

      assertBoxedStrictEqual(result, myBitstring);

      // Match placeholder doesn't bind to variables, so prefix should be the only variable
      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          prefix: Type.integer(104),
        },
      });
    });

    // <<_prefix::size(8), rest::binary>> = "hello"
    it("non-last bitstring segment", () => {
      const myBitstring = Type.bitstring("hello");

      const result = Interpreter.matchOperator(
        myBitstring,
        Type.bitstringPattern([
          Type.bitstringSegment(Type.matchPlaceholder(), {
            type: "integer",
            size: Type.integer(8),
          }),
          Type.bitstringSegment(Type.variablePattern("rest"), {
            type: "binary",
          }),
        ]),
        context,
      );

      assertBoxedStrictEqual(result, myBitstring);

      assertBoxedStrictEqual(
        context.vars.__matched__.rest,
        Type.bitstring("ello"),
      );

      // Match placeholder doesn't bind to variables, so only rest should be bound
      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          rest: context.vars.__matched__.rest,
        },
      });
    });
  });

  describe("nested match operators", () => {
    it("x = 2 = 2", () => {
      const result = Interpreter.matchOperator(
        Interpreter.matchOperator(Type.integer(2), Type.integer(2), context),
        Type.variablePattern("x"),
        context,
      );

      assert.deepStrictEqual(result, Type.integer(2));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(2),
        },
      });
    });

    it("x = 2 = 3", () => {
      // The first match to run fails, so the other one never runs
      const result = Interpreter.matchOperator(
        Type.integer(3),
        Type.integer(2),
        context,
      );

      assert.isFalse(result);
    });

    it("2 = x = 2", () => {
      const result = Interpreter.matchOperator(
        Interpreter.matchOperator(
          Type.integer(2),
          Type.variablePattern("x"),
          context,
        ),
        Type.integer(2),
        context,
      );

      assert.deepStrictEqual(result, Type.integer(2));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(2),
        },
      });
    });

    it("2 = x = 3", () => {
      const result = Interpreter.matchOperator(
        Interpreter.matchOperator(
          Type.integer(3),
          Type.variablePattern("x"),
          context,
        ),
        Type.integer(2),
        context,
      );

      assert.isFalse(result);
    });

    it("2 = 2 = x, (x = 2)", () => {
      const context = contextFixture({
        vars: {
          a: Type.integer(9),
          x: Type.integer(2),
        },
      });

      const result = Interpreter.matchOperator(
        Interpreter.matchOperator(context.vars.x, Type.integer(2), context),
        Type.integer(2),
        context,
      );

      assert.deepStrictEqual(result, Type.integer(2));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        x: Type.integer(2),
        __matched__: {},
      });
    });

    it("2 = 2 = x, (x = 3)", () => {
      const context = contextFixture({
        vars: {
          a: Type.integer(9),
          x: Type.integer(3),
        },
      });

      // The first match to run fails, so the other one never runs
      const result = Interpreter.matchOperator(
        context.vars.x,
        Type.integer(2),
        context,
      );

      assert.isFalse(result);
    });

    it("1 = 2 = x, (x = 2)", () => {
      const context = contextFixture({
        vars: {
          a: Type.integer(9),
          x: Type.integer(2),
        },
      });

      const result = Interpreter.matchOperator(
        Interpreter.matchOperator(context.vars.x, Type.integer(2), context),
        Type.integer(1),
        context,
      );

      assert.isFalse(result);
    });

    it("y = x + (x = 3) + x, (x = 11)", () => {
      const context = contextFixture({
        vars: {
          a: Type.integer(9),
          x: Type.integer(11),
        },
      });

      const result = Interpreter.matchOperator(
        Erlang["+/2"](
          Erlang["+/2"](
            context.vars.x,
            Interpreter.matchOperator(
              Type.integer(3),
              Type.variablePattern("x"),
              context,
            ),
          ),
          context.vars.x,
        ),
        Type.variablePattern("y"),
        context,
      );

      assert.deepStrictEqual(result, Type.integer(25));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        x: Type.integer(11),
        __matched__: {
          x: Type.integer(3),
          y: Type.integer(25),
        },
      });
    });

    it("[1 = 1] = [1 = 1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([
          Interpreter.matchOperator(Type.integer(1), Type.integer(1), context),
        ]),
        Type.list([Type.matchPattern(Type.integer(1), Type.integer(1))]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));
      assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
    });

    it("[1 = 1] = [1 = 2]", () => {
      // The first match to run fails, so the other one never runs
      const result = Interpreter.matchOperator(
        Type.integer(2),
        Type.integer(1),
        context,
      );

      assert.isFalse(result);
    });

    it("[1 = 1] = [2 = 1]", () => {
      // The first match to run fails, so the other one never runs
      const result = Interpreter.matchOperator(
        Type.integer(1),
        Type.integer(2),
        context,
      );

      assert.isFalse(result);
    });

    it("[1 = 2] = [1 = 1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([
          Interpreter.matchOperator(Type.integer(1), Type.integer(1), context),
        ]),
        Type.list([Type.matchPattern(Type.integer(1), Type.integer(2))]),
        context,
      );

      assert.isFalse(result);
    });

    it("[2 = 1] = [1 = 1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([
          Interpreter.matchOperator(Type.integer(1), Type.integer(1), context),
        ]),
        Type.list([Type.matchPattern(Type.integer(2), Type.integer(1))]),
        context,
      );

      assert.isFalse(result);
    });

    it("{a = b, 2, 3} = {1, c = d, 3} = {1, 2, e = f}", () => {
      const context = contextFixture({
        vars: {
          a: Type.integer(9),
          f: Type.integer(3),
        },
      });

      const result = Interpreter.matchOperator(
        Interpreter.matchOperator(
          Type.tuple([
            Type.integer(1),
            Type.integer(2),
            Interpreter.matchOperator(
              context.vars.f,
              Type.variablePattern("e"),
              context,
            ),
          ]),
          Type.tuple([
            Type.integer(1),
            Type.matchPattern(
              Type.variablePattern("c"),
              Type.variablePattern("d"),
            ),
            Type.integer(3),
          ]),
          context,
        ),
        Type.tuple([
          Type.matchPattern(
            Type.variablePattern("a"),
            Type.variablePattern("b"),
          ),
          Type.integer(2),
          Type.integer(3),
        ]),
        context,
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.integer(1), Type.integer(2), Type.integer(3)]),
      );

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        f: Type.integer(3),
        __matched__: {
          a: Type.integer(1),
          b: Type.integer(1),
          c: Type.integer(2),
          d: Type.integer(2),
          e: Type.integer(3),
        },
      });
    });
  });

  describe("nested match pattern (with unresolved variables)", () => {
    it("[[a | b] = [c | d]] = [[1, 2, 3]]", () => {
      const result = Interpreter.matchOperator(
        Type.list([
          Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
        ]),
        Type.list([
          Type.matchPattern(
            Type.consPattern(
              Type.variablePattern("a"),
              Type.variablePattern("b"),
            ),
            Type.consPattern(
              Type.variablePattern("c"),
              Type.variablePattern("d"),
            ),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(
        result,
        Type.list([
          Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
        ]),
      );

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          a: Type.integer(1),
          b: Type.list([Type.integer(2), Type.integer(3)]),
          c: Type.integer(1),
          d: Type.list([Type.integer(2), Type.integer(3)]),
        },
      });
    });

    it("[[[a | b] = [c | d]] = [[e | f]]] = [[[1, 2, 3]]]", () => {
      const result = Interpreter.matchOperator(
        Type.list([
          Type.list([
            Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
          ]),
        ]),
        Type.list([
          Type.matchPattern(
            Type.list([
              Type.matchPattern(
                Type.consPattern(
                  Type.variablePattern("a"),
                  Type.variablePattern("b"),
                ),
                Type.consPattern(
                  Type.variablePattern("c"),
                  Type.variablePattern("d"),
                ),
              ),
            ]),
            Type.list([
              Type.consPattern(
                Type.variablePattern("e"),
                Type.variablePattern("f"),
              ),
            ]),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(
        result,
        Type.list([
          Type.list([
            Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
          ]),
        ]),
      );

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          a: Type.integer(1),
          b: Type.list([Type.integer(2), Type.integer(3)]),
          c: Type.integer(1),
          d: Type.list([Type.integer(2), Type.integer(3)]),
          e: Type.integer(1),
          f: Type.list([Type.integer(2), Type.integer(3)]),
        },
      });
    });

    it("[[a, b] = [c, d]] = [[1, 2]]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.list([Type.integer(1), Type.integer(2)])]),
        Type.list([
          Type.matchPattern(
            Type.list([Type.variablePattern("a"), Type.variablePattern("b")]),
            Type.list([Type.variablePattern("c"), Type.variablePattern("d")]),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(
        result,
        Type.list([Type.list([Type.integer(1), Type.integer(2)])]),
      );

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          a: Type.integer(1),
          b: Type.integer(2),
          c: Type.integer(1),
          d: Type.integer(2),
        },
      });
    });

    it("[[[a, b] = [c, d]] = [[e, f]]] = [[[1, 2]]]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.list([Type.list([Type.integer(1), Type.integer(2)])])]),
        Type.list([
          Type.matchPattern(
            Type.list([
              Type.matchPattern(
                Type.list([
                  Type.variablePattern("a"),
                  Type.variablePattern("b"),
                ]),
                Type.list([
                  Type.variablePattern("c"),
                  Type.variablePattern("d"),
                ]),
              ),
            ]),
            Type.list([
              Type.list([Type.variablePattern("e"), Type.variablePattern("f")]),
            ]),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(
        result,
        Type.list([Type.list([Type.list([Type.integer(1), Type.integer(2)])])]),
      );

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          a: Type.integer(1),
          b: Type.integer(2),
          c: Type.integer(1),
          d: Type.integer(2),
          e: Type.integer(1),
          f: Type.integer(2),
        },
      });
    });

    it("[x = y] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(
            Type.variablePattern("x"),
            Type.variablePattern("y"),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
          y: Type.integer(1),
        },
      });
    });

    it("[1 = x] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(Type.integer(1), Type.variablePattern("x")),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
        },
      });
    });

    it("[x = 1] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(Type.variablePattern("x"), Type.integer(1)),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
        },
      });
    });

    it("[x = y = z] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(
            Type.variablePattern("x"),
            Type.matchPattern(
              Type.variablePattern("y"),
              Type.variablePattern("z"),
            ),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
          y: Type.integer(1),
          z: Type.integer(1),
        },
      });
    });

    it("[1 = x = y] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(
            Type.integer(1),
            Type.matchPattern(
              Type.variablePattern("x"),
              Type.variablePattern("y"),
            ),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
          y: Type.integer(1),
        },
      });
    });

    it("[x = 1 = y] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(
            Type.variablePattern("x"),
            Type.matchPattern(Type.integer(1), Type.variablePattern("y")),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
          y: Type.integer(1),
        },
      });
    });

    it("[x = y = 1] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(
            Type.variablePattern("x"),
            Type.matchPattern(Type.variablePattern("y"), Type.integer(1)),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
          y: Type.integer(1),
        },
      });
    });

    it("[v = x = y = z] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(
            Type.variablePattern("v"),
            Type.matchPattern(
              Type.variablePattern("x"),
              Type.matchPattern(
                Type.variablePattern("y"),
                Type.variablePattern("z"),
              ),
            ),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          v: Type.integer(1),
          x: Type.integer(1),
          y: Type.integer(1),
          z: Type.integer(1),
        },
      });
    });

    it("[1 = x = y = z] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(
            Type.integer(1),
            Type.matchPattern(
              Type.variablePattern("x"),
              Type.matchPattern(
                Type.variablePattern("y"),
                Type.variablePattern("z"),
              ),
            ),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
          y: Type.integer(1),
          z: Type.integer(1),
        },
      });
    });

    it("[x = 1 = y = z] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(
            Type.variablePattern("x"),
            Type.matchPattern(
              Type.integer(1),
              Type.matchPattern(
                Type.variablePattern("y"),
                Type.variablePattern("z"),
              ),
            ),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
          y: Type.integer(1),
          z: Type.integer(1),
        },
      });
    });

    it("[x = y = 1 = z] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(
            Type.variablePattern("x"),
            Type.matchPattern(
              Type.variablePattern("y"),
              Type.matchPattern(Type.integer(1), Type.variablePattern("z")),
            ),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
          y: Type.integer(1),
          z: Type.integer(1),
        },
      });
    });

    it("[x = y = z = 1] = [1]", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1)]),
        Type.list([
          Type.matchPattern(
            Type.variablePattern("x"),
            Type.matchPattern(
              Type.variablePattern("y"),
              Type.matchPattern(Type.variablePattern("z"), Type.integer(1)),
            ),
          ),
        ]),
        context,
      );
      assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
          y: Type.integer(1),
          z: Type.integer(1),
        },
      });
    });

    it("[x = y = z] = [a = b = c = 2]", () => {
      const result = Interpreter.matchOperator(
        Type.list([
          Interpreter.matchOperator(
            Interpreter.matchOperator(
              Interpreter.matchOperator(
                Type.integer(2),
                Type.variablePattern("c"),
                context,
              ),
              Type.variablePattern("b"),
              context,
            ),
            Type.variablePattern("a"),
            context,
          ),
        ]),
        Type.list([
          Type.matchPattern(
            Type.variablePattern("x"),
            Type.matchPattern(
              Type.variablePattern("y"),
              Type.variablePattern("z"),
            ),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(result, Type.list([Type.integer(2)]));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          a: Type.integer(2),
          b: Type.integer(2),
          c: Type.integer(2),
          x: Type.integer(2),
          y: Type.integer(2),
          z: Type.integer(2),
        },
      });
    });

    it("%{x: %{a: a, b: b} = %{a: c, b: d}} = %{x: %{a: 1, b: 2}}", () => {
      const result = Interpreter.matchOperator(
        Type.map([
          [
            Type.atom("x"),
            Type.map([
              [Type.atom("a"), Type.integer(1)],
              [Type.atom("b"), Type.integer(2)],
            ]),
          ],
        ]),
        Type.map([
          [
            Type.atom("x"),
            Type.matchPattern(
              Type.map([
                [Type.atom("a"), Type.variablePattern("a")],
                [Type.atom("b"), Type.variablePattern("b")],
              ]),
              Type.map([
                [Type.atom("a"), Type.variablePattern("c")],
                [Type.atom("b"), Type.variablePattern("d")],
              ]),
            ),
          ],
        ]),
        context,
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.atom("x"),
            Type.map([
              [Type.atom("a"), Type.integer(1)],
              [Type.atom("b"), Type.integer(2)],
            ]),
          ],
        ]),
      );

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          a: Type.integer(1),
          b: Type.integer(2),
          c: Type.integer(1),
          d: Type.integer(2),
        },
      });
    });

    it("%{y: %{x: %{a: a, b: b} = %{a: c, b: d}} = %{x: %{a: e, b: f}}} = %{y: %{x: %{a: 1, b: 2}}}", () => {
      const result = Interpreter.matchOperator(
        Type.map([
          [
            Type.atom("y"),
            Type.map([
              [
                Type.atom("x"),
                Type.map([
                  [Type.atom("a"), Type.integer(1)],
                  [Type.atom("b"), Type.integer(2)],
                ]),
              ],
            ]),
          ],
        ]),
        Type.map([
          [
            Type.atom("y"),
            Type.matchPattern(
              Type.map([
                [
                  Type.atom("x"),
                  Type.matchPattern(
                    Type.map([
                      [Type.atom("a"), Type.variablePattern("a")],
                      [Type.atom("b"), Type.variablePattern("b")],
                    ]),
                    Type.map([
                      [Type.atom("a"), Type.variablePattern("c")],
                      [Type.atom("b"), Type.variablePattern("d")],
                    ]),
                  ),
                ],
              ]),
              Type.map([
                [
                  Type.atom("x"),
                  Type.map([
                    [Type.atom("a"), Type.variablePattern("e")],
                    [Type.atom("b"), Type.variablePattern("f")],
                  ]),
                ],
              ]),
            ),
          ],
        ]),
        context,
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.atom("y"),
            Type.map([
              [
                Type.atom("x"),
                Type.map([
                  [Type.atom("a"), Type.integer(1)],
                  [Type.atom("b"), Type.integer(2)],
                ]),
              ],
            ]),
          ],
        ]),
      );

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          a: Type.integer(1),
          b: Type.integer(2),
          c: Type.integer(1),
          d: Type.integer(2),
          e: Type.integer(1),
          f: Type.integer(2),
        },
      });
    });

    it("{{a, b} = {c, d}} = {{1, 2}}", () => {
      const result = Interpreter.matchOperator(
        Type.tuple([Type.tuple([Type.integer(1), Type.integer(2)])]),
        Type.tuple([
          Type.matchPattern(
            Type.tuple([Type.variablePattern("a"), Type.variablePattern("b")]),
            Type.tuple([Type.variablePattern("c"), Type.variablePattern("d")]),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.tuple([Type.integer(1), Type.integer(2)])]),
      );

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          a: Type.integer(1),
          b: Type.integer(2),
          c: Type.integer(1),
          d: Type.integer(2),
        },
      });
    });

    it("{{{a, b} = {c, d}} = {{e, f}}} = {{{1, 2}}}", () => {
      const result = Interpreter.matchOperator(
        Type.tuple([
          Type.tuple([Type.tuple([Type.integer(1), Type.integer(2)])]),
        ]),
        Type.tuple([
          Type.matchPattern(
            Type.tuple([
              Type.matchPattern(
                Type.tuple([
                  Type.variablePattern("a"),
                  Type.variablePattern("b"),
                ]),
                Type.tuple([
                  Type.variablePattern("c"),
                  Type.variablePattern("d"),
                ]),
              ),
            ]),
            Type.tuple([
              Type.tuple([
                Type.variablePattern("e"),
                Type.variablePattern("f"),
              ]),
            ]),
          ),
        ]),
        context,
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([
          Type.tuple([Type.tuple([Type.integer(1), Type.integer(2)])]),
        ]),
      );

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          a: Type.integer(1),
          b: Type.integer(2),
          c: Type.integer(1),
          d: Type.integer(2),
          e: Type.integer(1),
          f: Type.integer(2),
        },
      });
    });
  });

  // TODO: finish overhaul, remember about Elixir consistency tests
  // describe("tuple type", () => {
  //   let tuple1;
  //   beforeEach(() => {
  //     tuple1 = Type.tuple([Type.integer(1), Type.integer(2)]);
  //   });
  //   it("{1, 2} = {1, 2}", () => {
  //     const result = Interpreter.matchOperator(tuple1, tuple1, vars);
  //     assert.deepStrictEqual(result, tuple1);
  //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
  //   });
  //   it("{1, 2} = {1, 3}", () => {
  //     const tuple2 = Type.tuple([Type.integer(1), Type.integer(3)]);
  //     const result = Interpreter.matchOperator(tuple2, tuple1, vars);
  //     assert.isFalse(result);
  //   });
  //   it("{1, 2} = :abc", () => {
  //     const myAtom = Type.atom("abc");
  //     const result = Interpreter.matchOperator(myAtom, tuple1, vars);
  //     assert.isFalse(result);
  //   });
  //   it("{} = {1, 2}", () => {
  //     const result = Interpreter.matchOperator(tuple1, Type.tuple([]), vars);
  //     assert.isFalse(result);
  //   });
  //   it("{1, 2} = {}", () => {
  //     const emptyTuple = Type.tuple([]);
  //     const result = Interpreter.matchOperator(emptyTuple, tuple1, vars);
  //     assert.isFalse(result);
  //   });
  //   it("{} = {}", () => {
  //     const emptyTuple = Type.tuple([]);
  //     const result = Interpreter.matchOperator(emptyTuple, emptyTuple, vars);
  //     assert.deepStrictEqual(result, emptyTuple);
  //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
  //   });
  //   it("{x, 2, y} = {1, 2, 3}", () => {
  //     const left = Type.tuple([
  //       Type.variablePattern("x"),
  //       Type.integer(2),
  //       Type.variablePattern("y"),
  //     ]);
  //     const right = Type.tuple([
  //       Type.integer(1),
  //       Type.integer(2),
  //       Type.integer(3),
  //     ]);
  //     const result = Interpreter.matchOperator(right, left, vars);
  //     assert.deepStrictEqual(result, right);
  //     const expectedVars = {
  //       a: Type.integer(9),
  //       x: Type.integer(1),
  //       y: Type.integer(3),
  //     };
  //     assert.deepStrictEqual(vars, expectedVars);
  //   });
  // });

  // ^x = y
  it("pinned reference == right reference with more zero ID words", () => {
    const pinned = Type.reference("my_node", 0, [5]);
    const right = Type.reference("my_node", 0, [5, 0]);

    assert.strictEqual(
      Interpreter.matchOperator(right, pinned, context),
      right,
    );

    assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
  });

  describe("variable pattern", () => {
    // x = 2
    it("variable pattern == anything", () => {
      const result = Interpreter.matchOperator(
        Type.integer(2),
        Type.variablePattern("x"),
        context,
      );

      assert.deepStrictEqual(result, Type.integer(2));

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(2),
        },
      });
    });

    // [x, x] = [1, 1]
    it("multiple variables with the same name being matched to the same value", () => {
      const result = Interpreter.matchOperator(
        Type.list([Type.integer(1), Type.integer(1)]),
        Type.list([Type.variablePattern("x"), Type.variablePattern("x")]),
        context,
      );

      assert.deepStrictEqual(
        result,
        Type.list([Type.integer(1), Type.integer(1)]),
      );

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(1),
        },
      });
    });

    // [x, x] = [1, 2]
    it("multiple variables with the same name being matched to the different values", () => {
      const left = Type.list([
        Type.variablePattern("x"),
        Type.variablePattern("x"),
      ]);

      const right = Type.list([Type.integer(1), Type.integer(2)]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // [x, x] = [0, 1]
    it("multiple variables with the same name being matched to zero and a different value", () => {
      const left = Type.list([
        Type.variablePattern("x"),
        Type.variablePattern("x"),
      ]);

      const right = Type.list([Type.integer(0), Type.integer(1)]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });

    // [x, x] = [0, 0]
    it("multiple variables with the same name being matched to zero twice", () => {
      const left = Type.list([
        Type.variablePattern("x"),
        Type.variablePattern("x"),
      ]);

      const right = Type.list([Type.integer(0), Type.integer(0)]);

      const result = Interpreter.matchOperator(right, left, context);
      assert.deepStrictEqual(result, right);

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(9),
        __matched__: {
          x: Type.integer(0),
        },
      });
    });

    // [x, x] = [%{a: 1}, %{a: 1, b: 2}]
    it("multiple variables with the same name being matched to a map and its superset", () => {
      const left = Type.list([
        Type.variablePattern("x"),
        Type.variablePattern("x"),
      ]);

      const right = Type.list([
        Type.map([[Type.atom("a"), Type.integer(1)]]),
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]),
      ]);

      const result = Interpreter.matchOperator(right, left, context);

      assert.isFalse(result);
    });
  });

  describe("named function params", () => {
    it("(a = 1)", () => {
      const alias = Type.alias(
        "Hologram.Test.Fixtures.ExJsConsistency.MatchOperator.Module1",
      );

      const fun = Type.atom("test_a");
      const args = Type.list([Type.integer(1)]);
      const result = Interpreter.callNamedFunction(alias, fun, args);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.atom("a"), Type.integer(1)]]),
      );
    });

    it("(1 = a)", () => {
      const alias = Type.alias(
        "Hologram.Test.Fixtures.ExJsConsistency.MatchOperator.Module1",
      );

      const fun = Type.atom("test_b");
      const args = Type.list([Type.integer(1)]);
      const result = Interpreter.callNamedFunction(alias, fun, args);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.atom("a"), Type.integer(1)]]),
      );
    });

    it("(a = b = 1)", () => {
      const alias = Type.alias(
        "Hologram.Test.Fixtures.ExJsConsistency.MatchOperator.Module1",
      );

      const fun = Type.atom("test_c");
      const args = Type.list([Type.integer(1)]);
      const result = Interpreter.callNamedFunction(alias, fun, args);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(1)],
        ]),
      );
    });

    it("(a = 1 = b)", () => {
      const alias = Type.alias(
        "Hologram.Test.Fixtures.ExJsConsistency.MatchOperator.Module1",
      );

      const fun = Type.atom("test_d");
      const args = Type.list([Type.integer(1)]);
      const result = Interpreter.callNamedFunction(alias, fun, args);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(1)],
        ]),
      );
    });
  });
});
