defmodule HologramFeatureTests.JavaScriptInterop.NativeValuesPage do
  use Hologram.Page
  use Hologram.JS

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  js_import from: "./calculator.mjs", as: :Calculator

  route "/js-interop/native-values"

  layout HologramFeatureTests.Components.DefaultLayout

  state :calculator, :any
  state :command_status, :atom
  state :element, :any
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, calculator: nil, command_status: nil, element: nil, result: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="add_element"> Add element </button>
    </p>
    <p>
      <button $click="measure_element"> Measure element </button>
    </p>
    <p>
      <button $click="remove_element"> Remove element </button>
    </p>
    <p>
      <button $click="store_calculator"> Store calculator </button>
    </p>
    <p>
      <button $click="use_stored_calculator"> Use stored calculator </button>
    </p>
    <p>
      <button $click="send_calculator"> Send calculator </button>
    </p>
    <p>
      <button $click="compare_elements"> Compare elements </button>
    </p>
    <p>
      <button $click="store_element"> Store element </button>
    </p>
    <p>
      <button $click="compare_stored_element"> Compare stored element </button>
    </p>
    <p>
      <input type="text" id="input_1" />
      <input type="text" id="input_2" />
    </p>
    <p>
      Command status: <strong id="command_status"><code>{inspect(@command_status)}</code></strong>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    <div id="js_managed"></div>
    """
  end

  # Only a WeakRef to the element is kept, so nothing but the DOM and the native values Hologram
  # makes for it can hold the element.
  def action(:add_element, _params, component) do
    ~JS"""
    const element = document.createElement('div');
    element.id = 'measured';
    element.style.width = '123px';
    document.getElementById('js_managed').appendChild(element);
    globalThis.measuredElementRef = new WeakRef(element);
    """

    put_state(component, :result, :added)
  end

  def action(:compare_elements, _params, component) do
    element = JS.call(:document, :getElementById, ["input_1"])
    JS.call(element, :focus, [])

    same_element = JS.get(:document, :activeElement)
    other_element = JS.call(:document, :getElementById, ["input_2"])

    result = [
      same: compare(element, same_element),
      other: compare(element, other_element),
      uniq_count: length(Enum.uniq([element, same_element, other_element]))
    ]

    put_state(component, :result, result)
  end

  def action(:compare_stored_element, _params, component) do
    same_element = JS.call(:document, :getElementById, ["input_1"])
    other_element = JS.call(:document, :getElementById, ["input_2"])

    result = {component.state.element == same_element, component.state.element == other_element}

    put_state(component, :result, result)
  end

  def action(:measure_element, _params, component) do
    element = JS.call(:document, :getElementById, ["measured"])
    rect = JS.call(element, :getBoundingClientRect, [])

    put_state(component, :result, JS.get(rect, :width))
  end

  def action(:remove_element, _params, component) do
    ~JS"""
    document.getElementById('measured').remove();
    """

    put_state(component, :result, :removed)
  end

  def action(:send_calculator, _params, component) do
    calculator = JS.new(:Calculator, [20])

    component
    |> put_state(:command_status, :sent)
    |> put_command(:return_calculator, calculator: calculator)
  end

  def action(:store_calculator, _params, component) do
    put_state(component, calculator: JS.new(:Calculator, [10]), result: :stored)
  end

  def action(:store_element, _params, component) do
    element = JS.call(:document, :getElementById, ["input_1"])

    put_state(component, element: element, result: :stored)
  end

  def action(:use_returned_calculator, params, component) do
    put_state(component,
      command_status: :replied,
      result: JS.call(params.calculator, :add, [5])
    )
  end

  def action(:use_stored_calculator, _params, component) do
    put_state(component, :result, JS.call(component.state.calculator, :add, [5]))
  end

  # Gives the test time to collect garbage while the request is out.
  def command(:return_calculator, params, server) do
    Process.sleep(2_000)

    put_action(server, :use_returned_calculator, calculator: params.calculator)
  end

  # Each way of comparing goes in the result on its own, in this order: ==, ===, a pinned match,
  # in and a map lookup.
  defp compare(value_1, value_2) do
    {
      value_1 == value_2,
      value_1 === value_2,
      match?(^value_1, value_2),
      value_2 in [value_1],
      Map.has_key?(%{value_1 => true}, value_2)
    }
  end
end
