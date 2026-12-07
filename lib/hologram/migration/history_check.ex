defmodule Hologram.Migration.HistoryCheck do
  @moduledoc false

  # Whether the migration files still say what the database was migrated by. An applied migration
  # never runs again, so an edit to its file changes what a replay of the history gives and nothing
  # of the database that already ran it.

  alias Hologram.Migration.Value
  alias Hologram.Runtime.Deserializer
  alias Hologram.Runtime.Serializer

  # What documents the code, types included. The sources are compared without it.
  @ignored_attributes [:doc, :moduledoc, :opaque, :spec, :type, :typedoc, :typep]

  @doc """
  Returns the recorded migrations (see `Hologram.DB.ModelHistory.fetch_migrations/0`) that the given
  migrations, the ones the app's files define ordered by version, no longer match: `:edited` with the
  path of a file that differs, `:missing` with nil for one that has no file anymore. Ordered as the
  recorded ones are. The given Hologram version is the running one.

  The ops are compared, the lines they are on aside. Ops another Hologram version shaped can differ
  when the file doesn't, so those count only when the sources differ too, or can't be compared. An
  Elixir backfill's code is not in its op, so with one on either side the sources are compared as
  well, when both are there.

  The sources are compared as code. The names of the modules they define, the uses of such a name
  in its own module, and the docs, specs and types are left out, and so are comments, line endings
  and the layout `mix format` changes. A rewrite of the code itself counts, one that means the same too,
  like those of `mix format --migrate`.

  A recorded version newer than every file is not reported: it's what an older release finds after
  a newer one migrated the database. Neither is one applied after every migration that has a file,
  which is what it finds when the newer release brought in a file of an older version, merged late.
  """
  @spec changed(list(%{atom => any}), list(%{atom => any}), String.t()) ::
          list({:edited | :missing, String.t(), String.t() | nil})
  def changed(recorded, migrations, hologram_version) do
    migrations_by_version = Map.new(migrations, &{&1.version, &1})

    newest_version =
      migrations
      |> Enum.map(& &1.version)
      |> Enum.max(fn -> "" end)

    rows_with_file = Enum.filter(recorded, &is_map_key(migrations_by_version, &1.version))

    Enum.flat_map(recorded, fn row ->
      case Map.fetch(migrations_by_version, row.version) do
        {:ok, migration} -> report_edited(row, migration, hologram_version)
        :error -> report_missing(row, rows_with_file, newest_version)
      end
    end)
  end

  @doc """
  Returns what the given ops are compared by, for ops read from the migration files and ops read
  back from the database alike: two op lists are the same when these are equal.

  The lines the ops are on are left out, and so are the names of the functions an Elixir fn
  compiles to, which follow the file's module and the fn's position in it. The ops go through the
  stored format, as the recorded ones did, so a regex is its tuple on both sides. The result is
  bytes, which tell 0.0 from -0.0, which OTP 26 takes for equal.
  """
  @spec comparable_ops(list(%{atom => any})) :: binary
  def comparable_ops(ops) do
    ops
    |> Enum.map(&Map.delete(&1, :line))
    |> unname_functions()
    |> Serializer.serialize_for_storage!()
    |> Deserializer.deserialize_stored()
    |> :erlang.term_to_binary([:deterministic, minor_version: 2])
  end

  # A block of one expression is that expression: parentheses make one of it, as does a body left
  # with one after an ignored attribute is taken out.
  defp comparable_node({:__block__, _meta, statements}) when is_list(statements) do
    case Enum.reject(statements, &ignored_attribute?/1) do
      [statement] -> statement
      kept_statements -> {:__block__, [], kept_statements}
    end
  end

  defp comparable_node({form, _meta, args}), do: {form, [], args}

  defp comparable_node(node), do: node

  # A multi-line string holds the line endings of its file, which follow the checkout the build read.
  # Text that doesn't parse, as what an older Elixir took may not, stays text, which equals no code.
  defp comparable_source(text) do
    lf_text = String.replace(text, "\r\n", "\n")

    case Code.string_to_quoted(lf_text, emit_warnings: false) do
      {:ok, ast} ->
        ast
        |> unname_modules()
        |> Macro.postwalk(&comparable_node/1)

      {:error, _reason} ->
        lf_text
    end
  end

  defp edited?(row, migration, hologram_version) do
    recorded_source = row.source_code
    source = Map.get(migration, :source_code)
    sources? = recorded_source != nil and source != nil

    cond do
      comparable_ops(row.ops) == comparable_ops(migration.ops) ->
        sources? and (function_backfill?(row.ops) or function_backfill?(migration.ops)) and
          not same_source?(recorded_source, source)

      row.hologram_version == hologram_version ->
        true

      true ->
        not (sources? and same_source?(recorded_source, source))
    end
  end

  # Only an Elixir fn, of a backfill or an old_clients_get, has a name to take out.
  defp function_backfill?(ops), do: unname_functions(ops) != ops

  defp ignored_attribute?({:@, _meta, [{name, _name_meta, [_value]}]}) do
    name in @ignored_attributes
  end

  defp ignored_attribute?(_node), do: false

  defp report_edited(row, migration, hologram_version) do
    if edited?(row, migration, hologram_version) do
      [{:edited, row.version, migration.path}]
    else
      []
    end
  end

  # Rows recorded by hand or under a coarse clock can share a time, so one with a file at the same
  # time counts as applied since.
  defp report_missing(row, rows_with_file, newest_version) do
    applied_since? =
      Enum.any?(rows_with_file, &(DateTime.compare(&1.applied_at, row.applied_at) != :lt))

    if row.version < newest_version and applied_since? do
      [{:missing, row.version, nil}]
    else
      []
    end
  end

  defp same_source?(source, source), do: true

  defp same_source?(source_1, source_2) do
    comparable_source(source_1) === comparable_source(source_2)
  end

  # The module follows its file's name and the app's namespace, and the function's own name is the
  # position of the fn in the file.
  defp unname_functions(%Value{term: {:function, _module, _name, args}} = value) do
    %{value | term: {:function, args}}
  end

  defp unname_functions(struct) when is_struct(struct), do: struct

  # The options of an op may be a map.
  defp unname_functions(map) when is_map(map) do
    Map.new(map, &unname_functions/1)
  end

  defp unname_functions(list) when is_list(list), do: Enum.map(list, &unname_functions/1)

  defp unname_functions({key, value}), do: {key, unname_functions(value)}

  defp unname_functions(term), do: term

  defp unname_modules({:__block__, meta, statements}) do
    {:__block__, meta, Enum.map(statements, &unname_modules/1)}
  end

  # The module can call its own functions by its name. No code parses to an alias of no parts, so
  # nothing else equals what stands in for the name.
  defp unname_modules({:defmodule, _meta, [{:__aliases__, _alias_meta, name} | _body]} = ast) do
    Macro.prewalk(ast, fn
      {:__aliases__, _alias_meta, ^name} -> {:__aliases__, [], []}
      node -> node
    end)
  end

  defp unname_modules({:defmodule, meta, [_name | body]}) do
    {:defmodule, meta, [{:__aliases__, [], []} | body]}
  end

  defp unname_modules(node), do: node
end
