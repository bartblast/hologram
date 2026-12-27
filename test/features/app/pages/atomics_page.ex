defmodule HologramFeatureTests.AtomicsPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  @max_signed 0x7FFFFFFFFFFFFFFF

  @max_unsigned 0xFFFFFFFFFFFFFFFF

  route "/atomics"

  layout HologramFeatureTests.Components.DefaultLayout

  state :array, :any

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, array: nil, result: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="create_array"> Create array </button>
      <button $click="add_to_array"> Add to array </button>
      <button $click="wrap_at_64_bits"> Wrap at 64 bits </button>
      <button $click="index_out_of_range"> Index out of range </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:add_to_array, _params, component) do
    array = component.state.array
    :atomics.add(array, wrap_term(2), wrap_term(5))

    put_state(component, :result, "#{:atomics.get(array, 1)}, #{:atomics.get(array, 2)}")
  end

  def action(:create_array, _params, component) do
    array =
      2
      |> wrap_term()
      |> :atomics.new([])

    :atomics.put(array, wrap_term(2), wrap_term(10))

    put_state(component, array: array, result: "created")
  end

  def action(:index_out_of_range, _params, component) do
    array =
      2
      |> wrap_term()
      |> :atomics.new([])

    result =
      try do
        :atomics.get(array, wrap_term(3))
      rescue
        error -> Exception.message(error)
      end

    put_state(component, :result, result)
  end

  def action(:wrap_at_64_bits, _params, component) do
    signed =
      1
      |> wrap_term()
      |> :atomics.new(signed: true)

    :atomics.put(signed, 1, wrap_term(@max_signed))

    unsigned =
      1
      |> wrap_term()
      |> :atomics.new(signed: false)

    :atomics.put(unsigned, 1, wrap_term(@max_unsigned))

    result = "#{:atomics.add_get(signed, 1, 1)}, #{:atomics.add_get(unsigned, 1, 1)}"

    put_state(component, :result, result)
  end
end
