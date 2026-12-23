defmodule Hologram.Test.TermGenerator do
  @moduledoc false

  # Generates arguments for calls to an Erlang function from the function's spec, so a differential
  # run reaches the clauses the function really has. Generation is seeded and deterministic.

  alias Hologram.Test.MadeFun

  @atoms [:a, :b, :c, :ok, :error, :undefined, true, false, nil]

  @big_integer Integer.pow(2, 64)

  @max_depth 3

  # The most type nodes a spec clause may expand. The largest clause in lists, ordsets, orddict,
  # proplists, sets, maps, gb_trees, gb_sets, queue and unicode expands 181 on OTP 29.
  @max_type_nodes 10_000

  # How many outcomes a drawn fun has, so its calls don't all end the same way.
  @fun_outcomes 4

  @boolean_gen {:one_of, [{:literal, true}, {:literal, false}]}

  @max_list_length 5

  @max_tuple_size 4

  @max_bits 64

  # The largest minimum size of a bitstring type, in bits. Past it, drawing one alone would take
  # more memory than a test should, and a shorter bitstring wouldn't fit the type.
  @max_min_bits 65_536

  # The most times a nonempty_improper_list/2 tail is drawn while it comes out a list. After that
  # the list is kept when the tail type admits only lists, and the call is dropped otherwise.
  @max_tail_draws 20

  @typep int_bound :: integer | :neg_inf | :pos_inf

  @typep tail :: nil | {:maybe, gen} | {:always, gen} | {:improper, gen}

  @typep gen ::
           :term
           | :atom
           | :float
           | :char
           | :iolist
           | {:literal, term}
           | {:one_of, [gen, ...]}
           | {:integer, int_bound, int_bound}
           | {:bits, non_neg_integer, non_neg_integer}
           | {:list, gen, 0 | 1, tail}
           | {:tuple, :any | [gen]}
           | {:map, :any | [{:exact | :assoc, gen, gen}]}
           | {:fun, arity | :any, gen}

  @doc """
  Generates up to `count` distinct arg lists for the function `{name, arity}` of the module (a
  module atom or a BEAM binary with debug info), from the rand state seeded with `seed`.

  Each call picks one of the function's spec clauses and draws each arg from its type. With a 1/10
  chance one random arg is then replaced by a term() draw, to reach error paths, unless
  `wrong_args: false` is given. A function without a spec gets term() args. A fun type gives a fun
  built by `Hologram.Test.MadeFun.build/2`, which runs on the client too, with the type's arity
  and results of its result type, and which may raise for some args. The types of the fun's own
  args are ignored. A type the generator can't build is unsupported, like a fun type with a larger
  arity than `build/2` takes or an unsupported result type: a union drops such alternatives, and a
  function whose every spec clause needs one returns `{:unsupported, form}`. Raises when the
  module has no debug info.
  """
  @spec generate_args(module | binary, {atom, arity}, non_neg_integer, integer, keyword) ::
          {:ok, [[term]]} | {:unsupported, atom}
  def generate_args(module_or_binary, function, count, seed, opts \\ []) do
    module_or_binary
    |> generate_args_by_function([function], count, seed, opts)
    |> Map.fetch!(function)
  end

  @doc """
  Returns a map of each of the functions to what `generate_args/5` returns for it, reading the
  module's debug info once. Reads nothing and returns an empty map when there are no functions.
  """
  @spec generate_args_by_function(
          module | binary,
          [{atom, arity}],
          non_neg_integer,
          integer,
          keyword
        ) :: %{{atom, arity} => {:ok, [[term]]} | {:unsupported, atom}}
  def generate_args_by_function(module_or_binary, functions, count, seed, opts \\ [])

  def generate_args_by_function(_module_or_binary, [], _count, _seed, _opts), do: %{}

  def generate_args_by_function(module_or_binary, functions, count, seed, opts) do
    specs = fetch_specs!(module_or_binary)
    {module, own_defs} = fetch_defs!(module_or_binary)
    atoms = Enum.uniq(@atoms ++ literal_atoms(specs))
    wrong_args? = Keyword.get(opts, :wrong_args, true)

    # The loaded definitions are passed on, so a remote module's debug info is read once too.
    {generated, _acc} =
      Enum.map_reduce(functions, {%{module => own_defs}, MapSet.new()}, fn function, acc ->
        clauses = spec_clauses(specs, function)
        {defs, _seen} = acc = load_defs(clauses, module, acc)

        ctx = %{module: module, env: %{}, stack: [], defs: defs, nodes: nil}
        state = %{atoms: atoms, rand: :rand.seed_s(:exsss, {seed, :erlang.phash2(function), 0})}

        {{function, draw_calls(clauses, function, count, wrong_args?, ctx, state)}, acc}
      end)

    Map.new(generated)
  end

  defp draw_calls(clauses, {_name, arity}, count, wrong_args?, ctx, state) do
    with {:ok, clause_gens} <- arg_gens(clauses, arity, ctx) do
      {calls, _state} =
        Enum.map_reduce(1..count//1, state, fn _index, state ->
          draw_call(clause_gens, arity, wrong_args?, state)
        end)

      case Enum.reject(calls, &(&1 == :dropped)) do
        [] when count > 0 -> {:unsupported, :improper_tail}
        kept -> {:ok, Enum.uniq(kept)}
      end
    end
  end

  defp fetch_specs!(module_or_binary) do
    case Code.Typespec.fetch_specs(module_or_binary) do
      # A spec written as -spec module:name(...) is keyed {module, name, arity}.
      {:ok, specs} ->
        Enum.map(specs, fn
          {{_module, name, arity}, clauses} -> {{name, arity}, clauses}
          spec -> spec
        end)

      :error ->
        raise_no_debug_info(module_or_binary)
    end
  end

  defp fetch_defs!(module_or_binary) do
    case read_defs(object_code(module_or_binary)) do
      {_module, _defs} = module_defs -> module_defs
      :error -> raise_no_debug_info(module_or_binary)
    end
  end

  defp raise_no_debug_info(module_or_binary) do
    name = if is_atom(module_or_binary), do: inspect(module_or_binary), else: "the binary"
    raise ArgumentError, "can't read the specs of #{name}, it has no debug info"
  end

  defp object_code(binary) when is_binary(binary), do: binary

  defp object_code(module) do
    case :code.get_object_code(module) do
      {^module, binary, _filename} -> binary
      :error -> nil
    end
  end

  # The module's type definitions, keyed {name, arity} with their params and form, and its record
  # definitions, keyed by name with each field's name and type, read from its debug info.
  defp read_defs(nil), do: :error

  defp read_defs(binary) do
    with {:ok, {module, [debug_info: {:debug_info_v1, backend, data}]}} <-
           :beam_lib.chunks(binary, [:debug_info]),
         {:ok, forms} <- backend.debug_info(:erlang_v1, module, data, []) do
      types =
        for {:attribute, _anno, kind, {name, form, params}} <- forms,
            kind in [:type, :opaque, :nominal],
            into: %{},
            do: {{name, length(params)}, {params, form}}

      records =
        for {:attribute, _anno, :record, {name, fields}} <- forms,
            into: %{},
            do: {name, Enum.map(fields, &record_field/1)}

      {module, %{types: types, records: records}}
    else
      _error -> :error
    end
  end

  defp record_field({:typed_record_field, field, type}), do: {record_field_name(field), type}

  # An untyped field is any().
  defp record_field(field), do: {record_field_name(field), {:type, 0, :any, []}}

  defp record_field_name({:record_field, _anno, {:atom, _name_anno, name}}), do: name

  defp record_field_name({:record_field, _anno, {:atom, _name_anno, name}, _default}), do: name

  # Loads the definitions of the modules whose types the forms reach, following user and remote
  # types and records. The accumulator holds the definitions by module, :error for a module
  # without debug info, and the types and records already followed.
  defp load_defs({:user_type, _anno, name, args}, module, acc) do
    follow(module, {:type, {name, length(args)}}, load_defs(args, module, acc))
  end

  defp load_defs(
         {:remote_type, _anno, [{:atom, _module_anno, remote}, {:atom, _name_anno, name}, args]},
         module,
         acc
       ) do
    follow(remote, {:type, {name, length(args)}}, load_defs(args, module, acc))
  end

  defp load_defs({:type, _anno, :record, [{:atom, _name_anno, name} | field_types]}, module, acc) do
    follow(module, {:record, name}, load_defs(field_types, module, acc))
  end

  defp load_defs(list, module, acc) when is_list(list),
    do: Enum.reduce(list, acc, &load_defs(&1, module, &2))

  defp load_defs(tuple, module, acc) when is_tuple(tuple),
    do: load_defs(Tuple.to_list(tuple), module, acc)

  defp load_defs(_other, _module, acc), do: acc

  defp follow(module, item, {defs, seen} = acc) do
    if MapSet.member?(seen, {module, item}) do
      acc
    else
      defs = Map.put_new_lazy(defs, module, fn -> module_defs(module) end)
      acc = {defs, MapSet.put(seen, {module, item})}

      case definition(defs[module], item) do
        nil -> acc
        form -> load_defs(form, module, acc)
      end
    end
  end

  defp definition(%{types: types}, {:type, type}) do
    with {_params, form} <- types[type], do: form
  end

  defp definition(%{records: records}, {:record, name}), do: records[name]

  defp definition(:error, _item), do: nil

  defp module_defs(module) do
    case read_defs(object_code(module)) do
      {^module, defs} -> defs
      _error -> :error
    end
  end

  # The atoms a module's specs name, added to the atom pool so atom() args hit the atoms the
  # functions match on.
  defp literal_atoms(specs) do
    specs
    |> collect_atoms([])
    |> Enum.reverse()
  end

  defp collect_atoms({:atom, _anno, atom}, acc) when is_atom(atom), do: [atom | acc]

  defp collect_atoms({:remote_type, _anno, [_module, _name, args]}, acc),
    do: collect_atoms(args, acc)

  # A when constraint names its kind, is_subtype, as an atom.
  defp collect_atoms({:type, _anno, :constraint, [_kind, args]}, acc),
    do: collect_atoms(args, acc)

  # A record field type names its field as an atom.
  defp collect_atoms({:type, _anno, :field_type, [_field, type]}, acc),
    do: collect_atoms(type, acc)

  defp collect_atoms(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect_atoms/2)

  defp collect_atoms(tuple, acc) when is_tuple(tuple),
    do: collect_atoms(Tuple.to_list(tuple), acc)

  defp collect_atoms(_other, acc), do: acc

  defp spec_clauses(specs, function) do
    case List.keyfind(specs, function, 0) do
      {^function, clauses} -> clauses
      nil -> nil
    end
  end

  defp arg_gens(nil, arity, _ctx), do: {:ok, [List.duplicate(:term, arity)]}

  defp arg_gens(clauses, _arity, ctx) do
    clauses
    |> Enum.map(&budgeted_clause_gens(&1, ctx))
    |> any_ok()
  end

  defp budgeted_clause_gens(clause, ctx) do
    nodes = :counters.new(1, [])

    try do
      clause_gens(clause, %{ctx | nodes: nodes})
    catch
      :throw, :type_too_large -> {:unsupported, :type_too_large}
    end
  end

  # A when constraint binds its var to a type in the clause, looked up where the var is used.
  defp clause_gens({:type, _anno, :bounded_fun, [fun, constraints]}, ctx) do
    env =
      Map.new(constraints, fn {:type, _anno, :constraint, [_kind, [{:var, _var_anno, var}, type]]} ->
        {var, {:constraint, type}}
      end)

    clause_gens(fun, %{ctx | env: env})
  end

  defp clause_gens({:type, _anno, :fun, [{:type, _product_anno, :product, args}, _result]}, ctx) do
    all_ok(Enum.map(args, &gen(&1, ctx)))
  end

  defp clause_gens({:type, _anno, form, _args}, _ctx), do: {:unsupported, form}

  # The generators when every result is supported, else the first unsupported result.
  defp all_ok(results) do
    case Enum.find(results, &match?({:unsupported, _form}, &1)) do
      nil -> {:ok, Enum.map(results, &elem(&1, 1))}
      unsupported -> unsupported
    end
  end

  # The supported generators, or the first unsupported result when none is supported.
  defp any_ok(results) do
    case Enum.split_with(results, &match?({:ok, _gen}, &1)) do
      {[], [unsupported | _rest]} -> unsupported
      {supported, _unsupported} -> {:ok, Enum.map(supported, &elem(&1, 1))}
    end
  end

  # Turns a type form from the abstract format into a generator, or {:unsupported, form}, counting
  # the form against the spec clause's budget of @max_type_nodes. Past it, the clause is abandoned:
  # expanding large mutually recursive types, like erl_parse's, grows exponentially.
  @spec gen(tuple, map) :: {:ok, gen} | {:unsupported, atom}
  defp gen(form, ctx) do
    :counters.add(ctx.nodes, 1, 1)

    if :counters.get(ctx.nodes, 1) > @max_type_nodes, do: throw(:type_too_large)

    gen_form(form, ctx)
  end

  # The context of gen/2 holds the module the form is in, the type vars in scope, the user and
  # remote types being expanded, the loaded type and record definitions and the clause's node count.
  defp gen_form({:atom, _anno, atom}, _ctx), do: {:ok, {:literal, atom}}

  defp gen_form({:var, _anno, var}, ctx) do
    case ctx.env do
      %{^var => {:bound, result}} ->
        result

      # Dropping the var while expanding its constraint stops constraints that refer to each
      # other from looping.
      %{^var => {:constraint, type}} ->
        gen(type, %{ctx | env: Map.delete(ctx.env, var)})

      _env ->
        {:ok, :term}
    end
  end

  defp gen_form({:ann_type, _anno, [_var, type]}, ctx), do: gen(type, ctx)

  defp gen_form({:paren_type, _anno, [type]}, ctx), do: gen(type, ctx)

  defp gen_form({:user_type, _anno, name, args}, ctx),
    do: expand(:user_type, ctx.module, name, args, ctx)

  defp gen_form(
         {:remote_type, _anno, [{:atom, _module_anno, module}, {:atom, _name_anno, name}, args]},
         ctx
       ),
       do: expand(:remote_type, module, name, args, ctx)

  defp gen_form({tag, _anno, _value} = expression, _ctx) when tag in [:integer, :char],
    do: {:ok, {:literal, integer_value(expression)}}

  defp gen_form({:op, _anno, _operator, _operand} = expression, _ctx),
    do: {:ok, {:literal, integer_value(expression)}}

  defp gen_form({:op, _anno, _operator, _left, _right} = expression, _ctx),
    do: {:ok, {:literal, integer_value(expression)}}

  defp gen_form({:type, _anno, :union, alternatives}, ctx) do
    with {:ok, gens} <- any_ok(Enum.map(alternatives, &gen(&1, ctx))) do
      {:ok, {:one_of, gens}}
    end
  end

  defp gen_form({:type, _anno, :range, [low, high]}, _ctx),
    do: {:ok, {:integer, integer_value(low), integer_value(high)}}

  defp gen_form({:type, _anno, :binary, [unit_min, unit]}, _ctx) do
    case integer_value(unit_min) do
      min when min > @max_min_bits -> {:unsupported, :binary}
      min -> {:ok, {:bits, min, integer_value(unit)}}
    end
  end

  defp gen_form({:type, _anno, :tuple, :any}, _ctx), do: {:ok, {:tuple, :any}}

  defp gen_form({:type, _anno, :tuple, elements}, ctx) do
    with {:ok, gens} <- all_ok(Enum.map(elements, &gen(&1, ctx))) do
      {:ok, {:tuple, gens}}
    end
  end

  defp gen_form({:type, _anno, :map, :any}, _ctx), do: {:ok, {:map, :any}}

  # An optional field with no generator is left out, since a map without its keys still matches.
  defp gen_form({:type, _anno, :map, fields}, ctx) do
    results =
      fields
      |> Enum.map(&{&1, map_field_gen(&1, ctx)})
      |> Enum.reject(fn {{:type, _anno, kind, _types}, result} ->
        kind == :map_field_assoc and match?({:unsupported, _form}, result)
      end)
      |> Enum.map(&elem(&1, 1))

    with {:ok, field_gens} <- all_ok(results) do
      {:ok, {:map, field_gens}}
    end
  end

  defp gen_form({:type, _anno, :record, [{:atom, _name_anno, name} | field_types]}, ctx) do
    module = ctx.module

    case ctx.defs do
      %{^module => %{records: %{^name => fields}}} ->
        overrides =
          Map.new(field_types, fn {:type, _anno, :field_type, [{:atom, _field_anno, field}, type]} ->
            {field, type}
          end)

        gens = Enum.map(fields, fn {field, type} -> gen(Map.get(overrides, field, type), ctx) end)

        with {:ok, field_gens} <- all_ok(gens) do
          {:ok, {:tuple, [{:literal, name} | field_gens]}}
        end

      _defs ->
        {:unsupported, :record}
    end
  end

  # fun((...) -> result) names no arity.
  defp gen_form({:type, _anno, :fun, [{:type, _any_anno, :any}, result]}, ctx),
    do: fun_gen(:any, result, ctx)

  defp gen_form({:type, _anno, :fun, [{:type, _product_anno, :product, args}, result]}, ctx) do
    arity = length(args)

    if arity > MadeFun.max_arity(),
      do: {:unsupported, :fun},
      else: fun_gen(arity, result, ctx)
  end

  defp gen_form({:type, _anno, name, [element]}, ctx)
       when name in [:list, :nonempty_list] do
    case gen(element, ctx) do
      {:ok, element_gen} -> {:ok, {:list, element_gen, min_length(name), nil}}
      unsupported -> empty_list_or(unsupported, name)
    end
  end

  defp gen_form({:type, _anno, name, [element, tail]}, ctx)
       when name in [
              :maybe_improper_list,
              :nonempty_maybe_improper_list,
              :nonempty_improper_list
            ] do
    element_result = gen(element, ctx)

    case all_ok([element_result, gen(tail, ctx)]) do
      {:ok, [element_gen, tail_gen]} ->
        tail_kind = if name == :nonempty_improper_list, do: :improper, else: :maybe
        {:ok, {:list, element_gen, min_length(name), {tail_kind, tail_gen}}}

      unsupported ->
        proper_list_or(element_result, unsupported, name)
    end
  end

  defp gen_form({:type, _anno, name, []}, _ctx), do: builtin_gen(name)

  defp gen_form({:type, _anno, name, _args}, _ctx), do: {:unsupported, name}

  defp gen_form({tag, _anno, _name, _args}, _ctx), do: {:unsupported, tag}

  defp gen_form({tag, _anno, _args}, _ctx), do: {:unsupported, tag}

  # Expands a user or remote type with its params bound to the args, which are turned into
  # generators where the type is used. A type nested in itself more than @max_depth times is
  # unsupported, so a union keeps only its other alternatives and a list that may be empty is [].
  defp expand(tag, module, name, args, ctx) do
    type = {name, length(args)}
    key = {module, type}

    case ctx.defs do
      %{^module => %{types: %{^type => {params, form}}}} ->
        if Enum.count(ctx.stack, &(&1 == key)) > @max_depth do
          {:unsupported, :recursive_type}
        else
          env = bind_params(params, args, ctx)
          gen(form, %{ctx | module: module, env: env, stack: [key | ctx.stack]})
        end

      _defs ->
        {:unsupported, tag}
    end
  end

  defp bind_params(params, args, ctx) do
    params
    |> Enum.zip(args)
    |> Map.new(fn {{:var, _anno, var}, arg} -> {var, {:bound, gen(arg, ctx)}} end)
  end

  # Proper lists fit a maybe-improper list type, so they stand in when its tail is unsupported.
  defp proper_list_or({:ok, element_gen}, _unsupported, name)
       when name != :nonempty_improper_list,
       do: {:ok, {:list, element_gen, min_length(name), nil}}

  defp proper_list_or(_element_result, unsupported, name), do: empty_list_or(unsupported, name)

  defp empty_list_or({:unsupported, :recursive_type}, name)
       when name in [:list, :maybe_improper_list],
       do: {:ok, {:literal, []}}

  defp empty_list_or(unsupported, _name), do: unsupported

  defp fun_gen(arity, result, ctx) do
    with {:ok, result_gen} <- gen(result, ctx), do: {:ok, {:fun, arity, result_gen}}
  end

  defp map_field_gen({:type, _anno, kind, [key, value]}, ctx)
       when kind in [:map_field_exact, :map_field_assoc] do
    with {:ok, [key_gen, value_gen]} <- all_ok([gen(key, ctx), gen(value, ctx)]) do
      {:ok, {if(kind == :map_field_exact, do: :exact, else: :assoc), key_gen, value_gen}}
    end
  end

  defp min_length(name) when name in [:list, :maybe_improper_list, :string], do: 0

  defp min_length(_name), do: 1

  defp builtin_gen(name) when name in [:any, :term, :dynamic], do: {:ok, :term}

  defp builtin_gen(name) when name in [:atom, :module, :node], do: {:ok, :atom}

  defp builtin_gen(:boolean), do: {:ok, @boolean_gen}

  defp builtin_gen(:integer), do: {:ok, {:integer, :neg_inf, :pos_inf}}

  defp builtin_gen(:non_neg_integer), do: {:ok, {:integer, 0, :pos_inf}}

  defp builtin_gen(:pos_integer), do: {:ok, {:integer, 1, :pos_inf}}

  defp builtin_gen(:neg_integer), do: {:ok, {:integer, :neg_inf, -1}}

  defp builtin_gen(:number), do: {:ok, {:one_of, [{:integer, :neg_inf, :pos_inf}, :float]}}

  defp builtin_gen(:float), do: {:ok, :float}

  defp builtin_gen(:char), do: {:ok, :char}

  defp builtin_gen(name) when name in [:byte, :arity], do: {:ok, {:integer, 0, 255}}

  defp builtin_gen(:binary), do: {:ok, {:bits, 0, 8}}

  defp builtin_gen(:nonempty_binary), do: {:ok, {:bits, 8, 8}}

  defp builtin_gen(:bitstring), do: {:ok, {:bits, 0, 1}}

  defp builtin_gen(:nonempty_bitstring), do: {:ok, {:bits, 1, 1}}

  defp builtin_gen(name) when name in [:list, :nonempty_list],
    do: {:ok, {:list, :term, min_length(name), nil}}

  defp builtin_gen(name) when name in [:maybe_improper_list, :nonempty_maybe_improper_list],
    do: {:ok, {:list, :term, min_length(name), {:maybe, :term}}}

  defp builtin_gen(:string), do: {:ok, {:list, :char, 0, nil}}

  defp builtin_gen(:nonempty_string), do: {:ok, {:list, :char, 1, nil}}

  defp builtin_gen(nil), do: {:ok, {:literal, []}}

  defp builtin_gen(:iolist), do: {:ok, :iolist}

  defp builtin_gen(:iodata), do: {:ok, {:one_of, [:iolist, {:bits, 0, 8}]}}

  defp builtin_gen(:mfa), do: {:ok, {:tuple, [:atom, :atom, {:integer, 0, 255}]}}

  defp builtin_gen(:timeout),
    do: {:ok, {:one_of, [{:literal, :infinity}, {:integer, 0, :pos_inf}]}}

  defp builtin_gen(name) when name in [:fun, :function], do: {:ok, {:fun, :any, :term}}

  defp builtin_gen(name), do: {:unsupported, name}

  defp integer_value({tag, _anno, value}) when tag in [:integer, :char], do: value

  defp integer_value({:op, _anno, operator, operand}),
    do: apply(:erlang, operator, [integer_value(operand)])

  defp integer_value({:op, _anno, operator, left, right}),
    do: apply(:erlang, operator, [integer_value(left), integer_value(right)])

  # A call whose improper list tail kept coming out a list is dropped, as its args would be out of
  # the spec.
  defp draw_call(clauses, arity, wrong_args?, state) do
    {gens, picked_state} = pick(clauses, state)
    {args, args_state} = Enum.map_reduce(gens, picked_state, &draw(&1, @max_depth, &2))
    {roll, rolled_state} = uniform(10, args_state)

    if Map.get(rolled_state, :tail_exhausted?, false) do
      {:dropped, Map.delete(rolled_state, :tail_exhausted?)}
    else
      draw_valid_call(args, arity, wrong_args?, roll, rolled_state)
    end
  end

  defp draw_valid_call(args, arity, wrong_args?, roll, rolled_state) do
    if wrong_args? and arity > 0 and roll == 1 do
      {index, index_state} = uniform(arity, rolled_state)
      {wrong_arg, wrong_arg_state} = draw(:term, @max_depth, index_state)
      {List.replace_at(args, index - 1, wrong_arg), wrong_arg_state}
    else
      {args, rolled_state}
    end
  end

  # Draws a value from a generator, with containers nested at most `depth` levels deep.
  @spec draw(gen, non_neg_integer, map) :: {term, map}
  defp draw(:term, depth, state) do
    scalars = [:atom, {:integer, :neg_inf, :pos_inf}, :float, {:bits, 0, 8}, {:bits, 0, 1}]

    containers =
      if depth > 0 do
        [
          {:list, :term, 0, nil},
          {:list, :term, 1, {:always, :term}},
          {:list, :char, 0, nil},
          {:tuple, :any},
          {:map, :any}
        ]
      else
        []
      end

    {gen, state} = pick(scalars ++ containers, state)
    draw(gen, depth, state)
  end

  defp draw(:atom, _depth, state), do: pick(state.atoms, state)

  defp draw({:literal, value}, _depth, state), do: {value, state}

  defp draw({:one_of, gens}, depth, state) do
    {gen, state} = pick(gens, state)
    draw(gen, depth, state)
  end

  defp draw({:integer, low, high}, _depth, state), do: draw_integer(low, high, state)

  defp draw(:float, _depth, state) do
    {roll, state} = uniform(4, state)

    case roll do
      1 ->
        pick([0.0, -0.0, 1.0, -1.0, 0.5], state)

      2 ->
        {integer, state} = draw_integer(-20, 20, state)
        {integer * 1.0, state}

      _other ->
        {float, rand} = :rand.uniform_real_s(state.rand)
        {float * 40 - 20, %{state | rand: rand}}
    end
  end

  defp draw(:char, _depth, state) do
    {roll, rolled_state} = uniform(8, state)

    case roll do
      1 ->
        draw_integer(0, 255, rolled_state)

      2 ->
        {char, char_state} = uniform(0x110000, rolled_state)
        {char - 1, char_state}

      _other ->
        draw_integer(32, 126, rolled_state)
    end
  end

  defp draw({:bits, unit_min, unit}, _depth, state) do
    {units, units_state} =
      if unit == 0 or unit_min >= @max_bits do
        {0, state}
      else
        draw_integer(0, div(@max_bits - unit_min, unit), state)
      end

    size = unit_min + units * unit
    byte_count = div(size + 7, 8)
    {bytes, rand} = :rand.bytes_s(byte_count, units_state.rand)
    <<bits::bitstring-size(^size), _rest::bitstring>> = bytes

    {bits, %{units_state | rand: rand}}
  end

  defp draw({:list, element_gen, min, tail}, depth, state) do
    {length, length_state} = draw_length(min, @max_list_length, depth, state)
    {elements, elements_state} = draw_many(element_gen, length, depth - 1, length_state)
    {tail, tail_state} = draw_tail(tail, length, depth, elements_state)

    {elements ++ tail, tail_state}
  end

  defp draw(:iolist, depth, state) do
    element_gens = [{:integer, 0, 255}, {:bits, 0, 8}] ++ if depth > 0, do: [:iolist], else: []

    draw({:list, {:one_of, element_gens}, 0, {:maybe, {:bits, 0, 8}}}, depth, state)
  end

  defp draw({:tuple, :any}, depth, state) do
    {size, size_state} = draw_length(0, @max_tuple_size, depth, state)
    {elements, elements_state} = draw_many(:term, size, depth - 1, size_state)

    {List.to_tuple(elements), elements_state}
  end

  defp draw({:tuple, gens}, depth, state) do
    {elements, state} = Enum.map_reduce(gens, state, &draw(&1, max(depth - 1, 0), &2))

    {List.to_tuple(elements), state}
  end

  defp draw({:map, :any}, depth, state) do
    draw({:map, [{:assoc, :term, :term}]}, depth, state)
  end

  defp draw({:map, fields}, depth, state) do
    # Mandatory fields first, so an optional field never takes their key.
    {exact, assoc} = Enum.split_with(fields, &match?({:exact, _key, _value}, &1))

    Enum.reduce(exact ++ assoc, {%{}, state}, fn {kind, key_gen, value_gen}, {map, state} ->
      {count, count_state} =
        if kind == :exact do
          {1, state}
        else
          draw_length(0, @max_list_length, depth, state)
        end

      {keys, keys_state} = draw_many(key_gen, count, depth - 1, count_state)
      {values, values_state} = draw_many(value_gen, count, depth - 1, keys_state)

      new_map =
        keys
        |> Enum.zip(values)
        |> Enum.reject(fn {key, _value} -> is_map_key(map, key) end)
        |> Enum.reduce(map, &put_entry(&2, &1, kind, key_gen))

      {new_map, values_state}
    end)
  end

  defp draw({:fun, :any, result_gen}, depth, state) do
    {arity, arity_state} = draw_integer(0, MadeFun.max_arity(), state)
    draw({:fun, arity, result_gen}, depth, arity_state)
  end

  # Half the funs that may compare two args do it by a real order, so sorting runs with one too.
  defp draw({:fun, 2, @boolean_gen}, depth, state) do
    {roll, rolled_state} = uniform(2, state)

    if roll == 1,
      do: {MadeFun.build(2, {:ordered}), rolled_state},
      else: draw_fun(2, @boolean_gen, depth, rolled_state)
  end

  defp draw({:fun, arity, result_gen}, depth, state),
    do: draw_fun(arity, result_gen, depth, state)

  # The BEAM lists a map's atom keys in the order of its atom table, which the client can't see, so
  # two atom keys could come out in another order there. An optional atom key is left out when the
  # map already holds another one, unless the type names the key itself. The map is listed by :maps,
  # since one with a drawn __struct__ key isn't enumerable.
  defp put_entry(map, {key, value}, _kind, {:literal, _key}), do: Map.put(map, key, value)

  defp put_entry(map, {key, value}, :assoc, _key_gen) when is_atom(key) do
    held_keys = :maps.keys(map)

    if Enum.any?(held_keys, &(is_atom(&1) and &1 != key)),
      do: map,
      else: Map.put(map, key, value)
  end

  defp put_entry(map, {key, value}, _kind, _key_gen), do: Map.put(map, key, value)

  defp draw_fun(arity, result_gen, depth, state) do
    {outcomes, outcomes_state} =
      Enum.map_reduce(1..@fun_outcomes, state, fn _index, state ->
        draw_outcome(result_gen, depth, state)
      end)

    {MadeFun.build(arity, List.to_tuple(outcomes)), outcomes_state}
  end

  defp draw_outcome(result_gen, depth, state) do
    {roll, rolled_state} = uniform(12, state)

    cond do
      roll == 1 ->
        {class, class_state} = pick([:error, :throw, :exit], rolled_state)
        {{:raise, class}, class_state}

      # A list of the args fits term() only. It shows the order and content of the calls.
      result_gen == :term and roll <= 6 ->
        {:args, rolled_state}

      true ->
        {value, value_state} = draw(result_gen, max(depth - 1, 0), rolled_state)
        {{:value, value}, value_state}
    end
  end

  defp draw_many(gen, count, depth, state) do
    gen
    |> List.duplicate(count)
    |> Enum.map_reduce(state, &draw(&1, max(depth, 0), &2))
  end

  defp draw_length(min, _max, depth, state) when depth <= 0, do: {min, state}

  defp draw_length(min, max, _depth, state), do: draw_integer(min, max, state)

  defp draw_tail(nil, _length, _depth, state), do: {[], state}

  defp draw_tail(_tail, 0, _depth, state), do: {[], state}

  defp draw_tail({:always, gen}, _length, depth, state), do: draw(gen, max(depth - 1, 0), state)

  defp draw_tail({:improper, gen}, length, depth, state),
    do: draw_improper_tail(gen, length, depth, state, @max_tail_draws)

  # A list tail would add its elements to the list, which the element type may not admit, so the
  # list ends with [] instead, which a tail type holding lists admits.
  defp draw_tail({:maybe, gen}, length, depth, state) do
    {roll, state} = uniform(4, state)

    if roll == 1 do
      {tail, tail_state} = draw_tail({:always, gen}, length, depth, state)
      if is_list(tail), do: {[], tail_state}, else: {tail, tail_state}
    else
      {[], state}
    end
  end

  # A list tail would make the list proper, so the tail is drawn again, up to `draws` times. A tail
  # type holding only lists keeps the last draw. Any other tail type marks the state, so the call
  # gets dropped.
  defp draw_improper_tail(gen, length, depth, state, draws) do
    {tail, tail_state} = draw_tail({:always, gen}, length, depth, state)

    cond do
      not is_list(tail) -> {tail, tail_state}
      draws > 1 -> draw_improper_tail(gen, length, depth, tail_state, draws - 1)
      lists_only?(gen) -> {tail, tail_state}
      true -> {tail, Map.put(tail_state, :tail_exhausted?, true)}
    end
  end

  defp lists_only?({:list, _element_gen, _min, _tail}), do: true

  defp lists_only?(:iolist), do: true

  defp lists_only?({:literal, value}), do: is_list(value)

  defp lists_only?({:one_of, gens}), do: Enum.all?(gens, &lists_only?/1)

  defp lists_only?(_gen), do: false

  # Mostly -20..20, so values like list lengths and counts stay small, with an occasional draw from
  # the whole range, capped at about 2^64 past the bounds.
  defp draw_integer(low, high, state)
       when is_integer(low) and is_integer(high) and high - low < 256 do
    {offset, state} = uniform(high - low + 1, state)
    {low + offset - 1, state}
  end

  defp draw_integer(low, high, state) do
    small_low = if low == :neg_inf, do: -20, else: max(low, -20)
    small_high = if high == :pos_inf, do: 20, else: min(high, 20)
    {roll, state} = uniform(20, state)

    if roll > 1 and small_low <= small_high do
      draw_integer(small_low, small_high, state)
    else
      {big_low, big_high} = big_bounds(low, high)
      {offset, state} = uniform(big_high - big_low + 1, state)
      {big_low + offset - 1, state}
    end
  end

  defp big_bounds(:neg_inf, :pos_inf), do: {-@big_integer, @big_integer}

  defp big_bounds(:neg_inf, high), do: {min(high, 0) - @big_integer, high}

  defp big_bounds(low, :pos_inf), do: {low, max(low, 0) + @big_integer}

  defp big_bounds(low, high), do: {low, high}

  defp pick(list, state) do
    {index, state} = uniform(length(list), state)
    {Enum.at(list, index - 1), state}
  end

  defp uniform(n, state) do
    {value, rand} = :rand.uniform_s(n, state.rand)
    {value, %{state | rand: rand}}
  end
end
