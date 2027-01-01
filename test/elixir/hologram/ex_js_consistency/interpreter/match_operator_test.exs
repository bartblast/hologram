defmodule Hologram.ExJsConsistency.Interpreter.MatchOperatorTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/ex_js_consistency/interpreter/match_operator_test.mjs
  Always update both together.
  A failed match raises MatchError here, and returns false in the JavaScript test.
  """
  use Hologram.Test.BasicCase, async: true
  alias Hologram.Test.Fixtures.ExJsConsistency.MatchOperator.Module1

  @moduletag :consistency

  # The wrap_match_operator/2 and wrap_term/1 helpers
  # prevent warnings about incompatible types.

  defp wrap_match_operator(left, right) do
    ^left = right
  end

  # The variable is in a macro, where the compiler doesn't warn about a read one with a leading
  # underscore.

  defmacrop match_read_underscored_segment(right, size) do
    quote do
      size = unquote(size)

      case unquote(right) do
        <<_h::size(^size), r::binary>> -> {_h > 0, r}
        _fallback -> :no_match
      end
    end
  end

  describe "atom type" do
    # :abc = :abc
    test "left atom == right atom" do
      result = :abc = :abc
      assert result == :abc
    end

    # :abc = :xyz
    test "left atom != right atom" do
      assert_error MatchError, build_match_error_msg(:xyz), fn ->
        wrap_match_operator(:abc, :xyz)
      end
    end

    # :abc = 2
    test "left atom != right non-atom" do
      assert_error MatchError, build_match_error_msg(2), fn ->
        wrap_match_operator(:abc, 2)
      end
    end
  end

  describe "bitstring type" do
    # <<>> = <<>>
    test "left empty bitstring == right empty bitstring" do
      result = <<>> = <<>>
      assert result == <<>>
    end

    # <<>> = <<1::1, 0::1>>
    test "left empty bitstring != right non-empty bitstring" do
      assert_error MatchError, build_match_error_msg(<<2::size(2)>>), fn ->
        <<>> = wrap_term(<<1::1, 0::1>>)
      end
    end

    # <<>> = :abc
    test "left empty bitstring != right non-bitstring" do
      assert_error MatchError, build_match_error_msg(:abc), fn ->
        <<>> = wrap_term(:abc)
      end
    end

    test "left literal single-segment bitstring == right literal single-segment bitstring" do
      result = <<1::integer>> = <<1::integer>>
      assert result == <<1::integer>>
    end

    test "left literal single-segment bitstring != right literal single-segment bitstring" do
      assert_error MatchError, build_match_error_msg(<<2>>), fn ->
        <<1::integer>> = <<2::integer>>
      end
    end

    test "left literal single-segment bitstring != right non-bitstring" do
      assert_error MatchError, build_match_error_msg(:abc), fn ->
        <<1::integer>> = wrap_term(:abc)
      end
    end

    test "multiple literal bitstring segments" do
      result = <<1::1, 0::1>> = <<1::1, 0::1>>

      assert result == <<1::1, 0::1>>
    end

    test "multiple literal float segments" do
      result = <<1.0::float, 2.0::float>> = <<1.0::float, 2.0::float>>

      assert result == <<1.0::float, 2.0::float>>
    end

    test "float segment with a literal value that doesn't fit 32 bits" do
      right = wrap_term(<<1.1::float-size(32)>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        <<1.1::float-size(32)>> = right
      end
    end

    test "float segment with a literal value that doesn't fit 16 bits" do
      right = wrap_term(<<1.1::float-size(16)>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        <<1.1::float-size(16)>> = right
      end
    end

    test "literal negative zero float segment against positive zero" do
      right = wrap_term(<<0::16>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        <<-0.0::float-size(16)>> = right
      end
    end

    test "literal integer float segment" do
      result = <<1::float>> = wrap_term(<<1.0::float>>)

      assert result == <<1.0::float>>
    end

    test "literal negative integer float segment" do
      result = <<-1::float>> = wrap_term(<<-1.0::float>>)

      assert result == <<-1.0::float>>
    end

    test "pinned integer float segment" do
      x = wrap_term(0)
      right = wrap_term(<<0.0::float>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        <<^x::float>> = right
      end
    end

    # The match compares inside, so a failure doesn't print a huge integer.
    test "integer segment wider than the BEAM's integers, value that fits" do
      size = wrap_term(4_194_241)
      right = wrap_term(<<0::1, -1::size(4_194_240)>>)

      result =
        case right do
          <<value::size(^size)>> -> value > 0
          _fallback -> :no_match
        end

      assert result == true
    end

    test "integer segment wider than the BEAM's integers, unsigned value past the limit" do
      size = wrap_term(4_194_241)
      right = wrap_term(<<-1::size(4_194_241)>>)

      result =
        case right do
          <<value::size(^size)>> -> value > 0
          _fallback -> :no_match
        end

      assert result == :no_match
    end

    test "integer segment wider than the BEAM's integers, signed value past the limit" do
      size = wrap_term(4_194_241)
      right = wrap_term(<<1::1, 0::size(4_194_240)>>)

      result =
        case right do
          <<value::signed-size(^size)>> -> value < 0
          _fallback -> :no_match
        end

      assert result == :no_match
    end

    test "integer segment wider than the BEAM's integers, value past the limit, read variable with a leading underscore" do
      size = wrap_term(4_194_248)
      right = wrap_term(<<-1::size(4_194_248), 1, 2>>)

      assert match_read_underscored_segment(right, size) == :no_match
    end

    test "integer segment wider than the BEAM's integers, value that fits, match placeholder" do
      right = wrap_term(<<0::size(4_194_248), 1, 2>>)

      {result, _binding} =
        Code.eval_string("match?(<<_::size(4_194_248), _r::binary>>, right)", right: right)

      assert result == true
    end

    # The JavaScript matcher reproduces the clauses blamed on the server, whose patterns are
    # evaluated. Compiled code doesn't build an integer it doesn't need, so it matches here.
    test "integer segment wider than the BEAM's integers, value past the limit, match placeholder" do
      right = wrap_term(<<-1::size(4_194_248), 1, 2>>)

      {result, _binding} =
        Code.eval_string("match?(<<_::size(4_194_248), _r::binary>>, right)", right: right)

      assert result == false
    end

    test "float segment with infinity bits at 64 bits" do
      right = wrap_term(<<0x7FF0000000000000::64>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        <<_value::float-size(64)>> = right
      end
    end

    test "float segment with infinity bits at 32 bits" do
      right = wrap_term(<<0x7F800000::32>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        <<_value::float-size(32)>> = right
      end
    end

    test "float segment with infinity bits at 16 bits" do
      # Use `size` variable to prevent compilation error in Elixir/OTP versions that don't support size 16.
      size = wrap_term(16)
      right = wrap_term(<<0x7C00::16>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        <<_value::float-size(^size)>> = right
      end
    end

    test "float segment with negative infinity bits at 16 bits" do
      # Use `size` variable to prevent compilation error in Elixir/OTP versions that don't support size 16.
      size = wrap_term(16)
      right = wrap_term(<<0xFC00::16>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        <<_value::float-size(^size)>> = right
      end
    end

    test "float segment with NaN bits at 32 bits" do
      right = wrap_term(<<0x7FC00000::32>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        <<_value::float-size(32)>> = right
      end
    end

    test "float segment with NaN bits at 16 bits" do
      # Use `size` variable to prevent compilation error in Elixir/OTP versions that don't support size 16.
      size = wrap_term(16)
      right = wrap_term(<<0x7E00::16>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        <<_value::float-size(^size)>> = right
      end
    end

    test "match placeholder float segment with infinity bits at 32 bits" do
      right = wrap_term(<<0x7F800000::32>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        # credo:disable-for-next-line Credo.Check.Consistency.UnusedVariableNames
        <<_::float-size(32)>> = right
      end
    end

    test "16-bit float segment with the largest finite float" do
      # Use `size` variable to prevent compilation error in Elixir/OTP versions that don't support size 16.
      size = wrap_term(16)

      result = <<value::float-size(^size)>> = wrap_term(<<0x7BFF::16>>)

      assert result == <<0x7BFF::16>>
      assert value == 65_504.0
    end

    test "float segment of size 0" do
      # Use `size` variable, since a literal size 0 doesn't compile.
      size = wrap_term(0)

      result = <<value::float-size(^size)>> = wrap_term(<<>>)

      assert result == <<>>
      assert value === +0.0
    end

    test "literal +0.0 float segment of size 0" do
      # Use `size` variable, since a literal size 0 doesn't compile.
      size = wrap_term(0)

      result = <<+0.0::float-size(^size)>> = wrap_term(<<>>)

      assert result == <<>>
    end

    test "literal 1.5 float segment of size 0" do
      # Use `size` variable, since a literal size 0 doesn't compile.
      size = wrap_term(0)
      right = wrap_term(<<>>)

      assert_error MatchError, build_match_error_msg(right), fn ->
        <<1.5::float-size(^size)>> = right
      end
    end

    test "match placeholder float segment of size 0" do
      # Use `size` variable, since a literal size 0 doesn't compile.
      size = wrap_term(0)

      # credo:disable-for-next-line Credo.Check.Consistency.UnusedVariableNames
      result = <<_::float-size(^size)>> = wrap_term(<<>>)

      assert result == <<>>
    end

    test "float segment of size 0 followed by another segment" do
      # Use `size` variable, since a literal size 0 doesn't compile.
      size = wrap_term(0)

      result = <<value::float-size(^size), rest::binary>> = wrap_term("ab")

      assert result == "ab"
      assert value === +0.0
      assert rest == "ab"
    end

    test "multiple literal integer segments" do
      result = <<1::integer, 2::integer>> = <<1::integer, 2::integer>>

      assert result == <<1::integer, 2::integer>>
    end

    test "multiple literal string segments" do
      result = <<"aaa"::binary, "bbb"::binary>> = <<"aaa"::binary, "bbb"::binary>>

      assert result == <<"aaa"::binary, "bbb"::binary>>
    end

    # <<x::integer>> = <<1>>
    test "left single-segment bitstring with variable pattern == right bitstring" do
      result = <<x::integer>> = <<1>>

      assert result == <<1>>
      assert x == 1
    end

    # <<x::integer, y::integer>> = <<1, 2>>
    test "left multiple-segment bitstring with variable patterns == right bitstring" do
      result = <<x::integer, y::integer>> = <<1, 2>>

      assert result == <<1, 2>>
      assert x == 1
      assert y == 2
    end

    # {x, <<x::float>>}, matched against {1.0, <<1.0::float>>} without raising
    test "variable repeated in a segment, same value" do
      assert match?({x, <<x::float>>}, wrap_term({1.0, <<1.0::float>>}))
    end

    # {x, <<x::float>>}, matched against {1.0, <<2.0::float>>} without raising
    test "variable repeated in a segment, different value" do
      refute match?({x, <<x::float>>}, wrap_term({1.0, <<2.0::float>>}))
    end

    # {x, <<x::float>>}, matched against {0.0, <<-0.0::float>>} without raising
    test "variable repeated in a segment, float zeros of different signs" do
      refute match?({x, <<x::float>>}, wrap_term({+0.0, <<-0.0::float>>}))
    end

    # The values that don't fit their segment are pinned, since the compiler warns about such literals.

    test "literal integer segment, value that doesn't fit the segment" do
      x = wrap_term(5)

      refute match?(<<^x::size(2)>>, wrap_term(<<1::size(2)>>))
    end

    test "literal integer segment, negative value in an unsigned segment" do
      x = wrap_term(-1)

      refute match?(<<^x::size(8)>>, wrap_term(<<255>>))
    end

    test "literal integer segment, negative value in a signed segment" do
      result = <<-1::signed-size(8)>> = wrap_term(<<255>>)

      assert result == <<255>>
    end

    test "literal integer segment, value past the largest one of a signed segment" do
      x = wrap_term(255)

      refute match?(<<^x::signed-size(8)>>, wrap_term(<<255>>))
    end

    test "literal integer segment, little-endian segment" do
      result = <<1::little-size(16)>> = wrap_term(<<1, 0>>)

      assert result == <<1, 0>>
    end

    test "literal integer segment, chunk whose integer is too big for the BEAM" do
      # Use `size` variable, since the BEAM doesn't check a literal size for an integer too big for it.
      size = wrap_term(4_194_241)

      refute match?(<<0::size(^size)>>, wrap_term(<<-1::size(4_194_241)>>))
    end

    # x = 1.5; <<^x::integer>>, matched against <<1>> without raising
    test "pinned value the BEAM can't build into the segment, float value in an integer segment" do
      x = wrap_term(1.5)

      refute match?(<<^x::integer>>, wrap_term(<<1>>))
    end

    # x = "abc"; <<^x::float>>, matched against <<0::64>> without raising
    test "pinned value the BEAM can't build into the segment, binary value in a float segment" do
      x = wrap_term("abc")

      refute match?(<<^x::float>>, wrap_term(<<0::64>>))
    end

    # x = :a; <<^x::utf8>>, matched against "a" without raising
    test "pinned value the BEAM can't build into the segment, atom value in a utf8 segment" do
      x = wrap_term(:a)

      refute match?(<<^x::utf8>>, wrap_term("a"))
    end

    # x = 2 ** 1100; <<^x::float>>, matched against <<0::64>> without raising
    test "pinned value the BEAM can't build into the segment, integer too big for a double in a float segment" do
      x = wrap_term(2 ** 1100)

      refute match?(<<^x::float>>, wrap_term(<<0::64>>))
    end

    # n = -1; <<^x::integer-size(^n)>> with x = 1, matched against <<1>> without raising
    test "pinned value the BEAM can't build into the segment, negative size" do
      x = wrap_term(1)
      n = wrap_term(-1)

      refute match?(<<^x::integer-size(^n)>>, wrap_term(<<1>>))
    end

    # n = 2 ** 60; <<^x::integer-size(^n)>> with x = 1, matched against <<1>> without raising
    test "pinned value the BEAM can't build into the segment, size too large to build" do
      x = wrap_term(1)
      n = wrap_term(2 ** 60)

      refute match?(<<^x::integer-size(^n)>>, wrap_term(<<1>>))
    end

    # <<3, y::integer>> = <<1, 2>>
    test "first segment in left multi-segment bitstring doesn't match" do
      assert_error MatchError, build_match_error_msg(<<1, 2>>), fn ->
        <<3, _y::integer>> = <<1, 2>>
      end
    end

    # <<1, 2::size(7)>> = <<1, 2>>
    test "last segment in left multi-segment bitstring doesn't match, because there are too few bits" do
      assert_error MatchError, build_match_error_msg(<<1, 2>>), fn ->
        <<1, 2::size(7)>> = wrap_term(<<1, 2>>)
      end
    end

    # <<1, 2::size(9)>> = <<1, 2>>
    test "last segment in left multi-segment bitstring doesn't match, because there are too many bits" do
      assert_error MatchError, build_match_error_msg(<<1, 2>>), fn ->
        <<1, 2::size(9)>> = wrap_term(<<1, 2>>)
      end
    end

    # s = -1
    # <<x::size(^s), rest::bits>>, matched against <<1, 2>> without raising
    test "segment with a negative size doesn't match" do
      size = wrap_term(-1)

      refute match?(<<_x::size(^size), _rest::bits>>, wrap_term(<<1, 2>>))
    end

    test "sized binary segment takes its size in bytes" do
      # Use `x` variable, since a literal string with a size doesn't compile.
      x = wrap_term("ab")

      result = <<^x::binary-size(2), rest::binary>> = wrap_term("abc")

      assert result == "abc"
      assert rest == "c"
    end
  end

  describe "bitstring type, last segment matching" do
    test "last binary segment without size consumes all remaining bits" do
      result = <<prefix::size(8), rest::binary>> = "hello"

      assert result == "hello"
      assert prefix == 104
      assert rest == "ello"
    end

    test "last bitstring segment without size consumes all remaining bits" do
      result = <<prefix::size(8), rest::bitstring>> = "hello"

      assert result == "hello"
      assert prefix == 104
      assert rest == "ello"
    end

    test "last bitstring segment without size consumes remaining bits even when not byte-aligned" do
      result = <<prefix::size(12), rest::bitstring>> = <<1, 2, 3>>

      assert result == <<1, 2, 3>>
      assert prefix == 16
      assert rest == <<32, 3::size(4)>>
    end

    test "last binary segment without size handles empty remaining bits" do
      result = <<prefix::size(8), rest::binary>> = "h"

      assert result == "h"
      assert prefix == 104
      assert rest == ""
    end

    test "last bitstring segment without size handles empty remaining bits" do
      result = <<prefix::size(8), rest::bitstring>> = "h"

      assert result == "h"
      assert prefix == 104
      assert rest == ""
    end

    test "single last binary segment without size consumes entire bitstring" do
      result = <<rest::binary>> = "hello"

      assert result == "hello"
      assert rest == "hello"
    end

    test "single last bitstring segment without size consumes entire bitstring" do
      result = <<rest::bitstring>> = "hello"

      assert result == "hello"
      assert rest == "hello"
    end

    test "single last bitstring segment without size consumes entire non-byte-aligned bitstring" do
      result = <<rest::bitstring>> = <<1::1, 0::1, 1::1>>

      assert result == <<1::1, 0::1, 1::1>>
      assert rest == <<1::1, 0::1, 1::1>>
    end

    test "single last binary segment without size consumes empty bitstring" do
      result = <<rest::binary>> = ""

      assert result == ""
      assert rest == ""
    end

    test "single last bitstring segment without size consumes empty bitstring" do
      result = <<rest::bitstring>> = ""

      assert result == ""
      assert rest == ""
    end

    test "rest that isn't a whole number of units, binary" do
      refute match?(<<_first, _rest::binary>>, wrap_term(<<1, 2, 1::1>>))
    end

    test "rest that isn't a whole number of units, binary with a unit of 16" do
      refute match?(<<_first, _rest::binary-unit(16)>>, wrap_term(<<1, 2>>))
    end

    test "rest that isn't a whole number of units, binary with a unit of 16, whole number of units" do
      result = <<_first, rest::binary-unit(16)>> = wrap_term(<<1, 2, 3>>)

      assert result == <<1, 2, 3>>
      assert rest == <<2, 3>>
    end

    test "rest that isn't a whole number of units, bitstring" do
      result = <<_first, rest::bitstring>> = wrap_term(<<1, 2, 1::1>>)

      assert result == <<1, 2, 1::1>>
      assert bit_size(rest) == 9
    end

    # This won't compile
    # <<first::binary, second::size(8)>> = "hello"
    # test "non-last binary segment without size fails normally"

    # This won't compile
    # <<first::bitstring, second::size(8)>> = "hello"
    # test "non-last bitstring segment without size fails normally"

    test "last binary segment with explicit size uses normal size calculation" do
      result = <<prefix::size(8), rest::binary-size(4)>> = "hello"

      assert result == "hello"
      assert prefix == 104
      assert rest == "ello"
    end

    test "last bitstring segment with explicit size uses normal size calculation" do
      result = <<prefix::size(8), rest::bitstring-size(4 * 8)>> = "hello"

      assert result == "hello"
      assert prefix == 104
      assert rest == "ello"
    end

    test "last binary segment with size larger than remaining bits fails" do
      assert_error MatchError, build_match_error_msg("hello"), fn ->
        <<prefix::size(8), rest::binary-size(40)>> = "hello"
        {prefix, rest}
      end
    end

    test "last bitstring segment with size larger than remaining bits fails" do
      assert_error MatchError, build_match_error_msg("hello"), fn ->
        <<prefix::size(8), rest::bitstring-size(40)>> = "hello"
        {prefix, rest}
      end
    end

    test "last integer segment without size uses normal size calculation and fails due to leftover bits" do
      assert_error MatchError, build_match_error_msg("hello"), fn ->
        <<prefix::size(8), rest::integer>> = "hello"
        {prefix, rest}
      end
    end
  end

  describe "bitstring segment decoding, signed modifier" do
    @tag server_only:
           "the compiler always gives the segment a type, so on the client it's the integer type modifier test"
    test "no type modifier" do
      # 170 == 0b10101010
      result = <<value::signed>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>

      assert result == <<170>>
      assert value == -86
    end

    # <<value::binary-signed>> won't compile
    # test "binary type modifier"

    # <<value::bitstring-signed>> won't compile
    # test "bitstring type modifier"

    test "float type modifier, 64-bit size modifier" do
      result = <<value::float-size(64)-signed>> = <<123.45::size(64)>>

      assert result == <<123.45::size(64)>>
      assert value == 123.45
    end

    test "float type modifier, 32-bit size modifier" do
      result = <<value::float-size(32)-signed>> = <<123.45::size(32)>>

      assert result == <<123.45::size(32)>>
      assert value == 123.44999694824219
    end

    test "float type modifier, 16-bit size modifier" do
      # Use `size` variable to prevent compilation error in Elixir/OTP versions that don't support size 16.
      size = wrap_term(16)

      result = <<value::float-size(^size)-signed>> = <<123.45::size(size)>>

      assert result == <<123.45::size(size)>>
      assert value == 123.4375
    end

    test "float type modifier, unsupported size modifier" do
      # Use `size` variable to prevent compilation error.
      size = wrap_term(8)

      # 170 == 0b10101010
      assert_error MatchError, build_match_error_msg(<<170>>), fn ->
        <<_value::float-size(^size)-signed>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
      end
    end

    test "integer type modifier" do
      # 170 == 0b10101010
      result = <<value::integer-signed>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>

      assert result == <<170>>
      assert value == -86
    end

    # <value::utf8-signed>> won't compile
    # test "utf8 type modifier"

    # <value::utf16-signed>> won't compile
    # test "utf16 type modifier"

    # <value::utf32-signed>> won't compile
    # test "utf32 type modifier"
  end

  describe "bitstring segment decoding, unsigned modifier" do
    @tag server_only:
           "the compiler always gives the segment a type, so on the client it's the integer type modifier test"
    test "no type modifier" do
      # 170 == 0b10101010
      result = <<value::unsigned>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>

      assert result == <<170>>
      assert value == 170
    end

    # <<value::binary-unsigned>> won't compile
    # test "binary type modifier"

    # <<value::bitstring-unsigned>> won't compile
    # test "bitstring type modifier"

    test "float type modifier, 64-bit size modifier" do
      result = <<value::float-size(64)-unsigned>> = <<123.45::size(64)>>

      assert result == <<123.45::size(64)>>
      assert value == 123.45
    end

    test "float type modifier, 32-bit size modifier" do
      result = <<value::float-size(32)-unsigned>> = <<123.45::size(32)>>

      assert result == <<123.45::size(32)>>
      assert value == 123.44999694824219
    end

    test "float type modifier, 16-bit size modifier" do
      # Use `size` variable to prevent compilation error in Elixir/OTP versions that don't support size 16.
      size = wrap_term(16)

      result = <<value::float-size(^size)-unsigned>> = <<123.45::size(size)>>

      assert result == <<123.45::size(size)>>
      assert value == 123.4375
    end

    test "float type modifier, unsupported size modifier" do
      # Use `size` variable to prevent compilation error.
      size = wrap_term(8)

      # 170 == 0b10101010
      assert_error MatchError, build_match_error_msg(<<170>>), fn ->
        <<_value::float-size(^size)-unsigned>> =
          <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
      end
    end

    test "integer type modifier" do
      # 170 == 0b10101010
      result = <<value::integer-unsigned>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>

      assert result == <<170>>
      assert value == 170
    end

    # <value::utf8-unsigned>> won't compile
    # test "utf8 type modifier"

    # <value::utf16-unsigned>> won't compile
    # test "utf16 type modifier"

    # <value::utf32-unsigned>> won't compile
    # test "utf32 type modifier"
  end

  describe "case" do
    test "bitstring pattern with a repeated variable that gets different values" do
      value = wrap_term(<<1, 2>>)

      result =
        case value do
          <<y, y>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == :no_match
    end

    test "bitstring pattern with a repeated variable that gets the same value" do
      value = wrap_term(<<1, 1>>)

      result =
        case value do
          <<y, y>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == {:matched, 1}
    end

    test "bitstring pattern with a repeated float variable that gets different values" do
      value = wrap_term(<<1.0::float-size(32), 2.0::float-size(32)>>)

      result =
        case value do
          <<y::float-size(32), y::float-size(32)>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == :no_match
    end
  end

  # TODO: finish overhaul, remember about JavaScript interpreter tests
  # describe "cons pattern" do
  #   test "left cons pattern == right list, cons pattern head and tail are variables" do
  #     result = [h | t] = [1, 2, 3]

  #     assert result == [1, 2, 3]
  #     assert h == 1
  #     assert t == [2, 3]
  #   end

  #   test "left cons pattern == right list, cons pattern head is variable, tail is literal" do
  #     result = [h | [2, 3]] = [1, 2, 3]

  #     assert result == [1, 2, 3]
  #     assert h == 1
  #   end

  #   test "left cons pattern == right list, cons pattern head is literal, tail is variable" do
  #     result = [1 | t] = [1, 2, 3]

  #     assert result == [1, 2, 3]
  #     assert t == [2, 3]
  #   end

  #   test "left cons pattern == right list, cons pattern head and tail are literals" do
  #     result = [1 | [2, 3]] = [1, 2, 3]

  #     assert result == [1, 2, 3]
  #   end

  #   test "raises match error if right is not a list" do
  #     assert_raise MatchError, build_match_error_msg(123), fn ->
  #       [_h | _t] = wrap_term(123)
  #     end
  #   end

  #   test "raises match error if right is an empty list" do
  #     assert_raise MatchError, build_match_error_msg([]), fn ->
  #       [_h | _t] = wrap_term([])
  #     end
  #   end

  #   test "raises match error if head doesn't match" do
  #     assert_raise MatchError, build_match_error_msg([1, 2, 3]), fn ->
  #       [4 | [2, 3]] = wrap_term([1, 2, 3])
  #     end
  #   end

  #   test "raises match error if tail doesn't match" do
  #     assert_raise MatchError, build_match_error_msg([1, 2, 3]), fn ->
  #       [1 | [4, 3]] = wrap_term([1, 2, 3])
  #     end
  #   end
  # end

  describe "float and integer literals" do
    # 1 = 1.0
    test "left integer != right float with the same value" do
      assert_error MatchError, build_match_error_msg(1.0), fn ->
        1 = wrap_term(1.0)
      end
    end

    # 1.0 = 1
    test "left float != right integer with the same value" do
      assert_error MatchError, build_match_error_msg(1), fn ->
        1.0 = wrap_term(1)
      end
    end
  end

  describe "float zero" do
    # -0.0 = -0.0
    test "left negative zero float == right negative zero float" do
      result = -0.0 = wrap_term(-0.0)
      assert result === -0.0
    end

    # -0.0 = 0.0
    test "left negative zero float != right positive zero float" do
      assert_error MatchError, build_match_error_msg(+0.0), fn ->
        -0.0 = wrap_term(+0.0)
      end
    end

    # +0.0 = -0.0
    test "left positive zero float != right negative zero float" do
      assert_error MatchError, build_match_error_msg(-0.0), fn ->
        +0.0 = wrap_term(-0.0)
      end
    end
  end

  # TODO: finish overhaul, remember about JavaScript interpreter tests
  # describe "float type" do
  #   test "left float == right float" do
  #     result = 2.0 = 2.0
  #     assert result == 2.0
  #   end

  #   test "left float != right float" do
  #     assert_raise MatchError, build_match_error_msg(3.0), fn ->
  #       2.0 = wrap_term(3.0)
  #     end
  #   end

  #   test "left float != right non-float" do
  #     assert_raise MatchError, build_match_error_msg(:abc), fn ->
  #       2.0 = wrap_term(:abc)
  #     end
  #   end
  # end

  # TODO: finish overhaul, remember about JavaScript interpreter tests
  # describe "integer type" do
  #   test "left integer == right integer" do
  #     result = 2 = 2
  #     assert result == 2
  #   end

  #   test "left integer != right integer" do
  #     assert_raise MatchError, build_match_error_msg(3), fn ->
  #       2 = wrap_term(3)
  #     end
  #   end

  #   test "left integer != right non-integer" do
  #     assert_raise MatchError, build_match_error_msg(:abc), fn ->
  #       2 = wrap_term(:abc)
  #     end
  #   end
  # end

  # TODO: finish overhaul, remember about JavaScript interpreter tests
  # describe "list type" do
  #   test "left list == right list" do
  #     result = [1, 2] = [1, 2]
  #     assert result == [1, 2]
  #   end

  #   test "left list != right list" do
  #     assert_raise MatchError, build_match_error_msg([1, 3]), fn ->
  #       [1, 2] = wrap_term([1, 3])
  #     end
  #   end

  #   test "left list != right non-list" do
  #     assert_raise MatchError, build_match_error_msg(:abc), fn ->
  #       [1, 2] = wrap_term(:abc)
  #     end
  #   end

  #   test "left list has variables" do
  #     result = [x, 2, y] = [1, 2, 3]

  #     assert result == [1, 2, 3]
  #     assert x == 1
  #     assert y == 3
  #   end
  # end

  describe "list and tuple shapes" do
    # [x, y] = [1, 2]
    test "list with the same shape" do
      result = [x, y] = wrap_term([1, 2])

      assert result == [1, 2]
      assert x == 1
      assert y == 2
    end

    # [x, y] = [1, 2, 3]
    test "list length mismatch" do
      assert_error MatchError, build_match_error_msg([1, 2, 3]), fn ->
        [_x, _y] = wrap_term([1, 2, 3])
      end
    end

    # [x, y] = [1 | 2]
    test "proper list pattern against an improper list with the same items" do
      assert_error MatchError, build_match_error_msg([1 | 2]), fn ->
        [_x, _y] = wrap_term([1 | 2])
      end
    end

    # [x, 2] = [1, 3]
    test "list element mismatch" do
      assert_error MatchError, build_match_error_msg([1, 3]), fn ->
        [_x, 2] = wrap_term([1, 3])
      end
    end

    # {x, y} = {1, 2}
    test "tuple with the same shape" do
      result = {x, y} = wrap_term({1, 2})

      assert result == {1, 2}
      assert x == 1
      assert y == 2
    end

    # {x, y} = {1, 2, 3}
    test "tuple size mismatch" do
      assert_error MatchError, build_match_error_msg({1, 2, 3}), fn ->
        {_x, _y} = wrap_term({1, 2, 3})
      end
    end

    # {x, 2} = {1, 3}
    test "tuple element mismatch" do
      assert_error MatchError, build_match_error_msg({1, 3}), fn ->
        {_x, 2} = wrap_term({1, 3})
      end
    end
  end

  # Order of keys in maps is undefined (consider this in regard to error messages).
  describe "map type" do
    # %{x: 1, y: 2} = %{x: 1, y: 2}
    test "left and right maps have the same items" do
      result = %{x: 1, y: 2} = %{x: 1, y: 2}
      assert result == %{x: 1, y: 2}
    end

    # %{x: 1, y: 2} = %{x: 1, y: 2, z: 3}
    test "right map has all the same items as the left map plus additional ones" do
      result = %{x: 1, y: 2} = %{x: 1, y: 2, z: 3}
      assert result == %{x: 1, y: 2, z: 3}
    end

    #  %{x: 1, y: 2, z: 3} = %{x: 1, y: 2}
    test "right map is missing some some keys from the left map" do
      assert_error MatchError, build_match_error_msg(%{y: 2, x: 1}), fn ->
        %{x: 1, y: 2, z: 3} = wrap_term(%{x: 1, y: 2})
      end
    end

    # %{x: 1, y: 2} = %{x: 1, y: 3}
    test "some values in the left map don't match values in the right map" do
      assert_error MatchError, build_match_error_msg(%{y: 3, x: 1}), fn ->
        %{x: 1, y: 2} = %{x: 1, y: 3}
      end
    end

    # %{x: 1, y: 2} = :abc
    test "left map != right non-map" do
      assert_error MatchError, build_match_error_msg(:abc), fn ->
        %{x: 1, y: 2} = wrap_term(:abc)
      end
    end

    # %{k: x, m: 2, n: z} = %{k: 1, m: 2, n: 3}
    test "left map has variables" do
      result = %{k: x, m: 2, n: z} = %{k: 1, m: 2, n: 3}

      assert result == %{k: 1, m: 2, n: 3}
      assert x == 1
      assert z == 3
    end

    # %{x: 1, y: 2} = %{}
    test "left is a non-empty map, right is an empty map" do
      assert_error MatchError, build_match_error_msg(%{}), fn ->
        %{x: 1, y: 2} = wrap_term(%{})
      end
    end

    # %{} = %{x: 1, y: 2}
    test "left is an empty map, right is a non-empty map" do
      result = %{} = %{x: 1, y: 2}
      assert result == %{x: 1, y: 2}
    end

    # %{} = %{}
    test "both left and right maps are empty" do
      result = %{} = %{}
      assert result == %{}
    end
  end

  describe "match pattern" do
    # %{a: 1} = x = %{a: 1, b: 2}
    test "binds a variable standing on the right of the match" do
      result = %{a: 1} = x = wrap_term(%{a: 1, b: 2})

      assert result == %{a: 1, b: 2}
      assert x == %{a: 1, b: 2}
    end

    # x = %{a: 1} = %{a: 1, b: 2}
    test "binds a variable standing on the left of the match" do
      result = x = %{a: 1} = wrap_term(%{a: 1, b: 2})

      assert result == %{a: 1, b: 2}
      assert x == %{a: 1, b: 2}
    end

    # x = %{a: 3}, matched against %{a: 1, b: 2} without raising
    test "fails on a constraint standing on the right of the match" do
      refute match?(_x = %{a: 3}, wrap_term(%{a: 1, b: 2}))
    end

    # %{a: 3} = x, matched against %{a: 1, b: 2} without raising
    test "fails on a constraint standing on the left of the match" do
      refute match?(%{a: 3} = _x, wrap_term(%{a: 1, b: 2}))
    end
  end

  describe "match placeholder" do
    # _placeholder = 2
    test "on the left" do
      result = _placeholder = 2

      assert result == 2
    end

    test "on the right" do
      fun = fn 2 = _placeholder -> :ok end
      result = fun.(2)

      assert result == :ok
    end

    # <<prefix::size(8), _rest::binary>> = "hello"
    test "last bitstring segment" do
      result = <<prefix::size(8), _rest::binary>> = "hello"

      assert result == "hello"
      assert prefix == 104
    end

    # <<_prefix::size(8), rest::binary>> = "hello"
    test "non-last bitstring segment" do
      result = <<_prefix::size(8), rest::binary>> = "hello"

      assert result == "hello"
      assert rest == "ello"
    end
  end

  describe "nested match operators" do
    test "x = 2 = 2" do
      result = x = 2 = 2

      assert result == 2
      assert x == 2
    end

    test "x = 2 = 3" do
      assert_error MatchError, build_match_error_msg(3), fn ->
        _x = 2 = wrap_term(3)
      end
    end

    test "2 = x = 2" do
      result = 2 = x = 2

      assert result == 2
      assert x == 2
    end

    test "2 = x = 3" do
      assert_error MatchError, build_match_error_msg(3), fn ->
        2 = _x = wrap_term(3)
      end
    end

    test "2 = 2 = x, (x = 2)" do
      x = 2
      result = 2 = 2 = x

      assert result == 2
      assert x == 2
    end

    test "2 = 2 = x, (x = 3)" do
      assert_error MatchError, build_match_error_msg(3), fn ->
        x = 3
        2 = 2 = wrap_term(x)
      end
    end

    test "1 = 2 = x, (x = 2)" do
      assert_error MatchError, build_match_error_msg(2), fn ->
        # Code.eval_string/2 used here, because this code wouldn't compile in some Elixir/OTP versions.
        Code.eval_string("1 = 2 = x", x: 2)
      end
    end

    test "y = x + (x = 3) + x, (x = 11)" do
      x = 11
      result = y = x + (x = 3) + x

      assert result == 25
      assert x == 3
      assert y == 25
    end

    test "[1 = 1] = [1 = 1]" do
      result = [1 = 1] = [1 = 1]
      assert result == [1]
    end

    test "[1 = 1] = [1 = 2]" do
      assert_error MatchError, build_match_error_msg(2), fn ->
        [1 = 1] = [1 = wrap_term(2)]
      end
    end

    test "[1 = 1] = [2 = 1]" do
      assert_error MatchError, build_match_error_msg(1), fn ->
        [1 = 1] = [2 = wrap_term(1)]
      end
    end

    test "[1 = 2] = [1 = 1]" do
      assert_error MatchError, build_match_error_msg([1]), fn ->
        x = wrap_term(2)
        [1 = ^x] = [1 = 1]
      end
    end

    test "[2 = 1] = [1 = 1]" do
      assert_error MatchError, build_match_error_msg([1]), fn ->
        x = wrap_term(2)
        [^x = 1] = [1 = 1]
      end
    end

    test "{a = b, 2, 3} = {1, c = d, 3} = {1, 2, e = f}" do
      f = 3
      result = {a = b, 2, 3} = {1, c = d, 3} = {1, 2, e = f}

      assert result == {1, 2, 3}
      assert a == 1
      assert b == 1
      assert c == 2
      assert d == 2
      assert e == 3
      assert f == 3
    end
  end

  describe "nested match pattern (with unresolved variables)" do
    test "[[a | b] = [c | d]] = [[1, 2, 3]]" do
      result = [[a | b] = [c | d]] = [[1, 2, 3]]

      assert result == [[1, 2, 3]]
      assert a == 1
      assert b == [2, 3]
      assert c == 1
      assert d == [2, 3]
    end

    test "[[[a | b] = [c | d]] = [[e | f]]] = [[[1, 2, 3]]]" do
      result = [[[a | b] = [c | d]] = [[e | f]]] = [[[1, 2, 3]]]

      assert result == [[[1, 2, 3]]]
      assert a == 1
      assert b == [2, 3]
      assert c == 1
      assert d == [2, 3]
      assert e == 1
      assert f == [2, 3]
    end

    test "[[a, b] = [c, d]] = [[1, 2]]" do
      result = [[a, b] = [c, d]] = [[1, 2]]

      assert result == [[1, 2]]
      assert a == 1
      assert b == 2
      assert c == 1
      assert d == 2
    end

    test "[[[a, b] = [c, d]] = [[e, f]]] = [[[1, 2]]]" do
      result = [[[a, b] = [c, d]] = [[e, f]]] = [[[1, 2]]]

      assert result == [[[1, 2]]]
      assert a == 1
      assert b == 2
      assert c == 1
      assert d == 2
      assert e == 1
      assert f == 2
    end

    test "[x = y] = [1]" do
      result = [x = y] = [1]

      assert result == [1]
      assert x == 1
      assert y == 1
    end

    test "[1 = x] = [1]" do
      result = [1 = x] = [1]

      assert result == [1]
      assert x == 1
    end

    test "[x = 1] = [1]" do
      result = [x = 1] = [1]

      assert result == [1]
      assert x == 1
    end

    test "[x = y = z] = [1]" do
      result = [x = y = z] = [1]

      assert result == [1]
      assert x == 1
      assert y == 1
      assert z == 1
    end

    test "[1 = x = y] = [1]" do
      result = [1 = x = y] = [1]

      assert result == [1]
      assert x == 1
      assert y == 1
    end

    test "[x = 1 = y] = [1]" do
      result = [x = 1 = y] = [1]

      assert result == [1]
      assert x == 1
      assert y == 1
    end

    test "[x = y = 1] = [1]" do
      result = [x = y = 1] = [1]

      assert result == [1]
      assert x == 1
      assert y == 1
    end

    test "[v = x = y = z] = [1]" do
      result = [v = x = y = z] = [1]

      assert result == [1]
      assert v == 1
      assert x == 1
      assert y == 1
      assert z == 1
    end

    test "[1 = x = y = z] = [1]" do
      result = [1 = x = y = z] = [1]

      assert result == [1]
      assert x == 1
      assert y == 1
      assert z == 1
    end

    test "[x = 1 = y = z] = [1]" do
      result = [x = 1 = y = z] = [1]

      assert result == [1]
      assert x == 1
      assert y == 1
      assert z == 1
    end

    test "[x = y = 1 = z] = [1]" do
      result = [x = y = 1 = z] = [1]

      assert result == [1]
      assert x == 1
      assert y == 1
      assert z == 1
    end

    test "[x = y = z = 1] = [1]" do
      result = [x = y = z = 1] = [1]

      assert result == [1]
      assert x == 1
      assert y == 1
      assert z == 1
    end

    test "[x = y = z] = [a = b = c = 2]" do
      result = [x = y = z] = [a = b = c = 2]

      assert result == [2]
      assert a == 2
      assert b == 2
      assert c == 2
      assert x == 2
      assert y == 2
      assert z == 2
    end

    test "%{x: %{a: a, b: b} = %{a: c, b: d}} = %{x: %{a: 1, b: 2}}" do
      result = %{x: %{a: a, b: b} = %{a: c, b: d}} = %{x: %{a: 1, b: 2}}

      assert result == %{x: %{a: 1, b: 2}}
      assert a == 1
      assert b == 2
      assert c == 1
      assert d == 2
    end

    test "%{y: %{x: %{a: a, b: b} = %{a: c, b: d}} = %{x: %{a: e, b: f}}} = %{y: %{x: %{a: 1, b: 2}}}" do
      result =
        %{y: %{x: %{a: a, b: b} = %{a: c, b: d}} = %{x: %{a: e, b: f}}} = %{
          y: %{x: %{a: 1, b: 2}}
        }

      assert result == %{y: %{x: %{a: 1, b: 2}}}
      assert a == 1
      assert b == 2
      assert c == 1
      assert d == 2
      assert e == 1
      assert f == 2
    end

    test "{{a, b} = {c, d}} = {{1, 2}}" do
      result = {{a, b} = {c, d}} = {{1, 2}}

      assert result == {{1, 2}}
      assert a == 1
      assert b == 2
      assert c == 1
      assert d == 2
    end

    test "{{{a, b} = {c, d}} = {{e, f}}} = {{{1, 2}}}" do
      result = {{{a, b} = {c, d}} = {{e, f}}} = {{{1, 2}}}

      assert result == {{{1, 2}}}
      assert a == 1
      assert b == 2
      assert c == 1
      assert d == 2
      assert e == 1
      assert f == 2
    end
  end

  # TODO: finish overhaul, remember about JavaScript interpreter tests
  # describe "tuple type" do
  #   test "left tuple == right tuple" do
  #     result = {1, 2} = {1, 2}
  #     assert result == {1, 2}
  #   end

  #   test "left tuple != right tuple" do
  #     assert_raise MatchError, build_match_error_msg({1, 3}), fn ->
  #       {1, 2} = wrap_term({1, 3})
  #     end
  #   end

  #   test "left tuple != right non-tuple" do
  #     assert_raise MatchError, build_match_error_msg(:abc), fn ->
  #       {1, 2} = wrap_term(:abc)
  #     end
  #   end

  #   test "left tuple has variables" do
  #     result = {x, 2, y} = {1, 2, 3}

  #     assert result == {1, 2, 3}
  #     assert x == 1
  #     assert y == 3
  #   end
  # end

  # ^x = y
  test "pinned reference == right reference with more zero ID words" do
    # NEWER_REFERENCE_EXT (90) of node my_node, Creation=0, ID words [5] and [5, 0]
    x = :erlang.binary_to_term(<<131, 90, 1::16, 119, 7, "my_node", 0::32, 5::32>>)
    y = :erlang.binary_to_term(<<131, 90, 2::16, 119, 7, "my_node", 0::32, 5::32, 0::32>>)

    result = ^x = y

    # The two references are equal, so their bytes tell which one the match returns.
    assert :erlang.term_to_binary(result) == :erlang.term_to_binary(y)
  end

  describe "variable pattern" do
    # x = 2
    test "variable pattern == anything" do
      result = x = 2

      assert result == 2
      assert x == 2
    end

    # [x, x] = [1, 1]
    test "multiple variables with the same name being matched to the same value" do
      result = [x, x] = [1, 1]

      assert result == [1, 1]
      assert x == 1
    end

    # [x, x] = [1, 2]
    test "multiple variables with the same name being matched to the different values" do
      assert_error MatchError, build_match_error_msg([1, 2]), fn ->
        [x, x] = wrap_term([1, 2])
      end
    end

    # [x, x] = [0, 1]
    test "multiple variables with the same name being matched to zero and a different value" do
      assert_error MatchError, build_match_error_msg([0, 1]), fn ->
        [x, x] = wrap_term([0, 1])
      end
    end

    # [x, x] = [0, 0]
    test "multiple variables with the same name being matched to zero twice" do
      result = [x, x] = wrap_term([0, 0])

      assert result == [0, 0]
      assert x == 0
    end

    # [x, x] = [%{a: 1}, %{a: 1, b: 2}]
    #
    # The expected message is built with Kernel.inspect/1 rather than
    # build_match_error_msg/1, because the latter sorts map keys (sort_maps: true)
    # while a real MatchError message does not. Both engines print map keys in
    # their own unsorted order, so each side asserts against its own inspect.
    test "multiple variables with the same name being matched to a map and its superset" do
      right = [%{a: 1}, %{a: 1, b: 2}]
      expected_msg = "no match of right hand side value:\n\n    #{inspect(right)}\n"

      assert_error MatchError, expected_msg, fn ->
        [x, x] = wrap_term(right)
      end
    end
  end

  # IMPORTANT!
  # Each test here has a related JavaScript test in test/javascript/ex_js_consistency/interpreter/match_operator_test.mjs
  # ("utf8 type modifier" section).
  describe "bitstring type, utf8 type modifier" do
    test "one-byte code point" do
      <<x::utf8, rest::binary>> = wrap_term("abc")

      assert x == 97
      assert rest == "bc"
    end

    test "two-byte code point" do
      <<x::utf8, rest::binary>> = wrap_term("élo")

      assert x == 233
      assert rest == "lo"
    end

    test "three-byte code point" do
      <<x::utf8, rest::binary>> = wrap_term("日本")

      assert x == 26_085
      assert rest == "本"
    end

    test "four-byte code point" do
      <<x::utf8, rest::binary>> = wrap_term("😀a")

      assert x == 128_512
      assert rest == "a"
    end

    test "multiple utf8 segments" do
      <<x::utf8, y::utf8, rest::binary>> = wrap_term("héllo")

      assert x == 104
      assert y == 233
      assert rest == "llo"
    end

    test "literal code point that matches" do
      <<?a::utf8, rest::binary>> = wrap_term("abc")

      assert rest == "bc"
    end

    test "a sequence needs no byte alignment" do
      <<1::1, x::utf8, _rest::bitstring>> = wrap_term(<<1::1, "a">>)

      assert x == 97
    end

    test "byte order mark after a byte" do
      <<?a::utf8, x::utf8>> = wrap_term(<<"a", 0xEF, 0xBB, 0xBF>>)

      assert x == 65_279
    end

    test "literal code point that doesn't match" do
      assert_error MatchError, build_match_error_msg("abc"), fn ->
        <<?z::utf8, _rest::binary>> = wrap_term("abc")
      end
    end

    test "invalid utf8 bytes" do
      assert_error MatchError, build_match_error_msg(<<0xFF, 0xFE>>), fn ->
        <<_x::utf8, _rest::binary>> = wrap_term(<<0xFF, 0xFE>>)
      end
    end

    test "empty bitstring" do
      assert_error MatchError, build_match_error_msg(""), fn ->
        <<_x::utf8, _rest::binary>> = wrap_term("")
      end
    end

    test "truncated sequence" do
      assert_error MatchError, build_match_error_msg(<<0xC3>>), fn ->
        <<_x::utf8, _rest::binary>> = wrap_term(<<0xC3>>)
      end
    end

    test "surrogate is invalid" do
      assert_error MatchError, build_match_error_msg(<<0xED, 0xA0, 0x80>>), fn ->
        <<_x::utf8, _rest::binary>> = wrap_term(<<0xED, 0xA0, 0x80>>)
      end
    end

    test "overlong encoding is invalid" do
      assert_error MatchError, build_match_error_msg(<<0xC0, 0xAF>>), fn ->
        <<_x::utf8, _rest::binary>> = wrap_term(<<0xC0, 0xAF>>)
      end
    end

    test "leftover bits after the sequence" do
      assert_error MatchError, build_match_error_msg("ab"), fn ->
        <<_x::utf8>> = wrap_term("ab")
      end
    end
  end

  # Each test here has a related JavaScript test in test/javascript/ex_js_consistency/interpreter/match_operator_test.mjs
  # ("utf16 type modifier" section).
  describe "bitstring type, utf16 type modifier" do
    test "variable" do
      <<x::utf16, rest::binary>> = wrap_term(<<0, 97, 1>>)

      assert x == 97
      assert rest == <<1>>
    end

    test "literal code point that matches" do
      <<?a::utf16, rest::binary>> = wrap_term(<<0, 97, 1>>)

      assert rest == <<1>>
    end

    test "literal code point that doesn't match" do
      assert_error MatchError, build_match_error_msg(<<0, 97, 1>>), fn ->
        <<?z::utf16, _rest::binary>> = wrap_term(<<0, 97, 1>>)
      end
    end

    test "little-endian" do
      <<x::utf16-little, rest::binary>> = wrap_term(<<97, 0, 1>>)

      assert x == 97
      assert rest == <<1>>
    end

    test "surrogate pair" do
      <<x::utf16, rest::binary>> = wrap_term(<<0xD8, 0x3D, 0xDE, 0x00, 1>>)

      assert x == 128_512
      assert rest == <<1>>
    end

    test "lone surrogate" do
      assert_error MatchError, build_match_error_msg(<<0xD8, 0x3D, 0, 97>>), fn ->
        <<_x::utf16, _rest::binary>> = wrap_term(<<0xD8, 0x3D, 0, 97>>)
      end
    end

    test "too few bits" do
      assert_error MatchError, build_match_error_msg(<<0>>), fn ->
        <<_x::utf16, _rest::binary>> = wrap_term(<<0>>)
      end
    end

    test "a code point needs no byte alignment" do
      <<1::1, x::utf16, _rest::bitstring>> = wrap_term(<<1::1, 0, 97>>)

      assert x == 97
    end

    test "placeholder" do
      # credo:disable-for-next-line Credo.Check.Consistency.UnusedVariableNames
      <<_::utf16, rest::binary>> = wrap_term(<<0, 97, 1>>)

      assert rest == <<1>>
    end
  end

  # Each test here has a related JavaScript test in test/javascript/ex_js_consistency/interpreter/match_operator_test.mjs
  # ("utf32 type modifier" section).
  describe "bitstring type, utf32 type modifier" do
    test "variable" do
      <<x::utf32, rest::binary>> = wrap_term(<<0, 0, 0, 97, 1>>)

      assert x == 97
      assert rest == <<1>>
    end

    test "literal code point that matches" do
      <<?a::utf32, rest::binary>> = wrap_term(<<0, 0, 0, 97, 1>>)

      assert rest == <<1>>
    end

    test "literal code point that doesn't match" do
      assert_error MatchError, build_match_error_msg(<<0, 0, 0, 97, 1>>), fn ->
        <<?z::utf32, _rest::binary>> = wrap_term(<<0, 0, 0, 97, 1>>)
      end
    end

    test "little-endian" do
      <<x::utf32-little, rest::binary>> = wrap_term(<<97, 0, 0, 0, 1>>)

      assert x == 97
      assert rest == <<1>>
    end

    test "code point past 0x10FFFF" do
      assert_error MatchError, build_match_error_msg(<<0, 0x11, 0, 0>>), fn ->
        <<_x::utf32, _rest::binary>> = wrap_term(<<0, 0x11, 0, 0>>)
      end
    end

    test "too few bits" do
      assert_error MatchError, build_match_error_msg(<<0, 0, 97>>), fn ->
        <<_x::utf32, _rest::binary>> = wrap_term(<<0, 0, 97>>)
      end
    end
  end

  # Each test here has a related JavaScript test in test/javascript/ex_js_consistency/interpreter/match_operator_test.mjs
  # ("bitstring pattern, computed segment size" section).
  describe "bitstring pattern, computed segment size" do
    test "variable of the same pattern, binary segment" do
      <<n, x::binary-size(n), _rest::bitstring>> = wrap_term(<<2, 3, 4, 5>>)

      assert x == <<3, 4>>
    end

    test "variable of the same pattern, integer segment with a unit" do
      <<n, x::size(n)-unit(8), _rest::bitstring>> = wrap_term(<<2, 1, 2, 5>>)

      assert x == 258
    end

    test "variable of the same pattern, float segment" do
      <<n, x::float-size(n), _rest::bitstring>> = wrap_term(<<32, 1.0::float-size(32)>>)

      assert x == 1.0
    end

    test "expression" do
      <<n, x::binary-size(n + 1), _rest::bitstring>> = wrap_term(<<1, 3, 4, 5>>)

      assert x == <<3, 4>>
    end

    test "fails the match when the size can't be used" do
      right = wrap_term(<<1, 3, 4, 5>>)
      zero = wrap_term(0)
      float = wrap_term(1.0)

      # raises
      refute match?(<<n, _x::binary-size(div(n, ^zero)), _rest::bitstring>>, right)

      # negative
      refute match?(<<n, _x::binary-size(n - 2), _rest::bitstring>>, right)

      # not an integer
      refute match?(<<_n, _x::binary-size(^float), _rest::bitstring>>, right)

      # past the end
      refute match?(<<n, _x::binary-size(n + 3), _rest::bitstring>>, right)
    end
  end

  describe "named function params" do
    test "(a = 1)" do
      assert Module1.test_a(1) == %{a: 1}
    end

    test "(1 = a)" do
      assert Module1.test_b(1) == %{a: 1}
    end

    test "(a = b = 1)" do
      assert Module1.test_c(1) == %{a: 1, b: 1}
    end

    test "(a = 1 = b)" do
      assert Module1.test_d(1) == %{a: 1, b: 1}
    end
  end
end
