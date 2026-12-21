defmodule Hologram.RegexTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Regex

  describe "to_client_pattern/1" do
    test "puts the parsed regex in place of the server's code" do
      options = [:export, :unicode]
      {:ok, exported} = :re.compile("(é)\\d", options)

      # The same tuple as in test/javascript/erts/regex/regex_compiler_test.mjs
      assert to_client_pattern(exported) ==
               {:re_exported_pattern, <<"re-PCRE2", 58, 221, 220, 124, 0, 0>>, "(é)\\d", options,
                ~s'S2RP[0,[[26,1,null,"é"],[5,"d",0]]]'}
    end

    test "puts the parsed regex of a non-ASCII pattern without the unicode option" do
      {:ok, exported} = :re.compile("é+", [:export])

      # The same tuple as in test/javascript/erts/regex/regex_compiler_test.mjs
      assert to_client_pattern(exported) ==
               {:re_exported_pattern, <<"re-PCRE2", 74, 172, 228, 231, 0, 0>>, "é+", [:export],
                ~s'S2RP[0,["Ã",[2,1,null,0,"\u00A9"]]]'}
    end

    test "returns the server's pattern when the parser doesn't handle a construct" do
      {:ok, exported} = :re.compile("a(?C1)b", [:export])

      assert to_client_pattern(exported) == exported
    end

    test "gives a pattern the server imports with its options" do
      {:ok, exported} =
        :re.compile("(a)é$", [:export, :caseless, :unicode, {:newline, :crlf}])

      re_pattern =
        exported
        |> to_client_pattern()
        |> :re.import()

      assert {:re_pattern, 1, 1, 1, _ref} = re_pattern
      assert :re.run("xAÉ\r\n", re_pattern) == {:match, [{1, 3}, {1, 1}]}
    end
  end
end
