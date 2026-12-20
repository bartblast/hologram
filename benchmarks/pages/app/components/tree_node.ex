defmodule HologramPagesBenchmark.Components.TreeNode do
  use Hologram.Component

  alias HologramPagesBenchmark.Components.TreeNode

  prop :branching, :integer
  prop :depth, :integer
  prop :marked, :string
  prop :path, :string
  prop :version, :integer

  # Renders itself for each child until the depth runs out, so every level is a component.
  def template do
    ~HOLO"""
    <div class={if @path == @marked do "node marked" else "node" end}>
      <span>{@path} v{@version}</span>
      {%if @depth > 0}
        {%for index <- 1..@branching//1}
          <TreeNode
            branching={@branching}
            depth={@depth - 1}
            marked={@marked}
            path="{@path}.{index}"
            version={@version}
          />
        {/for}
      {/if}
    </div>
    """
  end
end
