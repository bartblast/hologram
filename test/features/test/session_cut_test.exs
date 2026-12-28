defmodule HologramFeatureTests.SessionCutTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.DB
  alias Hologram.Sync.Sessions
  alias HologramFeatureTests.ActionWritesPage
  alias HologramFeatureTests.Entities.Todo

  # Polls until the test's database has exactly one sync session other than the given one, and
  # returns it. A cut session leaves the list when it ends, and the one after it joins once the
  # browser is back.
  defp await_one_session(other_than \\ nil, attempts_left \\ 100)

  defp await_one_session(other_than, 0) do
    flunk(
      "the database never had exactly one sync session other than #{inspect(other_than)}, " <>
        "it has #{inspect(Sessions.list())}"
    )
  end

  defp await_one_session(other_than, attempts_left) do
    case Enum.map(Sessions.list(), &elem(&1, 0)) do
      [pid] when pid != other_than ->
        pid

      _none_or_more ->
        Process.sleep(50)
        await_one_session(other_than, attempts_left - 1)
    end
  end

  # A session cuts itself when it can't go on serving its client: the log can't tell the client
  # what it missed, or the client took nothing for too long. Neither is a crash, so the session
  # stops with a shutdown reason, which logs nothing - and its stream must still end, or the
  # browser would sit on a stream nothing writes to. The features app runs Bandit over HTTP/1,
  # where the stream traps exits and halts on the session's exit message.
  #
  # The reason given is a bare one, as the session's own cuts give it, so the wrap into a shutdown
  # is what this reads.
  #
  # The log holds what every process of the node logs, other running tests' included, so each entry
  # is captured with the pid that logged it, and only the session's and its stream's are looked for.
  feature "ends a cut session's stream quietly, and the browser comes back to a new one", %{
    session: session
  } do
    %{title: "alpha"}
    |> Todo.new()
    |> DB.create!()

    session =
      session
      |> visit(ActionWritesPage)
      |> assert_text(css("#todos"), "alpha 0")
      |> await_local_fill()
      |> mark_this_page_load()

    cut_session = await_one_session()

    stream =
      session
      |> current_instance_id()
      |> await_live_sse_pid()

    session_ref = Process.monitor(cut_session)
    stream_ref = Process.monitor(stream)

    {reason, log} =
      ExUnit.CaptureLog.with_log([format: "$metadata$message\n", metadata: [:pid]], fn ->
        :ok = Sessions.cut_all(:client_stalled)

        assert_receive {:DOWN, ^session_ref, :process, ^cut_session, reason}, 1_000
        assert_receive {:DOWN, ^stream_ref, :process, ^stream, _stream_reason}, 1_000

        reason
      end)

    for pid <- [cut_session, stream] do
      refute log =~ "pid=#{:erlang.pid_to_list(pid)}"
    end

    assert reason == {:shutdown, :client_stalled}

    await_one_session(cut_session)

    %{title: "beta"}
    |> Todo.new()
    |> DB.create!()

    session
    |> assert_text(css("#todos"), "beta 0")
    |> assert_same_page_load()
  end
end
