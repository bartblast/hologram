defmodule HologramFeatureTests.FunctionComparisonPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  alias Hologram.UI.Link
  alias HologramFeatureTests.EmptyPage

  route "/function-comparison"

  layout HologramFeatureTests.Components.DefaultLayout

  # Enough functions that, without new numbers for the ones restored from a snapshot, the numbers the
  # restored ones got in the earlier page load overlap the numbers of the ones made after it.
  @fun_count 100

  state :funs, :any
  state :result, :string

  def init(_params, component, _server) do
    put_state(component, funs: [], result: nil)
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
      <button $click="put_functions"> Put functions </button>
      <button $click="compare_with_new_functions"> Compare with new functions </button>
      <Link to={EmptyPage}>Empty page link</Link>
    </p>
    <p>
      Functions: <strong id="fun-count">{length(@funs)}</strong>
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

  def action(:put_functions, _params, component) do
    put_state(component, :funs, make_funs())
  end

  def action(:compare_with_new_functions, _params, component) do
    old_funs = component.state.funs
    new_funs = make_funs()

    distinct_keys? = map_size(Map.new(old_funs ++ new_funs, &{&1, true})) == 2 * @fun_count

    ordered? =
      Enum.all?(new_funs, fn new_fun ->
        Enum.all?(old_funs, fn old_fun -> old_fun < new_fun or old_fun > new_fun end)
      end)

    put_result(component, distinct_keys? and ordered?)
  end

  defp make_funs do
    for i <- 1..@fun_count, do: wrap_term(fn x -> x + i end)
  end

  defp put_result(component, result) do
    put_state(component, :result, inspect(result))
  end
end
