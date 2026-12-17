defmodule Hologram.ExJsConsistency.Erlang.UnicodeTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/unicode_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true
  import Hologram.Commons.BitstringUtils, only: [to_bit_list: 1]

  @moduletag :consistency

  describe "bin_is_7bit/1" do
    test "empty binary" do
      assert :unicode.bin_is_7bit("") == true
    end

    test "binary with only 7-bit bytes" do
      assert :unicode.bin_is_7bit("abc") == true
    end

    test "binary with a byte of 128 or more" do
      assert :unicode.bin_is_7bit(<<97, 200>>) == false
    end

    test "non-binary bitstring" do
      assert :unicode.bin_is_7bit(<<1::1, 0::1, 1::1>>) == false
    end

    test "not a bitstring" do
      assert :unicode.bin_is_7bit(~c"a") == false
    end
  end

  describe "characters_to_binary/1" do
    test "returns the same result as characters_to_binary/3 with utf8 encodings" do
      assert :unicode.characters_to_binary("全息图") ==
               :unicode.characters_to_binary("全息图", :utf8, :utf8)
    end

    # Bytes that don't decode aren't characters: the server names what it read
    # before the break and what was left over, rather than handing the bytes
    # back.
    test "answers what it read and what was left when the bytes don't decode" do
      assert :unicode.characters_to_binary(<<0xFF, 0xFE>>) == {:error, "", <<255, 254>>}
    end

    test "answers incomplete when the bytes break off mid-character" do
      assert :unicode.characters_to_binary(<<"abc", 0xC3>>) == {:incomplete, "abc", <<195>>}
    end

    test "leaves the chardata it hadn't read in the rest" do
      assert :unicode.characters_to_binary([<<0xFF>>, "rest"]) ==
               {:error, "", [<<255>>, "rest"]}
    end

    # A list holding nothing but the bytes that broke is answered as those
    # bytes, where a longer one keeps its list form.
    # An element that breaks partway through is read up to the break, so the
    # bytes before it belong with what came before rather than with the rest.
    test "reads a binary element up to the byte that breaks it" do
      assert :unicode.characters_to_binary([<<"a", 0xFF>>]) == {:error, "a", <<0xFF>>}
    end

    test "answers a list holding only the broken bytes as those bytes" do
      assert :unicode.characters_to_binary([<<0xFF>>]) == {:error, "", <<255>>}
    end

    # Chardata admits a binary as the tail of an improper list, so a list that
    # ends in one is read, not turned down.
    test "reads an improper list whose tail is a binary" do
      assert :unicode.characters_to_binary([?a | <<"b">>]) == "ab"
    end

    test "raises ArgumentError for an improper list whose tail is not a binary" do
      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_binary([?a | ?b])
      end
    end

    test "error frame carries args and error_info" do
      chardata = wrap_term(:abc)

      top_frame =
        try do
          :unicode.characters_to_binary(chardata)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside unicode.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:unicode, :characters_to_binary, [:abc], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "characters_to_binary/2" do
    test "empty list" do
      assert :unicode.characters_to_binary([], :unicode) == ""
    end

    test "valid UTF-8 binary" do
      assert :unicode.characters_to_binary("全息图", :utf8) == "全息图"
    end

    test "list consed onto a list of code points" do
      assert :unicode.characters_to_binary([?a | ~c"bc"], :utf8) == "abc"
    end

    test "UTF-8 sequence split across binaries" do
      assert :unicode.characters_to_binary([<<97, 0xE2>>, <<0x82, 0xAC>>], :utf8) == "a€"
    end

    test "UTF-8 sequence split across nested lists and an empty list" do
      assert :unicode.characters_to_binary([[<<0xE2, 0x82>>], [], <<0xAC>>], :utf8) == "€"
    end

    test "code point too big" do
      assert :unicode.characters_to_binary(["abc", 0x110000, "x"], :utf8) ==
               {:error, "abc", [0x110000, "x"]}
    end

    test "surrogate code point" do
      assert :unicode.characters_to_binary([0xD800], :utf8) == {:error, "", [0xD800]}
    end

    test "negative integer" do
      assert :unicode.characters_to_binary([-1, 97], :utf8) == {:error, "", [-1, 97]}
    end

    test "integer outside the small range stops the shape check" do
      input = [2 ** 59, :foo]

      assert :unicode.characters_to_binary(input, :utf8) == {:error, "", input}
    end

    test "negative integer outside the small range stops the shape check" do
      input = [-(2 ** 59) - 1, :foo]

      assert :unicode.characters_to_binary(input, :utf8) == {:error, "", input}
    end

    test "invalid byte in a binary" do
      assert :unicode.characters_to_binary(<<97, 255, 98>>, :utf8) == {:error, "a", <<255, 98>>}
    end

    test "list holding exactly one binary with an invalid byte" do
      assert :unicode.characters_to_binary([<<97, 255, 98>>], :utf8) ==
               {:error, "a", <<255, 98>>}
    end

    test "invalid byte in a nested binary" do
      input = ["ab", [<<99, 255, 100>>, "e"], "f"]

      assert :unicode.characters_to_binary(input, :utf8) ==
               {:error, "abc", [[<<255, 100>>, "e"], "f"]}
    end

    test "invalid byte in the improper tail of a nested list" do
      input = [[97, [98 | <<255>>]], 99]

      assert :unicode.characters_to_binary(input, :utf8) == {:error, "ab", [[<<255>>], 99]}
    end

    test "binary ending mid-sequence" do
      assert :unicode.characters_to_binary(<<97, 0xE2, 0x82>>, :utf8) ==
               {:incomplete, "a", <<0xE2, 0x82>>}
    end

    test "binary ending in an overlong 2-byte lead" do
      assert :unicode.characters_to_binary(<<0xC0>>, :utf8) == {:incomplete, "", <<0xC0>>}
    end

    test "binary ending in a lead followed by a byte that isn't a continuation" do
      assert :unicode.characters_to_binary(<<0xE0, 0x41>>, :utf8) ==
               {:error, "", <<0xE0, 0x41>>}
    end

    test "sequence split across binaries that ends the input incomplete" do
      assert :unicode.characters_to_binary([<<0xE2>>, <<0x82>>], :utf8) ==
               {:incomplete, "", <<0xE2, 0x82>>}
    end

    test "sequence split across a list and its improper tail" do
      assert :unicode.characters_to_binary([<<0xE2>> | <<0x82>>], :utf8) ==
               {:incomplete, "", <<0xE2, 0x82>>}
    end

    test "sequence split across binaries with a byte that isn't a continuation" do
      assert :unicode.characters_to_binary([<<0xE2>>, <<0x41>>], :utf8) ==
               {:error, "", <<0xE2, 0x41>>}
    end

    test "sequence split across binaries that turns out invalid" do
      assert :unicode.characters_to_binary([<<0xE2>>, <<0x41, 0x42, 0x43>>], :utf8) ==
               {:error, "", [<<0xE2>>, [<<0x41, 0x42, 0x43>>]]}
    end

    test "binary after a binary ending mid-sequence" do
      assert :unicode.characters_to_binary([<<97, 0xE2, 0x82>>, "z"], :utf8) ==
               {:error, "a", [<<0xE2, 0x82>>, ["z"]]}
    end

    test "integer after binaries ending mid-sequence" do
      assert :unicode.characters_to_binary([<<0xE2>>, <<0x82>>, 97], :utf8) ==
               {:error, "", [<<0xE2, 0x82>>, [97]]}
    end

    test "deeply nested list" do
      input = Enum.reduce(1..100_000, [97], fn _i, acc -> [acc] end)

      assert :unicode.characters_to_binary(input, :utf8) == "a"
    end

    test "latin1 list with a code point above 255" do
      assert :unicode.characters_to_binary([97, 256, 98], :latin1) == {:error, "a", [256, 98]}
    end

    test "latin1 binary" do
      assert :unicode.characters_to_binary(<<97, 0xE9>>, :latin1) == "aé"
    end

    test "latin1 list mixing a binary and a code point" do
      assert :unicode.characters_to_binary(["é", 233], :latin1) == "Ã©é"
    end

    test "raises ArgumentError for an element that isn't chardata after an invalid code point" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_binary(["abc", 0x110000, wrap_term(:x)], :utf8)
      end
    end

    test "raises ArgumentError for invalid chardata in a deeply nested list" do
      input = Enum.reduce(1..100_000, [wrap_term(:x)], fn _i, acc -> [acc] end)
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_binary(input, :utf8)
      end
    end

    test "raises ArgumentError for an element that isn't chardata after a small integer" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_binary([2 ** 59 - 1, wrap_term(:foo)], :utf8)
      end
    end

    test "raises ArgumentError for an element that isn't chardata before an integer outside the small range" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_binary([wrap_term(:foo), 2 ** 70], :utf8)
      end
    end

    test "raises ArgumentError for an improper list whose tail isn't a binary" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_binary([?a | wrap_term(?b)], :utf8)
      end
    end

    test "raises ArgumentError for input that isn't a list or a bitstring" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      input = wrap_term(:foo)

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_binary(input, :utf8)
      end
    end

    test "raises ArgumentError for a non-binary bitstring" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      input = wrap_term(<<1::1, 0::1, 1::1>>)

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_binary(input, :utf8)
      end
    end

    test "error frame carries args and error_info" do
      chardata = wrap_term(:abc)

      top_frame =
        try do
          :unicode.characters_to_binary(chardata, :utf8)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {:unicode, :characters_to_binary, [:abc, :utf8], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "characters_to_binary/3" do
    test "input is an empty list" do
      assert :unicode.characters_to_binary([], :utf8, :utf8) == <<>>
    end

    test "input is a list of ASCII code points" do
      input = [?a, ?b, ?c]
      result = :unicode.characters_to_binary(input, :utf8, :utf8)

      # Specified this way, because it's not possible to make the formatter ignore specific lines of code.
      bits =
        """
        [
          0, 1, 1, 0, 0, 0, 0, 1,
          0, 1, 1, 0, 0, 0, 1, 0,
          0, 1, 1, 0, 0, 0, 1, 1
        ]
        """
        |> Code.eval_string()
        |> elem(0)

      assert to_bit_list(result) == bits
    end

    test "input is a list of non-ASCII code points (Chinese)" do
      input = [?全, ?息, ?图]
      result = :unicode.characters_to_binary(input, :utf8, :utf8)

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

      assert to_bit_list(result) == bits
    end

    test "input is a binary bitstring" do
      input = <<"abc">>
      assert :unicode.characters_to_binary(input, :utf8, :utf8) == input
    end

    test "input is a non-binary bitstring" do
      input = <<1::1, 0::1, 1::1>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not valid character data (an iodata term)"),
                   fn ->
                     :unicode.characters_to_binary(input, :utf8, :utf8)
                   end
    end

    test "input is a list of binary bitstrings" do
      input = [<<"abc">>, <<"def">>, <<"ghi">>]
      assert :unicode.characters_to_binary(input, :utf8, :utf8) == <<"abcdefghi">>
    end

    test "input is a list of non-binary bitstrings" do
      input = [
        <<1::1, 1::1, 0::1>>,
        <<1::1, 0::1, 1::1>>,
        <<0::1, 1::1, 1::1>>
      ]

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not valid character data (an iodata term)"),
                   fn ->
                     :unicode.characters_to_binary(input, :utf8, :utf8)
                   end
    end

    test "input is a list of code points mixed with binary bitstrings" do
      input = [
        ?a,
        <<"bcd">>,
        ?e,
        <<"fgh">>,
        ?i
      ]

      assert :unicode.characters_to_binary(input, :utf8, :utf8) == <<"abcdefghi">>
    end

    test "input is a list of elements of types other than a list or a bitstring" do
      input = [123.45, :abc]

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not valid character data (an iodata term)"),
                   fn ->
                     :unicode.characters_to_binary(input, :utf8, :utf8)
                   end
    end

    test "input is not a list or a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not valid character data (an iodata term)"),
                   fn ->
                     :unicode.characters_to_binary(:abc, :utf8, :utf8)
                   end
    end

    test "input is a nested list" do
      input = [
        ?a,
        [
          ?b,
          [
            ?c,
            <<"def">>,
            ?g
          ],
          ?h
        ],
        ?i
      ]

      assert :unicode.characters_to_binary(input, :utf8, :utf8) == <<"abcdefghi">>
    end

    test "input contains invalid code points" do
      input = [
        ?a,
        <<"bcd">>,
        # Max Unicode code point value is 1,114,112
        1_114_113,
        <<"efg">>
      ]

      expected = {:error, <<"abcd">>, [1_114_113, <<"efg">>]}

      assert :unicode.characters_to_binary(input, :utf8, :utf8) == expected
    end

    test "input contains a UTF-16 surrogate code point" do
      input = [
        ?a,
        <<"bcd">>,
        0xD800,
        <<"efg">>
      ]

      expected = {:error, <<"abcd">>, [0xD800, <<"efg">>]}

      assert :unicode.characters_to_binary(input, :utf8, :utf8) == expected
    end

    test "error frame carries args and error_info" do
      chardata = wrap_term(:abc)

      top_frame =
        try do
          :unicode.characters_to_binary(chardata, :utf8, :utf8)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside unicode.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:unicode, :characters_to_binary, [:abc, :utf8, :utf8], location} =
               wrap_term(top_frame)

      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "characters_to_list/1" do
    test "converts binary to list of codepoints" do
      assert :unicode.characters_to_list("abc") == [?a, ?b, ?c]
    end

    test "converts binary with non-ASCII characters (Chinese)" do
      assert :unicode.characters_to_list("全息图") == [?全, ?息, ?图]
    end

    test "keeps a leading byte order mark" do
      assert :unicode.characters_to_list(<<0xEF, 0xBB, 0xBF, "a">>) == [65_279, ?a]
    end

    test "converts list of codepoints to list of codepoints" do
      input = [?a, ?b, ?c]

      assert :unicode.characters_to_list(input) == input
    end

    test "converts list of binaries" do
      input = ["abc", "def", "ghi"]

      assert :unicode.characters_to_list(input) == [?a, ?b, ?c, ?d, ?e, ?f, ?g, ?h, ?i]
    end

    test "converts mixed list of codepoints and binaries" do
      input = [?a, "bcd", ?e, "fgh", ?i]

      assert :unicode.characters_to_list(input) == [?a, ?b, ?c, ?d, ?e, ?f, ?g, ?h, ?i]
    end

    test "handles nested lists" do
      input = [
        ?a,
        [
          ?b,
          [
            ?c,
            "def",
            ?g
          ],
          ?h
        ],
        ?i
      ]

      assert :unicode.characters_to_list(input) == [?a, ?b, ?c, ?d, ?e, ?f, ?g, ?h, ?i]
    end

    test "handles empty binary" do
      assert :unicode.characters_to_list(<<>>) == []
    end

    test "handles empty list" do
      assert :unicode.characters_to_list([]) == []
    end

    test "handles deeply nested lists" do
      input = [[["abc"]]]

      assert :unicode.characters_to_list(input) == [?a, ?b, ?c]
    end

    test "handles large input" do
      str = String.duplicate("abcdefghij", 100)
      large_input = str

      assert :unicode.characters_to_list(large_input) == String.to_charlist(str)
    end

    test "handles mixed ASCII and Unicode" do
      input = ["hello", " ", 0x3042, " world"]

      assert :unicode.characters_to_list(input) == [
               ?h,
               ?e,
               ?l,
               ?l,
               ?o,
               ?\s,
               0x3042,
               ?\s,
               ?w,
               ?o,
               ?r,
               ?l,
               ?d
             ]
    end

    # An element that breaks partway through is read up to the break, so the
    # bytes before it belong with what came before rather than with the rest.
    test "reads a binary element up to the byte that breaks it" do
      input = [<<"a", 0xFF>>]
      expected = {:error, ~c"a", [<<0xFF>>]}

      assert :unicode.characters_to_list(input) == expected
    end

    test "returns error tuple on invalid UTF-8 in binary" do
      invalid_binary = <<255, 255>>
      input = ["abc", invalid_binary]
      expected = {:error, ~c"abc", [invalid_binary]}

      assert :unicode.characters_to_list(input) == expected
    end

    test "rejects overlong UTF-8 sequence in binary" do
      # Overlong encoding of NUL: 0xC0 0x80 (invalid)
      invalid_binary = <<0xC0, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, ~c"a", [invalid_binary]}

      assert :unicode.characters_to_list(input) == expected
    end

    test "rejects UTF-16 surrogate range in binary" do
      # CESU-8 style encoding of U+D800: 0xED 0xA0 0x80 (invalid in UTF-8)
      invalid_binary = <<0xED, 0xA0, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, ~c"a", [invalid_binary]}

      assert :unicode.characters_to_list(input) == expected
    end

    test "rejects UTF-16 surrogate range in list" do
      input = ["a", 0xD800]

      expected = {:error, ~c"a", [0xD800]}

      assert :unicode.characters_to_list(input) == expected
    end

    test "rejects code points above U+10FFFF in binary" do
      # Leader 0xF5 starts sequences above Unicode max (invalid)
      invalid_binary = <<0xF5, 0x80, 0x80, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, ~c"a", [invalid_binary]}

      assert :unicode.characters_to_list(input) == expected
    end

    test "returns incomplete tuple for truncated UTF-8 sequence" do
      # First two bytes of a 3-byte sequence (incomplete)
      incomplete_binary = <<0xE4, 0xB8>>

      input = ["a", incomplete_binary]

      expected = {:incomplete, ~c"a", incomplete_binary}

      assert :unicode.characters_to_list(input) == expected
    end

    test "returns error tuple for single invalid binary not wrapped in a list" do
      invalid_binary = <<255, 255>>
      expected = {:error, [], invalid_binary}

      assert :unicode.characters_to_list(invalid_binary) == expected
    end

    test "returns incomplete tuple for single truncated binary not wrapped in a list" do
      # First byte of a 2-byte sequence (incomplete)
      incomplete_binary = <<0xC3>>

      expected = {:incomplete, [], incomplete_binary}

      assert :unicode.characters_to_list(incomplete_binary) == expected
    end

    test "raises ArgumentError when input is not a list or a bitstring" do
      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_list(:abc)
      end
    end

    test "raises ArgumentError when input is a non-binary bitstring" do
      input = <<1::1, 0::1, 1::1>>

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_list(input)
      end
    end

    test "raises ArgumentError when input list contains invalid types" do
      input = [123.45, :abc]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_list(input)
      end
    end

    test "returns error tuple on invalid code point (above max)" do
      input = [97, 0x110000]
      expected = {:error, ~c"a", [0x110000]}

      assert :unicode.characters_to_list(input) == expected
    end

    # Chardata admits a binary as the tail of an improper list, so a list that
    # ends in one is read, not turned down.
    test "reads an improper list whose tail is a binary" do
      assert :unicode.characters_to_list([?a | <<"b">>]) == ~c"ab"
    end

    test "returns error tuple on negative integer code point" do
      input = [-1]
      expected = {:error, [], [-1]}

      assert :unicode.characters_to_list(input) == expected
    end

    test "raises ArgumentError for an improper list whose tail is not a binary" do
      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_list([?a | ?b])
      end
    end

    test "error frame carries args and error_info" do
      chardata = wrap_term(:abc)

      top_frame =
        try do
          :unicode.characters_to_list(chardata)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside unicode.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:unicode, :characters_to_list, [:abc], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "characters_to_list/2" do
    test "empty list" do
      assert :unicode.characters_to_list([], :unicode) == []
    end

    test "valid UTF-8 binary" do
      assert :unicode.characters_to_list("全息图", :utf8) == [0x5168, 0x606F, 0x56FE]
    end

    test "list consed onto a list of code points" do
      assert :unicode.characters_to_list([?a | ~c"bc"], :utf8) == ~c"abc"
    end

    test "improper list with a binary tail" do
      assert :unicode.characters_to_list([?a | "b"], :utf8) == ~c"ab"
    end

    test "UTF-8 sequence split across binaries" do
      assert :unicode.characters_to_list([<<97, 0xE2>>, <<0x82, 0xAC>>], :utf8) == [97, 0x20AC]
    end

    test "binary starting with a byte order mark" do
      assert :unicode.characters_to_list(<<0xEF, 0xBB, 0xBF, 97>>, :utf8) == [0xFEFF, 97]
    end

    test "4-byte code point" do
      assert :unicode.characters_to_list(["😀"], :utf8) == [0x1F600]
    end

    test "code point too big" do
      assert :unicode.characters_to_list(["abc", 0x110000, "x"], :utf8) ==
               {:error, ~c"abc", [0x110000, "x"]}
    end

    test "integer outside the small range stops the shape check" do
      input = [2 ** 59, :foo]

      assert :unicode.characters_to_list(input, :utf8) == {:error, [], input}
    end

    test "invalid byte in a binary" do
      assert :unicode.characters_to_list(<<97, 255, 98>>, :utf8) == {:error, [97], <<255, 98>>}
    end

    test "list holding exactly one binary with an invalid byte" do
      assert :unicode.characters_to_list([<<97, 255, 98>>], :utf8) ==
               {:error, [97], [<<255, 98>>]}
    end

    test "invalid byte in a later binary" do
      assert :unicode.characters_to_list(["ab", <<99, 255, 100>>], :utf8) ==
               {:error, ~c"abc", [<<255, 100>>]}
    end

    test "invalid byte in a nested binary" do
      input = ["ab", [<<99, 255, 100>>, "e"], "f"]

      assert :unicode.characters_to_list(input, :utf8) ==
               {:error, ~c"abc", [[<<255, 100>>, "e"], "f"]}
    end

    test "binary ending mid-sequence" do
      assert :unicode.characters_to_list(<<97, 0xE2, 0x82>>, :utf8) ==
               {:incomplete, [97], <<0xE2, 0x82>>}
    end

    test "binary ending in a lead followed by a byte that isn't a continuation" do
      assert :unicode.characters_to_list(<<0xE0, 0x41>>, :utf8) == {:error, [], <<0xE0, 0x41>>}
    end

    test "list holding one binary ending in a lead followed by a byte that isn't a continuation" do
      assert :unicode.characters_to_list([<<0xE0, 0x41>>], :utf8) ==
               {:error, [], <<0xE0, 0x41>>}
    end

    test "deeply nested list" do
      input = Enum.reduce(1..100_000, [97], fn _i, acc -> [acc] end)

      assert :unicode.characters_to_list(input, :utf8) == [97]
    end

    test "latin1 binary" do
      assert :unicode.characters_to_list(<<97, 0xE9>>, :latin1) == [97, 233]
    end

    test "latin1 list with a binary and a code point above 255" do
      assert :unicode.characters_to_list([<<97, 0xE9>>, 300], :latin1) ==
               {:error, [97, 233], [300]}
    end

    test "raises ArgumentError for input that isn't a list or a bitstring" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      input = wrap_term(:foo)

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_list(input, :utf8)
      end
    end

    test "raises ArgumentError for a non-binary bitstring" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      input = wrap_term(<<1::1, 0::1, 1::1>>)

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_list(input, :utf8)
      end
    end

    test "raises ArgumentError for an improper list whose tail isn't a binary" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_list([?a | wrap_term(?b)], :utf8)
      end
    end

    test "error frame carries args and error_info" do
      chardata = wrap_term(:abc)

      top_frame =
        try do
          :unicode.characters_to_list(chardata, :utf8)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {:unicode, :characters_to_list, [:abc, :utf8], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "characters_to_nfc_binary/1" do
    test "normalizes combining characters to NFC" do
      assert :unicode.characters_to_nfc_binary("a\u030a") == "å"
    end

    test "handles already normalized text" do
      assert :unicode.characters_to_nfc_binary("åäö") == "åäö"
    end

    test "normalizes nested chardata" do
      input = ["abc..", ["a", 0x030A], "a", [0x0308], "o", 0x0308]

      assert :unicode.characters_to_nfc_binary(input) == "abc..åäö"
    end

    test "handles empty binary" do
      assert :unicode.characters_to_nfc_binary("") == ""
    end

    test "handles empty list" do
      assert :unicode.characters_to_nfc_binary([]) == ""
    end

    test "handles deeply nested lists" do
      input = [[["a", 0x030A]]]

      assert :unicode.characters_to_nfc_binary(input) == "å"
    end

    test "returns error tuple on invalid UTF-8 in binary" do
      invalid_binary = <<255, 255>>
      input = ["abc", invalid_binary]
      expected = {:error, "abc", invalid_binary}

      assert :unicode.characters_to_nfc_binary(input) == expected
    end

    test "rejects overlong UTF-8 sequence in binary" do
      # Overlong encoding of NUL: 0xC0 0x80 (invalid)
      invalid_binary = <<0xC0, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, "a", invalid_binary}

      assert :unicode.characters_to_nfc_binary(input) == expected
    end

    test "rejects UTF-16 surrogate range in binary" do
      # CESU-8 style encoding of U+D800: 0xED 0xA0 0x80 (invalid in UTF-8)
      invalid_binary = <<0xED, 0xA0, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, "a", invalid_binary}

      assert :unicode.characters_to_nfc_binary(input) == expected
    end

    test "rejects code points above U+10FFFF in binary" do
      # Leader 0xF5 starts sequences above Unicode max (invalid)
      invalid_binary = <<0xF5, 0x80, 0x80, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, "a", invalid_binary}

      assert :unicode.characters_to_nfc_binary(input) == expected
    end

    test "returns error tuple for truncated UTF-8 sequence" do
      # First two bytes of a 3-byte sequence (incomplete)
      incomplete_binary = <<0xE4, 0xB8>>

      input = ["a", incomplete_binary]

      expected = {:error, "a", incomplete_binary}

      assert :unicode.characters_to_nfc_binary(input) == expected
    end

    test "handles multiple combining marks" do
      input = ["o", 0x0308, 0x0304]

      # Normalized form combines these in canonical order
      assert :unicode.characters_to_nfc_binary(input) == "ȫ"
    end

    test "handles large input" do
      large_input = String.duplicate("abcdefghij", 100)

      assert :unicode.characters_to_nfc_binary(large_input) == large_input
    end

    test "handles mixed ASCII and Unicode" do
      input = ["hello", " ", "a", 0x030A, " world"]

      assert :unicode.characters_to_nfc_binary(input) == "hello å world"
    end

    test "preserves non-combining characters" do
      input = [0x3042, 0x3044]

      assert :unicode.characters_to_nfc_binary(input) == "あい"
    end

    test "invalid binary followed by another element" do
      assert :unicode.characters_to_nfc_binary(["a", <<255>>, "b"]) ==
               {:error, "a", [<<255>>, "b"]}
    end

    test "binary breaking in the middle, followed by another element" do
      assert :unicode.characters_to_nfc_binary(["a", <<98, 255, 99>>, "d"]) ==
               {:error, "ab", [<<255, 99>>, "d"]}
    end

    test "invalid binary in the middle of a nested list" do
      assert :unicode.characters_to_nfc_binary([["a", <<255>>, "c"], "b"]) ==
               {:error, "a", [<<255>>, ["c"], "b"]}
    end

    test "invalid binary before an improper tail" do
      assert :unicode.characters_to_nfc_binary(["a", <<255>> | "b"]) ==
               {:error, "a", [<<255>> | "b"]}
    end

    test "truncated UTF-8 sequence followed by another element" do
      assert :unicode.characters_to_nfc_binary(["a", <<0xC3>>, "b"]) ==
               {:error, "a", [<<0xC3>>, "b"]}
    end

    test "UTF-8 sequence split across binaries" do
      assert :unicode.characters_to_nfc_binary([<<0xC3>>, <<0xA9>>]) ==
               {:error, "", [<<0xC3>>, <<0xA9>>]}
    end

    test "surrogate code point after an invalid binary" do
      assert :unicode.characters_to_nfc_binary(["a", <<255>>, 0xD800]) ==
               {:error, "a", [<<255>>, 0xD800]}
    end

    test "term that isn't chardata after an invalid binary" do
      assert :unicode.characters_to_nfc_binary(["a", <<255>>, :x]) == {:error, "a", [<<255>>, :x]}
    end

    test "binary breaking in the middle, not wrapped in a list" do
      assert :unicode.characters_to_nfc_binary(<<97, 255, 98>>) == {:error, "a", <<255, 98>>}
    end

    test "raises ArgumentError for a surrogate code point before an invalid binary" do
      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_binary([0xD800, <<255>>])
      end
    end

    test "raises ArgumentError when input is not a list or a bitstring" do
      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_binary(:abc)
      end
    end

    test "raises ArgumentError when input is a non-binary bitstring" do
      input = <<1::1, 0::1, 1::1>>

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_binary(input)
      end
    end

    test "raises ArgumentError when input list contains invalid types" do
      input = [123.45, :abc]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_binary(input)
      end
    end

    test "raises ArgumentError on invalid code point before normalization" do
      input = [97, 0x110000]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_binary(input)
      end
    end

    test "raises ArgumentError on invalid code point after normalization" do
      input = ["a", 0x030A, 0x110000]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_binary(input)
      end
    end

    test "error frame carries args and error_info" do
      chardata = wrap_term(:abc)

      top_frame =
        try do
          :unicode.characters_to_nfc_binary(chardata)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside unicode.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:unicode, :characters_to_nfc_binary, [:abc], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end

    test "error frame carries args and error_info for invalid codepoints" do
      chardata = wrap_term([99_999_999_999])

      top_frame =
        try do
          :unicode.characters_to_nfc_binary(chardata)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside unicode.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:unicode, :characters_to_nfc_binary, [[99_999_999_999]], location} =
               wrap_term(top_frame)

      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "characters_to_nfc_list/1" do
    test "normalizes combining characters to NFC" do
      assert :unicode.characters_to_nfc_list([?a, 0x030A]) == [229]
    end

    test "handles already normalized text" do
      assert :unicode.characters_to_nfc_list([229]) == [229]
    end

    test "keeps a surrogate code point" do
      assert :unicode.characters_to_nfc_list(["a", 0xD800]) == [97, 55_296]
    end

    test "keeps two surrogate halves apart" do
      assert :unicode.characters_to_nfc_list([0xD83D, 0xDE00]) == [55_357, 56_832]
    end

    test "keeps a surrogate between a character and a combining mark" do
      assert :unicode.characters_to_nfc_list([?e, 0xD83D, 0x0301]) == [101, 55_357, 769]
    end

    test "normalizes the text on both sides of a surrogate" do
      input = [?e, 0x0301, 0xD83D, ?e, 0x0301]

      assert :unicode.characters_to_nfc_list(input) == [233, 55_357, 233]
    end

    test "keeps two surrogate halves apart before invalid UTF-8" do
      input = [0xD83D, 0xDE00, <<255>>]

      assert :unicode.characters_to_nfc_list(input) == {:error, [55_357, 56_832], <<255>>}
    end

    test "normalizes nested chardata" do
      input = [<<"abc..a">>, 0x030A, [?a], 0x0308, "o", 0x0308]

      assert :unicode.characters_to_nfc_list(input) == [?a, ?b, ?c, ?., ?., 229, 228, 246]
    end

    test "handles empty binary" do
      assert :unicode.characters_to_nfc_list(<<>>) == []
    end

    test "handles empty list" do
      assert :unicode.characters_to_nfc_list([]) == []
    end

    test "handles deeply nested lists" do
      input = [[[?a, 0x030A]]]

      assert :unicode.characters_to_nfc_list(input) == [229]
    end

    test "handles multiple combining marks" do
      input = [?o, 0x0308, 0x0304]

      # Normalized form combines these in canonical order
      assert :unicode.characters_to_nfc_list(input) == [0x022B]
    end

    test "handles large input" do
      str = String.duplicate("abcdefghij", 100)
      large_input = String.to_charlist(str)

      assert :unicode.characters_to_nfc_list(large_input) == large_input
    end

    test "handles mixed ASCII and Unicode" do
      input = ["hello", " ", [?a, 0x030A], " world"]

      assert :unicode.characters_to_nfc_list(input) == [
               ?h,
               ?e,
               ?l,
               ?l,
               ?o,
               ?\s,
               229,
               ?\s,
               ?w,
               ?o,
               ?r,
               ?l,
               ?d
             ]
    end

    test "preserves non-combining characters" do
      input = [0x3042, 0x3044]

      assert :unicode.characters_to_nfc_list(input) == [0x3042, 0x3044]
    end

    test "returns error tuple on invalid UTF-8 in binary" do
      invalid_binary = <<255, 255>>
      input = [<<"abc">>, invalid_binary]
      expected = {:error, ~c"abc", invalid_binary}

      assert :unicode.characters_to_nfc_list(input) == expected
    end

    test "rejects overlong UTF-8 sequence in binary" do
      # Overlong encoding of NUL: 0xC0 0x80 (invalid)
      invalid_binary = <<0xC0, 0x80>>

      input = [<<"a">>, invalid_binary]

      expected = {:error, ~c"a", invalid_binary}

      assert :unicode.characters_to_nfc_list(input) == expected
    end

    test "rejects UTF-16 surrogate range in binary" do
      # CESU-8 style encoding of U+D800: 0xED 0xA0 0x80 (invalid in UTF-8)
      invalid_binary = <<0xED, 0xA0, 0x80>>

      input = [<<"a">>, invalid_binary]

      expected = {:error, ~c"a", invalid_binary}

      assert :unicode.characters_to_nfc_list(input) == expected
    end

    test "rejects code points above U+10FFFF in binary" do
      # Leader 0xF5 starts sequences above Unicode max (invalid)
      invalid_binary = <<0xF5, 0x80, 0x80, 0x80>>

      input = [<<"a">>, invalid_binary]

      expected = {:error, ~c"a", invalid_binary}

      assert :unicode.characters_to_nfc_list(input) == expected
    end

    test "returns error tuple for truncated UTF-8 sequence" do
      # First two bytes of a 3-byte sequence (incomplete)
      incomplete_binary = <<0xE4, 0xB8>>

      input = [<<"a">>, incomplete_binary]

      expected = {:error, ~c"a", incomplete_binary}

      assert :unicode.characters_to_nfc_list(input) == expected
    end

    test "returns error tuple for single invalid binary not wrapped in a list" do
      invalid_binary = <<255, 255>>
      expected = {:error, [], invalid_binary}

      assert :unicode.characters_to_nfc_list(invalid_binary) == expected
    end

    test "invalid binary followed by another element" do
      assert :unicode.characters_to_nfc_list(["a", <<255>>, "b"]) ==
               {:error, ~c"a", [<<255>>, "b"]}
    end

    test "invalid binary first, followed by a code point" do
      assert :unicode.characters_to_nfc_list([<<255>>, 98]) ==
               {:error, [], [<<255>>, 98]}
    end

    test "last binary breaking after valid text" do
      assert :unicode.characters_to_nfc_list(["a", <<98, 255>>]) ==
               {:error, ~c"ab", <<255>>}
    end

    test "binary breaking in the middle, followed by another element" do
      assert :unicode.characters_to_nfc_list(["a", <<98, 255, 99>>, "d"]) ==
               {:error, ~c"ab", [<<255, 99>>, "d"]}
    end

    test "invalid binary last in a nested list" do
      assert :unicode.characters_to_nfc_list([["a", <<255>>], "b"]) ==
               {:error, ~c"a", [<<255>>, "b"]}
    end

    test "invalid binary in the middle of a nested list" do
      assert :unicode.characters_to_nfc_list([["a", <<255>>, "c"], "b"]) ==
               {:error, ~c"a", [<<255>>, ["c"], "b"]}
    end

    test "invalid binary nested two lists deep" do
      assert :unicode.characters_to_nfc_list([[["a", <<255>>], "c"], "b"]) ==
               {:error, ~c"a", [<<255>>, ["c"], "b"]}
    end

    test "empty lists after an invalid binary" do
      assert :unicode.characters_to_nfc_list([[<<255>>, []], []]) ==
               {:error, [], [<<255>>, [[]], []]}
    end

    test "invalid binary before an improper tail" do
      assert :unicode.characters_to_nfc_list(["a", <<255>> | "b"]) ==
               {:error, ~c"a", [<<255>> | "b"]}
    end

    test "invalid binary as the improper tail of a nested list" do
      assert :unicode.characters_to_nfc_list([["a" | <<98, 255>>], "c"]) ==
               {:error, ~c"ab", [<<255>>, "c"]}
    end

    test "code point as the improper tail of a nested list" do
      assert :unicode.characters_to_nfc_list([[97 | 98], "c"]) ==
               ~c"abc"
    end

    test "code point as the improper tail of a nested list before an invalid binary" do
      assert :unicode.characters_to_nfc_list([[97 | 98], <<255>>]) ==
               {:error, ~c"ab", <<255>>}
    end

    test "truncated UTF-8 sequence followed by another element" do
      assert :unicode.characters_to_nfc_list(["a", <<0xC3>>, "b"]) ==
               {:error, ~c"a", [<<0xC3>>, "b"]}
    end

    test "UTF-8 sequence split across binaries" do
      assert :unicode.characters_to_nfc_list([<<0xC3>>, <<0xA9>>]) ==
               {:error, [], [<<0xC3>>, <<0xA9>>]}
    end

    test "term that isn't chardata after an invalid binary" do
      assert :unicode.characters_to_nfc_list(["a", <<255>>, :x]) ==
               {:error, ~c"a", [<<255>>, :x]}
    end

    test "text normalized across elements before an invalid binary" do
      assert :unicode.characters_to_nfc_list(["e", 0x0301, <<255>>, "b"]) ==
               {:error, [233], [<<255>>, "b"]}
    end

    test "binary breaking in the middle, not wrapped in a list" do
      assert :unicode.characters_to_nfc_list(<<97, 255, 98>>) ==
               {:error, ~c"a", <<255, 98>>}
    end

    test "deeply nested invalid binary followed by another element" do
      deep = Enum.reduce(1..100_000, <<255>>, fn _i, acc -> [acc] end)

      assert :unicode.characters_to_nfc_list([deep, "b"]) == {:error, [], [<<255>>, "b"]}
    end

    test "raises ArgumentError when input is not a list or a bitstring" do
      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_list(:abc)
      end
    end

    test "raises ArgumentError when input is a non-binary bitstring" do
      input = <<1::1, 0::1, 1::1>>

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_list(input)
      end
    end

    test "raises ArgumentError when input list contains invalid types" do
      input = [123.45, :abc]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_list(input)
      end
    end

    test "raises ArgumentError on invalid code point before normalization" do
      input = [97, 0x110000]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_list(input)
      end
    end

    test "raises ArgumentError on invalid code point after normalization" do
      input = [[?a, 0x030A], 0x110000]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_list(input)
      end
    end

    # Chardata admits a binary as the tail of an improper list, so a list that
    # ends in one is read, not turned down.
    test "reads an improper list whose tail is a binary" do
      assert :unicode.characters_to_nfc_list([?a | <<"b">>]) == ~c"ab"
    end

    test "raises ArgumentError on negative integer code point" do
      input = [-1]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_list(input)
      end
    end

    test "raises ArgumentError for an improper list whose tail is not a binary" do
      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfc_list([?a | ?b])
      end
    end

    test "error frame carries args and error_info" do
      chardata = wrap_term(:abc)

      top_frame =
        try do
          :unicode.characters_to_nfc_list(chardata)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside unicode.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:unicode, :characters_to_nfc_list, [:abc], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "characters_to_nfd_binary/1" do
    test "decomposes combining characters to NFD" do
      assert :unicode.characters_to_nfd_binary("å") == "a\u030a"
    end

    test "handles already decomposed text" do
      # "a\u030a" is already in NFD form
      input = "a\u030a"

      assert :unicode.characters_to_nfd_binary(input) == input
    end

    test "decomposes nested chardata" do
      input = [<<"abc..">>, [<<"a">>, 0x030A], <<"a">>, [0x0308], <<"o">>, 0x0308]

      assert :unicode.characters_to_nfd_binary(input) == "abc..a\u030aa\u0308o\u0308"
    end

    test "handles empty binary" do
      assert :unicode.characters_to_nfd_binary("") == ""
    end

    test "handles empty list" do
      assert :unicode.characters_to_nfd_binary([]) == ""
    end

    test "handles deeply nested lists" do
      input = [[[<<"a">>, 0x030A]]]

      assert :unicode.characters_to_nfd_binary(input) == "a\u030a"
    end

    test "handles multiple combining marks" do
      input = [<<"o">>, 0x0308, 0x0304]

      # NFD preserves combining marks in canonical order
      assert :unicode.characters_to_nfd_binary(input) == "o\u0308\u0304"
    end

    test "handles large input" do
      large_input = String.duplicate("abcdefghij", 100)

      assert :unicode.characters_to_nfd_binary(large_input) == large_input
    end

    test "handles mixed ASCII and Unicode" do
      input = [<<"hello">>, <<"  ">>, <<"å">>, <<"  world">>]

      assert :unicode.characters_to_nfd_binary(input) == "hello  a\u030a  world"
    end

    test "preserves non-combining characters" do
      input = [0x3042, 0x3044]

      assert :unicode.characters_to_nfd_binary(input) == "あい"
    end

    test "returns error tuple on invalid UTF-8 in binary" do
      invalid_binary = <<255, 255>>
      input = [<<"abc">>, invalid_binary]
      expected = {:error, <<"abc">>, invalid_binary}

      assert :unicode.characters_to_nfd_binary(input) == expected
    end

    test "rejects overlong UTF-8 sequence in binary" do
      # Overlong encoding of NUL: 0xC0 0x80 (invalid)
      invalid_binary = <<0xC0, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, "a", invalid_binary}

      assert :unicode.characters_to_nfd_binary(input) == expected
    end

    test "rejects UTF-16 surrogate range in binary" do
      # CESU-8 style encoding of U+D800: 0xED 0xA0 0x80 (invalid in UTF-8)
      invalid_binary = <<0xED, 0xA0, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, "a", invalid_binary}

      assert :unicode.characters_to_nfd_binary(input) == expected
    end

    test "rejects code points above U+10FFFF in binary" do
      # Leader 0xF5 starts sequences above Unicode max (invalid)
      invalid_binary = <<0xF5, 0x80, 0x80, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, "a", invalid_binary}

      assert :unicode.characters_to_nfd_binary(input) == expected
    end

    test "returns error tuple for truncated UTF-8 sequence" do
      # First two bytes of a 3-byte sequence (incomplete)
      incomplete_binary = <<0xE4, 0xB8>>

      input = ["a", incomplete_binary]

      expected = {:error, "a", incomplete_binary}

      assert :unicode.characters_to_nfd_binary(input) == expected
    end

    test "invalid binary followed by another element" do
      assert :unicode.characters_to_nfd_binary(["a", <<255>>, "b"]) ==
               {:error, "a", [<<255>>, "b"]}
    end

    test "invalid binary in the middle of a nested list" do
      assert :unicode.characters_to_nfd_binary([["a", <<255>>, "c"], "b"]) ==
               {:error, "a", [<<255>>, ["c"], "b"]}
    end

    test "text normalized to NFD before an invalid binary" do
      assert :unicode.characters_to_nfd_binary(["å", <<255>>, "b"]) ==
               {:error, "a\u030A", [<<255>>, "b"]}
    end

    test "raises ArgumentError when input is not a list or a bitstring" do
      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfd_binary(:abc)
      end
    end

    test "raises ArgumentError when input is a non-binary bitstring" do
      input = <<1::1, 0::1, 1::1>>

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfd_binary(input)
      end
    end

    test "raises ArgumentError when input list contains invalid types" do
      input = [123.45, :abc]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfd_binary(input)
      end
    end

    test "raises ArgumentError on invalid code point" do
      input = [97, 0x110000]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfd_binary(input)
      end
    end

    test "raises ArgumentError on invalid code point after normalization" do
      input = [<<"a">>, 0x030A, 0x110000]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfd_binary(input)
      end
    end

    test "error frame carries args and error_info" do
      chardata = wrap_term(:abc)

      top_frame =
        try do
          :unicode.characters_to_nfd_binary(chardata)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside unicode.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:unicode, :characters_to_nfd_binary, [:abc], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "characters_to_nfkc_binary/1" do
    test "normalizes combining characters to NFKC" do
      assert :unicode.characters_to_nfkc_binary("a\u030a") == "å"
    end

    test "handles already normalized text" do
      assert :unicode.characters_to_nfkc_binary("åäö") == "åäö"
    end

    test "normalizes nested chardata" do
      input = ["abc..", ["a", 0x030A], "a", [0x0308], "o", 0x0308]

      assert :unicode.characters_to_nfkc_binary(input) == "abc..åäö"
    end

    test "handles empty binary" do
      assert :unicode.characters_to_nfkc_binary("") == ""
    end

    test "handles empty list" do
      assert :unicode.characters_to_nfkc_binary([]) == ""
    end

    test "handles deeply nested lists" do
      input = [[["a", 0x030A]]]

      assert :unicode.characters_to_nfkc_binary(input) == "å"
    end

    test "handles multiple combining marks" do
      input = ["o", 0x0308, 0x0304]

      # Normalized form combines these in canonical order
      assert :unicode.characters_to_nfkc_binary(input) == "ȫ"
    end

    test "handles large input" do
      large_input = String.duplicate("abcdefghij", 100)

      assert :unicode.characters_to_nfkc_binary(large_input) == large_input
    end

    test "handles mixed ASCII and Unicode" do
      input = ["hello", " ", "a", 0x030A, " world"]

      assert :unicode.characters_to_nfkc_binary(input) == "hello å world"
    end

    test "preserves non-combining characters" do
      input = [0x3042, 0x3044]

      assert :unicode.characters_to_nfkc_binary(input) == "あい"
    end

    test "normalizes compatibility characters" do
      # NFKC normalizes compatibility characters like ℌ (U+210C) to H (U+0048)
      input = "\u210C"

      assert :unicode.characters_to_nfkc_binary(input) == "H"
    end

    test "normalizes ligatures" do
      # NFKC normalizes ligatures like ﬁ (U+FB01) to fi (U+0066 U+0069)
      input = "\uFB01"

      assert :unicode.characters_to_nfkc_binary(input) == "fi"
    end

    test "normalizes width variants" do
      # NFKC normalizes fullwidth forms like Ａ (U+FF21) to A (U+0041)
      input = "\uFF21"

      assert :unicode.characters_to_nfkc_binary(input) == "A"
    end

    test "normalizes fullwidth numbers" do
      # NFKC normalizes fullwidth digits: ３２ -> 32
      input = [0xFF13, 0xFF12]

      assert :unicode.characters_to_nfkc_binary(input) == "32"
    end

    test "returns error tuple on invalid UTF-8 in binary" do
      invalid_binary = <<255, 255>>
      input = ["abc", invalid_binary]
      expected = {:error, "abc", invalid_binary}

      assert :unicode.characters_to_nfkc_binary(input) == expected
    end

    test "rejects overlong UTF-8 sequence in binary" do
      # Overlong encoding of NUL: 0xC0 0x80 (invalid)
      invalid_binary = <<0xC0, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, "a", invalid_binary}

      assert :unicode.characters_to_nfkc_binary(input) == expected
    end

    test "rejects UTF-16 surrogate range in binary" do
      # CESU-8 style encoding of U+D800: 0xED 0xA0 0x80 (invalid in UTF-8)
      invalid_binary = <<0xED, 0xA0, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, "a", invalid_binary}

      assert :unicode.characters_to_nfkc_binary(input) == expected
    end

    test "rejects code points above U+10FFFF in binary" do
      # Leader 0xF5 starts sequences above Unicode max (invalid)
      invalid_binary = <<0xF5, 0x80, 0x80, 0x80>>

      input = ["a", invalid_binary]

      expected = {:error, "a", invalid_binary}

      assert :unicode.characters_to_nfkc_binary(input) == expected
    end

    test "returns error tuple for truncated UTF-8 sequence" do
      # First two bytes of a 3-byte sequence (incomplete)
      incomplete_binary = <<0xE4, 0xB8>>

      input = ["a", incomplete_binary]

      expected = {:error, "a", incomplete_binary}

      assert :unicode.characters_to_nfkc_binary(input) == expected
    end

    test "returns error tuple for single invalid binary not wrapped in a list" do
      invalid_binary = <<255, 255>>

      expected = {:error, "", invalid_binary}

      assert :unicode.characters_to_nfkc_binary(invalid_binary) == expected
    end

    test "invalid binary followed by another element" do
      assert :unicode.characters_to_nfkc_binary(["a", <<255>>, "b"]) ==
               {:error, "a", [<<255>>, "b"]}
    end

    test "invalid binary in the middle of a nested list" do
      assert :unicode.characters_to_nfkc_binary([["a", <<255>>, "c"], "b"]) ==
               {:error, "a", [<<255>>, ["c"], "b"]}
    end

    test "text normalized to NFKC before an invalid binary" do
      assert :unicode.characters_to_nfkc_binary(["ﬁ", <<255>>, "b"]) ==
               {:error, "fi", [<<255>>, "b"]}
    end

    test "raises ArgumentError when input is not a list or a bitstring" do
      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkc_binary(:abc)
      end
    end

    test "raises ArgumentError when input is a non-binary bitstring" do
      input = <<1::1, 0::1, 1::1>>

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkc_binary(input)
      end
    end

    test "raises ArgumentError when input list contains invalid types" do
      input = [123.45, :abc]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkc_binary(input)
      end
    end

    test "raises ArgumentError on negative integer code point" do
      input = [-1]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkc_binary(input)
      end
    end

    test "raises ArgumentError on invalid code point before normalization" do
      input = [97, 0x110000]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkc_binary(input)
      end
    end

    test "raises ArgumentError on invalid code point after normalization" do
      input = ["a", 0x030A, 0x110000]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkc_binary(input)
      end
    end

    test "error frame carries args and error_info" do
      chardata = wrap_term(:abc)

      top_frame =
        try do
          :unicode.characters_to_nfkc_binary(chardata)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside unicode.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:unicode, :characters_to_nfkc_binary, [:abc], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "characters_to_nfkd_binary/1" do
    test "normalizes combining characters to NFKD" do
      # Input: "a" + combining ring above (decomposed form)
      # NFKD: keeps it as decomposed
      assert :unicode.characters_to_nfkd_binary("a\u030a") == "a\u030a"
    end

    test "decomposes already normalized precomposed characters" do
      # Input: precomposed "å" (U+00E5)
      # NFKD: decomposes to "a" + combining ring above (U+0061 + U+030A)
      assert :unicode.characters_to_nfkd_binary("å") == "a\u030a"
    end

    test "normalizes nested chardata" do
      input = [
        "abc..",
        ["a", 0x030A],
        "a",
        [0x0308],
        "o",
        0x0308
      ]

      # Expected: "abc.." + "a\u030a" + "a\u0308" + "o\u0308"
      assert :unicode.characters_to_nfkd_binary(input) == "abc..a\u030aa\u0308o\u0308"
    end

    test "handles empty binary" do
      assert :unicode.characters_to_nfkd_binary("") == ""
    end

    test "handles empty list" do
      assert :unicode.characters_to_nfkd_binary([]) == ""
    end

    test "handles deeply nested lists" do
      input = [
        [
          [
            "a",
            0x030A
          ]
        ]
      ]

      assert :unicode.characters_to_nfkd_binary(input) == "a\u030a"
    end

    test "handles multiple combining marks" do
      input = [
        "o",
        0x0308,
        0x0304
      ]

      # NFKD keeps combining marks as-is
      assert :unicode.characters_to_nfkd_binary(input) == "o\u0308\u0304"
    end

    test "handles large input" do
      large_input = String.duplicate("abcdefghij", 100)
      assert :unicode.characters_to_nfkd_binary(large_input) == large_input
    end

    test "handles mixed ASCII and Unicode" do
      input = [
        "hello",
        " ",
        "a",
        0x030A,
        " world"
      ]

      assert :unicode.characters_to_nfkd_binary(input) == "hello a\u030a world"
    end

    test "preserves non-combining characters" do
      input = [0x3042, 0x3044]

      assert :unicode.characters_to_nfkd_binary(input) == "あい"
    end

    test "normalizes compatibility characters" do
      # NFKD normalizes compatibility characters like ℌ (U+210C) to H (U+0048)
      input = "\u210C"

      assert :unicode.characters_to_nfkd_binary(input) == "H"
    end

    test "normalizes ligatures" do
      # NFKD normalizes ligatures like ﬁ (U+FB01) to fi (U+0066 U+0069)
      input = "\uFB01"

      assert :unicode.characters_to_nfkd_binary(input) == "fi"
    end

    test "normalizes width variants" do
      # NFKD normalizes fullwidth forms like Ａ (U+FF21) to A (U+0041)
      input = "\uFF21"

      assert :unicode.characters_to_nfkd_binary(input) == "A"
    end

    test "returns error tuple on invalid UTF-8 in binary" do
      invalid_binary = <<255, 255>>
      input = ["abc", invalid_binary]
      expected = {:error, "abc", invalid_binary}

      assert :unicode.characters_to_nfkd_binary(input) == expected
    end

    test "normalizes prefix in error tuple" do
      # Prefix contains precomposed "å" (U+00E5) which should be normalized to "a" + U+030A
      invalid_binary = <<255, 255>>

      input = ["å", invalid_binary]

      expected = {:error, "a\u030a", invalid_binary}

      assert :unicode.characters_to_nfkd_binary(input) == expected
    end

    test "rejects overlong encoding (2-byte for ASCII)" do
      # Overlong encoding: 'A' (U+0041) encoded as 2 bytes: 0xC1 0x81
      invalid_binary = <<0xC1, 0x81>>

      input = ["abc", invalid_binary]

      expected = {:error, "abc", invalid_binary}

      assert :unicode.characters_to_nfkd_binary(input) == expected
    end

    test "rejects overlong encoding (3-byte for 2-byte range)" do
      # Overlong encoding: U+007F encoded as 3 bytes: 0xE0 0x81 0xBF
      invalid_binary = <<0xE0, 0x81, 0xBF>>

      input = ["test", invalid_binary]

      expected = {:error, "test", invalid_binary}

      assert :unicode.characters_to_nfkd_binary(input) == expected
    end

    test "rejects UTF-16 surrogate (high surrogate)" do
      # UTF-16 high surrogate: U+D800 encoded as 0xED 0xA0 0x80
      invalid_binary = <<0xED, 0xA0, 0x80>>

      input = ["hello", invalid_binary]

      expected = {:error, "hello", invalid_binary}

      assert :unicode.characters_to_nfkd_binary(input) == expected
    end

    test "rejects UTF-16 surrogate (low surrogate)" do
      # UTF-16 low surrogate: U+DFFF encoded as 0xED 0xBF 0xBF
      invalid_binary = <<0xED, 0xBF, 0xBF>>

      input = ["world", invalid_binary]

      expected = {:error, "world", invalid_binary}

      assert :unicode.characters_to_nfkd_binary(input) == expected
    end

    test "rejects code point above U+10FFFF" do
      # U+110000 encoded as 4 bytes: 0xF4 0x90 0x80 0x80
      invalid_binary = <<0xF4, 0x90, 0x80, 0x80>>

      input = ["xyz", invalid_binary]

      expected = {:error, "xyz", invalid_binary}

      assert :unicode.characters_to_nfkd_binary(input) == expected
    end

    test "rejects 4-byte overlong encoding" do
      # Overlong encoding: U+FFFF encoded as 4 bytes: 0xF0 0x8F 0xBF 0xBF
      invalid_binary = <<0xF0, 0x8F, 0xBF, 0xBF>>

      input = ["pre", invalid_binary]

      expected = {:error, "pre", invalid_binary}

      assert :unicode.characters_to_nfkd_binary(input) == expected
    end

    test "returns error tuple for truncated UTF-8 sequence" do
      # Truncated UTF-8: start of a 2-byte sequence without continuation
      truncated_binary = <<0xC3>>

      input = ["test", truncated_binary]

      expected = {:error, "test", truncated_binary}

      assert :unicode.characters_to_nfkd_binary(input) == expected
    end

    test "rejects standalone continuation byte" do
      # Continuation byte (10xxxxxx) at start of sequence is invalid
      invalid_binary = <<0x80>>

      input = ["valid", invalid_binary]

      expected = {:error, "valid", invalid_binary}

      assert :unicode.characters_to_nfkd_binary(input) == expected
    end

    test "invalid binary followed by another element" do
      assert :unicode.characters_to_nfkd_binary(["a", <<255>>, "b"]) ==
               {:error, "a", [<<255>>, "b"]}
    end

    test "invalid binary in the middle of a nested list" do
      assert :unicode.characters_to_nfkd_binary([["a", <<255>>, "c"], "b"]) ==
               {:error, "a", [<<255>>, ["c"], "b"]}
    end

    test "text normalized to NFKD before an invalid binary" do
      assert :unicode.characters_to_nfkd_binary(["ﬁ", <<255>>, "b"]) ==
               {:error, "fi", [<<255>>, "b"]}
    end

    test "raises ArgumentError when input is not a list or a bitstring" do
      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkd_binary(:abc)
      end
    end

    test "raises ArgumentError when input is a non-binary bitstring" do
      input = <<1::1, 0::1, 1::1>>

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkd_binary(input)
      end
    end

    test "raises ArgumentError when input is a single integer" do
      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkd_binary(65)
      end
    end

    test "raises ArgumentError when input list contains invalid types" do
      input = [123.45, :abc]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkd_binary(input)
      end
    end

    test "raises ArgumentError on invalid code point before normalization" do
      input = [97, 0x110000]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkd_binary(input)
      end
    end

    test "raises ArgumentError on invalid code point after normalization" do
      input = [
        "a",
        0x030A,
        0x110000
      ]

      expected_msg =
        build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        :unicode.characters_to_nfkd_binary(input)
      end
    end

    test "error frame carries args and error_info" do
      chardata = wrap_term(:abc)

      top_frame =
        try do
          :unicode.characters_to_nfkd_binary(chardata)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside unicode.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:unicode, :characters_to_nfkd_binary, [:abc], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end
end
