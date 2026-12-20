defmodule Hologram.Compiler.StringUnicode do
  @moduledoc false

  # The server's answers to the questions string functions ask about characters, read from the
  # lookup tables of its :unicode_util.

  alias Hologram.Compiler.Bytecode.UnicodeTables

  @max_code_point 0x10FFFF

  # The questions answered by a lookup of their own, whose values are plain words.
  @word_lookups [
    :is_control,
    :is_ext_pict,
    :is_extend,
    :is_indic_consonant,
    :is_spacing_mark,
    :is_wide_cp
  ]

  # The two-letter code of each category. OTP 29 spells a category as a tuple, OTP 28 as the
  # lowercase code.
  @categories [
                {{:letter, :lowercase}, "Ll"},
                {{:letter, :modifier}, "Lm"},
                {{:letter, :other}, "Lo"},
                {{:letter, :titlecase}, "Lt"},
                {{:letter, :uppercase}, "Lu"},
                {{:mark, :enclosing}, "Me"},
                {{:mark, :non_spacing}, "Mn"},
                {{:mark, :spacing_combining}, "Mc"},
                {{:number, :decimal}, "Nd"},
                {{:number, :letter}, "Nl"},
                {{:number, :other}, "No"},
                {{:other, :control}, "Cc"},
                {{:other, :format}, "Cf"},
                {{:other, :not_assigned}, "Cn"},
                {{:other, :private}, "Co"},
                {{:other, :surrogate}, "Cs"},
                {{:punctuation, :close}, "Pe"},
                {{:punctuation, :connector}, "Pc"},
                {{:punctuation, :dash}, "Pd"},
                {{:punctuation, :final}, "Pf"},
                {{:punctuation, :initial}, "Pi"},
                {{:punctuation, :open}, "Ps"},
                {{:punctuation, :other}, "Po"},
                {{:separator, :line}, "Zl"},
                {{:separator, :paragraph}, "Zp"},
                {{:separator, :space}, "Zs"},
                {{:symbol, :currency}, "Sc"},
                {{:symbol, :math}, "Sm"},
                {{:symbol, :modifier}, "Sk"},
                {{:symbol, :other}, "So"}
              ]
              |> Enum.flat_map(fn {tuple, code} ->
                atom =
                  code
                  |> String.downcase()
                  |> String.to_atom()

                [{tuple, code}, {atom, code}]
              end)
              |> Map.new()

  @typedoc """
  The answer for a character: a word, or a list of code points, each as its distance from the
  character.
  """
  @type answer :: String.t() | [integer]

  @typedoc """
  The term a server uses for each general category, by the category's two-letter code.
  """
  @type categories :: %{String.t() => atom | {atom, atom}}

  @typedoc """
  The pairs of code points that compose, as `{first, second, composed}`, and whether each group of
  Hangul pairs (L+V, LV+T) composes by formula. No other pair composes.
  """
  @type compose :: %{
          pairs: [{non_neg_integer, non_neg_integer, non_neg_integer}],
          hangul: %{lv: boolean, lvt: boolean}
        }

  @typedoc """
  The first and the last code point of a run, and the answer for its characters.
  """
  @type run :: {non_neg_integer, non_neg_integer, answer}

  @doc """
  Returns the server's answers for every character, by question (see `answers/1`).
  """
  @spec answers() :: %{atom => [run] | compose}
  def answers, do: answers(UnicodeTables.tables())

  @doc """
  Returns the answers the given tables of `:unicode_util` hold, by question. The runs of a question
  are sorted and cover every code point. A question whose lookup isn't among the tables is left
  out.

  `canonical` and `compat` are the full decompositions, empty for a character without one, and
  `compat_tag` is empty for a character without a compatibility decomposition. They don't hold the
  combining classes of the decomposed characters, so it raises if one differs from the `ccc`
  answer for that character.
  """
  @spec answers(UnicodeTables.tables()) :: %{atom => [run] | compose}
  def answers(tables) do
    @word_lookups
    |> Enum.filter(&Map.has_key?(tables, {&1, 1}))
    |> Map.new(&{&1, table_runs(tables, &1, fn value -> Atom.to_string(value) end)})
    |> Map.merge(case_answers(tables))
    |> Map.merge(category_answers(tables))
    |> Map.merge(character_answers(tables))
    |> Map.merge(compose_answers(tables))
  end

  @doc """
  Returns the terms this server uses for the general categories (see `categories/1`).
  """
  @spec categories() :: categories
  def categories, do: categories(UnicodeTables.tables())

  @doc """
  Returns the terms the given tables of `:unicode_util` use for the general categories, by the
  two-letter code. It raises if a category has two terms, since the client knows one for each.
  """
  @spec categories(UnicodeTables.tables()) :: categories
  def categories(tables) do
    unicode_terms =
      for {_first, {_ccc, _canonical, _compat, term}} <- table_templates(tables, :unicode_table),
          term != :lookup_category,
          do: term

    lookup_terms = for {_first, term} <- table_templates(tables, :lookup_category), do: term

    (unicode_terms ++ lookup_terms)
    |> Enum.uniq()
    |> Enum.reduce(%{}, fn term, categories ->
      code = category_code!(term)

      case categories do
        %{^code => other_term} ->
          raise ArgumentError,
                "the category #{code} has two terms: #{inspect(other_term)} and #{inspect(term)}"

        _categories ->
          Map.put(categories, code, term)
      end
    end)
  end

  defp case_answers(%{{:case_table, 1} => _table} = tables) do
    # {Upper, Lower} stands for the same title as upper and the same fold as lower.
    Map.new([uppercase: 0, lowercase: 1, titlecase: 2, casefold: 3], fn {question, index} ->
      runs =
        table_runs(tables, :case_table, fn
          {upper, lower} -> offsets(elem({upper, lower, upper, lower}, index))
          mappings -> offsets(elem(mappings, index))
        end)

      {question, runs}
    end)
  end

  defp case_answers(_tables), do: %{}

  defp category_answers(
         %{{:unicode_table, 1} => _table, {:lookup_category, 1} => _lookup_table} = tables
       ) do
    %{category: category_runs(tables)}
  end

  defp category_answers(_tables), do: %{}

  # The categories that unicode_table/1 leaves to lookup_category/1 are taken from its runs.
  defp category_runs(tables) do
    lookup_runs = table_runs(tables, :lookup_category, &category_code!/1)

    tables
    |> table_runs(:unicode_table, fn
      {_ccc, _canonical, _compat, :lookup_category} -> :lookup_category
      {_ccc, _canonical, _compat, category} -> category_code!(category)
    end)
    |> fill_runs(lookup_runs)
    |> merge_runs()
  end

  defp category_code!(category) do
    case @categories do
      %{^category => code} -> code
      _categories -> raise ArgumentError, "unknown character category: #{inspect(category)}"
    end
  end

  defp character_answers(%{{:unicode_table, 1} => _table} = tables) do
    validate_decomposition_classes!(tables)

    %{
      canonical:
        table_runs(tables, :unicode_table, fn {_ccc, canonical, _compat, _category} ->
          decomposition_offsets(canonical)
        end),
      ccc:
        table_runs(tables, :unicode_table, fn {ccc, _canonical, _compat, _category} ->
          Integer.to_string(ccc)
        end),
      compat:
        table_runs(tables, :unicode_table, fn {_ccc, _canonical, compat, _category} ->
          compat
          |> compat_decomposition()
          |> decomposition_offsets()
        end),
      compat_tag:
        table_runs(tables, :unicode_table, fn
          {_ccc, _canonical, [], _category} -> ""
          {_ccc, _canonical, {tag, _decomposition}, _category} -> Atom.to_string(tag)
        end)
    }
  end

  defp character_answers(_tables), do: %{}

  defp compat_decomposition([]), do: []

  defp compat_decomposition({_tag, decomposition}), do: decomposition

  defp compose_answers(%{{:compose_pair, 2} => table}) do
    %{compose: Map.take(table, [:hangul, :pairs])}
  end

  defp compose_answers(_tables), do: %{}

  defp decomposition_offsets(decomposition) do
    Enum.map(decomposition, fn {_ccc, {:relative, offset}} -> offset end)
  end

  # Replaces each :lookup_category run with the part of the lookup's runs it covers. Both lists are
  # sorted and cover every code point.
  defp fill_runs([], _lookup_runs), do: []

  defp fill_runs([{first, _last, _answer} | _rest] = runs, [{_first, lookup_last, _code} | rest])
       when lookup_last < first do
    fill_runs(runs, rest)
  end

  defp fill_runs([{first, last, :lookup_category} | rest], [lookup_run | _rest] = lookup_runs) do
    {_first, lookup_last, code} = lookup_run

    if lookup_last < last do
      remaining_run = {lookup_last + 1, last, :lookup_category}
      [{first, lookup_last, code} | fill_runs([remaining_run | rest], lookup_runs)]
    else
      [{first, last, code} | fill_runs(rest, lookup_runs)]
    end
  end

  defp fill_runs([run | rest], lookup_runs), do: [run | fill_runs(rest, lookup_runs)]

  defp merge_runs(runs) do
    runs
    |> Enum.chunk_by(fn {_first, _last, answer} -> answer end)
    |> Enum.map(fn [{first, _last, answer} | _rest] = chunk ->
      {_first, last, _answer} = List.last(chunk)
      {first, last, answer}
    end)
  end

  defp offsets({:relative, offset}), do: [offset]

  defp offsets(templates), do: Enum.map(templates, fn {:relative, offset} -> offset end)

  # The table's runs with their last code points, and the answer taken from each run's value.
  defp table_runs(tables, name, fun) do
    tables[{name, 1}].runs
    |> Enum.chunk_every(2, 1, [{@max_code_point + 1, nil}])
    |> Enum.map(fn [{first, template}, {next_first, _next_template}] ->
      {first, next_first - 1, fun.(template)}
    end)
    |> merge_runs()
  end

  defp table_templates(tables, name) do
    case tables do
      %{{^name, 1} => %{runs: runs}} -> runs
      _tables -> []
    end
  end

  defp validate_decomposition_classes!(tables) do
    runs = table_runs(tables, :unicode_table, & &1)

    classes =
      for {first, last, {ccc, _canonical, _compat, _category}} <- runs,
          ccc != 0,
          code_point <- first..last,
          into: %{},
          do: {code_point, ccc}

    for {first, last, {_ccc, canonical, compat, _category}} <- runs,
        {ccc, {:relative, offset}} <- canonical ++ compat_decomposition(compat),
        code_point <- first..last,
        own_ccc = Map.get(classes, code_point + offset, 0),
        own_ccc != ccc do
      raise ArgumentError,
            "the decomposition of #{code_point} gives #{code_point + offset} the combining " <>
              "class #{ccc}, but its own is #{own_ccc}"
    end

    :ok
  end
end
