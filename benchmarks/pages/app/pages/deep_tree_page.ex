defmodule HologramPagesBenchmark.DeepTreePage do
  use Hologram.Page

  alias HologramPagesBenchmark.Components.TreeNode

  route "/deep-tree"

  layout HologramPagesBenchmark.Components.Layout

  # A tree of nested components, @branching children per node and @depth levels below the root,
  # 1,023 nodes. Bumping the version changes a prop every node shows, marking a leaf changes the
  # class of that leaf and of the one marked before, and both render the whole tree.
  @branching 2
  @depth 9

  # In state too, so the template can pass them down.
  state :branching, :integer, default: @branching
  state :depth, :integer, default: @depth
  state :marks, :integer, default: 0
  state :marked, :string, default: ""
  state :version, :integer, default: 1

  def template do
    ~HOLO"""
    <p>
      <button id="bump-version" $click="bump_version">Bump the version</button>
      <button id="mark-leaf" $click="mark_leaf">Mark a leaf</button>
    </p>
    <TreeNode branching={@branching} depth={@depth} marked={@marked} path="1" version={@version} />
    """
  end

  def action(:bump_version, _params, component) do
    put_state(component, :version, component.state.version + 1)
  end

  # A different leaf each time: the mark count's digits in base @branching give the path.
  def action(:mark_leaf, _params, component) do
    marks = component.state.marks + 1

    steps =
      marks
      |> Integer.digits(@branching)
      |> Enum.take(-@depth)
      |> pad(@depth)
      |> Enum.map_join(&".#{&1 + 1}")

    put_state(component, marked: "1" <> steps, marks: marks)
  end

  defp pad(digits, size) do
    List.duplicate(0, size - length(digits)) ++ digits
  end
end
