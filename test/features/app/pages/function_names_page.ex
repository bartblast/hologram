defmodule HologramFeatureTests.FunctionNamesPage do
  use Hologram.Page

  alias HologramFeatureTests.FunctionNames

  route "/function-names"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="quote"> Quote </button>
      <button $click="line_break"> Line break </button>
      <button $click="trailing_backslash"> Trailing backslash </button>
      <button $click="backslash"> Backslash </button>
    </p>
    <p>
      Result: <strong id="result">{@result}</strong>
    </p>
    """
  end

  def action(:quote, _params, component) do
    put_state(component, :result, FunctionNames."a\"b"())
  end

  def action(:line_break, _params, component) do
    put_state(component, :result, FunctionNames."a\nb"())
  end

  def action(:trailing_backslash, _params, component) do
    put_state(component, :result, FunctionNames."a\\"())
  end

  # Called only through apply/3, the dynamic call that used to miss the function.
  def action(:backslash, _params, component) do
    # credo:disable-for-next-line Credo.Check.Refactor.Apply
    put_state(component, :result, apply(FunctionNames, :"a\\bc", []))
  end
end
