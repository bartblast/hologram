defmodule HologramFeatureTests.RandPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/rand"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any
  state :seed, :any

  def init(_params, component, _server) do
    put_state(component, result: :none, seed: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="seed"> Store seed </button>
      <button $click="draw"> Draw next </button>
      <button $click="seed_and_draw"> Seed and draw </button>
      <button $click="draw_unseeded"> Draw unseeded </button>
      <button $click="shuffle_unseeded"> Shuffle unseeded </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # The seed is in the dictionary of the page's process, which an action that raises ends, so the state
  # keeps it for the next action.
  def action(:draw, _params, component) do
    :rand.seed(component.state.seed)
    result = draw()

    put_state(component, result: result, seed: :rand.export_seed())
  end

  def action(:draw_unseeded, _params, component) do
    x = :rand.uniform(10)

    put_state(component, :result, x in 1..10)
  end

  def action(:seed, _params, component) do
    result = seed()

    put_state(component, result: result, seed: :rand.export_seed())
  end

  def action(:seed_and_draw, _params, component) do
    put_state(component, :result, seed_and_draw())
  end

  # :rand.shuffle/1 is new in OTP 29.
  if String.to_integer(System.otp_release()) >= 29 do
    def action(:shuffle_unseeded, _params, component) do
      sorted =
        [1, 2, 3]
        |> :rand.shuffle()
        |> Enum.sort()

      put_state(component, :result, sorted == [1, 2, 3])
    end
  end

  def draw do
    :rand.uniform(1000)
  end

  def seed do
    :rand.seed(:exsss, {1, 2, 3})
    :seeded
  end

  def seed_and_draw do
    seed()
    {:rand.uniform(1000), Enum.random(1..1000), :rand.uniform()}
  end
end
