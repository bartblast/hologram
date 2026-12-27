defmodule HologramFeatureTests.CountersPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  @max_signed 0x7FFFFFFFFFFFFFFF

  @min_signed -0x8000000000000000

  route "/counters"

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
    :counters.add(array, wrap_term(2), wrap_term(5))

    put_state(component, :result, "#{:counters.get(array, 1)}, #{:counters.get(array, 2)}")
  end

  def action(:create_array, _params, component) do
    array =
      2
      |> wrap_term()
      |> :counters.new([:write_concurrency])

    :counters.put(array, wrap_term(2), wrap_term(10))

    put_state(component, array: array, result: "created")
  end

  def action(:index_out_of_range, _params, component) do
    array =
      2
      |> wrap_term()
      |> :counters.new([:write_concurrency])

    result =
      try do
        :counters.get(array, wrap_term(3))
      rescue
        error -> Exception.message(error)
      end

    put_state(component, :result, result)
  end

  def action(:wrap_at_64_bits, _params, component) do
    array =
      2
      |> wrap_term()
      |> :counters.new([:write_concurrency])

    :counters.put(array, 1, wrap_term(@max_signed))
    :counters.add(array, 1, 1)

    :counters.put(array, 2, wrap_term(@min_signed))
    :counters.sub(array, 2, 1)

    put_state(component, :result, "#{:counters.get(array, 1)}, #{:counters.get(array, 2)}")
  end
end
