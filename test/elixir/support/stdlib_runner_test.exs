defmodule Hologram.Test.StdlibRunnerTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.StdlibRunner

  alias Hologram.Test.StdlibPage
  alias Hologram.Test.StdlibSuite

  @moduletag :skip_on_windows
  @moduletag :stdlib
  # Chrome's first start on a fresh machine can take minutes.
  @moduletag timeout: 300_000
  @moduletag :tmp_dir

  describe "run/4" do
    test "runs an OTP suite, with a new browser after a case that hangs", %{tmp_dir: tmp_dir} do
      # Shows that browsers/0 finds a running browser, for the check that none is left.
      browser_seen = Task.async(fn -> wait_until(fn -> browsers() != [] end, 10_000) end)

      statuses =
        @fixtures_dir
        |> Path.join("stdlib/runner_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, case_timeout: 1_000, not_run: [:not_run])

      assert [
               passes: :passed,
               fails_match:
                 {:failed, "** (MatchError) no match of right hand side value" <> _rest},
               misses_function:
                 {:failed, ":missing_module.missing_function/1 isn't on the client"},
               returns_failure: {:failed, "returned {:failed, :returned}"},
               returns_skip: {:skipped, ~c"returned"},
               throws_skip: {:skipped, ~c"thrown"},
               loops: {:failed, "no answer within 1000 ms"},
               never_settles: {:failed, "no answer within 1000 ms"},
               passes_after_hangs: :passed
             ] = statuses

      Task.await(browser_seen)
      wait_until(fn -> browsers() == [] end)
    end

    test "runs an ExUnit file", %{tmp_dir: tmp_dir} do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/runner_cases.exs")
        |> StdlibSuite.compile_elixir!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, [])

      assert [
               "test calls a hand-ported function": :passed,
               "test fails an assertion": {:failed, "** (ExUnit.AssertionError)" <> details},
               "test raises": {:failed, "** (ArgumentError) my message"},
               "test returns a skip tuple": :passed
             ] = statuses

      assert details =~ ~s'left:  "ABC"\nright: "abc"'
    end
  end

  # The browsers this BEAM started, by the switch BrowserSession.start_wallaby/1 gives them.
  defp browsers do
    {output, 0} = System.cmd("ps", ["-A", "-ww", "-o", "command="])

    output
    |> String.split("\n")
    |> Enum.filter(&(&1 =~ ~r/--hologram-test-run=#{System.pid()}( |$)/))
  end

  defp run_suite(suite, tmp_dir, opts) do
    on_exit(fn -> StdlibSuite.unload(suite) end)

    static_dir = Path.join(tmp_dir, "static")
    page = StdlibPage.build!(suite, static_dir)

    for result <- run(suite, page, static_dir, opts), do: {result.name, result.status}
  end
end
