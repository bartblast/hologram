defmodule Hologram.DB.OplogUnknownLabelTest do
  # Rows holding a label a newer build added to one of the oplog's enum types. PostgreSQL refuses a
  # label added in the same transaction, so it has to be committed first, which the sandboxed suite
  # can't do.
  #
  # async: false - every module of the scratch tier opens raw sessions beside its scratch
  # connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.DB.Oplog

  alias Hologram.DB.Connection
  alias Hologram.DB.SchemaReconciler

  setup %{scratch: scratch} do
    route(scratch, fn ->
      {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))
      SchemaReconciler.create_system_tables()
    end)

    :ok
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
  end
end
