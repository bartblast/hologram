defmodule HologramFeatureTests.OsPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/os"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, :none)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="get_missing_env_var"> Get missing env var </button>
      <button $click="put_and_get_env_var"> Put and get env var </button>
      <button $click="delete_env_var"> Delete env var </button>
      <button $click="get_pid"> Get pid </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:get_missing_env_var, _params, component) do
    result = System.get_env("HOLOGRAM_FEATURE_TESTS_MISSING")

    put_state(component, :result, result)
  end

  def action(:put_and_get_env_var, _params, component) do
    System.put_env("HOLOGRAM_FEATURE_TESTS_VAR", "łb")
    result = System.get_env("HOLOGRAM_FEATURE_TESTS_VAR")

    put_state(component, :result, result)
  end

  def action(:delete_env_var, _params, component) do
    System.put_env("HOLOGRAM_FEATURE_TESTS_DELETED", "a")
    System.delete_env("HOLOGRAM_FEATURE_TESTS_DELETED")
    result = System.get_env("HOLOGRAM_FEATURE_TESTS_DELETED")

    put_state(component, :result, result)
  end

  def action(:get_pid, _params, component) do
    put_state(component, :result, System.pid())
  end
end
