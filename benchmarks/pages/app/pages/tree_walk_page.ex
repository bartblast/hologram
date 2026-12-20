defmodule HologramPagesBenchmark.TreeWalkPage do
  use Hologram.Page

  route "/tree-walk"

  layout HologramPagesBenchmark.Components.Layout

  # An expression tree of tagged tuples, @depth levels below the root, about 3,700 nodes, walked by
  # recursive multi-clause functions that pattern match on each node: evaluating it, simplifying
  # it and counting its node kinds. Each action walks the whole tree; the page renders only what
  # the walks found.
  @depth 12

  state :counts, :list
  state :result, :integer
  state :simplified_size, :integer, default: 0
  state :tree, :any
  state :x, :integer, default: 1

  def init(_params, component, _server) do
    component
    |> put_state(:tree, build(@depth, 1))
    |> walk()
  end

  def template do
    ~HOLO"""
    <p>
      <button id="evaluate" $click="evaluate">Evaluate for the next x</button>
      <button id="simplify" $click="simplify">Simplify</button>
    </p>
    <p>x = {@x}, result = {@result}, simplified size = {@simplified_size}</p>
    <ul>
      {%for {kind, count} <- @counts}
        <li>{kind}: {count}</li>
      {/for}
    </ul>
    """
  end

  def action(:evaluate, _params, component) do
    component
    |> put_state(:x, component.state.x + 1)
    |> walk()
  end

  # Simplifies the tree with the variable bound to the current x, without keeping the result, so
  # every click does the same work.
  def action(:simplify, _params, component) do
    simplified = simplify(component.state.tree, component.state.x)

    put_state(component, :simplified_size, size(simplified))
  end

  # The same tree on every load, so every load does the same work. The seed picks each node's
  # kind.
  defp build(0, seed) do
    case rem(seed, 4) do
      0 -> :x
      1 -> {:num, 0}
      2 -> {:num, 1}
      3 -> {:num, rem(seed, 17)}
    end
  end

  defp build(depth, seed) do
    # Prime multipliers modulo a prime, so the kinds stay mixed at every depth.
    left = build(depth - 1, rem(seed * 7_919 + 1, 10_007))
    right = build(depth - 1, rem(seed * 104_729 + 2, 10_007))

    case rem(seed, 5) do
      0 -> {:add, left, right}
      1 -> {:mul, left, right}
      2 -> {:sub, left, right}
      3 -> {:neg, left}
      4 -> {:max, [left, right]}
    end
  end

  defp walk(component) do
    %{tree: tree, x: x} = component.state

    counts =
      tree
      |> count_kinds(%{})
      |> Enum.sort()

    put_state(component, counts: counts, result: evaluate(tree, x))
  end

  defp evaluate({:num, value}, _x), do: value
  defp evaluate(:x, x), do: x
  defp evaluate({:neg, operand}, x), do: -evaluate(operand, x)
  defp evaluate({:add, left, right}, x), do: evaluate(left, x) + evaluate(right, x)
  defp evaluate({:sub, left, right}, x), do: evaluate(left, x) - evaluate(right, x)

  # Kept small, so the products stay small integers.
  defp evaluate({:mul, left, right}, x), do: rem(evaluate(left, x) * evaluate(right, x), 1_000)

  defp evaluate({:max, operands}, x) do
    operands
    |> Enum.map(&evaluate(&1, x))
    |> Enum.max()
  end

  defp simplify(:x, x), do: {:num, x}
  defp simplify({:num, _value} = node, _x), do: node

  defp simplify({:neg, operand}, x) do
    case simplify(operand, x) do
      {:num, value} -> {:num, -value}
      {:neg, inner} -> inner
      other -> {:neg, other}
    end
  end

  defp simplify({:max, operands}, x), do: {:max, Enum.map(operands, &simplify(&1, x))}

  defp simplify({operator, left, right}, x) do
    simplify_binary(operator, simplify(left, x), simplify(right, x))
  end

  defp simplify_binary(:add, {:num, 0}, right), do: right
  defp simplify_binary(:add, left, {:num, 0}), do: left
  defp simplify_binary(:mul, {:num, 0}, _right), do: {:num, 0}
  defp simplify_binary(:mul, _left, {:num, 0}), do: {:num, 0}
  defp simplify_binary(:mul, {:num, 1}, right), do: right
  defp simplify_binary(:mul, left, {:num, 1}), do: left
  defp simplify_binary(:sub, left, {:num, 0}), do: left
  defp simplify_binary(operator, left, right), do: {operator, left, right}

  defp size({:num, _value}), do: 1
  defp size(:x), do: 1
  defp size({:neg, operand}), do: 1 + size(operand)
  defp size({:max, operands}), do: Enum.reduce(operands, 1, &(size(&1) + &2))
  defp size({_operator, left, right}), do: 1 + size(left) + size(right)

  defp count_kinds(:x, counts), do: Map.update(counts, :x, 1, &(&1 + 1))
  defp count_kinds({:num, _value}, counts), do: Map.update(counts, :num, 1, &(&1 + 1))

  defp count_kinds({:neg, operand}, counts) do
    count_kinds(operand, Map.update(counts, :neg, 1, &(&1 + 1)))
  end

  defp count_kinds({:max, operands}, counts) do
    Enum.reduce(operands, Map.update(counts, :max, 1, &(&1 + 1)), &count_kinds/2)
  end

  defp count_kinds({operator, left, right}, counts) do
    counts = count_kinds(left, Map.update(counts, operator, 1, &(&1 + 1)))
    count_kinds(right, counts)
  end
end
