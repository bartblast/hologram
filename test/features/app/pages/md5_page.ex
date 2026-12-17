defmodule HologramFeatureTests.MD5Page do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/md5"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="hash_at_once"> Hash at once </button>
      <button $click="hash_in_parts"> Hash in parts </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:hash_at_once, _params, component) do
    result =
      ["Hello", [?,, " "], "Hologram"]
      |> wrap_term()
      |> :erlang.md5()
      |> Base.encode16(case: :lower)

    put_state(component, :result, result)
  end

  def action(:hash_in_parts, _params, component) do
    result =
      :erlang.md5_init()
      |> :erlang.md5_update(wrap_term("Hello, "))
      |> :erlang.md5_update(wrap_term("Hologram"))
      |> :erlang.md5_final()
      |> Base.encode16(case: :lower)

    put_state(component, :result, result)
  end
end
