defmodule Hologram.Regex.ClassFolding do
  @moduledoc """
  Replaces each extended class that PCRE2 folds to one that matches everything with an ordinary class
  of all characters. After a `\\C` in Unicode mode such a class takes the rest of a character, so
  `\\C(?[ [^a] + [a] ])` matches all of `"€"`.

  WARNING: must give the same tree as the client's `foldClassOperations()` in
  `regex_class_folding.mjs`.
  """

  alias Hologram.Regex.AutoPossessifier

  @doc """
  Returns the given tree with the extended classes that match everything replaced.

  Reads the `:caseless` option and ignores the others. The ucp and unicode settings are the ones in
  effect, after the pattern's start options.
  """
  @spec run(tuple, list, %{optional(atom) => any, ucp: boolean, unicode: boolean}) :: tuple
  def run(ast, opts, settings) do
    {folded_ast, _options} = visit(ast, AutoPossessifier.initial_options(opts, settings))

    folded_ast
  end

  defp everything?(node, options) do
    %{kind: kind, low: low} = AutoPossessifier.fold_class_operand(node, options)

    kind == :any and MapSet.size(low) == 256
  end

  # Returns the options in effect after the node too, since an option setting changes them up to the end
  # of its group, the branches after it included.
  defp visit({:class, _negated?, _items} = node, options), do: {node, options}

  defp visit({:class_operation, _operator, _operands} = node, options) do
    if everything?(node, options) do
      last = if options.unicode?, do: 0x10FFFF, else: 0xFF

      {{:class, false, [{:range, 0, last}]}, options}
    else
      {node, options}
    end
  end

  defp visit({:option_group, reset?, set, unset, content}, options) do
    setting = {:option_setting, reset?, set, unset}

    {folded_content, _options} =
      visit(content, AutoPossessifier.apply_option_setting(options, setting))

    {{:option_group, reset?, set, unset, folded_content}, options}
  end

  defp visit({:option_setting, _reset?, _set, _unset} = node, options) do
    {node, AutoPossessifier.apply_option_setting(options, node)}
  end

  defp visit({type, nodes}, options) when type in [:alternation, :concatenation] do
    {folded_nodes, new_options} = visit(nodes, options)

    {{type, folded_nodes}, new_options}
  end

  defp visit(node, options) when is_tuple(node) do
    {values, _options} =
      node
      |> Tuple.to_list()
      |> visit(options)

    {List.to_tuple(values), options}
  end

  defp visit(nodes, options) when is_list(nodes), do: Enum.map_reduce(nodes, options, &visit/2)

  defp visit(value, options), do: {value, options}
end
