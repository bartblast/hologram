defmodule Hologram.Compiler.Bytecode.ServerOnlyDefaults do
  @moduledoc """
  Hides the defaults of server-only attributes in an Elixir module's BEAM, so that the code compiled
  from it to JS (see `Hologram.Compiler.Bytecode`) holds none of them. The bytecode counterpart of
  `Hologram.Compiler.hide_server_only_defaults/2`.

  The module is rewritten before it's compiled to JS, not its instructions: its Erlang abstract
  forms are read from the BEAM's debug info, `%ServerOnly{}` is put in them, and they are compiled
  back to a BEAM binary in memory. Nothing is written to disk and the VM's loaded module is
  untouched. The instructions can't be rewritten instead: the Erlang compiler folds a field read of
  a struct built in the same function into the plain value, and a whole-struct pattern becomes one
  comparison per field, shared with the patterns of some fields, which keep the value the code
  spells.

  The rewrite puts `%ServerOnly{__meta__: %{field: name}}` in place of a default:

    1. an entity type's own `__struct__/0` and `__struct__/1` hold it in every server-only
       attribute, whatever its value
    2. an entity type's own `__info__(:struct)` holds it as the default of each server-only
       attribute, and its own `__attributes__/0` as the `:default` of each server-only attribute
       that declares one
    3. the defaults that an `Inspect` implementation derived with `optional:` for an entity type
       compares the fields with hold it, as do the same of a hand-written implementation that
       looks a default up with the same code
    4. a map literal of an entity type's struct holds it in each server-only attribute whose value
       equals the default: in an expression or a guard always, in a pattern only when the pattern
       spells every field of the struct. A pattern of some of the fields, a struct update and a
       value the code compares a field with keep the values the code spells, as do values computed
       at compile time from a struct, like `Map.from_struct(%Voucher{})`, since nothing in them
       names the entity type

  A value equals a default when it's a literal of the same term, compared with `===`, so `-0.0`
  isn't `0.0`. The MD5 and fun hashes of a rewritten module differ from the server's:
  `Hologram.Compiler.CompiledErlang.beam_file/2` puts the server's back. A fun the server makes in
  code the rewrite drops, like a branch taken only for a default, has no code on the client.

  The grant type (`Hologram.Auth.RoleGrant`) is left out: it declares no server-only attribute, and
  listing its attributes reads the compiled data model.
  """

  alias Hologram.Auth.RoleGrant
  alias Hologram.Compiler.Bytecode.ErlangForms
  alias Hologram.Entity.ServerOnly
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
  Returns the given BEAM binary with the defaults of server-only attributes hidden (see the
  moduledoc), or the same binary when there is nothing to hide, or the module isn't compiled by
  Elixir: values written by hand in an Erlang source file aren't struct defaults.

  A rewritten BEAM carries its forms as Erlang debug info when the module was compiled with
  `:debug_info` in its compile options, and has no debug info at all otherwise. Either way it has
  no Elixir debug info, so it counts as an Erlang module: `hide/1` returns it as it is, and
  `list_hidden/1` returns `[]` for it.

  Raises `Hologram.CompileError` when the module is compiled by Elixir without debug info, or when
  its rewritten forms don't compile.
  """
  @spec hide(binary) :: binary
  def hide(binary) do
    case read_forms(binary) do
      {module, forms, compile_opts} ->
        hidden = hidden_by_type(module, forms)
        new_forms = rewrite(forms, module, hidden)

        if new_forms == forms do
          binary
        else
          ErlangForms.compile!(
            new_forms,
            module,
            compile_opts,
            "with the defaults of its server-only attributes hidden"
          )
        end

      nil ->
        binary
    end
  end

  @doc """
  Returns the entity types that the given BEAM binary's module names and that have server-only
  attributes, each with those attributes and their defaults (`nil` when an attribute declares
  none), sorted by type. A type is named by a map literal of its struct, as the type of the
  module's derived `Inspect` implementation, or as the module itself.

  Returns `[]` for a module that isn't compiled by Elixir. Raises `Hologram.CompileError` when the
  module is compiled by Elixir without debug info.
  """
  @spec list_hidden(binary) :: [{module, %{atom => term}}]
  def list_hidden(binary) do
    case read_forms(binary) do
      {module, forms, _compile_opts} ->
        module
        |> hidden_by_type(forms)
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

  defp debug_info_error(module) do
    Hologram.CompileError.exception(
      message:
        "#{inspect(module)} has no debug info, so the defaults of server-only attributes in it " <>
          "can't be hidden from the browser. Compile it with debug info, which Mix does unless " <>
          "the :debug_info compiler option is turned off, and don't strip it from the BEAM file."
    )
  end

  # Whether the given module is an entity type whose attributes can be listed, see the moduledoc
  # for the grant type.
  defp entity_type?(RoleGrant), do: false

  defp entity_type?(module) do
    Reflection.has_function?(module, :__is_hologram_entity__, 0)
  end

  # The server-only attributes and their defaults of each entity type the forms name, by type, see
  # list_hidden/1. Types without server-only attributes are left out.
  defp hidden_by_type(module, forms) do
    own_types = if own_entity_type?(forms), do: [module], else: []

    inspect_types =
      forms
      |> inspect_target()
      |> List.wrap()

    other_types =
      forms
      |> list_struct_types()
      |> Enum.concat(inspect_types)
      |> Enum.uniq()
      |> Enum.filter(&entity_type?/1)

    own_types
    |> Enum.concat(other_types)
    |> Enum.uniq()
    |> Enum.reject(&(&1 == RoleGrant))
    |> Enum.map(&{&1, hidden_defaults(&1)})
    |> Enum.reject(fn {_type, defaults} -> defaults == %{} end)
    |> Map.new()
  end

  # The server-only attributes of the given entity type with their defaults.
  defp hidden_defaults(entity_type) do
    for {name, _type, opts} <- entity_type.__attributes__(),
        opts[:server_only] == true,
        into: %{},
        do: {name, opts[:default]}
  end

  # Rule 2 of the moduledoc: the {name, type, opts} tuples __attributes__/0 lists the attributes
  # with, whose opts are a literal list.
  defp hide_attribute_defaults(
         {:tuple, anno, [{:atom, _name_anno, name} = name_form, type_form, opts_form]} = form,
         names
       ) do
    if name in names do
      {:tuple, anno, [name_form, type_form, hide_default_option(opts_form, name)]}
    else
      walk(form, &hide_attribute_defaults(&1, names))
    end
  end

  defp hide_attribute_defaults(form, names), do: walk(form, &hide_attribute_defaults(&1, names))

  defp hide_default_option(
         {:cons, anno, {:tuple, option_anno, [{:atom, _key_anno, :default} = key, _value]}, tail},
         name
       ) do
    option = {:tuple, option_anno, [key, sentinel(name, option_anno, :map_field_assoc)]}
    {:cons, anno, option, hide_default_option(tail, name)}
  end

  defp hide_default_option({:cons, anno, head, tail}, name) do
    {:cons, anno, head, hide_default_option(tail, name)}
  end

  defp hide_default_option(form, _name), do: form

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

  # The type of the module's Inspect implementation, when it is one.
  defp inspect_target(forms) do
    Enum.find_value(forms, fn
      {:attribute, _anno, :__impl__, impl} -> if impl[:protocol] == Inspect, do: impl[:for]
      _form -> nil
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

  defp own_entity_type?(forms) do
    Enum.any?(forms, &match?({:function, _anno, :__is_hologram_entity__, 0, _clauses}, &1))
  end

  defp read_elixir_forms(module, debug_info) do
    with {:debug_info_v1, backend, {:elixir_v1, meta, _specs} = data} <- debug_info,
         {:ok, forms} <- backend.debug_info(:erlang_v1, module, data, []) do
      {module, forms, Map.get(meta, :compile_opts, [])}
    else
      _other -> raise debug_info_error(module)
    end
  end

  # The module, its Erlang forms and the options it was compiled with, read from its debug info, or
  # nil when the module isn't compiled by Elixir or is the grant type. A module is compiled by Elixir
  # when it exports __info__/1 and its debug info isn't plain Erlang forms, which an Erlang module
  # exporting __info__/1, or a BEAM hide/1 returned, has.
  defp read_forms(binary) do
    {:ok, {module, [exports: exports]}} = :beam_lib.chunks(binary, [:exports])

    if {:__info__, 1} in exports and module != RoleGrant do
      case read_debug_info(binary, module) do
        {:debug_info_v1, :erl_abstract_code, _data} -> nil
        debug_info -> read_elixir_forms(module, debug_info)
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

  defp rewrite_own_function({:function, anno, :__attributes__, 0, clauses}, _module, names) do
    {:function, anno, :__attributes__, 0, hide_attribute_defaults(clauses, names)}
  end

  defp rewrite_own_function({:function, anno, :__info__, 1, clauses}, _module, names) do
    {:function, anno, :__info__, 1, hide_info_defaults(clauses, names)}
  end

  defp rewrite_own_function(form, _module, _names), do: form

  # The sentinel of the given attribute as a map literal whose fields, nested ones too, are of the
  # given kind: exact in a pattern, assoc in an expression.
  defp sentinel(name, anno, kind) do
    %ServerOnly{__meta__: %{field: name}}
    |> :erl_parse.abstract()
    |> then(&:erl_parse.map_anno(fn _anno -> anno end, &1))
    |> as_field_kind(kind)
  end

  # The entity type a map literal's fields name with a literal __struct__ key, or nil.
  defp struct_type(fields) do
    Enum.find_value(fields, fn
      {_kind, _anno, {:atom, _key_anno, :__struct__}, {:atom, _value_anno, type}} -> type
      _field -> nil
    end)
  end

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

  # Applies the function to each element of a form or a list of forms.
  defp walk(form, fun) when is_tuple(form) do
    form
    |> Tuple.to_list()
    |> Enum.map(fun)
    |> List.to_tuple()
  end

  defp walk(forms, fun) when is_list(forms), do: Enum.map(forms, fun)

  defp walk(term, _fun), do: term

  # Whether a map pattern spells every field of the entity type's struct.
  defp whole_struct?(fields, type) do
    keys = for {_kind, _anno, {:atom, _key_anno, key}, _value} <- fields, do: key

    struct_keys =
      type.__struct__()
      |> Map.keys()
      |> Enum.sort()

    Enum.sort(keys) == struct_keys
  end
end
