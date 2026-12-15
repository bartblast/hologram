defmodule HologramFeatureTests.NativeRecordsPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/native-records"

  layout HologramFeatureTests.Components.DefaultLayout

  state :equal, :any
  state :record, :any
  state :returned_record, :any

  def init(_params, component, _server) do
    component
    |> put_state(:record, point())
    |> put_state(:equal, nil)
    |> put_state(:returned_record, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="send_record"> Send record </button>
    </p>
    <p>
      Record: <strong id="record"><code>{inspect(@record)}</code></strong>
    </p>
    <p>
      Equal: <strong id="equal"><code>{inspect(@equal)}</code></strong>
    </p>
    <p>
      Returned record: <strong id="returned_record"><code>{inspect(@returned_record)}</code></strong>
    </p>
    """
  end

  def action(:send_record, _params, component) do
    put_command(component, :check_record, record: component.state.record)
  end

  def action(:record_checked, params, component) do
    component
    |> put_state(:equal, params.equal)
    |> put_state(:returned_record, params.record)
  end

  def command(:check_record, params, server) do
    put_action(server, :record_checked, equal: params.record === point(), record: params.record)
  end

  # The fields aren't in alphabetical order, so a transport that sorts them shows up.
  defp point do
    :records.create(:hologram_feature_tests, :point, [y: "b", x: 1], %{is_exported: true})
  end
end
