defmodule Hologram.Test.StdlibRunner do
  @moduledoc false

  # Runs the cases of a compiled suite (see Hologram.Test.StdlibSuite) in headless Chrome, on the
  # page Hologram.Test.StdlibPage built for it.
  #
  # The page is loaded once and each case is a WebDriver call of its own, so a case that hangs is
  # told apart from the others. An endless loop blocks the whole browser, even for ending its
  # session, so the browser is killed and the next case gets a new one.
  #
  # An OTP suite and each of its groups are scopes, which are opened and closed, by calling their
  # init and end callbacks, as the cases need them. Each module of an ExUnit suite is a scope too,
  # whose only callback is setup_all. A parameterized one is a scope per parameter set. A new browser
  # has no open scopes, so the ones the next case sits in are opened there again.

  # Wallaby isn't a runtime dep of the library, see mix.exs.
  @compile {:no_warn_undefined, [Wallaby, Wallaby.Browser, Wallaby.HTTPClient]}

  @behaviour Plug

  alias Hologram.Test.BrowserSession
  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.StdlibSuite
  alias Wallaby.HTTPClient

  # The args of test/features/config/test.exs, without the ones about HTTPS and the page's look.
  @chrome_args [
    "--disable-background-timer-throttling",
    "--disable-dev-shm-usage",
    "--disable-gpu",
    "--headless",
    "--no-sandbox"
  ]

  # ExUnit's timeout tag has no effect here, whether a test, a describe or a module sets it. A suite
  # with slow tests has to raise the :case_timeout option instead, which applies to all its cases.
  @default_case_timeout 10_000

  # How much longer than the script timeout the runner waits, for ChromeDriver to report it.
  @answer_margin 2_000

  # How long Wallaby waits for an answer before it sends the request again, unless a case may run
  # longer.
  @min_recv_timeout 60_000

  # The name of the test's exit callback that kills the current browser. A test has one per name.
  @kill_callback {__MODULE__, :kill_browser}

  # The browser's time zone, so that the results don't depend on the machine's. It isn't UTC, since
  # y2k_SUITE fails there on the server too.
  @timezone "Europe/Warsaw"

  # A case, by its name, which covers the cases of that name in all the modules of the suite, or by
  # its module and name.
  @type case_entry :: atom | {module, atom}

  # Why a case or a callback failed: a message, or that it gave no answer within that many ms. The
  # message of a Common Test case ends with what the case printed, if anything. A case that gave no answer
  # has none of it.
  @type failure :: String.t() | {:timeout, integer}

  # The groups are the names of the ones the case sits in, outermost first. For an ExUnit test that's
  # its parameter set, if it has one (see Hologram.Test.StdlibSuite). A callback of the suite, of
  # a group or of an ExUnit module has a result only when it failed, or was never called because of a
  # new browser, with the callback's name, and the group itself comes last in its groups.
  @type result :: %{
          module: module,
          name: atom,
          groups: [atom],
          callback?: boolean,
          status: :passed | :not_called | {:failed, failure} | {:skipped, term},
          time_ms: non_neg_integer
        }

  @doc """
  Runs the suite's cases in order on the given page of the static dir, and returns their results.
  Has to be called from a test process.

  A case that gives no answer in time is run once more in a new browser before it counts as failed,
  since Chrome itself hangs now and then on CI. When the second run gives an answer, the first one's
  error is printed and added to `hangs.txt`, since the client runtime may be what hung. When neither
  run gives one, the failure is a timeout if the first run timed out, and the second run's error
  otherwise. The same goes for the init callback of the suite or of a group, and for the setup_all
  callbacks of an ExUnit module, which count as one with the name `:setup_all`.

  When the init callback of the suite or of a group skips, all the cases in it are skipped. When it
  fails, they get no result, and neither do the tests of an ExUnit module whose setup_all fails. When
  the module is parameterized, that leaves out only the tests of the parameter set it failed for.

  The suite's skipped cases are skipped without a call to the browser, so the setup_all callbacks of
  an ExUnit module with no other tests aren't called.

  A new browser doesn't call the end callbacks of the suite and the groups that were open in the old
  one. The ones that aren't opened and closed again for a later case get a `:not_called` result for
  their end callback, after all the other results.

  ## Options

    * `:case_timeout` - how long a case, or a callback of the suite, of a group or of an ExUnit
      module, may run, in ms, defaults to #{@default_case_timeout}. One that gives no answer takes
      twice as long, since it's run once more, and has to fit in the test's own timeout
    * `:log_dir` - the dir of `hangs.txt`, defaults to the one of this run's ChromeDriver logs
    * `:not_run` - the cases to leave out, each as its name or as `{module, name}`, which get no
      result in any of their groups
  """
  @spec run(StdlibSuite.t(), String.t(), Path.t(), keyword) :: [result]
  def run(suite, page, static_dir, opts \\ []) do
    case_timeout = Keyword.get(opts, :case_timeout, @default_case_timeout)
    not_run = Keyword.get(opts, :not_run, [])
    cases = Enum.reject(suite.cases, &(&1.name in not_run or {&1.module, &1.name} in not_run))

    ensure_wallaby_started()
    set_recv_timeout(case_timeout)

    # Covers a run that raises or is cut off by ExUnit while its browser hangs, which would leave
    # Wallaby's session store stuck for the suites after it.
    test_pid = self()
    ExUnit.Callbacks.on_exit(fn -> BrowserSession.await_teardown(test_pid) end)

    log_dir =
      Keyword.get_lazy(opts, :log_dir, fn ->
        Application.fetch_env!(:hologram, :__browser_session_log_dir__)
      end)

    {:ok, server} =
      Bandit.start_link(
        ip: {127, 0, 0, 1},
        plug: {__MODULE__, static_dir},
        port: 0,
        startup_log: false
      )

    try do
      {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

      # Chrome takes a page on localhost as a secure context, which some JS APIs need.
      browser = start_browser("http://localhost:#{port}/#{page}", case_timeout)

      # The open scopes are innermost first, the results latest first. The blocked scopes are the
      # ones that didn't open, by id, each with {:skipped, reason} or :failed. The lost scopes are the
      # ones that were open in a browser that got replaced, and haven't been closed since.
      state = %{
        blocked: %{},
        browser: browser,
        kind: suite.kind,
        log_dir: log_dir,
        lost: [],
        open: [],
        results: [],
        skipped: suite.skipped
      }

      final_state =
        cases
        |> Enum.reduce(state, &run_case/2)
        |> close_scopes([])

      end_browser(final_state.browser)

      Enum.reverse(final_state.results) ++ not_called_results(final_state.lost, suite.callbacks)
    after
      Supervisor.stop(server)
    end
  end

  @doc """
  Returns the text of the reason of a `:failed` status.
  """
  @spec failure_text(failure) :: String.t()
  def failure_text({:timeout, timeout_ms}), do: "no answer within #{timeout_ms} ms"
  def failure_text(message), do: message

  @doc """
  Returns the names of the groups the case sits in, outermost first, as in its result.
  """
  @spec group_names(StdlibSuite.suite_case()) :: [atom]
  def group_names(suite_case), do: Enum.map(suite_case.groups, & &1.name)

  @doc """
  Returns the text that names a case or a callback in the given places, outermost first, like
  `:a in :outer > :inner`. A place is a group, or the module around the groups.
  """
  @spec label(atom, [atom]) :: String.t()
  def label(name, []), do: inspect(name)

  def label(name, places),
    do: "#{inspect(name)} in #{Enum.map_join(places, " > ", &inspect/1)}"

  @impl Plug
  def init(static_dir), do: Plug.Static.init(at: "/", from: static_dir)

  @impl Plug
  def call(conn, static_opts) do
    conn = Plug.Static.call(conn, static_opts)

    if conn.halted, do: conn, else: Plug.Conn.send_resp(conn, 404, "")
  end

  # Configured here rather than in config/test.exs, so that a plain mix test, which leaves these
  # suites out, runs the tests of BrowserSession without it. Each start_wallaby/1 call restarts
  # Wallaby, so it's called once per BEAM.
  defp ensure_wallaby_started do
    started_apps = Application.started_applications()

    if not List.keymember?(started_apps, :wallaby, 0) do
      Application.put_env(:wallaby, :chromedriver,
        capabilities: %{chromeOptions: %{args: @chrome_args}}
      )

      set_recv_timeout(@default_case_timeout)

      :ok = BrowserSession.start_wallaby()
    end
  end

  # Adds what the case printed to its failure message. The page also gives the text for some cases that
  # count as skipped, which don't show it.
  defp add_output({:failed, message} = status, output) when is_binary(output) do
    case String.trim(output, "\n") do
      "" -> status
      text -> {:failed, "#{message}\n\nThe case printed:\n\n#{text}"}
    end
  end

  defp add_output(status, _output), do: status

  defp add_result(state, result), do: %{state | results: [result | state.results]}

  defp callback_result(scope, name, status, time_ms) do
    %{
      module: scope.module,
      name: name,
      groups: scope.groups,
      callback?: true,
      status: status,
      time_ms: time_ms
    }
  end

  # Closes the open scopes that aren't on the path, innermost first.
  defp close_scopes(%{open: [scope | outer]} = state, path) do
    if scope in path do
      state
    else
      state
      |> close_scope(scope, outer)
      |> close_scopes(path)
    end
  end

  defp close_scopes(state, _path), do: state

  # An end callback that gives no answer isn't tried again, since that would need the cases too.
  defp close_scope(state, scope, outer) do
    name = end_name(scope)
    answer = timed_execute(state.browser, "closeScope", scope.module, scope.group)

    # The callback was called, whatever came of it.
    state = %{state | lost: List.delete(state.lost, scope), open: outer}

    case answer do
      {{:ok, json}, time_ms} ->
        case decode_answer(json) do
          %{"end" => result} ->
            add_result(state, callback_result(scope, name, {:failed, failure(result)}, time_ms))

          %{} ->
            state
        end

      {{:error, message}, time_ms} ->
        state
        |> restart_browser()
        |> add_result(callback_result(scope, name, {:failed, message}, time_ms))
    end
  end

  # Opens the scopes on the path that aren't open, outermost first. When one of them didn't open, now
  # or for an earlier case, returns why the cases in it can't run.
  defp open_scopes(state, path) do
    blocked = Enum.find_value(path, &state.blocked[&1.id])

    case {blocked, path -- state.open} do
      {nil, []} ->
        {:ok, state}

      {nil, [scope | _inner]} ->
        state
        |> open_scope(scope, Enum.take_while(path, &(&1 != scope)))
        |> open_scopes(path)

      {reason, _missing} ->
        {:blocked, reason, state}
    end
  end

  # Without an answer the scope is tried once more in a new browser, like a case, after the scopes
  # around it are opened there.
  defp open_scope(state, scope, outer_path, first_error \\ nil) do
    name = init_name(scope)

    case timed_execute(state.browser, "openScope", scope.module, scope.group) do
      {{:ok, json}, time_ms} ->
        if first_error, do: report_recovery(scope.module, name, scope.groups, first_error, state)

        case decode_answer(json) do
          %{"init" => result} -> block_scope(state, scope, result, time_ms)
          %{} -> %{state | open: [scope | state.open]}
        end

      {{:error, message}, time_ms} when is_nil(first_error) ->
        restarted_state = restart_browser(state)

        case open_scopes(restarted_state, outer_path) do
          {:ok, state} -> open_scope(state, scope, outer_path, message)
          {:blocked, _reason, state} -> fail_scope(state, scope, message, time_ms)
        end

      {{:error, message}, time_ms} ->
        state
        |> restart_browser()
        |> fail_scope(scope, unanswered_failure(first_error, message), time_ms)
    end
  end

  # Remembers why the scope didn't open, so that it isn't tried for each of its cases. ExUnit has no
  # skip values.
  defp block_scope(state, %{kind: :elixir} = scope, result, time_ms),
    do: fail_scope(state, scope, failure(result), time_ms)

  defp block_scope(state, scope, result, time_ms) do
    case skip_reason(result) do
      {:ok, reason} -> put_in(state.blocked[scope.id], {:skipped, reason})
      :error -> fail_scope(state, scope, failure(result), time_ms)
    end
  end

  defp fail_scope(state, scope, message, time_ms) do
    add_result(
      put_in(state.blocked[scope.id], :failed),
      callback_result(scope, init_name(scope), {:failed, message}, time_ms)
    )
  end

  # An ExUnit module has no end callback. Its scope goes by its only one when closing it fails.
  defp end_name(%{kind: :elixir}), do: :setup_all
  defp end_name(%{group: nil}), do: :end_per_suite
  defp end_name(_scope), do: :end_per_group

  defp init_name(%{kind: :elixir}), do: :setup_all
  defp init_name(%{group: nil}), do: :init_per_suite
  defp init_name(_scope), do: :init_per_group

  # The results of the end callbacks the suite has, for the scopes that were never closed.
  defp not_called_results(lost, callbacks) do
    for scope <- lost,
        name = end_name(scope),
        List.keymember?(callbacks, name, 0),
        do: callback_result(scope, name, :not_called, 0)
  end

  defp run_case(%{module: module, name: name} = suite_case, state) do
    case state.skipped do
      %{{^module, ^name} => reason} ->
        add_result(state, case_result(suite_case, {:skipped, reason}, 0))

      %{} ->
        run_case_in_scopes(suite_case, state)
    end
  end

  defp run_case_in_scopes(suite_case, state) do
    path = scope_path(suite_case, state.kind)

    outcome =
      state
      |> close_scopes(path)
      |> open_scopes(path)

    case outcome do
      {:ok, state} ->
        run_open_case(suite_case, path, state)

      {:blocked, {:skipped, _reason} = status, state} ->
        add_result(state, case_result(suite_case, status, 0))

      {:blocked, :failed, state} ->
        state
    end
  end

  # Runs a case whose scopes are open.
  defp run_open_case(suite_case, path, state, first_error \\ nil) do
    case timed_execute(state.browser, "runCase", suite_case.module, suite_case.name) do
      {{:ok, json}, time_ms} ->
        if first_error do
          report_recovery(suite_case.module, suite_case.name, [], first_error, state)
        end

        {output, steps} =
          json
          |> Jason.decode!()
          |> Map.pop("output")

        status =
          steps
          |> decode_steps()
          |> status(state.kind)
          |> add_output(output)

        add_result(state, case_result(suite_case, status, time_ms))

      {{:error, message}, time_ms} when is_nil(first_error) ->
        restarted_state = restart_browser(state)

        case open_scopes(restarted_state, path) do
          {:ok, state} ->
            run_open_case(suite_case, path, state, message)

          {:blocked, _reason, state} ->
            add_result(state, case_result(suite_case, {:failed, message}, time_ms))
        end

      {{:error, message}, time_ms} ->
        status = {:failed, unanswered_failure(first_error, message)}

        state
        |> restart_browser()
        |> add_result(case_result(suite_case, status, time_ms))
    end
  end

  # The scopes the case sits in, outermost first: the suite, with the id 0, and the groups. The names
  # in groups are the ones of the scope's path. An ExUnit case sits only in its module, which has a
  # scope per parameter set, whose group is the set's position.
  defp scope_path(%{module: module} = suite_case, :elixir) do
    position =
      case suite_case.groups do
        [] -> nil
        [parameter_set] -> parameter_set.id
      end

    [
      %{
        id: {module, position},
        kind: :elixir,
        module: module,
        group: position,
        groups: group_names(suite_case)
      }
    ]
  end

  defp scope_path(%{module: module} = suite_case, :otp) do
    names = group_names(suite_case)

    group_scopes =
      for {group, depth} <- Enum.with_index(suite_case.groups, 1) do
        %{
          id: group.id,
          kind: :otp,
          module: module,
          group: group.name,
          groups: Enum.take(names, depth)
        }
      end

    [%{id: 0, kind: :otp, module: module, group: nil, groups: []} | group_scopes]
  end

  # Returns the result of each step the answer of openScope or closeScope has (see stdlib_page.mjs).
  defp decode_answer(json) do
    json
    |> Jason.decode!()
    |> decode_steps()
  end

  # The steps are "init", "case" and "end".
  defp decode_steps(steps) do
    Map.new(steps, fn {step, result} -> {step, BytecodeRunner.decode_js_result(result)} end)
  end

  # Reports like BrowserSession does, whose function for it is private and part of the library. CI
  # uploads the ChromeDriver logs when there's a hangs.txt.
  defp report_recovery(module, name, groups, error, %{log_dir: log_dir}) do
    message =
      "#{inspect(module)} #{label(name, groups)} answered only in a second browser: " <>
        failure_text(error)

    prefix =
      if System.get_env("GITHUB_ACTIONS") == "true",
        do: "::warning title=Browser hang::",
        else: ""

    # A workflow command only counts at the start of a line, and ExUnit's dots leave one open.
    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    IO.puts("\n" <> prefix <> message)

    log_dir
    |> Path.join("hangs.txt")
    |> File.write!(message <> "\n", [:append])
  end

  # Only this session's browser is killed, even when the suite is done, since Chrome may hang at any
  # time. Ending its session then returns at once. SIGKILL, since a browser that hangs itself may not
  # act on a request to quit.
  defp end_browser(browser) do
    kill_browser(browser.os_pid)
    Wallaby.end_session(browser.session)

    # The browser is gone, and its process id may be given to another process.
    ExUnit.Callbacks.on_exit(@kill_callback, fn -> :ok end)
  end

  # Calls the page's function and returns its answer with the time it took in ms.
  defp timed_execute(browser, function, module, name) do
    started_at = System.monotonic_time(:millisecond)
    answer = execute(browser, function, module, name)

    {answer, System.monotonic_time(:millisecond) - started_at}
  end

  # In a task, since a browser in an endless loop never answers, not even with a script timeout.
  defp execute(%{case_timeout: case_timeout, session: session}, function, module, name) do
    params = %{
      args: [module, name],
      script: "#{function}(arguments[0], arguments[1]).then(arguments[2])"
    }

    task =
      Task.async(fn ->
        try do
          HTTPClient.request(:post, session.url <> "/execute/async", params)
        rescue
          error -> {:error, Exception.message(error)}
        end
      end)

    # ChromeDriver reports an error as the value of a successful response, in the protocol Wallaby
    # speaks to it.
    case Task.yield(task, case_timeout + @answer_margin) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, %{"value" => json}}} when is_binary(json) ->
        {:ok, json}

      {:ok, {:ok, %{"value" => %{"message" => "script timeout" <> _details}}}} ->
        {:error, {:timeout, case_timeout}}

      nil ->
        {:error, {:timeout, case_timeout}}

      {:ok, {:ok, %{"value" => %{"message" => message}}}} ->
        {:error, message}

      {:ok, {:error, message}} when is_binary(message) ->
        {:error, message}

      other ->
        {:error, "unexpected WebDriver answer: #{inspect(other)}"}
    end
  end

  defp kill_browser(os_pid),
    do: System.cmd("kill", ["-KILL", to_string(os_pid)], stderr_to_stdout: true)

  defp restart_browser(%{browser: browser, lost: lost, open: open} = state) do
    end_browser(browser)

    %{
      state
      | browser: start_browser(browser.url, browser.case_timeout),
        lost: lost ++ (open -- lost),
        open: []
    }
  end

  defp case_result(suite_case, status, time_ms) do
    %{
      module: suite_case.module,
      name: suite_case.name,
      groups: group_names(suite_case),
      callback?: false,
      status: status,
      time_ms: time_ms
    }
  end

  defp start_browser(url, case_timeout) do
    ref = make_ref()

    # Wallaby calls it in this process and keeps only the session id of the response.
    create_session_fn = fn base_url, capabilities ->
      with {:ok, response} <- BrowserSession.create_session(base_url, capabilities) do
        send(self(), {ref, response})
        {:ok, response}
      end
    end

    {:ok, session} = Wallaby.start_session(create_session_fn: create_session_fn)

    os_pid =
      receive do
        {^ref, %{"value" => %{"goog:processID" => os_pid}}} -> os_pid
        {^ref, response} -> raise "ChromeDriver gave no browser process id: #{inspect(response)}"
      end

    # For a run that raises or is cut off by ExUnit, since a browser that hangs outlives its session.
    ExUnit.Callbacks.on_exit(@kill_callback, fn -> kill_browser(os_pid) end)

    {:ok, %{"value" => %{}}} =
      HTTPClient.request(:post, session.url <> "/goog/cdp/execute", %{
        cmd: "Emulation.setTimezoneOverride",
        params: %{timezoneId: @timezone}
      })

    Wallaby.Browser.visit(session, url)

    {:ok, %{"value" => nil}} =
      HTTPClient.request(:post, session.url <> "/timeouts", %{script: case_timeout})

    %{case_timeout: case_timeout, os_pid: os_pid, session: session, url: url}
  end

  # The status of a case that a case callback's result makes fail.
  defp callback_failure(name, {:ok, _value} = result), do: {:failed, "#{name} #{failure(result)}"}
  defp callback_failure(name, result), do: {:failed, "#{name} failed: #{failure(result)}"}

  # Why the result of a callback counts as failed.
  defp failure({:ok, value}), do: "returned #{inspect(value)}"

  defp failure(result) do
    {:failed, message} = plain_status(result)
    message
  end

  # What Common Test makes of what init_per_testcase gave instead of a config, except that it skips
  # the case for anything but {fail, _}, which would hide an error of the client.
  defp init_status(result) do
    case skip_reason(result) do
      {:ok, reason} -> {:skipped, reason}
      :error -> callback_failure("init_per_testcase", result)
    end
  end

  defp plain_status({:ok, _value}), do: :passed

  defp plain_status({:crash, message}), do: {:failed, message}

  defp plain_status({:error, error_kind, value, stacktrace}),
    do: {:failed, failure_message(error_kind, value, stacktrace)}

  # A request that is sent again would run its case twice in the same browser. The task in execute/4
  # is what ends a call that takes too long, so this only has to be longer.
  defp set_recv_timeout(case_timeout) do
    recv_timeout = max(@min_recv_timeout, case_timeout + 2 * @answer_margin)

    Application.put_env(:wallaby, :hackney_options,
      timeout: 60_000,
      recv_timeout: recv_timeout
    )
  end

  # The reason of a skip that is returned, thrown or exited with.
  defp skip_reason({:ok, {:skip_and_save, reason, _config}}), do: {:ok, reason}

  defp skip_reason({:ok, {tag, reason}}) when tag in [:skip, :skipped], do: {:ok, reason}

  defp skip_reason({:error, error_kind, {tag, reason}, _stacktrace})
       when error_kind in [:exit, :throw] and tag in [:skip, :skipped],
       do: {:ok, reason}

  defp skip_reason(_result), do: :error

  # What Common Test makes of the results of a case's steps, except that it only warns when
  # end_per_testcase raises. That fails a case that had passed or been skipped, while a case that
  # failed keeps its own message. A returned {fail, _} takes the place of any status.
  defp status(%{"init" => result}, :otp), do: init_status(result)

  # ExUnit has no skip values, so a setup that gave no context always fails its test.
  defp status(%{"init" => result}, :elixir), do: callback_failure("setup", result)

  # An ExUnit test has an end result only when an on_exit callback failed, or when running them raised. As
  # in ExUnit, a test that failed keeps its own message. A callback whose process died has the kind
  # {:EXIT, pid}, and the PID is one of the page's, which tells nothing here.
  defp status(%{"case" => case_result, "end" => end_result}, :elixir) do
    case {step_status(:elixir, case_result), end_result} do
      {{:failed, _message} = case_status, _end_result} ->
        case_status

      {_case_status, {:ok, {{:EXIT, _pid}, reason, stacktrace}}} ->
        {:failed, "on_exit failed: #{failure_message(:exit, reason, stacktrace)}"}

      {_case_status, {:ok, {kind, reason, stacktrace}}} ->
        {:failed, "on_exit failed: #{failure_message(kind, reason, stacktrace)}"}

      _other ->
        callback_failure("on_exit", end_result)
    end
  end

  defp status(%{"case" => case_result, "end" => end_result}, kind) do
    case_status = step_status(kind, case_result)

    if match?({:failed, _message}, case_status) and not match?({:ok, _value}, end_result),
      do: case_status,
      else: callback_failure("end_per_testcase", end_result)
  end

  defp status(%{"case" => result}, kind), do: step_status(kind, result)

  # What Common Test makes of a case's result: it can skip or fail by what it returns, and skip by
  # what it throws or exits with. Any other return value passes.
  defp step_status(:otp, result) do
    case {skip_reason(result), result} do
      {{:ok, reason}, _result} ->
        {:skipped, reason}

      {:error, {:ok, {tag, _reason} = value}} when tag in [:EXIT, :fail, :failed] ->
        {:failed, "returned #{inspect(value)}"}

      _other ->
        plain_status(result)
    end
  end

  defp step_status(:elixir, result), do: plain_status(result)

  # The failure of a case or a callback that gave no answer in either browser. A timeout in the first
  # one is kept whatever the second one's error is, since a case listed as failing may not time out.
  defp unanswered_failure({:timeout, _timeout_ms} = first_error, _second_error), do: first_error
  defp unanswered_failure(_first_error, second_error), do: second_error

  defp failure_message(kind, value, stacktrace) do
    case Exception.normalize(kind, value, stacktrace) do
      %UndefinedFunctionError{module: module, function: function, arity: arity} ->
        "#{Exception.format_mfa(module, function, arity)} isn't on the client"

      normalized ->
        Exception.format_banner(kind, normalized, stacktrace)
    end
  rescue
    # An UndefinedFunctionError raised by hand may name no function.
    _error -> inspect({kind, value})
  end
end
