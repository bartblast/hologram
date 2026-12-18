defmodule HologramPagesBenchmark.AnimationPage do
  use Hologram.Page

  route "/animation"

  layout HologramPagesBenchmark.Components.Layout

  # Particles bouncing in a box, drawn as SVG circles: a mid-sized render after every tick. A run is
  # a chain of ticks, each a small action of its own that moves every particle one step, spaced
  # like animation frames so the browser paints in between.
  @particle_count 150
  @tick_count 100
  @tick_delay 16

  @height 300
  @width 600

  state :frame, :integer, default: 0
  state :height, :integer
  state :particles, :list
  state :ticks_left, :integer, default: 0
  state :width, :integer

  # The box's size goes into state, since the template reads only state.
  def init(_params, component, _server) do
    put_state(component,
      height: @height,
      particles: Enum.map(1..@particle_count//1, &build_particle/1),
      width: @width
    )
  end

  def template do
    ~HOLO"""
    <p>
      <button id="start" $click="start">Run the ticks</button>
      frame {@frame}
    </p>
    <svg width={@width} height={@height} style="border: 1px solid #ccc">
      {%for particle <- @particles}
        <circle cx={particle.x} cy={particle.y} r={particle.radius} fill={particle.color} />
      {/for}
    </svg>
    """
  end

  def action(:start, _params, component) do
    component
    |> put_state(:ticks_left, @tick_count)
    |> put_action(name: :tick, delay: @tick_delay)
  end

  def action(:tick, _params, component) do
    ticks_left = component.state.ticks_left - 1

    component =
      put_state(component,
        frame: component.state.frame + 1,
        particles: Enum.map(component.state.particles, &move/1),
        ticks_left: ticks_left
      )

    if ticks_left > 0 do
      put_action(component, name: :tick, delay: @tick_delay)
    else
      component
    end
  end

  # The same particles on every load, so every load does the same work.
  defp build_particle(id) do
    %{
      color: Enum.at(["#c33", "#3a3", "#36c", "#c90"], rem(id, 4)),
      radius: rem(id, 5) + 3,
      vx: rem(id * 7, 11) - 5 + 0.5,
      vy: rem(id * 13, 9) - 4 + 0.25,
      x: rem(id * 37, @width - 20) + 10.0,
      y: rem(id * 53, @height - 20) + 10.0
    }
  end

  defp move(particle) do
    {x, vx} = bounce(particle.x + particle.vx, particle.vx, particle.radius, @width)
    {y, vy} = bounce(particle.y + particle.vy, particle.vy, particle.radius, @height)

    %{particle | vx: vx, vy: vy, x: Float.round(x, 2), y: Float.round(y, 2)}
  end

  defp bounce(position, velocity, radius, _size) when position < radius do
    {2 * radius - position, -velocity}
  end

  defp bounce(position, velocity, radius, size) when position > size - radius do
    {2 * (size - radius) - position, -velocity}
  end

  defp bounce(position, velocity, _radius, _size), do: {position, velocity}
end
