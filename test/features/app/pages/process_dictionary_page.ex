defmodule HologramFeatureTests.ProcessDictionaryPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/process-dictionary"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, :none)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="put_and_get"> Put and get </button>
      <button $click="get_with_default"> Read missing key </button>
      <button $click="put_value"> Store value </button>
      <button $click="get_value"> Read value </button>
      <button $click="delete_value"> Delete value </button>
      <button $click="list_entries"> List entries </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:delete_value, _params, component) do
    Process.put(:my_key, "my_value")

    put_state(component, :result, {:deleted, Process.delete(:my_key), Process.get(:my_key)})
  end

  def action(:get_value, _params, component) do
    put_state(component, :result, {:read, Process.get(:my_key)})
  end

  def action(:get_with_default, _params, component) do
    result = {Process.get(:missing_key), Process.get(:missing_key, :my_default)}

    put_state(component, :result, result)
  end

  def action(:list_entries, _params, component) do
    Process.put(:key_1, "value_1")
    Process.put(:key_2, "value_2")

    # The order of the dictionary's entries is not defined.
    result = {Enum.sort(Process.get_keys()), Enum.sort(Process.get())}

    put_state(component, :result, result)
  end

  def action(:put_and_get, _params, component) do
    previous_value_1 = Process.put(:my_key, 1)
    previous_value_2 = Process.put(:my_key, 2)

    put_state(component, :result, {previous_value_1, previous_value_2, Process.get(:my_key)})
  end

  def action(:put_value, _params, component) do
    put_state(component, :result, {:stored, Process.put(:my_key, "my_value")})
  end
end
