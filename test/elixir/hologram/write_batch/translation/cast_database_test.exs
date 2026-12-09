defmodule Hologram.WriteBatch.Translation.CastDatabaseTest do
  # A write built against an older model has its values cast in Elixir, the way PostgreSQL cast
  # the column holding them when the attribute's type changed. Each case writes values to a
  # column, casts the column with the statement a type change runs, reads the values back and
  # compares them with what Cast.value/4 gives for the same values. Only values the type change
  # takes are here: the ones it refuses are #1614's. NaN and the infinities are left out too, as
  # the wire carries none and no column of Hologram's holds one.
  #
  # async: false - every module of the scratch tier opens raw sessions beside its scratch
  # connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator

  alias Hologram.DB.Codec
  alias Hologram.DB.Config
  alias Hologram.DB.Connection
  alias Hologram.DB.DDL
  alias Hologram.DB.Mapper
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.WriteBatch.Translation.Cast

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  @enum_opts [values: [:open, :in_progress, MyApp.Abc]]

  # Every pair of types a column is cast between, each held by an attribute of its own.
  @pairs [
    {:integer, :float, []},
    {:date, :datetime, []},
    {:float, :integer, []},
    {:string, :float, []},
    {:string, :integer, []},
    {:datetime, :date, []},
    {:id, :uuid, []},
    {:uuid, :id, []},
    {:boolean, :string, []},
    {:date, :string, []},
    {:datetime, :string, []},
    {:enum, :string, @enum_opts},
    {:float, :string, []},
    {:id, :string, []},
    {:integer, :string, []},
    {:time, :string, []},
    {:uuid, :string, []}
  ]

  @ops [
         %{op: :create_entity_type, entity_type: MyApp.Probe, line: 1}
       ] ++
         Enum.map(@pairs, fn {from_type, to_type, opts} ->
           %{
             op: :add_attribute,
             entity_type: MyApp.Probe,
             name: :"#{from_type}_to_#{to_type}",
             type: from_type,
             opts: [{:optional, true} | opts],
             line: 2
           }
         end)

  @int8_max 9_223_372_036_854_775_807
  @int8_min -9_223_372_036_854_775_808

  @dates [
    ~D[1970-01-01],
    ~D[1969-12-31],
    ~D[2000-02-29],
    ~D[2024-01-05],
    ~D[0001-01-01],
    ~D[0000-12-31],
    ~D[9999-12-31],
    Date.new!(-4713, 11, 24)
  ]

  @datetimes [
    ~U[1970-01-01 00:00:00.000000Z],
    ~U[1969-12-31 23:59:59.999999Z],
    ~U[2000-02-29 00:00:00.000001Z],
    ~U[2024-01-05 12:30:00.120000Z],
    ~U[2024-01-05 23:59:59.500000Z],
    ~U[0001-01-01 00:00:00.000000Z],
    ~U[0000-12-31 12:00:00.000000Z],
    ~U[9999-12-31 23:59:59.999999Z],
    -4713
    |> Date.new!(11, 24)
    |> DateTime.new!(~T[00:00:00.000000], "Etc/UTC")
  ]

  @floats [
    0.0,
    -0.0,
    0.5,
    -0.5,
    1.5,
    -1.5,
    2.5,
    -2.5,
    0.49999999999999994,
    2.4999999999999996,
    123.456,
    -123.456,
    4_503_599_627_370_495.5,
    -4_503_599_627_370_495.5,
    9_007_199_254_740_992.0,
    9_223_372_036_854_774_784.0,
    -9_223_372_036_854_775_808.0,
    1.0e-300,
    5.0e-324
  ]

  @uuids [
    "00000000-0000-0000-0000-000000000000",
    "00000000-0000-0000-0000-000000000001",
    "0189f7a2-3b4c-7d5e-8f60-123456789abc",
    "ffffffff-ffff-ffff-ffff-ffffffffffff"
  ]

  defp assert_casts(from_type, to_type, values) do
    {^from_type, ^to_type, opts} = pair(from_type, to_type)
    column = "#{from_type}_to_#{to_type}"

    %{table: table, columns: columns} =
      @ops
      |> mapping()
      |> Map.fetch!(MyApp.Probe)

    before_column = Enum.find(columns, &(&1.name == column))

    ids =
      Enum.map(values, fn value ->
        insert(table, column, before_column.sql_type, Codec.encode(value, from_type))
      end)

    after_column = column(to_type)

    # An id and a uuid share the uuid column, which a type change between them leaves alone, so
    # there's no statement to run.
    if before_column.sql_type != after_column.sql_type do
      op = %{
        op: :alter_column,
        table: table,
        column: column,
        before: definition(before_column),
        after: definition(after_column)
      }

      for statement <- DDL.statements(op) do
        {:ok, _result} = Connection.query(statement)
      end
    end

    {:ok, %{rows: rows}} =
      Connection.query(
        ~s|SELECT "id", #{Mapper.quote_identifier(column)} FROM "hologram_data"."#{table}"|
      )

    read = Map.new(rows, fn [id, value] -> {Codec.decode(id, :id), value} end)

    for {value, id} <- Enum.zip(values, ids) do
      wire = Codec.encode_wire(value, from_type)

      cast =
        read[id]
        |> Codec.decode(to_type)
        |> Codec.encode_wire(to_type)

      assert {wire, Cast.value(wire, from_type, to_type, opts)} === {wire, {:ok, cast}}
    end
  end

  # The column a value of the given type is held in, as the mapper derives it.
  defp column(type) do
    ops = [
      %{op: :create_entity_type, entity_type: MyApp.Probe, line: 1},
      %{
        op: :add_attribute,
        entity_type: MyApp.Probe,
        name: :value,
        type: type,
        opts: [optional: true],
        line: 2
      }
    ]

    ops
    |> mapping()
    |> Map.fetch!(MyApp.Probe)
    |> Map.fetch!(:columns)
    |> Enum.find(&(&1.name == "value"))
  end

  defp definition(column) do
    %{type: column.sql_type, collation: column.collation, null: column.null}
  end

  defp insert(table, column, sql_type, value) do
    id = Entity.generate_id()

    names = [
      "id",
      "created_at",
      "server_created_at",
      "server_created_seq",
      "server_updated_at",
      "server_updated_seq",
      "updated_at",
      "$revisions",
      column
    ]

    columns = Enum.map_join(names, ", ", &Mapper.quote_identifier/1)

    statement = """
    INSERT INTO "hologram_data"."#{table}" (#{columns})
    VALUES ($1, now(), now(), 0, now(), 0, now(), '{}', $2::#{sql_type(sql_type)})
    """

    {:ok, _result} = Connection.query(statement, [Codec.encode(id, :id), value])

    id
  end

  defp mapping(ops) do
    Model.empty()
    |> Model.fold(ops)
    |> Mapper.derive_from_model!()
  end

  defp pair(from_type, to_type) do
    Enum.find(@pairs, fn {from, to, _opts} -> from == from_type and to == to_type end)
  end

  defp prepare do
    :ok =
      run(
        [%{version: "20260813091522000", path: "app/migrations/x.ex", ops: @ops}],
        Model.fold(Model.empty(), @ops),
        @context
      )

    # A type change converts by the settings the migrator gives its session, not the server's.
    {:ok, _result} = Connection.query(Config.conversion_statement(), [false])

    :ok
  end

  defp sql_type(name) do
    if name =~ ~r/\A[a-z0-9]+\z/,
      do: name,
      else: "#{Mapper.quote_identifier(Mapper.data_schema())}.#{Mapper.quote_identifier(name)}"
  end

  defp uuid_to_id(uuid) do
    uuid
    |> Codec.encode(:uuid)
    |> Codec.decode(:id)
  end

  test "an integer to a float", %{scratch: scratch} do
    route(scratch, fn ->
      prepare()

      assert_casts(:integer, :float, [
        0,
        1,
        -1,
        9_007_199_254_740_992,
        9_007_199_254_740_993,
        9_007_199_254_740_995,
        -9_007_199_254_740_993,
        123_456_789_012_345_678,
        @int8_max,
        @int8_min
      ])
    end)
  end

  test "a float to an integer, a half to the even neighbour", %{scratch: scratch} do
    route(scratch, fn ->
      prepare()

      assert_casts(:float, :integer, @floats)
    end)
  end

  test "a text to a float", %{scratch: scratch} do
    route(scratch, fn ->
      prepare()

      assert_casts(:string, :float, [
        "0",
        "-0",
        "+0",
        "-000.000",
        "0e99999",
        "1.5",
        " 1.5 ",
        "\t1.5\n",
        "007.50",
        "+3",
        ".5",
        "5.",
        "-2e3",
        "1E+2",
        "1e-4",
        "1e15",
        "0.1",
        "0.30000000000000004",
        "0.1000000000000000055511151231257827021181583404541015625",
        "9007199254740993",
        "000000000000000000001",
        "1e308",
        "1.7976931348623157e308",
        "-1.7976931348623157e308",
        "2.2250738585072014e-308",
        "4.9406564584124654e-324",
        "1e-320"
      ])
    end)
  end

  test "a text to an integer", %{scratch: scratch} do
    route(scratch, fn ->
      prepare()

      assert_casts(:string, :integer, [
        "0",
        "-0",
        "+0",
        "000",
        "42",
        "  42  ",
        "\n-7\t",
        "+5",
        "0000000000000000000000042",
        "9007199254740993",
        "9223372036854775807",
        "-9223372036854775808"
      ])
    end)
  end

  test "a date to the instant its day starts", %{scratch: scratch} do
    route(scratch, fn ->
      prepare()

      assert_casts(:date, :datetime, @dates)
    end)
  end

  test "an instant to its day", %{scratch: scratch} do
    route(scratch, fn ->
      prepare()

      assert_casts(:datetime, :date, @datetimes)
    end)
  end

  test "an id to a uuid, and a uuid to an id", %{scratch: scratch} do
    route(scratch, fn ->
      prepare()

      assert_casts(:id, :uuid, [Entity.generate_id() | Enum.map(@uuids, &uuid_to_id/1)])
      assert_casts(:uuid, :id, @uuids)
    end)
  end

  test "a value of every type to its text", %{scratch: scratch} do
    route(scratch, fn ->
      prepare()

      assert_casts(:boolean, :string, [true, false])
      assert_casts(:date, :string, @dates)
      assert_casts(:datetime, :string, @datetimes)
      assert_casts(:enum, :string, [:open, :in_progress, MyApp.Abc])

      assert_casts(
        :float,
        :string,
        @floats ++
          [
            1.0e-4,
            9.999e-5,
            1.0e-5,
            1.0e14,
            999_999_999_999_999.0,
            1.0e15,
            12_345.0e11,
            1.0e22,
            1.0e100,
            1.0e-100,
            0.1,
            0.30000000000000004,
            1 / 3,
            -1.5e-7,
            1.797_693_134_862_315_7e308,
            2.225_073_858_507_201_4e-308
          ]
      )

      assert_casts(:id, :string, [Entity.generate_id() | Enum.map(@uuids, &uuid_to_id/1)])
      assert_casts(:integer, :string, [0, -1, 9_007_199_254_740_993, @int8_max, @int8_min])

      assert_casts(:time, :string, [
        ~T[00:00:00.000000],
        ~T[23:59:59.999999],
        ~T[12:30:00.500000],
        ~T[12:00:00.000001],
        ~T[08:05:03]
      ])

      assert_casts(:uuid, :string, @uuids)
    end)
  end
end
