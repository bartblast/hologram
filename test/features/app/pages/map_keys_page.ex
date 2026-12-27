defmodule HologramFeatureTests.MapKeysPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/map-keys"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="odd_atom_names"> Odd atom names </button>
      <button $click="zeros"> Zeros </button>
      <button $click="captures"> Captures </button>
      <button $click="function_equality"> Function equality </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:odd_atom_names, _params, component) do
    key_1 = wrap_term({:a, :b})
    key_2 = wrap_term({:"a),atom(b"})

    put_result(component, put_and_read(key_1, key_2))
  end

  def action(:zeros, _params, component) do
    key_1 = wrap_term(0.0)
    key_2 = wrap_term(-0.0)

    put_result(component, put_and_read(key_1, key_2))
  end

  def action(:captures, _params, component) do
    map = %{wrap_term(&String.length/1) => 1}

    put_result(component, Map.get(map, wrap_term(&String.length/1)))
  end

  def action(:function_equality, _params, component) do
    fun_1 = wrap_term(fn x -> x end)
    fun_2 = wrap_term(fun_1)

    put_result(component, {fun_1 == fun_2, fun_1 === fun_2, %{a: fun_1} == %{a: fun_2}})
  end

  defp put_and_read(key_1, key_2) do
    map = Map.put(%{key_1 => 1}, key_2, 2)

    {map_size(map), Map.get(map, key_1), Map.get(map, key_2)}
  end

  defp put_result(component, result) do
    put_state(component, :result, inspect(result))
  end
end
