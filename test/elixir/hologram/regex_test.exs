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

    test "puts the parsed regex of a pattern with a UTF verb" do
      {:ok, exported} = :re.compile("(*UTF)é", [:export])

      assert {:re_exported_pattern, _header, "(*UTF)é", [:export], code} =
               to_client_pattern(exported)

      assert code == ~s'S2RP[0,[[25,"skipsTornStart"],[25,"UTF"],"é"]]'
    end

    test "returns a pattern in the client's form unchanged, also with another regex's source" do
      {:ok, exported} = :re.compile("ab", [:export])
      client_pattern = to_client_pattern(exported)
      tampered = put_elem(client_pattern, 2, "cd")

      assert to_client_pattern(client_pattern) == client_pattern
      assert to_client_pattern(tampered) == tampered
    end

    test "returns a tuple that isn't a valid exported pattern unchanged" do
      {:ok, exported} = :re.compile("ab", [:export])

      tampered_patterns = [
        put_elem(exported, 1, "header"),
        put_elem(exported, 2, "("),
        put_elem(exported, 2, ~c"ab"),
        put_elem(exported, 3, [:bad]),
        put_elem(exported, 3, :bad),
        put_elem(exported, 4, "S2RP"),
        {:re_exported_pattern, 1, 2, 3, 4}
      ]

      for tampered <- tampered_patterns do
        assert to_client_pattern(tampered) == tampered
      end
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

  describe "to_parsed_json/2" do
    test "gives the parsed regex as JSON" do
      assert to_parsed_json("é+", [:unicode]) == {:ok, ~s'[2,1,null,0,"é"]'}
    end

    test "returns :error when the parser doesn't handle a construct" do
      assert to_parsed_json("a(?C1)b", []) == :error
    end

    test "returns :error for a regex that doesn't compile" do
      assert to_parsed_json("(", []) == :error
      assert to_parsed_json("a", [:bad]) == :error
      assert to_parsed_json("a", :bad) == :error
      assert to_parsed_json(:bad, []) == :error
    end
  end
end
