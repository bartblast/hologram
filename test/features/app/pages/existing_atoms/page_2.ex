# The names are looked up from strings. Client code must not use any of them as an atom value, since
# that would make the atom when the bundle loads, and the scenarios would silently stop testing the
# lookup of a name that client code only has in another form.
#
# The runtime-only name is one that only the runtime's own code names, for an error of its ETS
# functions.
defmodule HologramFeatureTests.ExistingAtoms.Page2 do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.ExistingAtomsFixture

  route "/existing-atoms/2"

  layout HologramFeatureTests.Components.DefaultLayout

  state :label, :any
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, label: ExistingAtomsFixture.server_label(), result: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click={:look_up, name: "existing_atoms_archived"}> Matched name </button>
      <button $click={:look_up, name: "client_label"}> Client function name </button>
      <button $click={:look_up, name: "server_label"}> Server function name </button>
      <button $click={:look_up, name: "counter_not_integer"}> Runtime-only name </button>
      <button $click={:look_up, name: "existing_atoms_unknown"}> Unknown name </button>
      <button $click={:look_up_module, name: "HologramFeatureTests.ExistingAtomsFixture"}> Module name </button>
      <button $click={:look_up_module, name: "HologramFeatureTests.ExistingAtomsUnknown"}> Unknown module name </button>
    </p>
    <p>
      Label: <strong id="label">{@label}</strong>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # The result has two lookups of the same name, so it also shows that a refused one doesn't make the
  # atom.
  def action(:look_up, params, component) do
    result = {
      found_or_refused(fn -> String.to_existing_atom(params.name) end),
      found_or_refused(fn -> decode_atom(params.name) end)
    }

    put_state(component, :result, result)
  end

  def action(:look_up_module, params, component) do
    result = {
      found_or_refused(fn -> Module.safe_concat([params.name]) end),
      found_or_refused(fn -> decode_atom("Elixir." <> params.name) end)
    }

    put_state(component, :result, result)
  end

  # Nothing triggers this action, so its code never runs. The statuses are matched on in more than one
  # clause, because the compiled code makes the atom of a lone clause when the bundle loads.
  def action(:put_label, params, component) do
    label =
      case params.status do
        :existing_atoms_archived -> "archived"
        :existing_atoms_published -> "published"
        _status -> ExistingAtomsFixture.client_label()
      end

    put_state(component, :label, label)
  end

  # Decodes the name from the external term format of an atom.
  defp decode_atom(name) do
    :erlang.binary_to_term(<<131, 119, byte_size(name), name::binary>>, [:safe])
  end

  defp found_or_refused(fun) do
    fun.()
  rescue
    ArgumentError -> :refused
  end
end
