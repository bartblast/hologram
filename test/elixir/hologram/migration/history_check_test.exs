defmodule Hologram.Migration.HistoryCheckTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.HistoryCheck

  alias Hologram.Migration.Compactor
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

  # The draft compiled from the given body, whose first line is an alias, with its source holding
  # that line above the module instead, on the lines its ops are on - or, given another line, that
  # line above the module and the body compiled whole.
  # The migration with the given line above its module, the line's __MODULE__ naming the module.
  defp named_self_alias_migration(alias_line \\ "alias __MODULE__, as: Self") do
    migration = file_scope_alias_migration(@fn_body, alias_line)
    named = edit(migration.source_code, "alias __MODULE__", "alias #{module_name(migration)}")

    %{migration | source_code: named}
  end

  # The draft migration finalized: its module renamed to a versioned one, as finalizing renames it.
  defp finalized(migration) do
    {:ok, source_code, _module} =
      Compactor.rename_module(migration.source_code, "V#{@version}", [])

    %{migration | source_code: source_code}
  end

  # The migration with its module named MyApp.Migrations.Draft and its alias of __MODULE__ as Self,
  # through which it calls its functions, written as the given alias and the name it gives.
  defp named_draft(migration, alias_line, self_name) do
    source_code =
      migration.source_code
      |> edit(module_name(migration), "MyApp.Migrations.Draft")
      |> edit("alias __MODULE__, as: Self", alias_line)
      |> edit("Self.", self_name <> ".")

    %{migration | source_code: source_code}
  end

  # The migration with its module named MyApp.Migrations.Draft and its calls on __MODULE__ made
  # through the atom naming that module.
  defp called_through_atom(migration) do
    source_code =
      migration.source_code
      |> edit(module_name(migration), "MyApp.Migrations.Draft")
      |> edit("__MODULE__.", ~s(:"Elixir.MyApp.Migrations.Draft".))

    %{migration | source_code: source_code}
  end

  # The migration with its module named MyApp.Migrations.Draft and its delegations to __MODULE__
  # made to the atom naming that module.
  defp delegated_to_atom(migration) do
    source_code =
      migration.source_code
      |> edit(module_name(migration), "MyApp.Migrations.Draft")
      |> edit("to: __MODULE__", ~s(to: :"Elixir.MyApp.Migrations.Draft"))

    %{migration | source_code: source_code}
  end

  # The migration with its module named MyApp.Migrations.Draft and its aliases of __MODULE__ made
  # aliases of the atom naming that module.
  defp aliased_atom(migration) do
    source_code =
      migration.source_code
      |> edit(module_name(migration), "MyApp.Migrations.Draft")
      |> edit("alias __MODULE__", ~s(alias :"Elixir.MyApp.Migrations.Draft"))

    %{migration | source_code: source_code}
  end

  defp file_scope_alias_migration(body, alias_line \\ nil) do
    {alias_line, compiled_body} =
      if alias_line do
        {alias_line, "# " <> alias_line <> "\n" <> body}
      else
        [first_line, rest] = String.split(body, "\n", parts: 2)
        {first_line, first_line <> "\n" <> rest}
      end

    migration = migration(compiled_body, "draft")
    module = module_name(migration)
    [_first_line, rest] = String.split(compiled_body, "\n", parts: 2)

    source_code = """
    #{alias_line}
    defmodule #{module} do
      use Hologram.Migration

    #{rest}
    end
    """

    %{migration | source_code: source_code}
  end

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

  describe "same_fn_code?/4" do
    # The applied draft's row, its ops read back, and a draft of the given body.
    # Compares the draft's leading ops, as many as the row holds, the way the dev migrator does.
    defp same_fn_code_of?(applied_body, body) do
      row =
        applied_body
        |> migration("draft")
        |> record()

      draft = migration(body, "draft")
      leading_ops = Enum.take(draft.ops, length(row.ops))

      same_fn_code?(row.ops, row.source_code, leading_ops, draft.source_code)
    end

    test "is true for the same fns compiled as another module, written otherwise" do
      body = """
      # The tasks.
      update_entity_type(MyApp.Task) do
        add_attribute(:slug, :string,
          backfill: fn(title) -> (slug(title)) end
        )
      end

      @separator "-"

      defp slug(title) do
        String.replace(title, " ", @separator)
      end
      """

      assert same_fn_code_of?(@fn_body, body)
    end

    test "is false for an edited fn" do
      body = edit(@fn_body, "fn title -> slug(title) end", "fn title -> String.upcase(title) end")

      refute same_fn_code_of?(@fn_body, body)
    end

    test "is false for an fn whose integer became a float" do
      body =
        edit(@fn_body, "fn title -> slug(title) end", "fn title -> title <> to_string(1) end")

      refute same_fn_code_of?(body, edit(body, "to_string(1)", "to_string(1.0)"))
    end

    test "is false for an edited old_clients_get fn" do
      body = """
      update_entity_type MyApp.Task do
        delete_attribute :slug, old_clients_get: fn title -> String.upcase(title) end
      end
      """

      refute same_fn_code_of?(body, edit(body, "upcase", "downcase"))
    end

    test "is false for an edited function the fn calls" do
      body = edit(@fn_body, "String.replace(", "String.replace_leading(")

      refute same_fn_code_of?(@fn_body, body)
    end

    test "is false for a function the fn calls through another one, edited" do
      applied_body = edit(@fn_body, "String.replace(", "join(")
      helper = "\ndefp join(title, a, b), do: String.replace(title, a, b)\n"

      refute same_fn_code_of?(
               applied_body <> helper,
               applied_body <> edit(helper, "String.replace(", "String.replace_leading(")
             )
    end

    test "is false for an edited attribute a function the fn calls reads" do
      body = edit(@fn_body, "@separator \"-\"", "@separator \"+\"")

      refute same_fn_code_of?(@fn_body, body)
    end

    test "is false for an edited attribute a function the fn calls reads with parentheses" do
      applied_body = edit(@fn_body, ", @separator)", ", @separator())")
      body = edit(applied_body, "@separator \"-\"", "@separator \"+\"")

      assert same_fn_code_of?(applied_body, applied_body)
      refute same_fn_code_of?(applied_body, body)
    end

    test "is true for an edited function no fn calls" do
      helper = "\ndefp other(title), do: String.upcase(title)\n"

      assert same_fn_code_of?(@fn_body <> helper, @fn_body <> edit(helper, "upcase", "downcase"))
    end

    test "is true for an fn written past the ones compared" do
      applied_body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> String.upcase(title) end
      end
      """

      body =
        applied_body <>
          """

          update_entity_type MyApp.Task do
            add_attribute :code, :string, backfill: fn title -> String.downcase(title) end
          end
          """

      assert same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited function the fn calls on __MODULE__" do
      applied_body =
        @fn_body
        |> edit("-> slug(title)", "-> __MODULE__.slug(title)")
        |> edit("defp slug", "def slug")

      body = edit(applied_body, "String.replace(", "String.replace_leading(")

      refute same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited function the fn calls through an atom naming the module" do
      applied_body =
        @fn_body
        |> edit("-> slug(title)", "-> __MODULE__.slug(title)")
        |> edit("defp slug", "def slug")

      body = edit(applied_body, "String.replace(", "String.replace_leading(")

      row =
        applied_body
        |> migration("draft")
        |> called_through_atom()
        |> record()

      draft =
        body
        |> migration("draft")
        |> called_through_atom()

      refute same_fn_code?(row.ops, row.source_code, draft.ops, draft.source_code)
    end

    test "is true for the draft finalized, with a function the fn calls through an atom naming the module" do
      draft =
        @fn_body
        |> edit("-> slug(title)", "-> __MODULE__.slug(title)")
        |> edit("defp slug", "def slug")
        |> migration("draft")
        |> called_through_atom()

      assert same_fn_code?(draft.ops, draft.source_code, draft.ops, finalized(draft).source_code)
    end

    test "is false for an edited function the fn calls through a delegation to an atom naming the module" do
      applied_body =
        @fn_body
        |> edit("-> slug(title)", "-> dashed(title)")
        |> edit("defp slug", "defdelegate dashed(title), to: __MODULE__, as: :slug\n\ndef slug")

      body = edit(applied_body, "String.replace(", "String.replace_leading(")

      row =
        applied_body
        |> migration("draft")
        |> delegated_to_atom()
        |> record()

      draft =
        body
        |> migration("draft")
        |> delegated_to_atom()

      refute same_fn_code?(row.ops, row.source_code, draft.ops, draft.source_code)
    end

    test "is true for the draft finalized, with a function the fn calls through a delegation to an atom naming the module" do
      draft =
        @fn_body
        |> edit("-> slug(title)", "-> dashed(title)")
        |> edit("defp slug", "defdelegate dashed(title), to: __MODULE__, as: :slug\n\ndef slug")
        |> migration("draft")
        |> delegated_to_atom()

      assert same_fn_code?(draft.ops, draft.source_code, draft.ops, finalized(draft).source_code)
    end

    test "is true for the draft finalized, with a function the fn calls through an alias of an atom naming the module" do
      draft =
        ("alias __MODULE__, as: Self\n\n" <>
           (@fn_body
            |> edit("-> slug(title)", "-> Self.slug(title)")
            |> edit("defp slug", "def slug")))
        |> migration("draft")
        |> aliased_atom()

      assert same_fn_code?(draft.ops, draft.source_code, draft.ops, finalized(draft).source_code)
    end

    test "is false for an edited guard the fn calls" do
      applied_body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> if short?(title), do: title, else: "x" end
      end

      defguardp short?(title) when byte_size(title) < 5
      """

      refute same_fn_code_of?(applied_body, edit(applied_body, "< 5", "< 9"))
    end

    test "is false for an edited attribute an attribute the fn's function reads reads" do
      applied_body = edit(@fn_body, "@separator \"-\"", "@base \"-\"\n\n@separator @base")

      refute same_fn_code_of?(applied_body, edit(applied_body, "@base \"-\"", "@base \"+\""))
    end

    test "is false for an edited alias the value of an attribute the fn reads uses" do
      applied_body = """
      alias String, as: Text

      @label inspect(Text)

      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> title <> @label end
      end
      """

      refute same_fn_code_of?(applied_body, edit(applied_body, "alias String,", "alias Integer,"))
    end

    test "compares the value an attribute has where the fn reads it" do
      applied_body = """
      @separator "-"

      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> title <> @separator end
      end

      @separator "+"

      def separator, do: @separator
      """

      # The same lines, the reassignment moved above the op.
      moved_body = """
      @separator "-"
      @separator "+"
      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> title <> @separator end
      end



      def separator, do: @separator
      """

      # The same lines, the reassignment below the op taken out.
      trimmed_body = edit(applied_body, "@separator \"+\"", "")

      refute same_fn_code_of?(applied_body, moved_body)
      assert same_fn_code_of?(applied_body, trimmed_body)
    end

    test "is true for an edited function named as a variable the fn reads" do
      applied_body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> String.upcase(title) end
      end

      def title(text), do: String.upcase(text)
      """

      assert same_fn_code_of?(applied_body, edit(applied_body, "upcase(text)", "downcase(text)"))
    end

    test "reads the fns from the migration module, not a module above it" do
      draft = migration(@fn_body, "draft")

      # Another module on the first line, which keeps the lines the ops are on.
      source =
        String.replace(
          draft.source_code,
          ~r/^defmodule /,
          "defmodule MyApp.Migrations.Helper, do: nil; defmodule "
        )

      edited_source = edit(source, "fn title -> slug(title) end", "fn title -> title end")

      assert same_fn_code?(draft.ops, draft.source_code, draft.ops, source)
      refute same_fn_code?(draft.ops, draft.source_code, draft.ops, edited_source)
    end

    test "compares the whole sources when an op's fn isn't on its line" do
      draft = migration(@fn_body, "draft")

      # The lines moved, so the ops' lines don't find their fns.
      source = "\n" <> draft.source_code

      edited_source =
        "\n" <> edit(draft.source_code, "String.replace(", "String.replace_leading(")

      other_source = "\n" <> draft.source_code <> "\ndefmodule MyApp.Migrations.Helper, do: nil\n"

      assert same_fn_code?(draft.ops, source, draft.ops, source)
      refute same_fn_code?(draft.ops, source, draft.ops, edited_source)
      refute same_fn_code?(draft.ops, source, draft.ops, other_source)
    end

    test "is true for a function of another arity added under the name of one the fn calls" do
      helper = "\ndef slug(title, separator), do: String.replace(title, \" \", separator)\n"

      assert same_fn_code_of?(@fn_body, @fn_body <> helper)
    end

    test "is false for an edited clause of a function the fn calls with a default argument left out" do
      applied_body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> slug(title) end
      end

      defp slug(title, separator \\\\ "-")

      defp slug(title, separator), do: String.replace(title, " ", separator)
      """

      body = edit(applied_body, "String.replace(", "String.replace_leading(")

      refute same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited function the fn pipes into or captures" do
      piped_body =
        edit(@fn_body, "fn title -> slug(title) end", "fn title -> title |> slug() end")

      kernel_piped_body =
        edit(@fn_body, "fn title -> slug(title) end", "fn title -> Kernel.|>(title, slug()) end")

      captured_body =
        edit(
          @fn_body,
          "fn title -> slug(title) end",
          "fn title -> Enum.map_join([title], &slug/1) end"
        )

      for applied_body <- [piped_body, kernel_piped_body, captured_body] do
        body = edit(applied_body, "String.replace(", "String.replace_leading(")

        refute same_fn_code_of?(applied_body, body)
      end
    end

    test "is false for an import above the op swapped for one of another module" do
      applied_body = """
      import Integer, only: [pow: 2]

      update_entity_type MyApp.Task do
        add_attribute :rank_squared, :integer, backfill: fn rank -> pow(rank, 2) end
      end
      """

      body = edit(applied_body, "import Integer,", "import :math,")

      refute same_fn_code_of?(applied_body, body)
    end

    test "is true for an import above the op of functions the fn doesn't call" do
      body = "import Integer, only: [pow: 2]\n" <> @fn_body <> "\ndef squared(n), do: pow(n, 2)\n"

      assert same_fn_code_of?("\n" <> @fn_body, body)
    end

    test "is true for an import of a whole module added above the op for a new op" do
      applied_body = """

      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> String.upcase(title) end
      end
      """

      body =
        """
        import Bitwise
        update_entity_type MyApp.Task do
          add_attribute :code, :string, backfill: fn title -> String.upcase(title) end
        end

        update_entity_type MyApp.Task do
          add_attribute :parity, :integer, backfill: fn rank -> band(rank, 1) end
        end
        """

      assert same_fn_code_of?(applied_body, body)
    end

    test "is true for an import of a whole module added above an fn whose functions use for and anonymous calls" do
      applied_body = """

      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> slug(title) end
      end

      defp slug(title) do
        downcase = &String.downcase/1
        Enum.join(for word <- String.split(title), do: downcase.(word))
      end
      """

      body =
        "import Bitwise" <>
          applied_body <>
          """

          update_entity_type MyApp.Task do
            add_attribute :parity, :integer, backfill: fn rank -> band(rank, 1) end
          end
          """

      assert same_fn_code_of?(applied_body, body)
    end

    test "is true for an alias of modules nested in the module added above the op" do
      body = "alias __MODULE__.{Slugs, Codes}, warn: false" <> "\n" <> @fn_body

      assert same_fn_code_of?("\n" <> @fn_body, body)
    end

    test "is true for an import above the op given another function for a new op" do
      applied_body = """
      import Integer, only: [pow: 2]

      update_entity_type MyApp.Task do
        add_attribute :rank_squared, :integer, backfill: fn rank -> pow(rank, 2) end
      end
      """

      body =
        edit(applied_body, "only: [pow: 2]", "only: [pow: 2, mod: 2]") <>
          """

          update_entity_type MyApp.Task do
            add_attribute :parity, :integer, backfill: fn rank -> mod(rank, 2) end
          end
          """

      assert same_fn_code_of?(applied_body, body)
    end

    test "is false for an alias above the op swapped for one of another module" do
      applied_body = """
      alias Integer, as: N

      update_entity_type MyApp.Task do
        add_attribute :rank_text, :string, backfill: fn rank -> N.to_string(rank) end
      end
      """

      body = edit(applied_body, "alias Integer,", "alias Float,")

      refute same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited alias another alias the fn uses names its module by" do
      applied_body = """
      alias Kernel, as: Base
      alias Base, as: Text

      update_entity_type MyApp.Task do
        add_attribute :rank_text, :string, backfill: fn rank -> Text.to_string(rank) end
      end
      """

      body = edit(applied_body, "alias Kernel,", "alias Macro,")

      assert same_fn_code_of?(applied_body, applied_body)
      refute same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited alias an import the fn calls through names its module by" do
      applied_body = """
      import Kernel, except: [to_string: 1]
      alias String.Chars, as: Text
      import Text, only: [to_string: 1]

      update_entity_type MyApp.Task do
        add_attribute :rank_text, :string, backfill: fn rank -> to_string(rank) end
      end
      """

      body = edit(applied_body, "alias String.Chars,", "alias Macro,")

      assert same_fn_code_of?(applied_body, applied_body)
      refute same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited whole import answering a call the Kernel import leaves out" do
      applied_body = """
      import Kernel, except: [to_string: 1]
      import String.Chars

      update_entity_type MyApp.Task do
        add_attribute :rank_text, :string, backfill: fn rank -> to_string(rank) end
      end
      """

      body = edit(applied_body, "import String.Chars", "import Macro")

      assert same_fn_code_of?(applied_body, applied_body)
      refute same_fn_code_of?(applied_body, body)
    end

    test "is true for an edited whole import when the Kernel import leaves the call in" do
      applied_body = """
      import Kernel, except: [to_charlist: 1]
      import Enum

      update_entity_type MyApp.Task do
        add_attribute :rank_text, :string, backfill: fn rank -> to_string(rank) end
      end
      """

      body = edit(applied_body, "import Enum", "import Map")

      assert same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited require with as: the fn calls through" do
      applied_body = """
      require String.Chars, as: Text

      update_entity_type MyApp.Task do
        add_attribute :rank_text, :string, backfill: fn rank -> Text.to_string(rank) end
      end
      """

      body = edit(applied_body, "require String.Chars,", "require Macro,")

      assert same_fn_code_of?(applied_body, applied_body)
      refute same_fn_code_of?(applied_body, body)
    end

    test "is true for a require with as: the fn doesn't call through, edited" do
      applied_body = """
      require String.Chars, as: Text

      update_entity_type MyApp.Task do
        add_attribute :rank_text, :string, backfill: fn rank -> Integer.to_string(rank) end
      end
      """

      body = edit(applied_body, "require String.Chars,", "require Macro,")

      assert same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited function the fn calls through an alias of the module" do
      applied_body =
        "alias __MODULE__, as: M\n" <>
          (@fn_body
           |> edit("-> slug(title)", "-> M.slug(title)")
           |> edit("defp slug", "def slug"))

      body = edit(applied_body, "String.replace(", "String.replace_leading(")

      refute same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited alias an import named through a require with as: stands for" do
      applied_body = """
      import Kernel, except: [to_string: 1]
      require String.Chars, as: Text
      import Text, only: [to_string: 1]

      update_entity_type MyApp.Task do
        add_attribute :rank_text, :string, backfill: fn rank -> to_string(rank) end
      end
      """

      body = edit(applied_body, "require String.Chars,", "require Macro,")

      assert same_fn_code_of?(applied_body, applied_body)
      refute same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited function the fn calls through an alias of an alias of the module" do
      applied_body =
        "alias __MODULE__, as: Self\nalias Self, as: AlsoSelf\n" <>
          (@fn_body
           |> edit("-> slug(title)", "-> AlsoSelf.slug(title)")
           |> edit("defp slug", "def slug"))

      body = edit(applied_body, "String.replace(", "String.replace_leading(")

      refute same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited alias inside an if around the op" do
      applied_body = """
      if true do
        alias String.Chars, as: Text

        update_entity_type MyApp.Task do
          add_attribute :rank_text, :string, backfill: fn rank -> Text.to_string(rank) end
        end
      end
      """

      body = edit(applied_body, "alias String.Chars,", "alias Macro,")

      assert same_fn_code_of?(applied_body, applied_body)
      refute same_fn_code_of?(applied_body, body)
    end

    test "is true for a function the fn calls holding aliases of other modules, with an op written past it" do
      applied_body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> decorate(title) end
      end

      defp decorate(title) do
        alias String.Chars, as: Text
        alias Enum, as: Items
        Text.to_string(Items.join([title]))
      end
      """

      body =
        applied_body <>
          """

          update_entity_type MyApp.Task do
            add_attribute :code, :string, backfill: fn title -> String.downcase(title) end
          end
          """

      assert same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited function the fn calls through an alias of the module inside a function it calls" do
      applied_body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> decorate(title) end
      end

      defp decorate(title) do
        alias __MODULE__, as: Self
        Self.label(title)
      end

      def label(title), do: title <> "!"
      """

      body = edit(applied_body, ~s(title <> "!"), ~s(title <> "?"))

      assert same_fn_code_of?(applied_body, applied_body)
      refute same_fn_code_of?(applied_body, body)
    end

    test "is false for an edited function the fn calls through an alias of a namespace the module sits in, inside a function it calls" do
      applied_body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> decorate(title) end
      end

      defp decorate(title) do
        alias __MODULE__, as: Self
        Self.label(title)
      end

      def label(title), do: title <> "!"
      """

      body = edit(applied_body, ~s(title <> "!"), ~s(title <> "?"))

      row =
        applied_body
        |> migration("draft")
        |> named_draft("alias MyApp.Migrations, as: Parent", "Parent.Draft")
        |> record()

      draft =
        named_draft(
          migration(body, "draft"),
          "alias MyApp.Migrations, as: Parent",
          "Parent.Draft"
        )

      assert same_fn_code?(row.ops, row.source_code, row.ops, row.source_code)
      refute same_fn_code?(row.ops, row.source_code, draft.ops, draft.source_code)
    end

    test "is false for an edited function the fn calls through a multi-alias of the module inside a function it calls" do
      applied_body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> decorate(title) end
      end

      defp decorate(title) do
        alias __MODULE__, as: Self
        Self.label(title)
      end

      def label(title), do: title <> "!"
      """

      body = edit(applied_body, ~s(title <> "!"), ~s(title <> "?"))

      row =
        applied_body
        |> migration("draft")
        |> named_draft("alias MyApp.Migrations.{Draft}", "Draft")
        |> record()

      draft = named_draft(migration(body, "draft"), "alias MyApp.Migrations.{Draft}", "Draft")

      assert same_fn_code?(row.ops, row.source_code, row.ops, row.source_code)
      refute same_fn_code?(row.ops, row.source_code, draft.ops, draft.source_code)
    end

    test "is true for the draft finalized, with a function the fn calls holding a multi-alias of a module nested in it" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> decorate(title) end
      end

      defp decorate(title) do
        alias String.{Chars}
        Chars.to_string(title)
      end
      """

      migration = migration(body, "draft")

      source_code =
        migration.source_code
        |> edit(module_name(migration), "MyApp.Migrations.Draft")
        |> edit("alias String.{Chars}", "alias MyApp.Migrations.{Draft.Sub, Chars}")

      draft = %{migration | source_code: source_code}

      assert same_fn_code?(draft.ops, draft.source_code, draft.ops, finalized(draft).source_code)
    end

    test "is false for an edited alias above the module" do
      applied_body = """
      alias String.Chars, as: Text

      update_entity_type MyApp.Task do
        add_attribute :rank_text, :string, backfill: fn rank -> Text.to_string(rank) end
      end
      """

      applied = file_scope_alias_migration(applied_body)

      draft =
        file_scope_alias_migration(edit(applied_body, "alias String.Chars,", "alias Macro,"))

      assert same_fn_code?(applied.ops, applied.source_code, applied.ops, applied.source_code)
      refute same_fn_code?(applied.ops, applied.source_code, draft.ops, draft.source_code)
    end

    # As finalizing the draft leaves an alias of it above the module: naming the versioned module.
    test "is true for an alias above the module naming the module itself, in another module" do
      applied = named_self_alias_migration()
      draft = named_self_alias_migration()

      assert same_fn_code?(applied.ops, applied.source_code, draft.ops, draft.source_code)
    end

    test "is true for the draft finalized, with an alias of it above the module" do
      draft = named_self_alias_migration("alias __MODULE__")

      assert same_fn_code?(draft.ops, draft.source_code, draft.ops, finalized(draft).source_code)
    end

    test "is true for the draft finalized, with an alias of it and a function the fn calls holding an alias" do
      body = """
      alias __MODULE__

      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> decorate(title) end
      end

      defp decorate(title) do
        alias String.Chars, as: Text
        Text.to_string(title)
      end
      """

      draft = migration(body, "draft")

      assert same_fn_code?(draft.ops, draft.source_code, draft.ops, finalized(draft).source_code)
    end

    test "is true for functions the fn calls moved around each other" do
      applied_body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> title |> trimmed() |> slug() end
      end

      defp trimmed(title), do: String.trim(title)

      defp slug(title), do: String.replace(title, " ", "-")
      """

      body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> title |> trimmed() |> slug() end
      end

      defp slug(title), do: String.replace(title, " ", "-")

      defp trimmed(title), do: String.trim(title)
      """

      assert same_fn_code_of?(applied_body, body)
    end

    test "compares the whole sources when a function is defined in a way that can't be read" do
      applied_body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> slug(title) end
      end

      def unquote(:slug)(title), do: String.replace(title, " ", "-")
      """

      helper = "\ndef other(title), do: String.upcase(title)\n"

      refute same_fn_code_of?(applied_body, edit(applied_body, "\"-\"", "\"+\""))
      refute same_fn_code_of?(applied_body, applied_body <> helper)
    end

    test "compares the whole sources when an attribute is set inside another statement" do
      applied_body = edit(@fn_body, "@separator \"-\"", "if true, do: @separator \"-\"")

      refute same_fn_code_of?(applied_body, edit(applied_body, "\"-\"", "\"+\""))
    end

    test "is false for an edited function an attribute the fn reads captures" do
      applied_body = """
      def up(title), do: String.upcase(title)

      @transform &__MODULE__.up/1

      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> @transform.(title) end
      end
      """

      refute same_fn_code_of?(applied_body, edit(applied_body, "upcase", "downcase"))
    end

    test "is false for an edited function the fn calls through a delegation to the module" do
      applied_body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> up(title) end
      end

      defdelegate up(title), to: __MODULE__, as: :real_up

      def real_up(title), do: String.upcase(title)
      """

      refute same_fn_code_of?(applied_body, edit(applied_body, "upcase", "downcase"))
    end

    test "compares the whole sources when an attribute is set through Module" do
      applied_body =
        edit(@fn_body, "@separator \"-\"", "Module.put_attribute(__MODULE__, :separator, \"-\")")

      refute same_fn_code_of?(applied_body, edit(applied_body, "\"-\")", "\"+\")"))
    end

    test "compares the whole sources when an attribute is set through Elixir.Module" do
      applied_body =
        edit(
          @fn_body,
          "@separator \"-\"",
          "Elixir.Module.put_attribute(__MODULE__, :separator, \"-\")"
        )

      refute same_fn_code_of?(applied_body, edit(applied_body, "\"-\")", "\"+\")"))
    end

    test "compares the whole sources when an attribute is set through the Module atom" do
      applied_body =
        edit(
          @fn_body,
          "@separator \"-\"",
          ":\"Elixir.Module\".put_attribute(__MODULE__, :separator, \"-\")"
        )

      refute same_fn_code_of?(applied_body, edit(applied_body, "\"-\")", "\"+\")"))
    end

    test "compares the whole sources when an attribute is set through an alias of Module" do
      applied_body =
        edit(
          @fn_body,
          "@separator \"-\"",
          "alias Module, as: Attr\n\nAttr.put_attribute(__MODULE__, :separator, \"-\")"
        )

      refute same_fn_code_of?(applied_body, edit(applied_body, "\"-\")", "\"+\")"))
    end

    test "compares the whole sources when an attribute is set through an import of Module" do
      applied_body =
        edit(
          @fn_body,
          "@separator \"-\"",
          "import Module, only: [put_attribute: 3]\n\nput_attribute(__MODULE__, :separator, \"-\")"
        )

      refute same_fn_code_of?(applied_body, edit(applied_body, "\"-\")", "\"+\")"))
    end

    test "is false for an edited default of the module's struct the fn builds" do
      applied_body = """
      defstruct separator: "-"

      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> title <> %__MODULE__{}.separator end
      end
      """

      refute same_fn_code_of?(applied_body, edit(applied_body, "\"-\"", "\"+\""))
    end

    test "is true for the module renamed, its uses in the fns with it" do
      draft = migration(@fn_body, "draft")

      # The fn calling its helper by the module's name, which the compile in memory can't give.
      draft_source =
        draft.source_code
        |> String.replace(module_name(draft), "MyApp.Migrations.Draft")
        |> edit(
          "fn title -> slug(title)",
          "fn title -> Elixir.MyApp.Migrations.Draft.slug(title)"
        )

      finalized_source = String.replace(draft_source, ".Draft", ".V20260813091522000")

      other_source =
        edit(draft_source, "-> Elixir.MyApp.Migrations.Draft.", "-> MyApp.Migrations.Other.")

      assert same_fn_code?(draft.ops, draft_source, draft.ops, finalized_source)
      refute same_fn_code?(draft.ops, draft_source, draft.ops, other_source)
    end

    test "is false for ops holding an Elixir fn when either source is missing" do
      row = record(migration(@fn_body, "draft"))
      draft = migration(@fn_body, "draft")

      refute same_fn_code?(row.ops, nil, draft.ops, draft.source_code)
      refute same_fn_code?(row.ops, row.source_code, draft.ops, nil)
    end

    test "is true for ops holding no Elixir fn when either source is missing" do
      row = record(migration(@ops_body, "draft"))
      draft = migration(@ops_body, "draft")

      assert same_fn_code?(row.ops, nil, draft.ops, draft.source_code)
      assert same_fn_code?(row.ops, row.source_code, draft.ops, nil)
    end
  end

  describe "same_formatted_fn_code?/5" do
    # As a formatter plugin can: an fn rewritten, and lines moved.
    defp rewriting_format(text) do
      text
      |> String.replace("fn title -> slug(title) end", "fn title -> title |> slug() end")
      |> then(&Regex.replace(~r/use Hologram.Migration\n+/, &1, "use Hologram.Migration\n\n\n\n"))
    end

    test "is true for an fn the formatter rewrote on one side, its op on another line there" do
      applied = migration(@fn_body, "draft")

      # Its op moved down, and a helper no fn calls, which only a compare of the whole sources would
      # count.
      finalized =
        "\n\n"
        |> Kernel.<>(@fn_body)
        |> rewriting_format()
        |> Kernel.<>("\ndefp unused(title), do: title\n")
        |> migration()

      assert hd(finalized.ops).line != hd(applied.ops).line

      assert same_formatted_fn_code?(
               applied.ops,
               applied.source_code,
               finalized.ops,
               finalized.source_code,
               fn -> &rewriting_format/1 end
             )
    end

    test "is false for an fn edited, whatever the formatter rewrites" do
      applied = migration(@fn_body, "draft")

      finalized =
        @fn_body
        |> edit("String.replace(title", "String.replace(String.trim(title)")
        |> rewriting_format()
        |> migration()

      refute same_formatted_fn_code?(
               applied.ops,
               applied.source_code,
               finalized.ops,
               finalized.source_code,
               fn -> &rewriting_format/1 end
             )
    end

    test "compares the sources as they are when the formatter fails" do
      applied = migration(@fn_body, "draft")
      finalized = migration(@fn_body)
      rewritten = migration(rewriting_format(@fn_body))
      take_format = fn -> fn _text -> raise "formatting failed" end end

      assert same_formatted_fn_code?(
               applied.ops,
               applied.source_code,
               finalized.ops,
               finalized.source_code,
               take_format
             )

      refute same_formatted_fn_code?(
               applied.ops,
               applied.source_code,
               rewritten.ops,
               rewritten.source_code,
               take_format
             )
    end

    test "compares both sources as they are when the formatter fails on one of them" do
      unformattable = @fn_body <> "\n# unformattable\n"

      take_format = fn ->
        fn text ->
          if text =~ "# unformattable",
            do: raise("formatting failed"),
            else: rewriting_format(text)
        end
      end

      for {applied_body, finalized_body} <- [{unformattable, @fn_body}, {@fn_body, unformattable}] do
        applied = migration(applied_body, "draft")
        finalized = migration(finalized_body)

        assert same_formatted_fn_code?(
                 applied.ops,
                 applied.source_code,
                 finalized.ops,
                 finalized.source_code,
                 take_format
               )
      end
    end

    test "compares the sources as they are when taking the formatter fails" do
      applied = migration(@fn_body, "draft")
      rewritten = migration(rewriting_format(@fn_body))
      take_format = fn -> raise "no formatter" end

      refute same_formatted_fn_code?(
               applied.ops,
               applied.source_code,
               rewritten.ops,
               rewritten.source_code,
               take_format
             )
    end

    test "finds each of the ops of one name written on one line, once the formatter split the line" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :slug, :string, backfill: fn title -> String.downcase(title) end; add_attribute :code, :string, backfill: fn title -> String.upcase(title) end
      end
      """

      split = fn text -> String.replace(text, "; add_attribute", "\n  add_attribute") end
      applied = migration(body, "draft")

      # A helper no fn calls, which only a compare of the whole sources would count.
      unused_helper = "\ndefp unused(title), do: title\n"

      finalized = migration(split.(body) <> unused_helper)

      edited =
        body
        |> edit("String.upcase(", "String.capitalize(")
        |> split.()
        |> Kernel.<>(unused_helper)
        |> migration()

      assert same_formatted_fn_code?(
               applied.ops,
               applied.source_code,
               finalized.ops,
               finalized.source_code,
               fn -> split end
             )

      refute same_formatted_fn_code?(
               applied.ops,
               applied.source_code,
               edited.ops,
               edited.source_code,
               fn -> split end
             )
    end

    test "doesn't format sources whose ops hold no Elixir fn" do
      migration = migration(@ops_body)
      test_pid = self()

      take_format = fn ->
        send(test_pid, :formatted)
        & &1
      end

      assert same_formatted_fn_code?(
               migration.ops,
               migration.source_code,
               migration.ops,
               migration.source_code,
               take_format
             )

      refute_received :formatted
    end
  end
end
