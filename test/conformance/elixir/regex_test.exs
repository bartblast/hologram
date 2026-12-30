defmodule Hologram.Conformance.Elixir.RegexTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"classes like [[:lower:]] match only ASCII characters on the client, even with the u flag (#1825)",
     [:"doctest module Regex (2)", :"test Unicode"]},
    {"defines a module, which waits for a message, and a case can't do that until it runs " <>
       "in its own process (#2996), and past that loads the module's code, which the client " <>
       "can't do yet either (#2318)", [:"test module attribute"]},
    {"evaluates code that defines a module, which the client can't do yet (#2318), and which waits for " <>
       "a message first, and a case can't do that until it runs in its own process (#2996)",
     [:"test module attribute in match context"]}
  ]

  # The test file of Elixir 1.19 doesn't have this test.
  @not_run_since_1_20 [
    {"the browser's RegExp has no match limit, so the matches run for longer than a case may, " <>
       "and raise nothing (#2991)", [:"test raises when the match limit is reached"]}
  ]

  test "regex_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "regex_test"}, tmp_dir,
      failing: @failing,
      not_run: from_elixir("1.20.0", @not_run_since_1_20)
    )
  end
end
