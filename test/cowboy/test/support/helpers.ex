defmodule HologramCowboyTests.Helpers do
  import ExUnit.Assertions

  alias Hologram.Assets.ChunkRegistry
  alias Hologram.Realtime
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Router.Helpers, as: RouterHelpers
  alias Wallaby.Browser

  @max_wait_time Application.compile_env(:wallaby, :max_wait_time, 3_000)

  @doc """
  Asserts that the browser fetched the regex compiler's script for this document, then returns
  the `session`.
  """
  def assert_regex_compiler(session) do
    assert regex_script_fetched?(session, :regex_compiler)
    session
  end

  @doc """
  Asserts that the browser fetched the regex engine's script for this document, then returns
  the `session`.
  """
  def assert_regex_engine(session) do
    assert regex_script_fetched?(session, :regex_engine)
    session
  end

  @doc """
  Asserts that the browser didn't fetch the regex compiler's script for this document, then returns
  the `session`.
  """
  def refute_regex_compiler(session) do
    refute regex_script_fetched?(session, :regex_compiler)
    session
  end

  @doc """
  Asserts that the browser didn't fetch the regex engine's script for this document, then returns
  the `session`.
  """
  def refute_regex_engine(session) do
    refute regex_script_fetched?(session, :regex_engine)
    session
  end

  @doc """
  Blocks until at least `count` (default 1) `SubscriptionRegistry` connections
  hold a binding on `channel`, then returns the `session` so the helper can be
  piped. Raises if the count is not reached within `@max_wait_time`.

  Gate any broadcast whose recipients a test asserts on: subscriptions register
  asynchronously after the page mounts (handshake POST + SSE attach), and
  `Phoenix.PubSub` is fire-and-forget, so a broadcast that fires first reaches
  no one. Pass `count` > 1 to require every participating connection in a
  multi-session test.

  A connection counts once its SSE process can receive broadcasts on `channel`,
  not merely once the registry records the binding.
  """
  def wait_for_subscription(session, channel, count \\ 1, start_time \\ nil) do
    start_time = start_time || current_time()

    cond do
      subscription_count(channel) >= count ->
        session

      timed_out?(start_time) ->
        raise Wallaby.ExpectationNotMetError,
              "Timed out waiting for #{count} subscription(s) on #{inspect(channel)}"

      true ->
        :timer.sleep(100)
        wait_for_subscription(session, channel, count, start_time)
    end
  end

  defp current_time do
    :erlang.monotonic_time(:milli_seconds)
  end

  # Whether the connection holds a binding on the channel and its SSE process has
  # subscribed to the channel's PubSub topic. The registry records a binding before
  # the SSE process subscribes, which it does only when it handles the
  # `{:sub, channel}` message the registry sends it, and a broadcast in between
  # reaches no one.
  defp receiving?(entry, channel) do
    Enum.any?(entry.bindings, fn {{ch, _cid}, _user_id} -> ch == channel end) and
      Realtime.channel_topic(channel) in Registry.keys(Hologram.PubSub, entry.sse_pid)
  end

  # The chunk registry holds each regex script's chunk under the script's name. Asserting on the match
  # makes a build without the script fail, instead of having every page pass for one that doesn't load
  # it.
  #
  # The browser's list of fetched files is read, and not the document's script elements, since the
  # client takes the ones the server rendered out of the document before the first mount.
  defp regex_script_fetched?(session, script) do
    [digest] = ChunkRegistry.lookup_type(script)
    test_pid = self()

    Browser.execute_script(
      session,
      "return performance.getEntriesByType('resource').map((entry) => new URL(entry.name).pathname);",
      [],
      &send(test_pid, {:fetched_paths, &1})
    )

    assert_received {:fetched_paths, fetched_paths}

    RouterHelpers.chunk_bundle_path(digest) in fetched_paths
  end

  defp subscription_count(channel) do
    SubscriptionRegistry.ets_table_name()
    |> :ets.tab2list()
    |> Enum.count(fn {_instance_id, entry} -> receiving?(entry, channel) end)
  end

  defp timed_out?(start_time) do
    current_time() - start_time > @max_wait_time
  end
end
