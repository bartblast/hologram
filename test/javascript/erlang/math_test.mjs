"use strict";

import {
  assert,
  assertBoxedError,
  buildArgumentErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Math from "../../../assets/js/erlang/math.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/math_test.exs
// Always update both together.

function mathErrorFrame(functionName, args) {
  return {
    module: "math",
    function: functionName,
    arityOrArgs: args,
    file: null,
    line: null,
    errorInfo: Type.map([
      [Type.atom("module"), Type.atom("erl_stdlib_errors")],
    ]),
  };
}

describe("Erlang_Math", () => {
  describe("acos/1", () => {
    const acos = Erlang_Math["acos/1"];

    it("float", () => {
      const result = acos(Type.float(0.25));

      assert.deepStrictEqual(result, Type.float(1.318116071652818));
    });

    it("integer", () => {
      const result = acos(Type.integer(-1));

      assert.deepStrictEqual(result, Type.float(3.141592653589793));
    });

    it("float outside [-1, 1]", () => {
      assertBoxedError(
        () => acos(Type.float(1.5)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => acos(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => acos(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        acos(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("acos", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer outside [-1, 1]", () => {
      let caught;

      try {
        acos(Type.integer(2));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("acos", Type.list([Type.integer(2)])),
      ]);
    });
  });

  describe("acosh/1", () => {
    const acosh = Erlang_Math["acosh/1"];

    it("float", () => {
      const result = acosh(Type.float(1.5));

      assert.deepStrictEqual(result, Type.float(0.9624236501192069));
    });

    it("integer", () => {
      const result = acosh(Type.integer(5));

      assert.deepStrictEqual(result, Type.float(2.2924316695611777));
    });

    it("float below 1", () => {
      assertBoxedError(
        () => acosh(Type.float(0.5)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => acosh(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => acosh(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        acosh(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("acosh", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer below 1", () => {
      let caught;

      try {
        acosh(Type.integer(0));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("acosh", Type.list([Type.integer(0)])),
      ]);
    });
  });

  describe("asin/1", () => {
    const asin = Erlang_Math["asin/1"];

    it("float", () => {
      const result = asin(Type.float(0.25));

      assert.deepStrictEqual(result, Type.float(0.25268025514207865));
    });

    it("integer", () => {
      const result = asin(Type.integer(1));

      assert.deepStrictEqual(result, Type.float(1.5707963267948966));
    });

    it("negative zero float", () => {
      const result = asin(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("float outside [-1, 1]", () => {
      assertBoxedError(
        () => asin(Type.float(1.5)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => asin(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => asin(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        asin(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("asin", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer outside [-1, 1]", () => {
      let caught;

      try {
        asin(Type.integer(2));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("asin", Type.list([Type.integer(2)])),
      ]);
    });
  });

  describe("asinh/1", () => {
    const asinh = Erlang_Math["asinh/1"];

    it("float", () => {
      const result = asinh(Type.float(0.5));

      assert.deepStrictEqual(result, Type.float(0.48121182505960347));
    });

    it("integer", () => {
      const result = asinh(Type.integer(1));

      assert.deepStrictEqual(result, Type.float(0.881373587019543));
    });

    it("negative zero float", () => {
      const result = asinh(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => asinh(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => asinh(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        asinh(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("asinh", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer too big for a float", () => {
      let caught;

      try {
        asinh(Type.integer(2n ** 1100n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("asinh", Type.list([Type.integer(2n ** 1100n)])),
      ]);
    });
  });

  describe("atan/1", () => {
    const atan = Erlang_Math["atan/1"];

    it("float", () => {
      const result = atan(Type.float(0.25));

      assert.deepStrictEqual(result, Type.float(0.24497866312686414));
    });

    it("integer", () => {
      const result = atan(Type.integer(3));

      assert.deepStrictEqual(result, Type.float(1.2490457723982544));
    });

    it("negative zero float", () => {
      const result = atan(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => atan(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => atan(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        atan(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("atan", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer too big for a float", () => {
      let caught;

      try {
        atan(Type.integer(2n ** 1100n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("atan", Type.list([Type.integer(2n ** 1100n)])),
      ]);
    });
  });

  describe("atan2/2", () => {
    const atan2 = Erlang_Math["atan2/2"];

    it("floats", () => {
      const result = atan2(Type.float(0.5), Type.float(0.25));

      assert.deepStrictEqual(result, Type.float(1.1071487177940904));
    });

    it("integers", () => {
      const result = atan2(Type.integer(3), Type.integer(2));

      assert.deepStrictEqual(result, Type.float(0.982793723247329));
    });

    it("negative zero float", () => {
      const result = atan2(Type.float(-0.0), Type.float(1.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("zero integers", () => {
      const result = atan2(Type.integer(0), Type.integer(0));

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("negative zero float and negative integer", () => {
      const result = atan2(Type.float(-0.0), Type.integer(-1));

      assert.deepStrictEqual(result, Type.float(-3.141592653589793));
    });

    it("first argument is an integer too big for a float", () => {
      assertBoxedError(
        () => atan2(Type.integer(2n ** 1100n), Type.integer(1)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("second argument is an integer too big for a float", () => {
      assertBoxedError(
        () => atan2(Type.integer(1), Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("first argument is not a number", () => {
      assertBoxedError(
        () => atan2(Type.atom("abc"), Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("second argument is not a number", () => {
      assertBoxedError(
        () => atan2(Type.integer(1), Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a number"),
      );
    });

    it("first argument is an integer too big for a float and the second is not a number", () => {
      assertBoxedError(
        () => atan2(Type.integer(2n ** 1100n), Type.atom("abc")),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        atan2(Type.atom("abc"), Type.integer(1));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("atan2", Type.list([Type.atom("abc"), Type.integer(1)])),
      ]);
    });

    it("error frame carries args and error_info for an integer too big for a float", () => {
      let caught;

      try {
        atan2(Type.integer(1), Type.integer(2n ** 1100n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame(
          "atan2",
          Type.list([Type.integer(1), Type.integer(2n ** 1100n)]),
        ),
      ]);
    });
  });

  describe("atanh/1", () => {
    const atanh = Erlang_Math["atanh/1"];

    it("float", () => {
      const result = atanh(Type.float(0.75));

      assert.deepStrictEqual(result, Type.float(0.9729550745276566));
    });

    it("integer", () => {
      const result = atanh(Type.integer(0));

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("negative zero float", () => {
      const result = atanh(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("float outside [-1, 1]", () => {
      assertBoxedError(
        () => atanh(Type.float(1.5)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("float 1.0", () => {
      assertBoxedError(
        () => atanh(Type.float(1.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("float -1.0", () => {
      assertBoxedError(
        () => atanh(Type.float(-1.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => atanh(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => atanh(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        atanh(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("atanh", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for integer 1", () => {
      let caught;

      try {
        atanh(Type.integer(1));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("atanh", Type.list([Type.integer(1)])),
      ]);
    });
  });

  describe("ceil/1", () => {
    const testedFun = Erlang_Math["ceil/1"];

    it("rounds positive float with fractional part up", () => {
      const result = testedFun(Type.float(1.23));

      assert.deepStrictEqual(result, Type.float(2.0));
    });

    it("rounds negative float with fractional part up toward zero", () => {
      const result = testedFun(Type.float(-1.23));

      assert.deepStrictEqual(result, Type.float(-1.0));
    });

    it("keeps positive float without fractional part unchanged", () => {
      const result = testedFun(Type.float(1.0));

      assert.deepStrictEqual(result, Type.float(1.0));
    });

    it("keeps negative float without fractional part unchanged", () => {
      const result = testedFun(Type.float(-1.0));

      assert.deepStrictEqual(result, Type.float(-1.0));
    });

    it("keeps signed negative zero float unchanged", () => {
      const result = testedFun(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("keeps signed positive zero float unchanged", () => {
      const result = testedFun(Type.float(+0.0));

      assert.deepStrictEqual(result, Type.float(+0.0));
    });

    it("keeps unsigned zero float unchanged", () => {
      const result = testedFun(Type.float(0.0));

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("converts positive integer to float", () => {
      const result = testedFun(Type.integer(1));

      assert.deepStrictEqual(result, Type.float(1.0));
    });

    it("converts negative integer to float", () => {
      const result = testedFun(Type.integer(-1));

      assert.deepStrictEqual(result, Type.float(-1.0));
    });

    it("converts zero integer to float", () => {
      const result = testedFun(Type.integer(0));

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("converts an integer of 2^64 or more the way the BEAM does", () => {
      const n = Type.integer((1n << 120n) + (1n << 67n) + 1n);

      assert.deepStrictEqual(testedFun(n), Type.float(1.3292279957849162e36));
    });

    it("raises ArithmeticError if the integer is too big for a float", () => {
      assertBoxedError(
        () => testedFun(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("raises ArgumentError if the argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("ceil", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer too big for a float", () => {
      let caught;

      try {
        testedFun(Type.integer(2n ** 1100n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("ceil", Type.list([Type.integer(2n ** 1100n)])),
      ]);
    });
  });

  describe("cos/1", () => {
    const cos = Erlang_Math["cos/1"];

    it("float", () => {
      const result = cos(Type.float(0.5));

      assert.deepStrictEqual(result, Type.float(0.8775825618903728));
    });

    it("integer", () => {
      const result = cos(Type.integer(2));

      assert.deepStrictEqual(result, Type.float(-0.4161468365471424));
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => cos(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => cos(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        cos(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("cos", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer too big for a float", () => {
      let caught;

      try {
        cos(Type.integer(2n ** 1100n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("cos", Type.list([Type.integer(2n ** 1100n)])),
      ]);
    });
  });

  describe("cosh/1", () => {
    const cosh = Erlang_Math["cosh/1"];

    it("float", () => {
      const result = cosh(Type.float(0.5));

      assert.deepStrictEqual(result, Type.float(1.1276259652063807));
    });

    it("integer", () => {
      const result = cosh(Type.integer(1));

      assert.deepStrictEqual(result, Type.float(1.5430806348152437));
    });

    it("result too big for a float", () => {
      assertBoxedError(
        () => cosh(Type.float(1000.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => cosh(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => cosh(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        cosh(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("cosh", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for a result too big for a float", () => {
      let caught;

      try {
        cosh(Type.integer(1000));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("cosh", Type.list([Type.integer(1000)])),
      ]);
    });
  });

  describe("erf/1", () => {
    const erf = Erlang_Math["erf/1"];

    it("float", () => {
      const result = erf(Type.float(0.5));

      assert.deepStrictEqual(result, Type.float(0.5204998778130465));
    });

    it("integer", () => {
      const result = erf(Type.integer(2));

      assert.deepStrictEqual(result, Type.float(0.9953222650189527));
    });

    it("negative zero float", () => {
      const result = erf(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("float below 2^-28", () => {
      const result = erf(Type.float(3.0e-9));

      assert.deepStrictEqual(result, Type.float(3.3851375012865378e-9));
    });

    it("float in the subnormal range", () => {
      const result = erf(Type.float(1.0e-310));

      assert.deepStrictEqual(result, Type.float(1.1283791670955e-310));
    });

    it("positive float in [0.84375, 1.25)", () => {
      const result = erf(Type.float(1.1));

      assert.deepStrictEqual(result, Type.float(0.8802050695740817));
    });

    it("negative float in [0.84375, 1.25)", () => {
      const result = erf(Type.float(-1.1));

      assert.deepStrictEqual(result, Type.float(-0.8802050695740817));
    });

    it("positive float in [1.25, 1/0.35)", () => {
      const result = erf(Type.float(1.5));

      assert.deepStrictEqual(result, Type.float(0.9661051464753108));
    });

    it("negative float in [1.25, 1/0.35)", () => {
      const result = erf(Type.float(-1.5));

      assert.deepStrictEqual(result, Type.float(-0.9661051464753108));
    });

    it("positive float in [1/0.35, 6)", () => {
      const result = erf(Type.float(4.0));

      assert.deepStrictEqual(result, Type.float(0.9999999845827421));
    });

    it("negative float in [1/0.35, 6)", () => {
      const result = erf(Type.float(-4.0));

      assert.deepStrictEqual(result, Type.float(-0.9999999845827421));
    });

    it("positive float at least 6", () => {
      const result = erf(Type.float(6.0));

      assert.deepStrictEqual(result, Type.float(1.0));
    });

    it("negative float at least 6", () => {
      const result = erf(Type.float(-6.0));

      assert.deepStrictEqual(result, Type.float(-1.0));
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => erf(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => erf(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        erf(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("erf", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer too big for a float", () => {
      let caught;

      try {
        erf(Type.integer(2n ** 1100n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("erf", Type.list([Type.integer(2n ** 1100n)])),
      ]);
    });
  });

  describe("erfc/1", () => {
    const erfc = Erlang_Math["erfc/1"];

    it("float", () => {
      const result = erfc(Type.float(0.5));

      assert.deepStrictEqual(result, Type.float(0.4795001221869535));
    });

    it("integer", () => {
      const result = erfc(Type.integer(4));

      assert.deepStrictEqual(result, Type.float(1.541725790028002e-8));
    });

    it("float below 2^-56", () => {
      const result = erfc(Type.float(1.0e-17));

      assert.deepStrictEqual(result, Type.float(1.0));
    });

    it("positive float below 1/4", () => {
      const result = erfc(Type.float(0.0625));

      assert.deepStrictEqual(result, Type.float(0.9295680222776129));
    });

    it("negative float above -0.84375", () => {
      const result = erfc(Type.float(-0.5));

      assert.deepStrictEqual(result, Type.float(1.5204998778130465));
    });

    it("positive float in [0.84375, 1.25)", () => {
      const result = erfc(Type.float(0.875));

      assert.deepStrictEqual(result, Type.float(0.21592493894014034));
    });

    it("negative float in [0.84375, 1.25)", () => {
      const result = erfc(Type.float(-0.875));

      assert.deepStrictEqual(result, Type.float(1.7840750610598597));
    });

    it("positive float in [1.25, 1/0.35)", () => {
      const result = erfc(Type.float(1.5));

      assert.deepStrictEqual(result, Type.float(0.033894853524689274));
    });

    it("negative float in [1.25, 1/0.35)", () => {
      const result = erfc(Type.float(-1.5));

      assert.deepStrictEqual(result, Type.float(1.9661051464753108));
    });

    it("positive float in [1/0.35, 28)", () => {
      const result = erfc(Type.float(4.0));

      assert.deepStrictEqual(result, Type.float(1.541725790028002e-8));
    });

    it("negative float in [1/0.35, 6)", () => {
      const result = erfc(Type.float(-4.0));

      assert.deepStrictEqual(result, Type.float(1.999999984582742));
    });

    it("negative float below -6", () => {
      const result = erfc(Type.float(-10.0));

      assert.deepStrictEqual(result, Type.float(2.0));
    });

    it("positive float at least 28", () => {
      const result = erfc(Type.float(30.0));

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("negative float at most -28", () => {
      const result = erfc(Type.float(-30.0));

      assert.deepStrictEqual(result, Type.float(2.0));
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => erfc(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => erfc(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        erfc(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("erfc", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer too big for a float", () => {
      let caught;

      try {
        erfc(Type.integer(2n ** 1100n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("erfc", Type.list([Type.integer(2n ** 1100n)])),
      ]);
    });
  });

  describe("exp/1", () => {
    const exp = Erlang_Math["exp/1"];

    it("positive float", () => {
      const number = Type.float(2.0);

      const result = exp(number);
      const expected = Type.float(7.38905609893065);

      assert.deepStrictEqual(result, expected);
    });

    it("negative float", () => {
      const number = Type.float(-2.0);

      const result = exp(number);
      const expected = Type.float(0.1353352832366127);

      assert.deepStrictEqual(result, expected);
    });

    it("one float", () => {
      const number = Type.float(1.0);

      const result = exp(number);
      const expected = Type.float(2.718281828459045);

      assert.deepStrictEqual(result, expected);
    });

    it("unsigned zero float", () => {
      const number = Type.float(0.0);

      const result = exp(number);
      const expected = Type.float(1.0);

      assert.deepStrictEqual(result, expected);
    });

    it("positive zero float", () => {
      const number = Type.float(+0.0);

      const result = exp(number);
      const expected = Type.float(1.0);

      assert.deepStrictEqual(result, expected);
    });

    it("negative zero float", () => {
      const number = Type.float(-0.0);

      const result = exp(number);
      const expected = Type.float(1.0);

      assert.deepStrictEqual(result, expected);
    });

    it("positive integer", () => {
      const number = Type.integer(2);

      const result = exp(number);
      const expected = Type.float(7.38905609893065);

      assert.deepStrictEqual(result, expected);
    });

    it("negative integer", () => {
      const number = Type.integer(-2);

      const result = exp(number);
      const expected = Type.float(0.1353352832366127);

      assert.deepStrictEqual(result, expected);
    });

    it("one integer", () => {
      const number = Type.integer(1);

      const result = exp(number);
      const expected = Type.float(2.718281828459045);

      assert.deepStrictEqual(result, expected);
    });

    it("zero integer", () => {
      const number = Type.integer(0);

      const result = exp(number);
      const expected = Type.float(1.0);

      assert.deepStrictEqual(result, expected);
    });

    it("integer below Number.MIN_SAFE_INTEGER", () => {
      // Number.MIN_SAFE_INTEGER = -9_007_199_254_740_991
      const number = Type.integer(-9007199254740992n);

      const result = exp(number);
      const expected = Type.float(0.0);

      assert.deepStrictEqual(result, expected);
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => exp(Type.integer(-(2n ** 1100n))),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    // The overflow threshold is ln(Number.MAX_VALUE) ≈ 709.782712893384
    it("largest float before overflow", () => {
      const number = Type.float(709.782);

      const result = exp(number);
      const expected = Type.float(1.7964120280206387e308);

      assert.deepStrictEqual(result, expected);
    });

    // The overflow threshold is ln(Number.MAX_VALUE) ≈ 709.782712893384
    it("smallest float that overflows", () => {
      assertBoxedError(
        () => exp(Type.float(709.783)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => exp(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        exp(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("exp", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an overflow", () => {
      let caught;

      try {
        exp(Type.float(709.783));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("exp", Type.list([Type.float(709.783)])),
      ]);
    });
  });

  describe("floor/1", () => {
    const testedFun = Erlang_Math["floor/1"];

    it("rounds positive float with fractional part down", () => {
      const result = testedFun(Type.float(1.23));

      assert.deepStrictEqual(result, Type.float(1.0));
    });

    it("rounds negative float with fractional part down", () => {
      const result = testedFun(Type.float(-1.23));

      assert.deepStrictEqual(result, Type.float(-2.0));
    });

    it("keeps positive float without fractional part unchanged", () => {
      const result = testedFun(Type.float(1.0));

      assert.deepStrictEqual(result, Type.float(1.0));
    });

    it("keeps negative float without fractional part unchanged", () => {
      const result = testedFun(Type.float(-1.0));

      assert.deepStrictEqual(result, Type.float(-1.0));
    });

    it("keeps signed negative zero float unchanged", () => {
      const result = testedFun(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("keeps signed positive zero float unchanged", () => {
      const result = testedFun(Type.float(+0.0));

      assert.deepStrictEqual(result, Type.float(+0.0));
    });

    it("keeps unsigned zero float unchanged", () => {
      const result = testedFun(Type.float(0.0));

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("converts positive integer to float", () => {
      const result = testedFun(Type.integer(1));

      assert.deepStrictEqual(result, Type.float(1.0));
    });

    it("converts negative integer to float", () => {
      const result = testedFun(Type.integer(-1));

      assert.deepStrictEqual(result, Type.float(-1.0));
    });

    it("converts zero integer to float", () => {
      const result = testedFun(Type.integer(0));

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("converts an integer of 2^64 or more the way the BEAM does", () => {
      const n = Type.integer((1n << 120n) + (1n << 67n) + 1n);

      assert.deepStrictEqual(testedFun(n), Type.float(1.3292279957849162e36));
    });

    it("raises ArithmeticError if the integer is too big for a float", () => {
      assertBoxedError(
        () => testedFun(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("raises ArgumentError if the argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("floor", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer too big for a float", () => {
      let caught;

      try {
        testedFun(Type.integer(2n ** 1100n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("floor", Type.list([Type.integer(2n ** 1100n)])),
      ]);
    });
  });

  describe("fmod/2", () => {
    const fmod = Erlang_Math["fmod/2"];

    it("floats", () => {
      const result = fmod(Type.float(5.5), Type.float(2.0));

      assert.deepStrictEqual(result, Type.float(1.5));
    });

    it("integers", () => {
      const result = fmod(Type.integer(7), Type.integer(3));

      assert.deepStrictEqual(result, Type.float(1.0));
    });

    it("negative dividend", () => {
      const result = fmod(Type.float(-5.5), Type.integer(2));

      assert.deepStrictEqual(result, Type.float(-1.5));
    });

    it("zero integer dividend", () => {
      const result = fmod(Type.integer(0), Type.integer(3));

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("negative zero float dividend", () => {
      const result = fmod(Type.float(-0.0), Type.integer(3));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("zero divisor", () => {
      for (const zero of [Type.integer(0), Type.float(0.0), Type.float(-0.0)]) {
        assertBoxedError(
          () => fmod(Type.integer(5), zero),
          "ArithmeticError",
          "bad argument in arithmetic expression",
        );
      }
    });

    it("first argument is an integer too big for a float", () => {
      assertBoxedError(
        () => fmod(Type.integer(2n ** 1100n), Type.integer(3)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("second argument is an integer too big for a float", () => {
      assertBoxedError(
        () => fmod(Type.integer(3), Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("first argument is not a number", () => {
      assertBoxedError(
        () => fmod(Type.atom("abc"), Type.integer(3)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("second argument is not a number", () => {
      assertBoxedError(
        () => fmod(Type.integer(5), Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a number"),
      );
    });

    it("first argument is an integer too big for a float and the second is not a number", () => {
      assertBoxedError(
        () => fmod(Type.integer(2n ** 1100n), Type.atom("abc")),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        fmod(Type.atom("abc"), Type.integer(3));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("fmod", Type.list([Type.atom("abc"), Type.integer(3)])),
      ]);
    });

    it("error frame carries args and error_info for a zero divisor", () => {
      let caught;

      try {
        fmod(Type.integer(5), Type.integer(0));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("fmod", Type.list([Type.integer(5), Type.integer(0)])),
      ]);
    });
  });

  describe("log/1", () => {
    const log = Erlang_Math["log/1"];

    it("positive float", () => {
      const number = Type.float(2.0);

      const result = log(number);
      const expected = Type.float(0.6931471805599453);

      assert.deepStrictEqual(result, expected);
    });

    it("one float", () => {
      const number = Type.float(1.0);

      const result = log(number);
      const expected = Type.float(0.0);

      assert.deepStrictEqual(result, expected);
    });

    it("Euler's number float", () => {
      const number = Type.float(2.718281828459045);

      const result = log(number);
      const expected = Type.float(1.0);

      assert.deepStrictEqual(result, expected);
    });

    it("positive integer", () => {
      const number = Type.integer(2);

      const result = log(number);
      const expected = Type.float(0.6931471805599453);

      assert.deepStrictEqual(result, expected);
    });

    it("one integer", () => {
      const number = Type.integer(1);

      const result = log(number);
      const expected = Type.float(0.0);

      assert.deepStrictEqual(result, expected);
    });

    it("integer above Number.MAX_SAFE_INTEGER", () => {
      // Number.MAX_SAFE_INTEGER = 9_007_199_254_740_991
      const number = Type.integer(9_007_199_254_740_992n);

      const result = log(number);
      const expected = Type.float(36.7368005696771);

      assert.deepStrictEqual(result, expected);
    });

    it("converts an integer of 2^64 or more the way the BEAM does", () => {
      // Rounding at each 64-bit digit, as Erlang/OTP did before 29.1,
      // gives the neighbouring float, 1.622592768292146e32.
      const number = Type.integer(162259276829214606385075164545025n);

      const result = log(number);
      const expected = log(Type.float(1.6225927682921462e32));

      assert.deepStrictEqual(result, expected);
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => log(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("negative float", () => {
      assertBoxedError(
        () => log(Type.float(-2.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("unsigned zero float", () => {
      assertBoxedError(
        () => log(Type.float(0.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("positive signed zero float", () => {
      assertBoxedError(
        () => log(Type.float(+0.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("negative signed zero float", () => {
      assertBoxedError(
        () => log(Type.float(-0.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("negative integer", () => {
      assertBoxedError(
        () => log(Type.integer(-2)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("integer below Number.MIN_SAFE_INTEGER", () => {
      // Number.MIN_SAFE_INTEGER = -9_007_199_254_740_991
      assertBoxedError(
        () => log(Type.integer(-9_007_199_254_740_992n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("zero integer", () => {
      assertBoxedError(
        () => log(Type.integer(0)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => log(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        log(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("log", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for a non-positive number", () => {
      let caught;

      try {
        log(Type.integer(0));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("log", Type.list([Type.integer(0)])),
      ]);
    });
  });

  describe("log10/1", () => {
    const log10 = Erlang_Math["log10/1"];

    it("float", () => {
      const result = log10(Type.float(100.0));

      assert.deepStrictEqual(result, Type.float(2.0));
    });

    it("integer", () => {
      const result = log10(Type.integer(1000));

      assert.deepStrictEqual(result, Type.float(3.0));
    });

    it("zero", () => {
      for (const zero of [Type.integer(0), Type.float(0.0), Type.float(-0.0)]) {
        assertBoxedError(
          () => log10(zero),
          "ArithmeticError",
          "bad argument in arithmetic expression",
        );
      }
    });

    it("negative float", () => {
      assertBoxedError(
        () => log10(Type.float(-2.5)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("negative integer", () => {
      assertBoxedError(
        () => log10(Type.integer(-8)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => log10(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => log10(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        log10(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("log10", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for zero", () => {
      let caught;

      try {
        log10(Type.integer(0));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("log10", Type.list([Type.integer(0)])),
      ]);
    });
  });

  describe("log2/1", () => {
    const log2 = Erlang_Math["log2/1"];

    it("float", () => {
      const result = log2(Type.float(0.25));

      assert.deepStrictEqual(result, Type.float(-2.0));
    });

    it("integer", () => {
      const result = log2(Type.integer(8));

      assert.deepStrictEqual(result, Type.float(3.0));
    });

    it("zero", () => {
      for (const zero of [Type.integer(0), Type.float(0.0), Type.float(-0.0)]) {
        assertBoxedError(
          () => log2(zero),
          "ArithmeticError",
          "bad argument in arithmetic expression",
        );
      }
    });

    it("negative float", () => {
      assertBoxedError(
        () => log2(Type.float(-2.5)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("negative integer", () => {
      assertBoxedError(
        () => log2(Type.integer(-8)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => log2(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => log2(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        log2(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("log2", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for zero", () => {
      let caught;

      try {
        log2(Type.integer(0));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("log2", Type.list([Type.integer(0)])),
      ]);
    });
  });

  describe("pi/0", () => {
    it("returns the ratio of a circle's circumference to its diameter", () => {
      const result = Erlang_Math["pi/0"]();

      assert.deepStrictEqual(result, Type.float(3.141592653589793));
    });
  });

  describe("pow/2", () => {
    const testedFun = Erlang_Math["pow/2"];

    it("returns base integer value raised to exponent integer value", () => {
      const result = testedFun(Type.integer(7), Type.integer(3));

      assert.deepStrictEqual(result, Type.float(343.0));
    });

    it("returns base integer value raised to exponent float value", () => {
      const result = testedFun(Type.integer(4), Type.float(0.5));

      assert.deepStrictEqual(result, Type.float(2.0));
    });

    it("returns base float value raised to exponent integer value", () => {
      const result = testedFun(Type.float(2.5), Type.integer(2));

      assert.deepStrictEqual(result, Type.float(6.25));
    });

    it("returns base float value raised to exponent float value", () => {
      const result = testedFun(Type.float(9.0), Type.float(0.5));

      assert.deepStrictEqual(result, Type.float(3.0));
    });

    it("returns negative base integer value raised to integer exponent", () => {
      const result = testedFun(Type.integer(-2), Type.integer(3));

      assert.deepStrictEqual(result, Type.float(-8.0));
    });

    it("returns negative base integer value raised to float exponent with no fractional part", () => {
      const result = testedFun(Type.integer(-2), Type.float(3.0));

      assert.deepStrictEqual(result, Type.float(-8.0));
    });

    it("returns negative base float value raised to integer exponent", () => {
      const result = testedFun(Type.float(-2.5), Type.integer(2));

      assert.deepStrictEqual(result, Type.float(6.25));
    });

    it("returns base value raised to zero exponent", () => {
      const result = testedFun(Type.integer(7), Type.integer(0));

      assert.deepStrictEqual(result, Type.float(1.0));
    });

    it("returns zero base raised to zero exponent", () => {
      const result = testedFun(Type.integer(0), Type.integer(0));

      assert.deepStrictEqual(result, Type.float(1.0));
    });

    it("returns zero base raised to positive exponent", () => {
      const result = testedFun(Type.integer(0), Type.integer(5));

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("returns base value raised to negative integer exponent", () => {
      const result = testedFun(Type.integer(2), Type.integer(-3));

      assert.deepStrictEqual(result, Type.float(0.125));
    });

    it("returns base value raised to negative float exponent", () => {
      const result = testedFun(Type.integer(4), Type.float(-0.5));

      assert.deepStrictEqual(result, Type.float(0.5));
    });

    it("returns zero if the result underflows", () => {
      const result = testedFun(Type.float(1.0e-300), Type.integer(300));

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("converts an integer base of 2^64 or more the way the BEAM does", () => {
      const n = Type.integer((1n << 120n) + (1n << 67n) + 1n);

      assert.deepStrictEqual(
        testedFun(n, Type.integer(1)),
        Type.float(1.3292279957849162e36),
      );
    });

    it("raises ArgumentError if the first argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc"), Type.integer(3)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("raises ArgumentError if the second argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.integer(7), Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a number"),
      );
    });

    it("raises ArithmeticError if the base is less than zero and exponent has a fractional part", () => {
      assertBoxedError(
        () => testedFun(Type.integer(-7), Type.float(0.5)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("raises ArithmeticError if the base is zero and the exponent is negative", () => {
      assertBoxedError(
        () => testedFun(Type.integer(0), Type.integer(-1)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("raises ArithmeticError if the result overflows", () => {
      assertBoxedError(
        () => testedFun(Type.float(1.0e300), Type.integer(2)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("raises ArithmeticError if an integer is too big for a float", () => {
      assertBoxedError(
        () => testedFun(Type.integer(2n ** 1100n), Type.integer(0)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("raises ArithmeticError if the exponent is an integer too big for a float", () => {
      assertBoxedError(
        () => testedFun(Type.float(0.5), Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("raises ArithmeticError if the first argument is an integer too big for a float and the second is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.integer(2n ** 1100n), Type.atom("abc")),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(Type.atom("abc"), Type.integer(3));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("pow", Type.list([Type.atom("abc"), Type.integer(3)])),
      ]);
    });

    it("error frame carries args and error_info for a fractional exponent with negative base", () => {
      let caught;

      try {
        testedFun(Type.integer(-7), Type.float(0.5));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("pow", Type.list([Type.integer(-7), Type.float(0.5)])),
      ]);
    });

    it("error frame carries args and error_info for an overflow", () => {
      let caught;

      try {
        testedFun(Type.float(1.0e300), Type.integer(2));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame(
          "pow",
          Type.list([Type.float(1.0e300), Type.integer(2)]),
        ),
      ]);
    });

    it("lists all invalid arguments in the message", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc"), Type.atom("def")),
        "ArgumentError",
        "errors were found at the given arguments:\n\n  * 1st argument: not a number\n  * 2nd argument: not a number\n",
      );
    });
  });

  describe("sin/1", () => {
    const sin = Erlang_Math["sin/1"];

    it("float", () => {
      const result = sin(Type.float(0.5));

      assert.deepStrictEqual(result, Type.float(0.479425538604203));
    });

    it("integer", () => {
      const result = sin(Type.integer(2));

      assert.deepStrictEqual(result, Type.float(0.9092974268256817));
    });

    it("negative zero float", () => {
      const result = sin(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => sin(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => sin(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        sin(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("sin", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer too big for a float", () => {
      let caught;

      try {
        sin(Type.integer(2n ** 1100n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("sin", Type.list([Type.integer(2n ** 1100n)])),
      ]);
    });
  });

  describe("sinh/1", () => {
    const sinh = Erlang_Math["sinh/1"];

    it("float", () => {
      const result = sinh(Type.float(0.5));

      assert.deepStrictEqual(result, Type.float(0.5210953054937474));
    });

    it("integer", () => {
      const result = sinh(Type.integer(1));

      assert.deepStrictEqual(result, Type.float(1.1752011936438014));
    });

    it("negative zero float", () => {
      const result = sinh(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("result too big for a float", () => {
      assertBoxedError(
        () => sinh(Type.float(1000.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => sinh(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => sinh(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        sinh(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("sinh", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for a result too big for a float", () => {
      let caught;

      try {
        sinh(Type.integer(1000));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("sinh", Type.list([Type.integer(1000)])),
      ]);
    });
  });

  describe("sqrt/1", () => {
    const sqrt = Erlang_Math["sqrt/1"];

    it("float", () => {
      const result = sqrt(Type.float(2.25));

      assert.deepStrictEqual(result, Type.float(1.5));
    });

    it("integer", () => {
      const result = sqrt(Type.integer(9));

      assert.deepStrictEqual(result, Type.float(3.0));
    });

    it("negative zero float", () => {
      const result = sqrt(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("negative float", () => {
      assertBoxedError(
        () => sqrt(Type.float(-2.25)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("negative integer", () => {
      assertBoxedError(
        () => sqrt(Type.integer(-9)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => sqrt(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => sqrt(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        sqrt(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("sqrt", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for a negative number", () => {
      let caught;

      try {
        sqrt(Type.integer(-9));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("sqrt", Type.list([Type.integer(-9)])),
      ]);
    });
  });

  describe("tan/1", () => {
    const tan = Erlang_Math["tan/1"];

    it("float", () => {
      const result = tan(Type.float(0.5));

      assert.deepStrictEqual(result, Type.float(0.5463024898437905));
    });

    it("integer", () => {
      const result = tan(Type.integer(2));

      assert.deepStrictEqual(result, Type.float(-2.185039863261519));
    });

    it("negative zero float", () => {
      const result = tan(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => tan(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => tan(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        tan(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("tan", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer too big for a float", () => {
      let caught;

      try {
        tan(Type.integer(2n ** 1100n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("tan", Type.list([Type.integer(2n ** 1100n)])),
      ]);
    });
  });

  describe("tanh/1", () => {
    const tanh = Erlang_Math["tanh/1"];

    it("float", () => {
      const result = tanh(Type.float(0.5));

      assert.deepStrictEqual(result, Type.float(0.46211715726000974));
    });

    it("integer", () => {
      const result = tanh(Type.integer(1));

      assert.deepStrictEqual(result, Type.float(0.7615941559557649));
    });

    it("negative zero float", () => {
      const result = tanh(Type.float(-0.0));

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("integer too big for a float", () => {
      assertBoxedError(
        () => tanh(Type.integer(2n ** 1100n)),
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );
    });

    it("non-number argument", () => {
      assertBoxedError(
        () => tanh(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        tanh(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("tanh", Type.list([Type.atom("abc")])),
      ]);
    });

    it("error frame carries args and error_info for an integer too big for a float", () => {
      let caught;

      try {
        tanh(Type.integer(2n ** 1100n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mathErrorFrame("tanh", Type.list([Type.integer(2n ** 1100n)])),
      ]);
    });
  });

  describe("tau/0", () => {
    it("returns the ratio of a circle's circumference to its radius", () => {
      const result = Erlang_Math["tau/0"]();

      assert.deepStrictEqual(result, Type.float(6.283185307179586));
    });
  });
});
