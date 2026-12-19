defmodule Hologram.ExJsConsistency.Erlang.BinaryTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/binary_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @binary <<5, 19, 72, 33>>

  # Erlang/OTP 28+ returns a more specific error message for invalid scope in
  # :binary.match/3 and :binary.matches/3. Erlang/OTP 27 on Unix with Elixir 1.18.x
  # also returned it; other combinations return "invalid options".
  defp binary_match_invalid_scope_error_msg do
    otp_release = String.to_integer(System.otp_release())
    %{major: major, minor: minor} = Version.parse!(System.version())
    elixir_1_18? = major == 1 and minor == 18
    {os_type, _os_name} = :os.type()

    if otp_release >= 28 or (os_type == :unix and otp_release == 27 and elixir_1_18?) do
      build_argument_error_msg(3, "specified part is not wholly inside binary")
    else
      build_argument_error_msg(3, "invalid options")
    end
  end

  describe "at/2" do
    test "returns first byte" do
      assert :binary.at(@binary, 0) == 5
    end

    test "returns middle byte" do
      assert :binary.at(@binary, 1) == 19
    end

    test "returns last byte" do
      assert :binary.at(@binary, 3) == 33
    end

    test "raises ArgumentError when position is out of range" do
      assert_error ArgumentError, "argument error", fn ->
        :binary.at(@binary, 4)
      end
    end

    test "raises ArgumentError when subject is nil" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   fn -> :binary.at(nil, 0) end
    end

    test "raises ArgumentError when bitstring is not a binary" do
      subject = <<1::1, 0::1, 1::1>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   fn -> :binary.at(subject, 0) end
    end

    test "raises ArgumentError when position is nil" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   fn -> :binary.at(@binary, nil) end
    end

    test "raises ArgumentError when position is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   fn -> :binary.at(@binary, -1) end
    end

    test "error frame carries args and error_info" do
      subject = wrap_term(:abc)

      top_frame =
        try do
          :binary.at(subject, 0)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:binary, :at, [:abc, 0], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for an out-of-range position" do
      subject = wrap_term("abc")

      top_frame =
        try do
          :binary.at(subject, 10)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :at, ["abc", 10], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "compile_pattern/1" do
    # With valid input

    test "single binary pattern returns Boyer-Moore compiled pattern tuple" do
      result = :binary.compile_pattern("Hello")

      assert is_tuple(result)
      assert elem(result, 0) == :bm
      assert is_reference(elem(result, 1))
    end

    test "list of binary patterns returns Aho-Corasick compiled pattern tuple" do
      result = :binary.compile_pattern(["He", "llo"])

      assert is_tuple(result)
      assert elem(result, 0) == :ac
      assert is_reference(elem(result, 1))
    end

    test "list with single element returns Boyer-Moore compiled pattern tuple" do
      result = :binary.compile_pattern(["Hello"])

      assert is_tuple(result)
      assert elem(result, 0) == :bm
      assert is_reference(elem(result, 1))
    end

    # Errors with direct pattern

    test "raises ArgumentError when pattern is not bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid pattern"),
                   fn -> :binary.compile_pattern(1) end
    end

    test "raises ArgumentError when pattern is non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid pattern"),
                   fn -> :binary.compile_pattern(<<1::1, 0::1, 1::1>>) end
    end

    test "raises ArgumentError when pattern is empty binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid pattern"),
                   fn -> :binary.compile_pattern("") end
    end

    test "raises ArgumentError when pattern is empty list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid pattern"),
                   fn -> :binary.compile_pattern([]) end
    end

    test "raises ArgumentError when pattern is improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid pattern"),
                   fn -> :binary.compile_pattern(["Hello" | "World"]) end
    end

    # Errors with list containing invalid item

    test "raises ArgumentError when pattern is list containing non-bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid pattern"),
                   fn -> :binary.compile_pattern(["Hello", 1]) end
    end

    test "raises ArgumentError when pattern is list containing non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid pattern"),
                   fn -> :binary.compile_pattern(["Hello", <<1::1, 0::1, 1::1>>]) end
    end

    test "raises ArgumentError when pattern is list containing empty binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid pattern"),
                   fn -> :binary.compile_pattern(["Hello", ""]) end
    end

    test "raises ArgumentError when pattern is list containing empty list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid pattern"),
                   fn -> :binary.compile_pattern(["Hello", []]) end
    end

    test "error frame carries args and error_info" do
      pattern = wrap_term("")

      top_frame =
        try do
          :binary.compile_pattern(pattern)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :compile_pattern, [""], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "copy/1" do
    test "text" do
      assert :binary.copy("hello") == "hello"
    end

    test "empty binary" do
      assert :binary.copy("") == ""
    end

    test "binary that isn't valid UTF-8" do
      assert :binary.copy(<<255>>) == <<255>>
    end

    test "part of a larger binary" do
      part = binary_part(wrap_term("abcde"), 1, 3)

      assert :binary.copy(part) == "bcd"
    end

    test "part that starts mid-byte" do
      <<_skipped::3, part::binary-size(2), _rest::bitstring>> = wrap_term(<<255, 1, 2, 3>>)

      assert :binary.copy(part) == <<248, 8>>
    end

    test "raises ArgumentError if the argument is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:binary, :copy, [:abc]}
    end

    test "raises ArgumentError if the argument is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   {:binary, :copy, [<<1::1, 0::1, 1::1>>]}
    end

    test "error frame carries args and error_info" do
      subject = wrap_term(:abc)

      top_frame =
        try do
          :binary.copy(subject)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:binary, :copy, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "copy/2" do
    test "text-based, empty binary, zero times" do
      assert :binary.copy("", 0) == ""
    end

    test "text-based, empty binary, one time" do
      assert :binary.copy("", 1) == ""
    end

    test "text-based, empty binary, multiple times" do
      assert :binary.copy("", 3) == ""
    end

    test "text-based, non-empty binary, zero times" do
      assert :binary.copy("hello", 0) == ""
    end

    test "text-based, non-empty binary, one time" do
      assert :binary.copy("hello", 1) == "hello"
    end

    test "text-based, non-empty binary, multiple times" do
      assert :binary.copy("hello", 3) == "hellohellohello"
    end

    test "bytes-based, empty binary, zero times" do
      assert :binary.copy(<<>>, 0) == <<>>
    end

    test "bytes-based, empty binary, one time" do
      assert :binary.copy(<<>>, 1) == <<>>
    end

    test "bytes-based, empty binary, multiple times" do
      assert :binary.copy(<<>>, 3) == <<>>
    end

    test "bytes-based, non-empty binary, zero times" do
      assert :binary.copy(<<65, 66, 67>>, 0) == <<>>
    end

    test "bytes-based, non-empty binary, one time" do
      assert :binary.copy(<<65, 66, 67>>, 1) == <<65, 66, 67>>
    end

    test "bytes-based, non-empty binary, multiple times" do
      result = :binary.copy(<<65, 66, 67>>, 3)
      expected = <<65, 66, 67, 65, 66, 67, 65, 66, 67>>

      assert result == expected
    end

    test "bytes-based, binary that isn't valid UTF-8, text already read, multiple times" do
      assert :binary.copy(<<255, 254>>, 2) == <<255, 254, 255, 254>>
    end

    test "empty binary, the largest count" do
      assert :binary.copy("", 2 ** 64 - 1) == ""
    end

    test "raises ArgumentError if the first argument is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:binary, :copy, [:abc, 3]}
    end

    test "raises ArgumentError if the first argument is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   {:binary, :copy, [<<1::1, 0::1, 1::1>>, 3]}
    end

    test "raises ArgumentError if the second argument is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:binary, :copy, ["hello", :abc]}
    end

    test "raises ArgumentError if count is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:binary, :copy, ["hello", -1]}
    end

    test "raises ArgumentError if count doesn't fit in 64 bits" do
      assert_error ArgumentError, "argument error", {:binary, :copy, ["a", 2 ** 64]}
    end

    test "raises ArgumentError if count doesn't fit in 64 bits and the binary is empty" do
      assert_error ArgumentError, "argument error", {:binary, :copy, ["", 2 ** 64]}
    end

    # The BEAM raises system_limit at this size before allocating anything. Never test a smaller count
    # that is still too large, the BEAM would try to allocate the result.
    test "raises SystemLimitError if the result is too large, text-based" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:binary, :copy, ["ab", 2 ** 61]}
    end

    test "raises SystemLimitError if the result is too large, bytes-based" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:binary, :copy, [<<255, 254>>, 2 ** 61]}
    end

    test "error frame carries args and error_info" do
      subject = wrap_term(:abc)

      top_frame =
        try do
          :binary.copy(subject, -1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :copy, [:abc, -1], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "decode_unsigned/1" do
    test "empty binary" do
      assert :binary.decode_unsigned("") == 0
    end

    test "single byte" do
      assert :binary.decode_unsigned(<<255>>) == 255
    end

    test "leading zeros" do
      assert :binary.decode_unsigned(<<0, 0, 1>>) == 1
    end

    test "several bytes" do
      assert :binary.decode_unsigned(<<2, 3, 4>>) == 131_844
    end

    test "all zeros" do
      assert :binary.decode_unsigned(<<0, 0, 0>>) == 0
    end

    test "big integer" do
      assert :binary.decode_unsigned(<<1, 2, 3, 4, 5, 6, 7, 8, 9>>) == 18_591_708_106_338_011_145
    end

    test "ten zeros and a one" do
      assert :binary.decode_unsigned(<<0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1>>) == 1
    end

    test "2^53 - 1" do
      assert :binary.decode_unsigned(<<31, 255, 255, 255, 255, 255, 255>>) ==
               9_007_199_254_740_991
    end

    test "2^53" do
      assert :binary.decode_unsigned(<<32, 0, 0, 0, 0, 0, 0>>) == 9_007_199_254_740_992
    end

    test "part that starts mid-byte" do
      <<_skipped::3, part::binary-size(2), _rest::bitstring>> = wrap_term(<<255, 1, 2, 3>>)

      assert :binary.decode_unsigned(part) == 63_496
    end

    test "raises ArgumentError if the argument is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:binary, :decode_unsigned, [:abc]}
    end

    test "raises ArgumentError if the argument is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   {:binary, :decode_unsigned, [<<1::1, 0::1, 1::1>>]}
    end

    test "error frame carries args and error_info" do
      subject = wrap_term(:abc)

      top_frame =
        try do
          :binary.decode_unsigned(subject)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :decode_unsigned, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "decode_unsigned/2" do
    test "empty binary, big" do
      assert :binary.decode_unsigned("", :big) == 0
    end

    test "empty binary, little" do
      assert :binary.decode_unsigned("", :little) == 0
    end

    test "single byte, big" do
      assert :binary.decode_unsigned(<<255>>, :big) == 255
    end

    test "single byte, little" do
      assert :binary.decode_unsigned(<<255>>, :little) == 255
    end

    test "leading zeros, big" do
      assert :binary.decode_unsigned(<<0, 0, 1>>, :big) == 1
    end

    test "leading zeros, little" do
      assert :binary.decode_unsigned(<<0, 0, 1>>, :little) == 65_536
    end

    test "several bytes, big" do
      assert :binary.decode_unsigned(<<2, 3, 4>>, :big) == 131_844
    end

    test "several bytes, little" do
      assert :binary.decode_unsigned(<<2, 3, 4>>, :little) == 262_914
    end

    test "all zeros, big" do
      assert :binary.decode_unsigned(<<0, 0, 0>>, :big) == 0
    end

    test "all zeros, little" do
      assert :binary.decode_unsigned(<<0, 0, 0>>, :little) == 0
    end

    test "big integer, big" do
      assert :binary.decode_unsigned(<<1, 2, 3, 4, 5, 6, 7, 8, 9>>, :big) ==
               18_591_708_106_338_011_145
    end

    test "big integer, little" do
      assert :binary.decode_unsigned(<<1, 2, 3, 4, 5, 6, 7, 8, 9>>, :little) ==
               166_599_134_359_138_271_745
    end

    test "ten zeros and a one, big" do
      assert :binary.decode_unsigned(<<0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1>>, :big) == 1
    end

    test "ten zeros and a one, little" do
      assert :binary.decode_unsigned(<<0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1>>, :little) ==
               1_208_925_819_614_629_174_706_176
    end

    test "2^53 - 1, big" do
      assert :binary.decode_unsigned(<<31, 255, 255, 255, 255, 255, 255>>, :big) ==
               9_007_199_254_740_991
    end

    test "2^53 - 1, little" do
      assert :binary.decode_unsigned(<<255, 255, 255, 255, 255, 255, 31>>, :little) ==
               9_007_199_254_740_991
    end

    test "2^53, big" do
      assert :binary.decode_unsigned(<<32, 0, 0, 0, 0, 0, 0>>, :big) == 9_007_199_254_740_992
    end

    test "2^53, little" do
      assert :binary.decode_unsigned(<<0, 0, 0, 0, 0, 0, 32>>, :little) == 9_007_199_254_740_992
    end

    test "part that starts mid-byte, big" do
      <<_skipped::3, part::binary-size(2), _rest::bitstring>> = wrap_term(<<255, 1, 2, 3>>)

      assert :binary.decode_unsigned(part, :big) == 63_496
    end

    test "part that starts mid-byte, little" do
      <<_skipped::3, part::binary-size(2), _rest::bitstring>> = wrap_term(<<255, 1, 2, 3>>)

      assert :binary.decode_unsigned(part, :little) == 2296
    end

    test "raises ArgumentError if the first argument is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:binary, :decode_unsigned, [:abc, :big]}
    end

    test "raises ArgumentError if the first argument is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   {:binary, :decode_unsigned, [<<1::1, 0::1, 1::1>>, :big]}
    end

    test "raises ArgumentError if the endianness is an unknown atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "must be 'big' or 'little'"),
                   {:binary, :decode_unsigned, ["a", :abc]}
    end

    test "raises ArgumentError if the endianness is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "must be 'big' or 'little'"),
                   {:binary, :decode_unsigned, ["a", "big"]}
    end

    test "raises ArgumentError if both arguments are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a binary"},
                     {2, "must be 'big' or 'little'"}
                   ]),
                   {:binary, :decode_unsigned, [:abc, :abc]}
    end

    test "error frame carries args and error_info" do
      subject = wrap_term(:abc)

      top_frame =
        try do
          :binary.decode_unsigned(subject, :big)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :decode_unsigned, [:abc, :big],
                [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "encode_unsigned/1" do
    test "zero" do
      assert :binary.encode_unsigned(0) == <<0>>
    end

    test "one" do
      assert :binary.encode_unsigned(1) == <<1>>
    end

    test "largest single byte" do
      assert :binary.encode_unsigned(255) == <<255>>
    end

    test "smallest two bytes" do
      assert :binary.encode_unsigned(256) == <<1, 0>>
    end

    test "trailing zero bytes" do
      assert :binary.encode_unsigned(65_536) == <<1, 0, 0>>
    end

    test "2^53 - 1" do
      assert :binary.encode_unsigned(9_007_199_254_740_991) ==
               <<31, 255, 255, 255, 255, 255, 255>>
    end

    test "2^53" do
      assert :binary.encode_unsigned(9_007_199_254_740_992) == <<32, 0, 0, 0, 0, 0, 0>>
    end

    test "2^70 + 5" do
      assert :binary.encode_unsigned(1_180_591_620_717_411_303_429) ==
               <<64, 0, 0, 0, 0, 0, 0, 0, 5>>
    end

    test "raises ArgumentError if the argument is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:binary, :encode_unsigned, [-1]}
    end

    test "raises ArgumentError if the argument is a negative big integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:binary, :encode_unsigned, [-1_180_591_620_717_411_303_429]}
    end

    test "raises ArgumentError if the argument is a float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:binary, :encode_unsigned, [1.0]}
    end

    test "raises ArgumentError if the argument is an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:binary, :encode_unsigned, [:abc]}
    end

    test "error frame carries args and error_info" do
      value = wrap_term(:abc)

      top_frame =
        try do
          :binary.encode_unsigned(value)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :encode_unsigned, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "encode_unsigned/2" do
    test "zero, big" do
      assert :binary.encode_unsigned(0, :big) == <<0>>
    end

    test "zero, little" do
      assert :binary.encode_unsigned(0, :little) == <<0>>
    end

    test "one, big" do
      assert :binary.encode_unsigned(1, :big) == <<1>>
    end

    test "one, little" do
      assert :binary.encode_unsigned(1, :little) == <<1>>
    end

    test "largest single byte, big" do
      assert :binary.encode_unsigned(255, :big) == <<255>>
    end

    test "largest single byte, little" do
      assert :binary.encode_unsigned(255, :little) == <<255>>
    end

    test "smallest two bytes, big" do
      assert :binary.encode_unsigned(256, :big) == <<1, 0>>
    end

    test "smallest two bytes, little" do
      assert :binary.encode_unsigned(256, :little) == <<0, 1>>
    end

    test "trailing zero bytes, big" do
      assert :binary.encode_unsigned(65_536, :big) == <<1, 0, 0>>
    end

    test "trailing zero bytes, little" do
      assert :binary.encode_unsigned(65_536, :little) == <<0, 0, 1>>
    end

    test "2^53 - 1, big" do
      assert :binary.encode_unsigned(9_007_199_254_740_991, :big) ==
               <<31, 255, 255, 255, 255, 255, 255>>
    end

    test "2^53 - 1, little" do
      assert :binary.encode_unsigned(9_007_199_254_740_991, :little) ==
               <<255, 255, 255, 255, 255, 255, 31>>
    end

    test "2^53, big" do
      assert :binary.encode_unsigned(9_007_199_254_740_992, :big) == <<32, 0, 0, 0, 0, 0, 0>>
    end

    test "2^53, little" do
      assert :binary.encode_unsigned(9_007_199_254_740_992, :little) == <<0, 0, 0, 0, 0, 0, 32>>
    end

    test "2^70 + 5, big" do
      assert :binary.encode_unsigned(1_180_591_620_717_411_303_429, :big) ==
               <<64, 0, 0, 0, 0, 0, 0, 0, 5>>
    end

    test "2^70 + 5, little" do
      assert :binary.encode_unsigned(1_180_591_620_717_411_303_429, :little) ==
               <<5, 0, 0, 0, 0, 0, 0, 0, 64>>
    end

    test "raises ArgumentError if the first argument is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:binary, :encode_unsigned, [-1, :big]}
    end

    test "raises ArgumentError if the first argument is a negative big integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:binary, :encode_unsigned, [-1_180_591_620_717_411_303_429, :big]}
    end

    test "raises ArgumentError if the first argument is a float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:binary, :encode_unsigned, [1.0, :big]}
    end

    test "raises ArgumentError if the first argument is an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:binary, :encode_unsigned, [:abc, :big]}
    end

    test "raises ArgumentError if the endianness is an unknown atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "must be 'big' or 'little'"),
                   {:binary, :encode_unsigned, [1, :abc]}
    end

    test "raises ArgumentError if the endianness is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "must be 'big' or 'little'"),
                   {:binary, :encode_unsigned, [1, "big"]}
    end

    test "raises ArgumentError if both arguments are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "out of range"},
                     {2, "must be 'big' or 'little'"}
                   ]),
                   {:binary, :encode_unsigned, [-1, :abc]}
    end

    test "error frame carries args and error_info" do
      value = wrap_term(:abc)

      top_frame =
        try do
          :binary.encode_unsigned(value, :big)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :encode_unsigned, [:abc, :big],
                [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "first/1" do
    test "returns first byte of a single-byte binary" do
      assert :binary.first(<<42>>) == 42
    end

    test "returns first byte of a multi-byte binary" do
      assert :binary.first(<<5, 4, 3>>) == 5
    end

    test "returns first byte of a text-based binary" do
      assert :binary.first("ELIXIR") == 69
    end

    test "returns first byte of UTF-8 multi-byte character" do
      assert :binary.first("é") == 195
    end

    test "raises ArgumentError if subject is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:binary, :first, [123]}
    end

    test "raises ArgumentError if subject is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   {:binary, :first, [<<1::1, 0::1, 1::1>>]}
    end

    test "raises ArgumentError if subject is an empty binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "a zero-sized binary is not allowed"),
                   {:binary, :first, [<<>>]}
    end

    test "error frame carries args and error_info" do
      subject = wrap_term("")

      top_frame =
        try do
          :binary.first(subject)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:binary, :first, [""], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "last/1" do
    test "returns last byte of a single-byte binary" do
      assert :binary.last(<<42>>) == 42
    end

    test "returns last byte of a multi-byte binary" do
      assert :binary.last(@binary) == 33
    end

    test "returns last byte of a text-based binary" do
      assert :binary.last("ELIXIR") == 82
    end

    test "returns last byte of UTF-8 multi-byte character" do
      assert :binary.last("é") == 169
    end

    test "raises ArgumentError if subject is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:binary, :last, [:abc]}
    end

    test "raises ArgumentError if subject is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   {:binary, :last, [<<1::1, 0::1, 1::1>>]}
    end

    test "raises ArgumentError if subject is an empty binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "a zero-sized binary is not allowed"),
                   {:binary, :last, [""]}
    end

    test "error frame carries args and error_info" do
      subject = wrap_term("")

      top_frame =
        try do
          :binary.last(subject)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:binary, :last, [""], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "list_to_bin/1" do
    test "returns an empty binary for an empty list" do
      assert :binary.list_to_bin([]) == ""
    end

    test "returns the binary of a list with one binary" do
      assert :binary.list_to_bin(["abc"]) == "abc"
    end

    test "joins binaries, bytes and nested lists" do
      assert :binary.list_to_bin(["a", 98, [99 | "d"]]) == "abcd"
    end

    test "joins an improper list with a binary tail" do
      assert :binary.list_to_bin(["a" | "b"]) == "ab"
    end

    test "joins bytes that aren't valid UTF-8" do
      assert :binary.list_to_bin([255, <<254, 253>>]) == <<255, 254, 253>>
    end

    test "raises ArgumentError when the argument is an empty binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:binary, :list_to_bin, [""]}
    end

    test "raises ArgumentError when the argument is a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:binary, :list_to_bin, ["abc"]}
    end

    test "raises ArgumentError when the argument is an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:binary, :list_to_bin, [:a]}
    end

    test "raises ArgumentError when the list contains an integer greater than 255" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:binary, :list_to_bin, [[256]]}
    end

    test "raises ArgumentError when the list contains a negative integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:binary, :list_to_bin, [[-1]]}
    end

    test "raises ArgumentError when an improper list has an integer tail" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:binary, :list_to_bin, [[1 | 2]]}
    end

    test "raises ArgumentError when the list contains an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:binary, :list_to_bin, [[:a]]}
    end

    test "raises ArgumentError when the list contains a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:binary, :list_to_bin, [[<<1::3>>]]}
    end

    test "error frame carries args and error_info" do
      io_list = wrap_term([:a])

      top_frame =
        try do
          :binary.list_to_bin(io_list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :list_to_bin, [[:a]], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "longest_common_prefix/1" do
    test "returns 0 for one empty binary" do
      assert :binary.longest_common_prefix([""]) == 0
    end

    test "returns the byte size of the only binary" do
      assert :binary.longest_common_prefix(["abc"]) == 3
    end

    test "binaries that differ only in the last byte" do
      assert :binary.longest_common_prefix(["abc", "abd"]) == 2
    end

    test "binaries that differ only in the first byte" do
      assert :binary.longest_common_prefix(["xbc", "abc"]) == 0
    end

    test "returns 0 when one of the binaries is empty" do
      assert :binary.longest_common_prefix(["", "a"]) == 0
    end

    test "the first binary is at both ends of the second one" do
      assert :binary.longest_common_prefix(["abc", "abcabc"]) == 3
    end

    test "the first binary is only at the end of the second one" do
      assert :binary.longest_common_prefix(["abc", "bcabc"]) == 0
    end

    test "keeps the shortest match when the last binary has it" do
      assert :binary.longest_common_prefix(["abcd", "abcx", "abyy"]) == 2
    end

    test "keeps the shortest match when a middle binary has it" do
      assert :binary.longest_common_prefix(["abcd", "abyy", "abcx"]) == 2
    end

    test "counts bytes, not characters" do
      assert :binary.longest_common_prefix(["é", "è"]) == 1
    end

    test "part that starts mid-byte" do
      <<_skipped::3, part::binary-size(2), _rest::bitstring>> = wrap_term(<<255, 1, 2, 3>>)

      assert :binary.longest_common_prefix([part, <<248, 9>>]) == 1
    end

    test "raises ArgumentError when the list is empty" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_prefix, [[]]}
    end

    test "raises ArgumentError when the list is improper" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_prefix, [["a" | "b"]]}
    end

    test "raises ArgumentError when the list contains an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_prefix, [["a", :b]]}
    end

    test "raises ArgumentError when the list contains an atom after an empty binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_prefix, [["", :a]]}
    end

    test "raises ArgumentError when the list contains a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_prefix, [["a", <<1::3>>]]}
    end

    test "raises ArgumentError when the list contains a nested list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_prefix, [["a", ["b"]]]}
    end

    test "raises ArgumentError when the argument is a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_prefix, ["abc"]}
    end

    test "raises ArgumentError when the argument is an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_prefix, [:a]}
    end

    test "error frame carries args and error_info" do
      binaries = wrap_term([:a])

      top_frame =
        try do
          :binary.longest_common_prefix(binaries)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :longest_common_prefix, [[:a]],
                [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "longest_common_suffix/1" do
    test "returns 0 for one empty binary" do
      assert :binary.longest_common_suffix([""]) == 0
    end

    test "returns the byte size of the only binary" do
      assert :binary.longest_common_suffix(["abc"]) == 3
    end

    test "binaries that differ only in the last byte" do
      assert :binary.longest_common_suffix(["abc", "abd"]) == 0
    end

    test "binaries that differ only in the first byte" do
      assert :binary.longest_common_suffix(["xbc", "abc"]) == 2
    end

    test "returns 0 when one of the binaries is empty" do
      assert :binary.longest_common_suffix(["", "a"]) == 0
    end

    test "the first binary is at both ends of the second one" do
      assert :binary.longest_common_suffix(["abc", "abcabc"]) == 3
    end

    test "the first binary is only at the end of the second one" do
      assert :binary.longest_common_suffix(["abc", "bcabc"]) == 3
    end

    test "keeps the shortest match when the last binary has it" do
      assert :binary.longest_common_suffix(["dcba", "xcba", "yyba"]) == 2
    end

    test "keeps the shortest match when a middle binary has it" do
      assert :binary.longest_common_suffix(["dcba", "yyba", "xcba"]) == 2
    end

    test "counts bytes, not characters" do
      assert :binary.longest_common_suffix(["é", "è"]) == 0
    end

    test "part that starts mid-byte" do
      <<_skipped::3, part::binary-size(2), _rest::bitstring>> = wrap_term(<<255, 1, 2, 3>>)

      assert :binary.longest_common_suffix([part, <<9, 8>>]) == 1
    end

    test "raises ArgumentError when the list is empty" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_suffix, [[]]}
    end

    test "raises ArgumentError when the list is improper" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_suffix, [["a" | "b"]]}
    end

    test "raises ArgumentError when the list contains an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_suffix, [["a", :b]]}
    end

    test "raises ArgumentError when the list contains an atom after an empty binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_suffix, [["", :a]]}
    end

    test "raises ArgumentError when the list contains a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_suffix, [["a", <<1::3>>]]}
    end

    test "raises ArgumentError when the list contains a nested list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_suffix, [["a", ["b"]]]}
    end

    test "raises ArgumentError when the argument is a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_suffix, ["abc"]}
    end

    test "raises ArgumentError when the argument is an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a flat list of binaries"),
                   {:binary, :longest_common_suffix, [:a]}
    end

    test "error frame carries args and error_info" do
      binaries = wrap_term([:a])

      top_frame =
        try do
          :binary.longest_common_suffix(binaries)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :longest_common_suffix, [[:a]],
                [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "match/2" do
    test "delegates to match/3 with empty options" do
      # Verifies default options (no :global) - finds first match only
      assert :binary.match("hello world world", "world") == {6, 5}
    end

    test "error frame carries args and error_info" do
      pattern = wrap_term(:bad)

      top_frame =
        try do
          :binary.match("abc", pattern)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :match, ["abc", :bad], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "match/3" do
    # Finding patterns

    test "finds single pattern at start" do
      assert :binary.match("the rain in spain", "the", []) == {0, 3}
    end

    test "finds single pattern in middle" do
      assert :binary.match("the rain in spain", "ain", []) == {5, 3}
    end

    test "finds single pattern at end" do
      assert :binary.match("hello world", "world", []) == {6, 5}
    end

    test "returns nomatch when pattern not found" do
      assert :binary.match("hello world", "xyz", []) == :nomatch
    end

    test "finds first occurrence when multiple matches exist" do
      assert :binary.match("abcabc", "abc", []) == {0, 3}
    end

    test "works with multi-byte patterns" do
      assert :binary.match("foo123bar", "123", []) == {3, 3}
    end

    test "finds first match with multiple patterns" do
      assert :binary.match("abcde", ["bcde", "cd"], []) == {1, 4}
    end

    test "returns longest match when patterns start at same position" do
      assert :binary.match("abcde", ["ab", "abcd"], []) == {0, 4}
    end

    test "returns longest match with three or more overlapping patterns" do
      assert :binary.match("abcdefgh", ["ab", "abc", "abcd", "abcde"], []) == {0, 5}
    end

    test "works with compiled pattern" do
      compiled = :binary.compile_pattern("world")

      assert :binary.match("hello world", compiled, []) == {6, 5}
    end

    test "works with bytes-based binary" do
      assert :binary.match(<<1, 2, 3, 4, 5>>, <<3, 4>>, []) == {2, 2}
    end

    test "returns nomatch when subject is empty" do
      assert :binary.match("", "a", []) == :nomatch
    end

    test "returns nomatch when pattern is longer than subject" do
      assert :binary.match("ab", "abcdef", []) == :nomatch
    end

    # Scope option - valid cases

    test "returns nomatch when pattern exists but not within scope" do
      assert :binary.match("hello world", "world", scope: {0, 3}) == :nomatch
    end

    test "respects scope start position" do
      assert :binary.match("the rain in spain", "ain", scope: {5, 8}) == {5, 3}
    end

    test "finds match at start of scope" do
      assert :binary.match("abcdef", "cd", scope: {2, 4}) == {2, 2}
    end

    test "returns nomatch when pattern outside scope" do
      assert :binary.match("hello world", "world", scope: {0, 5}) == :nomatch
    end

    test "returns nomatch when scope length is zero" do
      assert :binary.match("hello", "h", scope: {0, 0}) == :nomatch
    end

    test "accepts negative scope length (reverse part)" do
      subject = "hello world"
      opts = [scope: {byte_size(subject), -5}]

      assert :binary.match(subject, "world", opts) == {6, 5}
    end

    # With empty options list

    test "works with empty options list" do
      assert :binary.match("test", "es", []) == {1, 2}
    end

    # Input validation

    test "raises ArgumentError if subject is not a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:binary, :match, [:not_binary, "test", []]}
    end

    test "raises ArgumentError if subject is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   {:binary, :match, [<<1::1, 0::1, 1::1>>, "test", []]}
    end

    test "raises ArgumentError when pattern is empty" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   {:binary, :match, ["test", "", []]}
    end

    test "raises ArgumentError with empty pattern list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   {:binary, :match, ["test", [], []]}
    end

    test "raises ArgumentError if pattern is not a binary or list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   {:binary, :match, ["test", :invalid, []]}
    end

    test "raises ArgumentError if pattern list contains non-binary element" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   {:binary, :match, ["test", ["ok", :bad], []]}
    end

    test "raises ArgumentError with invalid compiled pattern reference" do
      invalid_ref = make_ref()

      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   {:binary, :match, ["test", {:bm, invalid_ref}, []]}
    end

    # Options validation

    test "raises ArgumentError if options is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :match, ["test", "es", :invalid]}
    end

    test "raises ArgumentError if options is an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :match, ["test", "es", [:global | :tail]]}
    end

    test "raises ArgumentError with unknown atom option" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :match, ["test", "es", [:unknown]]}
    end

    test "raises ArgumentError with malformed scope tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :match, ["test", "es", [scope: :bad]]}
    end

    test "raises ArgumentError when scope start exceeds subject length" do
      assert_error ArgumentError,
                   binary_match_invalid_scope_error_msg(),
                   {:binary, :match, ["test", "t", [scope: {10, 1}]]}
    end

    test "raises ArgumentError when scope extends beyond subject" do
      assert_error ArgumentError,
                   binary_match_invalid_scope_error_msg(),
                   {:binary, :match, ["test", "st", [scope: {0, 100}]]}
    end

    test "raises ArgumentError with negative scope start" do
      assert_error ArgumentError,
                   binary_match_invalid_scope_error_msg(),
                   {:binary, :match, ["test", "es", [scope: {-1, 2}]]}
    end

    test "raises ArgumentError when scope start plus negative length is below zero" do
      assert_error ArgumentError,
                   binary_match_invalid_scope_error_msg(),
                   {:binary, :match, ["test", "es", [scope: {0, -1}]]}
    end

    test "raises ArgumentError with non-integer scope start" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :match, ["test", "es", [scope: {:bad, 2}]]}
    end

    test "raises ArgumentError with non-integer scope length" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :match, ["test", "es", [scope: {0, :bad}]]}
    end

    test "error frame carries args and error_info" do
      pattern = wrap_term(:bad)

      top_frame =
        try do
          :binary.match("abc", pattern, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :match, ["abc", :bad, []], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for a scope not wholly inside the binary" do
      options = wrap_term(scope: {0, 10})

      top_frame =
        try do
          :binary.match("abc", "b", options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :match, ["abc", "b", [scope: {0, 10}]],
                [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "matches/2" do
    test "delegates to matches/3 with empty options" do
      assert :binary.matches("the rain in spain", "ai") == [{5, 2}, {14, 2}]
    end

    test "error frame carries args and error_info" do
      pattern = wrap_term(:bad)

      top_frame =
        try do
          :binary.matches("abc", pattern)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :matches, ["abc", :bad], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "matches/3" do
    # Finding patterns

    test "returns all non-overlapping matches" do
      assert :binary.matches("banana bandana", "ana", []) == [{1, 3}, {11, 3}]
    end

    test "returns non-overlapping repeated matches" do
      assert :binary.matches("aaaa", "aa", []) == [{0, 2}, {2, 2}]
    end

    test "prefers longer match when starting at same position" do
      assert :binary.matches("abcde", ["bcde", "bc", "de"], []) == [{1, 4}]
    end

    test "works with compiled pattern" do
      compiled = :binary.compile_pattern("ai")

      assert :binary.matches("the rain in spain", compiled, []) == [{5, 2}, {14, 2}]
    end

    test "works with bytes-based binary" do
      assert :binary.matches(<<1, 2, 3, 2, 3, 4>>, <<2, 3>>, []) == [{1, 2}, {3, 2}]
    end

    test "works with compiled Aho-Corasick pattern" do
      compiled = :binary.compile_pattern(["ab", "bc"])

      assert :binary.matches("zabcbc", compiled, []) == [{1, 2}, {4, 2}]
    end

    test "returns empty list when no matches" do
      assert :binary.matches("hello", "xyz", []) == []
    end

    test "returns empty list when subject is empty" do
      assert :binary.matches("", "a", []) == []
    end

    test "returns empty list when pattern is longer than subject" do
      assert :binary.matches("ab", "abcdef", []) == []
    end

    # Scope option

    test "finds matches only within scope" do
      assert :binary.matches("the rain in spain", "ai", scope: {4, 6}) == [{5, 2}]
    end

    test "returns empty list when scope length is zero" do
      assert :binary.matches("abc", "a", scope: {0, 0}) == []
    end

    test "supports negative scope length" do
      subject = "hello world"
      opts = [scope: {byte_size(subject), -5}]

      assert :binary.matches(subject, "wo", opts) == [{6, 2}]
    end

    # Input validation

    test "raises ArgumentError if subject is not a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:binary, :matches, [:not_binary, "a", []]}
    end

    test "raises ArgumentError if subject is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   {:binary, :matches, [<<1::1, 0::1, 1::1>>, "a", []]}
    end

    test "raises ArgumentError when pattern is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   {:binary, :matches, ["abc", "", []]}
    end

    test "raises ArgumentError with empty pattern list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   {:binary, :matches, ["test", [], []]}
    end

    test "raises ArgumentError if pattern list contains non-binary element" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   {:binary, :matches, ["test", ["ok", :bad], []]}
    end

    test "raises ArgumentError with missing compiled pattern data" do
      invalid_pattern = {:bm, make_ref()}

      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   fn -> :binary.matches("abc", invalid_pattern, []) end
    end

    # Options validation

    test "raises ArgumentError if options is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :matches, ["abc", "a", :bad]}
    end

    test "raises ArgumentError for improper list options" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :matches, ["abc", "a", [:scope | :tail]]}
    end

    test "raises ArgumentError when unsupported option provided" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :matches, ["abc", "a", [:global]]}
    end

    test "raises ArgumentError with malformed scope" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :matches, ["abc", "a", [scope: :bad]]}
    end

    test "raises ArgumentError when scope is out of range" do
      assert_error ArgumentError,
                   binary_match_invalid_scope_error_msg(),
                   {:binary, :matches, ["abc", "a", [scope: {10, 1}]]}
    end

    test "raises ArgumentError when scope extends beyond subject" do
      assert_error ArgumentError,
                   binary_match_invalid_scope_error_msg(),
                   {:binary, :matches, ["abc", "a", [scope: {0, 10}]]}
    end

    test "raises ArgumentError when scope start is negative" do
      assert_error ArgumentError,
                   binary_match_invalid_scope_error_msg(),
                   {:binary, :matches, ["abc", "a", [scope: {-1, 2}]]}
    end

    test "raises ArgumentError when scope start plus negative length is below zero" do
      assert_error ArgumentError,
                   binary_match_invalid_scope_error_msg(),
                   {:binary, :matches, ["abc", "a", [scope: {0, -1}]]}
    end

    test "raises ArgumentError when scope length is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :matches, ["abc", "a", [scope: {0, :bad}]]}
    end

    test "raises ArgumentError when scope elements are not integers" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   {:binary, :matches, ["abc", "a", [scope: {:bad, 1}]]}
    end

    test "error frame carries args and error_info" do
      pattern = wrap_term(:bad)

      top_frame =
        try do
          :binary.matches("abc", pattern, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :matches, ["abc", :bad, []], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "part/2" do
    test "returns the part at a position with a positive length" do
      assert :binary.part("abcde", {1, 2}) == "bc"
    end

    test "returns the part before a position with a negative length" do
      assert :binary.part("abcde", {5, -2}) == "de"
    end

    test "returns an empty binary for a zero length at the end" do
      assert :binary.part("abcde", {5, 0}) == ""
    end

    test "raises ArgumentError when the part runs past the end" do
      subject = wrap_term("abcde")

      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   fn -> :binary.part(subject, {4, 2}) end
    end

    test "raises ArgumentError when the position is negative" do
      subject = wrap_term("abcde")

      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   fn -> :binary.part(subject, {-1, 2}) end
    end

    test "raises ArgumentError when a negative length runs past the start" do
      subject = wrap_term("abcde")

      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   fn -> :binary.part(subject, {0, -1}) end
    end

    test "raises ArgumentError when the length is a big integer" do
      subject = wrap_term("abcde")

      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   fn -> :binary.part(subject, {2, 1_152_921_504_606_846_976}) end
    end

    test "raises ArgumentError when the position and length is not a tuple" do
      subject = wrap_term("abcde")

      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid {Pos,Length} tuple"),
                   fn -> :binary.part(subject, :x) end
    end

    test "raises ArgumentError when the position and length is a 3-tuple" do
      subject = wrap_term("abcde")

      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid {Pos,Length} tuple"),
                   fn -> :binary.part(subject, {1, 2, 3}) end
    end

    test "raises ArgumentError when the length is not an integer" do
      subject = wrap_term("abcde")

      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid {Pos,Length} tuple"),
                   fn -> :binary.part(subject, {1, :a}) end
    end

    test "raises ArgumentError when the position is past the end" do
      subject = wrap_term("abcde")

      assert_error ArgumentError, "argument error", fn ->
        :binary.part(subject, {6, 0})
      end
    end

    test "raises ArgumentError when the position is past the end with a negative length" do
      subject = wrap_term("abcde")

      assert_error ArgumentError, "argument error", fn ->
        :binary.part(subject, {6, -1})
      end
    end

    test "raises ArgumentError when the subject is a bitstring" do
      subject = wrap_term(<<1::3>>)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   fn -> :binary.part(subject, {0, 0}) end
    end

    test "raises ArgumentError when the subject is not a binary" do
      subject = wrap_term(:a)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   fn -> :binary.part(subject, {0, 0}) end
    end

    test "raises ArgumentError when neither argument is valid" do
      subject = wrap_term(:a)

      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a binary"},
                     {2, "not a valid {Pos,Length} tuple"}
                   ]),
                   fn -> :binary.part(subject, :x) end
    end

    test "error frame carries args and error_info" do
      subject = wrap_term("abcde")

      top_frame =
        try do
          :binary.part(subject, {4, 2})
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :part, ["abcde", {4, 2}], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "part/3" do
    test "returns the part at a position with a positive length" do
      assert :binary.part("abcde", 1, 2) == "bc"
    end

    test "returns the part before a position with a negative length" do
      assert :binary.part("abcde", 5, -1) == "e"
    end

    test "returns an empty binary for a zero length at the end" do
      assert :binary.part("abcde", 5, 0) == ""
    end

    test "returns the whole binary for the whole range" do
      assert :binary.part("abcde", 0, 5) == "abcde"
    end

    test "returns a part of a subject that starts mid-byte" do
      <<_skipped::3, subject::binary-size(2), _rest::bitstring>> = wrap_term(<<255, 1, 2, 3>>)

      assert :binary.part(subject, 1, 1) == <<8>>
    end

    test "raises ArgumentError when the part runs past the end" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:binary, :part, ["abcde", 4, 2]}
    end

    test "raises ArgumentError when a negative length runs past the start" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:binary, :part, ["abcde", 0, -1]}
    end

    test "raises ArgumentError when the length is a big integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:binary, :part, ["abcde", 2, 1_152_921_504_606_846_976]}
    end

    test "raises ArgumentError when the position is past the end" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:binary, :part, ["abcde", 6, 0]}
    end

    test "raises ArgumentError when the position is past the end with a negative length" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:binary, :part, ["abcde", 6, -1]}
    end

    test "raises ArgumentError when the position is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:binary, :part, ["abcde", -1, 2]}
    end

    test "raises ArgumentError when the position is a big integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:binary, :part, ["abcde", 1_152_921_504_606_846_976, 0]}
    end

    test "raises ArgumentError when the position is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:binary, :part, ["abcde", :a, 2]}
    end

    test "raises ArgumentError when the length is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not an integer"),
                   {:binary, :part, ["abcde", 1, :a]}
    end

    test "raises ArgumentError when the position is past the end and the length is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not an integer"),
                   {:binary, :part, ["abcde", 6, :a]}
    end

    test "raises ArgumentError when the position is negative and the length is not an integer" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([{2, "out of range"}, {3, "not an integer"}]),
                   {:binary, :part, ["abcde", -1, :a]}
    end

    test "raises ArgumentError when the subject is a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   {:binary, :part, [<<1::3>>, 0, 0]}
    end

    test "raises ArgumentError when the subject is not a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:binary, :part, [:a, 0, 0]}
    end

    test "raises ArgumentError when no argument is valid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a binary"},
                     {2, "not an integer"},
                     {3, "not an integer"}
                   ]),
                   {:binary, :part, [:a, :x, :x]}
    end

    test "error frame carries args and error_info" do
      subject = wrap_term("abcde")

      top_frame =
        try do
          :binary.part(subject, 4, 2)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :part, ["abcde", 4, 2], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "referenced_byte_size/1" do
    # Built at run time, since a literal may be stored differently.
    setup do
      whole =
        "a"
        |> wrap_term()
        |> :binary.copy(100)

      [whole: whole]
    end

    test "empty binary" do
      assert :binary.referenced_byte_size("") == 0
    end

    test "small binary" do
      assert :binary.referenced_byte_size("abc") == 3
    end

    test "whole large binary", %{whole: whole} do
      assert :binary.referenced_byte_size(whole) == 100
    end

    test "part of a larger binary", %{whole: whole} do
      part = binary_part(whole, 0, 70)

      assert :binary.referenced_byte_size(part) == 100
    end

    test "part that starts 3 bits in", %{whole: whole} do
      <<_skipped::3, part::binary-size(70), _rest::bitstring>> = whole

      assert :binary.referenced_byte_size(part) == 100
    end

    test "part that starts 1 bit in and spans all the bytes", %{whole: whole} do
      <<_skipped::1, part::binary-size(99), _rest::bitstring>> = whole

      assert :binary.referenced_byte_size(part) == 100
    end

    test "copy of a part of a larger binary", %{whole: whole} do
      copy =
        whole
        |> binary_part(0, 70)
        |> :binary.copy()

      assert :binary.referenced_byte_size(copy) == 70
    end

    test "bitstring with less than a byte" do
      assert :binary.referenced_byte_size(<<1::3>>) == 0
    end

    test "bitstring of up to 512 bits with leftover bits" do
      assert :binary.referenced_byte_size(<<1::19>>) == 2
    end

    test "bitstring of 513 bits" do
      assert :binary.referenced_byte_size(<<0::513>>) == 65
    end

    test "bitstring of 801 bits" do
      assert :binary.referenced_byte_size(<<0::801>>) == 101
    end

    test "raises ArgumentError if the argument is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:binary, :referenced_byte_size, [:abc]}
    end

    test "error frame carries args and error_info" do
      subject = wrap_term(:abc)

      top_frame =
        try do
          :binary.referenced_byte_size(subject)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :referenced_byte_size, [:abc],
                [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "replace/3" do
    test "delegates to replace/4 with empty options list" do
      assert :binary.replace("hello world", "world", "universe") == "hello universe"
    end

    test "raises ArgumentError if function arity is not 1 and the pattern has no match" do
      replacement = wrap_term(fn _matched, _extra -> "X" end)

      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a valid replacement"),
                   fn -> :binary.replace("hello", "z", replacement) end
    end

    test "error frame carries args and error_info" do
      replacement = wrap_term(:bad)

      top_frame =
        try do
          :binary.replace("abc", "b", replacement)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, ["abc", "b", :bad], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "replace/4" do
    # Basic replacement

    test "replaces first occurrence of pattern" do
      assert :binary.replace("hello world world", "world", "universe", []) ==
               "hello universe world"
    end

    test "returns original subject when pattern not found" do
      assert :binary.replace("hello world", "xyz", "abc", []) == "hello world"
    end

    test "replaces single pattern with multiple patterns in list" do
      assert :binary.replace("hello world", ["world", "hello"], "X", []) == "X world"
    end

    test "works with empty replacement" do
      assert :binary.replace("hello world", "world", "", []) == "hello "
    end

    test "works with bytes-based binaries" do
      assert :binary.replace(<<1, 2, 3, 4, 5>>, <<3, 4>>, <<9, 9>>, []) ==
               <<1, 2, 9, 9, 5>>
    end

    test "keeps a leading byte order mark" do
      assert :binary.replace(<<0xEF, 0xBB, 0xBF, "a,b">>, ",", ";", []) ==
               <<0xEF, 0xBB, 0xBF, "a;b">>
    end

    # With :global option

    test "replaces all occurrences with :global" do
      assert :binary.replace("hello world world", "world", "universe", [:global]) ==
               "hello universe universe"
    end

    test "replaces with multiple patterns globally" do
      assert :binary.replace("hello-world_test", ["-", "_"], "X", [:global]) ==
               "helloXworldXtest"
    end

    test "handles consecutive patterns with :global" do
      assert :binary.replace("a--b--c", "-", "X", [:global]) == "aXXbXXc"
    end

    test "handles empty replacement with :global" do
      assert :binary.replace("a1b1c1", "1", "", [:global]) == "abc"
    end

    # With :insert_replaced option

    test "inserts matched part at single position" do
      assert :binary.replace("abcde", "bcd", "[", insert_replaced: 1) == "a[bcde"
    end

    test "keeps a byte order mark that starts the inserted part" do
      assert :binary.replace(<<"a", 0xEF, 0xBB, 0xBF, "b">>, <<0xEF, 0xBB, 0xBF>>, "[]",
               insert_replaced: 0
             ) == <<"a", 0xEF, 0xBB, 0xBF, "[]b">>
    end

    test "inserts matched part at beginning" do
      assert :binary.replace("hello world", "world", "[]", insert_replaced: 0) ==
               "hello world[]"
    end

    test "inserts matched part at end" do
      assert :binary.replace("hello world", "world", "[]", insert_replaced: 2) ==
               "hello []world"
    end

    test "inserts matched part at multiple positions" do
      assert :binary.replace("abcde", "cd", "[]", insert_replaced: [1, 1]) ==
               "ab[cdcd]e"
    end

    test "uses the last of repeated options" do
      options = [
        insert_replaced: :invalid,
        scope: {-1, :invalid},
        insert_replaced: 1,
        scope: {0, 3}
      ]

      assert :binary.replace("abc", "b", "[]", options) == "a[b]c"
    end

    test "is ignored with a function replacement, whatever its value is" do
      for value <- [5, -1, :invalid, [1, :invalid], [1 | 2]] do
        assert :binary.replace("abc", "b", fn _matched -> "X" end, insert_replaced: value) ==
                 "aXc"
      end
    end

    test "works with :global and :insert_replaced" do
      subject = "a-a-a"

      result =
        :binary.replace(
          subject,
          "a",
          "x",
          [:global, {:insert_replaced, 1}]
        )

      expected_binary = "xa-xa-xa"
      expected_positions = [0, 2, 4]

      assert result == expected_binary

      assert {result, expected_positions} ==
               {expected_binary,
                subject
                |> :binary.matches("a")
                |> Enum.map(&elem(&1, 0))}
    end

    # With replacement function

    test "uses function for replacement" do
      assert :binary.replace("hello world", "world", fn m -> "[" <> m <> "]" end, []) ==
               "hello [world]"
    end

    test "calls function for each match with :global" do
      result = :binary.replace("abcabc", "ab", fn _m -> "X" end, [:global])

      assert result == "XcXc"
    end

    test "passes a matched part that isn't valid UTF-8" do
      assert :binary.replace(<<97, 255, 254, 98>>, <<255, 254>>, fn m -> m <> "X" end, []) ==
               <<97, 255, 254, 88, 98>>
    end

    test "accepts a list with the matched part and a byte from the function" do
      assert :binary.replace("abc", "b", fn match -> [match, ?z] end, []) == "abzc"
    end

    test "accepts nested lists from the function" do
      assert :binary.replace("abc", "b", fn match -> [[?z, [match]], ?z] end, []) == "azbzc"
    end

    test "accepts an improper list that ends with a binary from the function" do
      assert :binary.replace("abc", "b", fn match -> [?z | match] end, []) == "azbc"
    end

    test "accepts an empty list from the function" do
      assert :binary.replace("abc", "b", fn _match -> [] end, []) == "ac"
    end

    test "accepts a bare byte from the function" do
      assert :binary.replace("abc", "b", fn _match -> 5 end, []) == <<"a", 5, "c">>
    end

    test "raises ArgumentError if the function returns a bitstring" do
      replacement = wrap_term(fn _match -> <<5::3>> end)

      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   fn -> :binary.replace("abc", "b", replacement, []) end
    end

    test "raises ArgumentError if the function returns an integer that isn't a byte" do
      replacement = wrap_term(fn _match -> 300 end)

      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   fn -> :binary.replace("abc", "b", replacement, []) end
    end

    test "raises ArgumentError if the function returns an improper list that ends with an atom" do
      replacement = wrap_term(fn match -> [match | :foo] end)

      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   fn -> :binary.replace("abc", "b", replacement, []) end
    end

    test "raises ArgumentError if the function returns a list with an integer that isn't a byte" do
      replacement = wrap_term(fn match -> [match, 300] end)

      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   fn -> :binary.replace("abc", "b", replacement, []) end
    end

    test "returns a new binary when the matched part is the whole subject" do
      large = :binary.copy(<<0>>, 1_000)
      part = :binary.part(large, 0, 100)

      result = :binary.replace("b", "b", fn _matched -> part end, [])

      assert :binary.referenced_byte_size(result) == 100
    end

    test "calls the function for every match before a bad result raises" do
      replacement =
        wrap_term(fn _match ->
          send(self(), :called)
          :foo
        end)

      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   fn -> :binary.replace("abcb", "b", replacement, [:global]) end

      assert_received :called
      assert_received :called
    end

    test "raises ArgumentError if the function returns an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   fn ->
                     :binary.replace("hello", "l", fn _matched -> :not_binary end, [])
                   end
    end

    test "raises ArgumentError if function arity is not 1" do
      replacement = wrap_term(fn _matched, _extra -> "X" end)

      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a valid replacement"),
                   fn -> :binary.replace("hello", "l", replacement, []) end
    end

    test "raises ArgumentError if function arity is not 1 and the pattern has no match" do
      replacement = wrap_term(fn _matched, _extra -> "X" end)

      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a valid replacement"),
                   fn -> :binary.replace("hello", "z", replacement, []) end
    end

    test "raises ArgumentError if function arity is zero" do
      replacement = wrap_term(fn -> "X" end)

      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a valid replacement"),
                   fn -> :binary.replace("hello", "l", replacement, []) end
    end

    test "raises ArgumentError if the function raises" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   fn ->
                     :binary.replace("hello", "l", fn _matched -> raise "boom" end, [])
                   end
    end

    test "raises ArgumentError if the function throws" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   fn ->
                     :binary.replace("hello", "l", fn _matched -> throw(:boom) end, [])
                   end
    end

    test "raises ArgumentError if the function exits" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   fn ->
                     :binary.replace("hello", "l", fn _matched -> exit(:boom) end, [])
                   end
    end

    test "raises ArgumentError if no function clause matches" do
      replacement = wrap_term(fn "x" -> "y" end)

      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   fn -> :binary.replace("hello", "l", replacement, []) end
    end

    # With :scope option

    test "respects scope when replacing" do
      assert :binary.replace("abc def abc", "abc", "X", scope: {8, 3}) == "abc def X"
    end

    test "replaces pattern within scope" do
      assert :binary.replace("abc def abc", "abc", "X", scope: {0, 3}) == "X def abc"
    end

    test "handles scope with global" do
      assert :binary.replace("abc def abc ghi abc", "abc", "X", [{:scope, {0, 15}}, :global]) ==
               "X def X ghi abc"
    end

    test "keeps the text around the scope with a replacement function" do
      subject = "abc abc abc abc"
      replacement = fn m -> "[" <> m <> "]" end

      assert :binary.replace(subject, "abc", replacement, scope: {4, 8}) == "abc [abc] abc abc"

      assert :binary.replace(subject, "abc", replacement, [{:scope, {4, 8}}, :global]) ==
               "abc [abc] [abc] abc"
    end

    test "keeps the text around the scope with :insert_replaced" do
      subject = "abc abc abc abc"

      assert :binary.replace(subject, "abc", "[]", scope: {4, 8}, insert_replaced: 1) ==
               "abc [abc] abc abc"

      assert :binary.replace(subject, "abc", "[]", [
               {:scope, {4, 8}},
               {:insert_replaced, 1},
               :global
             ]) == "abc [abc] [abc] abc"
    end

    test "returns original subject when scope length is zero" do
      result =
        :binary.replace("hello world", "world", "universe", scope: {0, 0})

      assert result == "hello world"
    end

    test "supports negative scope length within range" do
      assert :binary.replace("test", "t", "x", scope: {1, -1}) == "xest"
    end

    # With compiled pattern

    test "works with compiled Boyer-Moore pattern" do
      compiled = :binary.compile_pattern("world")

      assert :binary.replace("hello world", compiled, "universe", []) == "hello universe"
    end

    test "works with compiled Aho-Corasick pattern" do
      compiled = :binary.compile_pattern(["-", "o"])

      assert :binary.replace("hello-world", compiled, "X", [:global]) == "hellXXwXrld"
    end

    # Edge cases

    test "works with empty subject" do
      assert :binary.replace("", "x", "y", []) == ""
    end

    test "works when pattern equals entire subject" do
      assert :binary.replace("hello", "hello", "world", []) == "world"
    end

    test "works when replacement is longer than pattern" do
      assert :binary.replace("hi", "i", "ello world", []) == "hello world"
    end

    test "works when replacement is shorter than pattern" do
      assert :binary.replace("hello world", "hello", "hi", []) == "hi world"
    end

    test "works with single character subject" do
      assert :binary.replace("a", "a", "b", []) == "b"
    end

    # Error cases

    test "raises ArgumentError if subject is not a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:binary, :replace, [:test, "test", "x", []]}
    end

    test "raises ArgumentError if subject is non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   {:binary, :replace, [<<1::1, 0::1, 1::1>>, "test", "x", []]}
    end

    test "raises ArgumentError when pattern is empty" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   {:binary, :replace, ["test", "", "x", []]}
    end

    test "raises ArgumentError when insert_replaced position exceeds replacement length" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["hello", "l", "X", [insert_replaced: 10]]}
    end

    test "raises ArgumentError for invalid options" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["test", "es", "x", :invalid]}
    end

    test "raises ArgumentError for improper list options" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["test", "t", "x", [:global | :bad]]}
    end

    test "raises ArgumentError when scope start exceeds subject length" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["test", "t", "x", [scope: {10, 1}]]}
    end

    test "raises ArgumentError when scope extends beyond subject" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["test", "st", "x", [scope: {0, 100}]]}
    end

    test "raises ArgumentError when scope start plus negative length is below zero" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["test", "t", "x", [scope: {0, -1}]]}
    end

    test "raises ArgumentError when replacement is an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a valid replacement"),
                   {:binary, :replace, ["hello", "l", :invalid, []]}
    end

    test "raises ArgumentError when replacement is an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a valid replacement"),
                   {:binary, :replace, ["hello", "l", 123, []]}
    end

    test "raises ArgumentError when replacement is a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a valid replacement"),
                   {:binary, :replace, ["hello", "l", [1], []]}
    end

    test "raises ArgumentError when pattern is a list with non-binary element" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   {:binary, :replace, ["hello", ["l", :invalid], "X", []]}
    end

    test "raises ArgumentError when pattern is an empty list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   {:binary, :replace, ["hello", [], "X", []]}
    end

    test "raises ArgumentError when insert_replaced has negative position" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["hello", "l", "[]", [insert_replaced: -1]]}
    end

    test "raises ArgumentError when insert_replaced value is an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["hello", "l", "[]", [insert_replaced: :invalid]]}
    end

    test "raises ArgumentError when insert_replaced list contains non-integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["hello", "l", "[]", [insert_replaced: [1, :invalid]]]}
    end

    test "raises ArgumentError when insert_replaced is an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["hello", "l", "[]", [insert_replaced: [1 | 2]]]}
    end

    test "raises ArgumentError when insert_replaced list contains negative integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["hello", "l", "[]", [insert_replaced: [1, -1]]]}
    end

    test "when nothing matches, raises ArgumentError when insert_replaced position exceeds replacement length" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["abc", "x", "[]", [insert_replaced: 5]]}
    end

    test "when nothing matches, raises ArgumentError when the only position in the insert_replaced list exceeds replacement length" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["abc", "x", "[]", [insert_replaced: [5]]]}
    end

    test "when nothing matches, raises ArgumentError when one position in the insert_replaced list exceeds replacement length" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["abc", "x", "[]", [insert_replaced: [1, 5]]]}
    end

    test "when nothing matches, raises ArgumentError when the last of repeated insert_replaced options exceeds replacement length" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace,
                    ["abc", "x", "[]", [insert_replaced: 1, insert_replaced: 5]]}
    end

    test "when nothing matches, raises ArgumentError when insert_replaced position exceeds replacement length, with a scope" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["abc", "x", "[]", [scope: {0, 2}, insert_replaced: 5]]}
    end

    test "when nothing matches, raises ArgumentError when insert_replaced position exceeds replacement length, with an empty scope" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["abc", "x", "[]", [scope: {0, 0}, insert_replaced: 5]]}
    end

    test "when nothing matches, raises ArgumentError when insert_replaced position is a huge integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["abc", "x", "[]", [insert_replaced: 10 ** 30]]}
    end

    test "raises ArgumentError when scope start is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "invalid options"),
                   {:binary, :replace, ["hello", "l", "X", [scope: {-1, 5}]]}
    end

    test "error frame carries args and error_info" do
      replacement = wrap_term(:bad)

      top_frame =
        try do
          :binary.replace("abc", "b", replacement, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, ["abc", "b", :bad, []], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end

    test "error frame carries the badopt cause for an unknown option" do
      options = wrap_term([:bad])

      top_frame =
        try do
          :binary.replace("abc", "b", "x", options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, ["abc", "b", "x", [:bad]], location} = wrap_term(top_frame)
      assert location[:error_info] == %{cause: :badopt, module: :erl_stdlib_errors}
    end

    test "error frame carries the badopt cause for an unknown option with a subject that is not a binary" do
      subject = wrap_term(:abc)
      options = wrap_term([:bad])

      top_frame =
        try do
          :binary.replace(subject, "b", "[]", options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, [^subject, "b", "[]", ^options], location} =
               wrap_term(top_frame)

      assert location[:error_info] == %{cause: :badopt, module: :erl_stdlib_errors}
    end

    test "error frame carries the badopt cause for an unknown option with a subject that is a non-binary bitstring" do
      subject = wrap_term(<<1::1, 0::1, 1::1>>)
      options = wrap_term([:bad])

      top_frame =
        try do
          :binary.replace(subject, "b", "[]", options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, [^subject, "b", "[]", ^options], location} =
               wrap_term(top_frame)

      assert location[:error_info] == %{cause: :badopt, module: :erl_stdlib_errors}
    end

    test "error frame carries the badopt cause for an unknown option after an invalid insert_replaced value" do
      subject = wrap_term("abc")
      options = wrap_term([{:insert_replaced, :invalid}, :bad])

      top_frame =
        try do
          :binary.replace(subject, "b", "[]", options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, [^subject, "b", "[]", ^options], location} =
               wrap_term(top_frame)

      assert location[:error_info] == %{cause: :badopt, module: :erl_stdlib_errors}
    end

    test "error frame carries no cause for an insert_replaced position past the replacement when nothing matches" do
      subject = wrap_term("abc")
      options = wrap_term(insert_replaced: 5)

      top_frame =
        try do
          :binary.replace(subject, "x", "[]", options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, [^subject, "x", "[]", ^options], location} =
               wrap_term(top_frame)

      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end

    test "error frame carries no cause for a scope not wholly inside the binary" do
      options = wrap_term(scope: {0, 10})

      top_frame =
        try do
          :binary.replace("abc", "b", "x", options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, ["abc", "b", "x", [scope: {0, 10}]], location} =
               wrap_term(top_frame)

      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end

    test "error frame carries no cause for a raising replacement function" do
      replacement = wrap_term(fn _matched -> raise "boom" end)

      top_frame =
        try do
          :binary.replace("abc", "b", replacement, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, ["abc", "b", ^replacement, []], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end

    test "error frame carries the badopt cause for a replacement function that throws :badopt" do
      replacement = wrap_term(fn _matched -> throw(:badopt) end)

      top_frame =
        try do
          :binary.replace("abc", "b", replacement, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, ["abc", "b", ^replacement, []], location} = wrap_term(top_frame)
      assert location[:error_info] == %{cause: :badopt, module: :erl_stdlib_errors}
    end

    test "error frame carries no cause for a replacement function that exits with :badopt" do
      replacement = wrap_term(fn _matched -> exit(:badopt) end)

      top_frame =
        try do
          :binary.replace("abc", "b", replacement, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, ["abc", "b", ^replacement, []], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end

    test "error frame carries no cause for a replacement function that returns a term that isn't iodata" do
      replacement = wrap_term(fn _matched -> :foo end)

      top_frame =
        try do
          :binary.replace("abc", "b", replacement, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside binary.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:binary, :replace, ["abc", "b", ^replacement, []], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "split/2" do
    # Verifies default options (no :global) - splits only on first match
    test "delegates to split/3 with empty options" do
      assert :binary.split("hello world world", " ") == ["hello", "world world"]
    end

    test "error frame carries args and error_info" do
      pattern = wrap_term(:bad)

      top_frame =
        try do
          :binary.split("abc", pattern)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :split, ["abc", :bad], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "split/3" do
    # With :global option

    test "splits on all occurrences with :global" do
      assert :binary.split("hello world world", " ", [:global]) == [
               "hello",
               "world",
               "world"
             ]
    end

    test "splits with multiple patterns globally" do
      assert :binary.split("hello-world_test", ["-", "_"], [:global]) == [
               "hello",
               "world",
               "test"
             ]
    end

    test "handles consecutive patterns with :global" do
      assert :binary.split("a--b--c", "-", [:global]) == ["a", "", "b", "", "c"]
    end

    test "handles pattern at start, middle, and end" do
      assert :binary.split("-a-", "-", [:global]) == ["", "a", ""]
    end

    test "handles invalid UTF-8 sequences in result with :global" do
      # Create binary with invalid UTF-8: <<65, 255, 66>> where 255 is invalid standalone
      subject = <<65, 32, 255, 32, 66>>
      result = :binary.split(subject, " ", [:global])

      assert length(result) == 3
      assert Enum.at(result, 0) == <<65>>
      assert Enum.at(result, 1) == <<255>>
      assert Enum.at(result, 2) == <<66>>
    end

    # Without :global option

    test "splits only on first occurrence without :global" do
      assert :binary.split("hello-world-test", "-", []) == ["hello", "world-test"]
    end

    test "keeps a leading byte order mark" do
      assert :binary.split(<<0xEF, 0xBB, 0xBF, "a,b">>, ",", []) == [
               <<0xEF, 0xBB, 0xBF, "a">>,
               "b"
             ]
    end

    test "splits with multi-byte pattern" do
      assert :binary.split("aaabbbccc", "bb", []) == ["aaa", "bccc"]
    end

    test "returns list with original binary when pattern not found" do
      assert :binary.split("test", "x", []) == ["test"]
    end

    test "splits with multiple patterns" do
      assert :binary.split("hello-world_test", ["-", "_"], []) == ["hello", "world_test"]
    end

    test "handles empty subject" do
      assert :binary.split("", "x", []) == [""]
    end

    # Compiled pattern behavior

    test "splits using compiled Boyer-Moore pattern" do
      compiled_pattern = :binary.compile_pattern("world")

      assert :binary.split("hello world", compiled_pattern, []) == [
               "hello ",
               ""
             ]
    end

    test "splits using compiled Aho-Corasick pattern" do
      compiled_pattern = :binary.compile_pattern(["-", "o"])

      assert :binary.split("hello-world", compiled_pattern, [:global]) == [
               "hell",
               "",
               "w",
               "rld"
             ]
    end

    test "raises ArgumentError when compiled pattern data is missing" do
      invalid_pattern = {:bm, make_ref()}

      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   fn -> :binary.split("hello", invalid_pattern, []) end
    end

    # Options: :trim and :trim_all

    test "applies :trim to remove trailing empties only" do
      assert :binary.split("-a-", "-", [:global, :trim]) == ["", "a"]
    end

    test "applies :trim_all to remove all empty parts" do
      assert :binary.split("-a-", "-", [:global, :trim_all]) == ["a"]
    end

    test "returns empty list when empty subject with :trim" do
      assert :binary.split("", " ", [:global, :trim]) == []
    end

    # Options: scope

    test "respects scope option when a match exists in the range" do
      assert :binary.split("abc", "b", scope: {1, 1}) == ["a", "c"]
    end

    test "returns original binary when scope excludes the pattern" do
      assert :binary.split("abc", "b", scope: {0, 1}) == ["abc"]
    end

    test "returns original binary when scope length is zero" do
      assert :binary.split("abc", "b", scope: {1, 0}) == ["abc"]
    end

    test "works with scope and multiple patterns" do
      assert :binary.split("hello-world", ["-", "o"], [{:scope, {0, 11}}, :global]) == [
               "hell",
               "",
               "w",
               "rld"
             ]
    end

    test "works with scope and :trim option" do
      assert :binary.split("a-b--", "-", [{:scope, {0, 5}}, :global, :trim]) == ["a", "b"]
    end

    test "collects trailing bytes after loop exits naturally with global split" do
      assert :binary.split("a-b-c-", "-", [{:scope, {0, 5}}, :global]) == ["a", "b", "c-"]
    end

    test "collects trailing bytes when scope is exhausted in global split" do
      assert :binary.split("abcdef", "d", [{:scope, {1, 3}}, :global]) == ["abc", "ef"]
    end

    test "accepts negative scope length (reverse part)" do
      subject = "hello world"
      opts = [scope: {byte_size(subject), -6}]

      assert :binary.split(subject, " ", opts) == ["hello", "world"]
    end

    # Overlapping patterns

    test "with overlapping patterns, matches first found" do
      assert :binary.split("abcabc", ["ab", "abc"], [:global]) == ["", "", ""]
    end

    # Error cases

    test "raises ArgumentError when subject is not bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   fn -> :binary.split(:test, " ", []) end
    end

    test "raises ArgumentError when subject is non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "is a bitstring (expected a binary)"),
                   fn -> :binary.split(<<1::1, 0::1, 1::1>>, " ", []) end
    end

    test "raises ArgumentError when pattern is not bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   fn -> :binary.split("test", 123, []) end
    end

    test "raises ArgumentError when pattern is non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   fn -> :binary.split("test", <<1::1, 0::1, 1::1>>, []) end
    end

    test "raises ArgumentError when pattern is empty string" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   fn -> :binary.split("test", "", []) end
    end

    test "raises ArgumentError when pattern is empty list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   fn -> :binary.split("test", [], []) end
    end

    test "raises ArgumentError when pattern is improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   fn -> :binary.split("test", ["a" | "b"], []) end
    end

    test "raises ArgumentError when pattern is list with non-bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   fn -> :binary.split("test", ["a", :b], []) end
    end

    test "raises ArgumentError when pattern is list with non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   fn -> :binary.split("test", ["a", <<1::1, 0::1, 1::1>>], []) end
    end

    test "raises ArgumentError when pattern is list with empty string" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid pattern"),
                   fn -> :binary.split("test", ["a", ""], []) end
    end

    test "raises ArgumentError when options is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :binary.split("hello world", " ", :invalid) end
    end

    test "raises ArgumentError for improper list options" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :binary.split("abc", "b", [:test | :tail]) end
    end

    test "raises ArgumentError for negative scope start" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :binary.split("abc", "b", scope: {-1, 2}) end
    end

    test "raises ArgumentError for scope start beyond subject length" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :binary.split("abc", "b", scope: {10, 5}) end
    end

    test "raises ArgumentError for scope extending beyond subject length" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :binary.split("abc", "b", scope: {1, 3}) end
    end

    test "error frame carries args and error_info" do
      pattern = wrap_term(:bad)

      top_frame =
        try do
          :binary.split("abc", pattern, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :split, ["abc", :bad, []], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info for a scope not wholly inside the binary" do
      options = wrap_term(scope: {0, 10})

      top_frame =
        try do
          :binary.split("abc", "b", options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:binary, :split, ["abc", "b", [scope: {0, 10}]],
                [error_info: %{module: :erl_stdlib_errors}]}
    end
  end
end
