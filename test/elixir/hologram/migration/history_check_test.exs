defmodule Hologram.Migration.HistoryCheckTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.HistoryCheck

  alias Hologram.Runtime.Deserializer
  alias Hologram.Runtime.Serializer

  @hologram_version "0.6.0"
  @path "app/migrations/20260813091522000.ex"
  @version "20260813091522000"

  @fn_body """
  update_entity_type MyApp.Task do
    add_attribute :slug, :string, backfill: fn title -> slug(title) end
  end

  @separator "-"

  defp slug(title), do: String.replace(title, " ", @separator)
  """

  @ops_body """
  create_entity_type MyApp.Task
  create_entity_type MyApp.Tag

  update_entity_type MyApp.Task do
    add_attribute :title, :string
    add_attribute :rank, :integer, backfill: 7
  end
  """

  defp edit(body, from, to) do
    assert body =~ from

    String.replace(body, from, to)
  end

  # The source holds a module name of its own, as each compile does.
  defp migration(body, version \\ @version) do
    module = compile_migration(version, body)

    Map.put(module.__hologram_migration__(), :source_code, source(inspect(module), body))
  end

  defp module_name(migration) do
    [_line, name] = Regex.run(~r/defmodule (\S+) do/, migration.source_code)

    name
  end

  # The row the migration leaves, its ops read back.
  defp record(migration, hologram_version \\ @hologram_version) do
    ops =
      migration.ops
      |> Serializer.serialize_for_storage!()
      |> Deserializer.deserialize_stored()

    %{
      applied_at: ~U[2026-08-13 09:30:00.000000Z],
      data_model_digest: "abc123",
      hologram_version: hologram_version,
      ops: ops,
      source_code: migration.source_code,
      version: migration.version
    }
  end

  defp report(recorded_body, body) do
    row =
      recorded_body
      |> migration()
      |> record()

    changed([row], [migration(body)], @hologram_version)
  end

  defp reverse_map_entries(%{"t" => "m", "d" => entries}) do
    reversed_entries =
      entries
      |> Enum.reverse()
      |> reverse_map_entries()

    %{"t" => "m", "d" => reversed_entries}
  end

  defp reverse_map_entries(%{"d" => items} = data) do
    %{data | "d" => reverse_map_entries(items)}
  end

  defp reverse_map_entries(list) when is_list(list), do: Enum.map(list, &reverse_map_entries/1)

  defp reverse_map_entries(data), do: data

  defp source(module, body) do
    """
    defmodule #{module} do
      use Hologram.Migration

    #{body}
    end
    """
  end

  describe "changed/3, files and rows" do
    test "reports nothing for the same file" do
      assert report(@ops_body, @ops_body) == []
    end

    test "reports nothing with no recorded migration" do
      assert changed([], [migration(@ops_body)], @hologram_version) == []
    end

    test "reports nothing for a pending file" do
      applied = migration(@ops_body)
      pending = migration("delete_entity_type MyApp.Tag", "20260813142237000")

      assert changed([record(applied)], [applied, pending], @hologram_version) == []
    end

    test "reports a recorded migration with no file, older than the newest one" do
      missing = migration("create_entity_type MyApp.Archive", "20260812080000000")
      present = migration(@ops_body)

      assert changed([record(missing), record(present)], [present], @hologram_version) ==
               [{:missing, "20260812080000000", nil}]
    end

    test "reports nothing for a recorded migration newer than every file" do
      present = migration(@ops_body)
      newer = migration("delete_entity_type MyApp.Tag", "20260813142237000")

      assert changed([record(present), record(newer)], [present], @hologram_version) == []
    end

    test "reports nothing for a recorded migration with no file, applied after every one with a file" do
      late = migration("create_entity_type MyApp.Archive", "20260812080000000")
      present = migration(@ops_body)
      pending = migration("delete_entity_type MyApp.Tag", "20260813142237000")
      late_row = %{record(late) | applied_at: ~U[2026-08-13 09:30:00.000001Z]}

      assert changed([late_row, record(present)], [present, pending], @hologram_version) == []
    end

    test "reports a recorded migration with no file once a later one with a file is applied" do
      missing = migration("create_entity_type MyApp.Archive", "20260812080000000")
      present = migration(@ops_body)
      later = migration("delete_entity_type MyApp.Tag", "20260813142237000")
      missing_row = %{record(missing) | applied_at: ~U[2026-08-13 09:30:00.000001Z]}
      later_row = %{record(later) | applied_at: ~U[2026-08-14 09:30:00.000000Z]}

      assert changed(
               [missing_row, record(present), later_row],
               [present, later],
               @hologram_version
             ) == [{:missing, "20260812080000000", nil}]
    end

    test "reports nothing for a recorded migration with no file when no file is applied" do
      missing = migration("create_entity_type MyApp.Archive", "20260812080000000")

      assert changed([record(missing)], [migration(@ops_body)], @hologram_version) == []
    end

    test "reports nothing for a recorded migration when there are no files" do
      row =
        @ops_body
        |> migration()
        |> record()

      assert changed([row], [], @hologram_version) == []
    end

    test "reports every migration that changed, in the order of the recorded ones" do
      missing = migration("create_entity_type MyApp.Archive", "20260812080000000")
      same = migration("create_entity_type MyApp.Label", "20260812090000000")
      recorded = migration(@ops_body)
      edited = migration("create_entity_type MyApp.Task")

      assert changed(
               [record(missing), record(same), record(recorded)],
               [same, edited],
               @hologram_version
             ) == [{:missing, "20260812080000000", nil}, {:edited, @version, @path}]
    end
  end

  describe "changed/3, ops" do
    test "reports nothing for lines that moved" do
      assert report(@ops_body, "\n\n" <> @ops_body) == []
    end

    test "reports nothing for a comment" do
      assert report(@ops_body, "# The tasks.\n" <> @ops_body) == []
    end

    test "reports nothing for a constant moved to an attribute" do
      body = "@rank 7\n" <> edit(@ops_body, "backfill: 7", "backfill: ^@rank")

      assert report(@ops_body, body) == []
    end

    test "reports nothing for the same regex, dates, floats and query backfill" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, optional: true, format: ~r/^[A-Z]+$/i
        add_attribute :due_on, :date, default: ~D[2026-08-13]
        add_attribute :ratio, :float, default: 1.0
        add_attribute :label, :string, backfill: coalesce(title, "none")
      end
      """

      assert report(body, "\n" <> body) == []
    end

    test "reports nothing for a row whose text lists map entries in another order" do
      migration = migration(@ops_body)
      json = Serializer.serialize_for_storage!(migration.ops)

      reversed_json =
        json
        |> Jason.decode!()
        |> reverse_map_entries()
        |> Jason.encode!()

      assert reversed_json != json

      row = %{record(migration) | ops: Deserializer.deserialize_stored(reversed_json)}

      assert changed([row], [migration], @hologram_version) == []
    end

    test "reports reordered ops" do
      body = """
      create_entity_type MyApp.Tag
      create_entity_type MyApp.Task

      update_entity_type MyApp.Task do
        add_attribute :title, :string
        add_attribute :rank, :integer, backfill: 7
      end
      """

      assert report(@ops_body, body) == [{:edited, @version, @path}]
    end

    test "reports an edited op" do
      body = edit(@ops_body, ":title, :string", ":title, :string, optional: true")

      assert report(@ops_body, body) == [{:edited, @version, @path}]
    end

    test "reports an edited constant" do
      assert report(@ops_body, edit(@ops_body, "backfill: 7", "backfill: 8")) ==
               [{:edited, @version, @path}]
    end

    test "reports an integer turned into the float of its value" do
      assert report(@ops_body, edit(@ops_body, "backfill: 7", "backfill: 7.0")) ==
               [{:edited, @version, @path}]
    end

    test "reports a float that lost its sign" do
      body =
        "update_entity_type MyApp.Task do\n  add_attribute :ratio, :float, default: -0.0\nend"

      assert report(body, edit(body, "-0.0", "0.0")) == [{:edited, @version, @path}]
    end

    test "reports an edited regex, its options included" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, optional: true, format: ~r/^[A-Z]+$/i
      end
      """

      assert report(body, edit(body, "A-Z", "A-Y")) == [{:edited, @version, @path}]
      assert report(body, edit(body, "/i", "/")) == [{:edited, @version, @path}]
    end

    test "reports an edited query backfill" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :label, :string, backfill: coalesce(title, "none")
      end
      """

      assert report(body, edit(body, "none", "nothing")) == [{:edited, @version, @path}]
    end

    test "reports an added op" do
      assert report(@ops_body, @ops_body <> "delete_entity_type MyApp.Tag") ==
               [{:edited, @version, @path}]
    end

    test "reports a removed op" do
      assert report(@ops_body, edit(@ops_body, "create_entity_type MyApp.Tag", "")) ==
               [{:edited, @version, @path}]
    end

    test "reports a rename rewritten as a delete and an add" do
      recorded_body = """
      update_entity_type MyApp.Task do
        rename_attribute :name, :title
      end
      """

      body = """
      update_entity_type MyApp.Task do
        delete_attribute :name
        add_attribute :title, :string
      end
      """

      assert report(recorded_body, body) == [{:edited, @version, @path}]
    end

    test "reports an edited op with no source on either side" do
      recorded = %{migration(@ops_body) | source_code: nil}
      edited = migration("create_entity_type MyApp.Task")
      sourceless = Map.delete(edited, :source_code)

      assert changed([record(recorded)], [sourceless], @hologram_version) ==
               [{:edited, @version, @path}]
    end

    test "reports ops that differ under the same Hologram version though the source doesn't" do
      %{ops: [op | rest]} = recorded = migration(@ops_body)
      row = record(%{recorded | ops: [%{op | entity_type: MyApp.Other} | rest]})

      assert changed([row], [recorded], @hologram_version) == [{:edited, @version, @path}]
    end
  end

  describe "changed/3, Elixir backfills" do
    test "reports nothing for the same file compiled as another module" do
      assert report(@fn_body, @fn_body) == []
    end

    test "reports nothing for the same old_clients_get fn compiled as another module" do
      body = """
      update_entity_type MyApp.Task do
        delete_attribute :slug, old_clients_get: fn title -> String.upcase(title) end
      end
      """

      assert report(body, body) == []

      assert report(body, edit(body, "upcase", "downcase")) == [{:edited, @version, @path}]
    end

    test "reports nothing for a comment or formatting edit" do
      body = """
      # The tasks.
      update_entity_type(MyApp.Task) do
        add_attribute(:slug, :string,
          backfill: fn(title) -> (slug(title)) end
        )
      end

      @separator("-")

      # Joins the words.
      defp slug(title) do
        (String.replace(title, " ", @separator))
      end
      """

      assert report(@fn_body, body) == []
    end

    test "reports nothing for a multi-line string read with other line endings" do
      body =
        edit(@fn_body, "@separator \"-\"", """
        @separator \"\"\"
        -
        \"\"\"\
        """)

      # The body has the line endings of this file, which a Windows checkout may hold as CRLF.
      migration = migration(body)
      lf_source = String.replace(migration.source_code, "\r\n", "\n")

      lf_migration = %{migration | source_code: lf_source}
      crlf_migration = %{migration | source_code: String.replace(lf_source, "\n", "\r\n")}

      assert changed([record(lf_migration)], [crlf_migration], @hologram_version) == []
      assert changed([record(crlf_migration)], [lf_migration], @hologram_version) == []
    end

    test "reports a line break edited to an escaped one of another kind" do
      body = edit(@fn_body, "@separator \"-\"", ~S(@separator "\n"))

      assert report(body, edit(body, ~S("\n"), ~S("\r\n"))) == [{:edited, @version, @path}]
    end

    test "reports nothing for a renamed module that calls its own function by its name" do
      migration = migration(@fn_body)
      source = edit(migration.source_code, "-> slug(title)", "-> MyApp.V#{@version}.slug(title)")

      recorded = %{
        migration
        | source_code: edit(source, module_name(migration), "MyApp.V#{@version}")
      }

      renamed = %{migration | source_code: edit(recorded.source_code, "MyApp.V", "Other.V")}

      assert changed([record(recorded)], [renamed], @hologram_version) == []
    end

    test "reports nothing for a renamed module named by an atom" do
      migration = migration(@fn_body)
      name = module_name(migration)

      recorded = %{
        migration
        | source_code: edit(migration.source_code, name, ~s(:"Elixir.MyApp.V1"))
      }

      renamed = %{
        migration
        | source_code: edit(migration.source_code, name, ~s(:"Elixir.Other.V1"))
      }

      assert changed([record(recorded)], [renamed], @hologram_version) == []
    end

    test "reports a nil edited to the module's own name" do
      migration = migration(@fn_body)
      source = edit(migration.source_code, "-> slug(title)", "-> nil")
      own_name = module_name(migration)
      own_name_source = edit(source, "-> nil", "-> #{own_name}")

      row = record(%{migration | source_code: source})
      edited = %{migration | source_code: own_name_source}

      assert changed([row], [edited], @hologram_version) == [{:edited, @version, @path}]
    end

    test "reports nothing for redundant parentheses around an operator" do
      body = edit(@fn_body, "slug(title) end", "if !title, do: \"\", else: slug(title) end")

      assert report(body, edit(body, "if !title", "if (!title)")) == []
    end

    test "reports nothing for an added or edited doc or spec" do
      body =
        "@moduledoc false\n" <>
          edit(@fn_body, "defp slug(title)", """
          @doc "Joins the words."
          @spec slug(String.t()) :: String.t()
          def slug(title)\
          """)

      recorded_body = edit(@fn_body, "defp slug", "def slug")

      assert report(recorded_body, body) == []
      assert report(body, edit(body, "Joins", "Hyphenates")) == []
      assert report(body, edit(body, "@moduledoc false", "@moduledoc \"Slugs.\"")) == []
    end

    test "reports nothing for an added or edited type or typedoc" do
      types = """
      @typedoc "A title."
      @type title :: String.t()
      @typep slug :: String.t()
      @opaque words :: {title(), slug()}

      """

      body = types <> @fn_body

      assert report(@fn_body, body) == []
      assert report(body, edit(body, "A title", "The title")) == []
      assert report(body, edit(body, "title :: String.t()", "title :: binary()")) == []
      assert report(body, edit(body, "slug :: String.t()", "slug :: binary()")) == []
      assert report(body, edit(body, "{title(), slug()}", "{slug(), title()}")) == []
    end

    test "reports an edited fn body" do
      body = edit(@fn_body, "-> slug(title)", "-> slug(title <> \"!\")")

      assert report(@fn_body, body) == [{:edited, @version, @path}]
    end

    test "reports an edited helper" do
      body = edit(@fn_body, "String.replace(title, \" \"", "String.replace(title, \"_\"")

      assert report(@fn_body, body) == [{:edited, @version, @path}]
    end

    test "reports an edited attribute" do
      body = edit(@fn_body, "@separator \"-\"", "@separator \"+\"")

      assert report(@fn_body, body) == [{:edited, @version, @path}]
    end

    test "reports a fn reading other fields" do
      body = edit(@fn_body, "fn title -> slug(title)", "fn name -> slug(name)")

      assert report(@fn_body, body) == [{:edited, @version, @path}]
    end

    test "reports two fns that swapped" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> String.downcase(title) end
        add_attribute :code, :string, backfill: fn title -> String.upcase(title) end
      end
      """

      swapped_body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> String.upcase(title) end
        add_attribute :code, :string, backfill: fn title -> String.downcase(title) end
      end
      """

      assert report(body, swapped_body) == [{:edited, @version, @path}]
    end

    test "reports a backfill edited from a fn to a constant" do
      body = edit(@fn_body, "fn title -> slug(title) end", "\"none\"")

      assert report(body, @fn_body) == [{:edited, @version, @path}]
      assert report(@fn_body, body) == [{:edited, @version, @path}]
    end

    test "reports an edited helper of a fn that options given as a map hold" do
      migration = migration(@fn_body)
      ops = Enum.map(migration.ops, &%{&1 | opts: Map.new(&1.opts)})
      recorded = %{migration | ops: ops}

      edited = %{
        recorded
        | source_code: edit(recorded.source_code, "@separator \"-\"", "@separator \"+\"")
      }

      assert changed([record(recorded)], [recorded], @hologram_version) == []

      assert changed([record(recorded)], [edited], @hologram_version) ==
               [{:edited, @version, @path}]
    end

    test "reports nothing when the recorded source is missing" do
      recorded = %{migration(@fn_body) | source_code: nil}
      body = edit(@fn_body, "@separator \"-\"", "@separator \"+\"")

      assert changed([record(recorded)], [migration(body)], @hologram_version) == []
    end

    test "reports nothing when the file's source is missing" do
      recorded = migration(@fn_body)
      body = edit(@fn_body, "@separator \"-\"", "@separator \"+\"")
      edited = migration(body)

      assert changed([record(recorded)], [%{edited | source_code: nil}], @hologram_version) == []

      assert changed([record(recorded)], [Map.delete(edited, :source_code)], @hologram_version) ==
               []
    end

    test "reports a recorded source that doesn't parse, unless the file holds the same text" do
      migration = migration(@fn_body)
      unparsable = %{migration | source_code: "defmodule ("}

      assert changed([record(unparsable)], [migration], @hologram_version) ==
               [{:edited, @version, @path}]

      assert changed([record(unparsable)], [unparsable], @hologram_version) == []
    end

    test "compares the source of a file that opens with other code than its module" do
      migration = migration(@fn_body)
      aliased = %{migration | source_code: "alias MyApp.Task\n\n" <> migration.source_code}

      renamed = %{
        aliased
        | source_code: edit(aliased.source_code, "defmodule ", "defmodule Other.")
      }

      assert changed([record(aliased)], [renamed], @hologram_version) == []

      assert changed([record(aliased)], [migration], @hologram_version) ==
               [{:edited, @version, @path}]
    end
  end

  describe "changed/3, rows of another Hologram version" do
    setup do
      %{ops: ops} = migration = migration(@ops_body)

      # The ops as another release would spell them.
      row = record(%{migration | ops: Enum.map(ops, &Map.put(&1, :kind, :other))}, "0.5.0")

      [migration: migration, row: row]
    end

    test "reports nothing for ops spelled differently when the source is the same", %{
      migration: migration,
      row: row
    } do
      assert changed([row], [migration], @hologram_version) == []
    end

    test "reports nothing for ops spelled differently when the source differs in a comment", %{
      row: row
    } do
      commented = migration("# The tasks.\n" <> @ops_body)

      assert changed([row], [commented], @hologram_version) == []
    end

    test "reports ops that differ when the source differs", %{row: row} do
      body = edit(@ops_body, "backfill: 7", "backfill: 8")
      edited = migration(body)

      assert changed([row], [edited], @hologram_version) == [{:edited, @version, @path}]
    end

    test "reports ops that differ when either source is missing", %{
      migration: migration,
      row: row
    } do
      report = [{:edited, @version, @path}]

      assert changed([%{row | source_code: nil}], [migration], @hologram_version) == report
      assert changed([row], [%{migration | source_code: nil}], @hologram_version) == report
    end

    test "reports nothing for the same ops" do
      migration = migration(@ops_body)

      assert changed([record(migration, "0.5.0")], [migration], @hologram_version) == []
    end

    test "reports an edited helper of an Elixir backfill" do
      row =
        @fn_body
        |> migration()
        |> record("0.5.0")

      body = edit(@fn_body, "@separator \"-\"", "@separator \"+\"")

      assert changed([row], [migration(body)], @hologram_version) ==
               [{:edited, @version, @path}]
    end
  end
end
