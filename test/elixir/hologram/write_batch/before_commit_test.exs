defmodule Hologram.WriteBatch.BeforeCommitTest do
  # The :__write_batch_before_commit__ seam a test sets to join each landing batch's commit to a
  # history of its own.
  #
  # async: false - the seam is app env, which every module sees. The hook still acts only on its
  # own batch, by its replica, so a batch some other module sends meanwhile passes it by.
  use Hologram.Test.FixtureDatabaseCase, async: false

  alias Hologram.DB.EntityOperations
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Server
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.WriteBatch.Module2, as: WriteBatchModule2
  alias Hologram.WriteBatch
  alias Hologram.WriteBatch.Envelope

  defp envelope(writes) do
    %{
      "batch_id" => Entity.generate_id(),
      "instance_id" => "i1",
      "replica_id" => UUID.uuid4(),
      "data_model_digest" => Model.digest(),
      "seq" => 1,
      "writes" => writes
    }
  end

  # Reports each call for the given replica's batches to the test, with whether the row of the
  # given id is there to read at that moment.
  defp install_hook(replica_id, id) do
    test_pid = self()

    Application.put_env(:hologram, :__write_batch_before_commit__, fn
      %Envelope{replica_id: ^replica_id} = envelope ->
        send(test_pid, {:before_commit, envelope, EntityOperations.get(WriteBatchModule2, id)})

      _other_batch ->
        :ok
    end)

    on_exit(fn -> Application.delete_env(:hologram, :__write_batch_before_commit__) end)
  end

  defp public_write(id) do
    %{
      "op" => "create",
      "entity_type" => inspect(WriteBatchModule2),
      "entity_id" => id,
      "new_data" => %{"public" => true},
      "stamp" => System.os_time(:microsecond)
    }
  end

  defp server, do: %Server{user_id: nil}

  test "calls the hook once with the envelope, while the batch's rows are there to read" do
    id = Entity.generate_id()
    batch = envelope([public_write(id)])
    install_hook(batch["replica_id"], id)

    assert {:ok, %{"status" => "confirmed"}} = WriteBatch.run(batch, server())

    assert_received {:before_commit, envelope, row}

    assert %Envelope{batch_id: batch_id, replica_id: replica_id, seq: 1} = envelope
    assert batch_id == batch["batch_id"]
    assert replica_id == batch["replica_id"]
    assert [%{entity_id: ^id}] = envelope.writes

    assert %WriteBatchModule2{public: true} = row

    refute_received {:before_commit, _envelope, _row}
  end

  test "doesn't call the hook for a refused batch" do
    write = %{
      "op" => "update",
      "entity_type" => inspect(Module2),
      "entity_id" => Entity.generate_id(),
      "new_data" => %{"c" => "x"},
      "base_revisions" => nil,
      "stamp" => System.os_time(:microsecond)
    }

    batch = envelope([write])
    install_hook(batch["replica_id"], write["entity_id"])

    assert {:ok, %{"status" => "rejected"}} = WriteBatch.run(batch, server())

    refute_received {:before_commit, _envelope, _row}
  end

  test "doesn't call the hook for a resend answered from the record" do
    id = Entity.generate_id()
    batch = envelope([public_write(id)])
    install_hook(batch["replica_id"], id)

    assert {:ok, %{"status" => "confirmed"} = answer} = WriteBatch.run(batch, server())
    assert_received {:before_commit, _envelope, _row}

    assert WriteBatch.run(batch, server()) == {:ok, answer}

    refute_received {:before_commit, _envelope, _row}
  end
end
