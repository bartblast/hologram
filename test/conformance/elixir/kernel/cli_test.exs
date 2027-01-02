defmodule Hologram.Conformance.Elixir.Kernel.CLITest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"start elixir, elixirc or iex in a system process, which the client can't do",
     [
       :"test --eval smoke test",
       :"test --help smoke test",
       :"test --short-version smoke test",
       :"test --version smoke test",
       :"test blames exceptions",
       :"test can be invoked multiple times",
       :"test combining --help results in error",
       :"test combining --short-version results in error",
       :"test compiles code",
       :"test fails on missing patterns",
       :"test fails on missing write access to .beam file",
       :"test fails on wrong arguments",
       :"test file smoke test",
       :"test formats errors",
       :"test iex smoke test",
       :"test invokes at_exit callbacks",
       :"test invokes command on remote node",
       :"test invokes command on remote node without host and --name after --rpc-eval",
       :"test parses paths",
       :"test properly formats errors"
     ]}
  ]

  test "kernel/cli_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/cli_test"}, tmp_dir, failing: @failing)
  end
end
