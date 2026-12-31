defmodule Hologram.Regex.AstFormat do
  @moduledoc false

  # Writes a parsed regex (Hologram.Regex.Parser's AST) as compact JSON text. A node is
  # [tag, ...fields] with trailing nulls dropped, and literals are strings that merge with their
  # neighbours.
  #
  # WARNING: must write the same text as the client's RegexAstEncoder (regex_ast_encoder.mjs), byte
  # for byte.

  # The version of the text, written into the client's form of an exported regex, so that a client
  # with another version compiles the source instead of reading the text. Four printable digits.
  #
  # Raise it whenever text written before the change would be read wrong or not at all after it, or
  # the other way round. A new node or enum value counts. A page without the regex compiler can't
  # import a regex of another version, so whoever raises it decides again whether the engine should
  # keep a reader for the old one.
  #
  # WARNING: must equal the client's RegexAstFormat.VERSION (regex_ast_format.mjs).
  @version "0001"

  @quantifier_modes ["greedy", "lazy", "possessive"]

  @anchor_kinds [
    "lineStart",
    "lineEnd",
    "subjectStart",
    "subjectEnd",
    "subjectEndBeforeFinalNewline",
    "wordBoundary",
    "nonWordBoundary",
    "matchStart"
  ]

  @lookaround_directions ["ahead", "behind"]

  @verbs ["accept", "commit", "fail", "mark", "prune", "skip", "then"]

  @class_operators ["and", "or", "subtract", "xor", "not"]

  # A node's tag is its index here. Field kinds: :node is a node or nil, :list a list of nodes,
  # :bool a boolean written 0 or 1, :value a value written as is, which can be a list, and a list of
  # enumerated strings is written as the value's index in it.
  @node_specs [
    concatenation: [:list],
    alternation: [:list],
    quantifier: [:value, :value, @quantifier_modes, :node],
    class: [:bool, :list],
    range: [:value, :value],
    shorthand: [:value, :bool],
    posix_class: [:value, :bool],
    unicode_property: [:value, :bool],
    anchor: [@anchor_kinds],
    dot: [],
    not_newline: [],
    newline_sequence: [],
    grapheme_cluster: [],
    single_byte: [],
    match_start_reset: [],
    non_capturing_group: [:node],
    branch_reset_group: [:node],
    script_run: [:bool, :node],
    option_group: [:bool, :value, :value, :node],
    option_setting: [:bool, :value, :value],
    lookaround: [@lookaround_directions, :bool, :bool, :node, :value],
    backreference: [:value, :value],
    subroutine: [:value, :value],
    conditional: [:node, :node, :node],
    verb: [@verbs, :value],
    start_option: [:value, :value],
    group: [:value, :value, :node],
    atomic_group: [:node],
    assertion_condition: [:node],
    group_condition: [:value, :value],
    define_condition: [],
    recursion_condition: [:value, :value],
    version_condition: [:bool, :value, :value],
    class_operation: [@class_operators, :list]
  ]

  @specs @node_specs
         |> Enum.with_index()
         |> Map.new(fn {{type, field_kinds}, tag} -> {type, {tag, field_kinds}} end)

  @doc """
  Encodes the given parsed regex as compact JSON text.
  """
  @spec encode(tuple | nil) :: String.t()
  def encode(ast) do
    ast
    |> encode_node()
    |> IO.iodata_to_binary()
  end

  @doc """
  Returns the version of the text `encode/1` writes.
  """
  @spec version() :: String.t()
  def version, do: @version

  # Encodes a + place: a literal as its one-code-point string, and a concatenation of only
  # literals, other than one of exactly one literal, as their string.
  defp encode_node(nil), do: "null"

  defp encode_node({:literal, code_point}), do: encode_string([code_point])

  defp encode_node({:concatenation, items} = node) when length(items) != 1 do
    if Enum.all?(items, &match?({:literal, _code_point}, &1)) do
      items
      |> Enum.map(fn {:literal, code_point} -> code_point end)
      |> encode_string()
    else
      encode_fields(node)
    end
  end

  defp encode_node(node), do: encode_fields(node)

  defp encode_fields(node) do
    [type | values] = Tuple.to_list(node)
    {tag, field_kinds} = Map.fetch!(@specs, type)

    fields =
      values
      |> Enum.zip(field_kinds)
      |> Enum.map(fn {value, field_kind} -> encode_value(value, field_kind) end)
      |> Enum.reverse()
      |> Enum.drop_while(&(&1 == "null"))
      |> Enum.reverse()

    ["[", Enum.intersperse([Integer.to_string(tag) | fields], ","), "]"]
  end

  # Encodes a list, merging neighbouring literals into one string.
  defp encode_list(nodes) do
    items =
      nodes
      |> Enum.chunk_by(&match?({:literal, _code_point}, &1))
      |> Enum.flat_map(fn
        [{:literal, _code_point} | _rest] = literals ->
          [encode_string(Enum.map(literals, fn {:literal, code_point} -> code_point end))]

        others ->
          Enum.map(others, &encode_fields/1)
      end)

    ["[", Enum.intersperse(items, ","), "]"]
  end

  defp encode_value(nil, _field_kind), do: "null"

  defp encode_value(value, :node), do: encode_node(value)

  defp encode_value(value, :list), do: encode_list(value)

  defp encode_value(true, :bool), do: "1"

  defp encode_value(false, :bool), do: "0"

  defp encode_value(value, :value) when is_integer(value), do: Integer.to_string(value)

  defp encode_value(value, :value) when is_binary(value) do
    value
    |> String.to_charlist()
    |> encode_string()
  end

  defp encode_value(values, :value) when is_list(values) do
    ["[", Enum.map_intersperse(values, ",", &encode_value(&1, :value)), "]"]
  end

  defp encode_value(value, values) when is_list(values) do
    case Enum.find_index(values, &(&1 == value)) do
      nil -> raise ArgumentError, "unknown regex AST value: #{inspect(value)}"
      index -> Integer.to_string(index)
    end
  end

  # Escapes a string exactly like JavaScript's JSON.stringify.
  defp encode_string(code_points) do
    [?", Enum.map(code_points, &escape_code_point/1), ?"]
  end

  defp escape_code_point(?"), do: "\\\""

  defp escape_code_point(?\\), do: "\\\\"

  defp escape_code_point(?\b), do: "\\b"

  defp escape_code_point(?\t), do: "\\t"

  defp escape_code_point(?\n), do: "\\n"

  defp escape_code_point(?\f), do: "\\f"

  defp escape_code_point(?\r), do: "\\r"

  defp escape_code_point(code_point) when code_point < 0x20 do
    hex =
      code_point
      |> Integer.to_string(16)
      |> String.downcase()
      |> String.pad_leading(4, "0")

    ["\\u", hex]
  end

  defp escape_code_point(code_point), do: <<code_point::utf8>>
end
