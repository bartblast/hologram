defmodule Hologram.DB.ModelHistoryContentionTest do
  # Two sessions recording one new model at the same moment. That needs commits other sessions see,
  # which the sandboxed suite can't give.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.DB.ModelHistory

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Test.Fixtures.Entity.Module1

  # Records the model on a session of its own, like another node's.
  defp start_recorder(model, scratch_opts) do
    Task.async(fn ->
      {:ok, session} = Postgrex.start_link(scratch_opts)

      route(session, fn -> record_model(model, "0.6.0") end)
    end)
  end

  describe "record_model/2" do
    test "leaves the row of a transaction that was recording the model first", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      model = Model.from_modules([Module1])
      data_model_digest = Model.digest(model)

      route(scratch, fn ->
        {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))
        SchemaReconciler.create_system_tables()

        {:ok, recorder} =
          Connection.transaction(fn ->
            record_model(model, "0.5.0")

            # It doesn't see the uncommitted row, so it gets to the insert and waits there.
            recorder = start_recorder(model, scratch_opts)
            wait_for_blocked_sessions(scratch_opts, 1)

            recorder
          end)

        assert Task.await(recorder, 30_000) == :ok
        assert fetch_model(data_model_digest) == {:ok, %{hologram_version: "0.5.0", model: model}}
      end)
    end

    # The scratch connection is opened before the database is altered, so it keeps its own level -
    # it records first, so that doesn't matter.
    test "leaves the row of a transaction that was recording the model first, in a database that is repeatable read by default",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      model = Model.from_modules([Module1])
      data_model_digest = Model.digest(model)
      database = Mapper.quote_identifier(scratch_opts[:database])
      opts = Keyword.put(scratch_opts, :after_connect, {DB, :apply_session_settings, []})

      route(scratch, fn ->
        {:ok, _result} =
          Connection.query(
            "ALTER DATABASE #{database} SET default_transaction_isolation = 'repeatable read'"
          )

        {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))
        SchemaReconciler.create_system_tables()

        {:ok, recorder} =
          Connection.transaction(fn ->
            record_model(model, "0.5.0")

            recorder = start_recorder(model, opts)
            wait_for_blocked_sessions(opts, 1)

            recorder
          end)

        assert Task.await(recorder, 30_000) == :ok
        assert fetch_model(data_model_digest) == {:ok, %{hologram_version: "0.5.0", model: model}}
      end)
    end
  end
end
