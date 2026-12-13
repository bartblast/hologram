defmodule Hologram.WriteBatch.RecordTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.WriteBatch.Record

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.Entity
  alias Hologram.Runtime.Serializer
  alias Hologram.Test.Fixtures.WriteBatch.Module14
  alias Hologram.Test.Fixtures.WriteBatch.Module15

  @answer %{
    "rejection_reason" => ~s'[4,"aentity_not_found"]',
    "rejection_write_index" => 0,
    "status" => "rejected"
  }
  @confirmed %{"overridden_values" => %{}, "replacement_values" => %{}, "status" => "confirmed"}
  @digest "0123456789abcdef0123456789abcdef"
  @other_replica_id "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e10"
  @replica_id "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f"
  @translation %{"names" => %{"0" => %{"phase" => "stage"}}, "positions" => [0]}
  @writes [%{"new_data" => %{"a" => 1}, "op" => "create"}]

  defp claim(replica_id, seq, opts \\ []) do
    batch_id = Keyword.get(opts, :batch_id, Entity.generate_id())
    actor_id = Keyword.get(opts, :actor_id)

    Connection.transaction(fn -> claim!(replica_id, seq, batch_id, actor_id, @digest) end)
  end

  defp confirmed(replica_id, seq) do
    Connection.transaction(fn ->
      claim!(replica_id, seq, Entity.generate_id(), nil, @digest)
      complete!(replica_id, seq, @confirmed)
    end)
  end

  defp confirmed_dropping(replica_id, seq, dropped_deletes) do
    Connection.transaction(fn ->
      claim!(replica_id, seq, Entity.generate_id(), nil, @digest)
      complete!(replica_id, seq, @confirmed, nil, dropped_deletes)
    end)
  end

  # Refuses a batch of an id of its own, under the model every other one here is built against.
  defp refuse(replica_id, seq, actor_id, opts \\ []) do
    batch_id = Keyword.get(opts, :batch_id, Entity.generate_id())
    writes = Keyword.get(opts, :writes, @writes)
    answer = Keyword.get(opts, :answer, @answer)

    refuse!(replica_id, seq, batch_id, actor_id, @digest, writes, answer)
  end

  # The rows as the table holds them, under its own column names, with the ids as text.
  defp rows do
    statement = """
    SELECT * FROM "hologram_system"."write_batch"
    ORDER BY "replica_id", "seq"
    """

    {:ok, %Postgrex.Result{columns: columns, rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn row ->
      columns
      |> Enum.zip(row)
      |> Map.new(fn {name, value} -> {String.to_existing_atom(name), value} end)
      |> Map.update!(:actor_id, &Codec.decode(&1, :id))
      |> Map.update!(:id, &Codec.decode(&1, :id))
      |> Map.update!(:replica_id, &Codec.decode(&1, :uuid))
    end)
  end

  # Moves the time of every record back, so a later one shows.
  defp set_back_processed_at do
    {:ok, _result} =
      Connection.query(
        ~s(UPDATE "hologram_system"."write_batch" SET "processed_at" = '2020-01-01 00:00:00+00')
      )
  end

  describe "claim!/5" do
    test "claims the record for a batch, with no answer yet" do
      batch_id = Entity.generate_id()
      before = DateTime.utc_now(:microsecond)

      assert claim(@replica_id, 1, batch_id: batch_id) == {:ok, :ok}

      assert [row] = rows()

      assert Map.delete(row, :processed_at) == %{
               actor_id: nil,
               dropped_deletes: nil,
               data_model_digest: Base.decode16!(@digest, case: :lower),
               id: batch_id,
               overridden_values: nil,
               rejected_writes: nil,
               rejection_reason: nil,
               rejection_write_index: nil,
               replacement_values: nil,
               replica_id: @replica_id,
               seq: 1,
               status: nil,
               translation: nil,
               untranslated_values: nil
             }

      assert DateTime.compare(row.processed_at, before) in [:eq, :gt]
    end

    test "records the user who sent the batch" do
      user_id = Entity.generate_id()

      claim(@replica_id, 1, actor_id: user_id)

      assert [%{actor_id: ^user_id}] = rows()
    end

    test "records the batch's own id" do
      batch_id = Entity.generate_id()

      claim(@replica_id, 1, batch_id: batch_id)

      assert [%{id: ^batch_id}] = rows()
    end

    test "claims each sequence number of one replica on its own" do
      claim(@replica_id, 1)
      claim(@replica_id, 2)

      assert Enum.map(rows(), & &1.seq) == [1, 2]
    end

    test "claims one sequence number for each replica on its own" do
      claim(@replica_id, 1)
      claim(@other_replica_id, 1)

      assert Enum.map(rows(), & &1.replica_id) == [@replica_id, @other_replica_id]
    end

    test "rolls the transaction back with :duplicate when only the batch id is already recorded" do
      batch_id = Entity.generate_id()

      claim(@replica_id, 1, batch_id: batch_id)

      assert claim(@other_replica_id, 2, batch_id: batch_id) == {:error, :duplicate}

      assert [%{replica_id: @replica_id, seq: 1}] = rows()
    end

    test "rolls the transaction back with :duplicate when the replica's number is already recorded" do
      claim(@replica_id, 1)

      assert claim(@replica_id, 1) == {:error, :duplicate}

      assert length(rows()) == 1
    end
  end

  describe "complete!/5" do
    test "records each part of the answer and the translation in a column of its own" do
      claim(@replica_id, 1)

      answer = %{
        "overridden_values" => %{"0" => %{"a" => 1}},
        "replacement_values" => %{"0" => %{"a" => 2}},
        "status" => "confirmed",
        "untranslated_values" => %{"0" => %{"b" => 3}}
      }

      assert complete!(@replica_id, 1, answer, @translation) == :ok

      assert [
               %{
                 overridden_values: %{"0" => %{"a" => 1}},
                 rejected_writes: nil,
                 rejection_reason: nil,
                 rejection_write_index: nil,
                 replacement_values: %{"0" => %{"a" => 2}},
                 status: "confirmed",
                 translation: @translation,
                 untranslated_values: %{"0" => %{"b" => 3}}
               }
             ] = rows()
    end

    test "records the deletes the batch dropped, each as its entity type and id" do
      claim(@replica_id, 1)
      project_id = Entity.generate_id()
      task_id = Entity.generate_id()

      assert complete!(@replica_id, 1, @confirmed, nil, [
               {Module15, task_id},
               {Module14, project_id}
             ]) == :ok

      assert [
               %{
                 dropped_deletes: [
                   ["Hologram.Test.Fixtures.WriteBatch.Module14", ^project_id],
                   ["Hologram.Test.Fixtures.WriteBatch.Module15", ^task_id]
                 ]
               }
             ] = rows()
    end

    test "records an empty map or list as NULL" do
      claim(@replica_id, 1)

      complete!(@replica_id, 1, Map.put(@confirmed, "untranslated_values", %{}), nil, [])

      assert [
               %{
                 dropped_deletes: nil,
                 overridden_values: nil,
                 replacement_values: nil,
                 status: "confirmed",
                 translation: nil,
                 untranslated_values: nil
               }
             ] = rows()
    end

    test "spells a NUL as U+FFFD in every JSON column" do
      claim(@replica_id, 1)

      values = %{"0" => %{"a\0b" => "c\0d"}}

      answer = %{
        "overridden_values" => values,
        "replacement_values" => values,
        "status" => "confirmed",
        "untranslated_values" => values
      }

      complete!(@replica_id, 1, answer, values)

      spelled = %{"0" => %{"a�b" => "c�d"}}

      assert [
               %{
                 overridden_values: ^spelled,
                 replacement_values: ^spelled,
                 translation: ^spelled,
                 untranslated_values: ^spelled
               }
             ] = rows()
    end

    test "records the time of the answer in place of the claim's" do
      claim(@replica_id, 1)
      set_back_processed_at()
      before = DateTime.utc_now(:microsecond)

      complete!(@replica_id, 1, @confirmed)

      assert [%{processed_at: processed_at}] = rows()
      assert DateTime.compare(processed_at, before) in [:eq, :gt]
    end

    test "answers only the batch it names" do
      claim(@replica_id, 1)
      claim(@replica_id, 2)

      complete!(@replica_id, 2, @confirmed)

      assert Enum.map(rows(), & &1.status) == [nil, "confirmed"]
    end

    test "takes only a confirmation" do
      claim(@replica_id, 1)

      assert_raise FunctionClauseError, fn -> complete!(@replica_id, 1, @answer) end
    end
  end

  describe "dropped_since/3" do
    test "returns nothing for no rows" do
      assert dropped_since([], @replica_id, {:time, ~U[2020-01-01 00:00:00.000000Z]}) == []
    end

    test "returns the given rows a batch of the replica dropped the delete of, in the given order" do
      project = {Module14, Entity.generate_id()}
      task_1 = {Module15, Entity.generate_id()}
      task_2 = {Module15, Entity.generate_id()}
      time = ~U[2020-01-01 00:00:00.000000Z]

      confirmed_dropping(@replica_id, 1, [task_1])
      confirmed_dropping(@replica_id, 2, [project])
      confirmed(@replica_id, 3)

      assert dropped_since([project, task_2, task_1], @replica_id, {:time, time}) == [
               project,
               task_1
             ]
    end

    test "leaves out a batch processed at or before the time" do
      task = {Module15, Entity.generate_id()}

      confirmed_dropping(@replica_id, 1, [task])
      set_back_processed_at()

      assert dropped_since([task], @replica_id, {:time, ~U[2020-01-01 00:00:00.000000Z]}) == []
    end

    test "leaves out another replica's batch" do
      task = {Module15, Entity.generate_id()}
      time = ~U[2020-01-01 00:00:00.000000Z]

      confirmed_dropping(@other_replica_id, 1, [task])

      assert dropped_since([task], @replica_id, {:time, time}) == []
    end

    test "leaves out a row of another type with the same id" do
      id = Entity.generate_id()
      time = ~U[2020-01-01 00:00:00.000000Z]

      confirmed_dropping(@replica_id, 1, [{Module14, id}])

      assert dropped_since([{Module15, id}], @replica_id, {:time, time}) == []
    end

    test "returns the given rows a batch of the replica numbered above the given number dropped the delete of" do
      project = {Module14, Entity.generate_id()}
      task = {Module15, Entity.generate_id()}

      confirmed_dropping(@replica_id, 2, [task])
      confirmed_dropping(@replica_id, 3, [project])

      assert dropped_since([project, task], @replica_id, {:seq, 2}) == [project]
    end

    test "leaves out a batch numbered at or below the given number" do
      task = {Module15, Entity.generate_id()}

      confirmed_dropping(@replica_id, 1, [task])
      confirmed_dropping(@replica_id, 2, [task])

      assert dropped_since([task], @replica_id, {:seq, 2}) == []
    end

    test "leaves out another replica's batch numbered above the given number" do
      task = {Module15, Entity.generate_id()}

      confirmed_dropping(@other_replica_id, 2, [task])

      assert dropped_since([task], @replica_id, {:seq, 1}) == []
    end
  end

  describe "find/3" do
    test "returns the sender and the answer the batch got" do
      batch_id = Entity.generate_id()
      user_id = Entity.generate_id()

      claim(@replica_id, 1, actor_id: user_id, batch_id: batch_id)
      complete!(@replica_id, 1, @confirmed)

      assert find(@replica_id, 1, batch_id) == %{
               actor_id: user_id,
               matched_by: :batch_id,
               replica_id: @replica_id,
               result: @confirmed,
               translation: nil
             }
    end

    test "returns an empty map for each part of the answer with nothing in it" do
      batch_id = Entity.generate_id()

      claim(@replica_id, 1, batch_id: batch_id)
      complete!(@replica_id, 1, %{"status" => "confirmed"})

      assert find(@replica_id, 1, batch_id).result == @confirmed
    end

    test "returns every part of the answer and the translation" do
      batch_id = Entity.generate_id()

      answer = %{
        "overridden_values" => %{"0" => %{"a" => 1}},
        "replacement_values" => %{"0" => %{"a" => 2}},
        "status" => "confirmed",
        "untranslated_values" => %{"0" => %{"b" => 3}}
      }

      claim(@replica_id, 1, batch_id: batch_id)
      complete!(@replica_id, 1, answer, @translation)

      assert %{result: ^answer, translation: @translation} = find(@replica_id, 1, batch_id)
    end

    test "returns nil for a batch with no record" do
      assert find(@replica_id, 1, Entity.generate_id()) == nil
    end

    test "returns no answer for a batch claimed but not answered" do
      batch_id = Entity.generate_id()

      claim(@replica_id, 1, batch_id: batch_id)

      assert find(@replica_id, 1, batch_id) == %{
               actor_id: nil,
               matched_by: :batch_id,
               replica_id: @replica_id,
               result: nil,
               translation: nil
             }
    end

    test "returns the answer a refused batch got" do
      batch_id = Entity.generate_id()
      user_id = Entity.generate_id()

      refuse(@replica_id, 1, user_id, batch_id: batch_id)

      assert find(@replica_id, 1, batch_id) == %{
               actor_id: user_id,
               matched_by: :batch_id,
               replica_id: @replica_id,
               result: @answer,
               translation: nil
             }
    end

    test "returns no write index for a refusal of the whole batch" do
      batch_id = Entity.generate_id()
      answer = %{@answer | "rejection_write_index" => nil}

      refuse(@replica_id, 1, Entity.generate_id(), answer: answer, batch_id: batch_id)

      assert find(@replica_id, 1, batch_id).result == answer
    end

    test "returns a reason holding a NUL as it was" do
      batch_id = Entity.generate_id()
      answer = %{@answer | "rejection_reason" => Serializer.serialize!(%{name: "a\0b"})}

      refuse(@replica_id, 1, Entity.generate_id(), answer: answer, batch_id: batch_id)

      assert find(@replica_id, 1, batch_id).result == answer
    end

    test "finds the batch by its id under another replica and number" do
      batch_id = Entity.generate_id()

      claim(@replica_id, 1, batch_id: batch_id)
      complete!(@replica_id, 1, @confirmed)

      assert find(@other_replica_id, 7, batch_id) == %{
               actor_id: nil,
               matched_by: :batch_id,
               replica_id: @replica_id,
               result: @confirmed,
               translation: nil
             }
    end

    test "finds another batch under the replica's number" do
      claim(@replica_id, 1)
      complete!(@replica_id, 1, @confirmed)

      assert find(@replica_id, 1, Entity.generate_id()) == %{
               actor_id: nil,
               matched_by: :pair,
               replica_id: @replica_id,
               result: @confirmed,
               translation: nil
             }
    end

    test "puts the batch with the id before another one under the replica's number" do
      first_batch_id = Entity.generate_id()
      second_batch_id = Entity.generate_id()

      claim(@replica_id, 1, batch_id: first_batch_id)
      claim(@other_replica_id, 1, batch_id: second_batch_id)

      assert %{matched_by: :batch_id, replica_id: @replica_id} =
               find(@other_replica_id, 1, first_batch_id)

      assert %{matched_by: :batch_id, replica_id: @other_replica_id} =
               find(@replica_id, 1, second_batch_id)
    end

    test "returns nothing of another batch's record" do
      claim(@replica_id, 1)
      complete!(@replica_id, 1, @confirmed)

      assert find(@replica_id, 2, Entity.generate_id()) == nil
      assert find(@other_replica_id, 1, Entity.generate_id()) == nil
    end
  end

  describe "highest_confirmed_seq/1" do
    test "returns the highest sequence number the replica has had confirmed" do
      confirmed(@replica_id, 1)
      confirmed(@replica_id, 3)
      confirmed(@replica_id, 2)

      assert highest_confirmed_seq(@replica_id) == 3
    end

    test "returns nothing for a replica with no confirmed batch" do
      assert highest_confirmed_seq(@replica_id) == nil
    end

    # A refused batch changed nothing, so no frame can be carrying its effects - counting it would
    # claim a write is in the database that was never made.
    test "passes over a refused batch above a confirmed one" do
      confirmed(@replica_id, 1)
      refuse(@replica_id, 2, Entity.generate_id())

      assert highest_confirmed_seq(@replica_id) == 1
    end

    # A claim with no answer is a batch still being applied, in a transaction nothing outside can
    # see - and this one runs outside it.
    test "passes over a batch claimed but not yet answered" do
      confirmed(@replica_id, 1)
      claim(@replica_id, 2)

      assert highest_confirmed_seq(@replica_id) == 1
    end

    test "counts only the batches of the replica it names" do
      confirmed(@replica_id, 1)
      confirmed(@other_replica_id, 7)

      assert highest_confirmed_seq(@replica_id) == 1
    end

    test "raises the error of a pool that turns the read away" do
      assert_raise DBConnection.ConnectionError, fn ->
        run_on_refusing_pool(fn -> highest_confirmed_seq(@replica_id) end)
      end
    end
  end

  describe "refuse!/7" do
    test "keeps a refused batch's writes and the answer it got" do
      batch_id = Entity.generate_id()
      user_id = Entity.generate_id()
      before = DateTime.utc_now(:microsecond)

      assert refuse(@replica_id, 1, user_id,
               answer: %{@answer | "rejection_write_index" => 2},
               batch_id: batch_id
             ) == :ok

      assert [row] = rows()

      assert Map.delete(row, :processed_at) == %{
               actor_id: user_id,
               dropped_deletes: nil,
               data_model_digest: Base.decode16!(@digest, case: :lower),
               id: batch_id,
               overridden_values: nil,
               rejected_writes: @writes,
               rejection_reason: @answer["rejection_reason"],
               rejection_write_index: 2,
               replacement_values: nil,
               replica_id: @replica_id,
               seq: 1,
               status: "rejected",
               translation: nil,
               untranslated_values: nil
             }

      assert DateTime.compare(row.processed_at, before) in [:eq, :gt]
    end

    test "records no write index for a refusal of the whole batch" do
      refuse(@replica_id, 1, Entity.generate_id(),
        answer: %{@answer | "rejection_write_index" => nil}
      )

      assert [%{rejection_write_index: nil, status: "rejected"}] = rows()
    end

    test "records an empty list of writes as NULL" do
      refuse(@replica_id, 1, Entity.generate_id(), writes: [])

      assert [%{rejected_writes: nil, status: "rejected"}] = rows()
    end

    test "spells a NUL as U+FFFD in every string of the kept writes, keys included" do
      writes = [%{"new_data" => %{"a\0b" => "c\0d\0", "n" => 1, "x" => nil}}]

      assert refuse(@replica_id, 1, Entity.generate_id(), writes: writes) == :ok

      assert [%{rejected_writes: kept}] = rows()
      assert kept == [%{"new_data" => %{"a�b" => "c�d�", "n" => 1, "x" => nil}}]
    end

    test "keeps a struct the host app's JSON decoder put in the batch" do
      writes = [%{"new_data" => %{"on" => ~D[2026-01-02]}}]

      assert refuse(@replica_id, 1, Entity.generate_id(), writes: writes) == :ok

      assert [%{rejected_writes: [%{"new_data" => %{"on" => "2026-01-02"}}]}] = rows()
    end

    test "keeps the first of two refusals of one batch" do
      user_id = Entity.generate_id()

      refuse(@replica_id, 1, user_id)
      refuse(@replica_id, 1, user_id, answer: %{@answer | "rejection_write_index" => 1})

      assert [%{rejection_write_index: 0}] = rows()
    end

    test "leaves a record under the batch's id alone as it is" do
      batch_id = Entity.generate_id()
      user_id = Entity.generate_id()

      refuse(@replica_id, 1, user_id, batch_id: batch_id)

      assert refuse(@other_replica_id, 2, user_id,
               answer: %{@answer | "rejection_write_index" => 1},
               batch_id: batch_id
             ) == :ok

      assert [%{id: ^batch_id, rejection_write_index: 0, replica_id: @replica_id, seq: 1}] =
               rows()
    end

    test "keeps a refusal beside a landed batch's record" do
      claim(@replica_id, 1)
      complete!(@replica_id, 1, @confirmed)

      refuse(@replica_id, 2, Entity.generate_id())

      assert Enum.map(rows(), & &1.rejected_writes) == [nil, @writes]
    end

    test "takes only a refusal" do
      assert_raise FunctionClauseError, fn ->
        refuse(@replica_id, 1, Entity.generate_id(), answer: @confirmed)
      end
    end
  end
end
