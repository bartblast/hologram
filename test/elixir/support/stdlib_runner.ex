defmodule Hologram.Test.StdlibRunner do
  @moduledoc false

  # Runs the cases of a compiled suite (see Hologram.Test.StdlibSuite) in headless Chrome, on the
  # page Hologram.Test.StdlibPage built for it.
  #
  # The page is loaded once and each case is a WebDriver call of its own, so a case that hangs is
  # told apart from the others. An endless loop blocks the whole browser, even for ending its
  # session, so the browser is killed and the next case gets a new one.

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

  @default_case_timeout 10_000

  # How much longer than the script timeout the runner waits, for ChromeDriver to report it.
  @answer_margin 2_000

  # The name of the test's exit callback that kills the current browser. A test has one per name.
  @kill_callback {__MODULE__, :kill_browser}

  # The groups are the names of the ones the case sits in, outermost first.
  @type result :: %{
          module: module,
          name: atom,
          groups: [atom],
          status: :passed | {:failed, String.t()} | {:skipped, term},
          time_ms: non_neg_integer
        }

  @doc """
  Runs the suite's cases in order on the given page of the static dir, and returns their results.
  Has to be called from a test process.

  A case that gives no answer in time is run once more in a new browser before it counts as failed,
  since Chrome itself hangs now and then on CI. When the second run gives an answer, the first one's
  error is printed and added to `hangs.txt`, since the client runtime may be what hung.

  ## Options

    * `:case_timeout` - how long a case may run, in ms, defaults to #{@default_case_timeout}. Has to
      stay well below the 60 s after which Wallaby sends a request again
    * `:log_dir` - the dir of `hangs.txt`, defaults to the one of this run's ChromeDriver logs
    * `:not_run` - the names of the cases to leave out, which get no result in any of
      their groups
  """
  @spec run(StdlibSuite.t(), String.t(), Path.t(), keyword) :: [result]
  def run(suite, page, static_dir, opts \\ []) do
    case_timeout = Keyword.get(opts, :case_timeout, @default_case_timeout)
    not_run = Keyword.get(opts, :not_run, [])
    cases = Enum.reject(suite.cases, &(&1.name in not_run))

    ensure_wallaby_started()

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

      {results, browser} = Enum.map_reduce(cases, browser, &run_case(&1, &2, suite.kind, log_dir))
      end_browser(browser)

      results
    after
      Supervisor.stop(server)
    end
  end

  @doc """
  Returns the names of the groups the case sits in, outermost first, as in its result.
  """
  @spec group_names(StdlibSuite.suite_case()) :: [atom]
  def group_names(suite_case), do: Enum.map(suite_case.groups, & &1.name)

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

      Application.put_env(:wallaby, :hackney_options, timeout: 60_000, recv_timeout: 60_000)

      :ok = BrowserSession.start_wallaby()
    end
  end

  defp run_case(suite_case, browser, kind, log_dir, first_error \\ nil) do
    started_at = System.monotonic_time(:millisecond)
    answer = execute(browser, suite_case.module, suite_case.name)
    time_ms = System.monotonic_time(:millisecond) - started_at

    case answer do
      {:ok, json} ->
        if first_error, do: report_recovery(suite_case, first_error, log_dir)

        status =
          json
          |> decode_answer()
          |> status(kind)

        {result(suite_case, status, time_ms), browser}

      {:error, message} when is_nil(first_error) ->
        run_case(suite_case, restart_browser(browser), kind, log_dir, message)

      {:error, message} ->
        {result(suite_case, {:failed, message}, time_ms), restart_browser(browser)}
    end
  end

  # Returns the result of each step the answer has: "init", "case" and "end" (see runCase in
  # stdlib_page.mjs).
  defp decode_answer(json) do
    json
    |> Jason.decode!()
    |> Map.new(fn {step, result} -> {step, BytecodeRunner.decode_js_result(result)} end)
  end

  # Reports like BrowserSession does, whose function for it is private and part of the library. CI
  # uploads the ChromeDriver logs when there's a hangs.txt.
  defp report_recovery(%{module: module, name: name}, error, log_dir) do
    message = "#{inspect(module)} #{inspect(name)} answered only in a second browser: #{error}"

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

  # In a task, since a browser in an endless loop never answers, not even with a script timeout.
  defp execute(%{case_timeout: case_timeout, session: session}, module, name) do
    params = %{
      args: [module, name],
      script: "runCase(arguments[0], arguments[1]).then(arguments[2])"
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
        {:error, "no answer within #{case_timeout} ms"}

      nil ->
        {:error, "no answer within #{case_timeout} ms"}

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

  defp restart_browser(browser) do
    end_browser(browser)
    start_browser(browser.url, browser.case_timeout)
  end

  defp result(suite_case, status, time_ms) do
    %{
      module: suite_case.module,
      name: suite_case.name,
      groups: group_names(suite_case),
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

    Wallaby.Browser.visit(session, url)

    {:ok, %{"value" => nil}} =
      HTTPClient.request(:post, session.url <> "/timeouts", %{script: case_timeout})

    %{case_timeout: case_timeout, os_pid: os_pid, session: session, url: url}
  end

  # Why the callback's result makes the case fail.
  defp callback_failure(name, {:ok, value}), do: {:failed, "#{name} returned #{inspect(value)}"}

  defp callback_failure(name, result) do
    {:failed, message} = plain_status(result)
    {:failed, "#{name} failed: #{message}"}
  end

  # What Common Test makes of what init_per_testcase gave instead of a config, except that it skips
  # the case for anything but {fail, _}, which would hide an error of the client.
  defp init_status({:ok, {:skip_and_save, reason, _config}}), do: {:skipped, reason}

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

  # The reason of a skip that is returned, thrown or exited with.
  defp skip_reason({:ok, {tag, reason}}) when tag in [:skip, :skipped], do: {:ok, reason}

  defp skip_reason({:error, error_kind, {tag, reason}, _stacktrace})
       when error_kind in [:exit, :throw] and tag in [:skip, :skipped],
       do: {:ok, reason}

  defp skip_reason(_result), do: :error

  # What Common Test makes of the results of a case's steps, except that it only warns when
  # end_per_testcase raises. That fails a case that had passed or been skipped, while a case that
  # failed keeps its own message. A returned {fail, _} takes the place of any status.
  defp status(%{"init" => result}, _kind), do: init_status(result)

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
