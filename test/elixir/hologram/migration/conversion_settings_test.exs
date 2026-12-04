defmodule Hologram.Migration.ConversionSettingsTest do
  # What a type change converts to, on a database whose own settings are outside UTC, ISO dates
  # and exact floats. The migration session is opened after they are set, so it would follow them
  # if it didn't set its own. The scratch connection is opened before, and reads the rows in the
  # binary format, which none of the settings reach.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator

  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.Entity.Model

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0",
    timestamp: ~U[2026-08-13 09:15:22.000000Z]
  }

  # Creates the attribute with one type, inserts a row holding the value and returns a function
  # changing the attribute to the other type.
  defp prepare_change(from_type, to_type, value) do
    create =
      migration("20260813091522000", [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :value,
          type: from_type,
          opts: [],
          line: 4
        }
      ])

    update =
      migration("20260813142237000", [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :value,
          changes: [type: to_type],
          line: 3
        }
      ])

    first_model = Model.fold(Model.empty(), create.ops)
    full_model = Model.fold(first_model, update.ops)

    :ok = run([create], first_model, @context)

    insert_statement = """
    INSERT INTO "hologram_data"."my_app_task"
      ("id", "value", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
    VALUES (gen_random_uuid(), $1, now(), now(), 0, now(), 0, now(), '{}')
    """

    {:ok, _result} = Connection.query(insert_statement, [value])

    fn -> run([create, update], full_model, @context) end
  end

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  defp values do
    {:ok, %{rows: rows}} =
      Connection.query(~s(SELECT "value" FROM "hologram_data"."my_app_task"))

    Enum.map(rows, fn [value] -> value end)
  end

  setup %{scratch: scratch, scratch_opts: scratch_opts} do
    database = Mapper.quote_identifier(scratch_opts[:database])

    for setting <- [
          "timezone TO 'America/New_York'",
          "datestyle TO 'SQL, DMY'",
          "extra_float_digits TO 0"
        ] do
      Postgrex.query!(scratch, "ALTER DATABASE #{database} SET #{setting}", [])
    end

    :ok
  end

  describe "run/3" do
    test "converts a datetime at UTC midnight to its date", %{scratch: scratch} do
      route(scratch, fn ->
        change = prepare_change(:datetime, :date, ~U[2024-01-05 00:00:00.000000Z])

        assert change.() == :ok
        assert values() == [~D[2024-01-05]]
      end)
    end

    # 05:00 UTC is midnight in New York.
    test "refuses to convert a datetime off UTC midnight to a date", %{scratch: scratch} do
      route(scratch, fn ->
        change = prepare_change(:datetime, :date, ~U[2024-01-05 05:00:00.000000Z])

        expected_msg =
          ~s(1 row in "my_app_task"."value" cannot convert from timestamptz to date - ) <>
            "fix the data or remove the attribute and re-add it with the new type"

        assert_error RuntimeError, expected_msg, fn ->
          change.()
        end

        assert values() == [~U[2024-01-05 05:00:00.000000Z]]
      end)
    end

    test "converts a date to UTC midnight", %{scratch: scratch} do
      route(scratch, fn ->
        change = prepare_change(:date, :datetime, ~D[2024-01-05])

        assert change.() == :ok
        assert values() == [~U[2024-01-05 00:00:00.000000Z]]
      end)
    end

    test "converts a datetime to text in ISO and UTC", %{scratch: scratch} do
      route(scratch, fn ->
        change = prepare_change(:datetime, :string, ~U[2024-01-05 05:00:00.000000Z])

        assert change.() == :ok
        assert values() == ["2024-01-05 05:00:00+00"]
      end)
    end

    test "converts a date to ISO text", %{scratch: scratch} do
      route(scratch, fn ->
        change = prepare_change(:date, :string, ~D[2024-01-05])

        assert change.() == :ok
        assert values() == ["2024-01-05"]
      end)
    end

    test "converts a float to text with every digit", %{scratch: scratch} do
      route(scratch, fn ->
        change = prepare_change(:float, :string, 0.1 + 0.2)

        assert change.() == :ok
        assert values() == ["0.30000000000000004"]
      end)
    end
  end
end
