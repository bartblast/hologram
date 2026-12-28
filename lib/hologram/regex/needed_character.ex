defmodule Hologram.Regex.NeededCharacter do
  @moduledoc """
  Works out the last character that every match of a parsed pattern has.

  The client's engine doesn't search a text that has no such character, which for `\\w+@` would take
  time quadratic to the text's length.

  It's like PCRE2's required code unit, one of its start optimizations. But PCRE2 keeps none for a
  caseless character above U+007F in UTF mode, or a caseless `k` or `s` in UTF mode or with `:ucp`,
  so where the client finds no match there, the server can give a match limit error.

  WARNING: must give the same tree as the client's `putNeededCharacter()` in
  `regex_needed_character.mjs`.
  """

  @doc """
  Returns the given tree, with a start option in front that holds the needed character, when knowing
  it can save work.

  Only a character after a repeat that can vary in length counts, like `a+`, `a?` or `a{1,9}`, since
  without one a search that finds nothing usually ends soon anyway. A call counts as such a repeat.
  The option's name tells whether the case variants count too. The client's engine adds them, since
  they depend on the browser's Unicode version. No verb has these names.

  Reads the `:caseless` and `:no_start_optimize` options and ignores the others.
  """
  @spec put(tuple, list) :: tuple
  def put(ast, opts) do
    state =
      visit(ast, true, %{
        caseless?: :caseless in opts,
        needed: nil,
        off?: :no_start_optimize in opts,
        repeat?: false
      })

    if state.off? or state.needed == nil do
      ast
    else
      {:concatenation, [state.needed | list_items(ast)]}
    end
  end

  defp apply_option_setting(caseless?, reset?, set, unset) do
    cond do
      String.contains?(unset, "i") -> false
      String.contains?(set, "i") -> true
      reset? -> false
      true -> caseless?
    end
  end

  defp list_items({:concatenation, items}), do: items

  defp list_items(node), do: [node]

  # Returns the state after the node, whose caseless flag is the one in effect there. required? tells
  # whether every match goes through the node.
  #
  # An option setting in a branch also applies to the branches after it.
  defp visit({:alternation, branches}, _required?, state) do
    branches
    |> Enum.reduce(state, &visit(&1, false, &2))
    |> Map.put(:caseless?, state.caseless?)
  end

  # PCRE2 takes [a] for the character itself
  defp visit({:class, false, [item]}, required?, state), do: visit(item, required?, state)

  defp visit({:concatenation, items}, required?, state) do
    Enum.reduce(items, state, &visit(&1, required?, &2))
  end

  defp visit({:conditional, condition, yes, no}, _required?, state) do
    parts =
      case condition do
        {:assertion_condition, assertion} -> [assertion, yes, no]
        _condition -> [yes, no]
      end

    parts
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(state, &visit_group(&1, false, &2))
  end

  defp visit({:group, _number, _name, content}, required?, state) do
    visit_group(content, required?, state)
  end

  defp visit({:literal, code_point}, true, %{repeat?: true} = state) do
    name = if state.caseless?, do: "neededCaselessCharacter", else: "neededCharacter"

    %{state | needed: {:start_option, name, code_point}}
  end

  defp visit({:lookaround, _direction, _negated?, _atomic?, content, _lengths}, _required?, state) do
    visit_group(content, false, state)
  end

  defp visit({:option_group, reset?, set, unset, content}, required?, state) do
    caseless? = apply_option_setting(state.caseless?, reset?, set, unset)

    content
    |> visit(required?, %{state | caseless?: caseless?})
    |> Map.put(:caseless?, state.caseless?)
  end

  defp visit({:option_setting, reset?, set, unset}, _required?, state) do
    %{state | caseless?: apply_option_setting(state.caseless?, reset?, set, unset)}
  end

  defp visit({:quantifier, min, max, _mode, item}, required?, state) do
    new_state = visit(item, required? and min > 0, state)

    %{new_state | repeat?: new_state.repeat? or max != min}
  end

  defp visit({:script_run, _atomic?, content}, _required?, state) do
    visit_group(content, false, state)
  end

  # After \C a literal can match one byte of a character
  defp visit({:single_byte}, _required?, state), do: %{state | off?: true}

  defp visit({:start_option, "NO_START_OPT", _value}, _required?, state) do
    %{state | off?: true}
  end

  defp visit({:subroutine, _number, _name}, _required?, state), do: %{state | repeat?: true}

  defp visit({:verb, "accept", _name}, _required?, state), do: %{state | off?: true}

  defp visit({type, content}, required?, state)
       when type in [:atomic_group, :non_capturing_group] do
    visit_group(content, required?, state)
  end

  defp visit({:branch_reset_group, content}, _required?, state) do
    visit_group(content, false, state)
  end

  defp visit(_node, _required?, state), do: state

  # An option setting in a group applies only to the rest of the group
  defp visit_group(content, required?, state) do
    content
    |> visit(required?, state)
    |> Map.put(:caseless?, state.caseless?)
  end
end
