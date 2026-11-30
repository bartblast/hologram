defmodule Hologram.Migration.DatabaseEncodingTest do
  # A database whose encoding isn't UTF8, which the migrator refuses to claim. The encoding is
  # set when a database is created, so these need a database of their own.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator

  alias Hologram.Entity.Model

  @context %{
    otp_app: "hologram",
    env: "prod",
    hologram_version: "0.5.0",
    timestamp: ~U[2026-07-20 12:30:00.000000Z]
  }

  @message "the configured database's encoding is LATIN1 - Hologram needs a UTF8 database, and a database's encoding can't change after it's created - create a UTF8 database and point the config at it"

  defp hologram_schemas(scratch) do
    %{rows: rows} =
      Postgrex.query!(
        scratch,
        """
        SELECT "nspname" FROM pg_catalog.pg_namespace
        WHERE "nspname" IN ('hologram_data', 'hologram_system')
        """,
        []
      )

    rows
  end

  describe "ensure_managed!/1" do
    # Outside a transaction, whose rollback would hide a schema created before the refusal.
    @tag scratch_encoding: "LATIN1"
    test "refuses to claim a database that isn't UTF8, changing nothing", %{scratch: scratch} do
      assert_raise RuntimeError, @message, fn ->
        route(scratch, fn -> ensure_managed!(@context) end)
      end

      assert hologram_schemas(scratch) == []
    end
  end

  describe "run/3" do
    @tag scratch_encoding: "LATIN1"
    test "refuses to claim a database that isn't UTF8, changing nothing", %{scratch: scratch} do
      assert_raise RuntimeError, @message, fn ->
        route(scratch, fn -> run([], Model.empty(), @context) end)
      end

      assert hologram_schemas(scratch) == []
    end
  end
end
