defmodule Hologram.Migration.HistoryCheck do
  @moduledoc false

  # Whether the migration files still say what the database was migrated by. An applied migration
  # never runs again, so an edit to its file changes what a replay of the history gives and nothing
  # of the database that already ran it.

  alias Hologram.Migration.Compactor
  alias Hologram.Migration.Value
  alias Hologram.Runtime.Deserializer
  alias Hologram.Runtime.Serializer

  # What documents the code, types included. The sources are compared without it.
  @ignored_attributes [:doc, :moduledoc, :opaque, :spec, :type, :typedoc, :typep]

  @def_kinds [:def, :defp, :defdelegate, :defguard, :defguardp, :defmacro, :defmacrop]

  # The nodes of a call's shape that are syntax, not calls.
  @not_calls [:->, :<-, :|, :\\, :when]

  @directives [:alias, :import, :require]

  # The last segment the whole-source comparison renames the migration module to, on both sides.
  @compared_module_segment "HologramComparedMigration"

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

  @doc """
  Returns whether the Elixir fns of the given ops, read from the given source, are the same code as
  those of the other given ops, read from the other given source. The two op lists are the same
  ops as `comparable_ops/1` compares them, which leaves an Elixir fn's code out.

  An op's fns are the ones in its statement, found in its source's migration module by the op's
  name and line. Each is compared with the module's functions it calls, matched by name and arity,
  the values of the module attributes those read where they read them, and the aliases, imports
  and struct definitions above them that they use. They're compared as code, the way `changed/3`
  compares sources: the name of the module they're in, its uses, the layout and the order of the
  functions aside. When an op's fn isn't found, or the module defines functions or sets attributes
  in ways that can't be read, the whole sources are compared, and so they are when what a name in
  the code stands for can be bound where it isn't read: by an alias, import or require in the
  statement holding the op, as an alias inside parentheses around it, or in the fns and the functions they
  call, or by code in the file outside the module, as an alias above it. The whole sources are compared with the migration module renamed
  on both sides the way finalizing renames it, so a finalized draft still equals the draft. When either source is nil, as a
  compile of code that is in no file gives, or a file that can't be stored as text, nothing proves
  the fns unchanged, so it's false when the ops hold an Elixir fn.
  """
  @spec same_fn_code?(
          list(%{atom => any}),
          String.t() | nil,
          list(%{atom => any}),
          String.t() | nil
        ) :: boolean
  def same_fn_code?(ops_1, source_1, ops_2, source_2) do
    pairs =
      ops_1
      |> Enum.zip(ops_2)
      |> Enum.filter(fn {op_1, op_2} -> function_backfill?([op_1, op_2]) end)

    cond do
      pairs == [] -> true
      source_1 == nil or source_2 == nil -> false
      true -> same_pairs_fn_code?(pairs, source_1, source_2)
    end
  end

  @doc """
  Returns whether the Elixir fns of the given ops are the same code, as `same_fn_code?/4` compares
  them, once both sources went through the given formatter, a function taking a source's text and
  returning it formatted, which the given function returns. What the formatter rewrites, as a plugin
  can rewrite an fn, is then rewritten the same way on both sides, so only an edit of the code
  itself counts. Each op is found in its formatted source by the place its call holds among the
  calls of its name, as formatting keeps their order, and an op whose call isn't found there is
  compared by the whole formatted sources. The formatter is taken only when an op holds an Elixir
  fn. When it fails on either source, or taking it fails, both sources are compared as they are.
  """
  @spec same_formatted_fn_code?(
          list(%{atom => any}),
          String.t() | nil,
          list(%{atom => any}),
          String.t() | nil,
          (-> (String.t() -> String.t()))
        ) :: boolean
  def same_formatted_fn_code?(ops_1, source_1, ops_2, source_2, take_format) do
    if function_backfill?(ops_1) or function_backfill?(ops_2) do
      format = take_format(take_format)

      # Both sources go through one representation: formatted when the formatter takes both, as
      # they are otherwise, so a rewrite on only one side doesn't count as an edit.
      case {formatted(ops_1, source_1, format), formatted(ops_2, source_2, format)} do
        {{:ok, {formatted_ops_1, formatted_source_1}},
         {:ok, {formatted_ops_2, formatted_source_2}}} ->
          same_fn_code?(formatted_ops_1, formatted_source_1, formatted_ops_2, formatted_source_2)

        _either_failed ->
          same_fn_code?(ops_1, source_1, ops_2, source_2)
      end
    else
      true
    end
  end

  @doc """
  Returns the code each Elixir fn of the given ops runs, read from the given source as
  `same_fn_code?/4` reads it, by the name of the function the fn compiles to: the code of the fns
  in its op's statement with its place among the op's fns, or `:unknown` when the op's fns aren't
  found or the source is nil, as nothing then tells what the fn runs. Two fns with equal codes are
  the same code wherever their ops stand, so ops moved or merged keep them comparable. The source
  goes through the given formatter first, as `same_formatted_fn_code?/5` formats it, so a source
  that went through it, as a draft the formatter wrote, reads alike; it's read as it is when the
  formatter fails on it. Empty when the ops hold no Elixir fn.
  """
  @spec fn_codes(list(%{atom => any}), String.t() | nil, (String.t() -> String.t())) :: %{
          atom => {any, non_neg_integer} | :unknown
        }
  def fn_codes(ops, source, format) do
    if function_backfill?(ops) do
      {read_ops, read_source} =
        case formatted(ops, source, format) do
          {:ok, read} -> read
          :error -> {ops, source}
        end

      module = if read_source, do: read_module(read_source)

      Enum.reduce(read_ops, %{}, &Map.merge(&2, op_fn_codes(&1, module)))
    else
      %{}
    end
  end

  # The op's fns are found by its name and line, the ones of an op with no source not at all, nor
  # the ones of an op whose line holds another call of its name, which would share their code.
  defp op_fn_codes(op, module) do
    names =
      op
      |> function_names([])
      |> Enum.reverse()

    code =
      if names != [] and module != nil and not shared_line?(op, module),
        do: fn_code(op, module),
        else: :not_found

    names
    |> Enum.with_index()
    |> Map.new(fn
      {name, _index} when code == :not_found -> {name, :unknown}
      {name, index} -> {name, {code, index}}
    end)
  end

  defp shared_line?(op, {:module, _name, statements}),
    do: match?([_call, _other | _rest], statement_calls(statements, op))

  defp shared_line?(_op, {:text, _text}), do: false

  # The names of the functions the term's Elixir fns compile to, last first. A map's entries are
  # walked in order, so an op's fns are numbered alike wherever the op stands.
  defp function_names(%Value{term: {:function, _module, name, _args}}, names), do: [name | names]

  defp function_names(struct, names) when is_struct(struct), do: names

  defp function_names(map, names) when is_map(map) do
    map
    |> Enum.sort()
    |> function_names(names)
  end

  defp function_names(list, names) when is_list(list) do
    Enum.reduce(list, names, &function_names/2)
  end

  defp function_names({key, value}, names), do: function_names(value, function_names(key, names))

  defp function_names(_term, names), do: names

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

    parsed =
      lf_text
      |> renamed_module()
      |> Code.string_to_quoted(emit_warnings: false)

    case parsed do
      {:ok, ast} ->
        ast
        |> unname_modules()
        |> unname_file_scope(migration_module(ast))
        |> Macro.postwalk(&comparable_node/1)

      {:error, _reason} ->
        lf_text
    end
  end

  # Finalizing renames the draft module the way Hologram.Migration.Compactor.rename_module/3 does,
  # rewriting the code that names it, as an alias above the module, an alias of a module nested in
  # it, or one of it with no as:, which gets as: with the draft's last segment. Both sides renamed
  # alike are equal across that rewrite.
  defp renamed_module(text) do
    case Compactor.rename_module(text, @compared_module_segment, []) do
      {:ok, renamed, _module} -> renamed
      :error -> text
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

  # The source formatted, with each op's line moved to where its call is in the formatted text. An
  # op whose call isn't found there gets line 0, which no call is on, so its fn isn't found and the
  # formatted sources are compared whole. :error when there's no formatter, the formatter fails, or
  # the source or its formatted text doesn't parse.
  defp formatted(ops, nil, _format), do: {:ok, {ops, nil}}

  defp formatted(_ops, _source, nil), do: :error

  defp formatted(ops, source, format) do
    with {:ok, formatted_source} <- format_source(source, format),
         {:ok, calls} <- call_lines(source),
         {:ok, formatted_calls} <- call_lines(formatted_source) do
      {moved_ops, _ranks} =
        Enum.map_reduce(ops, %{}, fn op, ranks ->
          key = {Map.get(op, :op), Map.get(op, :line)}
          rank = Map.get(ranks, key, 0)

          {moved_op(op, rank, calls, formatted_calls), Map.put(ranks, key, rank + 1)}
        end)

      {:ok, {moved_ops, formatted_source}}
    end
  end

  defp format_source(source, format) do
    {:ok, format.(source)}
  rescue
    _error -> :error
  end

  defp take_format(take_format) do
    take_format.()
  rescue
    _error -> nil
  end

  # The lines of the source's calls, by the name called, in the order they're written.
  defp call_lines(text) do
    lf_text = String.replace(text, "\r\n", "\n")

    case Code.string_to_quoted(lf_text, emit_warnings: false) do
      {:ok, ast} ->
        calls =
          ast
          |> Macro.prewalker()
          |> Enum.flat_map(&call_line/1)
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

        {:ok, calls}

      {:error, _reason} ->
        :error
    end
  end

  defp call_line({name, meta, args}) when is_atom(name) and is_list(args) do
    if meta[:line], do: [{name, meta[:line]}], else: []
  end

  defp call_line(_node), do: []

  # The op is the given rank's among the ops of its name on its line, as their calls are written.
  defp moved_op(%{op: name, line: line} = op, rank, calls, formatted_calls) do
    lines = Map.get(calls, name, [])
    formatted_lines = Map.get(formatted_calls, name, [])

    index =
      lines
      |> Enum.with_index()
      |> Enum.filter(fn {call_line, _index} -> call_line == line end)
      |> Enum.at(rank)

    case index do
      {_line, index} when length(lines) == length(formatted_lines) ->
        %{op | line: Enum.at(formatted_lines, index)}

      _not_found ->
        %{op | line: 0}
    end
  end

  defp moved_op(op, _rank, _calls, _formatted_calls), do: op

  # The code an op's fns run: the fns in its statement, the definitions of the module's functions
  # they call, and theirs in turn, each with the values of the module attributes it reads. An op
  # whose statement holds no fn, or whose source has no migration module to read, is :not_found.
  defp fn_code(_op, {:text, _text}), do: :not_found

  defp fn_code(op, {:module, name, statements}) do
    indexed_statements = Enum.with_index(statements)

    op_statements =
      Enum.filter(indexed_statements, fn {statement, _index} ->
        statement_calls([statement], op) != []
      end)

    fns =
      op_statements
      |> Enum.map(fn {statement, _index} -> statement end)
      |> statement_calls(op)
      |> Enum.flat_map(&outer_fns/1)

    own_names = own_names(statements, name)

    # Code with what decides what it runs: the attribute values it reads, and the aliases, imports
    # and struct definitions above it that it uses.
    with_context = fn code, index ->
      [
        code,
        attribute_values(code, index, indexed_statements, name),
        directives(code, index, indexed_statements, name)
      ]
    end

    called = if fns != [], do: called_definitions(fns, indexed_statements, own_names), else: []

    # The fns and the functions they call are compared whole, a directive inside them too, but
    # not the rest of the op's statements, as parentheses around the op.
    op_code_around_fns =
      Enum.map(op_statements, fn {statement, _index} -> without_fns(statement) end)

    compared_code = fns ++ Enum.map(called, fn {definition, _index} -> definition end)

    case op_statements do
      [{_statement, index} | _rest] when fns != [] ->
        if Enum.any?(op_code_around_fns, &scoped_directive?/1) or
             Enum.any?(compared_code, &self_directive?(&1, statements, name, own_names)),
           do: :not_found,
           else: comparable_fn_code(fns, index, called, with_context, name)

      _no_fns ->
        :not_found
    end
  end

  defp comparable_fn_code(fns, index, called, with_context, name) do
    definitions =
      Enum.map(called, fn {definition, definition_index} ->
        with_context.(definition, definition_index)
      end)

    Macro.postwalk([with_context.(fns, index), definitions], &comparable_fn_node(&1, name))
  end

  # Whether the code holds an alias, import or require, which binds names only the top-level ones
  # above an op are read for, as one inside parentheses around the op.
  defp scoped_directive?(code) do
    code
    |> Macro.prewalker()
    |> Enum.any?(&match?({kind, _meta, args} when kind in @directives and is_list(args), &1))
  end

  # Whether the code holds an alias, import or require through which it can call the module's
  # functions by a name only the top-level ones are read for, as one inside a function the fn calls.
  # That's any import or require, as a macro they bring in can call the module's functions, and an
  # alias that can name the module: one of the module, of a namespace it sits in or a module nested
  # in it, through a name an alias binds, or one that can't be read. An alias of another module is
  # compared with the code it's in.
  defp self_directive?(code, statements, name, own_names) do
    bound_names =
      case alias_bound_names(statements, name) do
        {:ok, names} -> names
        :error -> :error
      end

    code
    |> Macro.prewalker()
    |> Enum.any?(fn
      {:alias, _meta, [target | _opts]} -> not other_module?(target, name, own_names, bound_names)
      {kind, _meta, args} when kind in @directives and is_list(args) -> true
      _node -> false
    end)
  end

  defp other_module?(_target, nil, _own_names, _bound_names), do: false

  defp other_module?(_target, _name, _own_names, :error), do: false

  defp other_module?({:__aliases__, _meta, segments} = target, name, own_names, bound_names) do
    case segments do
      [:"Elixir" | rest] ->
        Enum.all?(rest, &is_atom/1) and not own_module?(target, own_names) and
          not related_module?(rest, name)

      [first | _rest] ->
        Enum.all?(segments, &is_atom/1) and first not in bound_names and
          not own_module?(target, own_names) and not related_module?(segments, name)

      [] ->
        false
    end
  end

  defp other_module?({{:., _dot_meta, [base, :{}]}, _call_meta, items}, name, own_names, bound) do
    case multi_alias_base(base) do
      {:ok, base_segments} ->
        Enum.all?(items, fn
          {:__aliases__, _meta, segments} ->
            other_module?({:__aliases__, [], base_segments ++ segments}, name, own_names, bound)

          _item ->
            false
        end)

      :error ->
        false
    end
  end

  defp other_module?(module, name, _own_names, _bound_names) when is_atom(module) do
    case module_name(module) do
      nil -> false
      segments -> not related_module?(segments, name)
    end
  end

  defp other_module?(_target, _name, _own_names, _bound_names), do: false

  # Whether the module is the given one, a namespace it sits in or a module nested in it.
  defp related_module?(segments, name) do
    List.starts_with?(name, segments) or List.starts_with?(segments, name)
  end

  # The short names the aliases in the module's code bind, and the requires with as:, wherever
  # they are, or :error when one can't be read.
  defp alias_bound_names(statements, name) do
    statements
    |> Macro.prewalker()
    |> Enum.reduce_while({:ok, []}, fn
      {kind, meta, [_target | _opts] = args}, {:ok, names} when kind in [:alias, :require] ->
        case bound_names({kind, meta, args}, name) do
          {:ok, new_names} -> {:cont, {:ok, new_names ++ names}}
          :error -> {:halt, :error}
        end

      _node, acc ->
        {:cont, acc}
    end)
  end

  defp bound_names({:require, _meta, [_target]}, _name), do: {:ok, []}

  defp bound_names({_kind, meta, args}, name) do
    case alias_entries({:alias, meta, args}, name) do
      {:ok, entries} -> {:ok, Enum.map(entries, fn {short_name, _target} -> short_name end)}
      :error -> :error
    end
  end

  defp without_fns(code) do
    Macro.prewalk(code, fn
      {:fn, _meta, _clauses} -> :fn
      node -> node
    end)
  end

  # The code with the values every assignment of the module attributes it reads gives them, and
  # those of the attributes those values read in turn.
  defp with_read_values(code, statements, seen_attributes) do
    attributes =
      code
      |> read_attribute_names()
      |> Enum.uniq()
      |> Kernel.--(seen_attributes)

    if attributes == [] do
      [code]
    else
      values =
        for {:@, _meta, [{name, _name_meta, [value]}]} <- statements,
            name in attributes,
            do: value

      [code | with_read_values(values, statements, seen_attributes ++ attributes)]
    end
  end

  # The values of the module attributes the code reads, each the one the last assignment above the
  # statement at the given index gives it, with the values of the attributes that assignment reads
  # and the aliases, imports and struct definitions above it that it uses.
  defp attribute_values(code, index, indexed_statements, module_name) do
    statements_above =
      indexed_statements
      |> Enum.take(index)
      |> Enum.reverse()

    code
    |> read_attribute_names()
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(fn attribute ->
      case Enum.find(statements_above, &attribute_assignment?(&1, attribute)) do
        {{:@, _meta, [{_name, _name_meta, [value]}]}, assignment_index} ->
          # A list, as a 3-tuple would be read as a call.
          {attribute,
           [
             value,
             attribute_values(value, assignment_index, indexed_statements, module_name),
             directives(value, assignment_index, indexed_statements, module_name)
           ]}

        nil ->
          {attribute, nil}
      end
    end)
  end

  defp attribute_assignment?({{:@, _meta, [{name, _name_meta, [_value]}]}, _index}, name),
    do: true

  defp attribute_assignment?(_indexed_statement, _name), do: false

  # The definitions of the module's functions the code calls or captures, and the ones those call,
  # with their indexes, ordered by function and each function's in the module's order. A function
  # is its name and arity, and a call of fewer arguments is one of a function whose clauses give the
  # rest defaults.
  defp called_definitions(code, indexed_statements, own_names) do
    definitions =
      Enum.flat_map(indexed_statements, fn {statement, _index} = indexed_statement ->
        case definition_signature(statement) do
          {name, arity, required_arity} -> [{indexed_statement, {name, arity}, required_arity}]
          nil -> []
        end
      end)

    required_arities =
      Enum.reduce(definitions, %{}, fn {_indexed_statement, function, required_arity}, acc ->
        Map.update(acc, function, required_arity, &min(&1, required_arity))
      end)

    statements = Enum.map(indexed_statements, fn {statement, _index} -> statement end)

    # The attribute values the code reads can capture or call the module's functions too.
    functions =
      code
      |> with_read_values(statements, [])
      |> called_functions(definitions, required_arities, {own_names, statements}, [])

    definitions
    |> Enum.filter(fn {_indexed_statement, function, _required_arity} ->
      function in functions
    end)
    |> Enum.sort_by(fn {_indexed_statement, function, _required_arity} -> function end)
    |> Enum.map(fn {indexed_statement, _function, _required_arity} -> indexed_statement end)
  end

  defp called_functions(code, definitions, required_arities, {own_names, statements}, functions) do
    calls = local_calls(code, own_names)

    new_functions =
      for {{name, arity} = function, required_arity} <- required_arities,
          function not in functions,
          Enum.any?(calls, fn {call_name, call_arity} ->
            call_name == name and call_arity >= required_arity and call_arity <= arity
          end),
          do: function

    if new_functions == [] do
      functions
    else
      new_code =
        for {{statement, _index}, function, _required_arity} <- definitions,
            function in new_functions,
            do: statement

      new_code = with_read_values(new_code, statements, [])

      called_functions(
        new_code,
        definitions,
        required_arities,
        {own_names, statements},
        functions ++ new_functions
      )
    end
  end

  # A use of the module's own name, or of a module nested in it, which follow the file's module.
  # No code parses to an alias beginning with nil, so nothing else equals what stands in for it.
  defp comparable_fn_node({:__aliases__, _meta, segments} = node, name) do
    case unrooted(segments) do
      ^name -> {:__aliases__, [], [nil]}
      [_segment | _segments] = segments -> nested_alias(node, segments, name)
      _segments -> comparable_node(node)
    end
  end

  # A remote call through an atom naming the module, or a module nested in it, reads as one through
  # the module's name, and so does a delegation to such an atom, so they're equal across finalizing,
  # which renames both (see Hologram.Migration.Compactor.rename_module/3).
  defp comparable_fn_node({:., _meta, [module, function]}, name)
       when is_atom(module) and is_atom(function) do
    {:., [], [comparable_module_atom(module, name), function]}
  end

  defp comparable_fn_node({:defdelegate, _meta, [head, opts]}, name) when is_list(opts) do
    opts =
      Enum.map(opts, fn
        {:to, module} when is_atom(module) -> {:to, comparable_module_atom(module, name)}
        pair -> pair
      end)

    {:defdelegate, [], [head, opts]}
  end

  # An alias, import or require of such an atom too, which finalizing renames the same way.
  defp comparable_fn_node({directive, meta, [module | rest]}, name)
       when directive in @directives and is_atom(module) do
    comparable_node({directive, meta, [comparable_module_atom(module, name) | rest]})
  end

  defp comparable_fn_node(node, _name), do: comparable_node(node)

  # The name, the arity and the number of arguments without a default of the function the
  # statement defines a clause of, or nil for a statement that defines none.
  defp definition_signature({kind, _meta, [head | _rest]}) when kind in @def_kinds do
    head_signature(head)
  end

  defp definition_signature(_statement), do: nil

  defp head_signature({:when, _meta, [head | _guards]}), do: head_signature(head)

  defp head_signature({name, _meta, args}) when is_atom(name) do
    args = if is_list(args), do: args, else: []
    defaults = Enum.count(args, &match?({:\\, _default_meta, [_arg, _default]}, &1))

    {name, length(args), length(args) - defaults}
  end

  defp head_signature(_head), do: nil

  # The names and arities of the functions the code calls or captures that can be the module's own:
  # local ones, and remote ones on __MODULE__ or a name of the module. A capture and a pipe are read
  # as the calls they make.
  defp local_calls(code, own_names) do
    code
    |> Macro.prewalk(&as_call/1)
    |> Macro.prewalker()
    |> Enum.flat_map(fn
      {:defdelegate, _meta, [head, opts]} ->
        delegated_call(head, opts, own_names)

      {{:., _dot_meta, [module, name]}, _meta, args} when is_atom(name) and is_list(args) ->
        if own_module?(module, own_names), do: [{name, length(args)}], else: []

      {name, _meta, args} when is_atom(name) and is_list(args) ->
        [{name, length(args)}]

      _node ->
        []
    end)
    |> Enum.uniq()
  end

  # A delegation to the module itself calls the function it names.
  defp delegated_call(head, opts, own_names) do
    with {:ok, target} <- keyword_get(opts, :to),
         true <- own_module?(target, own_names),
         {name, arity, _required_arity} <- head_signature(head) do
      case keyword_get(opts, :as) do
        {:ok, as_name} when is_atom(as_name) -> [{as_name, arity}]
        _no_as -> [{name, arity}]
      end
    else
      _other -> []
    end
  end

  defp as_call({:&, _meta, [{:/, _slash_meta, [{name, name_meta, context}, arity]}]})
       when is_atom(name) and is_atom(context) and is_integer(arity) do
    {name, name_meta, List.duplicate(nil, arity)}
  end

  defp as_call(
         {:&, _meta,
          [{:/, _slash_meta, [{{:., _dot_meta, _target} = dot, call_meta, []}, arity]}]}
       )
       when is_integer(arity) do
    {dot, call_meta, List.duplicate(nil, arity)}
  end

  # Kernel.|>(title, slug()) is the pipe written as a call.
  defp as_call({{:., _dot_meta, [receiver, :|>]}, meta, [left, right]} = node) do
    if kernel?(receiver), do: as_call({:|>, meta, [left, right]}), else: node
  end

  defp as_call({:|>, _meta, [left, {call, call_meta, args}]}) when is_list(args) do
    {call, call_meta, [left | args]}
  end

  defp as_call({:|>, _meta, [left, {name, call_meta, context}]})
       when is_atom(name) and is_atom(context) do
    {name, call_meta, [left]}
  end

  defp as_call(node), do: node

  defp own_module?({:__MODULE__, _meta, context}, _own_names) when is_atom(context), do: true

  defp own_module?({:__aliases__, _meta, segments}, own_names) do
    unrooted(segments) in own_names
  end

  # An atom naming the module, as :"Elixir.MyApp.Migrations.Draft", is the module itself, but not one
  # equal to the short name an alias of it gives, which spells another module.
  defp own_module?(module, [name | _aliased_names]) when is_atom(module) do
    module_name(module) == name
  end

  defp own_module?(_module, _own_names), do: false

  # The names the module goes by in its code: its own, and the ones its top-level aliases of it give,
  # an alias of one of those too, as alias Self, as: AlsoSelf.
  defp own_names(statements, name) do
    names = if name, do: [name], else: []

    own_names(statements, name, names)
  end

  defp own_names(statements, name, names) do
    aliased_names = Enum.flat_map(statements, &own_alias_names(&1, name, names))
    new_names = Enum.uniq(names ++ aliased_names)

    if length(new_names) == length(names),
      do: names,
      else: own_names(statements, name, new_names)
  end

  defp own_alias_names({:alias, _meta, [_target | _opts]} = statement, name, names) do
    case alias_entries(statement, name) do
      {:ok, entries} ->
        # An alias of an atom naming the module is one of its names too: finalizing renames the atom
        # with the module (see Hologram.Migration.Compactor.rename_module/3).
        for {short_name, target} <- entries,
            own_module?(target, names),
            do: [short_name]

      :error ->
        []
    end
  end

  defp own_alias_names(_statement, _name, _names), do: []

  # The short names an alias statement brings in, each with the module it stands for, or :error
  # when they can't be told.
  defp alias_entries({:alias, _meta, [target, opts]}, module_name) do
    case keyword_get(opts, :as) do
      {:ok, {:__aliases__, _as_meta, [as_name]}} when is_atom(as_name) ->
        {:ok, [{as_name, target}]}

      {:ok, _as} ->
        :error

      :error ->
        alias_entries({:alias, [], [target]}, module_name)
    end
  end

  defp alias_entries({:alias, _meta, [{:__aliases__, _alias_meta, segments} = target]}, _name) do
    case List.last(segments) do
      last when is_atom(last) -> {:ok, [{last, target}]}
      _last -> :error
    end
  end

  defp alias_entries(
         {:alias, _meta, [{:__MODULE__, _module_meta, context} = target]},
         module_name
       )
       when is_atom(context) and module_name != nil do
    {:ok, [{List.last(module_name), target}]}
  end

  defp alias_entries(
         {:alias, _meta, [{{:., _dot_meta, [base_node, :{}]}, _call_meta, items}]},
         _module_name
       ) do
    entries =
      Enum.map(items, fn
        {:__aliases__, _alias_meta, segments} -> {List.last(segments), segments}
        _item -> nil
      end)

    with {:ok, base} <- multi_alias_base(base_node),
         true <- Enum.all?(entries, &match?({short_name, _segments} when is_atom(short_name), &1)) do
      {:ok,
       Enum.map(entries, fn {short_name, segments} ->
         {short_name, {:__aliases__, [], base ++ segments}}
       end)}
    else
      _unreadable -> :error
    end
  end

  defp alias_entries(_statement, _module_name), do: :error

  defp multi_alias_base({:__aliases__, _meta, segments}), do: {:ok, segments}

  defp multi_alias_base({:__MODULE__, _meta, context}) when is_atom(context) do
    {:ok, [{:__MODULE__, [], nil}]}
  end

  defp multi_alias_base(_base_node), do: :error

  # The top-level aliases, imports and struct definitions above the statement at the given index
  # that the code can use: an alias by each short name the code uses and the module it stands for,
  # an import of listed functions by the module and the ones the code calls, and an import of a
  # whole module when the code makes a local call that neither the module's functions nor Kernel
  # answer, as such an import doesn't change what any other call is. A require with as: counts as
  # the alias it binds, and an import kept brings in the alias its module is named by.
  defp directives(code, index, indexed_statements, module_name) do
    statements = Enum.map(indexed_statements, fn {statement, _index} -> statement end)

    above =
      statements
      |> Enum.take(index)
      |> Enum.map(&require_as_alias/1)

    calls = bare_calls(code)

    kernel_import = kernel_import(above)

    unanswered_call? =
      Enum.any?(calls, fn {name, arity} ->
        not kernel_call?(name, arity, kernel_import) and
          not module_function?(statements, name, arity)
      end)

    struct? =
      code
      |> Macro.prewalker()
      |> Enum.any?(&match?({:%, _meta, [struct, _fields]} when struct != nil, &1))

    used = %{
      aliases: [],
      calls: calls,
      module_name: module_name,
      struct?: struct?,
      unanswered_call?: unanswered_call?
    }

    # An import kept names its module by an alias, whose binding is compared too.
    imported_aliases =
      for {:import, _meta, _args} = statement <- above,
          kept <- directive(statement, used),
          {:__aliases__, _alias_meta, [first | _rest]} <- [imported_module(kept)],
          is_atom(first),
          do: first

    used_aliases =
      code
      |> Macro.prewalker()
      |> Enum.flat_map(fn
        {:__aliases__, _meta, [first | _rest]} when is_atom(first) -> [first]
        _node -> []
      end)
      |> Enum.concat(imported_aliases)
      |> Enum.uniq()
      |> with_chained_aliases(above, module_name)

    Enum.flat_map(above, &directive(&1, %{used | aliases: used_aliases}))
  end

  defp imported_module([:import, module, _called]), do: module

  defp imported_module({:import, _meta, [module | _opts]}), do: module

  # A require with as: binds the name as an alias with as: does.
  defp require_as_alias({:require, meta, [target, opts]} = statement) do
    case keyword_get(opts, :as) do
      {:ok, as} -> {:alias, meta, [target, [as: as]]}
      :error -> statement
    end
  end

  defp require_as_alias(statement), do: statement

  # The short names, with the ones the aliases of those name their modules by in turn, as Base in
  # alias Base, as: Text, so the alias each of those stands for is compared too.
  defp with_chained_aliases(names, statements, module_name) do
    chained =
      for statement <- statements,
          {:ok, entries} <- [alias_entries(statement, module_name)],
          {short_name, {:__aliases__, _meta, [first | _rest]}} <- entries,
          short_name in names,
          is_atom(first),
          first not in names,
          uniq: true,
          do: first

    if chained == [],
      do: names,
      else: with_chained_aliases(names ++ chained, statements, module_name)
  end

  defp directive({:alias, _meta, [_target | _opts]} = statement, used) do
    case alias_entries(statement, used.module_name) do
      {:ok, entries} ->
        for {short_name, target} <- entries,
            short_name in used.aliases,
            do: [:alias, short_name, comparable_target(target, used.module_name)]

      :error ->
        [statement]
    end
  end

  defp directive({:import, _meta, [module, opts]} = statement, used) do
    case keyword_get(opts, :only) do
      {:ok, only} when is_list(only) ->
        case Enum.filter(only, &(&1 in used.calls)) do
          [] -> []
          called -> [[:import, comparable_target(module, used.module_name), Enum.sort(called)]]
        end

      _other ->
        whole_import(statement, module, used.unanswered_call?)
    end
  end

  defp directive({:import, _meta, [module]} = statement, used) do
    whole_import(statement, module, used.unanswered_call?)
  end

  defp directive({:defstruct, _meta, _args} = statement, used) do
    if used.struct?, do: [statement], else: []
  end

  defp directive(_statement, _used), do: []

  # An atom naming the module, which finalizing renames, reads as the module's name does.
  defp comparable_target(target, module_name) when is_atom(target) do
    comparable_module_atom(target, module_name)
  end

  defp comparable_target(target, _module_name), do: target

  defp whole_import(statement, module, unanswered_call?) do
    if unanswered_call? or kernel_module?(module), do: [statement], else: []
  end

  # The local calls the code makes, a capture and a pipe read as the calls they make.
  defp bare_calls(code) do
    code
    |> Macro.prewalk(&as_call/1)
    |> Macro.prewalker()
    |> Enum.flat_map(fn
      # The function an anonymous call calls.
      {:., _meta, [_function]} ->
        []

      {name, _meta, args} when is_atom(name) and is_list(args) and name not in @not_calls ->
        [{name, length(args)}]

      _node ->
        []
    end)
    |> Enum.uniq()
  end

  # Whether Kernel answers the local call, as the last import of Kernel above leaves it: one with
  # except: or only: listing functions answers what it leaves in, and one with any other options
  # isn't read, so it answers none, which keeps the whole imports in the comparison.
  defp kernel_call?(name, arity, kernel_import) do
    Macro.special_form?(name, arity) or
      ((function_exported?(Kernel, name, arity) or macro_exported?(Kernel, name, arity)) and
         kernel_imports?(kernel_import, name, arity))
  end

  defp kernel_imports?(nil, _name, _arity), do: true

  defp kernel_imports?({:import, _meta, [_module]}, _name, _arity), do: true

  defp kernel_imports?({:import, _meta, [_module, opts]}, name, arity) do
    case {keyword_get(opts, :except), keyword_get(opts, :only)} do
      {{:ok, except}, :error} when is_list(except) -> not lists?(except, name, arity)
      {:error, {:ok, only}} when is_list(only) -> lists?(only, name, arity)
      _other -> false
    end
  end

  defp lists?(entries, name, arity), do: Enum.member?(entries, {name, arity})

  defp kernel_import(statements) do
    statements
    |> Enum.filter(fn
      {:import, _meta, [module | _opts]} -> kernel_module?(module)
      _statement -> false
    end)
    |> List.last()
  end

  defp kernel_module?(module) do
    match?(
      {:__aliases__, _meta, segments} when segments in [[:Kernel], [:"Elixir", :Kernel]],
      module
    )
  end

  defp module_function?(statements, name, arity) do
    Enum.any?(statements, fn statement ->
      case definition_signature(statement) do
        {^name, defined_arity, required_arity} ->
          arity >= required_arity and arity <= defined_arity

        _other ->
          false
      end
    end)
  end

  defp keyword_get(opts, key) do
    if is_list(opts) and Keyword.keyword?(opts), do: Keyword.fetch(opts, key), else: :error
  end

  defp nested_alias(node, segments, name) do
    if name != nil and List.starts_with?(segments, name) do
      {:__aliases__, [], [nil | Enum.drop(segments, length(name))]}
    else
      comparable_node(node)
    end
  end

  # The fns in the code, not the ones inside them, which are part of theirs.
  defp outer_fns({:fn, _meta, _clauses} = fn_ast), do: [fn_ast]

  defp outer_fns({form, _meta, args}) when is_list(args) do
    Enum.flat_map([form | args], &outer_fns/1)
  end

  defp outer_fns(list) when is_list(list), do: Enum.flat_map(list, &outer_fns/1)

  defp outer_fns({left, right}), do: outer_fns(left) ++ outer_fns(right)

  defp outer_fns(_node), do: []

  # A read is @name, or @name() with parentheses.
  defp read_attribute_names(code) do
    code
    |> Macro.prewalker()
    |> Enum.flat_map(fn
      {:@, _meta, [{name, _name_meta, context}]}
      when is_atom(name) and (is_atom(context) or context == []) ->
        [name]

      _node ->
        []
    end)
  end

  # The name and the body statements of the source's migration module, the one that uses
  # Hologram.Migration, as the file can hold other modules too. Code outside the modules, as an
  # alias above them, can bind names the module's code uses, so the file is read as text then.
  defp read_module(text) do
    lf_text = String.replace(text, "\r\n", "\n")

    with {:ok, ast} <- Code.string_to_quoted(lf_text, emit_warnings: false),
         false <- file_scope_code?(ast),
         {:defmodule, _meta, [name_ast, [do: body]]} <- migration_module(ast) do
      name =
        case name_ast do
          {:__aliases__, _alias_meta, segments} -> unrooted(segments)
          _name_ast -> nil
        end

      statements = block_statements(body)

      if unreadable_statements?(statements),
        do: {:text, lf_text},
        else: {:module, name, statements}
    else
      _unreadable -> {:text, lf_text}
    end
  end

  defp file_scope_code?(ast) do
    ast
    |> block_statements()
    |> Enum.any?(&(not match?({:defmodule, _meta, _args}, &1)))
  end

  # Statements that define functions or set attributes in ways the functions and attribute values
  # an fn uses can't be read from: a definition whose head isn't a plain call, a definition or an
  # attribute assignment inside another statement, and the Module functions that set or read
  # attributes.
  defp unreadable_statements?(statements) do
    Enum.any?(statements, fn
      {kind, _meta, [_head | _rest]} = statement when kind in @def_kinds ->
        definition_signature(statement) == nil or module_attribute_call?(statement)

      {:@, _meta, [{_name, _name_meta, [_value]}]} = statement ->
        module_attribute_call?(statement)

      statement ->
        contains_definition?(statement) or contains_attribute_assignment?(statement) or
          module_attribute_call?(statement)
    end)
  end

  defp contains_attribute_assignment?(statement) do
    statement
    |> Macro.prewalker()
    |> Enum.any?(&match?({:@, _meta, [{_name, _name_meta, [_value]}]}, &1))
  end

  defp contains_definition?(statement) do
    statement
    |> Macro.prewalker()
    |> Enum.any?(&match?({kind, _meta, [_head | _rest]} when kind in @def_kinds, &1))
  end

  # Through Module, written as Module, Elixir.Module or :"Elixir.Module". An alias of Module
  # under another name and an import of Module let the calls name another receiver or none, so
  # either one counts as such a call.
  defp module_attribute_call?(statement) do
    statement
    |> Macro.prewalker()
    |> Enum.any?(fn
      {{:., _dot_meta, [receiver, fun]}, _meta, _args}
      when fun in [:delete_attribute, :get_attribute, :put_attribute, :register_attribute] ->
        module_receiver?(receiver)

      {:import, _meta, [target | _opts]} ->
        module_receiver?(target)

      {kind, _meta, [target, opts]} when kind in [:alias, :require] and is_list(opts) ->
        module_receiver?(target) and Keyword.has_key?(opts, :as)

      _node ->
        false
    end)
  end

  defp module_receiver?({:__aliases__, _meta, segments}), do: unrooted(segments) == [:Module]

  defp module_receiver?(receiver), do: receiver == Module

  defp migration_module(ast) do
    ast
    |> block_statements()
    |> Enum.find(fn
      {:defmodule, _meta, [_name_ast, [do: body]]} ->
        body
        |> block_statements()
        |> Enum.any?(&migration_use?/1)

      _statement ->
        false
    end)
  end

  defp migration_use?({:use, _meta, [{:__aliases__, _alias_meta, segments} | _opts]}) do
    unrooted(segments) == [:Hologram, :Migration]
  end

  defp migration_use?(_statement), do: false

  defp block_statements({:__block__, _meta, statements}), do: statements

  defp block_statements(statement), do: [statement]

  # An op whose fn isn't found in its statement is compared by the whole sources.
  defp same_pairs_fn_code?(pairs, source_1, source_2) do
    module_1 = read_module(source_1)
    module_2 = read_module(source_2)

    codes =
      Enum.map(pairs, fn {op_1, op_2} -> {fn_code(op_1, module_1), fn_code(op_2, module_2)} end)

    if Enum.any?(codes, fn {code_1, code_2} -> :not_found in [code_1, code_2] end) do
      same_source?(source_1, source_2)
    else
      Enum.all?(codes, fn {code_1, code_2} -> code_1 === code_2 end)
    end
  end

  # The calls written for the op, by its name on its line, wherever in the module they stand, as
  # inside an entity type's block.
  defp statement_calls(statements, %{op: op_name, line: line}) do
    statements
    |> Macro.prewalker()
    |> Enum.filter(fn
      {^op_name, meta, args} when is_list(args) -> meta[:line] == line
      _node -> false
    end)
  end

  defp statement_calls(_statements, _op), do: []

  # An atom naming the module, or a module nested in it, read as comparable_fn_node/2 reads the
  # module's name.
  defp comparable_module_atom(module, name) do
    segments = module_name(module)

    if name != nil and segments != nil and List.starts_with?(segments, name) do
      {:__aliases__, [], [nil | Enum.drop(segments, length(name))]}
    else
      module
    end
  end

  # The segments of the Elixir module the atom names, as [:MyApp, :Trip] for MyApp.Trip, or nil for
  # an atom that names no Elixir module, as :erlang.
  # sobelow_skip ["DOS.StringToAtom"]
  defp module_name(module) do
    names =
      module
      |> Atom.to_string()
      |> String.split(".")

    case names do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      ["Elixir" | [_name | _names] = segments] -> Enum.map(segments, &String.to_atom/1)
      _other -> nil
    end
  end

  # Elixir.MyApp.Trip is MyApp.Trip.
  defp kernel?(Kernel), do: true

  defp kernel?({:__aliases__, _meta, segments}), do: unrooted(segments) == [:Kernel]

  defp kernel?(_receiver), do: false

  defp unrooted([:"Elixir" | segments]), do: segments

  defp unrooted(segments), do: segments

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

  # Code outside the modules can name the migration module too, as an alias above it does.
  defp unname_file_scope(
         {:__block__, meta, statements},
         {:defmodule, _meta, [{:__aliases__, _alias_meta, name} | _body]}
       ) do
    {:__block__, meta,
     Enum.map(statements, fn
       {:defmodule, _meta, _args} = statement ->
         statement

       statement ->
         Macro.prewalk(statement, fn
           {:__aliases__, _alias_meta, ^name} -> {:__aliases__, [], []}
           node -> node
         end)
     end)}
  end

  defp unname_file_scope(ast, _migration_module), do: ast
end
