defmodule Hologram.Test.StdlibRunnerTest do
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO
  import Hologram.Test.StdlibRunner

  alias Hologram.Test.Fixtures.Stdlib.ContextCases
  alias Hologram.Test.Fixtures.Stdlib.ParameterizedCases
  alias Hologram.Test.Fixtures.Stdlib.RaisingContextCases
  alias Hologram.Test.Fixtures.Stdlib.RaisingParameterizedCases
  alias Hologram.Test.Fixtures.Stdlib.SecondContextCases
  alias Hologram.Test.Fixtures.Stdlib.SkippedCases
  alias Hologram.Test.Fixtures.Stdlib.SkippedModule
  alias Hologram.Test.StdlibPage
  alias Hologram.Test.StdlibSuite
  alias Wallaby.HTTPClient
  alias Wallaby.SessionStore

  @moduletag :skip_on_windows
  @moduletag :stdlib
  # Chrome's first start on a fresh machine can take minutes.
  @moduletag timeout: 300_000
  @moduletag :tmp_dir

  # What the functions of a hand-written page answer: a promise that never settles, an error that
  # ChromeDriver reports in place of an answer, the result of a case that passed, the results of an
  # init callback that skipped and of one that returned ok, and the one of a callback that threw a
  # skip.
  @hang_js "new Promise(() => {})"
  @error_js "(() => { throw new Error('my_error'); })()"
  @ok_result_js ~s/JSON.stringify({ok: {atom: "ok"}})/
  @ok_js "{case: #{@ok_result_js}}"
  @skip_js ~s/JSON.stringify({ok: {tuple: [{atom: "skip"}, {atom: "my_reason"}]}})/

  @throw_skip_js ~s/JSON.stringify({error: {kind: {atom: "throw"}, value: {tuple: [{atom: "skip"}, {atom: "my_reason"}]}, topFrame: null}})/

  describe "run/4" do
    test "runs an OTP suite, with a new browser after a case that hangs", %{tmp_dir: tmp_dir} do
      # Shows that browsers/0 finds a running browser, for the check that none is left. It starts
      # before the suite is compiled, so it may wait as long as the test may run.
      browser_seen = Task.async(fn -> wait_until(fn -> browsers() != [] end, 300_000) end)

      statuses =
        @fixtures_dir
        |> Path.join("stdlib/runner_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir,
          case_timeout: 1_000,
          log_dir: tmp_dir,
          not_run: [:not_run]
        )

      assert [
               passes: :passed,
               logs: :passed,
               sets_timetrap: :passed,
               gets_timetrap_info: :passed,
               gets_config_default: :passed,
               gets_dirs: :passed,
               writes_to_priv_dir: :passed,
               compiles_module_on_page: :passed,
               doesnt_compile_other_module: :passed,
               has_fixed_timezone: :passed,
               fails_match:
                 {:failed, "** (MatchError) no match of right hand side value" <> _rest},
               misses_function:
                 {:failed, ":missing_module.missing_function/1 isn't on the client"},
               returns_failure: {:failed, "returned {:failed, :returned}"},
               returns_skip: {:skipped, ~c"returned"},
               saves_skip: {:skipped, ~c"saved"},
               throws_skip: {:skipped, ~c"thrown"},
               loops: {:failed, {:timeout, 1_000}},
               never_settles: {:failed, {:timeout, 1_000}},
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
                 {:failed,
                  "end_per_testcase returned " <>
                    inspect(
                      {:fail,
                       [
                         case_name: :end_gets_config,
                         data_dir: ~c"/data/",
                         priv_dir: ~c"/$hologram/files/priv_dir/"
                       ]}
                    )},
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
               init_returns_other_items:
                 {:failed,
                  "init_per_testcase returned #{inspect([:my_item, {:data_dir, ~c"/data/"}, {:priv_dir, ~c"/$hologram/files/priv_dir/"}])}"},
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

    test "calls the callbacks of the suite and its groups around the cases in them",
         %{tmp_dir: tmp_dir} do
      suite =
        @fixtures_dir
        |> Path.join("stdlib/scopes_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"))

      results =
        suite
        |> run_built_suite(tmp_dir, case_timeout: 1_000, log_dir: tmp_dir, not_run: [:not_run])
        |> Enum.map(&{&1.name, &1.groups, &1.callback?, &1.status})

      # The calls since the browser started that replaced the one that hung in the second run of
      # loops/1.
      calls = [
        :init_suite,
        {:init, :hangs},
        {:init, :hangs_inner},
        :after_loop,
        {:end, :hangs_inner, [:hangs_inner, :hangs]},
        {:end, :hangs, [:hangs]},
        :top,
        {:init, :outer},
        :in_outer,
        {:init, :inner},
        :in_inner,
        {:end, :inner, [:inner, :outer]},
        :after_inner,
        {:end, :outer, [:outer]},
        {:init, :twice},
        :in_twice,
        {:end, :twice, [:twice]},
        {:init, :skips},
        {:init, :raises},
        {:init, :returns_failure},
        {:init, :returns_no_config},
        {:init, :end_raises},
        :in_end_raises,
        {:end, :end_raises, [:end_raises]},
        {:init, :end_returns_failure},
        :in_end_returns_failure,
        {:end, :end_returns_failure, [:end_returns_failure]},
        {:init, :twice},
        :in_twice,
        {:end, :twice, [:twice]}
      ]

      assert results == [
               {:loops, [:hangs, :hangs_inner], false, {:failed, {:timeout, 1_000}}},
               {:after_loop, [:hangs, :hangs_inner], false, :passed},
               {:top, [], false, :passed},
               {:in_outer, [:outer], false, :passed},
               {:in_inner, [:outer, :inner], false, :passed},
               {:after_inner, [:outer], false, :passed},
               {:in_twice, [:twice], false, :passed},
               {:in_skips, [:skips], false, {:skipped, ~c"group"}},
               {:in_skips_inner, [:skips, :skips_inner], false, {:skipped, ~c"group"}},
               {:init_per_group, [:raises], true, {:failed, "** (ArgumentError) argument error"}},
               {:init_per_group, [:returns_failure], true,
                {:failed, "returned {:fail, :my_reason}"}},
               {:init_per_group, [:returns_no_config], true, {:failed, "returned :ok"}},
               {:in_end_raises, [:end_raises], false, :passed},
               {:end_per_group, [:end_raises], true,
                {:failed, "** (ArgumentError) argument error"}},
               {:in_end_returns_failure, [:end_returns_failure], false, :passed},
               {:end_per_group, [:end_returns_failure], true,
                {:failed, "returned {:fail, :my_reason}"}},
               {:in_twice, [:twice], false, :passed},
               {:end_per_suite, [], true,
                {:failed, "returned #{inspect({:fail, {:saw, calls, [path: []]}})}"}}
             ]
    end

    test "runs the cases of a suite that starts and stops an app the page doesn't have", %{
      tmp_dir: tmp_dir
    } do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/apps_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, [])

      assert statuses == [passes: :passed]
    end

    test "runs the cases of a suite that uses the BEAM's debug switch", %{tmp_dir: tmp_dir} do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/internal_state_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, [])

      assert statuses == [
               gets_other_state: :passed,
               gets_reductions: :passed,
               gets_regex_yield_coverage: :passed,
               gets_switch: :passed,
               sets_state: :passed
             ]
    end

    test "skips all cases when init_per_suite skips", %{tmp_dir: tmp_dir} do
      # A call to end_per_suite would fail.
      page = %{open: "{init: #{@skip_js}}", close: "{end: #{@ok_result_js}}"}

      assert {[
                {:in_inner, [:outer, :inner], false, {:skipped, :my_reason}},
                {:in_outer, [:outer], false, {:skipped, :my_reason}},
                {:top, [], false, {:skipped, :my_reason}}
              ], _output} = run_pages(tmp_dir, page, page)
    end

    test "gives only the failed callback when init_per_suite fails", %{tmp_dir: tmp_dir} do
      page = %{open: "{init: #{@ok_result_js}}", close: "{end: #{@ok_result_js}}"}

      assert {[{:init_per_suite, [], true, {:failed, "returned :ok"}}], _output} =
               run_pages(tmp_dir, page, page)
    end

    test "gives only the failed callback when init_per_suite hangs in both browsers",
         %{tmp_dir: tmp_dir} do
      page = %{open: @hang_js, close: "{end: #{@ok_result_js}}"}

      assert {[{:init_per_suite, [], true, {:failed, {:timeout, 1_000}}}], _output} =
               run_pages(tmp_dir, page, page)
    end

    test "reports a case that hangs only in its first browser", %{tmp_dir: tmp_dir} do
      {results, output} =
        run_pages(tmp_dir, %{case: "name === 'in_outer' ? #{@hang_js} : #{@ok_js}"}, %{})

      assert results == [
               {:in_inner, [:outer, :inner], false, :passed},
               {:in_outer, [:outer], false, :passed},
               {:top, [], false, :passed}
             ]

      assert_recovery(tmp_dir, output, ":my_suite :in_outer")
    end

    test "reports an init callback that hangs only in its first browser", %{tmp_dir: tmp_dir} do
      {results, output} = run_pages(tmp_dir, %{open: "group === 'inner' ? #{@hang_js} : {}"}, %{})

      assert results == [
               {:in_inner, [:outer, :inner], false, :passed},
               {:in_outer, [:outer], false, :passed},
               {:top, [], false, :passed}
             ]

      assert_recovery(tmp_dir, output, ":my_suite :init_per_group in :outer > :inner")
    end

    test "fails an init callback that hangs in both browsers, and leaves out only its cases",
         %{tmp_dir: tmp_dir} do
      page = %{open: "group === 'inner' ? #{@hang_js} : {}"}

      assert {[
                {:init_per_group, [:outer, :inner], true, {:failed, {:timeout, 1_000}}},
                {:in_outer, [:outer], false, :passed},
                {:top, [], false, :passed}
              ], _output} = run_pages(tmp_dir, page, page)

      refute tmp_dir
             |> Path.join("hangs.txt")
             |> File.exists?()
    end

    test "keeps the error of an init callback that hangs when the group around it skips in the second browser",
         %{tmp_dir: tmp_dir} do
      first_page = %{open: "group === 'inner' ? #{@hang_js} : {}"}
      second_page = %{open: "group === 'outer' ? {init: #{@skip_js}} : {}"}

      assert {[
                {:init_per_group, [:outer, :inner], true, {:failed, {:timeout, 1_000}}},
                {:in_inner, [:outer, :inner], false, {:skipped, :my_reason}},
                {:in_outer, [:outer], false, {:skipped, :my_reason}},
                {:top, [], false, :passed}
              ], _output} = run_pages(tmp_dir, first_page, second_page)
    end

    test "keeps the error of a case that hangs when its group doesn't open in the second browser",
         %{tmp_dir: tmp_dir} do
      first_page = %{case: "name === 'in_inner' ? #{@hang_js} : #{@ok_js}"}

      assert {[
                {:in_inner, [:outer, :inner], false, {:failed, {:timeout, 1_000}}},
                {:in_outer, [:outer], false, {:skipped, :my_reason}},
                {:top, [], false, :passed}
              ], _output} =
               run_pages(tmp_dir, first_page, %{
                 open: "group === 'outer' ? {init: #{@skip_js}} : {}"
               })
    end

    test "keeps the timeout of a case that gives another error in the second browser",
         %{tmp_dir: tmp_dir} do
      first_page = %{case: "name === 'in_outer' ? #{@hang_js} : #{@ok_js}"}
      second_page = %{case: "name === 'in_outer' ? #{@error_js} : #{@ok_js}"}

      assert {[
                {:in_inner, [:outer, :inner], false, :passed},
                {:in_outer, [:outer], false, {:failed, {:timeout, 1_000}}},
                {:top, [], false, :passed}
              ], _output} = run_pages(tmp_dir, first_page, second_page)
    end

    test "keeps the timeout of an init callback that gives another error in the second browser",
         %{tmp_dir: tmp_dir} do
      first_page = %{open: "group === 'inner' ? #{@hang_js} : {}"}
      second_page = %{open: "group === 'inner' ? #{@error_js} : {}"}

      assert {[
                {:init_per_group, [:outer, :inner], true, {:failed, {:timeout, 1_000}}},
                {:in_outer, [:outer], false, :passed},
                {:top, [], false, :passed}
              ], _output} = run_pages(tmp_dir, first_page, second_page)
    end

    test "gives the timeout of a case that gives another error in the first browser",
         %{tmp_dir: tmp_dir} do
      first_page = %{case: "name === 'in_outer' ? #{@error_js} : #{@ok_js}"}
      second_page = %{case: "name === 'in_outer' ? #{@hang_js} : #{@ok_js}"}

      assert {[
                {:in_inner, [:outer, :inner], false, :passed},
                {:in_outer, [:outer], false, {:failed, {:timeout, 1_000}}},
                {:top, [], false, :passed}
              ], _output} = run_pages(tmp_dir, first_page, second_page)
    end

    test "fails an init callback that fails when its group is opened again", %{tmp_dir: tmp_dir} do
      first_page = %{case: "name === 'in_inner' ? #{@hang_js} : #{@ok_js}"}

      assert {[
                {:init_per_group, [:outer], true, {:failed, "returned :ok"}},
                {:in_inner, [:outer, :inner], false, {:failed, {:timeout, 1_000}}},
                {:top, [], false, :passed}
              ], _output} =
               run_pages(tmp_dir, first_page, %{
                 open: "group === 'outer' ? {init: #{@ok_result_js}} : {}"
               })
    end

    test "fails an end callback that hangs without trying it again", %{tmp_dir: tmp_dir} do
      # The second page's end callback would pass.
      assert {[
                {:in_inner, [:outer, :inner], false, :passed},
                {:end_per_group, [:outer, :inner], true, {:failed, {:timeout, 1_000}}},
                {:in_outer, [:outer], false, :passed},
                {:top, [], false, :passed}
              ], _output} = run_pages(tmp_dir, %{close: @hang_js}, %{})
    end

    test "gives the end callbacks that were never called because of a new browser",
         %{tmp_dir: tmp_dir} do
      page = %{case: "name === 'top' ? #{@hang_js} : #{@ok_js}"}
      callbacks = [end_per_group: 2, end_per_suite: 1]

      # The groups are closed before the case that hangs.
      assert {[
                {:in_inner, [:outer, :inner], false, :passed},
                {:in_outer, [:outer], false, :passed},
                {:top, [], false, {:failed, {:timeout, 1_000}}},
                {:end_per_suite, [], true, :not_called}
              ], _output} = run_pages(tmp_dir, page, page, callbacks)
    end

    test "gives an end callback that was never called only for a scope that isn't closed later",
         %{tmp_dir: tmp_dir} do
      page = %{case: "name === 'in_inner' ? #{@hang_js} : #{@ok_js}"}

      # The next case opens the outer group and the suite again, and they're closed after it.
      assert {[
                {:in_inner, [:outer, :inner], false, {:failed, {:timeout, 1_000}}},
                {:in_outer, [:outer], false, :passed},
                {:top, [], false, :passed},
                {:end_per_group, [:outer, :inner], true, :not_called}
              ], _output} =
               run_pages(tmp_dir, page, page, end_per_group: 2, end_per_suite: 1)
    end

    test "gives only the end callbacks the suite has as never called", %{tmp_dir: tmp_dir} do
      page = %{case: @hang_js}

      assert {[
                {:in_inner, [:outer, :inner], false, {:failed, {:timeout, 1_000}}},
                {:in_outer, [:outer], false, {:failed, {:timeout, 1_000}}},
                {:top, [], false, {:failed, {:timeout, 1_000}}},
                {:end_per_suite, [], true, :not_called}
              ], _output} = run_pages(tmp_dir, page, page, end_per_suite: 1)
    end

    test "gives an end callback that hangs only as failed", %{tmp_dir: tmp_dir} do
      page = %{close: @hang_js}

      assert {[
                {:in_inner, [:outer, :inner], false, :passed},
                {:end_per_group, [:outer, :inner], true, {:failed, {:timeout, 1_000}}},
                {:in_outer, [:outer], false, :passed},
                {:end_per_group, [:outer], true, {:failed, {:timeout, 1_000}}},
                {:top, [], false, :passed},
                {:end_per_suite, [], true, {:failed, {:timeout, 1_000}}}
              ], _output} =
               run_pages(tmp_dir, page, page, end_per_group: 2, end_per_suite: 1)
    end

    test "leaves no browser when it's cut off while the browser hangs", %{tmp_dir: tmp_dir} do
      # Exit callbacks run in reverse order, so this one runs after the runner's.
      on_exit(fn -> wait_until(fn -> browsers() == [] end) end)

      tmp_dir
      |> Path.join("page.html")
      |> write_page(%{})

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

    test "runs the setup callbacks of an ExUnit file and passes the context to its tests",
         %{tmp_dir: tmp_dir} do
      results =
        @fixtures_dir
        |> Path.join("stdlib/context_cases.exs")
        |> StdlibSuite.compile_elixir!(Path.join(tmp_dir, "beams"))
        |> run_built_suite(tmp_dir, [])
        |> Enum.map(&{&1.module, &1.name, &1.callback?, &1.status})

      assert results == [
               {ContextCases, :"test gets the tags of its module and its own", false, :passed},
               {ContextCases, :"test gets what the runner and the callbacks add", false, :passed},
               {ContextCases, :"test has a process of its own", false, :passed},
               {ContextCases, :"test gets a folder for its files: here", false, :passed},
               {ContextCases, :"test draws the server's numbers", false, :passed},
               {ContextCases, :"test block gets the tags of its describe block", false, :passed},
               {ContextCases, :"test block runs the callbacks of its module first", false,
                :passed},
               {ContextCases, :"test block has a process of its own", false, :passed},
               {ContextCases, :"test after the block", false, :passed},
               {ContextCases, :"test has a setup that raises", false,
                {:failed, "setup failed: ** (ArgumentError) my message"}},
               {ContextCases, :"test has a setup that throws a skip", false,
                {:failed, "setup failed: ** (throw) {:skip, :my_reason}"}},
               {SecondContextCases, :"test gets the context of its own module", false, :passed},
               {RaisingContextCases, :setup_all, true, {:failed, "** (ArgumentError) my message"}}
             ]
    end

    test "starts each scope of an ExUnit file with the env of Elixir's tests, and each test with its scope's",
         %{tmp_dir: tmp_dir} do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/env_cases.exs")
        |> StdlibSuite.compile_elixir!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, [])

      assert statuses == [
               "test gets the env in setup_all": :passed,
               "test gets the env setup_all left, and changes it": :passed,
               "test gets the env back after a test that changed it": :passed,
               "test doesn't get the env of the module before it": :passed
             ]
    end

    test "runs the on_exit callbacks of an ExUnit file and ExUnit's servers", %{tmp_dir: tmp_dir} do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/exit_cases.exs")
        |> StdlibSuite.compile_elixir!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, [])

      assert statuses == [
               "test registers callbacks": :passed,
               "test ran them once the test had ended, latest first": :passed,
               "test fails with a callback":
                 {:failed, "** (ExUnit.AssertionError) \n\nmy message\n"},
               "test ran the callback of the failed test": :passed,
               "test has a setup that fails":
                 {:failed, "setup failed: ** (ArgumentError) my message"},
               "test ran the callback of the failed setup": :passed,
               "test has a callback that raises":
                 {:failed, "on_exit failed: ** (ArgumentError) my message"},
               "test ran the other callbacks after the one that raised": :passed,
               "test has a callback whose process is killed":
                 {:failed, "on_exit failed: ** (exit) killed"},
               "test fails and has a callback that raises":
                 {:failed, "** (ArgumentError) test message"},
               "test exits with a callback": {:failed, "** (exit) killed"},
               "test ran the callback of the test that exited": :passed,
               "test starts a supervised process": :passed,
               "test stopped it before the callbacks ran": :passed,
               "test captures what is printed to stderr": :passed
             ]
    end

    test "runs a parameterized ExUnit module once per parameter set", %{tmp_dir: tmp_dir} do
      results =
        @fixtures_dir
        |> Path.join("stdlib/parameterized_cases.exs")
        |> StdlibSuite.compile_elixir!(Path.join(tmp_dir, "beams"))
        |> run_built_suite(tmp_dir, [])

      {case_results, raising_results} =
        Enum.split_with(results, &(&1.module == ParameterizedCases))

      first_set = [:"%{async: :parameter, level: :parameter, set: :first}"]
      second_set = [:"%{async: :parameter, level: :parameter, set: :second}"]

      assert [
               {^first_set, "test gets the parameters in each callback", :passed},
               {^first_set,
                "test has the parameters win over the module's tags in setup_all only", :passed},
               {^first_set, "test has what the runner adds win over the parameters", :passed},
               {^first_set, "test has its own tags win over the parameters", :passed},
               {^first_set, "test runs setup_all once per set", :passed},
               {^first_set, "test fails with the second set", :passed},
               {^second_set, "test gets the parameters in each callback", :passed},
               {^second_set,
                "test has the parameters win over the module's tags in setup_all only", :passed},
               {^second_set, "test has what the runner adds win over the parameters", :passed},
               {^second_set, "test has its own tags win over the parameters", :passed},
               {^second_set, "test runs setup_all once per set", :passed},
               {^second_set, "test fails with the second set",
                {:failed, "** (ExUnit.AssertionError) \n\nAssertion with == failed" <> _rest}}
             ] = Enum.map(case_results, &{&1.groups, to_string(&1.name), &1.status})

      assert Enum.map(raising_results, &{&1.module, &1.groups, &1.name, &1.callback?, &1.status}) ==
               [
                 {RaisingParameterizedCases, [:"%{set: :first}"], :setup_all, true,
                  {:failed, "** (ArgumentError) my message"}},
                 {RaisingParameterizedCases, [:"%{set: :second}"],
                  :"test runs with the second set", false, :passed}
               ]
    end

    test "runs an ExUnit file that implements protocols", %{tmp_dir: tmp_dir} do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/protocol_cases.exs")
        |> StdlibSuite.compile_elixir!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, [])

      assert statuses == [
               "test uses the file's implementation": :passed,
               "test uses a built-in implementation": :passed,
               "test finds no implementation for a struct without one": :passed,
               "test dispatches the file's own protocol": :passed,
               "test raises without the list of implementations": :passed,
               "test answers as an unconsolidated protocol": :passed
             ]
    end

    test "runs an ExUnit file that consolidates a protocol itself", %{tmp_dir: tmp_dir} do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/consolidated_protocol_cases.exs")
        |> StdlibSuite.compile_elixir!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, [])

      assert statuses == [
               "test answers as a consolidated protocol": :passed,
               "test dispatches only to the implementations it was consolidated with": :passed,
               "test answers as an unconsolidated protocol for the other one": :passed
             ]
    end

    test "opens the scope of an ExUnit module again after a test that hangs",
         %{tmp_dir: tmp_dir} do
      # A test passes only while the scope of its module is open.
      page = %{
        open: "(globalThis.openModule = module, {})",
        case:
          "name === 'a' && module === 'Elixir.MyModule1' ? #{@hang_js} : " <>
            "globalThis.openModule === module ? #{@ok_js} : #{@error_js}",
        close: "(globalThis.openModule = null, {})"
      }

      assert run_ex_unit_pages(tmp_dir, page) == [
               {MyModule1, :a, false, {:failed, {:timeout, 1_000}}},
               {MyModule1, :b, false, :passed},
               {MyModule2, :a, false, :passed},
               {MyModule2, :b, false, :passed}
             ]
    end

    test "gives only the failed setup_all of an ExUnit module, and runs the other modules",
         %{tmp_dir: tmp_dir} do
      # ExUnit has no skip values, so throwing one is a failure too.
      for {result_js, message} <- [
            {@ok_result_js, "returned :ok"},
            {@throw_skip_js, "** (throw) {:skip, :my_reason}"},
            {@skip_js, "returned {:skip, :my_reason}"}
          ] do
        page = %{open: "module === 'Elixir.MyModule1' ? {init: #{result_js}} : {}"}

        assert run_ex_unit_pages(tmp_dir, page) == [
                 {MyModule1, :setup_all, true, {:failed, message}},
                 {MyModule2, :a, false, :passed},
                 {MyModule2, :b, false, :passed}
               ]
      end
    end

    test "skips the tests that ExUnit's tags and the test helper leave out", %{tmp_dir: tmp_dir} do
      results =
        @fixtures_dir
        |> Path.join("stdlib/skipped_cases.exs")
        |> StdlibSuite.compile_elixir!(Path.join(tmp_dir, "beams"))
        |> run_built_suite(tmp_dir, [])

      # The module's setup_all, which raises, would have a result.
      assert Enum.map(results, &{&1.module, &1.name, &1.status}) == [
               {SkippedCases, :"test not tagged", :passed},
               {SkippedCases, :"test skipped", {:skipped, "due to skip tag"}},
               {SkippedCases, :"test skipped with a reason", {:skipped, "my reason"}},
               {SkippedCases, :"test left out", {:skipped, "due to left_out filter"}},
               {SkippedCases, :"test brought back", :passed},
               {SkippedCases, :"test brought back, but skipped", {:skipped, "due to skip tag"}},
               {SkippedModule, :"test in a skipped module", {:skipped, "due to skip tag"}}
             ]
    end

    test "gives a skipped case no result when it's among the ones not to run", %{
      tmp_dir: tmp_dir
    } do
      tmp_dir
      |> Path.join("page.html")
      |> write_page([])

      suite = %{
        ex_unit_suite(tmp_dir)
        | skipped: %{{MyModule1, :a} => "my reason", {MyModule2, :a} => "my reason"}
      }

      results = run(suite, "page.html", tmp_dir, not_run: [{MyModule1, :a}])

      assert Enum.map(results, &{&1.module, &1.name, &1.status}) == [
               {MyModule1, :b, :passed},
               {MyModule2, :a, {:skipped, "my reason"}},
               {MyModule2, :b, :passed}
             ]
    end

    test "leaves out a case by its name in every module, or in the module it's given with",
         %{tmp_dir: tmp_dir} do
      tmp_dir
      |> Path.join("page.html")
      |> write_page(%{})

      results =
        tmp_dir
        |> ex_unit_suite()
        |> run("page.html", tmp_dir, not_run: [{MyModule1, :a}, :b])

      assert Enum.map(results, &{&1.module, &1.name, &1.status}) == [{MyModule2, :a, :passed}]
    end

    test "runs an OTP suite in processes, cleared before each case", %{tmp_dir: tmp_dir} do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/pausable_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, [])

      assert statuses == [
               recurses_deep: :passed,
               shares_dictionary: :passed,
               takes_own_message: :passed,
               leaves_process: :passed,
               finds_no_process: :passed,
               leaves_message: :passed,
               finds_no_message: :passed,
               leaves_name: :passed,
               finds_no_name: :passed,
               calls_replaced_functions: :passed,
               scales_no_timetraps: :passed
             ]
    end

    test "runs each case of an OTP suite in a process shared with its callbacks", %{
      tmp_dir: tmp_dir
    } do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/own_process_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, case_timeout: 1_000, log_dir: tmp_dir)

      assert statuses == [
               shares_process: :passed,
               shares_process_without_wait: :passed,
               waits_for_message: :passed,
               waits_with_timeout: :passed,
               raises: {:failed, "** (ArgumentError) argument error"},
               throws: {:failed, "** (throw) :my_reason"},
               exits: {:failed, "** (exit) :my_reason"},
               gets_exit_signal: {:failed, "** (exit) :my_reason"},
               hibernates: {:failed, "** (exit) normal"},
               ran_end_callbacks: :passed,
               waits_forever: {:failed, {:timeout, 1_000}},
               passes_after_wait: :passed,
               not_exported: {:failed, ":own_process_SUITE.not_exported/1 isn't on the client"},
               leaves_process_and_message: :passed,
               finds_no_process_or_message: :passed,
               gets_process_status: :passed,
               sets_backtrace_depth: :passed,
               finds_default_backtrace_depth: :passed,
               gets_no_blocks_size: :passed,
               doesnt_force_ets_traps: :passed,
               gets_time_zone: :passed,
               sleeps: :passed
             ]
    end

    test "runs property tests with PropEr, with the same numbers in each run", %{tmp_dir: tmp_dir} do
      suite =
        @fixtures_dir
        |> Path.join("stdlib/property_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"), [:proper])

      [first_run, second_run] =
        for _run <- 1..2, do: run_suite(suite, tmp_dir, [])

      assert [
               gets_tool: :passed,
               passes: :passed,
               fails: {:failed, "returned {:fail, false}\n\nThe case printed:\n\n" <> printed},
               draws_atoms: :passed,
               draws_numbers: {:failed, "returned {:fail, " <> numbers},
               draws_other_numbers: {:failed, "returned {:fail, " <> other_numbers},
               decodes_other_terms: :passed
             ] = first_run

      assert second_run == first_run
      assert printed =~ "Shrinking"

      # Each of the two checks in each of the two cases has other numbers. The text of a case ends with
      # the brace of its {:fail, _} tuple.
      drawn =
        Enum.flat_map([numbers, other_numbers], fn text ->
          {checks, _bindings} =
            text
            |> String.replace_suffix("}", "")
            |> Code.eval_string()

          Tuple.to_list(checks)
        end)

      assert [5, 5, 5, 5] = Enum.map(drawn, &length/1)
      assert Enum.uniq(drawn) == drawn
    end

    test "adds what a case printed to its failure", %{tmp_dir: tmp_dir} do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/output_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, [])

      assert [
               passes: :passed,
               fails:
                 {:failed,
                  "** (ErlangError) Erlang error: :my_error\n\nThe case printed:\n\nno line end, żółć 😀"},
               fails_after_passes:
                 {:failed, "** (exit) :my_reason\n\nThe case printed:\n\nsecond"},
               fails_without_output: {:failed, "** (ErlangError) Erlang error: :my_error"},
               returns_failure:
                 {:failed, "returned {:fail, :my_reason}\n\nThe case printed:\n\ninit\ncase\nend"},
               skips: {:skipped, :my_reason},
               fails_in_init:
                 {:failed,
                  "init_per_testcase failed: ** (ErlangError) Erlang error: :my_error\n\nThe case printed:\n\ninit"},
               fails_in_end:
                 {:failed,
                  "end_per_testcase returned {:fail, :my_reason}\n\nThe case printed:\n\ncase\nend"},
               prints_from_other_process:
                 {:failed,
                  "** (ErlangError) Erlang error: :my_error\n\nThe case printed:\n\nother"},
               prints_long_text: {:failed, long_message},
               prints_lines:
                 {:failed,
                  "** (ErlangError) Erlang error: :my_error\n\nThe case printed:\n\na\nbc\n\nde\nf"},
               prints_line_break: {:failed, "** (ErlangError) Erlang error: :my_error"},
               waits_in_line:
                 {:failed, "** (ErlangError) Erlang error: :my_error\n\nThe case printed:\n\nab"}
             ] = statuses

      # Half of the emoji the cut falls in is left, which shows as the replacement character.
      assert long_message ==
               "** (ErlangError) Erlang error: :my_error\n\nThe case printed:\n\n" <>
                 "[the first 10001 characters are cut]\n\uFFFD" <>
                 String.duplicate("😀", 4_999) <> "a"
    end

    test "prints what a case prints to the console too", %{tmp_dir: tmp_dir} do
      suite =
        @fixtures_dir
        |> Path.join("stdlib/output_SUITE.erl")
        |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"))

      on_exit(fn -> StdlibSuite.unload(suite) end)

      page = StdlibPage.build!(suite, tmp_dir)

      # Gives the calls of the console in place of the text the page recorded.
      tmp_dir
      |> Path.join(page)
      |> File.write!(
        """
        <script>
        let calls = [];

        // Leaves out the scheduler's reports of these cases' crashes, which have no format string.
        const record = (name) => (...args) => args[0] === "%s" && calls.push([name, args[1]]);

        console.log = record("log");
        console.error = record("error");

        const original = globalThis.runCase;

        globalThis.runCase = async (module, name) => {
          calls = [];
          const answer = JSON.parse(await original(module, name));
          return JSON.stringify({...answer, output: JSON.stringify(calls)});
        };
        </script>
        """,
        [:append]
      )

      cases = Enum.filter(suite.cases, &(&1.name in [:prints_lines, :waits_in_line]))

      calls =
        for %{status: {:failed, message}} <- run(%{suite | cases: cases}, page, tmp_dir) do
          [_error, json] = String.split(message, "The case printed:\n\n")
          Jason.decode!(json)
        end

      assert calls == [
               [
                 ["log", "a"],
                 ["log", "bc\n"],
                 ["log", "d"],
                 ["error", "e"],
                 ["log", "f"]
               ],
               [["log", "a"], ["log", "b"]]
             ]
    end

    test "keeps the atom table's functions on a page without ct_proper_ext", %{tmp_dir: tmp_dir} do
      # With PropEr on the page and without it.
      for called <- [[], [:proper]] do
        statuses =
          @fixtures_dir
          |> Path.join("stdlib/atom_table_SUITE.erl")
          |> StdlibSuite.compile_otp!(Path.join(tmp_dir, "beams"), called)
          |> run_suite(tmp_dir, [])

        assert statuses == [counts_atoms: :passed, doesnt_decode_index: :passed]
      end
    end

    test "runs an ExUnit file whose tests and callbacks wait for messages", %{tmp_dir: tmp_dir} do
      statuses =
        @fixtures_dir
        |> Path.join("stdlib/waiting_cases.exs")
        |> StdlibSuite.compile_elixir!(Path.join(tmp_dir, "beams"))
        |> run_suite(tmp_dir, [])

      assert statuses == [
               "test waits for a message": :passed,
               "test shares the process of its setup": :passed,
               "test gets an exit signal": {:failed, "** (exit) :my_reason"},
               "test gets an exit signal in its setup":
                 {:failed, "setup failed: ** (exit) :my_setup_reason"}
             ]
    end
  end

  @doc false
  @spec handle_request([atom], map, map, {Path.t(), map}) :: :ok
  def handle_request(_event, _measurements, _metadata, {page_path, answers}),
    do: write_page(page_path, answers)

  # Checks that the callback or case is reported as one that answered only in a second browser.
  defp assert_recovery(tmp_dir, output, label) do
    message = "#{label} answered only in a second browser: no answer within 1000 ms\n"

    assert output =~ message

    assert tmp_dir
           |> Path.join("hangs.txt")
           |> File.read!() == message
  end

  # The browsers this BEAM started, by the switch BrowserSession.start_wallaby/1 gives them.
  defp browsers do
    {output, 0} = System.cmd("ps", ["-A", "-ww", "-o", "command="])

    output
    |> String.split("\n")
    |> Enum.filter(&(&1 =~ ~r/--hologram-test-run=#{System.pid()}( |$)/))
  end

  # An ExUnit suite with two modules that have the same two tests.
  defp ex_unit_suite(beam_dir) do
    modules = [MyModule1, MyModule2]

    %StdlibSuite{
      beam_dir: beam_dir,
      cases:
        for(module <- modules, name <- [:a, :b], do: %{module: module, name: name, groups: []}),
      kind: :elixir,
      modules: modules,
      callbacks: []
    }
  end

  defp run_built_suite(suite, tmp_dir, opts) do
    on_exit(fn -> StdlibSuite.unload(suite) end)

    static_dir = Path.join(tmp_dir, "static")
    page = StdlibPage.build!(suite, static_dir)

    run(suite, page, static_dir, opts)
  end

  # Runs an ExUnit suite with a hand-written page. Returns the results, each as
  # {module, name, callback?, status}.
  defp run_ex_unit_pages(tmp_dir, answers) do
    tmp_dir
    |> Path.join("page.html")
    |> write_page(answers)

    results =
      tmp_dir
      |> ex_unit_suite()
      |> run("page.html", tmp_dir, case_timeout: 1_000, log_dir: tmp_dir)

    Enum.map(results, &{&1.module, &1.name, &1.callback?, &1.status})
  end

  # Runs a suite with a case in a nested group, one in the group around it and one in none, with a
  # hand-written page for the first browser and one for all the later ones. The callbacks only tell
  # which end callbacks can be reported as never called. Returns the results, each as
  # {name, groups, callback?, status}, and the output.
  defp run_pages(tmp_dir, first_answers, later_answers, callbacks \\ []) do
    page_path = Path.join(tmp_dir, "page.html")
    write_page(page_path, first_answers)

    :telemetry.attach(
      page_path,
      [:bandit, :request, :stop],
      &__MODULE__.handle_request/4,
      {page_path, later_answers}
    )

    on_exit(fn -> :telemetry.detach(page_path) end)

    outer = %{id: 1, name: :outer}

    suite = %StdlibSuite{
      beam_dir: tmp_dir,
      cases: [
        %{module: :my_suite, name: :in_inner, groups: [outer, %{id: 2, name: :inner}]},
        %{module: :my_suite, name: :in_outer, groups: [outer]},
        %{module: :my_suite, name: :top, groups: []}
      ],
      kind: :otp,
      modules: [:my_suite],
      callbacks: callbacks
    }

    {results, output} =
      with_io(fn -> run(suite, "page.html", tmp_dir, case_timeout: 1_000, log_dir: tmp_dir) end)

    {Enum.map(results, &{&1.name, &1.groups, &1.callback?, &1.status}), output}
  end

  defp run_suite(suite, tmp_dir, opts) do
    for result <- run_built_suite(suite, tmp_dir, opts), do: {result.name, result.status}
  end

  # The answers are JS expressions, by the function that gives them: :open, :case and :close.
  defp write_page(path, answers) do
    File.write!(path, """
    <script>
    const answer = async (value) => JSON.stringify(await value);

    globalThis.openScope = (module, group) => answer(#{answers[:open] || "{}"});
    globalThis.runCase = (module, name) => answer(#{answers[:case] || @ok_js});
    globalThis.closeScope = (_module, group) => answer(#{answers[:close] || "{}"});
    </script>
    """)
  end
end
