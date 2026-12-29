defmodule Hologram.Compiler.UnicodeDifferences do
  @moduledoc false

  # The client answers questions about characters from the browser's own Unicode data. The literals
  # built here hold what it needs on top to answer like this server: which characters are
  # unassigned, and the server's answers for the characters some supported browser gets wrong.
  #
  # unicode_differences.txt lists those characters, without the answers, which come from the running
  # OTP and Elixir. scripts/unicode_differences/update_list.exs writes it.

  alias Hologram.Compiler.IdentifierUnicode
  alias Hologram.Compiler.RegexUnicode
  alias Hologram.Compiler.StringUnicode
  alias Hologram.Compiler.UnicodeRuns

  @list_path Path.join(__DIR__, "unicode_differences.txt")

  @external_resource @list_path

  @list_text File.read!(@list_path)

  @max_code_point 0x10FFFF

  # The last code point of plane 3. The planes after it are nearly all unassigned or private use, and
  # a server whose Unicode is newer has some new characters before them.
  @plane_3_last 0x3FFFF

  # The questions answered from the browser, which need entries for the listed characters only.
  @browser_questions [
    :canonical,
    :casefold,
    :category,
    :compat,
    :lowercase,
    :titlecase,
    :uppercase
  ]

  # The questions whose tables are in the literal whole, each with the answers that are left
  # out. No browser can answer them, except is_control and is_spacing_mark, whose whole tables take
  # fewer bytes than the listed characters with the unassigned ones. A compat_tag without an entry is
  # "compat" when the character has a compatibility decomposition, and there's none otherwise.
  @whole_questions %{
    ccc: ["0"],
    compat_tag: ["", "compat"],
    is_control: ["false"],
    is_ext_pict: ["false"],
    is_extend: ["false"],
    is_indic_consonant: ["false"],
    is_spacing_mark: ["false"],
    is_wide_cp: ["false"]
  }

  # The regex properties no supported browser has, whose sets are in the literal whole. Another one
  # would work without being here, with all its characters in the list.
  @whole_properties ~w(
    Gr_Link ID_Compat_Math_Continue ID_Compat_Math_Start IDSU InCB MCM PCM
  )

  @typedoc """
  The highest Unicode version of `:unicode_util` and the highest one of Elixir's `String` among the
  servers the browsers were compared with. They're apart because either can get ahead of the other.
  """
  @type list_versions :: %{
          otp: {non_neg_integer, non_neg_integer},
          elixir: {non_neg_integer, non_neg_integer}
        }

  @typedoc """
  Sorted ranges of characters that don't overlap, each with its first and last code point.
  """
  @type ranges :: [{non_neg_integer, non_neg_integer}]

  @typedoc """
  What tells the Unicode version of each source of a server's answers:

  - `otp` - the version of `:unicode_util`
  - `elixir` - the version of Elixir's `String`
  - `regex_newer?` - whether the PCRE2 of `:re`, which doesn't tell its version, has a character that
    is unassigned in the list
  """
  @type server_versions :: %{
          otp: {non_neg_integer, non_neg_integer},
          elixir: {non_neg_integer, non_neg_integer, non_neg_integer},
          regex_newer?: boolean
        }

  @typedoc """
  The characters to answer from the server, by string question, and the pairs under `compose`.
  """
  @type strings :: %{atom => ranges | [{non_neg_integer, non_neg_integer}]}

  @typedoc """
  - `unicode_versions` - the Unicode versions of the servers the browsers were compared with
  - `unassigned` - the characters unassigned on all of those servers
  - `strings` - the characters some browser answers differently than one of those servers
  - `regex` - the characters that have some regex property in a browser but not on one of those
    servers, or the other way round, and the unassigned characters with other properties than most
    unassigned ones have
  - `identifiers` - the characters whose scripts some browser answers differently than one of those
    servers
  """
  @type t :: %{
          unicode_versions: list_versions,
          unassigned: ranges,
          strings: strings,
          regex: ranges,
          identifiers: ranges
        }

  @doc """
  Returns the JS literal with the server's answers to questions about the characters of an
  identifier, which the module comment of assets/js/erts/unicode/identifier_unicode.mjs describes.
  """
  @spec identifiers_literal() :: String.t()
  def identifiers_literal do
    identifiers_literal(IdentifierUnicode.answers(), list().identifiers)
  end

  @doc """
  Builds the literal of `identifiers_literal/0` from the given answers of
  `Hologram.Compiler.IdentifierUnicode.answers/1` and the listed characters.
  """
  @spec identifiers_literal(IdentifierUnicode.answers(), ranges) :: String.t()
  def identifiers_literal(answers, listed) do
    classes =
      answers.runs
      |> Enum.map(fn {first, last, class, _scripts} -> {first, last, Atom.to_string(class)} end)
      |> UnicodeRuns.literal()

    name_indexes =
      answers.names
      |> Enum.with_index()
      |> Map.new()

    scripts =
      answers.runs
      |> Enum.map(fn {first, last, _class, scripts} ->
        indexes = Enum.map(scripts || [], &Map.fetch!(name_indexes, &1))
        {first, last, UnicodeRuns.numbers(indexes)}
      end)
      |> clip(listed)
      |> UnicodeRuns.literal()

    normalizations =
      Enum.map_join(answers.normalizations, ",", fn {from, to} -> "[#{from},#{to}]" end)

    fields = [
      "classes:#{classes}",
      ~s'names:"#{Enum.join(answers.names, ",")}"',
      "normalizations:[#{normalizations}]",
      "scripts:#{scripts}"
    ]

    "{#{Enum.join(fields, ",")}}"
  end

  @doc """
  Returns the checked-in list.
  """
  @spec list() :: t
  def list, do: parse(@list_text)

  @doc """
  Returns the warning to print when a source of the server's answers has a newer Unicode version than
  the list has for that source, or `nil` when none has. The client could then answer differently than
  the server about the characters the list doesn't know. Only the major and minor versions count.
  """
  @spec outdated_warning(server_versions) :: String.t() | nil
  def outdated_warning(versions) do
    outdated_warning(versions, list().unicode_versions)
  end

  @doc """
  Returns the warning of `outdated_warning/1`, given the Unicode versions of the list.
  """
  @spec outdated_warning(server_versions, list_versions) :: String.t() | nil
  def outdated_warning(versions, list_versions) do
    newer_sources =
      for {name, version, list_version} <- [
            {"Erlang/OTP", versions.otp, list_versions.otp},
            {"Elixir", versions.elixir, list_versions.elixir}
          ],
          major_minor(version) > list_version,
          do: "#{name} has Unicode #{format_version(version)}"

    regex_sources =
      if versions.regex_newer?,
        do: ["the regex engine of Erlang/OTP has characters from a newer version"],
        else: []

    case newer_sources ++ regex_sources do
      [] ->
        nil

      sources ->
        "warning: this version of Hologram supports Unicode up to " <>
          "#{format_version(list_versions.otp)} in Erlang/OTP and up to " <>
          "#{format_version(list_versions.elixir)} in Elixir, but " <>
          "#{Enum.join(sources, " and ")} - update Hologram, " <>
          "or the browser may treat some characters differently than the server"
    end
  end

  @doc """
  Parses the text of a list. An entry is a line with its name, followed by indented lines with its
  items, separated by spaces. Lines starting with `#` are comments. Code points are hexadecimal: a
  range is written as `first-last`, or as one code point, and a pair as `first+second`. A missing
  entry has no items, except for the versions, which must be there.
  """
  @spec parse(String.t()) :: t
  def parse(text) do
    entries = parse_entries(text)

    strings =
      Map.new(@browser_questions, &{&1, parse_ranges(entries, "strings.#{&1}")})

    pairs =
      for item <- Map.get(entries, "strings.compose", []) do
        [first, second] = String.split(item, "+")
        {String.to_integer(first, 16), String.to_integer(second, 16)}
      end

    %{
      unicode_versions: %{
        otp: parse_version(entries, "unicode_version.otp"),
        elixir: parse_version(entries, "unicode_version.elixir")
      },
      unassigned: parse_ranges(entries, "unassigned"),
      strings: Map.put(strings, :compose, pairs),
      regex: parse_ranges(entries, "regex"),
      identifiers: parse_ranges(entries, "identifiers")
    }
  end

  @doc """
  Returns the JS literal with the server's answers to questions about regex properties, which the
  module comment of assets/js/erts/unicode/regex_unicode.mjs describes.
  """
  @spec regex_literal() :: String.t()
  def regex_literal do
    StringUnicode.answers()
    |> unassigned()
    |> regex_literal(list().regex)
  end

  @doc """
  Builds the literal of `regex_literal/0` from the characters of the unassigned literal and the
  listed characters. Given names, it has only the properties and bidi classes among them, and a script
  in both of its forms when either is there.
  """
  @spec regex_literal(ranges, ranges, [String.t()]) :: String.t()
  def regex_literal(
        unassigned,
        listed,
        names \\ RegexUnicode.property_names() ++ RegexUnicode.bidi_class_names()
      ) do
    given_names = given_names(names)

    {listed_script_sets, listed_property_sets} =
      listed
      |> RegexUnicode.property_sets(
        Enum.filter(RegexUnicode.property_names() -- @whole_properties, &(&1 in given_names))
      )
      |> Enum.split_with(fn {name, _set} -> String.contains?(name, "=") end)

    # The names have all the sc= ones first and then the scx= ones, in the same order.
    scripts = for {"sc=" <> script, _set} <- listed_script_sets, do: script

    {bidi_sets, whole_sets} =
      [{0, @max_code_point}]
      |> RegexUnicode.property_sets(
        Enum.filter(RegexUnicode.bidi_class_names() ++ @whole_properties, &(&1 in given_names))
      )
      |> Enum.split_with(fn {name, _set} -> String.starts_with?(name, "bidi") end)

    whole_fields =
      Enum.map_join(whole_sets, ",", fn {name, set} -> "#{name}:#{unassigned_literal(set)}" end)

    regex_unassigned = RegexUnicode.unassigned()

    unassigned_properties =
      regex_unassigned
      |> unassigned_properties(listed)
      |> Enum.filter(&(&1 in given_names))
      |> Enum.join(" ")

    groups = [
      group_literal(
        Enum.map(listed_property_sets, fn {name, _set} -> name end),
        listed_property_sets,
        listed
      ),
      group_literal(scripts, listed_script_sets, listed)
    ]

    fields =
      [
        "bidi:#{bidi_literal(bidi_sets)}",
        "groups:[#{Enum.join(groups, ",")}]",
        "listed:#{unassigned_literal(listed)}",
        ~s'unassignedProperties:"#{unassigned_properties}"',
        "whole:{#{whole_fields}}"
      ] ++ own_unassigned_fields(regex_unassigned, unassigned)

    "{#{Enum.join(fields, ",")}}"
  end

  @doc """
  Returns the Unicode versions of the running server, for `outdated_warning/1`.
  """
  @spec server_versions() :: server_versions
  def server_versions, do: server_versions(list().unassigned)

  @doc """
  Returns the Unicode versions of the running server, given the unassigned characters of the list.
  """
  @spec server_versions(ranges) :: server_versions
  def server_versions(unassigned) do
    %{
      otp: :unicode_util.spec_version(),
      elixir: String.Unicode.version(),
      regex_newer?: regex_newer?(unassigned)
    }
  end

  @doc """
  Returns the JS literals with the server's answers to string questions, by field. The module comment
  of assets/js/erts/unicode/string_unicode.mjs describes the fields.
  """
  @spec string_fields() :: %{atom => String.t()}
  def string_fields do
    string_fields(StringUnicode.answers(), StringUnicode.categories(), list().strings)
  end

  @doc """
  Builds the literals of `string_fields/0` from the given answers of
  `Hologram.Compiler.StringUnicode.answers/1`, the category terms of
  `Hologram.Compiler.StringUnicode.categories/1` and the listed characters. A question that isn't
  among the answers has no field, and one with no listed characters has no entries. With `category`
  among the answers there are two more fields: `unassigned` has every character that they have as
  unassigned, and `categories` has the terms.
  """
  @spec string_fields(%{atom => term}, StringUnicode.categories(), strings) ::
          %{atom => String.t()}
  def string_fields(answers, categories, listed) do
    fields =
      Map.new(answers, fn
        {:compose, compose} ->
          {:compose, compose_literal(compose, Map.get(listed, :compose, []))}

        {question, runs} ->
          literal =
            question
            |> question_runs(runs, listed)
            |> UnicodeRuns.literal()

          {question, literal}
      end)

    case answers do
      %{category: category_runs} ->
        unassigned =
          category_runs
          |> unassigned_ranges()
          |> unassigned_literal()

        Map.merge(fields, %{categories: categories_literal(categories), unassigned: unassigned})

      _answers ->
        fields
    end
  end

  @doc """
  Returns the JS literal of an object with the given fields of `string_fields/0`, sorted by name.
  """
  @spec strings_literal(%{atom => String.t()}) :: String.t()
  def strings_literal(fields) do
    items =
      fields
      |> Enum.sort()
      |> Enum.map_join(",", fn {name, literal} -> "#{name}:#{literal}" end)

    "{#{items}}"
  end

  @doc """
  Returns the characters unassigned in both `:unicode_util`, whose answers are given, and the PCRE2
  of `:re`.
  """
  @spec unassigned(%{atom => term}) :: ranges
  def unassigned(answers) do
    RegexUnicode.unassigned()
    |> with_value("")
    |> clip(unassigned_ranges(answers.category))
    |> Enum.map(fn {first, last, _value} -> {first, last} end)
  end

  @doc """
  Returns the JS literal with the runs of the characters of `unassigned/1`, which the regex literal
  adds its own ones to.
  """
  @spec unassigned_literal() :: String.t()
  def unassigned_literal do
    StringUnicode.answers()
    |> unassigned()
    |> unassigned_literal()
  end

  @doc """
  Returns the JS literal with the runs of the given unassigned characters.
  """
  @spec unassigned_literal(ranges) :: String.t()
  def unassigned_literal(ranges) do
    ranges
    |> with_value("")
    |> UnicodeRuns.literal()
  end

  @doc """
  Returns the JS literals of the unassigned characters and of the regex answers, like
  `unassigned_literal/0` and `regex_literal/0`, for the given properties only. The unassigned
  characters are the ones of PCRE2, so the regex literal has none of its own.
  """
  @spec used_regex_literals([String.t()]) :: {String.t(), String.t()}
  def used_regex_literals(names) do
    unassigned = RegexUnicode.unassigned()

    {unassigned_literal(unassigned), regex_literal(unassigned, list().regex, names)}
  end

  # Code points are written relative to the character, which gzips smaller than absolute ones for
  # every question, and keeps a run in one piece.
  defp answer_text(offsets, code_point) when is_list(offsets) do
    offsets
    |> Enum.map(&(code_point + &1))
    |> UnicodeRuns.relative(code_point)
  end

  defp answer_text(word, _code_point), do: word

  # Every character has exactly one bidi class. The characters of the classes that aren't given have
  # an empty text, since the runs must cover all characters.
  defp bidi_literal(sets) do
    runs =
      for {"bidi" <> class, set} <- sets,
          {first, last} <- set,
          do: {first, last, class}

    sorted_runs = Enum.sort(runs)

    other_runs =
      sorted_runs
      |> Enum.map(fn {first, last, _class} -> {first, last} end)
      |> complement()
      |> with_value("")

    sorted_runs
    |> Enum.concat(other_runs)
    |> Enum.sort()
    |> UnicodeRuns.covering_literal()
  end

  defp categories_literal(categories) do
    items =
      categories
      |> Enum.sort()
      |> Enum.map_join(",", fn
        {code, {name, subname}} -> "#{code} #{name} #{subname}"
        {code, name} -> "#{code} #{name}"
      end)

    ~s'"#{items}"'
  end

  # The parts of the runs inside the ranges. Both are sorted and don't overlap.
  defp clip([], _ranges), do: []

  defp clip(_runs, []), do: []

  defp clip([{_first, last, _value} | runs], [{range_first, _range_last} | _rest] = ranges)
       when last < range_first,
       do: clip(runs, ranges)

  defp clip([{first, _last, _value} | _rest] = runs, [{_range_first, range_last} | ranges])
       when range_last < first,
       do: clip(runs, ranges)

  defp clip(
         [{first, last, value} | rest] = runs,
         [{range_first, range_last} | ranges_rest] = ranges
       ) do
    clipped_run = {max(first, range_first), min(last, range_last), value}

    if last <= range_last,
      do: [clipped_run | clip(rest, ranges)],
      else: [clipped_run | clip(runs, ranges_rest)]
  end

  # The characters outside the ranges, from the given one on.
  defp complement(ranges, next_first \\ 0)

  defp complement([], next_first) when next_first > @max_code_point, do: []

  defp complement([], next_first), do: [{next_first, @max_code_point}]

  defp complement([{first, last} | rest], next_first) when first > next_first,
    do: [{next_first, first - 1} | complement(rest, last + 1)]

  defp complement([{_first, last} | rest], _next_first), do: complement(rest, last + 1)

  # A listed pair that doesn't compose on this server gives false. The numbers are written as
  # differences, which gzips smaller than the code points themselves.
  defp compose_literal(%{pairs: pairs, hangul: %{lv: lv?, lvt: lvt?}}, listed_pairs) do
    composed = Map.new(pairs, fn {first, second, composed} -> {{first, second}, composed} end)

    {items, _last_first} =
      Enum.map_reduce(listed_pairs, 0, fn {first, second} = pair, previous_first ->
        composed_item = if composed[pair], do: composed[pair] - first, else: false

        {"#{first - previous_first},#{second - first},#{composed_item}", first}
      end)

    "{p:[#{Enum.join(items, ",")}],h:[#{lv?},#{lvt?}]}"
  end

  defp format_version(version) do
    {major, minor} = major_minor(version)
    "#{major}.#{minor}"
  end

  # A group has the name of a script once, for both of its forms.
  defp given_names(names) do
    names
    |> Enum.flat_map(fn
      "sc=" <> script = name -> [name, "scx=" <> script]
      "scx=" <> script = name -> ["sc=" <> script, name]
      name -> [name]
    end)
    |> MapSet.new()
  end

  defp group_literal(names, sets, listed) do
    runs =
      sets
      |> property_runs(listed)
      |> UnicodeRuns.covering_literal()

    ~s'{names:"#{Enum.join(names, " ")}",runs:#{runs}}'
  end

  # The number text of the gaps between the given sorted indexes.
  defp index_gaps(indexes) do
    {gaps, _next_index} =
      Enum.map_reduce(indexes, 0, fn index, next_index -> {index - next_index, index + 1} end)

    UnicodeRuns.numbers(gaps)
  end

  defp major_minor(version), do: {elem(version, 0), elem(version, 1)}

  # The characters unassigned in one source only, whose unassigned characters are given first.
  defp own_unassigned_fields(source_unassigned, unassigned) do
    own_runs =
      source_unassigned
      |> with_value("")
      |> clip(complement(unassigned))

    if own_runs == [], do: [], else: ["unassigned:#{UnicodeRuns.literal(own_runs)}"]
  end

  defp parse_entries(text) do
    {entries, _name} =
      text
      |> String.split(["\r\n", "\n"])
      |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
      |> Enum.reduce({%{}, nil}, fn
        " " <> _rest = line, {entries, name} ->
          {Map.update!(entries, name, &(&1 ++ String.split(line))), name}

        name, {entries, _previous_name} ->
          {Map.put(entries, name, []), name}
      end)

    entries
  end

  defp parse_ranges(entries, name) do
    for item <- Map.get(entries, name, []) do
      case String.split(item, "-") do
        [code_point] -> {String.to_integer(code_point, 16), String.to_integer(code_point, 16)}
        [first, last] -> {String.to_integer(first, 16), String.to_integer(last, 16)}
      end
    end
  end

  defp parse_version(entries, name) do
    [version] = Map.fetch!(entries, name)
    [major, minor] = String.split(version, ".")

    {String.to_integer(major), String.to_integer(minor)}
  end

  # A run for each listed character, at its position among them, with the indexes of the sets it's
  # in. The literal merges them.
  defp property_runs(sets, listed) do
    indexes_by_code_point =
      for {{_name, set}, index} <- Enum.with_index(sets),
          {first, last} <- set,
          code_point <- first..last,
          reduce: %{} do
        indexes -> Map.update(indexes, code_point, [index], &[index | &1])
      end

    code_points = for {first, last} <- listed, code_point <- first..last, do: code_point

    for {code_point, position} <- Enum.with_index(code_points) do
      text =
        indexes_by_code_point
        |> Map.get(code_point, [])
        |> Enum.reverse()
        |> index_gaps()

      {position, position, text}
    end
  end

  defp question_runs(question, runs, _listed) when is_map_key(@whole_questions, question) do
    defaults = @whole_questions[question]

    Enum.reject(runs, fn {_first, _last, answer} -> answer in defaults end)
  end

  defp question_runs(question, runs, listed) when question in @browser_questions do
    runs
    |> clip(Map.get(listed, question, []))
    |> Enum.map(fn {first, last, answer} -> {first, last, answer_text(answer, first)} end)
  end

  # Whether the regex engine has any of the given unassigned characters.
  defp regex_newer?(unassigned) do
    code_points =
      for {first, last} <- unassigned,
          first <= @plane_3_last,
          code_point <- first..min(last, @plane_3_last),
          into: <<>>,
          do: <<code_point::utf8>>

    :re.run(code_points, "\\P{Cn}", [:unicode, :report_errors, {:capture, :none}]) == :match
  end

  # The properties of an unassigned character that isn't listed. They all have the same ones.
  defp unassigned_properties(regex_unassigned, listed) do
    plain_runs =
      regex_unassigned
      |> with_value("")
      |> clip(complement(listed))

    case plain_runs do
      [{code_point, _last, _value} | _rest] ->
        for {name, [_range]} <- RegexUnicode.property_sets([{code_point, code_point}]), do: name

      [] ->
        []
    end
  end

  defp unassigned_ranges(category_runs) do
    for {first, last, "Cn"} <- category_runs, do: {first, last}
  end

  defp with_value(ranges, value),
    do: Enum.map(ranges, fn {first, last} -> {first, last, value} end)
end
