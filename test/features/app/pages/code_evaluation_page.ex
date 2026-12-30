defmodule HologramFeatureTests.CodeEvaluationPage do
  use Hologram.Page

  route "/code-evaluation"

  layout HologramFeatureTests.Components.DefaultLayout

  state :code, :string
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, code: "", result: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <input $change="change_code" type="text" id="code" value={@code} />
      <button $click="run"> Run </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:change_code, params, component) do
    put_state(component, :code, params.event.value)
  end

  def action(:run, _params, component) do
    result =
      try do
        Code.eval_string(component.state.code, n: 5)
      rescue
        error -> {error.__struct__, Exception.message(error)}
      end

    put_state(component, :result, result)
  end
end
