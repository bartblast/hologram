defmodule Hologram.Compiler.Bytecode.ServerOnlyDefaults do
  @moduledoc """
  Hides the defaults and the validation options of server-only attributes, and the values policy
  rules compare attributes with, in an Elixir module's BEAM, so that the code compiled from it to JS
  (see `Hologram.Compiler.Bytecode`) holds none of them where the rules below apply. The bytecode
  counterpart of `Hologram.Compiler.hide_server_only_defaults/2`.

  The module is rewritten before it's compiled to JS, not its instructions: its Erlang abstract
  forms are read from the BEAM's debug info, `%ServerOnly{}` is put in them, and they are compiled
  back to a BEAM binary in memory. Nothing is written to disk and the VM's loaded module is
  untouched. The instructions can't be rewritten instead: the Erlang compiler folds a field read of
  a struct built in the same function into the plain value, and a whole-struct pattern becomes one
  comparison per field, shared with the patterns of some fields, which keep the value the code
  spells.

  The options of attributes (rule 5) and the policy rules (rule 6) are rewritten before the forms
  are made, in the Elixir code the debug info keeps the module's functions as. In the forms, a list
  put in front of another one is a single list with it, so a copy of the options couldn't be told
  from the code around it.

  The rewrite puts `%ServerOnly{__meta__: %{field: name}}` in place of a default:

    1. an entity type's own `__struct__/0` and `__struct__/1` hold it in every server-only
       attribute, whatever its value
    2. an entity type's own `__info__(:struct)` holds it as the default of each server-only
       attribute
    3. the defaults that an `Inspect` implementation derived with `optional:` for an entity type
       compares the fields with hold it, as do the same of a hand-written implementation that
       looks a default up with the same code
    4. a map literal of an entity type's struct holds it in each server-only attribute whose value
       equals the default: in an expression or a guard always, in a pattern only when the pattern
       spells every field of the struct. A pattern of some of the fields, a struct update and a
       value the code compares a field with keep the values the code spells, as do values computed
       at compile time from a struct, like `Map.from_struct(%Voucher{})`, since nothing in them
       names the entity type. A struct of an entity type in a persisted attribute that
       `module_info/0,1` give, nested or not, holds it as in an expression (see
       `hide_attributes/2`)
    5. a literal list or map of options with `server_only: true`, like the lists in an entity type's
       `__attributes__/0` or a copy of one in a module attribute, holds it as its `:default`, when
       it has one, and is left without the validation options (see `validation_opts/0`), in code,
       in patterns, in the struct defaults that `__info__(:struct)` lists and in the persisted
       attributes that `module_info/0,1` give (see `hide_attributes/2`), also when an attribute
       accumulates the options one by one. The placeholder names
       the attribute only in a `{name, type, opts}` tuple, and is `%ServerOnly{}` elsewhere. An
       app's own options can't be told apart from a copy, so they are changed too. Options that
       hold code a copied value can't stay as they are: a variable, a pin, `_`, an anonymous
       function, a comprehension, a `with`, a `try` or `__STACKTRACE__`
    6. a literal policy rule, like the ones in an entity type's `__policies__/0` or a copy of one in
       a module attribute, holds `%ServerOnly{}` in place of each value it compares an attribute
       with, server-only or not, in the same places as rule 5. The names, the operators and the
       search options stay. The same goes for the `:when` of a literal allow declaration, like the
       ones in a policy module's `__declarations__/0`. An app's own tuple of the same shape is
       changed too, and a rule that holds code a copied value can't stays as it is

  A value is known only by the shape around it, so one that a module takes out of that shape stays,
  in code and in the attributes alike: an entity struct turned into a plain map or a list, a default
  next to its attribute's name alone, options in a `MapSet`, in a struct's own fields, or in a list
  with other items or an improper tail, and a policy rule turned into a map.

  A value equals a default when it's a literal of the same term, compared with `===`, so `-0.0`
  isn't `0.0`. The MD5 and fun hashes of a rewritten module differ from the server's:
  `Hologram.Compiler.CompiledErlang.beam_file/2` puts the server's back, for each lambda the
  server makes a fun of whose code is still the server's apart from the hidden values it holds. A
  fun the server makes of any other lambda has no code on the client, so calling it there fails:
  the rewrite dropped the lambda, like one in a branch taken only for a default, or changed its
  code, what it captures or a private function it reaches, by changing which branches run. The
  client's own funs of such a lambda work there, and the server can't call them.

  A fun the server makes never runs code made for other values on the client, but it can give
  another result than on the server, the same one as when the client makes the fun: its code reads
  `%ServerOnly{}` in place of a hidden value, whatever it does with it, and it calls the client's
  version of a public function, in which a hidden value can pick another branch. A sent local
  capture of such a function itself, like `&limit/1`, fails instead when a hidden value picks
  another branch in it, because the Erlang compiler makes the fun of the function's own code.

  The grant type (`Hologram.Auth.RoleGrant`) is left out: it declares no server-only attribute, and
  listing its attributes reads the compiled data model.
  """

  require Hologram.NativeRecord

  alias Hologram.Auth.RoleGrant
  alias Hologram.Compiler.Bytecode.ErlangForms
  alias Hologram.Entity.ServerOnly
  alias Hologram.NativeRecord
  alias Hologram.Policy
  alias Hologram.Reflection

  # The names of the keys of a map __info__(:struct) lists a field with. Elixir 1.19 may leave out
  # :default.
  @info_struct_keys [:default, :field, :required]

  # The options left out of a server-only attribute's options in the code the client gets, since a
  # pattern or a bound can spell the default.
  @validation_opts [
    :format,
    :in,
    :length,
    :max,
    :max_length,
    :min,
    :min_length,
    :optional,
    :unique
  ]

  @doc """
  Returns whether the given term of a module's code and the term in its place in the code of the
  module `hide/1` rewrote differ only in hidden values, given the entity types the module names, as
  `list_hidden/1` returns them.

  The terms are compared with `===`, also inside lists, tuples and map values. They can differ in:

    * a value that is the default of a server-only attribute in one of the types, with that
      attribute's placeholder in its place
    * options with `server_only: true`, with the default and the validation options hidden as rule 5
      of the moduledoc says. All such options in a term have to be hidden, or none
    * policy rules, with the values they compare attributes with hidden as rule 6 of the moduledoc
      says, along with the options above

  A term that `hide/1` made in another way gives `false`, so `true` always means that the values are
  the same apart from the hidden ones.
  """
  @spec hidden_match?(term, term, [{module, %{atom => term}}]) :: boolean
  def hidden_match?(original_term, rewritten_term, hidden) do
    same_apart_from_defaults?(original_term, rewritten_term, hidden) or
      original_term
      |> hide_term_opts()
      |> same_apart_from_defaults?(rewritten_term, hidden)
  end

  @doc """
  Returns the given BEAM binary with the defaults and the validation options of server-only
  attributes, and the values policy rules compare attributes with, hidden (see the moduledoc), or
  the same binary when there is nothing to hide, or the module isn't compiled by Elixir: values
  written by hand in an Erlang source file aren't struct defaults.

  A rewritten BEAM carries its forms as Erlang debug info when the module was compiled with
  `:debug_info` in its compile options, and has no debug info at all otherwise. Either way it has
  no Elixir debug info, so it counts as an Erlang module: `hide/1` returns it as it is, and
  `list_hidden/1` returns `[]` for it.

  Raises `Hologram.CompileError` when the module is compiled by Elixir without debug info, or when
  its rewritten forms don't compile.
  """
  @spec hide(binary) :: binary
  def hide(binary) do
    case read_elixir_data(binary) do
      {module, backend, data} ->
        new_data = hide_data_opts(data)
        forms = elixir_forms!(module, backend, new_data)
        hidden = hidden_by_type(module, forms)
        new_forms = rewrite(forms, module, hidden)

        if new_data == data and new_forms == forms do
          binary
        else
          ErlangForms.compile!(
            new_forms,
            module,
            compile_opts(data),
            "with the defaults of its server-only attributes hidden"
          )
        end

      nil ->
        binary
    end
  end

  @doc """
  Returns the given attributes of the given BEAM binary's module, as its Attr chunk holds them, with
  the server-only defaults in entity structs, the options of server-only attributes and the values of
  policy rules in them hidden (see rules 4 to 6 of the moduledoc), or the same attributes when there
  is nothing to hide, or the module isn't compiled by Elixir or is the grant type. `hide/1` doesn't
  change them, since they aren't code.

  Raises `Hologram.CompileError` when there is something to hide in a module compiled by Elixir
  without debug info.
  """
  @spec hide_attributes(keyword, binary) :: keyword
  def hide_attributes(attributes, binary) do
    hidden =
      attributes
      |> term_struct_types([])
      |> Enum.uniq()
      |> list_hidden_of_types()
      |> Map.new()

    # A value that is a list comes as it is, any other one in a list. Each value of an attribute that
    # accumulates them has an entry of its own.
    new_attributes =
      attributes
      |> Enum.map(fn {name, value} -> {name, hide_term(value, hidden)} end)
      |> hide_accumulated_opts()

    # The debug info is read last, since decoding it for every module costs far more.
    if new_attributes === attributes or read_elixir_data(binary) == nil,
      do: attributes,
      else: new_attributes
  end

  @doc """
  Returns the entity types that the given BEAM binary's module names and that have server-only
  attributes, each with those attributes and their defaults (`nil` when an attribute declares
  none), sorted by type. A type is named by a map literal of its struct, by a struct in a persisted
  attribute, as the type of the module's derived `Inspect` implementation, or as the module itself.

  Returns `[]` for a module that isn't compiled by Elixir. Raises `Hologram.CompileError` when the
  module is compiled by Elixir without debug info.
  """
  @spec list_hidden(binary) :: [{module, %{atom => term}}]
  def list_hidden(binary) do
    case read_elixir_data(binary) do
      {module, backend, data} ->
        forms = elixir_forms!(module, backend, data)

        module
        |> hidden_by_type(forms)
        |> Enum.sort()

      nil ->
        []
    end
  end

  @doc """
  Returns the types among the given ones that are entity types with server-only attributes, each
  with those attributes and their defaults (`nil` when an attribute declares none), sorted by type.
  Whether a type is an entity type is asked of the VM's module, also for a type that `list_hidden/1`
  takes for one by the binary's own code.
  """
  @spec list_hidden_of_types([module]) :: [{module, %{atom => term}}]
  def list_hidden_of_types(types) do
    types
    |> Enum.filter(&entity_type?/1)
    |> with_hidden_defaults()
    |> Enum.sort()
  end

  @doc """
  Returns the types that the given BEAM binary's module names in the ways `list_hidden/1` counts,
  unique and sorted. They come from the binary alone, so any struct type is listed, not only the
  entity types: a type can become one with no change in the modules that name it.

  Returns `[]` for a module that isn't compiled by Elixir and for the grant type. Raises
  `Hologram.CompileError` when the module is compiled by Elixir without debug info.
  """
  @spec list_named_types(binary) :: [module]
  def list_named_types(binary) do
    case read_elixir_data(binary) do
      {module, backend, data} ->
        forms = elixir_forms!(module, backend, data)

        module
        |> named_types(forms)
        |> Enum.sort()

      nil ->
        []
    end
  end

  @doc """
  Returns the names of the attribute options that a written value is judged against, sorted.

  They are left out of a server-only attribute's options in the code the client gets (see
  `Hologram.Compiler.hide_server_only_defaults/2`), and the client's data model carries them for
  the other attributes.
  """
  @spec validation_opts() :: [atom]
  def validation_opts, do: @validation_opts

  # The value as a literal of the given kind of map field, see sentinel/3.
  defp as_field_kind({:map, anno, fields}, kind) do
    {:map, anno,
     Enum.map(fields, fn {_kind, field_anno, key, value} ->
       {kind, field_anno, key, as_field_kind(value, kind)}
     end)}
  end

  defp as_field_kind(form, _kind), do: form

  defp compile_opts({:elixir_v1, meta, _specs}), do: Map.get(meta, :compile_opts, [])

  defp debug_info_error(module) do
    Hologram.CompileError.exception(
      message:
        "#{inspect(module)} has no debug info, so the defaults of server-only attributes in it " <>
          "can't be hidden from the browser. Compile it with debug info, which Mix does unless " <>
          "the :debug_info compiler option is turned off, and don't strip it from the BEAM file."
    )
  end

  # The Erlang forms of the module with the given Elixir debug info data.
  defp elixir_forms!(module, backend, data) do
    case backend.debug_info(:erlang_v1, module, data, []) do
      {:ok, forms} -> forms
      _other -> raise debug_info_error(module)
    end
  end

  # Whether the given module is an entity type whose attributes can be listed, see the moduledoc
  # for the grant type.
  defp entity_type?(RoleGrant), do: false

  defp entity_type?(module) do
    Reflection.has_function?(module, :__is_hologram_entity__, 0)
  end

  # The server-only attributes and their defaults of each entity type the forms name, by type, see
  # list_hidden/1. The module itself counts by its forms alone: when the VM's module isn't the entity
  # type the forms are, listing its attributes raises, instead of leaving its defaults in.
  defp hidden_by_type(module, forms) do
    module
    |> named_types(forms)
    |> Enum.filter(&((&1 == module and own_entity_type?(forms)) or entity_type?(&1)))
    |> with_hidden_defaults()
    |> Map.new()
  end

  # The server-only attributes of the given entity type with their defaults.
  defp hidden_defaults(entity_type) do
    for {name, _type, opts} <- entity_type.__attributes__(),
        opts[:server_only] == true,
        into: %{},
        do: {name, opts[:default]}
  end

  # Rule 5 of the moduledoc for options an attribute accumulates one by one, which are options only
  # together: each entry of its name holds a single pair. The entries are oldest first, while code reads
  # the attribute newest first, which decides between repeated server_only: options.
  defp hide_accumulated_opts(attributes) do
    names =
      for {name, values} <- Enum.group_by(attributes, &elem(&1, 0), &elem(&1, 1)),
          Enum.all?(values, &match?([{_key, _value}], &1)),
          pairs =
            values
            |> Enum.reverse()
            |> Enum.concat(),
          server_only_opts?(pairs),
          do: name

    for {name, values} <- attributes,
        new_values <- if(name in names, do: hide_single_opt(values), else: [values]) do
      {name, new_values}
    end
  end

  # Rule 6 of the moduledoc: the given options of a {name, operation, options} tuple, when it's a
  # literal allow declaration. Any other options stay as they are.
  #
  # The kind tells how the values are given: :ast for Elixir AST, :term for terms. The functions below
  # that take it work on both.
  defp hide_allow_opts(opts, :allow, operation, kind) do
    if policy_operation?(operation, kind) and literal_value?([operation, opts], kind) do
      map_items(opts, &hide_when_opt(&1, kind))
    else
      opts
    end
  end

  defp hide_allow_opts(opts, _name, _operation, _kind), do: opts

  # Rule 5 of the moduledoc: the given items of a literal list or pairs of a map literal, as Elixir
  # AST, when they are options of a server-only attribute. Any other items stay as they are, and so
  # do options with nothing to hide, or hide/1 would rewrite a module for a pair's form alone.
  defp hide_ast_opts(items, sentinel_meta) do
    opts = Enum.map(items, &plain_pair/1)

    if server_only_opts?(opts) and literal_ast?(opts) do
      sentinel = Macro.escape(%ServerOnly{__meta__: sentinel_meta})
      visible_opts = hide_opts(opts, sentinel)

      if visible_opts == opts, do: items, else: visible_opts
    else
      items
    end
  end

  # Rules 5 and 6 of the moduledoc in the given Elixir AST of an expression or a pattern, outermost
  # options first. The args of a call or a special form, the elements of a tuple and the params of a
  # clause are lists of expressions, not list literals, so they are walked item by item.
  defp hide_code_opts({:->, meta, [params, body]}) do
    {:->, meta, [hide_each_code_opts(params), hide_code_opts(body)]}
  end

  defp hide_code_opts({:{}, meta, [name, type, opts]}) when is_atom(name) and is_list(opts) do
    new_opts =
      opts
      |> hide_allow_opts(name, type, :ast)
      |> hide_ast_opts(%{field: name})
      |> hide_each_code_opts()

    {:{}, meta, [name, hide_code_opts(type), new_opts]}
  end

  defp hide_code_opts({:{}, meta, [_operation, _to, _via, _predicates, _name, _fields] = items}) do
    new_items =
      items
      |> hide_policy_values(:ast)
      |> hide_each_code_opts()

    {:{}, meta, new_items}
  end

  # The pairs of a struct are its fields, not options.
  defp hide_code_opts({:%, meta, [module, {:%{}, map_meta, pairs}]}) do
    {:%, meta, [hide_code_opts(module), {:%{}, map_meta, hide_pairs_code_opts(pairs)}]}
  end

  defp hide_code_opts({:%{}, meta, pairs}) do
    visible_pairs =
      if List.keymember?(pairs, :__struct__, 0), do: pairs, else: hide_ast_opts(pairs, %{})

    {:%{}, meta, hide_pairs_code_opts(visible_pairs)}
  end

  # The same call as a struct literal is in the IR, where the source compiler leaves its pairs alone.
  defp hide_code_opts({{:., _dot_meta, [module, :__struct__]} = function, meta, [pairs]})
       when is_atom(module) and is_list(pairs) do
    {function, meta, [hide_each_code_opts(pairs)]}
  end

  defp hide_code_opts({form, meta, args}) when is_list(args) do
    {hide_code_opts(form), meta, hide_each_code_opts(args)}
  end

  defp hide_code_opts({left, right}), do: {hide_code_opts(left), hide_code_opts(right)}

  defp hide_code_opts(items) when is_list(items) do
    items
    |> hide_ast_opts(%{})
    |> hide_each_code_opts()
  end

  defp hide_code_opts(ast), do: ast

  # Rules 5 and 6 of the moduledoc in a module's Elixir debug info: in its functions and macros, and
  # in the struct defaults, which __info__(:struct) is made from.
  defp hide_data_opts({:elixir_v1, meta, specs}) do
    definitions =
      Enum.map(meta.definitions, fn {function, kind, function_meta, clauses} ->
        new_clauses =
          Enum.map(clauses, fn {clause_meta, params, guards, body} ->
            {clause_meta, hide_each_code_opts(params), hide_each_code_opts(guards),
             hide_code_opts(body)}
          end)

        {function, kind, function_meta, new_clauses}
      end)

    struct_fields =
      meta.struct &&
        Enum.map(meta.struct, fn
          %{default: default} = field -> %{field | default: hide_term_opts(default)}
          field -> field
        end)

    {:elixir_v1, %{meta | definitions: definitions, struct: struct_fields}, specs}
  end

  # The given value a predicate compares an attribute with, as the client may have it: an attribute
  # operand and the actor hold no value, so they stay, and so do an operator and a search's options.
  # Anything else, like a bare value or a list of operator tuples, gives way to the placeholder whole.
  defp hide_compared_value(value, kind) do
    case tuple_items(value, kind) do
      [operator, operand] when is_atom(operator) and operator != :attribute ->
        put_tuple_items(value, [operator, hide_operand(operand, kind)], kind)

      [operator, operand, opts] when operator in [:contains, :starts_with] ->
        put_tuple_items(value, [operator, hide_operand(operand, kind), opts], kind)

      _other ->
        hide_operand(value, kind)
    end
  end

  defp hide_each_code_opts(asts), do: Enum.map(asts, &hide_code_opts/1)

  # The items of a list, which can be an improper one.
  defp hide_each_term_opts([item | rest]) do
    [hide_term_opts(item) | hide_each_term_opts(rest)]
  end

  defp hide_each_term_opts([]), do: []

  defp hide_each_term_opts(tail), do: hide_term_opts(tail)

  # The fields of a map literal of an entity type's struct, with the sentinel in each one listed in
  # hidden_defaults that holds the default.
  defp hide_fields(fields, hidden_defaults) do
    Enum.map(fields, fn
      {kind, anno, {:atom, _key_anno, name} = key, value} = field ->
        with {:ok, default} <- Map.fetch(hidden_defaults, name),
             {:ok, term} <- literal_term(value),
             true <- term === default do
          {kind, anno, key, sentinel(name, anno, kind)}
        else
          _other -> field
        end

      field ->
        field
    end)
  end

  # Rule 2 of the moduledoc: the maps __info__(:struct) lists the fields with.
  defp hide_info_defaults({:map, anno, fields} = form, names) do
    keys = for {_kind, _anno, {:atom, _key_anno, key}, _value} <- fields, do: key

    name =
      Enum.find_value(fields, fn
        {_kind, _anno, {:atom, _key_anno, :field}, {:atom, _value_anno, name}} -> name
        _field -> nil
      end)

    if name in names and :default in keys and keys -- @info_struct_keys == [] do
      {:map, anno,
       Enum.map(fields, fn
         {kind, field_anno, {:atom, _key_anno, :default} = key, _value} ->
           {kind, field_anno, key, sentinel(name, field_anno, kind)}

         field ->
           field
       end)}
    else
      walk(form, &hide_info_defaults(&1, names))
    end
  end

  defp hide_info_defaults(form, names), do: walk(form, &hide_info_defaults(&1, names))

  # Rule 3 of the moduledoc: the literal map a derived Inspect implementation matches on with the
  # pinned field name, in a case whose first clause is a one-pair map with a variable key.
  defp hide_inspect_defaults(
         {:case, anno, {:map, map_anno, fields},
          [
            {:clause, _clause_anno,
             [
               {:map, _pattern_anno,
                [{:map_field_exact, _field_anno, {:var, _var_anno, _name}, _value}]}
             ], _guards, _body}
            | _clauses
          ] = clauses},
         hidden_defaults
       ) do
    {:case, anno, {:map, map_anno, hide_fields(fields, hidden_defaults)}, clauses}
  end

  defp hide_inspect_defaults(form, hidden_defaults) do
    walk(form, &hide_inspect_defaults(&1, hidden_defaults))
  end

  defp hide_inspect_target_defaults(forms, hidden) do
    case hidden[inspect_target(forms)] do
      nil ->
        forms

      hidden_defaults ->
        Enum.map(forms, fn
          {:function, _anno, _name, _arity, _clauses} = function ->
            hide_inspect_defaults(function, hidden_defaults)

          form ->
            form
        end)
    end
  end

  # Rule 4 of the moduledoc. A 4-element map form is a struct update, which stays.
  defp hide_literal_defaults(
         {:map, anno, [{kind, _anno, _key, _value} | _fields] = fields},
         hidden
       ) do
    type = struct_type(fields)

    new_fields =
      case hidden do
        %{^type => hidden_defaults} ->
          if kind == :map_field_assoc or whole_struct?(fields, type),
            do: hide_fields(fields, hidden_defaults),
            else: fields

        _hidden ->
          fields
      end

    {:map, anno, Enum.map(new_fields, &hide_literal_defaults(&1, hidden))}
  end

  defp hide_literal_defaults(form, hidden), do: walk(form, &hide_literal_defaults(&1, hidden))

  # The given options of a server-only attribute without the validation options, and with the given
  # sentinel as the default, when they have one.
  defp hide_opts(opts, sentinel) do
    for {name, value} <- opts, name not in @validation_opts do
      if name == :default, do: {name, sentinel}, else: {name, value}
    end
  end

  defp hide_own_field({kind, anno, {:atom, _key_anno, name} = key, _value} = field, names) do
    if name in names, do: {kind, anno, key, sentinel(name, anno, kind)}, else: field
  end

  # Rule 1 of the moduledoc: the struct literal of the module's own type.
  defp hide_own_struct({:map, anno, fields} = form, module, names) do
    if struct_type(fields) == module do
      {:map, anno, Enum.map(fields, &hide_own_field(&1, names))}
    else
      walk(form, &hide_own_struct(&1, module, names))
    end
  end

  defp hide_own_struct(form, module, names), do: walk(form, &hide_own_struct(&1, module, names))

  # The given operand of an operator as the client may have it, see hide_compared_value/2.
  defp hide_operand(operand, kind) do
    case tuple_items(operand, kind) do
      [:actor] -> operand
      [:attribute, _name] -> operand
      _other -> placeholder(kind)
    end
  end

  # The pairs of a map or a struct, or of an update of one, whose pairs are never options.
  defp hide_pairs_code_opts([{:|, meta, [map, pairs]}]) do
    [{:|, meta, [hide_code_opts(map), hide_each_code_opts(pairs)]}]
  end

  defp hide_pairs_code_opts(pairs), do: hide_each_code_opts(pairs)

  # Rule 6 of the moduledoc: the given items of a 6-tuple, when it's a literal policy rule, as
  # __policies__/0 lists it. Any other items stay as they are.
  defp hide_policy_values([operation, to, via, predicates, name, fields] = items, kind) do
    if policy_items?(items, kind) and literal_value?(items, kind) do
      [operation, to, via, hide_predicates_values(predicates, kind), name, fields]
    else
      items
    end
  end

  # The given entry of a rule's predicates as the client may have it. An alternative and a quantifier
  # are told by their shape, as the stages tell them (see scoped_triples!/3 in Hologram.Query.Stage),
  # since an attribute can have the same name. An entry of no known shape is hidden whole.
  defp hide_predicate_values(entry, kind) do
    case tuple_items(entry, kind) do
      [:logged_in] ->
        entry

      [name, value] ->
        if role_or_operation_check?(name, value, kind),
          do: entry,
          else: put_tuple_items(entry, [name, hide_predicate_value(name, value, kind)], kind)

      _other ->
        placeholder(kind)
    end
  end

  defp hide_predicate_value(:or, alternatives, kind) when is_list(alternatives) do
    if proper_list?(alternatives, kind) and Enum.all?(alternatives, &proper_list?(&1, kind)),
      do: Enum.map(alternatives, &hide_predicates_values(&1, kind)),
      else: hide_compared_value(alternatives, kind)
  end

  defp hide_predicate_value(quantifier, value, kind) when quantifier in [:all, :any, :none] do
    with [source, predicates] when is_list(predicates) <- tuple_items(value, kind),
         true <- quantifier_source?(source, kind) do
      put_tuple_items(value, [source, hide_predicates_values(predicates, kind)], kind)
    else
      _other -> hide_compared_value(value, kind)
    end
  end

  defp hide_predicate_value(_name, value, kind), do: hide_compared_value(value, kind)

  defp hide_predicates_values(entries, kind) do
    if proper_list?(entries, kind),
      do: Enum.map(entries, &hide_predicate_values(&1, kind)),
      else: placeholder(kind)
  end

  # The given list of one option of a server-only attribute, hidden, in a list, or [] when the option
  # is left out.
  defp hide_single_opt(opts) do
    case hide_opts(opts, %ServerOnly{}) do
      [] -> []
      new_opts -> [new_opts]
    end
  end

  # Rules 4 to 6 of the moduledoc in a term. The structs go first: a field that holds options is
  # compared with the default as declared.
  defp hide_term(term, hidden) do
    term
    |> hide_term_defaults(hidden)
    |> hide_term_opts()
  end

  # Rule 4 of the moduledoc in a term, see hide_literal_defaults/2.
  defp hide_term_defaults(%{__struct__: type} = struct, hidden) when is_map_key(hidden, type) do
    hidden_defaults = hidden[type]

    struct
    |> Map.to_list()
    |> Map.new(fn {name, value} ->
      case hidden_defaults do
        %{^name => default} when default === value ->
          {name, %ServerOnly{__meta__: %{field: name}}}

        _hidden_defaults ->
          {hide_term_defaults(name, hidden), hide_term_defaults(value, hidden)}
      end
    end)
  end

  defp hide_term_defaults(term, hidden), do: walk_term(term, &hide_term_defaults(&1, hidden))

  # Rules 5 and 6 of the moduledoc in a term, where every option is a literal, see hide_code_opts/1.
  defp hide_term_opts({name, type, opts}) when is_atom(name) and is_list(opts) do
    new_opts =
      opts
      |> hide_allow_opts(name, type, :term)
      |> hide_term_opts(%{field: name})
      |> hide_each_term_opts()

    {name, hide_term_opts(type), new_opts}
  end

  defp hide_term_opts({_operation, _to, _via, _predicates, _name, _fields} = rule) do
    rule
    |> Tuple.to_list()
    |> hide_policy_values(:term)
    |> hide_each_term_opts()
    |> List.to_tuple()
  end

  defp hide_term_opts(tuple) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> hide_each_term_opts()
    |> List.to_tuple()
  end

  defp hide_term_opts(items) when is_list(items) do
    items
    |> hide_term_opts(%{})
    |> hide_each_term_opts()
  end

  defp hide_term_opts(map) when is_map(map) do
    pairs = Map.to_list(map)

    visible_pairs =
      if is_map_key(map, :__struct__), do: pairs, else: hide_term_opts(pairs, %{})

    visible_pairs
    |> hide_each_term_opts()
    |> Map.new()
  end

  # A native record's values can hold options, and its fields aren't options themselves.
  defp hide_term_opts(term), do: walk_term(term, &hide_term_opts/1)

  defp hide_term_opts(items, sentinel_meta) do
    if server_only_opts?(items),
      do: hide_opts(items, %ServerOnly{__meta__: sentinel_meta}),
      else: items
  end

  # The given option of an allow declaration, with the values its condition compares hidden when it's
  # the :when one.
  defp hide_when_opt(opt, kind) do
    case tuple_items(opt, kind) do
      [:when, predicates] when is_list(predicates) ->
        put_tuple_items(opt, [:when, hide_predicates_values(predicates, kind)], kind)

      _other ->
        opt
    end
  end

  # The type of the module's Inspect implementation, when it is one.
  defp inspect_target(forms) do
    Enum.find_value(forms, fn
      {:attribute, _anno, :__impl__, impl} -> if impl[:protocol] == Inspect, do: impl[:for]
      _form -> nil
    end)
  end

  # The types of the structs in the module's persisted attributes, whose forms hold the values as terms.
  defp list_attribute_types(forms) do
    Enum.reduce(forms, [], fn
      {:attribute, _anno, _name, value}, acc -> term_struct_types(value, acc)
      _form, acc -> acc
    end)
  end

  # The types of the struct literals in the module's functions: of the maps with a literal __struct__
  # key, in an expression, a guard or a pattern.
  defp list_struct_types(forms) do
    forms
    |> Enum.filter(&match?({:function, _anno, _name, _arity, _clauses}, &1))
    |> reduce_maps([], fn fields, acc ->
      case struct_type(fields) do
        nil -> acc
        type -> [type | acc]
      end
    end)
    |> Enum.reverse()
  end

  # Whether the given Elixir AST holds only what a copied value can, by the same rule as literal?/1 in
  # Hologram.Compiler, which says why. A named function capture is a literal, though the name in a
  # local one looks like a variable.
  defp literal_ast?({:&, _meta, [{:/, _slash_meta, [{name, _name_meta, context}, _arity]}]})
       when is_atom(name) and is_atom(context) do
    true
  end

  defp literal_ast?(
         {:&, _meta,
          [{:/, _slash_meta, [{{:., _dot_meta, [module, _name]}, _call_meta, []}, _arity]}]}
       )
       when is_atom(module) do
    true
  end

  defp literal_ast?({form, _meta, _args}) when form in [:&, :fn, :for, :try, :with], do: false

  # A variable, _ or __STACKTRACE__. A pin holds a variable.
  defp literal_ast?({name, _meta, context}) when is_atom(name) and is_atom(context), do: false

  defp literal_ast?({:"::", _meta, [value, spec]}) do
    literal_ast?(value) and literal_segment_spec?(spec)
  end

  defp literal_ast?({form, _meta, args}), do: literal_ast?(form) and literal_ast?(args)

  defp literal_ast?({left, right}), do: literal_ast?(left) and literal_ast?(right)

  defp literal_ast?(items) when is_list(items), do: Enum.all?(items, &literal_ast?/1)

  defp literal_ast?(_ast), do: true

  # The spec of a bitstring segment, whose type names look like variables.
  defp literal_segment_spec?({:-, _meta, [left, right]}) do
    literal_segment_spec?(left) and literal_segment_spec?(right)
  end

  defp literal_segment_spec?({:size, _meta, args}), do: literal_ast?(args)

  defp literal_segment_spec?(_spec), do: true

  # Whether the given value holds only what a copied one can. A term always does.
  defp literal_value?(ast, :ast), do: literal_ast?(ast)

  defp literal_value?(_term, :term), do: true

  # Maps the items of a list, or returns it as it is when it's an improper one.
  defp map_items(items, fun) do
    if List.improper?(items), do: items, else: Enum.map(items, fun)
  end

  # The term a literal form spells, or :error when the form isn't a literal. Fields of a map
  # pattern are made assoc ones first, which :erl_parse.normalise/1 requires.
  defp literal_term(form) do
    term =
      form
      |> to_assoc_fields()
      |> :erl_parse.normalise()

    {:ok, term}
  rescue
    _error -> :error
  catch
    _kind, _reason -> :error
  end

  # The types the module's forms name, unique, see list_named_types/1.
  defp named_types(module, forms) do
    own_types = if own_entity_type?(forms), do: [module], else: []

    inspect_types =
      forms
      |> inspect_target()
      |> List.wrap()

    own_types
    |> Enum.concat(list_struct_types(forms))
    |> Enum.concat(list_attribute_types(forms))
    |> Enum.concat(inspect_types)
    |> Enum.uniq()
  end

  defp own_entity_type?(forms) do
    Enum.any?(forms, &match?({:function, _anno, :__is_hologram_entity__, 0, _clauses}, &1))
  end

  defp placeholder(:ast), do: Macro.escape(%ServerOnly{})

  defp placeholder(:term), do: %ServerOnly{}

  # A macro can give a pair in the form of the other tuples, which the IR doesn't tell apart.
  defp plain_pair({:{}, _meta, [left, right]}), do: {left, right}

  defp plain_pair(ast), do: ast

  defp policy_fields?(nil, _kind), do: true

  defp policy_fields?(fields, kind) do
    case tuple_items(fields, kind) do
      [option, names] when option in [:except, :only] -> proper_list?(names, kind)
      _other -> false
    end
  end

  # Whether the given items of a 6-tuple have the shape of a policy rule, as __policies__/0 lists it.
  defp policy_items?([operation, _to, _via, predicates, name, fields], kind) do
    policy_operation?(operation, kind) and proper_list?(predicates, kind) and is_atom(name) and
      policy_fields?(fields, kind)
  end

  # Whether the given value is an operation an allow line can grant, bare or with the roles it is
  # about.
  defp policy_operation?(name, _kind) when is_atom(name) do
    name in Policy.framework_operations() or name in Policy.job_operations()
  end

  defp policy_operation?(operation, kind) do
    case tuple_items(operation, kind) do
      [name, _roles] when is_atom(name) -> policy_operation?(name, kind)
      _other -> false
    end
  end

  # Whether the given value is a list with no tail of its own. In Elixir AST a tail is in the last
  # item.
  defp proper_list?(items, :ast) when is_list(items) do
    not Enum.any?(items, &match?({:|, _meta, [_head, _tail]}, &1))
  end

  defp proper_list?(items, :term) when is_list(items), do: not List.improper?(items)

  defp proper_list?(_value, _kind), do: false

  # The given tuple with the given items in place of its own. In Elixir AST it keeps its form, so that
  # a tuple with nothing hidden stays the same.
  defp put_tuple_items({:{}, meta, _items}, items, :ast), do: {:{}, meta, items}

  defp put_tuple_items({_left, _right}, [left, right], :ast), do: {left, right}

  defp put_tuple_items(_tuple, items, :term), do: List.to_tuple(items)

  # Whether the given value is a quantifier's source: a list of relationships, or one read on a row
  # above.
  defp quantifier_source?(source, kind) do
    proper_list?(source, kind) or match?([:outer, _levels, _hops], tuple_items(source, kind))
  end

  # The module, its debug info's backend and data, or nil when the module isn't compiled by Elixir or
  # is the grant type. A module is compiled by Elixir when it exports __info__/1 and its debug info
  # isn't plain Erlang forms, which an Erlang module exporting __info__/1, or a BEAM hide/1 returned,
  # has.
  defp read_elixir_data(binary) do
    {:ok, {module, [exports: exports]}} = :beam_lib.chunks(binary, [:exports])

    if {:__info__, 1} in exports and module != RoleGrant do
      case read_debug_info(binary, module) do
        {:debug_info_v1, :erl_abstract_code, _data} -> nil
        {:debug_info_v1, backend, {:elixir_v1, _meta, _specs} = data} -> {module, backend, data}
        _other -> raise debug_info_error(module)
      end
    end
  end

  # Read only after the exports, since decoding the debug info of every OTP module on each build
  # costs far more than the exports check.
  defp read_debug_info(binary, module) do
    case :beam_lib.chunks(binary, [:debug_info]) do
      {:ok, {^module, [debug_info: debug_info]}} -> debug_info
      {:error, :beam_lib, _reason} -> nil
    end
  end

  # Applies the function to the fields of every 3-element map form, outermost first.
  defp reduce_maps({:map, _anno, fields} = form, acc, fun) when is_list(fields) do
    form
    |> Tuple.to_list()
    |> reduce_maps(fun.(fields, acc), fun)
  end

  defp reduce_maps(form, acc, fun) when is_tuple(form) do
    form
    |> Tuple.to_list()
    |> reduce_maps(acc, fun)
  end

  defp reduce_maps(forms, acc, fun) when is_list(forms) do
    Enum.reduce(forms, acc, &reduce_maps(&1, &2, fun))
  end

  defp reduce_maps(_term, acc, _fun), do: acc

  # Whether the given pair of a rule's predicates asks a role or an operation of the row after the
  # change, along a chain of relationship names.
  defp role_or_operation_check?(name, hops, kind) do
    match?([check, _asked] when check in [:can, :has_role], tuple_items(name, kind)) and
      proper_list?(hops, kind)
  end

  # Only function forms are rewritten and searched: attribute forms hold raw terms, like the values
  # of persisted module attributes, which can be improper lists.
  defp rewrite(forms, module, hidden) do
    new_forms =
      case hidden do
        %{^module => hidden_defaults} ->
          names = Map.keys(hidden_defaults)
          Enum.map(forms, &rewrite_own_function(&1, module, names))

        _hidden ->
          hide_inspect_target_defaults(forms, hidden)
      end

    Enum.map(new_forms, fn
      {:function, _anno, _name, _arity, _clauses} = function ->
        hide_literal_defaults(function, hidden)

      form ->
        form
    end)
  end

  defp rewrite_own_function({:function, anno, :__struct__, arity, clauses}, module, names)
       when arity in [0, 1] do
    {:function, anno, :__struct__, arity, hide_own_struct(clauses, module, names)}
  end

  defp rewrite_own_function({:function, anno, :__info__, 1, clauses}, _module, names) do
    {:function, anno, :__info__, 1, hide_info_defaults(clauses, names)}
  end

  defp rewrite_own_function(form, _module, _names), do: form

  # Whether the terms are the same, except that the rewritten one can hold the sentinel of a
  # server-only attribute where the original holds that attribute's default in one of the types in
  # hidden. A list is walked cell by cell, so it can be an improper one.
  defp same_apart_from_defaults?(term, term, _hidden), do: true

  defp same_apart_from_defaults?(
         original,
         %ServerOnly{__meta__: %{field: name} = meta},
         hidden
       )
       when map_size(meta) == 1 do
    Enum.any?(hidden, fn {_type, defaults} ->
      case defaults do
        %{^name => default} -> default === original
        _defaults -> false
      end
    end)
  end

  defp same_apart_from_defaults?([original | originals], [rewritten | rewrittens], hidden) do
    same_apart_from_defaults?(original, rewritten, hidden) and
      same_apart_from_defaults?(originals, rewrittens, hidden)
  end

  defp same_apart_from_defaults?(original, rewritten, hidden)
       when is_tuple(original) and is_tuple(rewritten) do
    originals = Tuple.to_list(original)
    rewrittens = Tuple.to_list(rewritten)

    same_apart_from_defaults?(originals, rewrittens, hidden)
  end

  defp same_apart_from_defaults?(original, rewritten, hidden)
       when is_map(original) and is_map(rewritten) and map_size(original) == map_size(rewritten) do
    original
    |> Map.to_list()
    |> Enum.all?(fn {key, value} ->
      case rewritten do
        %{^key => rewritten_value} -> same_apart_from_defaults?(value, rewritten_value, hidden)
        _rewritten -> false
      end
    end)
  end

  defp same_apart_from_defaults?(_original, _rewritten, _hidden), do: false

  # The sentinel of the given attribute as a map literal whose fields, nested ones too, are of the
  # given kind: exact in a pattern, assoc in an expression.
  defp sentinel(name, anno, kind) do
    %ServerOnly{__meta__: %{field: name}}
    |> :erl_parse.abstract()
    |> then(&:erl_parse.map_anno(fn _anno -> anno end, &1))
    |> as_field_kind(kind)
  end

  # Whether the given items, of a list or a map, in Elixir AST or as terms, are options that hold
  # server_only: true. When a list repeats the option, the first one counts, as in an entity type.
  defp server_only_opts?(items) do
    Keyword.keyword?(items) and Keyword.get(items, :server_only) == true
  end

  # The entity type a map literal's fields name with a literal __struct__ key, or nil.
  defp struct_type(fields) do
    Enum.find_value(fields, fn
      {_kind, _anno, {:atom, _key_anno, :__struct__}, {:atom, _value_anno, type}} -> type
      _field -> nil
    end)
  end

  # The types of the structs in the given term, nested ones too, in front of the given types.
  defp term_struct_types([head | tail], types) do
    term_struct_types(tail, term_struct_types(head, types))
  end

  defp term_struct_types(tuple, types) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> term_struct_types(types)
  end

  defp term_struct_types(map, types) when is_map(map) do
    new_types =
      case map do
        %{__struct__: type} when is_atom(type) -> [type | types]
        _map -> types
      end

    map
    |> Map.to_list()
    |> term_struct_types(new_types)
  end

  if NativeRecord.supported?() do
    defp term_struct_types(record, types) when :erlang.is_record(record) do
      {_module, _name, _exported?, pairs} = NativeRecord.to_parts(record)
      term_struct_types(pairs, types)
    end
  end

  defp term_struct_types(_term, types), do: types

  defp to_assoc_fields({:map_field_exact, anno, key, value}) do
    {:map_field_assoc, anno, to_assoc_fields(key), to_assoc_fields(value)}
  end

  defp to_assoc_fields(form) when is_tuple(form) do
    form
    |> Tuple.to_list()
    |> Enum.map(&to_assoc_fields/1)
    |> List.to_tuple()
  end

  defp to_assoc_fields(forms) when is_list(forms), do: Enum.map(forms, &to_assoc_fields/1)

  defp to_assoc_fields(term), do: term

  # The items of the given tuple, or nil when the value isn't one.
  defp tuple_items({:{}, _meta, items}, :ast) when is_list(items), do: items

  defp tuple_items({left, right}, :ast), do: [left, right]

  defp tuple_items(tuple, :term) when is_tuple(tuple), do: Tuple.to_list(tuple)

  defp tuple_items(_value, _kind), do: nil

  # Applies the function to each element of a form or a list of forms.
  defp walk(form, fun) when is_tuple(form) do
    form
    |> Tuple.to_list()
    |> Enum.map(fun)
    |> List.to_tuple()
  end

  defp walk(forms, fun) when is_list(forms), do: Enum.map(forms, fun)

  defp walk(term, _fun), do: term

  # Applies the function to each element of a term: the items of a list, which can be an improper one,
  # or a tuple, the keys and values of a map, or the values of a native record.
  defp walk_term([head | tail], fun) when is_list(tail), do: [fun.(head) | walk_term(tail, fun)]

  defp walk_term([head | tail], fun), do: [fun.(head) | fun.(tail)]

  defp walk_term(tuple, fun) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> Enum.map(fun)
    |> List.to_tuple()
  end

  defp walk_term(map, fun) when is_map(map) do
    map
    |> Map.to_list()
    |> Map.new(fn {key, value} -> {fun.(key), fun.(value)} end)
  end

  if NativeRecord.supported?() do
    defp walk_term(record, fun) when :erlang.is_record(record),
      do: NativeRecord.map_values(record, fun)
  end

  defp walk_term(term, _fun), do: term

  # Whether a map pattern spells every field of the entity type's struct.
  defp whole_struct?(fields, type) do
    keys = for {_kind, _anno, {:atom, _key_anno, key}, _value} <- fields, do: key

    struct_keys =
      type.__struct__()
      |> Map.keys()
      |> Enum.sort()

    Enum.sort(keys) == struct_keys
  end

  # The given entity types, each with its server-only attributes and their defaults. Types without
  # server-only attributes are left out.
  defp with_hidden_defaults(entity_types) do
    for type <- entity_types,
        defaults = hidden_defaults(type),
        defaults != %{},
        do: {type, defaults}
  end
end
