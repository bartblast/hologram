defmodule HologramFeatureTests.ApplicationEnvPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/application-env"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, :none)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="put_env"> Put env </button>
      <button $click="get_env"> Get env </button>
      <button $click="delete_env"> Delete env </button>
      <button $click="get_all_env"> Get all env </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:put_env, _params, component) do
    :ok = Application.put_env(:hologram_feature_tests, :fixture_1, "a")
    :ok = Application.put_env(:hologram_feature_tests, :fixture_2, %{b: 2})

    put_state(component, :result, :env_put)
  end

  def action(:get_env, _params, component) do
    result =
      {Application.get_env(:hologram_feature_tests, :fixture_1),
       Application.get_env(:hologram_feature_tests, :fixture_2)}

    put_state(component, :result, result)
  end

  def action(:delete_env, _params, component) do
    :ok = Application.delete_env(:hologram_feature_tests, :fixture_1)

    put_state(component, :result, :env_deleted)
  end

  def action(:get_all_env, _params, component) do
    result =
      :hologram_feature_tests
      |> Application.get_all_env()
      |> Enum.sort()

    put_state(component, :result, result)
  end
end
