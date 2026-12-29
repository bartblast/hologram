defmodule Hologram.Conformance.Elixir.RegexTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"classes like [[:lower:]] match only ASCII characters on the client, even with the u flag (#1825)",
     [:"doctest module Regex (2)", :"test Unicode"]},
    {"defines a module, which waits for a message, and a case can't do that until it runs " <>
       "in its own process (#2996), and past that loads the module's code, which the client " <>
       "can't do yet either (#2318)", [:"test module attribute"]},
    {"evaluates code, which the client can't do yet (#2330), and the code defines a module, " <>
       "which it can't do yet either (#2318)", [:"test module attribute in match context"]}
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
