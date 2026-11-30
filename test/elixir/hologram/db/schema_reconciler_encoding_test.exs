defmodule Hologram.DB.SchemaReconcilerEncodingTest do
  # A database whose encoding isn't UTF8, which schema reconciliation refuses to claim. The
  # encoding is set when a database is created, so these need a database of their own.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.DB.SchemaReconciler

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Mapper
  alias Hologram.Test.Fixtures.Entity.Module1

  @context %{
    otp_app: "hologram",
    env: "test",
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

  # The grant store is dropped so the run converges Module1 alone, as the reconciler's own tests do.
  defp reconcile_context(env) do
    mapping =
      [Module1]
      |> Mapper.derive!([])
      |> Map.drop([RoleGrant])

    Map.merge(@context, %{env: env, mapping: mapping})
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

  describe "reconcile/1" do
    # The exact message, so it ends without the reset's hint: the reset doesn't change an encoding.
    @tag scratch_encoding: "LATIN1"
    test "refuses to claim a database that isn't UTF8 in the dev env, naming no reset", %{
      scratch: scratch
    } do
      assert_raise RuntimeError, @message, fn ->
        route(scratch, fn -> reconcile(reconcile_context("dev")) end)
      end

      assert hologram_schemas(scratch) == []
    end
  end
end
