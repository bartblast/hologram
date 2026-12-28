defmodule HologramFeatureTests.ModuleInfoPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.InfoFunctionFixture
  alias HologramFeatureTests.ModuleInfoFixture
  alias HologramFeatureTests.UnnamedModuleInfoFixture

  route "/module-info"

  layout HologramFeatureTests.Components.DefaultLayout

  state :module, :any
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, module: UnnamedModuleInfoFixture, result: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="read_info"> Read info </button>
      <button $click="read_attributes"> Read attributes </button>
      <button $click="read_compile"> Read compile </button>
      <button $click="read_exports"> Read exports </button>
      <button $click="read_md5"> Read md5 </button>
      <button $click="call_info_function"> Call __info__/1 </button>
      <button $click="read_unknown_item"> Read unknown item </button>
      <button $click="read_unnamed_arity_0"> Unnamed module, arity 0 </button>
      <button $click="read_unnamed_arity_1"> Unnamed module, arity 1 </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:call_info_function, _params, component) do
    put_state(component, :result, InfoFunctionFixture.__info__(:md5))
  end

  def action(:read_attributes, _params, component) do
    put_state(component, :result, ModuleInfoFixture.module_info(:attributes))
  end

  def action(:read_compile, _params, component) do
    put_state(component, :result, ModuleInfoFixture.module_info(:compile))
  end

  def action(:read_exports, _params, component) do
    put_state(component, :result, exports_result())
  end

  def action(:read_info, _params, component) do
    put_state(component, :result, info_result())
  end

  def action(:read_md5, _params, component) do
    put_state(component, :result, ModuleInfoFixture.module_info(:md5))
  end

  def action(:read_unknown_item, _params, component) do
    put_state(component, :result, unknown_item_result())
  end

  def action(:read_unnamed_arity_0, _params, component) do
    module = component.state.module

    put_state(component, :result, {UnnamedModuleInfoFixture.value(), module.module_info()})
  end

  def action(:read_unnamed_arity_1, _params, component) do
    module = component.state.module

    put_state(component, :result, {UnnamedModuleInfoFixture.value(), module.module_info(:md5)})
  end

  # The order of the exports isn't defined, so they are sorted, here and in info_result/0.
  def exports_result do
    :exports
    |> ModuleInfoFixture.module_info()
    |> Enum.sort()
  end

  def info_result do
    Keyword.update!(ModuleInfoFixture.module_info(), :exports, &Enum.sort/1)
  end

  def unknown_item_result do
    :unknown
    |> wrap_term()
    |> ModuleInfoFixture.module_info()
  rescue
    error in ArgumentError -> {:rescued, error.message}
  end
end
