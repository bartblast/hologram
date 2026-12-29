defmodule Hologram.Conformance.Elixir.OptionParserTest do
  use Hologram.Test.StdlibCase, async: false

  test "option_parser_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "option_parser_test"}, tmp_dir,
      failing: [
        {"capture IO, which starts a process, and the client can't do that yet (#2304)",
         [
           # OptionParserTest has a test with this name too, and that one passes.
           {OptionsParserDeprecationsTest, :"test parses --key value option"},
           :"test does not interpret undefined options with value as boolean",
           :"test multi-word option",
           :"test parses -ab as -a -b",
           :"test parses boolean option",
           :"test parses mixed options",
           :"test parses more than one boolean option",
           :"test parses more than one boolean options as the alias",
           :"test parses more than one key-value pair options"
         ]}
      ]
    )
  end
end
