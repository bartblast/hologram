defmodule Hologram.Compiler.Bytecode.UnicodeTables do
  @moduledoc false

  # The table lookups of :unicode_util are big functions that map a code point to a value through
  # thousands of clauses. The client searches compact tables instead, built here from the server's
  # own unicode_util, so the client gives the server's answers on any OTP version.
  #
  # The lookups are local functions, so a copy of the module with every function exported is
  # loaded under another name, called on every code point and unloaded again.

  import Bitwise

  alias Hologram.Commons.TaskUtils
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.CompiledErlang

  @max_code_point 0x10FFFF

  # As long as unicode_util, so the atom's length in the atom chunk stays the same.
  @copy_module :holo_uu_tabs

  # The copy is loaded on this node only, so the lock is taken on it only.
  @lock_id {__MODULE__, :build}

  # What each lookup returns, which says how its values are stored (see value_template/4).
  # subcat_letter/1 isn't a table: it's only called by lookup_category/1, whose table holds the
  # final values, and it compiles from its bytecode.
  @shapes %{
    {:case_table, 1} => :case,
    {:compose_pair, 2} => :compose,
    {:is_control, 1} => :boolean,
    {:is_ext_pict, 1} => :boolean,
    {:is_extend, 1} => :extend,
    {:is_indic_consonant, 1} => :boolean,
    {:is_spacing_mark, 1} => :boolean,
    {:is_wide_cp, 1} => :boolean,
    {:lookup_category, 1} => :category,
    {:unicode_table, 1} => :unicode_table
  }

  # Hangul composition is algorithmic, in two clause groups of compose_pair/2 (OTP 29+).
  @hangul_l_first 0x1100
  @hangul_l_last 0x1112
  @hangul_v_first 0x1161
  @hangul_v_last 0x1175
  @hangul_t_first 0x11A8
  @hangul_t_last 0x11C2
  @hangul_s_first 0xAC00
  @hangul_s_last 0xD7A3

  @typedoc """
  A value with each integer that is relative to the code point stored as `{:relative, offset}`,
  so the value at a code point is the template with the code point added to each offset.
  """
  @type template :: term

  @typedoc """
  A unary lookup: runs of code points sorted by start, each with the value template of every code
  point from its start up to the next run's start, the last one up to 0x10FFFF. `out_of_range` is
  the template of the value for an integer outside 0..0x10FFFF, which no caller passes.
  """
  @type runs_table :: %{runs: [{non_neg_integer, template}], out_of_range: template}

  @typedoc """
  `compose_pair/2`: the pairs that compose to a code point outside the Hangul clause groups, as
  `{a, b, composed}` sorted by `{a, b}`, and whether each Hangul clause group (L+V, LV+T) composes
  algorithmically. Every other pair gives `false`.
  """
  @type compose_table :: %{
          pairs: [{non_neg_integer, non_neg_integer, non_neg_integer}],
          hangul: %{lv: boolean, lvt: boolean},
          out_of_range: false
        }

  @typedoc """
  The table of each table lookup, by function.
  """
  @type tables :: %{{atom, arity} => runs_table | compose_table}

  @doc """
  Returns the tables of the table lookups defined in the given BEAM binary of `:unicode_util`,
  by function. Lookups the module doesn't define are left out.

  The copy of the module is loaded only while the tables are built, one build at a time.
  """
  @spec build(binary) :: tables
  def build(beam_binary) do
    :global.trans({@lock_id, self()}, fn -> build_unlocked(beam_binary) end, [node()])
  end

  @doc """
  Returns the given BEAM binary of `:unicode_util` renamed to the given module name, which must
  be as long as `unicode_util`, with every function exported.
  """
  @spec exported_copy(binary, module) :: binary
  # The export table is built from the code chunk rather than from the local function table, which
  # a stripped BEAM file doesn't have.
  def exported_copy(beam_binary, copy_module) do
    {:ok, :unicode_util, chunks} = :beam_lib.all_chunks(beam_binary)
    {:ok, {:unicode_util, [atoms: atoms]}} = :beam_lib.chunks(beam_binary, [:atoms])
    atom_indexes = Map.new(atoms, fn {index, atom} -> {atom, index} end)
    functions = BeamFile.read(beam_binary).functions

    entries =
      for %{name: name, arity: arity, entry: entry} <- functions,
          into: <<>>,
          do: <<Map.fetch!(atom_indexes, name)::32, arity::32, entry::32>>

    {:ok, copy_binary} =
      chunks
      |> List.keyreplace(~c"AtU8", 0, {~c"AtU8", rename_module(chunks, copy_module)})
      |> List.keyreplace(~c"ExpT", 0, {~c"ExpT", <<length(functions)::32, entries::binary>>})
      |> List.keyreplace(~c"LocT", 0, {~c"LocT", <<0::32>>})
      |> :beam_lib.build_module()

    copy_binary
  end

  @doc """
  Returns the JS of a table lookup compiled as a table search: the declaration of the variable that
  holds the decoded table, which goes next to the function in the module's IIFE, and the body of
  the function, which decodes the given literal on its first call. The variable is named after the
  function's JS name.
  """
  @spec function_js({atom, arity}, String.t(), String.t()) :: {String.t(), String.t()}
  def function_js({_name, arity} = function, literal, js_name) do
    unless Map.has_key?(@shapes, function) do
      raise ArgumentError, "#{inspect(function)} isn't a table lookup of :unicode_util"
    end

    table_name = "#{js_name}Table"
    table_js = "#{table_name} ??= ERTS.unicodeTables.decode(#{literal})"

    body_js =
      case arity do
        1 -> "return ERTS.unicodeTables.lookup(#{table_js}, x0);\n"
        2 -> "return ERTS.unicodeTables.compose(#{table_js}, x0, x1);\n"
      end

    {"let #{table_name};\n", body_js}
  end

  @doc """
  Returns the JS literal of the given table, in the format the module comment of
  `assets/js/erts/unicode_tables.mjs` specifies.
  """
  @spec literal(runs_table | compose_table) :: String.t()
  # The pairs are sorted, so the first code points' differences are never negative.
  def literal(%{pairs: pairs, hangul: %{lv: lv, lvt: lvt}}) do
    {pair_numbers, _last_first} =
      Enum.flat_map_reduce(pairs, 0, fn {first, second, composed}, previous_first ->
        {[first - previous_first, second, composed], first}
      end)

    "{p:#{numbers_js(pair_numbers)},h:[#{lv},#{lvt}]}"
  end

  # Skeletons are numbered in the order they first appear, the out-of-range one after the runs'.
  def literal(%{runs: runs, out_of_range: out_of_range}) do
    run_skeletons = Enum.map(runs, fn {_start, template} -> skeleton(template) end)
    {out_of_range_text, out_of_range_offsets} = skeleton(out_of_range)

    texts =
      run_skeletons
      |> Enum.map(fn {text, _offsets} -> text end)
      |> Enum.concat([out_of_range_text])
      |> Enum.uniq()

    indexes =
      texts
      |> Enum.with_index()
      |> Map.new()

    {starts, _last_start} =
      Enum.map_reduce(runs, 0, fn {start, _template}, previous -> {start - previous, start} end)

    values =
      Enum.flat_map(run_skeletons, fn {text, offsets} -> [indexes[text] | offsets] end)

    out_of_range_value = [indexes[out_of_range_text] | out_of_range_offsets]

    "{k:#{Jason.encode!(texts)},s:#{numbers_js(starts)},v:#{numbers_js(values)}," <>
      "o:#{numbers_js(out_of_range_value)}}"
  end

  @doc """
  Returns the JS literal of each table (see `tables/0` and `literal/1`), by function, or an empty
  map when the given module isn't `:unicode_util`, defines none of the table lookups, or isn't the
  BEAM file the tables are built from. The functions of such a module then compile from their
  bytecode.

  The literals are cached like the tables, since a function can be compiled more than once.
  """
  @spec literals(BeamFile.t()) :: %{{atom, arity} => String.t()}
  def literals(%BeamFile{module: :unicode_util, md5: md5, functions: functions})
      when is_binary(md5) do
    if Enum.any?(functions, &Map.has_key?(@shapes, {&1.name, &1.arity})) do
      cached_literals(md5)
    else
      %{}
    end
  end

  def literals(%BeamFile{}), do: %{}

  @doc """
  Returns the tables of the `:unicode_util` the bytecode compiler compiles, the one whose BEAM file
  `Hologram.Compiler.CompiledErlang.beam_path/1` finds (see `build/1`).

  The tables are cached by the BEAM file's content and this module's code, so they are built once
  per file.
  """
  @spec tables() :: tables
  def tables do
    {binary, md5} = read_beam!()
    cached_tables(binary, md5)
  end

  # Loading fails while an old version of the copy exists, which a build killed before unloading
  # the copy can leave behind, so it's purged first.
  defp build_unlocked(beam_binary) do
    copy_binary = exported_copy(beam_binary, @copy_module)
    :code.purge(@copy_module)
    {:module, @copy_module} = :code.load_binary(@copy_module, ~c"#{@copy_module}", copy_binary)

    try do
      module_info = copy_function(:module_info, 1)

      exports =
        :exports
        |> module_info.()
        |> MapSet.new()

      unary =
        @shapes
        |> Enum.filter(fn {{_name, arity} = function, _shape} ->
          arity == 1 and MapSet.member?(exports, function)
        end)
        |> TaskUtils.map_concurrently(fn {{name, 1} = function, shape} ->
          {function, build_runs_table(name, shape)}
        end)
        |> Map.new()

      if MapSet.member?(exports, {:compose_pair, 2}) do
        Map.put(unary, {:compose_pair, 2}, build_compose_table(unary[{:unicode_table, 1}]))
      else
        unary
      end
    after
      :code.delete(@copy_module)
      :code.purge(@copy_module)
    end
  end

  defp build_compose_table(unicode_table) do
    compose = copy_function(:compose_pair, 2)
    {firsts, seconds} = composition_candidates(unicode_table.runs)

    pairs =
      for a <- firsts,
          b <- seconds,
          not hangul_pair?(a, b),
          composed <- [compose.(a, b)],
          composed != false do
        unless is_integer(composed) and composed in 0..@max_code_point do
          raise ArgumentError,
                "compose_pair/2 gives #{inspect(composed)} for #{a} and #{b}, " <>
                  "which isn't a code point"
        end

        {a, b, composed}
      end

    lv_pairs =
      for l <- @hangul_l_first..@hangul_l_last, v <- @hangul_v_first..@hangul_v_last, do: {l, v}

    lvt_pairs =
      for lv <- @hangul_s_first..@hangul_s_last//28,
          t <- @hangul_t_first..@hangul_t_last,
          do: {lv, t}

    %{
      pairs: pairs,
      hangul: %{
        lv: hangul_flag(compose, :lv, lv_pairs, &hangul_lv/2),
        lvt: hangul_flag(compose, :lvt, lvt_pairs, fn lv, t -> lv + t - (@hangul_t_first - 1) end)
      },
      out_of_range: false
    }
  end

  defp build_runs_table(name, shape) do
    fun = copy_function(name, 1)
    first = value_template(shape, name, fun.(0), 0)
    runs = scan(fun, name, shape, 1, fun.(0), 0, first, [])

    %{runs: runs, out_of_range: out_of_range(shape, fun)}
  end

  # The MD5 only tells BEAM files apart, as a cache key, and guards nothing.
  # sobelow_skip ["Crypto.WeakHash"]
  defp cached_literals(beam_md5) do
    case CompiledErlang.beam_path(:unicode_util) do
      nil ->
        %{}

      path ->
        binary = File.read!(path)
        md5 = :erlang.md5(binary)

        if md5 == beam_md5, do: cached_literals(binary, md5), else: %{}
    end
  end

  defp cached_literals(binary, md5) do
    key = {__MODULE__, :literals, md5, __MODULE__.module_info(:md5)}

    case :persistent_term.get(key, nil) do
      nil ->
        literals =
          binary
          |> cached_tables(md5)
          |> Map.new(fn {function, table} -> {function, literal(table)} end)

        :persistent_term.put(key, literals)
        literals

      literals ->
        literals
    end
  end

  # Rechecked under the lock, since another process may have built the tables while this one waited.
  defp cached_or_build(key, binary) do
    case :persistent_term.get(key, nil) do
      nil ->
        tables = build_unlocked(binary)
        :persistent_term.put(key, tables)
        tables

      tables ->
        tables
    end
  end

  defp cached_tables(binary, md5) do
    key = {__MODULE__, :tables, md5, __MODULE__.module_info(:md5)}

    case :persistent_term.get(key, nil) do
      nil -> :global.trans({@lock_id, self()}, fn -> cached_or_build(key, binary) end, [node()])
      tables -> tables
    end
  end

  # A variable name keeps the compiler from looking for the copy, which only exists while it is
  # loaded.
  defp copy_function(name, arity), do: Function.capture(@copy_module, name, arity)

  # The first code points of composing pairs are the code points with a canonical decomposition and
  # the ones in such a decomposition, the second ones those after the first in a decomposition.
  defp composition_candidates(unicode_table_runs) do
    run_pairs = Enum.chunk_every(unicode_table_runs, 2, 1, [{@max_code_point + 1, nil}])

    decompositions =
      for [{start, {_ccc, [_first | _rest] = decomposition, _compat, _category}}, {next, _value}] <-
            run_pairs,
          cp <- start..(next - 1)//1,
          do: {cp, Enum.map(decomposition, fn {_ccc, part} -> resolve(part, cp) end)}

    firsts = Enum.flat_map(decompositions, fn {cp, [first | _rest]} -> [cp, first] end)
    seconds = Enum.flat_map(decompositions, fn {_cp, [_first | rest]} -> rest end)

    {sorted_uniq(firsts), sorted_uniq(seconds)}
  end

  defp hangul_flag(compose, group, pairs, formula) do
    results = Enum.map(pairs, fn {a, b} -> {compose.(a, b), formula.(a, b)} end)

    cond do
      Enum.all?(results, fn {result, expected} -> result == expected end) ->
        true

      Enum.all?(results, fn {result, _expected} -> result == false end) ->
        false

      true ->
        raise ArgumentError,
              "compose_pair/2 neither composes the Hangul #{group} group nor gives false for it"
    end
  end

  defp hangul_lv(l, v) do
    @hangul_s_first + (l - @hangul_l_first) * 588 + (v - @hangul_v_first) * 28
  end

  defp hangul_pair?(a, b) do
    (a in @hangul_l_first..@hangul_l_last and b in @hangul_v_first..@hangul_v_last) or
      (a in @hangul_s_first..@hangul_s_last and rem(a - @hangul_s_first, 28) == 0 and
         b in @hangul_t_first..@hangul_t_last)
  end

  defp numbers_js(numbers), do: "[#{Enum.join(numbers, ",")}]"

  defp out_of_range(:boolean, _fun), do: false

  defp out_of_range(:case, _fun), do: {{:relative, 0}, {:relative, 0}}

  # The catch-all clause, which 0x10FFFF reaches: {other, not_assigned} on OTP 29, cn on OTP 28.
  defp out_of_range(:category, fun) do
    case fun.(@max_code_point) do
      value when value in [{:other, :not_assigned}, :cn] ->
        value

      value ->
        raise ArgumentError,
              "lookup_category/1 gives #{inspect(value)} for #{@max_code_point}, " <>
                "which isn't a not-assigned category"
    end
  end

  defp out_of_range(:extend, _fun), do: false

  defp out_of_range(:unicode_table, _fun), do: {0, [], [], :lookup_category}

  # The MD5 only tells BEAM files apart, as a cache key, and guards nothing.
  # sobelow_skip ["Crypto.WeakHash"]
  defp read_beam! do
    path = CompiledErlang.beam_path(:unicode_util) || raise "no BEAM file for :unicode_util"
    binary = File.read!(path)
    {binary, :erlang.md5(binary)}
  end

  # The atom chunk starts with the atom count, then each atom's length and name, the module name
  # first. A negative count means the lengths are compact-encoded (OTP 28+ compilers), otherwise
  # each is one byte.
  defp rename_module(chunks, copy_module) do
    {_id, atoms} = List.keyfind(chunks, ~c"AtU8", 0)
    name = Atom.to_string(copy_module)
    size = byte_size("unicode_util")

    if byte_size(name) != size do
      raise ArgumentError, "the copy's name must have #{size} bytes, got: #{inspect(copy_module)}"
    end

    case atoms do
      <<count::signed-32, length, "unicode_util", rest::binary>>
      when count < 0 and length == size <<< 4 ->
        <<count::signed-32, length, name::binary, rest::binary>>

      <<count::signed-32, ^size, "unicode_util", rest::binary>> when count > 0 ->
        <<count::signed-32, size, name::binary, rest::binary>>

      _atoms ->
        raise ArgumentError, "the atom chunk doesn't start with the unicode_util module name"
    end
  end

  defp resolve({:relative, offset}, cp), do: cp + offset

  # The raw value is compared first, so a code point whose value is the previous one's needs no
  # template, which is most of them for the shapes with no relative integers.
  defp scan(_fun, _name, _shape, cp, _value, start, template, runs) when cp > @max_code_point do
    Enum.reverse([{start, template} | runs])
  end

  defp scan(fun, name, shape, cp, value, start, template, runs) do
    case fun.(cp) do
      ^value when shape in [:boolean, :category, :extend] ->
        scan(fun, name, shape, cp + 1, value, start, template, runs)

      new_value ->
        case value_template(shape, name, new_value, cp) do
          ^template ->
            scan(fun, name, shape, cp + 1, new_value, start, template, runs)

          new_template ->
            scan(fun, name, shape, cp + 1, new_value, cp, new_template, [
              {start, template} | runs
            ])
        end
    end
  end

  # The text of a value template with "@" for each relative integer, and the holes' offsets in
  # the order they appear.
  defp skeleton({:relative, offset}), do: {"@", [offset]}

  defp skeleton(integer) when is_integer(integer), do: {Integer.to_string(integer), []}

  defp skeleton(atom) when is_atom(atom) do
    text = Atom.to_string(atom)

    if text =~ ~r/\A[a-z][A-Za-z0-9_@]*\z/ do
      {text, []}
    else
      {"'" <> String.replace(text, ["\\", "'"], &("\\" <> &1)) <> "'", []}
    end
  end

  defp skeleton(tuple) when is_tuple(tuple), do: items_skeleton(Tuple.to_list(tuple), "{", "}")

  defp skeleton(list) when is_list(list), do: items_skeleton(list, "[", "]")

  defp items_skeleton(items, opening, closing) do
    {texts, offsets} =
      items
      |> Enum.map(&skeleton/1)
      |> Enum.unzip()

    {opening <> Enum.join(texts, ",") <> closing, Enum.concat(offsets)}
  end

  defp sorted_uniq(list) do
    list
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp value_template(shape, name, value, cp) do
    case template(shape, value, cp) do
      {:ok, template} ->
        template

      :error ->
        raise ArgumentError,
              "#{name}/1 gives #{inspect(value)} for #{cp}, which doesn't fit its #{shape} shape"
    end
  end

  defp template(:boolean, value, _cp) when is_boolean(value), do: {:ok, value}

  # {Upper, Lower} or {Upper, Lower, Title, Fold}, each a code point or a list of code points.
  defp template(:case, value, cp) when tuple_size(value) in [2, 4] do
    value
    |> Tuple.to_list()
    |> map_ok(&case_mapping_template(&1, cp))
    |> wrap_ok(&List.to_tuple/1)
  end

  # An atom on OTP 28, {Category, Subcategory} on OTP 29.
  defp template(:category, value, _cp) when is_atom(value), do: {:ok, value}

  defp template(:category, {category, subcategory} = value, _cp)
       when is_atom(category) and is_atom(subcategory),
       do: {:ok, value}

  defp template(:extend, value, _cp) when value in [true, false, :zwj], do: {:ok, value}

  # {CombiningClass, CanonicalDecomposition, CompatibilityDecomposition, Category}: the
  # decompositions are lists of {CombiningClass, CodePoint}, the compatibility one tagged as
  # {Tag, List} or [] for none. Only the decomposed code points are relative.
  defp template(:unicode_table, {ccc, canonical, compat, category}, cp) when is_integer(ccc) do
    with {:ok, canonical} <- decomposition_template(canonical, cp),
         {:ok, compat} <- compat_template(compat, cp),
         {:ok, category} <- template(:category, category, cp) do
      {:ok, {ccc, canonical, compat, category}}
    end
  end

  defp template(_shape, _value, _cp), do: :error

  defp case_mapping_template(mapped, cp) when is_integer(mapped),
    do: {:ok, {:relative, mapped - cp}}

  defp case_mapping_template(mapped, cp) when is_list(mapped) do
    map_ok(mapped, fn
      part when is_integer(part) -> {:ok, {:relative, part - cp}}
      _part -> :error
    end)
  end

  defp case_mapping_template(_mapped, _cp), do: :error

  defp compat_template([], _cp), do: {:ok, []}

  defp compat_template({tag, decomposition}, cp) when is_atom(tag) do
    decomposition
    |> decomposition_template(cp)
    |> wrap_ok(&{tag, &1})
  end

  defp compat_template(_compat, _cp), do: :error

  defp decomposition_template(decomposition, cp) when is_list(decomposition) do
    map_ok(decomposition, fn
      {ccc, part} when is_integer(ccc) and is_integer(part) ->
        {:ok, {ccc, {:relative, part - cp}}}

      _entry ->
        :error
    end)
  end

  defp decomposition_template(_decomposition, _cp), do: :error

  defp map_ok(list, fun) do
    result =
      Enum.reduce_while(list, {:ok, []}, fn elem, {:ok, acc} ->
        case fun.(elem) do
          {:ok, result} -> {:cont, {:ok, [result | acc]}}
          :error -> {:halt, :error}
        end
      end)

    wrap_ok(result, &Enum.reverse/1)
  end

  defp wrap_ok({:ok, value}, fun), do: {:ok, fun.(value)}
  defp wrap_ok(:error, _fun), do: :error
end
