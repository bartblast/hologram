defmodule Hologram.DB.OplogUnknownLabelTest do
  # Rows holding a label this build has no atom or module for, like one a newer build added to one of
  # the oplog's enum types. PostgreSQL refuses a label added in the same transaction, so it has to be
  # committed first, which the sandboxed suite can't do.
  #
  # async: false - every module of the scratch tier opens raw sessions beside its scratch
  # connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.DB.Oplog

  alias Hologram.DB.Connection
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Test.Fixtures.Entity.Module2

  @entity_id "02y1zRviSAYGVwSyzxs4q7"

  setup %{scratch: scratch} do
    route(scratch, fn ->
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))
      SchemaReconciler.create_system_tables([Module2])
    end)

    :ok
  end

  describe "append_encoded/2" do
    # A migration can log the rows of a type a later migration renames or deletes, and the app then has
    # no module of that name.
    test "records a type with no compiled module", %{scratch: scratch} do
      route(scratch, fn ->
        SchemaReconciler.add_oplog_entity_types([MyApp.NeverCompiled])

        effect = %{
          entity_id: @entity_id,
          entity_type: MyApp.NeverCompiled,
          new_data: %{"state" => "live"},
          op: :create,
          server_written_at: ~U[2026-01-15 10:30:00.123456Z],
          written_at: ~U[2026-01-15 10:30:00.123456Z]
        }

        data_model_digest = Model.digest(Model.empty())
        ModelHistory.record_model(data_model_digest, Model.empty(), "0.5.0")

        assert append_encoded([effect], data_model_digest) == :ok

        assert {:ok, %{rows: [["MyApp.NeverCompiled", %{"state" => "live"}]]}} =
                 Connection.query(
                   ~s|SELECT "entity_type", "new_data" FROM "hologram_system"."oplog"|
                 )
      end)
    end
  end

  describe "read_unsent/2" do
    # A newer peer writing a sixth op is what a rolling deploy produces, and raising here would
    # take the dispatcher down mid-window - it restarts with no cursor and resumes at the final
    # limit, so everything between would be skipped rather than retried. Downstream is already
    # indifferent: what reads an op matches it against atoms and leaves an unknown one alone.
    test "keeps an op this build does not know as the label it was written with", %{
      scratch: scratch
    } do
      route(scratch, fn ->
        {:ok, _result} =
          Connection.query(
            ~s|ALTER TYPE "hologram_system"."oplog_op_$enum" ADD VALUE 'op_from_a_newer_build'|
          )

        %{seq: seq} = insert_oplog_row(%{op: "op_from_a_newer_build"})

        assert [event] = read_unsent(seq - 1, [])
        assert event.op == "op_from_a_newer_build"
      end)
    end

    test "keeps an entity type this node has never compiled as the label it was written with", %{
      scratch: scratch
    } do
      route(scratch, fn ->
        # A name no test anywhere in the suite writes as an atom LITERAL: one that does makes the
        # atom exist for every test, and this one is about a type whose atom does not exist.
        {:ok, _result} =
          Connection.query(
            ~s|ALTER TYPE "hologram_system"."oplog_entity_type_$enum" | <>
              ~s|ADD VALUE 'MyApp.TypeOnlyThisTestNames'|
          )

        %{seq: seq} = insert_oplog_row(%{entity_type: "MyApp.TypeOnlyThisTestNames"})

        assert [event] = read_unsent(seq - 1, [])
        assert event.entity_type == "MyApp.TypeOnlyThisTestNames"
      end)
    end
  end
end
