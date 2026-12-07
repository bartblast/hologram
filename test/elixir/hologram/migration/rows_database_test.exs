defmodule Hologram.Migration.RowsDatabaseTest do
  # An app's migration tests run the migration on rows in Elixir (Hologram.Migration.Rows), so what
  # they show holds only as long as the migrator leaves a table holding the same rows. Each case
  # writes rows to the tables of the model before a migration, runs the migration with the
  # migrator, reads the rows back in the shape Rows gives them and compares the two. A row a create
  # backfill makes is compared without its id, which Rows leaves out.
  #
  # async: false - every module of the scratch tier opens raw sessions beside its scratch
  # connection.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator

  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.SortKey
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.Loader
  alias Hologram.Migration.Rows

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  @base_version "20260813091500000"
  @version "20260813091600000"

  @base """
  create_entity_type MyApp.Guide do
    add_attribute :name, :string
  end

  create_entity_type MyApp.Tag do
    add_attribute :label, :string
  end

  create_entity_type MyApp.Trip do
    add_attribute :note, :string, optional: true
    add_attribute :title, :string
    add_attribute :seats, :integer, optional: true
    add_attribute :status, :enum, values: [:draft, :live], optional: true

    add_relationship :guide, MyApp.Guide, optional: true
    add_relationship :tags, [MyApp.Tag]
  end

  create_entity_type MyApp.Stop do
    add_attribute :place, :string

    add_relationship :trip, MyApp.Trip
  end
  """

  # Runs the migration of the given body on the given rows of the given type, both with the
  # migrator and with Rows, and asserts each row comes out the same. The tables are read in the
  # shape Rows gives, so each row Rows gives must first hold the fields given for it, no more and no
  # less: a field, or `{field, fields}` for the rows nested under it.
  defp assert_agrees(scratch, body, entity_type, rows, fields_by_row) do
    base = compile_migration(@base_version, @base)
    migration = compile_migration(@version, body)
    [base_migration, _migration] = migrations = Loader.from_modules!([base, migration])

    base_model = Model.fold(Model.empty(), base_migration.ops)
    model = Model.fold(base_model, migration.__hologram_migration__().ops)

    context = Rows.context(migrations, @version)
    expected = Enum.map(rows, &Rows.migrate(context, entity_type, &1))

    expected
    |> Enum.zip(fields_by_row)
    |> Enum.each(fn {shape, fields} -> assert_fields(shape, fields) end)

    actual =
      route(scratch, fn ->
        assert run([base_migration], base_model, @context) == :ok

        base_mapping = Mapper.derive_from_model!(base_model)
        Enum.each(rows, &insert(base_model, base_mapping, entity_type, &1))

        assert run(migrations, model, @context) == :ok

        mapping = Mapper.derive_from_model!(model)

        rows
        |> Enum.zip(expected)
        |> Enum.map(fn {row, shape} -> view(model, mapping, entity_type, row.id, shape) end)
      end)

    # Strict, so an integer where the tables hold a float fails.
    assert actual === expected
  end

  defp assert_fields(nil, _fields), do: :ok

  defp assert_fields(rows, fields) when is_list(rows),
    do: Enum.each(rows, &assert_fields(&1, fields))

  defp assert_fields(row, fields) do
    keys = Enum.map(fields, &field_key/1)
    row_keys = Map.keys(row)
    assert Enum.sort(row_keys) == Enum.sort(keys)

    for {key, nested} <- fields, is_list(nested), do: assert_fields(row[key], nested)
  end

  defp field_key({key, nested}) when is_list(nested), do: key
  defp field_key(key), do: key

  defp column(mapping, entity_type, name) do
    Enum.find(mapping[entity_type].columns, &(&1.name == name))
  end

  # Writes the given row and the rows nested in it, each giving its id, with the given columns
  # besides.
  defp insert(model, mapping, entity_type, row, extra \\ %{}) do
    {fields, nested} = Enum.split_with(row, &field?(mapping, entity_type, &1))

    columns =
      Enum.reduce(nested, extra, fn
        {name, %{id: id} = target_row}, acc when is_atom(name) ->
          insert(model, mapping, target(model, entity_type, name), target_row)
          Map.put(acc, Mapper.reference_column_name(name), id)

        {name, nil}, acc when is_atom(name) ->
          Map.put(acc, Mapper.reference_column_name(name), nil)

        _list, acc ->
          acc
      end)

    insert_columns(
      mapping,
      entity_type,
      Enum.into(fields, columns, fn {name, value} -> {Atom.to_string(name), value} end)
    )

    for {name, list} <- nested, is_list(list), target_row <- list do
      case name do
        {source_type, ref} ->
          insert(model, mapping, source_type, target_row, %{
            Mapper.reference_column_name(ref) => row.id
          })

        name ->
          insert(model, mapping, target(model, entity_type, name), target_row)
          insert_edge(mapping, entity_type, name, row.id, target_row.id)
      end
    end

    :ok
  end

  defp field?(mapping, entity_type, {name, _value}) do
    is_atom(name) and column(mapping, entity_type, Atom.to_string(name)) != nil
  end

  defp insert_edge(mapping, entity_type, relationship, source_id, target_id) do
    join_table = Enum.find(mapping[entity_type].join_tables, &(&1.relationship == relationship))

    {:ok, _result} =
      Connection.query(
        "INSERT INTO #{qualified(join_table.name)} (source_id, target_id) VALUES ($1, $2)",
        [Codec.encode(source_id, :id), Codec.encode(target_id, :id)]
      )
  end

  # Writes a row of the given values by column name, each string beside its sort and search keys,
  # as a write stores it.
  defp insert_columns(mapping, entity_type, values) do
    keys =
      Enum.flat_map(values, fn {name, value} ->
        if column(mapping, entity_type, name).type == :string and value != nil do
          [
            {"#{name}_$sort", SortKey.compute(value)},
            {"#{name}_$search", SortKey.search_key(value)}
          ]
        else
          []
        end
      end)

    encoded =
      Enum.map(Map.to_list(values) ++ keys, fn {name, value} ->
        column = column(mapping, entity_type, name)
        {column, Codec.encode(value, column.type)}
      end)

    stamps = [
      "created_at",
      "server_created_at",
      "server_created_seq",
      "server_updated_at",
      "server_updated_seq",
      "updated_at",
      "$revisions"
    ]

    names =
      Enum.map(stamps, &Mapper.quote_identifier/1) ++
        Enum.map(encoded, &Mapper.quote_identifier(elem(&1, 0).name))

    slots =
      encoded
      |> Enum.with_index(1)
      |> Enum.map(fn {{column, _value}, number} -> "$#{number}::#{sql_type(column.sql_type)}" end)

    statement = """
    INSERT INTO #{qualified(mapping[entity_type].table)} (#{Enum.join(names, ", ")})
    VALUES (now(), now(), 0, now(), 0, now(), '{}', #{Enum.join(slots, ", ")})
    """

    {:ok, _result} = Connection.query(statement, Enum.map(encoded, &elem(&1, 1)))
  end

  defp qualified(name),
    do: "#{Mapper.quote_identifier(Mapper.data_schema())}.#{Mapper.quote_identifier(name)}"

  defp select(mapping, entity_type, column, value) do
    statement =
      "SELECT * FROM #{qualified(mapping[entity_type].table)} WHERE #{Mapper.quote_identifier(column)} = $1"

    {:ok, %{columns: names, rows: rows}} =
      Connection.query(statement, [Codec.encode(value, :id)])

    Enum.map(rows, &Map.new(Enum.zip(names, &1)))
  end

  defp sql_type(name) do
    if name =~ ~r/\A[a-z0-9]+\z/, do: name, else: qualified(name)
  end

  defp target(model, entity_type, name) do
    {^name, type, _opts} = List.keyfind(model.entity_types[entity_type].relationships, name, 0)

    case type do
      [target] -> target
      target -> target
    end
  end

  # The row of the given id as the tables hold it, in the shape of the given row: the fields it
  # gives, and the rows it nests, each in the shape of the rows it nests there.
  defp view(model, mapping, entity_type, id, shape) do
    [stored] = select(mapping, entity_type, "id", id)
    view_row(model, mapping, entity_type, stored, shape)
  end

  defp view_list(model, mapping, entity_type, stored_rows, shapes) do
    shape = Enum.reduce(shapes, %{}, &Map.merge/2)

    stored_rows
    |> Enum.map(&view_row(model, mapping, entity_type, &1, shape))
    |> Enum.sort()
  end

  defp view_row(model, mapping, entity_type, stored, shape) do
    id = Codec.decode(stored["id"], :id)

    Map.new(shape, fn
      {{source_type, ref} = key, shapes} ->
        rows = select(mapping, source_type, Mapper.reference_column_name(ref), id)
        {key, view_list(model, mapping, source_type, rows, shapes)}

      {name, value} ->
        {name, view_member(model, mapping, entity_type, stored, name, value)}
    end)
  end

  # Which reader runs is the model's to say, so a to-many Rows gives as nil reads as the list the
  # tables hold.
  defp view_member(model, mapping, entity_type, stored, name, value) do
    column = column(mapping, entity_type, Atom.to_string(name))

    cond do
      column != nil ->
        Codec.decode(stored[Atom.to_string(name)], column.type)

      to_many?(model, entity_type, name) ->
        join_table = Enum.find(mapping[entity_type].join_tables, &(&1.relationship == name))

        {:ok, %{rows: links}} =
          Connection.query(
            "SELECT target_id FROM #{qualified(join_table.name)} WHERE source_id = $1",
            [stored["id"]]
          )

        target = target(model, entity_type, name)

        rows =
          Enum.flat_map(links, fn [target_id] ->
            select(mapping, target, "id", Codec.decode(target_id, :id))
          end)

        view_list(model, mapping, target, rows, List.wrap(value))

      true ->
        with reference when reference != nil <- stored[Mapper.reference_column_name(name)] do
          view(
            model,
            mapping,
            target(model, entity_type, name),
            Codec.decode(reference, :id),
            value
          )
        end
    end
  end

  defp to_many?(model, entity_type, name) do
    {^name, type, _opts} = List.keyfind(model.entity_types[entity_type].relationships, name, 0)

    is_list(type)
  end

  defp generate_id, do: Entity.generate_id()

  test "fills added attributes and the nils of one turned required", %{scratch: scratch} do
    body = """
    def shout(text), do: String.upcase(text) <> "!"

    update_entity_type MyApp.Trip do
      add_attribute :code, :string, backfill: "T"
      add_attribute :kind, :string, default: "tour"
      add_attribute :banner, :string, backfill: "Trip to " <> title
      add_attribute :city, :string, optional: true, backfill: at(split(title, ", "), 0)
      add_attribute :memo, :string, backfill: coalesce(note, "none")
      add_attribute :tag_count, :integer, backfill: count(tags)
      add_attribute :top_tag, :string, optional: true, backfill: most_common(tags, label)
      add_attribute :leader, :string, optional: true, backfill: guide.name

      add_attribute :stop_count, :integer,
        backfill: fn id -> MyApp.Stop |> filter(trip_id == ^id) |> count() end

      add_attribute :loud, :string, backfill: fn title -> shout(title) end

      update_attribute :note, optional: false, backfill: title
    end
    """

    rows = [
      %{
        :id => generate_id(),
        :title => "Paris, France",
        :note => nil,
        :seats => 4,
        :status => :live,
        :guide => %{id: generate_id(), name: "Ann"},
        :tags => [
          %{id: generate_id(), label: "food"},
          %{id: generate_id(), label: "art"},
          %{id: generate_id(), label: "food"}
        ],
        {MyApp.Stop, :trip} => [
          %{id: generate_id(), place: "Lyon"},
          %{id: generate_id(), place: "Nice"}
        ]
      },
      %{
        :id => generate_id(),
        :title => "Rome",
        :note => "late",
        :seats => nil,
        :status => nil,
        :guide => nil,
        :tags => [],
        {MyApp.Stop, :trip} => []
      }
    ]

    fields = [
      :id,
      :title,
      :note,
      :seats,
      :status,
      {:guide, [:id, :name]},
      {:tags, [:id, :label]},
      {{MyApp.Stop, :trip}, [:id, :place]},
      :code,
      :kind,
      :banner,
      :city,
      :memo,
      :tag_count,
      :top_tag,
      :leader,
      :stop_count,
      :loud
    ]

    assert_agrees(scratch, body, MyApp.Trip, rows, [fields, fields])
  end

  test "makes rows with create backfills", %{scratch: scratch} do
    body = """
    create_entity_type MyApp.Address do
      add_attribute :street, :string
      add_attribute :city, :string, optional: true
      add_attribute :country, :string, default: "FR"
    end

    update_entity_type MyApp.Trip do
      add_relationship :address, MyApp.Address, backfill: create(street: title, city: note)
      add_relationship :leader, MyApp.Guide, backfill: create(name: title)
      update_relationship :guide, optional: false, backfill: create(name: "Guide of " <> title)

      delete_attribute :note, old_clients_get: address.city
    end
    """

    rows = [
      %{
        id: generate_id(),
        title: "Paris",
        note: "Lyon",
        guide: %{id: generate_id(), name: "Ann"}
      },
      %{id: generate_id(), title: "Rome", note: nil, guide: nil}
    ]

    made = [address: [:street, :city, :country], leader: [:name]]

    fields_by_row = [
      [:id, :title, {:guide, [:id, :name]} | made],
      [:id, :title, {:guide, [:name]} | made]
    ]

    assert_agrees(scratch, body, MyApp.Trip, rows, fields_by_row)
  end

  test "keeps a row made through a temporary to-one among the rows pointing at its source", %{
    scratch: scratch
  } do
    body = """
    create_entity_type MyApp.Address do
      add_attribute :street, :string, optional: true
      add_attribute :city, :string, optional: true

      add_relationship :trip, MyApp.Trip
    end

    update_entity_type MyApp.Trip do
      add_relationship :tmp_address, MyApp.Address,
        optional: true,
        backfill: create(street: title, city: note, trip_id: id)

      delete_relationship :tmp_address

      add_attribute :street, :string,
        optional: true,
        backfill: fn id -> MyApp.Address |> filter(trip_id == ^id) |> most_common(street) end
    end
    """

    rows = [
      %{id: generate_id(), title: "Paris", note: "Lyon"},
      %{id: generate_id(), title: "Rome", note: nil}
    ]

    fields = [:id, :title, :note, :street, {{MyApp.Address, :trip}, [:street, :city, :trip_id]}]

    assert_agrees(scratch, body, MyApp.Trip, rows, [fields, fields])
  end

  test "casts a changed type, maps a renamed enum value and widens a to-one", %{
    scratch: scratch
  } do
    body = """
    update_entity_type MyApp.Trip do
      update_attribute :seats, type: :float
      rename_enum_value :status, :live, :public
      update_relationship :guide, type: [MyApp.Guide]
    end
    """

    rows = [
      %{
        id: generate_id(),
        title: "Paris",
        seats: 3,
        status: :live,
        guide: %{id: generate_id(), name: "Ann"}
      },
      %{id: generate_id(), title: "Rome", seats: nil, status: :draft, guide: nil},
      %{id: generate_id(), title: "Oslo", seats: 0, status: nil, guide: nil}
    ]

    fields = [:id, :title, :seats, :status, {:guide, [:id, :name]}]

    assert_agrees(scratch, body, MyApp.Trip, rows, [fields, fields, fields])
  end
end
