defmodule Hologram.Sync.Lens.ForDigestTest do
  # async: false - the lens keeps what it read in persistent terms, shared by the whole node.
  use Hologram.Test.FixtureDatabaseCase, async: false

  alias Hologram.DB.Connection
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Migrator
  alias Hologram.Realtime.SSE
  alias Hologram.Sync.Lens

  setup do
    Lens.reset_cache()
    on_exit(&Lens.reset_cache/0)

    :ok
  end

  # The keys of the answers kept for good - an answer not kept is shared for a moment, as
  # `{:recent, until, outcome}`, with whoever asks for it, unless it was worked out across a model
  # change.
  defp kept_keys do
    for {key, value} <- :persistent_term.get(),
        is_tuple(key) and tuple_size(key) > 1 and elem(key, 0) in [History, Lens],
        not match?({:recent, _until, _outcome}, value),
        do: key
  end

  # Records a migration as applied, and returns the digest of the data model it produces.
  defp record_migration do
    ops = [%{op: :create_entity_type, entity_type: MyApp.Task, line: 4}]
    model = Model.fold(Model.empty(), ops)

    Migrator.record_applied(
      %{version: "20260101000000000", ops: ops},
      DateTime.utc_now(),
      "0.5.0",
      model
    )

    Model.digest(model)
  end

  # The suite's release holds no migration, so its files fold to an empty model, not the suite's:
  # what a dev node between a model edit and the migration generated for it looks like. A tab is
  # placed only along a history that leads to the running model, and nothing is kept, since
  # generating the migration changes the files without changing the model.
  test "serves nothing and keeps nothing while the release's files fold to another model" do
    data_model_digest = record_migration()

    assert Lens.for_digest(data_model_digest) == :error
    assert Lens.for_digest("made-up") == :error
    assert kept_keys() == []
  end

  test "shares an answer not kept for a moment, then works it out again" do
    key = {History, :history, Model.digest()}

    assert Lens.for_digest("h1") == :error
    assert {:recent, _until, {:value, :error}} = :persistent_term.get(key)

    # Asked again within the moment, the shared answer is the one given. The moment is set far
    # ahead, so a pause between the two asks can't end it.
    far_ahead = System.monotonic_time(:millisecond) + 60_000
    :persistent_term.put(key, {:recent, far_ahead, {:value, :shared}})

    assert Lens.for_digest("h1") == :shared
    assert {:recent, ^far_ahead, _outcome} = :persistent_term.get(key)

    # Once the moment is over, it is worked out again.
    past = System.monotonic_time(:millisecond) - 1_000
    :persistent_term.put(key, {:recent, past, {:value, :error}})

    assert Lens.for_digest("h1") == :error
    assert {:recent, later, {:value, :error}} = :persistent_term.get(key)
    assert later > past
  end

  # An old tab is answered by its stream's process, whose heap is capped, and reading a history
  # lists every module of the release.
  test "answers a stream running under the heap cap" do
    data_model_digest = record_migration()

    test_pid = self()

    {stream, ref} =
      spawn_monitor(fn ->
        Process.put(:"$callers", [test_pid])
        :ok = SSE.configure_backpressure_safety_net()

        send(test_pid, {:answer, Lens.for_digest(data_model_digest)})
      end)

    assert_receive {:DOWN, ^ref, :process, ^stream, reason}, 5_000
    assert reason == :normal
    assert_received {:answer, :error}
  end

  # The stream ends and the browser greets again - told it can't be served, it would never expect
  # sync from this page.
  test "raises a read of the migration table the database fails" do
    {:ok, _result} =
      Connection.query(~s(ALTER TABLE "hologram_system"."migration" RENAME TO "migration_away"))

    assert_raise Postgrex.Error, fn -> Lens.for_digest("h1") end
  end

  test "drops the history it read on a reset" do
    :persistent_term.put({History, :history, Model.digest()}, {:ok, %{}})

    Lens.reset_cache()

    assert :persistent_term.get({History, :history, Model.digest()}, nil) == nil
  end
end
