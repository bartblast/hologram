defmodule HologramPagesBenchmark.Components.Card do
  use Hologram.Component

  prop :count, :integer
  prop :highlighted?, :boolean, default: false
  prop :title, :string

  def template do
    ~HOLO"""
    <div class={if @highlighted? do "card highlighted" else "card" end}>
      <strong>{@title}</strong>
      <span>{@count}</span>
      <slot />
    </div>
    """
  end
end
