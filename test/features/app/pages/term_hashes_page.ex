defmodule HologramFeatureTests.TermHashesPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/term-hashes"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :integer

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="phash"> phash/2 </button>
      <button $click="phash2"> phash2/2 </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:phash, _params, component) do
    # Elixir warns about a direct :erlang.phash/2 call, since the function is deprecated
    # credo:disable-for-next-line Credo.Check.Refactor.Apply
    result = apply(:erlang, :phash, [nested_term(), 4_294_967_296])

    put_state(component, :result, result)
  end

  def action(:phash2, _params, component) do
    result = :erlang.phash2(nested_term(), 4_294_967_296)

    put_state(component, :result, result)
  end

  defp nested_term do
    wrap_term(%{
      żółć: [1, 2, 3, 4, 5],
      tuple: {1.5, 123_456_789_012_345_678_901_234_567_890, &String.upcase/1}
    })
  end
end
