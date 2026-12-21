defmodule Hologram.Test.StdlibRunnerTest do
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO
  import Hologram.Test.StdlibRunner

  alias Hologram.Test.StdlibPage
  alias Hologram.Test.StdlibSuite
  alias Wallaby.HTTPClient
  alias Wallaby.SessionStore

  @moduletag :skip_on_windows
  @moduletag :stdlib
  # Chrome's first start on a fresh machine can take minutes.
  @moduletag timeout: 300_000
  @moduletag :tmp_dir

  describe "run/4" do
    test "runs an OTP suite, with a new browser after a case that hangs", %{tmp_dir: tmp_dir} do
      # Shows that browsers/0 finds a running browser, for the check that none is left. It starts
      # before the suite is compiled, so it may wait as long as the test may run.
      browser_seen = Task.async(fn -> wait_until(fn -> browsers() != [] end, 300_000) end)

      statuses =
        @fixtures_dir
        |> Path.join("stdlib/runner_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, case_timeout: 1_000, log_dir: tmp_dir, not_run: [:not_run])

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
               passes_after_hangs: :passed,
               passes: :passed
             ] = statuses

      Task.await(browser_seen)
      wait_until(fn -> browsers() == [] end)

      # A case that fails both times has its error in the result already.
      refute tmp_dir
             |> Path.join("hangs.txt")
             |> File.exists?()
    end

    test "calls init_per_testcase and end_per_testcase around each case", %{tmp_dir: tmp_dir} do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/callbacks_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, [])

      assert statuses == [
               case_gets_config: :passed,
               end_gets_config:
                 {:failed, "end_per_testcase returned {:fail, [case_name: :end_gets_config]}"},
               init_returns_skip: {:skipped, ~c"returned"},
               init_returns_skipped: {:skipped, ~c"returned"},
               init_throws_skip: {:skipped, ~c"thrown"},
               init_exits_with_skip: {:skipped, ~c"exited"},
               init_skips_and_saves: {:skipped, ~c"saved"},
               init_raises:
                 {:failed, "init_per_testcase failed: ** (ArgumentError) argument error"},
               init_raises_skip:
                 {:failed,
                  "init_per_testcase failed: ** (ErlangError) Erlang error: {:skip, ~c\"raised\"}"},
               init_throws: {:failed, "init_per_testcase failed: ** (throw) :my_reason"},
               init_returns_failure: {:failed, "init_per_testcase returned {:fail, :my_reason}"},
               init_returns_no_list: {:failed, "init_per_testcase returned :ok"},
               init_returns_other_items: {:failed, "init_per_testcase returned [:my_item]"},
               skips: {:skipped, ~c"case"},
               skips_and_end_raises:
                 {:failed, "end_per_testcase failed: ** (ArgumentError) argument error"},
               skips_and_end_returns_failure:
                 {:failed, "end_per_testcase returned {:fail, :my_reason}"},
               end_raises:
                 {:failed, "end_per_testcase failed: ** (ArgumentError) argument error"},
               end_throws_skip:
                 {:failed, "end_per_testcase failed: ** (throw) {:skip, ~c\"thrown\"}"},
               end_returns_failure: {:failed, "end_per_testcase returned {:fail, :my_reason}"},
               end_returns_other_value: :passed,
               fails_and_end_raises: {:failed, "** (exit) :case_reason"},
               fails_and_end_returns_failure:
                 {:failed, "end_per_testcase returned {:fail, :my_reason}"}
             ]
    end

    test "reports a case that hangs only in its first browser", %{tmp_dir: tmp_dir} do
      page_path = Path.join(tmp_dir, "page.html")

      answer =
        ~s/Promise.resolve(JSON.stringify({case: JSON.stringify({ok: {atom: "ok"}})}))/

      write_page(page_path, "name === 'hangs_once' ? new Promise(() => {}) : #{answer}")

      # The second browser gets a page on which every case answers.
      :telemetry.attach(
        page_path,
        [:bandit, :request, :stop],
        &__MODULE__.handle_request/4,
        {page_path, answer}
      )

      on_exit(fn -> :telemetry.detach(page_path) end)

      suite = %StdlibSuite{
        beam_dir: tmp_dir,
        cases: [
          %{module: :my_suite, name: :passes, groups: []},
          %{
            module: :my_suite,
            name: :hangs_once,
            groups: [%{id: 1, name: :outer}, %{id: 2, name: :inner}]
          }
        ],
        kind: :otp,
        modules: [:my_suite],
        callbacks: []
      }

      {results, output} =
        with_io(fn -> run(suite, "page.html", tmp_dir, case_timeout: 1_000, log_dir: tmp_dir) end)

      assert [
               %{module: :my_suite, name: :passes, groups: [], status: :passed},
               %{
                 module: :my_suite,
                 name: :hangs_once,
                 groups: [:outer, :inner],
                 status: :passed
               }
             ] = results

      message =
        ":my_suite :hangs_once answered only in a second browser: no answer within 1000 ms\n"

      assert output =~ message

      assert tmp_dir
             |> Path.join("hangs.txt")
             |> File.read!() == message
    end

    test "leaves no browser when it's cut off while the browser hangs", %{tmp_dir: tmp_dir} do
      # Exit callbacks run in reverse order, so this one runs after the runner's.
      on_exit(fn -> wait_until(fn -> browsers() == [] end) end)

      tmp_dir
      |> Path.join("page.html")
      |> write_page("null")

      suite = %StdlibSuite{
        beam_dir: tmp_dir,
        cases: [%{module: :my_suite, name: :my_case, groups: []}],
        kind: :otp,
        modules: [:my_suite],
        callbacks: []
      }

      # ChromeDriver refuses the timeout, once the page is loaded.
      assert_raise MatchError, fn -> run(suite, "page.html", tmp_dir, case_timeout: -1) end

      # ExUnit's cutoff would fail the test, so this leaves behind what it does: a request the
      # browser never answers. Without one ChromeDriver can still end the browser.
      [session] = SessionStore.list_sessions_for(owner_pid: self())
      params = %{args: [], script: "while (true) {}"}
      spawn(fn -> HTTPClient.request(:post, session.url <> "/execute/async", params) end)
      Process.sleep(500)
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

  @doc false
  @spec handle_request([atom], map, map, {Path.t(), String.t()}) :: :ok
  def handle_request(_event, _measurements, _metadata, {page_path, answer}),
    do: write_page(page_path, answer)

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

  defp write_page(path, answer) do
    File.write!(path, "<script>globalThis.runCase = (_module, name) => #{answer};</script>")
  end
end
