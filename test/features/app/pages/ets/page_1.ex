defmodule HologramFeatureTests.Ets.Page1 do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias Hologram.UI.Link
  alias HologramFeatureTests.Ets.Page2

  route "/ets/1"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="use_tables"> Use tables </button>
      <button $click="look_up_in_missing_table"> Look up in missing table </button>
      <button $click="create_named_table"> Create named table </button>
      <button $click="test_match_specs"> Test match specs </button>
      <button $click="test_match_spec_errors"> Test match spec errors </button>
      <Link to={Page2}>Page 2 link</Link>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:create_named_table, _params, component) do
    table = :ets.new(:feature_test_table, [:named_table])
    :ets.insert(table, {:my_key, "my value"})

    put_state(component, :result, table)
  end

  def action(:look_up_in_missing_table, _params, component) do
    put_state(component, :result, missing_table_message())
  end

  def action(:test_match_spec_errors, _params, component) do
    put_state(component, :result, test_match_spec_errors())
  end

  def action(:test_match_specs, _params, component) do
    put_state(component, :result, test_match_specs())
  end

  def action(:use_tables, _params, component) do
    put_state(component, :result, use_tables())
  end

  # Public, so that the tests can run it on the server, too.
  def missing_table_message do
    :ets.lookup(:missing_table, :my_key)
  rescue
    error -> Exception.message(error)
  end

  # Public, so that the tests can run it on the server, too.
  def test_match_spec_errors do
    # Well past the nesting limit of any server. The levels are a list, because reducing a range
    # this long overflows the stack in the browser.
    levels = :lists.seq(1, 100_000)
    deep_body = Enum.reduce(levels, :a, fn _level, acc -> {{acc}} end)

    [
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{1, {~c"abc", %{b: 2}}}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{:const, :b, :c}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [[{1}, {:const}]]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{1, {1.5, "abc", &Enum.map/2}}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [deep_body]}])
    ]
  end

  # Public, so that the tests can run it on the server, too.
  def test_match_specs do
    [
      :ets.test_ms({:a, 1, [:x]}, [{{:a, :"$1", :"$2"}, [], [:"$$"]}]),
      :ets.test_ms({:b, 1}, [{{:a, :"$1"}, [], [:"$1"]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [:"$2"]}]),
      :ets.test_ms({:a, 1, 2}, [{{:a, :"$1", :"$2"}, [], [{{:"$2", {{:b, :"$1"}}}}]}]),
      :ets.test_ms({:a, 1, 2}, [{{:a, :"$1", :"$2"}, [], [[:"$2", :b, :"$1"]]}]),
      :ets.test_ms({:a, 1, 2}, [{{:a, :"$1", :"$2"}, [], [%{:b => :"$2", :"$1" => 3}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{:const, {:"$1", {:b}}}]}])
    ]
  end

  # Public, so that the tests can run it on the server, too.
  def use_tables do
    Enum.map([:set, :ordered_set, :bag, :duplicate_bag], &use_table/1)
  end

  defp use_table(type) do
    table = :ets.new(:my_table, [type])

    :ets.insert(table, {1, :a})
    :ets.insert(table, [{1, :b}, {1.0, :c}, {1, :b}, {2, :d}])
    :ets.delete(table, 2)

    result =
      {type, :ets.lookup(table, 1), :ets.lookup(table, 1.0), :ets.lookup(table, 2)}

    :ets.delete(table)

    result
  end
end
