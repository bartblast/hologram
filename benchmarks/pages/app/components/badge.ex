defmodule HologramPagesBenchmark.Components.Badge do
  use Hologram.Component

  prop :label, :string
  prop :tone, :atom, values: [:even, :odd]

  def template do
    ~HOLO"""
    <span class="badge {@tone}">{@label}</span>
    """
  end
end
