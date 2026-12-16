defmodule HologramFeatureTests.FunctionComparisonPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/function-comparison"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="function_less_than_capture"> Function less than capture </button>
      <button $click="sort_functions"> Sort functions </button>
      <button $click="capture_less_than_capture"> Capture less than capture </button>
      <button $click="max_of_two_functions"> Max of two functions </button>
      <button $click="sort_two_closures_the_same_way"> Sort two closures the same way </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:function_less_than_capture, _params, component) do
    put_result(component, wrap_term(fn x -> x end) < wrap_term(&:lists.reverse/1))
  end

  def action(:sort_functions, _params, component) do
    f = wrap_term(fn x -> x end)
    g = wrap_term(&:lists.reverse/1)

    put_result(component, Enum.sort([g, f]) == [f, g])
  end

  def action(:capture_less_than_capture, _params, component) do
    put_result(component, wrap_term(&Enum.map/2) < wrap_term(&:lists.map/2))
  end

  def action(:max_of_two_functions, _params, component) do
    f = wrap_term(fn x -> x end)
    g = wrap_term(&:lists.reverse/1)

    put_result(component, max(f, g) == g)
  end

  def action(:sort_two_closures_the_same_way, _params, component) do
    f1 = wrap_term(fn x -> x end)
    f2 = wrap_term(fn x -> x * 2 end)

    put_result(component, Enum.sort([f1, f2]) == Enum.sort([f2, f1]))
  end

  defp put_result(component, result) do
    put_state(component, :result, inspect(result))
  end
end
