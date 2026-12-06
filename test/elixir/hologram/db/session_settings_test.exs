defmodule Hologram.DB.SessionSettingsTest do
  # What a pool connection reads on a database whose own settings are outside UTC, ISO dates and
  # exact floats, and whose transactions are repeatable read by default. The connection routed to is
  # opened after they are set, so it would follow them if it didn't set its own. The scratch
  # connection is opened before, and only prepares the database.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false
  use Hologram.DB

  import ExUnit.CaptureLog
  import Hologram.DB.EntityOperations, only: [create: 1]
  import Hologram.DB.QueryRunner

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Query.Stage
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module13
  alias Hologram.Test.Fixtures.Entity.Module15
  alias Hologram.Test.Fixtures.Entity.Module24
  alias Hologram.Test.Fixtures.Entity.Module25
  alias Hologram.Test.Fixtures.Entity.Module4

  @context %{
    otp_app: "hologram",
    env: "test"
  }

  # A connection whose set_config is a function of its own, which cancels the statement as often as the
  # given number says, from its first call on - or from its first call setting the given name on, when
  # one is given. A sequence counts the calls, as it's never rolled back.
  defp start_cancelling_connection!(scratch_opts, cancels, name \\ nil) do
    counted = if name, do: "name = '#{name}'", else: "true"

    connection =
      start_supervised!(
        {Postgrex, Keyword.put(scratch_opts, :pool_size, 1)},
        id: :cancelling_connection
      )

    for statement <- [
          "CREATE SCHEMA cancelling",
          "CREATE SEQUENCE cancelling.calls",
          """
          CREATE FUNCTION cancelling.set_config(name text, value text, is_local boolean)
          RETURNS text LANGUAGE plpgsql AS $$
          BEGIN
            IF #{counted} THEN
              IF nextval('cancelling.calls') <= #{cancels} THEN
                RAISE EXCEPTION 'cancelled' USING ERRCODE = 'query_canceled';
              END IF;
            END IF;

            RETURN pg_catalog.set_config(name, value, is_local);
          END
          $$
          """,
          "SET search_path TO cancelling, pg_catalog"
        ] do
      Postgrex.query!(connection, statement, [])
    end

    connection
  end

  # Runs the function on a connection with the pool's session settings.
  defp on_pool_connection(scratch_opts, fun) do
    opts =
      Keyword.merge(scratch_opts,
        after_connect: {DB, :apply_session_settings, []},
        pool_size: 1
      )

    connection = start_supervised!({Postgrex, opts}, id: :pool_connection)

    route(connection, fun)
  end

  setup %{scratch: scratch, scratch_opts: scratch_opts} do
    database = Mapper.quote_identifier(scratch_opts[:database])

    for setting <- [
          "timezone TO 'America/New_York'",
          "datestyle TO 'SQL, DMY'",
          "extra_float_digits TO 0",
          "default_transaction_isolation TO 'repeatable read'"
        ] do
      Postgrex.query!(scratch, "ALTER DATABASE #{database} SET #{setting}", [])
    end

    :ok
  end

  describe "Hologram.DB.apply_session_settings/1" do
    test "sets UTC, ISO dates and exact float text, whatever the database sets", %{
      scratch_opts: scratch_opts
    } do
      statement =
        "SELECT current_setting('TimeZone'), current_setting('DateStyle'), current_setting('extra_float_digits')"

      on_pool_connection(scratch_opts, fn ->
        # The input order is the database's own, which output in ISO ignores.
        assert {:ok, %Postgrex.Result{rows: [["UTC", "ISO, DMY", "1"]]}} =
                 Connection.query(statement)
      end)
    end

    test "sets the keepalives and the user timeout beside them", %{scratch_opts: scratch_opts} do
      statement =
        "SELECT current_setting('tcp_keepalives_idle'), current_setting('tcp_keepalives_interval'), current_setting('tcp_keepalives_count'), current_setting('tcp_user_timeout')"

      on_pool_connection(scratch_opts, fn ->
        assert {:ok, %Postgrex.Result{rows: [["30", "10", "3", user_timeout]]}} =
                 Connection.query(statement)

        # A platform without the user timeout keeps it at 0.
        assert user_timeout in ["0", "60000"]
      end)
    end

    test "runs transactions under read committed, whatever the database sets", %{
      scratch_opts: scratch_opts
    } do
      statement = "SELECT current_setting('transaction_isolation')"

      on_pool_connection(scratch_opts, fn ->
        assert {:ok, %Postgrex.Result{rows: [["read committed"]]}} = Connection.query(statement)

        assert {:ok, {:ok, %Postgrex.Result{rows: [["read committed"]]}}} =
                 Connection.transaction(fn -> Connection.query(statement) end)
      end)
    end

    test "leaves a snapshot under repeatable read", %{scratch_opts: scratch_opts} do
      statement = "SELECT current_setting('transaction_isolation')"

      on_pool_connection(scratch_opts, fn ->
        assert {:ok, {:ok, %Postgrex.Result{rows: [["repeatable read"]]}}} =
                 Connection.snapshot(fn -> Connection.query(statement) end)
      end)
    end

    test "has an SQL read convert in UTC, with ISO dates and exact floats", %{
      scratch_opts: scratch_opts
    } do
      # 00:00 UTC is the day before in New York.
      statement = """
      SELECT
        ('2024-01-05 00:00:00+00'::timestamptz)::date,
        ('2024-01-05 00:00:00+00'::timestamptz)::text,
        ('2024-01-05'::date)::text,
        ($1::float8)::text
      """

      on_pool_connection(scratch_opts, fn ->
        assert {:ok, %{rows: [row]}} = DB.sql(statement, [0.1 + 0.2])

        assert row == [
                 ~D[2024-01-05],
                 "2024-01-05 00:00:00+00",
                 "2024-01-05",
                 "0.30000000000000004"
               ]
      end)
    end

    # Both come as JSON the server builds. New York's offset in 1800 has seconds, which
    # DateTime.from_iso8601/1 refuses.
    test "has an include read a float and an early datetime as stored", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      mapping = Mapper.derive!([Module1, Module4, Module13, Module15, Module24, Module25], [])

      # The grant store is dropped so the run converges the fixtures alone, as the reconciler's own
      # tests do.
      context = Map.put(@context, :mapping, Map.delete(mapping, RoleGrant))

      route(scratch, fn -> SchemaReconciler.reconcile(context) end)

      stamp = ~U[1800-01-01 00:00:00.000000Z]

      on_pool_connection(scratch_opts, fn ->
        {:ok, target} =
          %{a: ~D[2026-01-01], b: stamp, d: 0.1 + 0.2}
          |> Module4.new()
          |> create()

        {:ok, source} =
          %{f_id: target.id}
          |> Module25.new()
          |> create()

        term =
          Module25
          |> filter(id: ^source.id)
          |> include(f)
          |> one()
          |> Stage.normalize()

        assert %Module25{f: %Module4{b: ^stamp, d: 0.30000000000000004}} = run(term, mapping)
      end)
    end

    test "sends a cancelled statement once more", %{scratch_opts: scratch_opts} do
      connection = start_cancelling_connection!(scratch_opts, 1)

      assert capture_log(fn -> DB.apply_session_settings(connection) end) == ""

      assert Postgrex.query!(connection, "SHOW tcp_keepalives_idle", []).rows == [["30"]]
      assert Postgrex.query!(connection, "SHOW timezone", []).rows == [["UTC"]]
    end

    test "warns when a statement is cancelled twice", %{scratch_opts: scratch_opts} do
      connection = start_cancelling_connection!(scratch_opts, 2)

      log = capture_log(fn -> assert DB.apply_session_settings(connection) == :ok end)

      assert log =~ "the database refused the session's keepalive settings"
      refute log =~ "conversion settings"
      refute log =~ "isolation setting"
    end

    test "raises when the isolation statement is cancelled twice", %{scratch_opts: scratch_opts} do
      connection = start_cancelling_connection!(scratch_opts, 2, "default_transaction_isolation")

      log =
        capture_log(fn ->
          assert_raise DBConnection.ConnectionError,
                       ~r/^the database refused the session's isolation setting/,
                       fn -> DB.apply_session_settings(connection) end
        end)

      refute log =~ "keepalive settings"
      refute log =~ "conversion settings"
    end
  end
end
