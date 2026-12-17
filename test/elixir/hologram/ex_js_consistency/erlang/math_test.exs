defmodule Hologram.ExJsConsistency.Erlang.MathTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/math_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "acos/1" do
    test "float" do
      number = wrap_term(0.25)
      assert :math.acos(number) == 1.318116071652818
    end

    test "integer" do
      number = wrap_term(-1)
      assert :math.acos(number) == 3.141592653589793
    end

    test "float outside [-1, 1]" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :acos, [1.5]}
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :acos, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :acos, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.acos(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :acos, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer outside [-1, 1]" do
      top_frame =
        try do
          :math.acos(2)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :acos, [2], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "acosh/1" do
    test "float" do
      number = wrap_term(1.5)
      assert :math.acosh(number) == 0.9624236501192069
    end

    test "integer" do
      number = wrap_term(5)
      assert :math.acosh(number) == 2.2924316695611777
    end

    test "float below 1" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :acosh, [0.5]}
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :acosh, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :acosh, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.acosh(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :acosh, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer below 1" do
      top_frame =
        try do
          :math.acosh(0)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :acosh, [0], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "asin/1" do
    test "float" do
      number = wrap_term(0.25)
      assert :math.asin(number) == 0.25268025514207865
    end

    test "integer" do
      number = wrap_term(1)
      assert :math.asin(number) == 1.5707963267948966
    end

    test "negative zero float" do
      number = wrap_term(-0.0)
      assert :math.asin(number) === -0.0
    end

    test "float outside [-1, 1]" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :asin, [1.5]}
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :asin, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :asin, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.asin(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :asin, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer outside [-1, 1]" do
      top_frame =
        try do
          :math.asin(2)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :asin, [2], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "asinh/1" do
    test "float" do
      number = wrap_term(0.5)
      assert :math.asinh(number) == 0.48121182505960347
    end

    test "integer" do
      number = wrap_term(1)
      assert :math.asinh(number) == 0.881373587019543
    end

    test "negative zero float" do
      number = wrap_term(-0.0)
      assert :math.asinh(number) === -0.0
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :asinh, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :asinh, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.asinh(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :asinh, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer too big for a float" do
      number = Integer.pow(2, 1100)

      top_frame =
        try do
          :math.asinh(number)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :asinh, [number], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "atan/1" do
    test "float" do
      number = wrap_term(0.25)
      assert :math.atan(number) == 0.24497866312686414
    end

    test "integer" do
      number = wrap_term(3)
      assert :math.atan(number) == 1.2490457723982544
    end

    test "negative zero float" do
      number = wrap_term(-0.0)
      assert :math.atan(number) === -0.0
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :atan, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :atan, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.atan(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :atan, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer too big for a float" do
      number = Integer.pow(2, 1100)

      top_frame =
        try do
          :math.atan(number)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :atan, [number], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "atan2/2" do
    test "floats" do
      y = wrap_term(0.5)
      assert :math.atan2(y, 0.25) == 1.1071487177940904
    end

    test "integers" do
      y = wrap_term(3)
      assert :math.atan2(y, 2) == 0.982793723247329
    end

    test "negative zero float" do
      y = wrap_term(-0.0)
      assert :math.atan2(y, 1.0) === -0.0
    end

    test "zero integers" do
      y = wrap_term(0)
      assert :math.atan2(y, 0) === 0.0
    end

    test "negative zero float and negative integer" do
      y = wrap_term(-0.0)
      assert :math.atan2(y, -1) == -3.141592653589793
    end

    test "first argument is an integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :atan2, [Integer.pow(2, 1100), 1]}
    end

    test "second argument is an integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :atan2, [1, Integer.pow(2, 1100)]}
    end

    test "first argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :atan2, [:abc, 1]}
    end

    test "second argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a number"),
                   {:math, :atan2, [1, :abc]}
    end

    test "first argument is an integer too big for a float and the second is not a number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :atan2, [Integer.pow(2, 1100), :abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.atan2(:abc, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :atan2, [:abc, 1], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer too big for a float" do
      number = Integer.pow(2, 1100)

      top_frame =
        try do
          :math.atan2(1, number)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:math, :atan2, [1, number], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "atanh/1" do
    test "float" do
      number = wrap_term(0.75)
      assert :math.atanh(number) == 0.9729550745276566
    end

    test "integer" do
      number = wrap_term(0)
      assert :math.atanh(number) === 0.0
    end

    test "negative zero float" do
      number = wrap_term(-0.0)
      assert :math.atanh(number) === -0.0
    end

    test "float outside [-1, 1]" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :atanh, [1.5]}
    end

    test "float 1.0" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :atanh, [1.0]}
    end

    test "float -1.0" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :atanh, [-1.0]}
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :atanh, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :atanh, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.atanh(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :atanh, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for integer 1" do
      top_frame =
        try do
          :math.atanh(1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :atanh, [1], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "ceil/1" do
    test "rounds positive float with fractional part up" do
      assert :math.ceil(1.23) == 2.0
    end

    test "rounds negative float with fractional part up toward zero" do
      assert :math.ceil(-1.23) == -1.0
    end

    test "keeps positive float without fractional part unchanged" do
      assert :math.ceil(1.0) == 1.0
    end

    test "keeps negative float without fractional part unchanged" do
      assert :math.ceil(-1.0) == -1.0
    end

    test "keeps signed negative zero float unchanged" do
      assert :math.ceil(-0.0) == -0.0
    end

    test "keeps signed positive zero float unchanged" do
      assert :math.ceil(+0.0) == +0.0
    end

    test "keeps unsigned zero float unchanged" do
      assert :math.ceil(0.0) == 0.0
    end

    test "converts positive integer to float" do
      assert :math.ceil(1) == 1.0
    end

    test "converts negative integer to float" do
      assert :math.ceil(-1) == -1.0
    end

    test "converts zero integer to float" do
      assert :math.ceil(0) == 0.0
    end

    test "converts an integer of 2^64 or more the way the BEAM does" do
      n = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert :math.ceil(n) === 1.329_227_995_784_916_2e36
    end

    test "raises ArithmeticError if the integer is too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :ceil, [Integer.pow(2, 1100)]}
    end

    test "raises ArgumentError if the argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :ceil, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.ceil(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :ceil, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer too big for a float" do
      number = Integer.pow(2, 1100)

      top_frame =
        try do
          :math.ceil(number)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :ceil, [number], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "cos/1" do
    test "float" do
      number = wrap_term(0.5)
      assert :math.cos(number) == 0.8775825618903728
    end

    test "integer" do
      number = wrap_term(2)
      assert :math.cos(number) == -0.4161468365471424
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :cos, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :cos, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.cos(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :cos, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer too big for a float" do
      number = Integer.pow(2, 1100)

      top_frame =
        try do
          :math.cos(number)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :cos, [number], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "cosh/1" do
    test "float" do
      number = wrap_term(0.5)
      assert :math.cosh(number) == 1.1276259652063807
    end

    test "integer" do
      number = wrap_term(1)
      assert :math.cosh(number) == 1.5430806348152437
    end

    test "result too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :cosh, [1000.0]}
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :cosh, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :cosh, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.cosh(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :cosh, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for a result too big for a float" do
      top_frame =
        try do
          :math.cosh(1000)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :cosh, [1000], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "erf/1" do
    test "float" do
      number = wrap_term(0.5)
      assert :math.erf(number) == 0.5204998778130465
    end

    test "integer" do
      number = wrap_term(2)
      assert :math.erf(number) == 0.9953222650189527
    end

    test "negative zero float" do
      number = wrap_term(-0.0)
      assert :math.erf(number) === -0.0
    end

    test "float below 2^-28" do
      number = wrap_term(3.0e-9)
      assert :math.erf(number) == 3.3851375012865378e-9
    end

    test "float in the subnormal range" do
      number = wrap_term(1.0e-310)
      assert :math.erf(number) == 1.1283791670955e-310
    end

    test "positive float in [0.84375, 1.25)" do
      number = wrap_term(1.1)
      assert :math.erf(number) == 0.8802050695740817
    end

    test "negative float in [0.84375, 1.25)" do
      number = wrap_term(-1.1)
      assert :math.erf(number) == -0.8802050695740817
    end

    test "positive float in [1.25, 1/0.35)" do
      number = wrap_term(1.5)
      assert :math.erf(number) == 0.9661051464753108
    end

    test "negative float in [1.25, 1/0.35)" do
      number = wrap_term(-1.5)
      assert :math.erf(number) == -0.9661051464753108
    end

    test "positive float in [1/0.35, 6)" do
      number = wrap_term(4.0)
      assert :math.erf(number) == 0.9999999845827421
    end

    test "negative float in [1/0.35, 6)" do
      number = wrap_term(-4.0)
      assert :math.erf(number) == -0.9999999845827421
    end

    test "positive float at least 6" do
      number = wrap_term(6.0)
      assert :math.erf(number) == 1.0
    end

    test "negative float at least 6" do
      number = wrap_term(-6.0)
      assert :math.erf(number) == -1.0
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :erf, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :erf, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.erf(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :erf, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer too big for a float" do
      number = Integer.pow(2, 1100)

      top_frame =
        try do
          :math.erf(number)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :erf, [number], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "erfc/1" do
    test "float" do
      number = wrap_term(0.5)
      assert :math.erfc(number) == 0.4795001221869535
    end

    test "integer" do
      number = wrap_term(4)
      assert :math.erfc(number) == 1.541725790028002e-8
    end

    test "float below 2^-56" do
      number = wrap_term(1.0e-17)
      assert :math.erfc(number) == 1.0
    end

    test "positive float below 1/4" do
      number = wrap_term(0.0625)
      assert :math.erfc(number) == 0.9295680222776129
    end

    test "negative float above -0.84375" do
      number = wrap_term(-0.5)
      assert :math.erfc(number) == 1.5204998778130465
    end

    test "positive float in [0.84375, 1.25)" do
      number = wrap_term(0.875)
      assert :math.erfc(number) == 0.21592493894014034
    end

    test "negative float in [0.84375, 1.25)" do
      number = wrap_term(-0.875)
      assert :math.erfc(number) == 1.7840750610598597
    end

    test "positive float in [1.25, 1/0.35)" do
      number = wrap_term(1.5)
      assert :math.erfc(number) == 0.033894853524689274
    end

    test "negative float in [1.25, 1/0.35)" do
      number = wrap_term(-1.5)
      assert :math.erfc(number) == 1.9661051464753108
    end

    test "positive float in [1/0.35, 28)" do
      number = wrap_term(4.0)
      assert :math.erfc(number) == 1.541725790028002e-8
    end

    test "negative float in [1/0.35, 6)" do
      number = wrap_term(-4.0)
      assert :math.erfc(number) == 1.999999984582742
    end

    test "negative float below -6" do
      number = wrap_term(-10.0)
      assert :math.erfc(number) == 2.0
    end

    test "positive float at least 28" do
      number = wrap_term(30.0)
      assert :math.erfc(number) === 0.0
    end

    test "negative float at most -28" do
      number = wrap_term(-30.0)
      assert :math.erfc(number) == 2.0
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :erfc, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :erfc, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.erfc(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :erfc, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer too big for a float" do
      number = Integer.pow(2, 1100)

      top_frame =
        try do
          :math.erfc(number)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :erfc, [number], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "exp/1" do
    test "positive float" do
      number = 2.0

      result = :math.exp(number)
      expected = 7.38905609893065

      assert result == expected
    end

    test "negative float" do
      number = -2.0

      result = :math.exp(number)
      expected = 0.1353352832366127

      assert result == expected
    end

    test "one float" do
      number = 1.0

      result = :math.exp(number)
      expected = 2.718281828459045

      assert result == expected
    end

    test "unsigned zero float" do
      number = 0.0

      result = :math.exp(number)
      expected = 1.0

      assert result == expected
    end

    test "positive zero float" do
      number = +0.0

      result = :math.exp(number)
      expected = 1.0

      assert result == expected
    end

    test "negative zero float" do
      number = -0.0

      result = :math.exp(number)
      expected = 1.0

      assert result == expected
    end

    test "positive integer" do
      number = 2

      result = :math.exp(number)
      expected = 7.38905609893065

      assert result == expected
    end

    test "negative integer" do
      number = -2

      result = :math.exp(number)
      expected = 0.1353352832366127

      assert result == expected
    end

    test "one integer" do
      number = 1

      result = :math.exp(number)
      expected = 2.718281828459045

      assert result == expected
    end

    test "zero integer" do
      number = 0

      result = :math.exp(number)
      expected = 1.0

      assert result == expected
    end

    test "integer below Number.MIN_SAFE_INTEGER" do
      # Number.MIN_SAFE_INTEGER = -9_007_199_254_740_991
      number = -9_007_199_254_740_992

      result = :math.exp(number)
      expected = 0.0

      assert result == expected
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :exp, [-Integer.pow(2, 1100)]}
    end

    # The overflow threshold is ln(Number.MAX_VALUE) ≈ 709.782712893384
    test "largest float before overflow" do
      result = :math.exp(709.782)

      assert result == 1.796_412_028_020_638_7e308
    end

    # The overflow threshold is ln(Number.MAX_VALUE) ≈ 709.782712893384
    test "smallest float that overflows" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :exp, [709.783]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :exp, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.exp(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :exp, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an overflow" do
      top_frame =
        try do
          :math.exp(709.783)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :exp, [709.783], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "floor/1" do
    test "rounds positive float with fractional part down" do
      assert :math.floor(1.23) == 1.0
    end

    test "rounds negative float with fractional part down" do
      assert :math.floor(-1.23) == -2.0
    end

    test "keeps positive float without fractional part unchanged" do
      assert :math.floor(1.0) == 1.0
    end

    test "keeps negative float without fractional part unchanged" do
      assert :math.floor(-1.0) == -1.0
    end

    test "keeps signed negative zero float unchanged" do
      assert :math.floor(-0.0) == -0.0
    end

    test "keeps signed positive zero float unchanged" do
      assert :math.floor(+0.0) == +0.0
    end

    test "keeps unsigned zero float unchanged" do
      assert :math.floor(0.0) == 0.0
    end

    test "converts positive integer to float" do
      assert :math.floor(1) == 1.0
    end

    test "converts negative integer to float" do
      assert :math.floor(-1) == -1.0
    end

    test "converts zero integer to float" do
      assert :math.floor(0) == 0.0
    end

    test "converts an integer of 2^64 or more the way the BEAM does" do
      n = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert :math.floor(n) === 1.329_227_995_784_916_2e36
    end

    test "raises ArithmeticError if the integer is too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :floor, [Integer.pow(2, 1100)]}
    end

    test "raises ArgumentError if the argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :floor, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.floor(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :floor, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer too big for a float" do
      number = Integer.pow(2, 1100)

      top_frame =
        try do
          :math.floor(number)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :floor, [number], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "fmod/2" do
    test "floats" do
      dividend = wrap_term(5.5)
      assert :math.fmod(dividend, 2.0) == 1.5
    end

    test "integers" do
      dividend = wrap_term(7)
      assert :math.fmod(dividend, 3) == 1.0
    end

    test "negative dividend" do
      dividend = wrap_term(-5.5)
      assert :math.fmod(dividend, 2) == -1.5
    end

    test "zero integer dividend" do
      dividend = wrap_term(0)
      assert :math.fmod(dividend, 3) === 0.0
    end

    test "negative zero float dividend" do
      dividend = wrap_term(-0.0)
      assert :math.fmod(dividend, 3) === -0.0
    end

    test "zero divisor" do
      for zero <- [0, 0.0, -0.0] do
        assert_error ArithmeticError,
                     "bad argument in arithmetic expression",
                     {:math, :fmod, [5, zero]}
      end
    end

    test "first argument is an integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :fmod, [Integer.pow(2, 1100), 3]}
    end

    test "second argument is an integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :fmod, [3, Integer.pow(2, 1100)]}
    end

    test "first argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :fmod, [:abc, 3]}
    end

    test "second argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a number"),
                   {:math, :fmod, [5, :abc]}
    end

    test "first argument is an integer too big for a float and the second is not a number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :fmod, [Integer.pow(2, 1100), :abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.fmod(:abc, 3)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :fmod, [:abc, 3], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for a zero divisor" do
      divisor = wrap_term(0)

      top_frame =
        try do
          :math.fmod(5, divisor)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :fmod, [5, 0], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "log/1" do
    test "positive float" do
      number = 2.0

      result = :math.log(number)
      expected = 0.6931471805599453

      assert result == expected
    end

    test "one float" do
      number = 1.0

      result = :math.log(number)
      expected = 0.0

      assert result == expected
    end

    test "Euler's number float" do
      number = 2.718281828459045

      result = :math.log(number)
      expected = 1.0

      assert result == expected
    end

    test "positive integer" do
      number = 2

      result = :math.log(number)
      expected = 0.6931471805599453

      assert result == expected
    end

    test "one integer" do
      number = 1

      result = :math.log(number)
      expected = 0.0

      assert result == expected
    end

    test "integer above Number.MAX_SAFE_INTEGER" do
      # Number.MAX_SAFE_INTEGER = 9_007_199_254_740_991
      number = 9_007_199_254_740_992

      result = :math.log(number)
      expected = 36.7368005696771

      assert result == expected
    end

    test "converts an integer of 2^64 or more the way the BEAM does" do
      # Rounding at each 64-bit digit, as Erlang/OTP did before 29.1,
      # gives the neighbouring float, 1.622592768292146e32.
      number = 162_259_276_829_214_606_385_075_164_545_025

      result = :math.log(number)
      expected = :math.log(1.622_592_768_292_146_2e32)

      assert result === expected
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log, [Integer.pow(2, 1100)]}
    end

    test "negative float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log, [-2.0]}
    end

    test "unsigned zero float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log, [0.0]}
    end

    test "positive signed zero float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log, [+0.0]}
    end

    test "negative signed zero float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log, [-0.0]}
    end

    test "negative integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log, [-2]}
    end

    test "integer below Number.MIN_SAFE_INTEGER" do
      # Number.MIN_SAFE_INTEGER = -9_007_199_254_740_991
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log, [-9_007_199_254_740_992]}
    end

    test "zero integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log, [0]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :log, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.log(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :log, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for a non-positive number" do
      top_frame =
        try do
          :math.log(0)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :log, [0], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "log10/1" do
    test "float" do
      number = wrap_term(100.0)
      assert :math.log10(number) == 2.0
    end

    test "integer" do
      number = wrap_term(1000)
      assert :math.log10(number) == 3.0
    end

    test "zero" do
      for zero <- [0, 0.0, -0.0] do
        assert_error ArithmeticError,
                     "bad argument in arithmetic expression",
                     {:math, :log10, [zero]}
      end
    end

    test "negative float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log10, [-2.5]}
    end

    test "negative integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log10, [-8]}
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log10, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :log10, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.log10(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :log10, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for zero" do
      top_frame =
        try do
          :math.log10(0)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :log10, [0], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "log2/1" do
    test "float" do
      number = wrap_term(0.25)
      assert :math.log2(number) == -2.0
    end

    test "integer" do
      number = wrap_term(8)
      assert :math.log2(number) == 3.0
    end

    test "zero" do
      for zero <- [0, 0.0, -0.0] do
        assert_error ArithmeticError,
                     "bad argument in arithmetic expression",
                     {:math, :log2, [zero]}
      end
    end

    test "negative float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log2, [-2.5]}
    end

    test "negative integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log2, [-8]}
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :log2, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :log2, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.log2(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :log2, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for zero" do
      top_frame =
        try do
          :math.log2(0)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :log2, [0], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "pi/0" do
    test "returns the ratio of a circle's circumference to its diameter" do
      assert :math.pi() == 3.141592653589793
    end
  end

  describe "pow/2" do
    test "returns base integer value raised to exponent integer value" do
      assert :math.pow(7, 3) == 343.0
    end

    test "returns base integer value raised to exponent float value" do
      assert :math.pow(4, 0.5) == 2.0
    end

    test "returns base float value raised to exponent integer value" do
      assert :math.pow(2.5, 2) == 6.25
    end

    test "returns base float value raised to exponent float value" do
      assert :math.pow(9.0, 0.5) == 3.0
    end

    test "returns negative base integer value raised to integer exponent" do
      assert :math.pow(-2, 3) == -8.0
    end

    test "returns negative base integer value raised to float exponent with no fractional part" do
      assert :math.pow(-2, 3.0) == -8.0
    end

    test "returns negative base float value raised to integer exponent" do
      assert :math.pow(-2.5, 2) == 6.25
    end

    test "returns base value raised to zero exponent" do
      assert :math.pow(7, 0) == 1.0
    end

    test "returns zero base raised to zero exponent" do
      assert :math.pow(0, 0) == 1.0
    end

    test "returns zero base raised to positive exponent" do
      assert :math.pow(0, 5) == 0.0
    end

    test "returns base value raised to negative integer exponent" do
      assert :math.pow(2, -3) == 0.125
    end

    test "returns base value raised to negative float exponent" do
      assert :math.pow(4, -0.5) == 0.5
    end

    test "returns zero if the result underflows" do
      assert :math.pow(1.0e-300, 300) == 0.0
    end

    test "converts an integer base of 2^64 or more the way the BEAM does" do
      n = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert :math.pow(n, 1) === 1.329_227_995_784_916_2e36
    end

    test "raises ArgumentError if the first argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :pow, [:abc, 3]}
    end

    test "raises ArgumentError if the second argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a number"),
                   {:math, :pow, [7, :abc]}
    end

    test "raises ArithmeticError if the base is less than zero and exponent has a fractional part" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :pow, [-7, 0.5]}
    end

    test "raises ArithmeticError if the base is zero and the exponent is negative" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :pow, [0, -1]}
    end

    test "raises ArithmeticError if the result overflows" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :pow, [1.0e300, 2]}
    end

    test "raises ArithmeticError if an integer is too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :pow, [Integer.pow(2, 1100), 0]}
    end

    test "raises ArithmeticError if the exponent is an integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :pow, [0.5, Integer.pow(2, 1100)]}
    end

    test "raises ArithmeticError if the first argument is an integer too big for a float and the second is not a number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :pow, [Integer.pow(2, 1100), :abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.pow(:abc, 3)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :pow, [:abc, 3], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for a fractional exponent with negative base" do
      top_frame =
        try do
          :math.pow(-7, 0.5)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :pow, [-7, 0.5], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an overflow" do
      top_frame =
        try do
          :math.pow(1.0e300, 2)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :pow, [1.0e300, 2], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "lists all invalid arguments in the message" do
      expected_message = """
      errors were found at the given arguments:

        * 1st argument: not a number
        * 2nd argument: not a number
      """

      assert_error ArgumentError, expected_message, {:math, :pow, [:abc, :def]}
    end
  end

  describe "sin/1" do
    test "float" do
      number = wrap_term(0.5)
      assert :math.sin(number) == 0.479425538604203
    end

    test "integer" do
      number = wrap_term(2)
      assert :math.sin(number) == 0.9092974268256817
    end

    test "negative zero float" do
      number = wrap_term(-0.0)
      assert :math.sin(number) === -0.0
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :sin, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :sin, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.sin(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :sin, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer too big for a float" do
      number = Integer.pow(2, 1100)

      top_frame =
        try do
          :math.sin(number)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :sin, [number], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "sinh/1" do
    test "float" do
      number = wrap_term(0.5)
      assert :math.sinh(number) == 0.5210953054937474
    end

    test "integer" do
      number = wrap_term(1)
      assert :math.sinh(number) == 1.1752011936438014
    end

    test "negative zero float" do
      number = wrap_term(-0.0)
      assert :math.sinh(number) === -0.0
    end

    test "result too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :sinh, [1000.0]}
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :sinh, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :sinh, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.sinh(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :sinh, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for a result too big for a float" do
      top_frame =
        try do
          :math.sinh(1000)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :sinh, [1000], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "sqrt/1" do
    test "float" do
      number = wrap_term(2.25)
      assert :math.sqrt(number) == 1.5
    end

    test "integer" do
      number = wrap_term(9)
      assert :math.sqrt(number) == 3.0
    end

    test "negative zero float" do
      number = wrap_term(-0.0)
      assert :math.sqrt(number) === -0.0
    end

    test "negative float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :sqrt, [-2.25]}
    end

    test "negative integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :sqrt, [-9]}
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :sqrt, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :sqrt, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.sqrt(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :sqrt, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for a negative number" do
      top_frame =
        try do
          :math.sqrt(-9)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :sqrt, [-9], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "tan/1" do
    test "float" do
      number = wrap_term(0.5)
      assert :math.tan(number) == 0.5463024898437905
    end

    test "integer" do
      number = wrap_term(2)
      assert :math.tan(number) == -2.185039863261519
    end

    test "negative zero float" do
      number = wrap_term(-0.0)
      assert :math.tan(number) === -0.0
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :tan, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :tan, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.tan(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :tan, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer too big for a float" do
      number = Integer.pow(2, 1100)

      top_frame =
        try do
          :math.tan(number)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :tan, [number], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "tanh/1" do
    test "float" do
      number = wrap_term(0.5)
      assert :math.tanh(number) == 0.46211715726000974
    end

    test "integer" do
      number = wrap_term(1)
      assert :math.tanh(number) == 0.7615941559557649
    end

    test "negative zero float" do
      number = wrap_term(-0.0)
      assert :math.tanh(number) === -0.0
    end

    test "integer too big for a float" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression",
                   {:math, :tanh, [Integer.pow(2, 1100)]}
    end

    test "non-number argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:math, :tanh, [:abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :math.tanh(:abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :tanh, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an integer too big for a float" do
      number = Integer.pow(2, 1100)

      top_frame =
        try do
          :math.tanh(number)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:math, :tanh, [number], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "tau/0" do
    test "returns the ratio of a circle's circumference to its radius" do
      assert :math.tau() == 6.283185307179586
    end
  end
end
