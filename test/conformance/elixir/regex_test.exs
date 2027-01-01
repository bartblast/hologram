defmodule Hologram.Conformance.Elixir.RegexTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"defines a module, which the client can't do yet (#3287)", [:"test module attribute"]},
    {"evaluates code that defines a module, which the client can't do yet (#3287)",
     [:"test module attribute in match context"]}
  ]

  test "regex_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "regex_test"}, tmp_dir,
      # "test raises when the match limit is reached" reaches it six times, which takes longer than
      # the default limit of a case.
      case_timeout: 50_000,
      failing: @failing
    )
  end
end
