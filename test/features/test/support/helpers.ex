defmodule HologramFeatureTests.Helpers do
  import ExUnit.Assertions, only: [assert: 2, assert_raise: 3, flunk: 1]
  import Hologram.Commons.Guards, only: [is_regex: 1]

  alias Hologram.Assets.ChunkRegistry
  alias Hologram.Assets.PageDigestRegistry
  alias Hologram.Commons.PLT
  alias Hologram.Compiler.BodyAtoms
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.SharedNames
  alias Hologram.Compiler.JsCode
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Instance
  alias Hologram.DB.Mapper
  alias Hologram.Realtime
  alias Hologram.Realtime.SSE
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Reflection
  alias Hologram.Router.Helpers, as: RouterHelpers
  alias Hologram.Sync.ReadEdge
  alias Hologram.Sync.Session
  alias Hologram.Test.FeatureHelpers
  alias Hologram.Test.RequestToken
  alias HologramFeatureTests.Entities.Booking
  alias HologramFeatureTests.Entities.Stop
  alias HologramFeatureTests.Entities.Todo
  alias HologramFeatureTests.Entities.Trip
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTestsWeb.Endpoint
  alias HologramFeatureTestsWeb.Plugs.MissingErrorBundle
  alias HologramFeatureTestsWeb.Plugs.SlowPageBundle
  alias HologramFeatureTestsWeb.Plugs.SlowRuntime
  alias Wallaby.Browser
  alias Wallaby.Element
  alias Wallaby.HTTPClient
  alias Wallaby.Query
  alias Wallaby.Query.ErrorMessage
  alias Wallaby.StaleReferenceError

  @max_wait_time Application.compile_env(:wallaby, :max_wait_time, 3_000)

  @mounted_page_script "return globalThis.Hologram?.mountedPage ?? null;"

  @place_script "return globalThis.Hologram.durability.cursor();"

  # What a GenServer records about the function that started it, which is how a sync session is
  # told apart from every other process the node is running.
  @sync_session_initial_call {Session, :init, 1}

  def assert_client_error(session, expected_module, expected_msg, fun) do
    # The page keeps the last Hologram error it raised, so one an earlier step raised would answer
    # for a plain JavaScript error fun raises - it's cleared first. A JavaScript error already
    # logged fails the test here, before fun runs, rather than counting as fun's.
    Browser.execute_script(session, "delete globalThis.Hologram?.['lastBoxedError'];")

    try do
      fun.()
      wait_for_js_error(session)

      # An error the browser raises comes out of fun or the wait as Wallaby.JSError, and the wait
      # otherwise only times out - so getting here means nothing was raised.
      flunk(
        "Expected #{inspect(expected_module)} to be raised in the browser, but nothing was raised"
      )
    rescue
      Wallaby.JSError ->
        # Read without checking the browser log: a page whose render raised raises again in every
        # render that follows, and the data layer schedules some by itself, so more copies of the
        # error can reach the log after the one rescued here.
        {:ok, result} =
          session.driver.execute_script(
            session,
            "return globalThis.Hologram?.['lastBoxedError'];",
            [],
            check_logs: false
          )

        assert result,
               "Expected exception #{inspect(expected_module)} but the page holds no Elixir exception for the JavaScript error it raised"

        assert result["module"] == inspect(expected_module),
               "Expected exception #{inspect(expected_module)} but got #{result["module"]} (#{result["message"]})"

        message = fn expected_display, actual_msg ->
          """
          Wrong message for #{inspect(expected_module)}
          expected:
            "#{expected_display}"
          actual:
            "#{actual_msg}"\
          """
        end

        # A regex is matched rather than compared, and shows as its source - it has no
        # string form to interpolate.
        if is_regex(expected_msg) do
          expected_display = Regex.source(expected_msg)

          assert result["message"] =~ expected_msg,
                 message.(expected_display, result["message"])
        else
          assert result["message"] == expected_msg,
                 message.(expected_msg, result["message"])
        end
    end
  end

  def assert_count(session, css_selector, count) do
    Browser.find(session, Query.css(css_selector, count: count))
    session
  end

  @doc """
  Asserts that the `session` shows `error_page` in place of `requested_page`: blocks until the
  current path is the requested page's and the Hologram client runtime has mounted the error page.
  """
  @spec assert_error_page(Wallaby.Session.t(), module, module, keyword) :: Wallaby.Session.t()
  def assert_error_page(session, error_page, requested_page, params \\ []) do
    path = RouterHelpers.page_path(requested_page, params)

    wait_for_mounted_page(session, error_page, path)
  end

  def assert_inline_script(session, css_selector, expected_value) do
    Browser.execute_script(
      session,
      "return document.querySelector('#{css_selector}').textContent;",
      [],
      fn actual_value ->
        assert String.contains?(actual_value, expected_value),
               "Expected inline script to contain '#{expected_value}' but got '#{actual_value}'"
      end
    )
  end

  def assert_input_value(session, css_selector, expected_value) do
    Browser.execute_script(
      session,
      "return document.querySelector('#{css_selector}').value;",
      [],
      fn actual_value ->
        assert actual_value == expected_value,
               "Expected input value to be '#{expected_value}' but got '#{actual_value}'"
      end
    )
  end

  # The console entry the browser writes for an uncaught error is capped in
  # length, and it elides the middle of anything longer, so only the message is
  # matched here and only where it starts. An error naming the exception it
  # raised is read from the page instead, by assert_client_error/4, which sees
  # the whole of it.
  def assert_js_error(session, expected_msg, fun) when is_binary(expected_msg) do
    regex = ~r/^There was an uncaught JavaScript error:.+?#{Regex.escape(expected_msg)}/su

    assert_js_error(session, regex, fun)
  end

  def assert_js_error(session, expected_msg, fun) when is_regex(expected_msg) do
    assert_raise Wallaby.JSError, expected_msg, fn ->
      fun.()
      wait_for_js_error(session)
    end
  end

  @doc """
  Asserts that the calling process's database is one nothing was written to: no todo, no user, an
  empty log and no batch recorded.
  """
  @spec assert_nothing_written() :: :ok
  def assert_nothing_written do
    assert DB.read(Todo) == [], "Expected no todo in the database"
    assert DB.read(User) == [], "Expected no user in the database"

    for table <- ["oplog", "write_batch"] do
      {:ok, %Postgrex.Result{rows: [[count]]}} =
        Connection.query(~s|SELECT count(*) FROM "hologram_system"."#{table}"|, [])

      assert count == 0, "Expected no row in the #{table} table, but it has #{count}"
    end

    :ok
  end

  def assert_public_comment(session, comment) do
    script = "return document.documentElement.outerHTML;"

    callback = fn html ->
      regex = ~r/<!\-\-\s*#{Regex.escape(comment)}\s*\-\->/

      unless html =~ regex do
        raise Wallaby.ExpectationNotMetError,
              "Expected to find public comment \"#{comment}\" in page content, but it was not found"
      end
    end

    Browser.execute_script(session, script, [], callback)
  end

  @doc """
  Asserts the browser holds no place to resume its stream from, and returns the `session` - what a
  client told to start over holds until the marker ending its refill hands it a new one.
  """
  def assert_no_place(session) do
    assert_script_result(session, @place_script, nil)
  end

  @doc """
  Asserts the browser still holds the page load a marker was set on - a reload would take the
  marker with it, so a passing assertion after one would say nothing.
  """
  def assert_same_page_load(session) do
    assert_script_result(session, "return globalThis.__thisPageLoad;", "held")
  end

  def assert_scroll_position(session, x, y) do
    callback = fn scroll_position ->
      if scroll_position == [x, y] do
        session
      else
        raise Wallaby.ExpectationNotMetError,
              "Expected scroll position: [#{x}, #{y}], but got #{inspect(scroll_position)}"
      end
    end

    script = "return [window.scrollX, window.scrollY]"

    Browser.execute_script(session, script, [], callback)
  end

  def assert_script_result(session, script, expected_result) do
    callback = fn actual_result ->
      if actual_result == expected_result do
        session
      else
        raise Wallaby.ExpectationNotMetError,
              "Expected script result to be #{inspect(expected_result)}, but got #{inspect(actual_result)}"
      end
    end

    Browser.execute_script(session, script, [], callback)
  end

  def assert_text(parent, text) when is_binary(text) do
    Browser.assert_text(parent, text)
  end

  def assert_text(parent, regex) when is_regex(regex) do
    if has_text?(parent, regex) do
      parent
    else
      raise Wallaby.ExpectationNotMetError, "Text matching regex #{inspect(regex)} was not found."
    end
  end

  def assert_text(parent, query, text) when is_binary(text) do
    Browser.assert_text(parent, query, text)

    # TODO: return Browser.assert_text/3 result
    # once https://github.com/elixir-wallaby/wallaby/pull/792 is accepted.
    parent
  end

  def assert_text(parent, query, regex) when is_regex(regex) do
    parent
    |> Browser.find(query)
    |> assert_text(regex)

    parent
  end

  @doc """
  Blocks until this browser has written everything it holds to durable storage, then returns the
  `session`.

  What a test can act on afterwards: the rows a frame delivered, the place they are dated at and
  the clock are all committed, so a page load made after this reads them back rather than racing a
  transaction that has not finished. Without it a test that reloads immediately can find an empty
  database and conclude, wrongly, that nothing was kept.

  Only frames that have arrived are covered. The place a first fill is dated at comes with the
  marker ending the fill, after its rows, so a test that reloads to read a first fill back waits
  for `await_local_fill/1` first: rows stored with no place are dropped by the next page load.

  Answers `nil` rather than zero for a page whose runtime has not attached its window yet, which is
  what keeps the wait waiting instead of passing before the browser could have written anything.
  Raises if writes are still in flight after `@max_wait_time`.
  """
  @spec await_durable_writes(Wallaby.Session.t(), integer | nil) :: Wallaby.Session.t()
  def await_durable_writes(session, start_time \\ nil) do
    start_time = start_time || current_time()

    script = "return globalThis.Hologram.durability?.pendingWrites() ?? null;"

    case script_result(session, script) do
      0 ->
        session

      pending ->
        if timed_out?(start_time) do
          raise Wallaby.ExpectationNotMetError,
                "Timed out waiting for the browser's durable writes, #{inspect(pending)} in flight"
        end

        :timer.sleep(50)
        await_durable_writes(session, start_time)
    end
  end

  @doc """
  Blocks until the gate `hold_sync_frames/2` armed holds a frame the given JavaScript condition on
  `event` picks, then returns the `session`.
  """
  @spec await_held(Wallaby.Session.t(), String.t(), non_neg_integer) :: Wallaby.Session.t()
  def await_held(session, condition, attempts_left \\ 100)

  def await_held(_session, condition, 0) do
    raise Wallaby.ExpectationNotMetError, "Timed out waiting for a held frame: #{condition}"
  end

  def await_held(session, condition, attempts_left) do
    script = """
    return globalThis.__hologramSyncGate?.parked.some(([_listener, event]) => #{condition});
    """

    if script_result(session, script) do
      session
    else
      Process.sleep(50)
      await_held(session, condition, attempts_left - 1)
    end
  end

  @doc """
  Blocks until the gate `hold_sync_frames/2` armed holds the marker saying the client holds
  everything, then returns the `session`.
  """
  @spec await_held_all_marker(Wallaby.Session.t()) :: Wallaby.Session.t()
  def await_held_all_marker(session) do
    await_held(session, ~s|event.type === "synced" && JSON.parse(event.data).scope === "all"|)
  end

  @doc """
  Blocks until the gate `hold_receipt_events_on_load/1` armed holds an event that drops receipts, then
  returns the `session`.
  """
  @spec await_held_receipt_drop(Wallaby.Session.t()) :: Wallaby.Session.t()
  def await_held_receipt_drop(session) do
    await_script(session, """
    return globalThis.__hologramReceiptGate.held.some(
      ([_listener, event]) => event.type === "drop_sub_receipts"
    );
    """)
  end

  @doc """
  Blocks until the write held by `hold_next_store_write/1` is under way, then returns the `session`.
  """
  @spec await_held_store_write(Wallaby.Session.t()) :: Wallaby.Session.t()
  def await_held_store_write(session) do
    await_script(session, "return globalThis.__hologramStoreWriteHold.active;")
  end

  @doc """
  Blocks until a sync request waits for `release_sync_requests/1`, then returns the `session`. The
  page asked for what it needs by then, and can't have an answer.
  """
  @spec await_held_sync_request(Wallaby.Session.t()) :: Wallaby.Session.t()
  def await_held_sync_request(session) do
    await_script(session, "return globalThis.__hologramSyncHold.held.length > 0;")
  end

  @doc """
  Blocks until the tab the session shows leads its group of tabs, then returns the `session`.

  A tab takes the lead when the browser grants it the lock the tab before it was holding, which
  happens whenever that tab goes, so this is polled rather than read.
  """
  @spec await_leader(Wallaby.Session.t(), non_neg_integer) :: Wallaby.Session.t()
  def await_leader(session, attempts_left \\ 100)

  def await_leader(session, 0) do
    raise Wallaby.ExpectationNotMetError,
          "Timed out waiting for the tab to take the lead, it reads #{inspect(leader?(session))}"
  end

  def await_leader(session, attempts_left) do
    if leader?(session) do
      session
    else
      Process.sleep(50)
      await_leader(session, attempts_left - 1)
    end
  end

  @doc """
  Blocks until `count` tabs of this browser hold a tab group's leader lock (`:held`) or wait for
  it (`:pending`), then returns the `session`. Read from any tab of the browser, the one the
  session is looking at included, since locks are scoped to the origin.

  What a test can see of a tab it must not look at yet - see `open_tab_behind/2`: the tab has
  joined its group, leading it or following. Raises if the count is not reached in time.
  """
  @spec await_leader_locks(Wallaby.Session.t(), :held | :pending, non_neg_integer, integer | nil) ::
          Wallaby.Session.t()
  def await_leader_locks(session, kind, count, start_time \\ nil) do
    start_time = start_time || current_time()

    script = """
    return navigator.locks.query().then((locks) =>
      locks.#{kind}.filter((lock) => lock.name.endsWith(".leader")).length
    );
    """

    case script_result(session, script) do
      ^count ->
        session

      found ->
        if timed_out?(start_time) do
          raise Wallaby.ExpectationNotMetError,
                "Timed out waiting for #{count} #{kind} leader locks, there are #{found}"
        end

        :timer.sleep(50)
        await_leader_locks(session, kind, count, start_time)
    end
  end

  @doc """
  Polls until the given instance has a live stream, and returns the stream's pid.

  The registry drops a stream's entry only once it handles the stream's :DOWN, so the entry can
  name a stream that already ended, or be gone until the browser reconnects. Raises if no live
  stream shows up in time.
  """
  @spec await_live_sse_pid(String.t(), integer | nil) :: pid
  def await_live_sse_pid(instance_id, start_time \\ nil) do
    start_time = start_time || current_time()

    sse_pid =
      case :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id) do
        [{^instance_id, entry}] -> entry.sse_pid
        [] -> nil
      end

    cond do
      sse_pid && Process.alive?(sse_pid) ->
        sse_pid

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for a live connection for instance #{inspect(instance_id)}"

      true ->
        :timer.sleep(100)
        await_live_sse_pid(instance_id, start_time)
    end
  end

  @doc """
  Blocks until this browser's local database holds a whole fill, then returns the `session`.

  The place the client greets a stream with is held once a fill has declared the local database
  complete, so polling for it is how a test waits for a whole fill to have landed. Raises if no
  place is held after `@max_wait_time` rather than returning: an action it gates would otherwise
  read only the rows the render carried.
  """
  @spec await_local_fill(Wallaby.Session.t(), integer | nil) :: Wallaby.Session.t()
  def await_local_fill(session, start_time \\ nil) do
    start_time = start_time || current_time()

    cond do
      script_result(session, @place_script) ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for the local database to fill, the client holds no place"

      true ->
        :timer.sleep(50)
        await_local_fill(session, start_time)
    end
  end

  @doc """
  Blocks until this browser holds a place at or past the operations log's newest change, then
  returns the `session`.

  For a test about to change the store behind the log's back with a raw statement. The server tells
  a browser of a logged change by reading the row as it stands then, so a logged change it tells
  after the raw statement carries that statement's effect. Once the browser holds a place at or past
  the log's newest change, no logged change is left to tell it of, and so nothing shows it the
  unlogged one.

  The browser's first visit waits for the server to read the log through its newest change, and
  `await_log_settled/0` does the same before a later visit or reload: a live frame claims the place
  its round was read from, below its own changes, so a browser that got the newest change live can
  stay below it while the log is quiet.

  Raises `ArgumentError` on an empty log. Raises `Wallaby.ExpectationNotMetError` if the browser
  holds no such place after `@max_wait_time`.
  """
  @spec await_local_place_past_log(Wallaby.Session.t()) :: Wallaby.Session.t()
  def await_local_place_past_log(session) do
    case newest_log_seq() do
      nil ->
        raise ArgumentError,
              "the operations log is empty, call await_local_place_past_log/1 after the " <>
                "test's writes"

      newest_seq ->
        do_await_local_place_past_log(session, newest_seq, current_time())
    end
  end

  @doc """
  Clicks the button with the given text until the element with the given id shows the given text,
  then returns the `session`.

  For a page that reads the browser's own database when a button is clicked and shows what it
  found: it shows what the database held at the last click, and a change reaches the browser on its
  own time, so the read is asked again until it answers as expected.
  """
  @spec await_local_read(Wallaby.Session.t(), String.t(), String.t(), String.t(), non_neg_integer) ::
          Wallaby.Session.t()
  def await_local_read(session, button_text, element_id, expected, attempts_left \\ 100)

  def await_local_read(session, _button_text, element_id, expected, 0) do
    raise Wallaby.ExpectationNotMetError,
          "Timed out waiting for ##{element_id} to read #{inspect(expected)}, it reads " <>
            inspect(element_text(session, element_id))
  end

  def await_local_read(session, button_text, element_id, expected, attempts_left) do
    clicked = Browser.click(session, Query.button(button_text))

    Process.sleep(50)

    if element_text(clicked, element_id) == expected do
      clicked
    else
      await_local_read(clicked, button_text, element_id, expected, attempts_left - 1)
    end
  end

  @doc """
  Blocks until the server has read the operations log through its newest change, which it can only
  once every Hologram save holding a lower serial has ended.

  The first visit of each browser in a test (`visit/2,3`) and the test's first sync connect
  (`settle_log_before_connect/0`) wait for this on their own. Call it for a later visit or reload
  that leans on what the server tells the browser about rows the test wrote since its first visit.

  The server's read edge stays below a Hologram save that holds a serial until that save ends, so a
  save the test holds open holds the edge back. A test that goes on before the edge is past its
  changes can fail in one of two ways.

  The place a session starts from is the dispatcher's read edge when it starts, so it can be below
  the test's changes. Below the log's oldest change it reads as one from before the log, and a
  returning client is sent everything again instead of being caught up (#1763). Above it, the
  changes after the place are replayed from the rows as they stand, so a row the test took away
  since is told as gone.

  A change the server hasn't read yet goes out live with whatever the test writes next: a row's
  create read together with its update is sent as the whole row, not as a patch.

  Raises `ArgumentError` on an empty log, where every returning client is sent everything again
  whatever its place. Raises `Wallaby.ExpectationNotMetError` if the log isn't read that far after
  `@max_wait_time`.
  """
  @spec await_log_settled() :: :ok
  def await_log_settled do
    case newest_log_seq() do
      nil ->
        raise ArgumentError,
              "the operations log is empty, call await_log_settled/0 after the test's writes"

      newest_seq ->
        do_await_log_settled(newest_seq, current_time())
    end
  end

  @doc """
  Waits like `await_log_settled/0` before the test's first sync connect, and does nothing before a
  later one or on an empty log.
  """
  @spec settle_log_before_connect() :: :ok
  def settle_log_before_connect do
    settle_log_once(:sync_client)
  end

  @doc """
  Blocks until this tab has let go of its local store, then returns the `session`.
  """
  @spec await_memory_mode(Wallaby.Session.t()) :: Wallaby.Session.t()
  def await_memory_mode(session) do
    await_script(session, "return globalThis.Hologram.durability.mode() === 'memory';")
  end

  @doc """
  Polls until the server runs one sync session for `replica_id` and it has `count` lazy queries open,
  and returns its pid. A session given as `previous` isn't the one to wait for.

  A query is open once the server read it and sent its answer.
  """
  @spec await_open_queries(String.t(), non_neg_integer, pid | nil, integer | nil) :: pid
  def await_open_queries(replica_id, count, previous \\ nil, start_time \\ nil) do
    start_time = start_time || current_time()
    sessions = sync_sessions(replica_id)

    with [pid] when pid != previous <- sessions,
         ^count <- open_query_count(pid) do
      pid
    else
      found ->
        if timed_out?(start_time) do
          raise Wallaby.ExpectationNotMetError,
                "Timed out waiting for #{count} open queries of replica #{replica_id}, " <>
                  "found #{inspect(found)}"
        end

        :timer.sleep(50)
        await_open_queries(replica_id, count, previous, start_time)
    end
  end

  @doc """
  Blocks until the given page has mounted in this browser - the client's first render of it done -
  then returns the `session`.

  The server's HTML is on screen before that render, so an assertion on what a page shows can pass
  on the HTML alone. Polling for the mount is how a test asserts what the browser itself rendered,
  without waiting for anything the stream brings.
  """
  @spec await_page_mount(Wallaby.Session.t(), module, non_neg_integer) :: Wallaby.Session.t()
  def await_page_mount(session, page_module, attempts_left \\ 100)

  def await_page_mount(session, page_module, 0) do
    raise Wallaby.ExpectationNotMetError,
          "Timed out waiting for #{inspect(page_module)} to mount, the client has mounted " <>
            inspect(script_result(session, @mounted_page_script))
  end

  def await_page_mount(session, page_module, attempts_left) do
    if script_result(session, @mounted_page_script) == inspect(page_module) do
      session
    else
      Process.sleep(50)
      await_page_mount(session, page_module, attempts_left - 1)
    end
  end

  @doc """
  Blocks until the given JavaScript returns true, then returns the `session`. For a value a page
  sets at a time the test can't wait for in any other way.
  """
  @spec await_script(Wallaby.Session.t(), String.t(), integer | nil) :: Wallaby.Session.t()
  def await_script(session, script, start_time \\ nil) do
    start_time = start_time || current_time()

    cond do
      script_result(session, script) == true ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError, "Timed out waiting for #{script} to answer true"

      true ->
        Process.sleep(50)
        await_script(session, script, start_time)
    end
  end

  @doc """
  Waits until the given script returns the expected result, and raises when it still returns
  another one once Wallaby's retry time runs out.
  """
  def await_script_result(session, script, expected_result) do
    result =
      Browser.retry(fn ->
        actual_result = script_result(session, script)

        if actual_result == expected_result do
          {:ok, actual_result}
        else
          {:error, actual_result}
        end
      end)

    case result do
      {:ok, _actual_result} ->
        session

      {:error, actual_result} ->
        raise Wallaby.ExpectationNotMetError,
              "Expected script result to be #{inspect(expected_result)}, but got #{inspect(actual_result)}"
    end
  end

  @doc """
  Blocks until the client's write queue holds at least one refused batch, and returns the
  refusals as the queue's own window reads them.

  The deterministic point at which a rollback has happened - asserting "the row appeared and then
  vanished" would race the round trip in whichever direction the machine happened to be faster.
  Raises if nothing is refused within `@max_wait_time`.
  """
  @spec await_rejected_writes(Wallaby.Session.t(), integer | nil) :: list
  def await_rejected_writes(session, start_time \\ nil) do
    start_time = start_time || current_time()

    case script_result(session, "return globalThis.Hologram.writes.rejected();") do
      [] ->
        if timed_out?(start_time) do
          raise Wallaby.ExpectationNotMetError,
                "Timed out waiting for the client to refuse a write batch"
        end

        :timer.sleep(50)
        await_rejected_writes(session, start_time)

      rejected ->
        rejected
    end
  end

  @doc """
  Blocks until the server is running exactly `count` sync sessions for `replica_id`, and returns
  the count.

  Scoped to one replica because the number is what this browser costs the server: one session for
  however many tabs it has open, where every tab used to bring its own. Unscoped it would be a
  claim about every browser the suite has ever connected, and a session outlives its stream by a
  moment - so it is polled rather than read once.
  """
  @spec await_sync_sessions(String.t(), non_neg_integer, integer | nil) :: non_neg_integer
  def await_sync_sessions(replica_id, count, start_time \\ nil) do
    start_time = start_time || current_time()
    running = sync_session_count(replica_id)

    cond do
      running == count ->
        running

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for #{count} sync sessions for replica #{replica_id}, " <>
                "the server runs #{running}"

      true ->
        :timer.sleep(50)
        await_sync_sessions(replica_id, count, start_time)
    end
  end

  @doc """
  Polls the SERVER until it holds the given number of todos, and returns them sorted by title.

  The row arriving is the confirmation that a batch landed - nothing app-facing exposes a per-row
  durability to assert on instead. Answers whatever the server holds after the last attempt, so a
  caller matching on the result gets a real assertion failure rather than a timeout.
  """
  @spec await_server_todos(non_neg_integer) :: [Todo.t()]
  def await_server_todos(expected_count) do
    Enum.reduce_while(1..100, [], fn _attempt, _acc ->
      todos = Enum.sort_by(DB.read(Todo), & &1.title)

      if length(todos) == expected_count do
        {:halt, todos}
      else
        Process.sleep(50)
        {:cont, todos}
      end
    end)
  end

  @doc """
  Polls the server until the one todo holds the given number of votes, and returns it.

  While a batch's answer is held, nothing on the client says whether the server has applied it.
  Knowing that it has is the starting point for making a later write whose arrival proves the
  earlier one's frame has already been applied.
  """
  @spec await_server_votes(integer) :: struct | nil
  def await_server_votes(expected_votes) do
    Enum.reduce_while(1..100, nil, fn _attempt, _acc ->
      case DB.read(Todo) do
        [%Todo{votes: ^expected_votes} = todo] ->
          {:halt, todo}

        _not_yet ->
          Process.sleep(50)
          {:cont, nil}
      end
    end)
  end

  @doc """
  Blocks until a read of the whole local store, by any tab, is waiting behind what
  `block_store/1` holds, then returns the `session`. Run in the tab the block was armed in.

  A read of the whole store spans `queue` as well, which the block leaves free, so a read-write
  transaction on `queue` alone starts at once - until such a read is created, and then it waits
  behind it. So this asks for one again and again until one stays waiting. Nothing else may write
  the queue meanwhile: a batch being filed would look the same.

  What it buys a test: knowing a starting tab has got as far as reading the store, which nothing
  in a tab that has not finished booting says.
  """
  @spec await_store_read_waiting(Wallaby.Session.t()) :: Wallaby.Session.t()
  def await_store_read_waiting(session) do
    script = """
    const gate = globalThis.__hologramStoreBlock;

    gate.readWaiting = false;

    const probe = () => {
      const transaction = gate.db.transaction(["queue"], "readwrite");

      let done = false;

      transaction.oncomplete = () => {
        done = true;
      };

      transaction.objectStore("queue").get(0);

      // A transaction nothing waits behind completes within a millisecond or two.
      setTimeout(() => {
        if (done) {
          probe();
        } else {
          gate.readWaiting = true;
        }
      }, 100);
    };

    probe();
    """

    Browser.execute_script(session, script)

    await_script(session, "return globalThis.__hologramStoreBlock.readWaiting === true;")
  end

  @doc """
  Blocks until the rows of the given entity type in this browser's stored database are exactly the
  given ones, then returns the `session`. A row a page render carried is stored only once the sync
  session vouched for it.

  Raises if they aren't after `@max_wait_time`.
  """
  @spec await_stored_rows(Wallaby.Session.t(), module, [struct], integer | nil) ::
          Wallaby.Session.t()
  def await_stored_rows(session, entity_type, rows, start_time \\ nil) do
    start_time = start_time || current_time()

    expected_ids =
      rows
      |> Enum.map(& &1.id)
      |> Enum.sort()

    stored_ids =
      session
      |> await_durable_writes(start_time)
      |> stored_row_ids(entity_type)

    cond do
      stored_ids == expected_ids ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for the browser to store the #{inspect(entity_type)} rows " <>
                "#{inspect(expected_ids)}, it stores #{inspect(stored_ids)}"

      true ->
        :timer.sleep(50)
        await_stored_rows(session, entity_type, rows, start_time)
    end
  end

  @doc """
  Blocks until the tab `open_tab_behind/2` last opened from this tab holds the server's HTML of
  its page, then returns the `session`. Run in the tab it was opened from.

  The server renders a page whole before it sends any of it, so from then on the page's rows are
  what that render read. The driver isn't pointed at the tab, so it doesn't wait for the tab's
  runtime, which a test may be holding.
  """
  @spec await_tab_behind_rendered(Wallaby.Session.t()) :: Wallaby.Session.t()
  def await_tab_behind_rendered(session) do
    await_script(session, """
    const tab = globalThis.__hologramTabBehind;

    // The tab starts on about:blank, whose pathname is "blank".
    return tab.location.pathname !== "blank" && tab.document.body !== null;
    """)
  end

  @doc """
  Blocks until `count` tabs of this browser follow the one leading their group with the leading tab
  watching each of them, then returns the `session`. Read from any tab of the browser, as locks are
  scoped to the origin.

  A tab that follows holds a presence lock, and the leading tab waits for it and handles the tab's
  leaving while it holds it. So once a lock is neither held nor waited for, the tab that left has
  been handled. Raises if the count is not reached in time.
  """
  @spec await_watched_tabs(Wallaby.Session.t(), non_neg_integer, integer | nil) ::
          Wallaby.Session.t()
  def await_watched_tabs(session, count, start_time \\ nil) do
    start_time = start_time || current_time()

    script = """
    return navigator.locks.query().then((locks) =>
      [locks.held, locks.pending].map(
        (group) => group.filter((lock) => lock.name.includes(".tab.")).length
      )
    );
    """

    case script_result(session, script) do
      [^count, ^count] ->
        session

      [held, pending] ->
        if timed_out?(start_time) do
          raise Wallaby.ExpectationNotMetError,
                "Timed out waiting for #{count} watched tabs, there are #{held} held and #{pending} pending presence locks"
        end

        :timer.sleep(50)
        await_watched_tabs(session, count, start_time)
    end
  end

  @doc """
  Blocks until the gate `hold_traffic_on_load/2` armed for the document shown holds a write request
  or its answer, then returns the `session`. The page has taken up its stored writes by then.
  """
  @spec await_write_on_hold(Wallaby.Session.t()) :: Wallaby.Session.t()
  def await_write_on_hold(session) do
    await_script(session, "return globalThis.__hologramWriteGate?.holding === true;")
  end

  @doc """
  Holds every read and write of this browser's local store that touches its rows or its place, in
  every tab, until `unblock_store/1`, then returns the `session`. Armed again while it holds, it
  holds on as it is.

  Opens a connection of its own to the store from the tab the `session` shows, and keeps a
  read-write transaction over the `entities` and `meta` object stores alive with a chain of reads.
  IndexedDB starts a transaction only once the overlapping read-write ones created before it have
  finished, across tabs, so every such transaction created after this one waits: a starting tab's
  read of the store, and the writes of the frames the leading tab stores. The `queue` store alone
  is left free, which is what `await_store_read_waiting/1` looks through. Closing the tab that
  holds it lets go of it as well.

  What it buys a test: a window, as long as the test wants, between a tab's read of the store being
  created and that read answering. That window is a few milliseconds in the wild.
  """
  @spec block_store(Wallaby.Session.t()) :: Wallaby.Session.t()
  def block_store(session) do
    script = """
    if (globalThis.__hologramStoreBlock?.released === false) {
      return;
    }

    const gate = {active: false, released: false};

    globalThis.__hologramStoreBlock = gate;

    indexedDB.databases().then((databases) => {
      const name = databases
        .map((database) => database.name)
        .find((name) => name.startsWith("hologram."));

      const opening = indexedDB.open(name);

      opening.onsuccess = () => {
        const db = opening.result;

        gate.db = db;

        const meta = db
          .transaction(["entities", "meta"], "readwrite")
          .objectStore("meta");

        // A transaction commits once it has no request left, so the next read is asked for in the
        // callback of the last one, until the test lets go.
        const read = () => {
          if (gate.released) {
            db.close();
            return;
          }

          meta.get("cursor").onsuccess = () => {
            gate.active = true;
            read();
          };
        };

        read();
      };
    });
    """

    Browser.execute_script(session, script)

    await_script(session, "return globalThis.__hologramStoreBlock?.active === true;")
  end

  @doc """
  Returns whether the given JavaScript bundle defines the given function.

  A bundle can name a module without holding its code (a protocol's dispatcher
  names every implementation), so the name alone says nothing.

  The code of a module calls the runtime's define function by a short name, and
  keeps the module's name in a variable. esbuild renames both, and writes the
  module's name in place of its variable when it's used only once.
  """
  @spec bundle_defines?(String.t(), mfa) :: boolean
  def bundle_defines?(bundle, {module, function, arity}) do
    args = ~s'"#{function}",#{arity},'

    # What calls a define function of the runtime: its short name, or its full name in a hand port.
    # A function that can pause has a define function of its own, and so has a hand port that can wait.
    short_names =
      ~r/[{,]define(?:(?:Erlang|Pausable)Function|(?:Asking|Waiting)Port):([\w$]+)(?=[,}])/
      |> Regex.scan(bundle, capture: :all_but_first)
      |> Enum.map(fn [short_name] -> "(?<![\\w$.])" <> Regex.escape(short_name) end)

    callees =
      Enum.join(
        ["\\.define(?:(?:Erlang|Pausable)Function|(?:Asking|Waiting)Port)" | short_names],
        "|"
      )

    # A module's code ends with its IIFE, as another module can use the same variable name.
    code_by_name =
      Regex.scan(
        ~r/\blet ([\w$]+)="#{Regex.escape("#{module}")}"[,;](.*?)\}\)\(\)/s,
        bundle,
        capture: :all_but_first
      )

    calls? = fn code, module_js ->
      code =~ Regex.compile!("(?:#{callees})" <> Regex.escape("(#{module_js},#{args}"))
    end

    calls?.(bundle, ~s'"#{module}"') or
      Enum.any?(code_by_name, fn [name, code] -> calls?.(code, name) end)
  end

  @doc """
  Returns the configured ChromeDriver capabilities with the browser's back/forward cache turned
  off. It is for a session where Back or Forward must load a new document, since Chrome no longer
  lets an `unload` listener keep a page out of the cache.
  """
  @spec capabilities_without_back_forward_cache() :: map
  def capabilities_without_back_forward_cache do
    :wallaby
    |> Application.fetch_env!(:chromedriver)
    |> Keyword.fetch!(:capabilities)
    |> update_in([:chromeOptions, :args], &["--disable-back-forward-cache" | &1])
  end

  @doc """
  Returns whether the chunk bundle with the given digest defines the given
  function (see `bundle_defines?/2`).
  """
  @spec chunk_bundle_defines?(String.t(), mfa) :: boolean
  def chunk_bundle_defines?(digest, mfa) do
    digest
    |> read_chunk_bundle()
    |> bundle_defines?(mfa)
  end

  @doc """
  Returns the digests of every chunk bundle the compiler wrote, sorted.
  """
  @spec chunk_digests() :: [String.t()]
  def chunk_digests do
    Reflection.bundles_dir()
    |> Path.join("chunk-????????.js")
    |> Path.wildcard()
    |> Enum.map(&Path.basename(&1, ".js"))
    |> Enum.map(&String.replace_prefix(&1, "chunk-", ""))
    |> Enum.sort()
  end

  @doc """
  Returns a script that gives the code loader of its thread the compiled JavaScript of the given BEAM
  file, which the loader then takes for any BEAM file that it has to compile.

  The script registers itself like a chunk does, and the caller makes the page or its workers run it.
  """
  # TODO: remove it in #3297, which compiles the file on the client.
  @spec compiled_module_script(binary) :: String.t()
  def compiled_module_script(beam) do
    beam_file = BeamFile.read(beam)

    {js, names} =
      beam_file
      |> Bytecode.compile(Bytecode.families(),
        drops_frames?: true,
        pausable_mfas: MapSet.new(beam_file.functions, &{beam_file.module, &1.name, &1.arity}),
        stacktraces?: Hologram.client_stacktraces?()
      )
      |> SharedNames.extract()

    module_js = SharedNames.declarations_js(names) <> "\n" <> js

    atoms_js =
      module_js
      |> BodyAtoms.list()
      |> Enum.map_join(", ", &JsCode.encode_as_string/1)

    """
    globalThis.Hologram.pendingScripts.push({
      digest: "compiled-module",
      define: ({Bitstring, ERTS, Type, Utils}) => {
        ERTS.codeLoader.compileModule = () => ({
          onLoad: null,
          define: (Interpreter) => {
            Type.registerAtoms([#{atoms_js}]);
            #{module_js}
          },
        });
      },
    });
    """
  end

  def cookies(session) do
    session
    |> Browser.cookies()
    |> Enum.sort_by(& &1["name"], :asc)
  end

  @doc """
  Has the document on screen count the pages it fetches from here on, in
  `globalThis.__pageFetches`: a fetch goes into `sent` when it is sent, and into `answered` once the
  whole response is in.

  A page fetch is a request to the page's own address, so it is told from the others by its header.
  A new document starts with no counts.
  """
  @spec count_page_fetches(Wallaby.Session.t()) :: Wallaby.Session.t()
  def count_page_fetches(session) do
    Browser.execute_script(session, """
    const send = window.fetch;
    const counts = {answered: 0, sent: 0};

    globalThis.__pageFetches = counts;

    window.fetch = async (resource, options) => {
      if (!new Headers(options?.headers).has("hologram-page-request")) {
        return send(resource, options);
      }

      counts.sent += 1;

      const response = await send(resource, options);

      response
        .clone()
        .text()
        .then(() => {
          counts.answered += 1;
        });

      return response;
    };
    """)
  end

  @doc """
  Spoils the token of the replica identity this page presents, where the local store keeps it, and
  returns the `session`.

  What it buys a test: a stored identity the server no longer accepts for the next page load, the
  way one is after the server's secret key changed.
  """
  @spec corrupt_stored_replica_token(Wallaby.Session.t()) :: Wallaby.Session.t()
  def corrupt_stored_replica_token(session) do
    script = """
    const replicaId = globalThis.Hologram.durability.replicaId();

    return indexedDB.databases().then((databases) => new Promise((resolve, reject) => {
      const name = databases
        .map((database) => database.name)
        .find((name) => name.startsWith("hologram."));

      const opening = indexedDB.open(name);

      opening.onerror = () => reject(opening.error);

      opening.onsuccess = () => {
        const db = opening.result;
        const transaction = db.transaction("meta", "readwrite");

        let corrupted = 0;

        transaction.objectStore("meta").openCursor().onsuccess = (event) => {
          const cursor = event.target.result;

          if (cursor === null) {
            return;
          }

          if (String(cursor.key).startsWith("replica:") && cursor.value.id === replicaId) {
            cursor.update({...cursor.value, token: "x" + cursor.value.token});
            corrupted++;
          }

          cursor.continue();
        };

        transaction.onabort = () => reject(transaction.error);

        transaction.oncomplete = () => {
          db.close();
          resolve(corrupted);
        };
      };
    }));
    """

    assert script_result(session, script) == 1, "the store doesn't keep this page's identity"

    session
  end

  @doc """
  Returns the `instance_id` of the given `session`'s browser.

  Read from the browser's own JS context rather than from the registry, so it
  holds however many connections are registered, and keeps working when this
  one has no registry entry - after `simulate_sse_disconnect/1`, or before the
  stream has attached.
  """
  @spec current_instance_id(Wallaby.Session.t()) :: String.t()
  def current_instance_id(session) do
    script_result(session, "return globalThis.Hologram.instanceId;")
  end

  @doc """
  Returns the `session_id` recorded for the given `session`'s connection, or
  `nil` when it has no registry entry.
  """
  @spec current_session_id(Wallaby.Session.t()) :: term
  def current_session_id(session) do
    case registry_entry(session) do
      nil -> nil
      entry -> entry.session_id
    end
  end

  @doc """
  Returns the `user_id` recorded for the given `session`'s connection, or `nil`
  when it has no registry entry.

  Returning `nil` rather than raising lets a poller keep waiting through the
  window where a connection has not attached yet, or has just been reaped.
  """
  @spec current_user_id(Wallaby.Session.t()) :: term
  def current_user_id(session) do
    case registry_entry(session) do
      nil -> nil
      entry -> entry.user_id
    end
  end

  @doc """
  Returns the digests of the chunks the document of the given page names: the
  ones the server tells a browser to load before the page mounts. The document
  is the one the server answers a request for the page with, before any script
  has run.
  """
  @spec document_chunk_digests(module) :: [String.t()]
  def document_chunk_digests(page_module) do
    path = RouterHelpers.page_path(page_module)

    document =
      :get
      |> Plug.Test.conn(path)
      |> Endpoint.call(Endpoint.init([]))
      |> Map.fetch!(:resp_body)

    [_match, boot_data_json] =
      Regex.run(~r'<script[^>]* id="hologram-boot-data"[^>]*>(.*?)</script>'s, document)

    boot_data_json
    |> Jason.decode!()
    |> Map.fetch!("chunks")
  end

  @doc """
  Deletes this browser's session cookie, then returns the `session`.

  What it buys a test: the next request starts a new session, the way one does after the old
  session expired, while everything the browser stored for its pages stays.
  """
  @spec delete_session_cookie(Wallaby.Session.t()) :: Wallaby.Session.t()
  def delete_session_cookie(session) do
    # Wallaby can't delete a cookie, and the cookie is HTTP only, so no script of the page can.
    {:ok, _response} = HTTPClient.request(:delete, session.url <> "/cookie/phoenix_session")

    session
  end

  @doc """
  Makes every later delete from the `queue` object store of this tab's local store a no-op that
  succeeds, until the page goes away, then returns the `session`.

  What it buys a test: a delete lost to a tab that closes before its transaction commits, with the
  rest of the tab going on as if it had committed. The store's connection is private to the page,
  so this wraps the browser's own `delete`, answering with a read of the same key instead: a
  request that succeeds, so the transaction commits and nothing reads as a failed write.
  """
  @spec drop_queue_deletes(Wallaby.Session.t()) :: Wallaby.Session.t()
  def drop_queue_deletes(session) do
    script = """
    const original = IDBObjectStore.prototype.delete;

    IDBObjectStore.prototype.delete = function (...args) {
      return this.name === "queue" ? this.get(...args) : original.apply(this, args);
    };
    """

    Browser.execute_script(session, script)
  end

  @doc """
  Executes a query for refute_has with optimized retry behavior.

  - Returns immediately if element is NOT found (fast path for refute_has)
  - Retries if element IS found, waiting for it to disappear
  """
  def execute_refute_query(parent, query, start_time \\ nil) do
    start_time = start_time || current_time()

    case do_execute_query_once(parent, query) do
      {:ok, _query} = found ->
        # Element found - retry until it disappears or timeout
        if timed_out?(start_time) do
          found
        else
          execute_refute_query(parent, query, start_time)
        end

      {:error, :stale_reference} ->
        # Retry on stale reference
        execute_refute_query(parent, query, start_time)

      {:error, :invalid_selector} = error ->
        error

      {:error, _not_found} = error ->
        # Element not found - return immediately (fast path)
        error
    end
  end

  @doc """
  Fails the write held by `hold_next_store_write/1`, blocks until its transaction has aborted, then
  returns the `session`.
  """
  @spec fail_held_store_write(Wallaby.Session.t()) :: Wallaby.Session.t()
  def fail_held_store_write(session) do
    session
    |> Browser.execute_script("globalThis.__hologramStoreWriteHold.released = true;")
    |> await_script("return globalThis.__hologramStoreWriteHold.aborted;")
  end

  @doc """
  Makes every later read of the whole `queue` object store of this tab's local store fail, until
  the page goes away, then returns the `session`.

  The store's connection is private to the page, so this wraps the browser's own `getAll`, which is
  what reads the writes waiting to go out. Other tabs read the store as before. The read a frame
  makes while it's being stored works as before too, since its failure would fail that write.
  """
  @spec fail_queue_reads(Wallaby.Session.t()) :: Wallaby.Session.t()
  def fail_queue_reads(session) do
    script = """
    const getAll = IDBObjectStore.prototype.getAll;

    IDBObjectStore.prototype.getAll = function (...args) {
      if (this.name === "queue" && this.transaction.mode === "readonly") {
        throw new DOMException("The read failed", "UnknownError");
      }

      return getAll.apply(this, args);
    };
    """

    Browser.execute_script(session, script)
  end

  @doc """
  Makes every later write to the `queue` object store of this tab's local store fail, until the
  page goes away, then returns the `session`.

  The store's connection is private to the page, so this wraps the browser's own `put` and
  `delete`. A write is aborted once its request has succeeded, which is how a full disk fails a
  transaction when it commits, after the transaction has read what it needed.
  """
  @spec fail_store_writes(Wallaby.Session.t()) :: Wallaby.Session.t()
  def fail_store_writes(session) do
    script = """
    for (const method of ["delete", "put"]) {
      const original = IDBObjectStore.prototype[method];

      IDBObjectStore.prototype[method] = function (...args) {
        const request = original.apply(this, args);

        if (this.name === "queue") {
          request.addEventListener("success", () => this.transaction.abort());
        }

        return request;
      };
    }
    """

    Browser.execute_script(session, script)
  end

  @doc """
  Returns the HTML the server renders for the given path, fetched without a browser. The request
  carries the marker of the calling process's test, so it reads the test's database.
  """
  @spec fetch_html(String.t()) :: String.t()
  def fetch_html(path) do
    user_agent = RequestToken.put("", Instance.current!().id)

    %HTTPoison.Response{body: html, status_code: status} =
      HTTPoison.get!(http_url() <> path, [{"user-agent", user_agent}])

    assert status == 200, "Expected status 200 for #{path}, got #{status}: #{html}"

    html
  end

  @doc """
  Serves the page under another digest, as the server does once a rebuild or a deploy changed its
  code: its bundle is copied under the new digest (same code, a new name) and the registry names
  the copy. Both are undone when the test exits.
  """
  @spec give_page_another_digest(module) :: :ok
  def give_page_another_digest(page_module) do
    table_name = PageDigestRegistry.ets_table_name()
    plt = %PLT{table_name: table_name, table_ref: :ets.whereis(table_name)}

    old_digest = PageDigestRegistry.lookup(page_module)

    # 5 random bytes encode to 8 chars of esbuild's base32 alphabet, the shape of a real digest.
    new_digest =
      5
      |> :crypto.strong_rand_bytes()
      |> Base.encode32()

    old_bundle_path = page_bundle_file_path(page_module, old_digest)
    new_bundle_path = page_bundle_file_path(page_module, new_digest)

    File.cp!(old_bundle_path, new_bundle_path)
    File.cp!(old_bundle_path <> ".gz", new_bundle_path <> ".gz")
    File.cp!(old_bundle_path <> ".map", new_bundle_path <> ".map")
    PLT.put(plt, page_module, new_digest)

    ExUnit.Callbacks.on_exit(fn ->
      PLT.put(plt, page_module, old_digest)
      File.rm(new_bundle_path)
      File.rm(new_bundle_path <> ".gz")
      File.rm(new_bundle_path <> ".map")
    end)
  end

  def go_back(session) do
    Browser.execute_script(session, "history.back();")
  end

  def go_forward(session) do
    Browser.execute_script(session, "history.forward();")
  end

  def has_text?(parent, text) when is_binary(text) do
    Browser.has_text?(parent, text)
  end

  def has_text?(parent, regex) when is_regex(regex) do
    result =
      Browser.retry(fn ->
        if Element.text(parent) =~ regex do
          {:ok, true}
        else
          {:error, false}
        end
      end)

    case result do
      {:ok, true} ->
        true

      {:error, false} ->
        false
    end
  end

  @doc """
  Makes the server answer this browser's requests for the error bundle as if its file was gone, then
  returns the `session`.

  Scoped by cookie, so concurrently running test files are unaffected. Navigates to a blank page
  first, since a cookie cannot be set before the browser holds a document.
  """
  @spec hide_error_bundle(Wallaby.Session.t()) :: Wallaby.Session.t()
  def hide_error_bundle(session) do
    session
    |> visit("/external")
    |> Browser.set_cookie(MissingErrorBundle.cookie(), "true")
  end

  @doc """
  Keeps the script of the error bundle out of every document this tab loads from now on, as if it
  was still on its way, then returns the `session`. A blocking request for the bundle goes through.

  `globalThis.__heldErrorScript` holds the script's `async` and `fetchPriority`, and the
  `mountedPage` at the time the runtime added it, which is set right after the first render.

  Held in the page and not on the server, because a script added before the document's load event
  delays that event, which the driver waits for, and because the browser makes a second request for
  the same URL wait for the first.
  """
  @spec hold_error_script_on_load(Wallaby.Session.t()) :: Wallaby.Session.t()
  def hold_error_script_on_load(session) do
    script = """
    (() => {
      const original = Node.prototype.appendChild;

      Node.prototype.appendChild = function (node) {
        if (
          node instanceof HTMLScriptElement &&
          node.src.includes("/hologram/runtime-errors-")
        ) {
          globalThis.__heldErrorScript = {
            async: node.async,
            fetchPriority: node.fetchPriority,
            mountedPage: globalThis.Hologram.mountedPage ?? null,
          };

          return node;
        }

        return original.call(this, node);
      };
    })();
    """

    run_on_load(session, script)
  end

  @doc """
  Holds this tab's next `put` to the `queue` object store of its local store open, until
  `fail_held_store_write/1` fails it, then returns the `session`. Only that one write is held and
  fails, the later ones work.

  The store's connection is private to the page, so this wraps the browser's own `put`. The write's
  transaction is kept open with a chain of reads, so every transaction over the same object stores
  created after it waits, across tabs.

  What it buys a test: a write that fails after something else has happened, like a change of user.
  """
  @spec hold_next_store_write(Wallaby.Session.t()) :: Wallaby.Session.t()
  def hold_next_store_write(session) do
    script = """
    const hold = {aborted: false, active: false, released: false};
    const put = IDBObjectStore.prototype.put;

    globalThis.__hologramStoreWriteHold = hold;

    IDBObjectStore.prototype.put = function (...args) {
      const request = put.apply(this, args);

      if (this.name !== "queue") {
        return request;
      }

      IDBObjectStore.prototype.put = put;

      this.transaction.addEventListener("abort", () => {
        hold.aborted = true;
      });

      // A transaction commits once it has no request left, so the next read is asked for in the
      // callback of the last one, until the test lets the write fail.
      const keepOpen = () => {
        hold.active = true;

        if (hold.released) {
          this.transaction.abort();
          return;
        }

        this.get(0).addEventListener("success", keepOpen);
      };

      request.addEventListener("success", keepOpen);

      return request;
    };
    """

    Browser.execute_script(session, script)
  end

  @doc """
  Arms, for every document this tab loads from now on, a gate on the stream's events that drop or
  refresh subscription receipts, then returns the `session`. `release_receipt_events/1` opens the gate
  of the document shown. Every other event goes through.

  What it buys a test: a tab that hears late that a subscription was removed, after it has subscribed
  again.
  """
  @spec hold_receipt_events_on_load(Wallaby.Session.t()) :: Wallaby.Session.t()
  def hold_receipt_events_on_load(session) do
    script = """
    (() => {
      const gate = {held: [], open: false};

      globalThis.__hologramReceiptGate = gate;

      globalThis.EventSource = class extends globalThis.EventSource {
        addEventListener(type, listener, ...rest) {
          const isReceiptEvent =
            type === "drop_sub_receipts" || type === "refresh_sub_receipts";

          const wrapped = isReceiptEvent
            ? (event) => {
                if (gate.open) {
                  listener(event);
                } else {
                  gate.held.push([listener, event]);
                }
              }
            : listener;

          return super.addEventListener(type, wrapped, ...rest);
        }
      };
    })();
    """

    run_on_load(session, script)
  end

  @doc """
  Arms, for every document this tab loads from now on, a gate on the answers to its write
  requests that skips refusals of the identity, and drops the sync frames of any stream opened for
  the replica `replica_id`. Returns the `session`. `release_writes/1` opens the gate.

  What it buys a test: a page load that has its identity refused and resends its batch under a new
  one, with the rows the new identity's stream brings applied before the batch's answer. A frame
  of the old identity's stream would mark the batch as landed, and whether one gets through before
  the refusal depends on timing.
  """
  @spec hold_resent_answers_on_load(Wallaby.Session.t(), String.t()) :: Wallaby.Session.t()
  def hold_resent_answers_on_load(session, replica_id) do
    script = """
    (() => {
      const realFetch = globalThis.fetch.bind(globalThis);
      const gate = {};

      gate.gate = new Promise((resolve) => {
        gate.release = resolve;
      });

      globalThis.__hologramWriteGate = gate;

      globalThis.fetch = async (url, opts = {}) => {
        const response = await realFetch(url, opts);

        if (
          typeof url === "string" &&
          url.endsWith("/hologram/write") &&
          response.status !== 403
        ) {
          gate.holding = true;
          await gate.gate;
        }

        return response;
      };

      globalThis.EventSource = class extends globalThis.EventSource {
        addEventListener(type, listener, ...rest) {
          const isSyncFrame = type === "sync_deltas" || type === "synced";

          if (isSyncFrame && this.url.includes(#{Jason.encode!(replica_id)})) {
            return;
          }

          return super.addEventListener(type, listener, ...rest);
        }
      };
    })();
    """

    run_on_load(session, script)
  end

  @doc """
  Holds every sync request this page sends, until `release_sync_requests/1`, then returns the
  `session`. The server gets none of them meanwhile, so it answers no query they ask for. A new
  page load sends its requests as usual.
  """
  @spec hold_sync_requests(Wallaby.Session.t()) :: Wallaby.Session.t()
  def hold_sync_requests(session) do
    script = """
    const hold = {held: [], released: false};
    const originalFetch = globalThis.fetch;

    globalThis.__hologramSyncHold = hold;

    globalThis.fetch = async (...args) => {
      if (args[0] === "/hologram/sync" && !hold.released) {
        await new Promise((resolve) => hold.held.push(resolve));
      }

      return originalFetch(...args);
    };
    """

    Browser.execute_script(session, script)
  end

  @doc """
  Arms, for every document this tab loads from now on, a gate on its write requests, and drops
  every sync frame its stream brings. Returns the `session`. `release_writes/1` opens the gate of
  the document shown, and the frames stay dropped.

  With `:answers`, a request goes out and its answer is held. With `:requests`, the request itself
  is held. `await_write_on_hold/1` waits for either.

  What it buys a test: a browser whose local database stays empty, so every row it shows is its
  page's, and which a new page load doesn't let through to the server either.
  """
  @spec hold_traffic_on_load(Wallaby.Session.t(), :answers | :requests) :: Wallaby.Session.t()
  def hold_traffic_on_load(session, held) when held in [:answers, :requests] do
    script = """
    (() => {
      const realFetch = globalThis.fetch.bind(globalThis);
      const gate = {};

      gate.gate = new Promise((resolve) => {
        gate.release = resolve;
      });

      globalThis.__hologramWriteGate = gate;

      globalThis.fetch = async (url, opts = {}) => {
        if (typeof url !== "string" || !url.endsWith("/hologram/write")) {
          return realFetch(url, opts);
        }

        const answer = #{held == :answers} ? await realFetch(url, opts) : null;

        gate.holding = true;
        await gate.gate;

        return answer ?? realFetch(url, opts);
      };

      globalThis.EventSource = class extends globalThis.EventSource {
        addEventListener(type, listener, ...rest) {
          if (type !== "sync_deltas" && type !== "synced") {
            super.addEventListener(type, listener, ...rest);
          }
        }
      };
    })();
    """

    run_on_load(session, script)
  end

  @doc """
  Holds every write request the page makes BEFORE it is sent, until `release_write_requests/1`,
  and then its answer, until `release_write_answers/1`, then returns the `session`. Once both are
  released, later writes go straight through.

  What it buys a test: the server applies a batch while the browser still waits for its answer, and
  the frames sent meanwhile reach the browser, so its place in the log passes the batch first. The
  library's `hold_write_requests/1` and `hold_write_answers/1` share one gate, which can't switch
  from one to the other while a request is parked.

  The abort race is the one of the library's gate: a parked request that ignored the sender's abort
  signal would wait forever, and the queue behind it with it.
  """
  @spec hold_write_requests_and_answers(Wallaby.Session.t()) :: Wallaby.Session.t()
  def hold_write_requests_and_answers(session) do
    script = """
    (() => {
      const real = globalThis.fetch.bind(globalThis);
      const gate = {};

      gate.requests = new Promise((resolve) => {
        gate.releaseRequests = resolve;
      });

      gate.answers = new Promise((resolve) => {
        gate.releaseAnswers = resolve;
      });

      globalThis.__hologramWriteRequestAndAnswerGate = gate;

      globalThis.fetch = (url, opts = {}) => {
        if (typeof url !== "string" || !url.endsWith("/hologram/write")) {
          return real(url, opts);
        }

        const aborted = new Promise((_resolve, reject) => {
          const abort = () => reject(new DOMException("aborted", "AbortError"));

          if (opts.signal?.aborted) {
            abort();
          }

          opts.signal?.addEventListener("abort", abort);
        });

        const sent = gate.requests
          .then(() => real(url, opts))
          .then((response) => gate.answers.then(() => response));

        return Promise.race([sent, aborted]);
      };
    })();
    """

    Browser.execute_script(session, script)
  end

  @doc """
  Returns the URL of the app's plain HTTP listener, for a test that fetches from the server
  without a browser. The listener is up in HTTPS mode too, where `Endpoint.url/0` names the TLS
  listener: the clients such a test uses don't trust the test cert.
  """
  def http_url do
    {:ok, {_ip, port}} = Endpoint.server_info(:http)
    url = %{Endpoint.struct_url() | port: port, scheme: "http"}

    URI.to_string(url)
  end

  @doc """
  Returns whether the tab the session shows leads its group of tabs.
  """
  @spec leader?(Wallaby.Session.t()) :: boolean
  def leader?(session) do
    script_result(session, "return globalThis.Hologram.durability.leader();")
  end

  @doc """
  Marks the document the `session` shows, so that `wait_for_unmarked_document/2` can tell when
  the browser has replaced it with a new one.
  """
  def mark_document(session) do
    Browser.execute_script(session, "globalThis.__hologramMarkedDocument = true;")
  end

  @doc """
  Marks the current page load in the browser, so a later check can tell the DOM changed without
  the page being fetched again.
  """
  def mark_this_page_load(session) do
    Browser.execute_script(session, "globalThis.__thisPageLoad = 'held';")
  end

  @doc """
  Returns the content of the chunk bundle with the given digest.
  """
  @spec read_chunk_bundle(String.t()) :: String.t()
  def read_chunk_bundle(digest) do
    digest
    |> RouterHelpers.chunk_bundle_path()
    |> bundle_file_path()
    |> File.read!()
  end

  @doc """
  Returns the content of the given page's bundle.
  """
  @spec read_page_bundle(module) :: String.t()
  def read_page_bundle(page_module) do
    digest = PageDigestRegistry.lookup(page_module)

    page_module
    |> RouterHelpers.page_bundle_path(digest)
    |> bundle_file_path()
    |> File.read!()
  end

  @doc """
  Returns the page's own code: the content of its bundle, then of each file with code it shares with
  other pages. Code that several pages reach can be in either, so a check of what code a page gets
  reads both. The other chunks the page's document names, like those of struct types, are left out.
  """
  @spec read_page_code(module) :: String.t()
  def read_page_code(page_module) do
    shared_bundles =
      page_module
      |> document_chunk_digests()
      |> Enum.map(&read_chunk_bundle/1)
      |> Enum.filter(&String.contains?(&1, "isSharedPageCode:"))

    Enum.join([read_page_bundle(page_module) | shared_bundles], "\n")
  end

  @doc """
  Returns the content of the runtime bundle.
  """
  @spec read_runtime_bundle() :: String.t()
  def read_runtime_bundle do
    [runtime_bundle_path] =
      Reflection.bundles_dir()
      |> Path.join("runtime-????????.js")
      |> Path.wildcard()

    File.read!(runtime_bundle_path)
  end

  @doc """
  Custom refute_has that returns immediately when the element is not found.

  Unlike Wallaby.Browser.refute_has/2 which always waits for max_wait_time,
  this version:
  - Returns immediately if the element is NOT present (fast path)
  - Waits/retries if the element IS present, giving it time to disappear

  Pass `wait_time: ms` to assert absence only after waiting `ms` first, so an
  appearance arriving within that window is still caught.
  """
  defmacro refute_has(parent, query, opts \\ []) do
    quote do
      parent = unquote(parent)
      query = unquote(query)

      case unquote(opts)[:wait_time] do
        nil -> :ok
        wait_time -> :timer.sleep(wait_time)
      end

      case execute_refute_query(parent, query) do
        {:error, :invalid_selector} ->
          raise Wallaby.QueryError, ErrorMessage.message(query, :invalid_selector)

        {:error, _not_found} ->
          parent

        {:ok, query} ->
          raise Wallaby.ExpectationNotMetError, ErrorMessage.message(query, :found)
      end
    end
  end

  @doc """
  Refutes that the element matching `query` displays `text`. The negative
  counterpart to `assert_text/3`; accepts the same `opts` as `refute_has/3`.
  """
  defmacro refute_text(parent, query, text, opts \\ []) do
    quote do
      text_query =
        Map.update!(unquote(query), :conditions, &Keyword.put(&1, :text, unquote(text)))

      refute_has(unquote(parent), text_query, unquote(opts))
    end
  end

  @doc """
  Opens `page_module` in another tab of the same browser WITHOUT pointing the session at it, and
  returns the tab's handle.

  For a tab whose page load is held on purpose - see `simulate_slow_page_bundle/2`. The page's
  bundle is an async script, so the browser counts it as part of loading the page, and the driver
  waits out the hold on its first look at the tab. So the tab is not looked at until the test needs
  it mounted, and the driver then waits out what is left of the hold. `await_leader_locks/3` says
  from another tab when it has joined its group.
  """
  @spec open_tab_behind(Wallaby.Session.t(), module) :: String.t()
  def open_tab_behind(session, page_module) do
    known =
      session
      |> Browser.window_handles()
      |> MapSet.new()

    # Kept, so that `await_tab_behind_rendered/1` can look into the tab without the driver
    # waiting for it to load.
    Browser.execute_script(
      session,
      "globalThis.__hologramTabBehind = window.open(arguments[0]);",
      [
        RouterHelpers.page_path(page_module)
      ]
    )

    await_new_tab(session, known)
  end

  @doc """
  Opens `page_module` in a second tab of the same browser, points the session at it, and blocks
  until its document has loaded - but not until the Hologram client runtime has mounted it.

  For a tab whose start is held on purpose - see `block_store/1` - for which `open_tab/3` would
  time out waiting.
  """
  @spec open_tab_unmounted(Wallaby.Session.t(), module) :: Wallaby.Session.t()
  def open_tab_unmounted(session, page_module) do
    path = RouterHelpers.page_path(page_module)

    known =
      session
      |> Browser.window_handles()
      |> MapSet.new()

    Browser.execute_script(session, "window.open(arguments[0]);", [path])

    session
    |> Browser.focus_window(await_new_tab(session, known))
    |> await_script(
      # The tab starts on about:blank, whose document is complete too.
      "return location.pathname === #{Jason.encode!(path)} && document.readyState === 'complete';"
    )
  end

  @doc """
  Answers every send of the next write batch with a 413, as a proxy whose limit is lower than the
  server's would, then returns the `session`. Batches made after it go to the server as before.
  """
  @spec refuse_next_batch_as_too_large(Wallaby.Session.t()) :: Wallaby.Session.t()
  def refuse_next_batch_as_too_large(session) do
    script = """
    const realFetch = globalThis.fetch.bind(globalThis);
    let refusedBatchId = null;

    globalThis.fetch = async (url, opts = {}) => {
      if (typeof url !== "string" || !url.endsWith("/hologram/write")) {
        return realFetch(url, opts);
      }

      const {batch_id: batchId} = await new Response(opts.body).json();
      refusedBatchId ??= batchId;

      return batchId === refusedBatchId
        ? new Response("<html>413 Request Entity Too Large</html>", {status: 413})
        : realFetch(url, opts);
    };
    """

    Browser.execute_script(session, script)
  end

  @doc """
  Asserts that the browser didn't fetch the regex compiler's script for this document, then returns
  the `session`.
  """
  @spec refute_regex_compiler(Wallaby.Session.t()) :: Wallaby.Session.t()
  def refute_regex_compiler(session) do
    # Fails for a build without the script, instead of having every page pass.
    [digest] = ChunkRegistry.lookup_type(:regex_compiler)

    script = """
    return performance
      .getEntriesByType("resource")
      .some((entry) => new URL(entry.name).pathname === "#{RouterHelpers.chunk_bundle_path(digest)}");
    """

    assert_script_result(session, script, false)
  end

  def reload(session) do
    settle_log_once({:browser, session.id})
    Browser.execute_script(session, "document.location.reload();")
  end

  @doc """
  Makes the browser keep the arguments of each call of the given `console` method in
  `globalThis.__printed`, instead of printing them, and returns the `session`. The runtime logs its
  own timings to the console too, so those lines are left out.
  """
  @spec record_console(Wallaby.Session.t(), String.t()) :: Wallaby.Session.t()
  def record_console(session, method) do
    Browser.execute_script(session, """
    globalThis.__printed = [];
    console.#{method} = (...args) => {
      if (!String(args[0]).startsWith("Hologram: ")) globalThis.__printed.push(args);
    };
    """)
  end

  @doc """
  Records every row the sync frames send this page from here on, for `sent_row_ids/2`, then returns
  the `session`. A row already held that only changed is not one sent.

  Wraps how an event's data is read, so it works on a stream that is already open. Only the tab
  leading its group has a stream of its own.
  """
  @spec record_sent_rows(Wallaby.Session.t()) :: Wallaby.Session.t()
  def record_sent_rows(session) do
    script = """
    const frames = new Map();
    const data = Object.getOwnPropertyDescriptor(MessageEvent.prototype, "data");

    globalThis.__sentFrames = frames;

    Object.defineProperty(MessageEvent.prototype, "data", {
      ...data,
      get() {
        const value = data.get.call(this);

        if (this.type === "sync_deltas") {
          frames.set(this, value);
        }

        return value;
      },
    });
    """

    Browser.execute_script(session, script)
  end

  @doc """
  Hands the page the events `hold_receipt_events_on_load/1` holds, in the order they came, and holds
  none from here on, then returns the `session`.
  """
  @spec release_receipt_events(Wallaby.Session.t()) :: Wallaby.Session.t()
  def release_receipt_events(session) do
    script = """
    const gate = globalThis.__hologramReceiptGate;

    gate.open = true;

    for (const [listener, event] of gate.held.splice(0)) {
      listener(event);
    }
    """

    Browser.execute_script(session, script)
  end

  @doc """
  Sends the sync requests `hold_sync_requests/1` holds, and holds none from here on, then returns
  the `session`.
  """
  @spec release_sync_requests(Wallaby.Session.t()) :: Wallaby.Session.t()
  def release_sync_requests(session) do
    script = """
    const hold = globalThis.__hologramSyncHold;

    hold.released = true;

    for (const send of hold.held.splice(0)) {
      send();
    }
    """

    Browser.execute_script(session, script)
  end

  @doc """
  Sends the answers `hold_write_requests_and_answers/1` holds, and holds none from here on, then
  returns the `session`.
  """
  @spec release_write_answers(Wallaby.Session.t()) :: Wallaby.Session.t()
  def release_write_answers(session) do
    Browser.execute_script(
      session,
      "globalThis.__hologramWriteRequestAndAnswerGate.releaseAnswers();"
    )
  end

  @doc """
  Sends the write requests `hold_write_requests_and_answers/1` holds, and holds none from here on,
  then returns the `session`. Their answers stay held until `release_write_answers/1`.
  """
  @spec release_write_requests(Wallaby.Session.t()) :: Wallaby.Session.t()
  def release_write_requests(session) do
    Browser.execute_script(
      session,
      "globalThis.__hologramWriteRequestAndAnswerGate.releaseRequests();"
    )
  end

  @doc """
  Executes a script and returns its result to the caller.

  `Wallaby.Browser.execute_script/2` only exposes the result through a callback and returns the
  session, so this wraps the underlying driver call that yields the value directly.
  """
  def script_result(session, script) do
    {:ok, value} = session.driver.execute_script(session, script)
    value
  end

  def scroll_to(session, x, y) do
    Browser.execute_script(session, "window.scrollTo(#{x}, #{y});")
  end

  @doc """
  Returns how many sync sessions the server is running for `replica_id`.

  A session is a process the stream starts and links to, so counting the live ones is asking what
  the server is doing for this browser right now. Its replica is read from its own state rather
  than from anything it publishes - there is no registry of them, and there does not need to be
  for a test to count.
  """
  @spec sync_session_count(String.t()) :: non_neg_integer
  def sync_session_count(replica_id) do
    replica_id
    |> sync_sessions()
    |> length()
  end

  @doc """
  Creates the four bookings the attribute comparison features read, and returns `:ok`.

  Each answers the comparisons differently: alpha checks out after it checks in and has room,
  bravo checks out before it checks in and is over capacity, charlie stays no night and is at
  capacity, delta checks out before it checks in and has room to spare.
  """
  @spec seed_bookings() :: :ok
  def seed_bookings do
    Enum.each(
      [
        {"alpha", ~D[2026-03-01], ~D[2026-03-05], 2, 4},
        {"bravo", ~D[2026-03-10], ~D[2026-03-08], 5, 4},
        {"charlie", ~D[2026-04-01], ~D[2026-04-01], 4, 4},
        {"delta", ~D[2026-05-02], ~D[2026-05-01], 1, 2}
      ],
      fn {name, check_in, check_out, guests, capacity} ->
        %{
          capacity: capacity,
          check_in: check_in,
          check_out: check_out,
          guests: guests,
          name: name
        }
        |> Booking.new()
        |> DB.create!()
      end
    )
  end

  @doc """
  Creates three trips and the stops on them, and returns the trips by name.

  Trips alpha and beta are active and trip gamma is archived. Stops a1 and a2 are on alpha, b1 on
  beta and g1 on gamma, so a filter through a stop's trip answers differently from one on the
  stops alone.
  """
  @spec seed_stops() :: %{String.t() => struct}
  def seed_stops do
    trips =
      Map.new(["alpha", "beta", "gamma"], fn name ->
        trip =
          %{archived: name == "gamma", name: name}
          |> Trip.new()
          |> DB.create!()

        {name, trip}
      end)

    Enum.each([{"a1", "alpha"}, {"a2", "alpha"}, {"b1", "beta"}, {"g1", "gamma"}], fn
      {stop_name, trip_name} ->
        %{name: stop_name, trip_id: trips[trip_name].id}
        |> Stop.new()
        |> DB.create!()
    end)

    trips
  end

  @doc """
  Sends keys to the page (the active element), releasing any held modifier keys afterward.

  Wallaby's session-level `send_keys/2` posts to the WebDriver `/keys` endpoint, where modifier keys
  (Ctrl, Shift, ...) stay pressed across calls. A chord like `[:control, "k"]` would otherwise leave
  Ctrl held, turning a later click into a Ctrl+click. The trailing `:null` (the WebDriver NULL key)
  releases the modifiers so each call is self-contained.
  """
  def send_keys(session, keys) do
    # credo:disable-for-next-line Credo.Check.Refactor.AppendSingleItem
    Browser.send_keys(session, List.wrap(keys) ++ [:null])
  end

  @doc """
  Returns the sorted ids of the rows of the given entity type sent since `record_sent_rows/1`. A row
  sent twice is listed twice.
  """
  @spec sent_row_ids(Wallaby.Session.t(), module) :: list(String.t())
  def sent_row_ids(session, entity_type) do
    script = """
    return [...globalThis.__sentFrames.values()]
      .flatMap((frame) => JSON.parse(frame).deltas.put_entity?.["#{inspect(entity_type)}"] ?? [])
      .map((row) => row.id);
    """

    session
    |> script_result(script)
    |> Enum.sort()
  end

  @doc """
  Returns what `watch_shown/2` recorded: the lines shown at first, then after each change.
  """
  @spec shown(Wallaby.Session.t()) :: list(list(String.t()))
  def shown(session) do
    script_result(session, "return globalThis.__shown;")
  end

  @doc """
  Shortens the SSE heartbeat for this browser's next stream to `interval_ms`, then
  returns the `session` so the helper can be piped.

  A stream that dies without closing is only noticed by the client's heartbeat
  watchdog, two intervals after the last heartbeat. At the production interval that
  is longer than the wait budget, so a test that kills the stream and waits for the
  reconnect asks for a shorter one.

  Scoped by cookie, so concurrently running test files are unaffected. Navigates
  to a blank page first, since a cookie cannot be set before the browser holds a
  document.
  """
  @spec simulate_fast_sse_heartbeat(Wallaby.Session.t(), pos_integer) :: Wallaby.Session.t()
  def simulate_fast_sse_heartbeat(session, interval_ms) do
    session
    |> visit("/external")
    |> Browser.set_cookie(SSE.heartbeat_interval_cookie(), to_string(interval_ms))
  end

  @doc """
  Arms a delay on every page bundle this browser fetches from now on, then
  returns the `session` so the helper can be piped.

  A navigation shows the destination as soon as the server describes it and
  mounts it once its bundle arrives. Over a local loop those two are
  milliseconds apart, which is too narrow for a test to act in between. This
  widens the gap to `delay_ms`.

  Scoped by cookie, so concurrently running test files are unaffected. Navigates
  to a blank page first, since a cookie cannot be set before the browser holds a
  document.
  """
  @spec simulate_slow_page_bundle(Wallaby.Session.t(), pos_integer) :: Wallaby.Session.t()
  def simulate_slow_page_bundle(session, delay_ms) do
    session
    |> visit("/external")
    |> Browser.set_cookie(SlowPageBundle.cookie(), to_string(delay_ms))
  end

  @doc """
  Arms a delay on every fetch of the runtime this browser makes from now on, then returns the
  `session` so the helper can be piped.

  A tab reads the local store once its runtime has loaded, which over a local loop is milliseconds
  after the server rendered its page. This widens the gap to `delay_ms`, so a test can change what
  the store holds after a page was rendered and before its tab reads the store.

  While it's armed the browser doesn't keep the runtime, which it otherwise keeps for good. So it's
  armed before the browser first fetches the runtime, with 0 when the first tab isn't to wait, and
  raised once that tab is up. Sets the cookie on the document the session shows, so the session is
  on a page of the app, and a tab already on one is left where it is.
  """
  @spec simulate_slow_runtime(Wallaby.Session.t(), non_neg_integer) :: Wallaby.Session.t()
  def simulate_slow_runtime(session, delay_ms) do
    Browser.set_cookie(session, SlowRuntime.cookie(), to_string(delay_ms))
  end

  @doc """
  Arms a delay on this browser's next SSE attach, then returns the `session` so
  the helper can be piped.

  Holds the stream open long enough for a command dispatched during page boot to
  reach the server while the instance still has no `SubscriptionRegistry` entry.
  That race is real but unreproducible over a local loop, where the attach always
  wins: the client calls `Sse.connect()` synchronously at mount while the action
  queued by `init/3` is dispatched a tick later.

  Scoped by cookie, so concurrently running test files are unaffected. Navigates
  to a blank page first, since a cookie cannot be set before the browser holds a
  document.
  """
  @spec simulate_slow_sse_attach(Wallaby.Session.t(), pos_integer) :: Wallaby.Session.t()
  def simulate_slow_sse_attach(session, delay_ms) do
    session
    |> visit("/external")
    |> Browser.set_cookie(SSE.attach_delay_cookie(), to_string(delay_ms))
  end

  @doc """
  Simulates a network blip by killing the SSE process attached to the given
  `instance_id`, waiting for one when there's none yet.

  After this call the client's `EventSource` fires `onerror` and the
  JS-driven reconnect cycle begins: backoff, then POST handshake (the
  receipts in `App.subscriptionReceiptRegistry` are re-validated), then a
  fresh `EventSource` GET that re-registers bindings via
  `SubscriptionRegistry.attach_connection`. Callers typically follow with
  `wait_for_no_subscription/2` to gate the registry GC and then
  `wait_for_subscription/2` to gate the reconnect-attach.
  """
  @spec simulate_sse_disconnect(String.t()) :: :ok
  def simulate_sse_disconnect(instance_id) do
    sse_pid = await_live_sse_pid(instance_id)

    # Killing the SSE process makes Ranch log an expected `:killed` request-process
    # exit at :error level. That line is emitted asynchronously by the connection
    # process as the exit propagates, so the capture window is held open until the
    # killed process is confirmed down rather than closing the instant
    # Process.exit/2 returns.
    ExUnit.CaptureLog.capture_log(fn ->
      ref = Process.monitor(sse_pid)
      Process.exit(sse_pid, :kill)

      receive do
        {:DOWN, ^ref, :process, ^sse_pid, _reason} -> :ok
      after
        1_000 -> :ok
      end
    end)

    :ok
  end

  def sleep(session, duration) do
    :timer.sleep(duration)
    session
  end

  @doc """
  Answers whether the runtime of the tab `open_tab_behind/2` last opened from this tab has started,
  which it has before it reads the local store. Run in the tab it was opened from.
  """
  @spec tab_behind_started?(Wallaby.Session.t()) :: boolean
  def tab_behind_started?(session) do
    script_result(
      session,
      "return globalThis.__hologramTabBehind.Hologram?.durability !== undefined;"
    )
  end

  @doc """
  Reads the text content of the element matching `css_selector` and evaluates it as an Elixir term.

  Intended for elements that render a value via `inspect/1`, so the test can compare the recorded
  value field by field rather than against a formatted string.
  """
  def term_at(session, css_selector) do
    script = "return document.querySelector('#{css_selector}').textContent;"

    {term, _bindings} =
      session
      |> script_result(script)
      |> Code.eval_string()

    term
  end

  @doc """
  Empties the operations log, so a returning client names a place the log can no longer speak for
  and is told to start over - the same answer a client away past the log's reach gets.
  """
  def truncate_oplog do
    {:ok, _result} = Connection.query(~s(TRUNCATE "hologram_system"."oplog"), [])

    :ok
  end

  @doc """
  Truncates the tables of the given entity types in one statement - PostgreSQL refuses to truncate a
  table another one references without it.
  """
  def truncate_entity_tables(entity_types) do
    tables =
      Enum.map_join(entity_types, ", ", fn entity_type ->
        ~s("hologram_data"."#{Mapper.table_name(entity_type)}")
      end)

    {:ok, _result} = Connection.query("TRUNCATE #{tables}", [])

    :ok
  end

  @doc """
  Lets go of what `block_store/1` holds, from the tab it was armed in, and returns the `session`.
  """
  @spec unblock_store(Wallaby.Session.t()) :: Wallaby.Session.t()
  def unblock_store(session) do
    Browser.execute_script(session, "globalThis.__hologramStoreBlock.released = true;")
  end

  @doc """
  Visits the given path or URL in the session, like `Hologram.Test.FeatureHelpers.visit/2`.

  The browser's first visit in the test first waits for the server to read the operations log
  through its newest change (see `await_log_settled/0`). A visit to `/external` neither waits nor
  counts as the first: it's a plain page that starts no sync session, and tests visit it before
  their writes.
  """
  @spec visit(Wallaby.Session.t(), String.t()) :: Wallaby.Session.t()
  def visit(session, path_or_url) when is_binary(path_or_url) do
    if path_or_url != "/external" do
      settle_log_once({:browser, session.id})
    end

    FeatureHelpers.visit(session, path_or_url)
  end

  @doc """
  Visits the page in the session, like `Hologram.Test.FeatureHelpers.visit/3`.

  The browser's first visit in the test first waits for the server to read the operations log
  through its newest change (see `await_log_settled/0`).
  """
  @spec visit(Wallaby.Session.t(), module, keyword) :: Wallaby.Session.t()
  def visit(session, page_module, params \\ []) do
    settle_log_once({:browser, session.id})
    FeatureHelpers.visit(session, page_module, params)
  end

  @doc """
  Visits `page_module` in `session` as a second tab of `origin`'s Hologram
  session, by copying `origin`'s signed `phoenix_session` cookie into it.

  Wallaby sessions have isolated cookie jars, so a second tab is otherwise a
  separate session. A cookie can only be set once the browser is on the domain,
  hence the throwaway `/external` visit (a plain page, no session/SSE) before
  setting it; the final `visit/3` then loads the page carrying `origin`'s
  cookie. Use it to give a connection a same-session sibling.
  """
  def visit_as_sibling(session, origin, page_module, params \\ []) do
    session
    |> visit("/external")
    |> share_session_cookie(origin)
    |> visit(page_module, params)
  end

  @doc """
  Copies `origin`'s signed `phoenix_session` cookie into `session`, which must
  already be on the domain.

  Wallaby sessions have isolated cookie jars, so a cookie one tab's response sets
  never reaches its siblings the way it does across a browser's tabs. Use it to
  carry such a cookie over, for example after a re-auth in one tab.
  """
  def share_session_cookie(session, origin) do
    %{"value" => session_cookie} =
      origin
      |> cookies()
      |> Enum.find(&(&1["name"] == "phoenix_session"))

    Browser.set_cookie(session, "phoenix_session", session_cookie)
  end

  @doc """
  Blocks until the registry holds a connection for `instance_id`, then returns
  `instance_id`. Raises if none appears within `@max_wait_time`.

  Scoped to one instance, unlike `wait_for_subscription/5`, which counts every
  connection holding a channel and so can be satisfied by another tab.
  """
  def wait_for_connection(instance_id, start_time \\ nil) do
    start_time = start_time || current_time()

    cond do
      connection?(instance_id) ->
        instance_id

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for a connection for instance #{inspect(instance_id)}"

      true ->
        :timer.sleep(100)
        wait_for_connection(instance_id, start_time)
    end
  end

  @doc """
  Blocks until the registry no longer holds a connection for `instance_id`, then
  returns `instance_id`. Raises if the connection is still there after `max_wait_ms`.

  Takes its own limit rather than `@max_wait_time`, because a test using it asserts
  how soon the connection goes, not only that it does.
  """
  def wait_for_no_connection(instance_id, max_wait_ms, start_time \\ nil) do
    start_time = start_time || current_time()

    cond do
      !connection?(instance_id) ->
        instance_id

      current_time() - start_time > max_wait_ms ->
        raise Wallaby.ExpectationNotMetError,
              "Connection for instance #{inspect(instance_id)} still registered after #{max_wait_ms} ms"

      true ->
        :timer.sleep(100)
        wait_for_no_connection(instance_id, max_wait_ms, start_time)
    end
  end

  @doc """
  Blocks until no `SubscriptionRegistry` entry holds a subscription on `channel`,
  then returns the `session` so the helper can be piped. Pass a `cid` to narrow
  the wait to a single `{channel, cid}` binding - needed to gate a single-cid
  `unsubscribe` whose channel keeps other cids bound, where the channel-wide
  wait would never return. Raises if the subscription persists past
  `@max_wait_time`.
  """
  def wait_for_no_subscription(session, channel, cid \\ nil, start_time \\ nil) do
    start_time = start_time || current_time()

    # Dropped AND no longer listening - the registry deletes the binding and then tells the
    # connection to leave the topic, so between the two a broadcast still lands and a refute
    # gated on the binding alone can see it. Channel-wide waits only: a single-cid drop
    # legitimately leaves the connection on the topic for the channel's other cids, so there is
    # no membership fact for that wait to check.
    cond do
      !has_subscription?(channel, cid) and (not is_nil(cid) or not sse_listening?(channel)) ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for subscription to drop on #{inspect(channel)} (cid: #{inspect(cid)})"

      true ->
        :timer.sleep(100)
        wait_for_no_subscription(session, channel, cid, start_time)
    end
  end

  @doc """
  Blocks until the `session`'s own connection holds a binding on `channel` - or,
  when `cid` is given, a `{channel, cid}` binding specifically - and can receive
  broadcasts on it, then returns the `session`. Raises if it does not within
  `@max_wait_time`.

  Resolves this browser's connection specifically. `wait_for_subscription/5`
  counts every connection in the registry, so another one on the same channel
  can satisfy it before this session's binding exists: another tab of the same
  test, a stream that is being replaced, or a tab of a test running beside it.
  """
  def wait_for_own_subscription(session, channel, cid \\ nil, start_time \\ nil) do
    start_time = start_time || current_time()
    entry = registry_entry(session)

    cond do
      entry != nil and receiving?(entry, channel, cid) ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for this session's subscription on #{inspect(channel)} (cid: #{inspect(cid)})"

      true ->
        :timer.sleep(100)
        wait_for_own_subscription(session, channel, cid, start_time)
    end
  end

  @doc """
  Blocks until at least `count` (default 1) `SubscriptionRegistry` connections
  hold a binding on `channel` - or, when `cid` is given, a `{channel, cid}`
  binding specifically - then returns the `session` so the helper can be piped.
  Raises if the count is not reached within `@max_wait_time`.

  Gate any broadcast whose recipients a test asserts on: subscriptions register
  asynchronously after the page mounts (handshake POST + SSE attach), and
  `Phoenix.PubSub` is fire-and-forget, so a broadcast that fires first reaches
  no one - a missed delivery, or a refute that passes vacuously because the
  asserted-on session was never there. Pass `count` > 1 to require *every*
  participating connection in a multi-session test. Pass a `cid` when several
  bindings share one connection (e.g. multiple components on one page), where a
  connection count can't tell whether a specific cid is bound.

  A connection counts once its SSE process can receive broadcasts on `channel`,
  not merely once the registry records the binding. Every connection in the
  registry counts, also a stream that is being replaced or a tab of a test
  running beside this one, so a test that needs one session's own connection
  gates with `wait_for_own_subscription/4` instead.
  """
  def wait_for_subscription(session, channel, count \\ 1, cid \\ nil, start_time \\ nil) do
    start_time = start_time || current_time()

    # Registered AND listening, because they happen apart: the registry writes the binding and
    # then tells the connection to join the channel's PubSub topic, so between the two a
    # broadcast reaches nobody. The binding is what a test can see - the topic membership is what
    # delivery needs - and gating on the first alone is how a broadcast fired "after the
    # subscription" still misses.
    cond do
      subscription_count(channel, cid) >= count and listener_count(channel, cid) >= count ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for #{count} subscription(s) on #{inspect(channel)} (cid: #{inspect(cid)})"

      true ->
        :timer.sleep(100)
        wait_for_subscription(session, channel, count, cid, start_time)
    end
  end

  @doc """
  Blocks until the document `mark_document/1` marked has been replaced with a new one, then
  returns the `session`. Raises if that does not happen within `@max_wait_time`.
  """
  def wait_for_unmarked_document(session, start_time \\ nil) do
    start_time = start_time || current_time()

    cond do
      script_result(session, "return globalThis.__hologramMarkedDocument !== true;") ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for the browser to load a new document"

      true ->
        :timer.sleep(100)
        wait_for_unmarked_document(session, start_time)
    end
  end

  @doc """
  Blocks until the `session`'s own SSE process records `user_id`, then returns
  the `session`. Gates on a handler-driven identity change (login or logout)
  having propagated to the connection before its effects are asserted - e.g.
  before broadcasting to check whether a binding was kept or dropped. A `nil`
  `user_id` matches only a connection with nobody logged in, not a missing one.
  Raises if the value does not appear within `@max_wait_time`.

  Resolves this browser's connection specifically, so another tab of the same
  session lingering in the registry does not affect it. A departed tab's SSE
  process is only reaped once a write to its dead socket fails, which may not
  happen until the next heartbeat.
  """
  def wait_for_user_id(session, user_id, start_time \\ nil) do
    start_time = start_time || current_time()

    # Compares the entry itself, since current_user_id/1 answers nil for a missing one too.
    cond do
      match?(%{user_id: ^user_id}, registry_entry(session)) ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for connection user_id #{inspect(user_id)}"

      true ->
        :timer.sleep(100)
        wait_for_user_id(session, user_id, start_time)
    end
  end

  @doc """
  Records what the element the given CSS selector picks shows, now and each time it changes, as the
  text of its paragraphs, then returns the `session`. A render patches the page in one go, so what
  is recorded is what each render left.
  """
  @spec watch_shown(Wallaby.Session.t(), String.t()) :: Wallaby.Session.t()
  def watch_shown(session, css_selector) do
    script = """
    const selector = arguments[0];

    // A render can replace the element, so it's looked up anew each time.
    const readShown = () => {
      const lines = document.querySelector(selector)?.querySelectorAll("p") ?? [];

      return [...lines].map((line) => line.textContent.replace(/\\s+/g, " ").trim());
    };

    const shown = [readShown()];
    globalThis.__shown = shown;

    const record = () => {
      const now = readShown();

      if (JSON.stringify(now) !== JSON.stringify(shown.at(-1))) {
        shown.push(now);
      }
    };

    new MutationObserver(record).observe(document, {
      characterData: true,
      childList: true,
      subtree: true,
    });
    """

    Browser.execute_script(session, script, [css_selector])
  end

  @doc """
  Cuts the stream, runs the given function once the browser noticed, waits until the stream is back,
  then returns the `session`. The handshakes this page sends are held until the function is done, so
  the stream can't come back before.
  """
  @spec while_disconnected(Wallaby.Session.t(), (-> any)) :: Wallaby.Session.t()
  def while_disconnected(session, fun) do
    hold_handshakes(session)

    try do
      session
      |> current_instance_id()
      |> simulate_sse_disconnect()

      await_script(session, "return globalThis.Hologram?.['sseConnected?'] === false;")

      fun.()
    after
      Browser.execute_script(session, "globalThis.__releaseHandshakes();")
    end

    await_script(session, "return globalThis.Hologram?.['sseConnected?'];")
  end

  @doc """
  What the server kept of one browser's batches - the number and the status of each - scoped to
  the replica that sent them and ordered by number.
  """
  @spec write_batch_rows(String.t()) :: [%{seq: non_neg_integer, status: String.t() | nil}]
  def write_batch_rows(replica_id) do
    statement = """
    SELECT "seq", "status" FROM "hologram_system"."write_batch"
    WHERE "replica_id" = $1 ORDER BY "seq"
    """

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [Codec.encode(replica_id, :uuid)])

    Enum.map(rows, fn [seq, status] -> %{seq: seq, status: status} end)
  end

  defp apply_at(query, elements) do
    case {Query.at_number(query), length(elements)} do
      {:all, _count} -> {:ok, elements}
      {n, count} when n < count -> {:ok, [Enum.at(elements, n)]}
      {_n, _count} -> {:error, {:not_found, elements}}
    end
  end

  # The handle a window.open() produced, which the browser reports when it feels like it - so this
  # waits for a handle that was not there before rather than assuming the last one is new.
  defp await_new_tab(session, known, start_time \\ nil) do
    start_time = start_time || current_time()

    opened =
      session
      |> Browser.window_handles()
      |> Enum.find(&(!MapSet.member?(known, &1)))

    cond do
      opened ->
        opened

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError, "Timed out waiting for a new tab to open"

      true ->
        Process.sleep(50)
        await_new_tab(session, known, start_time)
    end
  end

  defp bound?(entry, channel, cid) do
    Enum.any?(entry.bindings, fn {{ch, c}, _user_id} ->
      ch == channel and (is_nil(cid) or c == cid)
    end)
  end

  # The file the bundle at the given URL is served from, in the dir the compiler writes the bundles
  # to.
  defp bundle_file_path(bundle_url) do
    Path.join(Reflection.bundles_dir(), Path.basename(bundle_url))
  end

  defp connection?(instance_id) do
    :ets.member(SubscriptionRegistry.ets_table_name(), instance_id)
  end

  defp current_time do
    :erlang.monotonic_time(:milli_seconds)
  end

  # The newest change is read once, by the caller: read again on every round, the wait would chase
  # whatever is written meanwhile. The edge is nil until the server's first read.
  # The edge is the place of the last entry the server read up to, which moves past an entry only
  # once every save holding a lower serial has ended.
  defp do_await_local_place_past_log(session, newest_seq, start_time) do
    place = script_result(session, @place_script)

    cond do
      place_seq(place) >= newest_seq ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for the browser to hold a place at or past operations log " <>
                "entry #{newest_seq}, it holds #{inspect(place)}"

      true ->
        :timer.sleep(50)
        do_await_local_place_past_log(session, newest_seq, start_time)
    end
  end

  defp do_await_log_settled(newest_seq, start_time) do
    read_edge = ReadEdge.get(Instance.current!().read_edge)

    cond do
      match?(
        {{seq, _transaction_id, _server_written_at}, _sync_tokens_digest} when seq >= newest_seq,
        read_edge
      ) ->
        :ok

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for the server to read the operations log through entry " <>
                "#{newest_seq}, it has read up to #{inspect(read_edge)} - a Hologram save " <>
                "holding a lower serial is still open, or the server's reads are failing"

      true ->
        :timer.sleep(50)
        do_await_log_settled(newest_seq, start_time)
    end
  end

  defp do_execute_query_once(%{driver: driver} = parent, query) do
    with {:ok, %Query{} = query} <- Query.validate(query),
         compiled_query <- Query.compile(query),
         {:ok, elements} <- driver.find_elements(parent, compiled_query),
         {:ok, elements} <- filter_by_visibility(query, elements),
         {:ok, elements} <- filter_by_text(query, elements),
         {:ok, elements} <- filter_by_selected(query, elements),
         {:ok, elements} <- validate_count(query, elements),
         {:ok, elements} <- apply_at(query, elements) do
      {:ok, %Query{query | result: elements}}
    end
  rescue
    StaleReferenceError ->
      {:error, :stale_reference}
  end

  defp filter_by_selected(query, elements) do
    case Query.selected?(query) do
      :any -> {:ok, elements}
      true -> {:ok, Enum.filter(elements, &Element.selected?(&1))}
      false -> {:ok, Enum.reject(elements, &Element.selected?(&1))}
    end
  end

  defp filter_by_text(query, elements) do
    text = Query.inner_text(query)

    if text do
      {:ok, Enum.filter(elements, &text_matches?(&1, text))}
    else
      {:ok, elements}
    end
  end

  defp filter_by_visibility(query, elements) do
    case Query.visible?(query) do
      :any -> {:ok, elements}
      true -> {:ok, Enum.filter(elements, &Element.visible?(&1))}
      false -> {:ok, Enum.reject(elements, &Element.visible?(&1))}
    end
  end

  # The pids on the channel's PubSub topic. phoenix_pubsub's subscribe is Registry.register on
  # the registry named by the pubsub, so membership is readable - an implementation detail,
  # pinned by the lockfile, and no deeper a peek than reading the SubscriptionRegistry's own
  # table beside it.
  defp channel_listeners(channel) do
    topic = Realtime.channel_topic(channel)

    Hologram.PubSub
    |> Registry.lookup(topic)
    |> MapSet.new(fn {pid, _value} -> pid end)
  end

  defp has_subscription?(channel, cid) do
    SubscriptionRegistry.ets_table_name()
    |> :ets.tab2list()
    |> Enum.any?(fn {_instance_id, entry} -> bound?(entry, channel, cid) end)
  end

  defp hold_handshakes(session) do
    script = """
    const originalFetch = globalThis.fetch;

    const released = new Promise((resolve) => {
      globalThis.__releaseHandshakes = resolve;
    });

    globalThis.fetch = async (...args) => {
      if (args[0] === "/hologram/sse/handshake") {
        await released;
      }

      return originalFetch(...args);
    };
    """

    Browser.execute_script(session, script)
  end

  # Whether the connection holds the binding and its SSE process has subscribed to
  # the channel's PubSub topic. The registry records a binding before the SSE
  # process subscribes, which it does only when it handles the `{:sub, channel}`
  # message the registry sends it, and a broadcast in between reaches no one.
  defp receiving?(entry, channel, cid) do
    bound?(entry, channel, cid) and
      Realtime.channel_topic(channel) in Registry.keys(Hologram.PubSub, entry.sse_pid)
  end

  # How many of the connections holding the binding are actually ON the channel's topic.
  defp listener_count(channel, cid) do
    listening = channel_listeners(channel)

    SubscriptionRegistry.ets_table_name()
    |> :ets.tab2list()
    |> Enum.count(fn {_instance_id, entry} ->
      MapSet.member?(listening, entry.sse_pid) and
        Enum.any?(entry.bindings, fn {{ch, c}, _user_id} ->
          ch == channel and (is_nil(cid) or c == cid)
        end)
    end)
  end

  # Whether any live connection is still on the channel's topic. Checked against the
  # connections rather than against binding-holders, because it gates the state where the
  # BINDINGS are already gone and only the membership lags.
  defp sse_listening?(channel) do
    listening = channel_listeners(channel)

    SubscriptionRegistry.ets_table_name()
    |> :ets.tab2list()
    |> Enum.any?(fn {_instance_id, entry} -> MapSet.member?(listening, entry.sse_pid) end)
  end

  # The seq of the operations log's newest entry, or nil when the log is empty.
  defp newest_log_seq do
    statement = """
    SELECT "seq"
    FROM "#{Mapper.system_schema()}"."oplog"
    ORDER BY "seq" DESC
    LIMIT 1
    """

    case Connection.query(statement, []) do
      {:ok, %{rows: [[newest_seq]]}} -> newest_seq
      {:ok, %{rows: []}} -> nil
    end
  end

  # The file the page's bundle with the given digest is served from, in the dir the compiler writes
  # the bundles to.
  defp page_bundle_file_path(page_module, digest) do
    bundle_file_name =
      page_module
      |> RouterHelpers.page_bundle_path(digest)
      |> Path.basename()

    Path.join(Reflection.bundles_dir(), bundle_file_name)
  end

  # The seq of the place a cursor names, its first dot-separated segment, or -1 for no place yet,
  # as mid-fill.
  defp place_seq(nil), do: -1

  defp place_seq(cursor) do
    [seq | _rest] = String.split(cursor, ".")
    String.to_integer(seq)
  end

  # How many lazy queries a sync session has open, or nothing for one that dies before it is asked
  # or is too busy to answer.
  defp open_query_count(pid) do
    map_size(:sys.get_state(pid, 100).queries)
  catch
    :exit, _reason -> nil
  end

  # credo:disable-for-lines:9 Credo.Check.Refactor.IoPuts
  defp registry_entry(session) do
    instance_id = current_instance_id(session)

    case :ets.lookup(SubscriptionRegistry.ets_table_name(), instance_id) do
      [{^instance_id, entry}] -> entry
      [] -> nil
    end
  end

  # Waits like await_log_settled/0 the first time the test passes the key, and does nothing after.
  # The keys passed are kept in the test process's dictionary, fresh for each test.
  defp settle_log_once(key) do
    settled = Process.get({__MODULE__, :settled_log_keys}, MapSet.new())

    if MapSet.member?(settled, key) do
      :ok
    else
      Process.put({__MODULE__, :settled_log_keys}, MapSet.put(settled, key))

      case newest_log_seq() do
        nil -> :ok
        newest_seq -> do_await_log_settled(newest_seq, current_time())
      end
    end
  end

  # Only a new document's own scripts run before what it loads, so this goes through the browser's
  # DevTools rather than the page.
  defp run_on_load(session, script) do
    {:ok, _response} =
      HTTPClient.request(:post, session.session_url <> "/goog/cdp/execute", %{
        cmd: "Page.addScriptToEvaluateOnNewDocument",
        params: %{source: script}
      })

    session
  end

  # The sorted ids of the rows of the given entity type in this browser's stored database.
  defp stored_row_ids(session, entity_type) do
    script = """
    return indexedDB.databases().then((databases) => new Promise((resolve, reject) => {
      const name = databases
        .map((database) => database.name)
        .find((name) => name.startsWith("hologram."));

      const opening = indexedDB.open(name);

      opening.onerror = () => reject(opening.error);

      opening.onsuccess = () => {
        const db = opening.result;

        const reading = db
          .transaction("entities")
          .objectStore("entities")
          .getAllKeys();

        reading.onerror = () => reject(reading.error);

        reading.onsuccess = () => {
          db.close();

          const ids = reading.result
            .filter(([type]) => type === "#{inspect(entity_type)}")
            .map(([_type, id]) => id);

          resolve(ids.sort());
        };
      };
    }));
    """

    script_result(session, script)
  end

  defp subscription_count(channel, cid) do
    SubscriptionRegistry.ets_table_name()
    |> :ets.tab2list()
    |> Enum.count(fn {_instance_id, entry} -> receiving?(entry, channel, cid) end)
  end

  defp text_matches?(%Element{driver: driver} = element, text) do
    case driver.text(element) do
      {:ok, element_text} -> element_text =~ ~r/#{Regex.escape(text)}/
      {:error, _reason} -> false
    end
  end

  defp sync_sessions(replica_id) do
    Enum.filter(Process.list(), &(sync_session_replica_id(&1) == replica_id))
  end

  # The replica a sync session is serving, or nothing for any other process - including a session
  # whose client presented no identity, and one that dies between being listed and being asked.
  defp sync_session_replica_id(pid) do
    with {:dictionary, dictionary} <- Process.info(pid, :dictionary),
         @sync_session_initial_call <- dictionary[:"$initial_call"] do
      :sys.get_state(pid, 100).replica_id
    else
      _no_session -> nil
    end
  catch
    :exit, _reason -> nil
  end

  defp timed_out?(start_time) do
    current_time() - start_time > @max_wait_time
  end

  defp validate_count(query, elements) do
    if Query.matches_count?(query, Enum.count(elements)) do
      {:ok, elements}
    else
      {:error, {:not_found, elements}}
    end
  end

  defp wait_for_js_error(session, start_time \\ nil) do
    start_time = start_time || current_time()

    Browser.execute_script(session, "1 + 1")

    if !timed_out?(start_time) do
      :timer.sleep(100)
      wait_for_js_error(session, start_time)
    end
  end

  defp element_text(session, element_id) do
    script_result(
      session,
      "return document.getElementById('#{element_id}')?.textContent ?? null;"
    )
  end

  defp wait_for_mounted_page(session, page_module, path, start_time \\ nil) do
    start_time = start_time || current_time()

    current_path = Browser.current_path(session)
    mounted_page = script_result(session, @mounted_page_script)

    cond do
      current_path == path and mounted_page == inspect(page_module) ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for #{inspect(page_module)} mounted at #{path}, " <>
                "mounted #{inspect(mounted_page)} at #{current_path}"

      true ->
        :timer.sleep(100)
        wait_for_mounted_page(session, page_module, path, start_time)
    end
  end
end
