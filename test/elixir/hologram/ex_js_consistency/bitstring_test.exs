defmodule Hologram.ExJsConsistency.BitstringTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/ex_js_consistency/bitstring_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true
  import Hologram.Commons.BitstringUtils, only: [to_bit_list: 1]

  @moduletag :consistency

  # The build_from_value/1 and build_from_value_with_*_*_modifier/1 helpers
  # enable to built bitstrings with specific value and modifier combinations,
  # which wouldn't compile otherwise. Values are passed through wrap_term/1 so the
  # Elixir 1.20+ type checker doesn't reject the deliberate type/modifier mismatches.

  defp build_from_value(value) do
    <<wrap_term(value)>>
  end

  defp build_from_value_with_binary_type_modifier(value) do
    <<wrap_term(value)::binary>>
  end

  defp build_from_value_with_binary_type_and_size_modifier(value, size) do
    <<wrap_term(value)::binary-size(size)>>
  end

  defp build_from_value_with_binary_type_and_unit_16_modifier(value) do
    <<wrap_term(value)::binary-unit(16)>>
  end

  defp build_from_value_with_bitstring_type_and_size_modifier(value, size) do
    <<wrap_term(value)::bitstring-size(size)>>
  end

  defp build_from_value_with_bitstring_type_modifier(value) do
    <<wrap_term(value)::bitstring>>
  end

  defp build_from_value_with_float_type_and_size_modifier(value, size) do
    <<wrap_term(value)::float-size(size)>>
  end

  defp build_from_value_with_float_type_modifier(value) do
    <<wrap_term(value)::float>>
  end

  defp build_from_value_with_integer_type_modifier(value) do
    <<wrap_term(value)::integer>>
  end

  defp build_from_value_with_signed_signedness_modifier(value) do
    <<wrap_term(value)::signed>>
  end

  defp build_from_value_with_size_modifier(value, size) do
    <<wrap_term(value)::size(size)>>
  end

  defp build_from_value_with_size_and_unit_modifier(value, size) do
    <<wrap_term(value)::size(size)-unit(2)>>
  end

  defp build_from_value_with_unsigned_signedness_modifier(value) do
    <<wrap_term(value)::unsigned>>
  end

  defp build_from_value_with_utf8_type_modifier(value) do
    <<wrap_term(value)::utf8>>
  end

  defp build_from_value_with_utf16_type_modifier(value) do
    <<wrap_term(value)::utf16>>
  end

  defp build_from_value_with_utf32_type_modifier(value) do
    <<wrap_term(value)::utf32>>
  end

  describe "number and structure of segments" do
    test "builds empty bitstring without segments" do
      assert to_bit_list(<<>>) == []
    end

    test "builds single-segment bitstring" do
      assert to_bit_list(<<1::1>>) == [1]
    end

    test "builds multiple-segment bitstring" do
      assert to_bit_list(<<1::1, 1::1>>) == [1, 1]
    end

    @tag server_only: "the Elixir compiler flattens nested segments"
    test "nested segments are flattened" do
      assert to_bit_list(<<0b11::2, <<0b10::2, 0b1::1, 0b10::2>>, 0b11::2>>) ==
               [1, 1, 1, 0, 1, 1, 0, 1, 1]
    end
  end

  describe "defaults" do
    test "for bitstring value" do
      assert to_bit_list(<<(<<1::1, 0::1, 1::1, 0::1>>)>>) == [1, 0, 1, 0]
    end

    test "for float value" do
      assert <<123.45>> == <<64, 94, 220, 204, 204, 204, 204, 205>>

      # 64 == 0b01000000
      # 94 == 0b01011110
      # 220 == 0b11011100
      # 204 == 0b11001100
      # 204 == 0b11001100
      # 204 == 0b11001100
      # 204 == 0b11001100
      # 205 == 0b11001101

      # Specified this way, because it's not possible to make the formatter ignore specific lines of code.
      bits =
        """
        [
          0, 1, 0, 0, 0, 0, 0, 0,
          0, 1, 0, 1, 1, 1, 1, 0,
          1, 1, 0, 1, 1, 1, 0, 0,
          1, 1, 0, 0, 1, 1, 0, 0,
          1, 1, 0, 0, 1, 1, 0, 0,
          1, 1, 0, 0, 1, 1, 0, 0,
          1, 1, 0, 0, 1, 1, 0, 0,
          1, 1, 0, 0, 1, 1, 0, 1
        ]
        """
        |> Code.eval_string()
        |> elem(0)

      assert to_bit_list(<<123.45>>) == bits
    end

    test "for positive integer value that fits in 8 bits" do
      # 170 == 0b10101010
      assert to_bit_list(<<170>>) == [1, 0, 1, 0, 1, 0, 1, 0]
    end

    test "for negative integer value that fits in 8 bits" do
      # -22 == 0b11101010
      # 234 == 0b11101010

      assert <<-22>> == <<234>>
      assert to_bit_list(<<-22>>) == [1, 1, 1, 0, 1, 0, 1, 0]
    end

    test "for positive integer value that fits in 12 bits" do
      # 4010 == 0b111110101010
      # 170 == 0b10101010

      assert <<4_010>> == <<170>>
      assert to_bit_list(<<4_010>>) == [1, 0, 1, 0, 1, 0, 1, 0]
    end

    test "for negative integer value that fits in 12 bits" do
      # -86 == 0b111110101010
      # 170 == 0b10101010

      assert <<-86>> == <<170>>
      assert to_bit_list(<<-86>>) == [1, 0, 1, 0, 1, 0, 1, 0]
    end

    test "for string value" do
      assert <<"全息图">> == <<229, 133, 168, 230, 129, 175, 229, 155, 190>>

      # 229 == 0b11100101
      # 133 == 0b10000101
      # 168 == 0b10101000
      # 230 == 0b11100110
      # 129 == 0b10000001
      # 175 == 0b10101111
      # 229 == 0b11100101
      # 155 == 0b10011011
      # 190 == 0b10111110

      # Specified this way, because it's not possible to make the formatter ignore specific lines of code.
      bits =
        """
        [
          1, 1, 1, 0, 0, 1, 0, 1,
          1, 0, 0, 0, 0, 1, 0, 1,
          1, 0, 1, 0, 1, 0, 0, 0,
          1, 1, 1, 0, 0, 1, 1, 0,
          1, 0, 0, 0, 0, 0, 0, 1,
          1, 0, 1, 0, 1, 1, 1, 1,
          1, 1, 1, 0, 0, 1, 0, 1,
          1, 0, 0, 1, 1, 0, 1, 1,
          1, 0, 1, 1, 1, 1, 1, 0
        ]
        """
        |> Code.eval_string()
        |> elem(0)

      assert to_bit_list(<<"全息图">>) == bits
    end
  end

  describe "binary type modifier" do
    test "with bitstring value when number of bits is divisible by 8" do
      assert to_bit_list(<<(<<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>)::binary>>) ==
               [1, 0, 1, 0, 1, 0, 1, 0]
    end

    test "with bitstring value when number of bits is not divisible by 8" do
      # 5 == 0b101

      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': the size of the value <<5::size(3)>> is not a multiple of the unit for the segment",
                   fn -> build_from_value_with_binary_type_modifier(<<1::1, 0::1, 1::1>>) end
    end

    test "with float value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': expected a binary but got: 123.45",
                   fn -> build_from_value_with_binary_type_modifier(123.45) end
    end

    test "with integer value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': expected a binary but got: 170",
                   fn -> build_from_value_with_binary_type_modifier(170) end
    end

    test "with atom value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': expected a binary but got: :a",
                   fn -> build_from_value_with_binary_type_modifier(:a) end
    end

    test "with bitstring value not a multiple of unit 16" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': the size of the value \"abc\" is not a multiple of the unit for the segment",
                   fn -> build_from_value_with_binary_type_and_unit_16_modifier("abc") end
    end

    test "with bitstring value shorter than the size" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': the value \"abc\" is shorter than the size of the segment",
                   fn -> build_from_value_with_binary_type_and_size_modifier("abc", 4) end
    end

    test "with string value" do
      # See the defaults test for string value.
      assert <<"全息图"::binary>> == <<"全息图">>
    end

    test "error frame carries the failure cause in its error_info" do
      top_frame =
        try do
          build_from_value_with_binary_type_modifier(170)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The construction runs inline in the enclosing function's body, so the
      # error_info decorates that function's own frame, whose location also
      # carries the file and line the client doesn't mirror.
      assert {_module, _function, _args_or_arity, location} = top_frame

      assert location[:error_info] == %{
               cause: {1, :binary, :type, 170},
               function: :format_bs_fail,
               module: :erl_erts_errors
             }
    end
  end

  describe "bitstring type modifier" do
    test "with bitstring value" do
      # See the defaults test for bitstring value.
      assert <<(<<1::1, 0::1, 1::1, 0::1>>)::bitstring>> == <<1::1, 0::1, 1::1, 0::1>>
    end

    test "with float value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': expected a binary but got: 123.45",
                   fn -> build_from_value_with_bitstring_type_modifier(123.45) end
    end

    test "with integer value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': expected a binary but got: 170",
                   fn -> build_from_value_with_bitstring_type_modifier(170) end
    end

    test "with atom value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': expected a binary but got: :a",
                   fn -> build_from_value_with_bitstring_type_modifier(:a) end
    end

    test "with bitstring value shorter than the size" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': the value \"abc\" is shorter than the size of the segment",
                   fn -> build_from_value_with_bitstring_type_and_size_modifier("abc", 32) end
    end

    test "with string value" do
      # See the defaults test for string value.
      assert <<"全息图"::bitstring>> == <<"全息图">>
    end
  end

  describe "float type modifier" do
    test "with bitstring value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': expected a float or an integer but got: <<5::size(3)>>",
                   fn -> build_from_value_with_float_type_modifier(<<1::1, 0::1, 1::1>>) end
    end

    test "with float value" do
      # See the defaults test for float value.
      assert <<123.45::float>> == <<123.45>>
    end

    test "with float value when size doesn't result in 16, 32 or 64" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 24",
                   fn -> build_from_value_with_float_type_and_size_modifier(123.45, 24) end
    end

    test "with float value when size is 8" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 8",
                   fn -> build_from_value_with_float_type_and_size_modifier(1.5, 8) end
    end

    test "with integer value when size is 8" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 8",
                   fn -> build_from_value_with_float_type_and_size_modifier(1, 8) end
    end

    test "with float value when size is 0" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 0",
                   fn -> build_from_value_with_float_type_and_size_modifier(1.5, 0) end
    end

    test "with integer value when size is 0" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 0",
                   fn -> build_from_value_with_float_type_and_size_modifier(1, 0) end
    end

    test "with atom value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': expected a float or an integer but got: :a",
                   fn -> build_from_value_with_float_type_modifier(:a) end
    end

    test "with list value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': expected a float or an integer but got: [1]",
                   fn -> build_from_value_with_float_type_modifier([1]) end
    end

    test "with tuple value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': expected a float or an integer but got: {1}",
                   fn -> build_from_value_with_float_type_modifier({1}) end
    end

    test "with string value in a later segment" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 2 of type 'float': expected a float or an integer but got: \"abc\"",
                   fn -> <<1, wrap_term("abc")::float>> end
    end

    test "with integer value" do
      assert <<1_234_567_890_123_456_789::float>> == <<1_234_567_890_123_456_789.0>>
      assert <<1_234_567_890_123_456_789.0>> == <<67, 177, 34, 16, 244, 125, 233, 129>>

      # 67 == 0b01000011
      # 177 == 0b10110001
      # 34 == 0b00100010
      # 16 == 0b00010000
      # 244 == 0b11110100
      # 125 == 0b01111101
      # 233 == 0b11101001
      # 129 == 0b10000001

      # Specified this way, because it's not possible to make the formatter ignore specific lines of code.
      bits =
        """
        [
          0, 1, 0, 0, 0, 0, 1, 1,
          1, 0, 1, 1, 0, 0, 0, 1,
          0, 0, 1, 0, 0, 0, 1, 0,
          0, 0, 0, 1, 0, 0, 0, 0,
          1, 1, 1, 1, 0, 1, 0, 0,
          0, 1, 1, 1, 1, 1, 0, 1,
          1, 1, 1, 0, 1, 0, 0, 1,
          1, 0, 0, 0, 0, 0, 0, 1
        ]
        """
        |> Code.eval_string()
        |> elem(0)

      assert to_bit_list(<<1_234_567_890_123_456_789::float>>) == bits
    end

    test "with integer variable value, 64-bit size" do
      assert build_from_value_with_float_type_and_size_modifier(1, 64) ==
               <<63, 240, 0, 0, 0, 0, 0, 0>>
    end

    test "with integer variable value, 32-bit size" do
      assert build_from_value_with_float_type_and_size_modifier(1, 32) == <<63, 128, 0, 0>>
    end

    test "with integer variable value, 16-bit size" do
      assert build_from_value_with_float_type_and_size_modifier(1, 16) == <<60, 0>>
    end

    test "with negative integer variable value" do
      assert build_from_value_with_float_type_and_size_modifier(-3, 64) ==
               <<192, 8, 0, 0, 0, 0, 0, 0>>
    end

    test "with positive integer value too big for a float" do
      big = Integer.pow(2, 1100)

      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': the value #{big} is outside the range expressible as a float",
                   fn -> build_from_value_with_float_type_modifier(big) end
    end

    test "with negative integer value too big for a float" do
      big = -Integer.pow(2, 1100)

      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': the value #{big} is outside the range expressible as a float",
                   fn -> build_from_value_with_float_type_modifier(big) end
    end

    test "with integer value too big for a float in a later segment" do
      big = Integer.pow(2, 1100)

      assert_error ArgumentError,
                   "construction of binary failed: segment 2 of type 'float': the value #{big} is outside the range expressible as a float",
                   fn -> <<1, wrap_term(big)::float>> end
    end

    # Boundary check, passes without the overflow fix: the integer fits a double, so the
    # segment gets infinity's bytes, like a float too big for 32 bits does.
    test "with integer value too big for 32 bits but not for a float" do
      assert build_from_value_with_float_type_and_size_modifier(Integer.pow(2, 200), 32) ==
               <<127, 128, 0, 0>>
    end

    test "with integer value of 2^64 or more, converted the way the BEAM does" do
      integer = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert build_from_value_with_float_type_modifier(integer) ==
               <<1.329_227_995_784_916_2e36::float>>

      assert build_from_value_with_float_type_modifier(integer) ==
               <<71, 112, 0, 0, 0, 0, 0, 1>>
    end

    test "with integer value of 2^64 or more in a 32-bit segment, converted the way the BEAM does" do
      assert build_from_value_with_float_type_and_size_modifier(
               151_115_736_459_027_918_356_481,
               32
             ) == <<102, 0, 0, 1>>
    end

    test "with positive integer value too big for 16 bits" do
      assert build_from_value_with_float_type_and_size_modifier(1_000_000_000, 16) == <<124, 0>>
    end

    test "with negative integer value too big for 16 bits" do
      assert build_from_value_with_float_type_and_size_modifier(-1_000_000_000, 16) == <<252, 0>>
    end

    test "with float value that rounds up past the 16-bit range" do
      assert build_from_value_with_float_type_and_size_modifier(65_520.0, 16) == <<124, 0>>
    end

    # Boundary check, passes without the overflow fix.
    test "with float value that rounds down to the largest 16-bit float" do
      assert build_from_value_with_float_type_and_size_modifier(65_519.0, 16) == <<123, 255>>
    end

    test "with string value consisting of a single ASCI character" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': expected a float or an integer but got: \"a\"",
                   fn -> build_from_value_with_float_type_modifier("a") end
    end

    test "with string value consisting of multiple ASCI characters" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'float': expected a float or an integer but got: \"abc\"",
                   fn -> build_from_value_with_float_type_modifier("abc") end
    end
  end

  describe "integer type modifier" do
    test "with bitstring value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: <<5::size(3)>>",
                   fn -> build_from_value_with_integer_type_modifier(<<1::1, 0::1, 1::1>>) end
    end

    test "with float value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: 123.45",
                   fn -> build_from_value_with_integer_type_modifier(123.45) end
    end

    test "with atom value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: :a",
                   fn -> build_from_value_with_integer_type_modifier(:a) end
    end

    test "with integer value" do
      # See the defaults test for integer value.
      assert <<170::integer>> == <<170>>
      assert <<-22::integer>> == <<-22>>
      assert <<4_010::integer>> == <<4_010>>
      assert <<-86::integer>> == <<-86>>
    end

    test "with string value consisting of a single ASCI character" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: \"a\"",
                   fn -> build_from_value_with_integer_type_modifier("a") end
    end

    test "with string value consisting of multiple ASCI characters" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: \"abc\"",
                   fn -> build_from_value_with_integer_type_modifier("abc") end
    end
  end

  # The BEAM checks sizes, utf8 and utf32 values, and the value types of unsized binary segments
  # after the first one while working out the binary's size, before it writes and checks anything
  # else.
  describe "several failing segments" do
    test "a later unsized binary segment's value type wins over an earlier value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 2 of type 'binary': expected a binary but got: :y",
                   fn -> <<wrap_term(1.5)::integer, wrap_term(:y)::binary>> end
    end

    test "a later size wins over an earlier value" do
      size = wrap_term(-8)

      assert_error ArgumentError,
                   "construction of binary failed: segment 2 of type 'integer': expected a non-negative integer as size but got: -8",
                   fn -> <<wrap_term(1.5)::integer, wrap_term(1)::integer-size(size)>> end
    end

    test "a later utf8 value wins over an earlier value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 2 of type 'utf8': expected a non-negative integer encodable as utf8 but got: :a",
                   fn -> <<wrap_term(1.5)::integer, wrap_term(:a)::utf8>> end
    end

    test "a later utf32 code point wins over an earlier value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 2 of type 'utf32': expected a non-negative integer encodable as utf32 but got: 55296",
                   fn -> <<wrap_term(1.5)::integer, wrap_term(0xD800)::utf32>> end
    end

    test "an earlier value wins over a later utf16 value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: 1.5",
                   fn -> <<wrap_term(1.5)::integer, wrap_term(:a)::utf16>> end
    end

    test "an earlier value wins over a later sized binary segment's value type" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: 1.5",
                   fn -> <<wrap_term(1.5)::integer, wrap_term(:y)::binary-size(1)>> end
    end

    test "an earlier value wins over a later binary value not a multiple of the unit" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: 1.5",
                   fn -> <<wrap_term(1.5)::integer, wrap_term(<<1::4>>)::binary>> end
    end

    test "an earlier value wins over a later unsupported float size" do
      float_size = wrap_term(8)

      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: 1.5",
                   fn -> <<wrap_term(1.5)::integer, wrap_term(1.0)::float-size(float_size)>> end
    end

    test "a later size wins over the value type of an unsized binary first segment" do
      size = wrap_term(-8)

      assert_error ArgumentError,
                   "construction of binary failed: segment 2 of type 'integer': expected a non-negative integer as size but got: -8",
                   fn -> <<wrap_term(:y)::binary, wrap_term(1)::integer-size(size)>> end
    end

    test "the value type of an unsized binary first segment wins over a later value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': expected a binary but got: :y",
                   fn -> <<wrap_term(:y)::binary, wrap_term(1.5)::integer>> end
    end

    test "an earlier failure found while sizing wins over a later one" do
      size = wrap_term(-8)

      assert_error ArgumentError,
                   "construction of binary failed: segment 2 of type 'binary': expected a binary but got: :y",
                   fn ->
                     <<wrap_term(1)::integer, wrap_term(:y)::binary,
                       wrap_term(1)::integer-size(size)>>
                   end
    end
  end

  describe "signed signedness modifier" do
    test "with bitstring value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: <<10::size(4)>>",
                   fn ->
                     build_from_value_with_signed_signedness_modifier(<<1::1, 0::1, 1::1, 0::1>>)
                   end
    end

    test "with float value" do
      assert <<123.45::signed>> == <<123.45>>
    end

    test "with integer value" do
      assert <<123::signed>> == <<123>>
    end

    test "with string value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: \"abc\"",
                   fn ->
                     build_from_value_with_signed_signedness_modifier("abc")
                   end
    end
  end

  describe "size modifier" do
    test "with bitstring value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: <<10::size(4)>>",
                   fn ->
                     build_from_value_with_size_modifier(<<1::1, 0::1, 1::1, 0::1>>, 3)
                   end
    end

    test "with float value when size * unit results in 16, 32 or 64" do
      # Use variable `size` to prevent compilation error in Elixir/OTP versions that don't support size 16.
      size = wrap_term(16)

      assert <<123.45::size(size)>> == <<87, 183>>

      # 87 == 0b01010111
      # 183 == 0b10110111

      # Specified this way, because it's not possible to make the formatter ignore specific lines of code.
      bits =
        """
        [
          0, 1, 0, 1, 0, 1, 1, 1,
          1, 0, 1, 1, 0, 1, 1, 1
        ]
        """
        |> Code.eval_string()
        |> elem(0)

      assert to_bit_list(<<123.45::size(size)>>) == bits
    end

    test "with float value when size * unit doesn't result in 16, 32 or 64" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: 123.45",
                   fn ->
                     build_from_value_with_size_modifier(123.45, 7)
                   end
    end

    test "with integer value" do
      # 183 == 0b10110111
      # 23 == 0b10111
      assert <<183::size(5)>> == <<23::size(5)>>
      assert to_bit_list(<<183::size(5)>>) == [1, 0, 1, 1, 1]
    end

    test "with string value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: \"abc\"",
                   fn ->
                     build_from_value_with_size_modifier("abc", 7)
                   end
    end

    test "with negative size" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected a non-negative integer as size but got: -8",
                   fn -> build_from_value_with_size_modifier(1, -8) end
    end

    test "with negative size on binary" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': expected a non-negative integer as size but got: -8",
                   fn -> build_from_value_with_binary_type_and_size_modifier("abc", -8) end
    end

    # The BEAM raises system_limit at these sizes before allocating anything, on both x86-64 and
    # arm64, so they can run here. With smaller sizes it can try to allocate the binary and crash
    # the VM, and where that starts differs between the two.
    test "with unit 1 size too large" do
      assert_error SystemLimitError,
                   "construction of binary failed: segment 1 of type 'integer': the size 576460752303423488 is too large",
                   fn -> build_from_value_with_size_modifier(1, Integer.pow(2, 59)) end
    end

    test "with unit 256 size too large" do
      value = wrap_term("abc")
      size = wrap_term(Integer.pow(2, 55))

      assert_error SystemLimitError,
                   "construction of binary failed: segment 1 of type 'binary': the size 36028797018963968 is too large",
                   fn -> <<value::binary-size(size)-unit(256)>> end
    end

    test "with size too large and a value of the wrong type" do
      assert_error SystemLimitError,
                   "construction of binary failed: segment 1 of type 'float': the size 576460752303423488 is too large",
                   fn ->
                     build_from_value_with_float_type_and_size_modifier(:a, Integer.pow(2, 59))
                   end
    end

    test "with size too large in a later segment" do
      size = wrap_term(Integer.pow(2, 59))

      assert_error SystemLimitError,
                   "construction of binary failed: segment 2 of type 'integer': the size 576460752303423488 is too large",
                   fn -> <<1, wrap_term(1)::size(size)>> end
    end
  end

  describe "unit modifier (with size modifier)" do
    test "with bitstring value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: <<170>>",
                   fn ->
                     # 170 == 0b10101010
                     build_from_value_with_size_and_unit_modifier(
                       <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>,
                       3
                     )
                   end
    end

    test "with float value when size * unit results in 16, 32 or 64" do
      # Use variable `size` to prevent compilation error.
      size = wrap_term(8)

      assert <<123.45::size(size)-unit(2)>> == <<87, 183>>

      # 87 == 0b01010111
      # 183 == 0b10110111

      # Specified this way, because it's not possible to make the formatter ignore specific lines of code.
      bits =
        """
        [
          0, 1, 0, 1, 0, 1, 1, 1,
          1, 0, 1, 1, 0, 1, 1, 1
        ]
        """
        |> Code.eval_string()
        |> elem(0)

      assert to_bit_list(<<123.45::size(size)-unit(2)>>) == bits
    end

    test "with float value when size * unit doesn't result in 16, 32 or 64" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: 123.45",
                   fn ->
                     build_from_value_with_size_and_unit_modifier(123.45, 7)
                   end
    end

    test "with integer value" do
      # 170 == 0b10101010
      # 42 == 0b101010
      assert <<170::size(3)-unit(2)>> == <<42::size(6)>>
      assert to_bit_list(<<170::size(3)-unit(2)>>) == [1, 0, 1, 0, 1, 0]
    end

    test "with string value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: \"abc\"",
                   fn ->
                     build_from_value_with_size_and_unit_modifier("abc", 7)
                   end
    end
  end

  describe "unsigned signedness modifier" do
    test "with bitstring value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: <<10::size(4)>>",
                   fn ->
                     build_from_value_with_unsigned_signedness_modifier(
                       <<1::1, 0::1, 1::1, 0::1>>
                     )
                   end
    end

    test "with float value" do
      assert <<123.45::unsigned>> == <<123.45>>
    end

    test "with integer value" do
      assert <<123::unsigned>> == <<123>>
    end

    test "with string value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: \"abc\"",
                   fn ->
                     build_from_value_with_unsigned_signedness_modifier("abc")
                   end
    end
  end

  describe "utf8 type modifier" do
    test "with bitstring value" do
      assert <<"a">> == <<0::1, 1::1, 1::1, 0::1, 0::1, 0::1, 0::1, 1::1>>

      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'utf8': expected a non-negative integer encodable as utf8 but got: \"a\"",
                   fn ->
                     build_from_value_with_utf8_type_modifier(
                       <<0::1, 1::1, 1::1, 0::1, 0::1, 0::1, 0::1, 1::1>>
                     )
                   end
    end

    test "with float value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'utf8': expected a non-negative integer encodable as utf8 but got: 123.45",
                   fn -> build_from_value_with_utf8_type_modifier(123.45) end
    end

    test "with integer value that is a valid Unicode code point" do
      # ?全 == 20_840
      assert <<20_840::utf8>> == <<"全"::utf8>>
      assert <<20_840::utf8>> == <<229, 133, 168>>

      # 229 == 0b11100101
      # 133 == 0b10000101
      # 168 == 0b10101000

      # Specified this way, because it's not possible to make the formatter ignore specific lines of code.
      bits =
        """
        [
          1, 1, 1, 0, 0, 1, 0, 1,
          1, 0, 0, 0, 0, 1, 0, 1,
          1, 0, 1, 0, 1, 0, 0, 0
        ]
        """
        |> Code.eval_string()
        |> elem(0)

      assert to_bit_list(<<20_840::utf8>>) == bits
    end

    test "with integer value that is not a valid Unicode code point" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'utf8': expected a non-negative integer encodable as utf8 but got: 1114113",
                   fn -> build_from_value_with_utf8_type_modifier(1_114_113) end
    end

    test "with negative integer value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'utf8': expected a non-negative integer encodable as utf8 but got: -1",
                   fn -> build_from_value_with_utf8_type_modifier(-1) end
    end

    test "with surrogate integer value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'utf8': expected a non-negative integer encodable as utf8 but got: 55296",
                   fn -> build_from_value_with_utf8_type_modifier(0xD800) end
    end

    test "with atom value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'utf8': expected a non-negative integer encodable as utf8 but got: :a",
                   fn -> build_from_value_with_utf8_type_modifier(:a) end
    end

    test "with literal string value" do
      # See the defaults test for string value.
      assert <<"全息图"::utf8>> == <<"全息图">>
    end

    test "with runtime string value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'utf8': expected a non-negative integer encodable as utf8 but got: \"abc\"",
                   fn -> build_from_value_with_utf8_type_modifier("abc") end
    end
  end

  describe "utf16 type modifier" do
    test "with bitstring value" do
      assert <<"a">> == <<0::1, 1::1, 1::1, 0::1, 0::1, 0::1, 0::1, 1::1>>

      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'utf16': expected a non-negative integer encodable as utf16 but got: \"a\"",
                   fn ->
                     build_from_value_with_utf16_type_modifier(
                       <<0::1, 1::1, 1::1, 0::1, 0::1, 0::1, 0::1, 1::1>>
                     )
                   end
    end

    test "with integer value that is a valid Unicode code point" do
      # ?全 == 20_840
      assert <<20_840::utf16>> == <<"全"::utf16>>
      assert <<20_840::utf16>> == <<81, 104>>

      # 81 == 0b01010001
      # 104 == 0b01101000

      # Specified this way, because it's not possible to make the formatter ignore specific lines of code.
      bits =
        """
        [
          0, 1, 0, 1, 0, 0, 0, 1,
          0, 1, 1, 0, 1, 0, 0, 0
        ]
        """
        |> Code.eval_string()
        |> elem(0)

      assert to_bit_list(<<20_840::utf16>>) == bits
    end

    test "with integer value that is not a valid Unicode code point" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'utf16': expected a non-negative integer encodable as utf16 but got: 1114113",
                   fn -> build_from_value_with_utf16_type_modifier(1_114_113) end
    end

    test "with literal string value" do
      assert <<"全息图"::utf16>> == <<81, 104, 96, 111, 86, 254>>

      # 81 == 0b01010001
      # 104 == 0b01101000
      # 96 == 0b01100000
      # 111 == 0b01101111
      # 86 == 0b01010110
      # 254 == 0b11111110

      # Specified this way, because it's not possible to make the formatter ignore specific lines of code.
      bits =
        """
        [
          0, 1, 0, 1, 0, 0, 0, 1,
          0, 1, 1, 0, 1, 0, 0, 0,
          0, 1, 1, 0, 0, 0, 0, 0,
          0, 1, 1, 0, 1, 1, 1, 1,
          0, 1, 0, 1, 0, 1, 1, 0,
          1, 1, 1, 1, 1, 1, 1, 0
        ]
        """
        |> Code.eval_string()
        |> elem(0)

      assert to_bit_list(<<"全息图"::utf16>>) == bits
    end

    test "with runtime string value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'utf16': expected a non-negative integer encodable as utf16 but got: \"abc\"",
                   fn -> build_from_value_with_utf16_type_modifier("abc") end
    end
  end

  describe "utf32 type modifier" do
    test "with runtime string value" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'utf32': expected a non-negative integer encodable as utf32 but got: \"abc\"",
                   fn -> build_from_value_with_utf32_type_modifier("abc") end
    end
  end

  describe "values of not supported data types" do
    test "atom values are not supported" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: :abc",
                   fn ->
                     build_from_value(:abc)
                   end
    end

    test "list values are not supported" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: [1, 2]",
                   fn ->
                     build_from_value([1, 2])
                   end
    end

    test "tuple values are not supported" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'integer': expected an integer but got: {1, 2}",
                   fn ->
                     build_from_value({1, 2})
                   end
    end

    # TODO: anonymous function, map, pid, port, reference
  end

  describe "with empty string segments" do
    test "the last segment is an empty string" do
      assert <<1, "">> == <<1>>
    end

    test "the first segment is an empty string" do
      assert <<"", 1>> == <<1>>
    end

    test "the middle segment is an empty string" do
      assert <<1, "", 2>> == <<1, 2>>
    end
  end

  # Other bitstring modifier combinations that can't be tested:
  #
  # iex> var = "abc"
  # iex> <<var::utf8-size(3)>>
  # size and unit are not supported on utf types (CompileError)
  #
  # iex> var = "abc"
  # iex> <<var::utf8-unit(3)>>
  # size and unit are not supported on utf types (CompileError)
end
