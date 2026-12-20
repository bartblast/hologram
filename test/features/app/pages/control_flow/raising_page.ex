defmodule HologramFeatureTests.ControlFlow.RaisingPage do
  use Hologram.Page

  alias HologramFeatureTests.CustomExceptionFixture

  route "/control-flow/raising"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <p>
      <button $click="exit_reason"> Exit </button>
      <button $click="raise_module"> Raise Module </button>
      <button $click="raise_module_var_with_message"> Raise Variable Module With Message </button>
      <button $click="raise_custom_module_var_with_opts"> Raise Variable Custom Module With Opts </button>
      <button $click="raise_custom_module_var"> Raise Variable Custom Module Without Opts </button>
      <button $click="raise_string"> Raise String </button>
      <button $click="throw_value"> Throw </button>
    </p>
    """
  end

  def action(:exit_reason, _params, _component) do
    exit("my reason")
  end

  def action(:raise_module, _params, _component) do
    raise RuntimeError, "my message"
  end

  def action(:raise_module_var_with_message, _params, _component) do
    kind = Version.InvalidVersionError
    raise kind, "abc"
  end

  def action(:raise_custom_module_var_with_opts, _params, _component) do
    kind = CustomExceptionFixture
    raise kind, detail: "my detail"
  end

  def action(:raise_custom_module_var, _params, _component) do
    kind = CustomExceptionFixture
    raise kind
  end

  def action(:raise_string, _params, _component) do
    raise "my string"
  end

  def action(:throw_value, _params, _component) do
    throw("my value")
  end
end
