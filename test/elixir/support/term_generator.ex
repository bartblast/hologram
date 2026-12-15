defmodule Hologram.Test.TermGenerator do
  @moduledoc false

  # Generates arguments for calls to an Erlang function from the function's spec, so a differential
  # run reaches the clauses the function really has. Generation is seeded and deterministic.

  @atoms [:a, :b, :c, :ok, :error, :undefined, true, false, nil]

  @big_integer Integer.pow(2, 64)

  @max_depth 3

  @max_list_length 5

  @max_tuple_size 4

  @max_bits 64

  # Maps stay out of term() draws until #1821 (comparing maps with other terms on the client) is
  # fixed on this branch.
  @term_maps? false

  @typep int_bound :: integer | :neg_inf | :pos_inf

  @typep tail :: nil | {:maybe, gen} | {:always, gen}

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

  @doc """
  Generates up to `count` distinct arg lists for the function `{name, arity}` of the module (a
  module atom or a BEAM binary with debug info), from the rand state seeded with `seed`.

  Each call picks one of the function's spec clauses and draws each arg from its type. With a 1/10
  chance one random arg is then replaced by a term() draw, to reach error paths, unless
  `wrong_args: false` is given. A function without a spec gets term() args. A type the generator
  can't build is unsupported: a union drops such alternatives, and a function whose every spec
  clause needs one returns `{:unsupported, form}`. Raises when the module has no debug info.
  """
  @spec generate_args(module | binary, {atom, arity}, non_neg_integer, integer, keyword) ::
          {:ok, [[term]]} | {:unsupported, atom}
  def generate_args(module_or_binary, {_name, arity} = function, count, seed, opts \\ []) do
    specs = fetch_specs!(module_or_binary)

    state = %{
      atoms: Enum.uniq(@atoms ++ literal_atoms(specs)),
      rand: :rand.seed_s(:exsss, {seed, :erlang.phash2(function), 0})
    }

    wrong_args? = Keyword.get(opts, :wrong_args, true)

    with {:ok, clauses} <- arg_gens(specs, function) do
      {calls, _state} =
        Enum.map_reduce(1..count//1, state, fn _index, state ->
          draw_call(clauses, arity, wrong_args?, state)
        end)

      {:ok, Enum.uniq(calls)}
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
        name = if is_atom(module_or_binary), do: inspect(module_or_binary), else: "the binary"
        raise ArgumentError, "can't read the specs of #{name}, it has no debug info"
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

  defp collect_atoms(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect_atoms/2)

  defp collect_atoms(tuple, acc) when is_tuple(tuple),
    do: collect_atoms(Tuple.to_list(tuple), acc)

  defp collect_atoms(_other, acc), do: acc

  defp arg_gens(specs, {_name, arity} = function) do
    case List.keyfind(specs, function, 0) do
      {^function, clauses} ->
        clauses
        |> Enum.map(&clause_gens/1)
        |> any_ok()

      nil ->
        {:ok, [List.duplicate(:term, arity)]}
    end
  end

  defp clause_gens({:type, _anno, :fun, [{:type, _product_anno, :product, args}, _result]}) do
    all_ok(Enum.map(args, &gen/1))
  end

  defp clause_gens({:type, _anno, form, _args}), do: {:unsupported, form}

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

  # Turns a type form from the abstract format into a generator, or {:unsupported, form}.
  @spec gen(tuple) :: {:ok, gen} | {:unsupported, atom}
  defp gen({:atom, _anno, atom}), do: {:ok, {:literal, atom}}

  defp gen({:var, _anno, _name}), do: {:ok, :term}

  defp gen({tag, _anno, _value} = expression) when tag in [:integer, :char],
    do: {:ok, {:literal, integer_value(expression)}}

  defp gen({:op, _anno, _operator, _operand} = expression),
    do: {:ok, {:literal, integer_value(expression)}}

  defp gen({:op, _anno, _operator, _left, _right} = expression),
    do: {:ok, {:literal, integer_value(expression)}}

  defp gen({:type, _anno, :union, alternatives}) do
    with {:ok, gens} <- any_ok(Enum.map(alternatives, &gen/1)) do
      {:ok, {:one_of, gens}}
    end
  end

  defp gen({:type, _anno, :range, [low, high]}),
    do: {:ok, {:integer, integer_value(low), integer_value(high)}}

  defp gen({:type, _anno, :binary, [unit_min, unit]}),
    do: {:ok, {:bits, integer_value(unit_min), integer_value(unit)}}

  defp gen({:type, _anno, :tuple, :any}), do: {:ok, {:tuple, :any}}

  defp gen({:type, _anno, :tuple, elements}) do
    with {:ok, gens} <- all_ok(Enum.map(elements, &gen/1)) do
      {:ok, {:tuple, gens}}
    end
  end

  defp gen({:type, _anno, :map, :any}), do: {:ok, {:map, :any}}

  defp gen({:type, _anno, :map, fields}) do
    with {:ok, field_gens} <- all_ok(Enum.map(fields, &map_field_gen/1)) do
      {:ok, {:map, field_gens}}
    end
  end

  defp gen({:type, _anno, name, [element]})
       when name in [:list, :nonempty_list] do
    with {:ok, element_gen} <- gen(element) do
      {:ok, {:list, element_gen, min_length(name), nil}}
    end
  end

  defp gen({:type, _anno, name, [element, tail]})
       when name in [
              :maybe_improper_list,
              :nonempty_maybe_improper_list,
              :nonempty_improper_list
            ] do
    with {:ok, [element_gen, tail_gen]} <- all_ok([gen(element), gen(tail)]) do
      tail_kind = if name == :nonempty_improper_list, do: :always, else: :maybe
      {:ok, {:list, element_gen, min_length(name), {tail_kind, tail_gen}}}
    end
  end

  defp gen({:type, _anno, name, []}), do: builtin_gen(name)

  defp gen({:type, _anno, name, _args}), do: {:unsupported, name}

  defp gen({tag, _anno, _name, _args}), do: {:unsupported, tag}

  defp gen({tag, _anno, _args}), do: {:unsupported, tag}

  defp map_field_gen({:type, _anno, kind, [key, value]})
       when kind in [:map_field_exact, :map_field_assoc] do
    with {:ok, [key_gen, value_gen]} <- all_ok([gen(key), gen(value)]) do
      {:ok, {if(kind == :map_field_exact, do: :exact, else: :assoc), key_gen, value_gen}}
    end
  end

  defp min_length(name) when name in [:list, :maybe_improper_list, :string], do: 0

  defp min_length(_name), do: 1

  defp builtin_gen(name) when name in [:any, :term], do: {:ok, :term}

  defp builtin_gen(name) when name in [:atom, :module, :node], do: {:ok, :atom}

  defp builtin_gen(:boolean), do: {:ok, {:one_of, [{:literal, true}, {:literal, false}]}}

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

  defp builtin_gen(name), do: {:unsupported, name}

  defp integer_value({tag, _anno, value}) when tag in [:integer, :char], do: value

  defp integer_value({:op, _anno, operator, operand}),
    do: apply(:erlang, operator, [integer_value(operand)])

  defp integer_value({:op, _anno, operator, left, right}),
    do: apply(:erlang, operator, [integer_value(left), integer_value(right)])

  defp draw_call(clauses, arity, wrong_args?, state) do
    {gens, picked_state} = pick(clauses, state)
    {args, args_state} = Enum.map_reduce(gens, picked_state, &draw(&1, @max_depth, &2))
    {roll, rolled_state} = uniform(10, args_state)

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
          {:tuple, :any}
        ] ++ if @term_maps?, do: [{:map, :any}], else: []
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
    # Optional fields first, so a mandatory field's value isn't overwritten.
    {exact, assoc} = Enum.split_with(fields, &match?({:exact, _key, _value}, &1))

    Enum.reduce(assoc ++ exact, {%{}, state}, fn {kind, key_gen, value_gen}, {map, state} ->
      {count, count_state} =
        if kind == :exact do
          {1, state}
        else
          draw_length(0, @max_list_length, depth, state)
        end

      {keys, keys_state} = draw_many(key_gen, count, depth - 1, count_state)
      {values, values_state} = draw_many(value_gen, count, depth - 1, keys_state)

      {Map.merge(map, Map.new(Enum.zip(keys, values))), values_state}
    end)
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

  defp draw_tail({:maybe, gen}, length, depth, state) do
    {roll, state} = uniform(4, state)
    if roll == 1, do: draw_tail({:always, gen}, length, depth, state), else: {[], state}
  end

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
