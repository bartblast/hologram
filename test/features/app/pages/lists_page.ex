defmodule HologramFeatureTests.ListsPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Kernel, except: [inspect: 1]

  route "/lists"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="keyfind_improper_list"> Keyfind on improper list </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:keyfind_improper_list, _params, component) do
    result = List.keyfind(improper_list(), wrap_term(1), wrap_term(0))

    put_state(component, :result, result)
  end

  # The improper list is what the keyfind feature checks.
  @dialyzer {:no_improper_lists, improper_list: 0}
  defp improper_list, do: wrap_term([{1, :a} | :t])
end
