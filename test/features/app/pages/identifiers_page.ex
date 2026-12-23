defmodule HologramFeatureTests.IdentifiersPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Hologram.Commons.TestUtils, only: [pid: 1, port: 1]
  import Kernel, except: [inspect: 1]

  route "/identifiers"

  layout HologramFeatureTests.Components.DefaultLayout

  # NEW_PID_EXT of a PID of the node a@host with the same id and serial as the local PID. a@host
  # sorts before the local node's name, so the two PIDs order by node name.
  @other_node_pid_binary <<131, 88, 119, 6, "a@host", 11::32, 222::32, 0::32>>

  # The PIDs, port and reference are made on the server in init/3 and reach the browser in the
  # page's state. The browser never decodes a binary: the binaries go back to the server, which
  # decodes them there.
  state :binaries, :any
  state :identifiers, :any
  state :large_map, :any
  state :result, :any
  state :server_sorted_pids, :any
  state :small_map, :any

  def init(_params, component, _server) do
    local_pid = pid("0.11.222")
    other_node_pid = :erlang.binary_to_term(@other_node_pid_binary)
    port = port("0.7")
    ref = make_ref()

    identifiers = [local_pid, other_node_pid, port, ref]

    small_map =
      identifiers
      |> Enum.with_index()
      |> Map.new()

    large_map =
      100..135
      |> Map.new(&{&1, &1})
      |> Map.merge(small_map)

    put_state(component,
      binaries: Enum.map(identifiers, &:erlang.term_to_binary/1),
      identifiers: identifiers,
      large_map: large_map,
      result: nil,
      server_sorted_pids: Enum.sort([local_pid, other_node_pid]),
      small_map: small_map
    )
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="sort_pids"> Sort PIDs </button>
      <button $click="get_from_small_map"> Get from small map </button>
      <button $click="get_from_large_map"> Get from large map </button>
      <button $click={command: :round_trip, params: %{binaries: @binaries, identifiers: @identifiers}}> Round trip </button>
      <button $click="read_nodes"> Read nodes </button>
      <button $click="monitor_other_node"> Monitor other node </button>
      <button $click="call_other_node"> Call other node </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:sort_pids, _params, component) do
    [local_pid, other_node_pid | _rest] = component.state.identifiers
    sorted_pids = Enum.sort([local_pid, other_node_pid])

    put_state(component, :result, sorted_pids == component.state.server_sorted_pids)
  end

  def action(:get_from_small_map, _params, component) do
    put_lookup_result(component, component.state.small_map)
  end

  def action(:get_from_large_map, _params, component) do
    put_lookup_result(component, component.state.large_map)
  end

  def action(:call_other_node, _params, component) do
    result =
      try do
        GenServer.call({:n, :a@b}, :m)
      catch
        :exit, reason -> reason
      end

    put_state(component, :result, result)
  end

  def action(:monitor_other_node, _params, component) do
    result =
      try do
        Node.monitor(:a@host, true)
      rescue
        error -> Exception.message(error)
      end

    put_state(component, :result, result)
  end

  def action(:read_nodes, _params, component) do
    [_local_pid, other_node_pid | _rest] = component.state.identifiers
    known = Node.list(:known)

    result =
      {Node.alive?(), Node.list(), List.last(known), :a@host in known, node(other_node_pid)}

    put_state(component, :result, result)
  end

  def action(:round_trip_result, params, component) do
    put_state(component, :result, params.result)
  end

  def command(:round_trip, params, server) do
    result =
      params.identifiers
      |> Enum.zip(params.binaries)
      |> Enum.map(fn {identifier, binary} -> identifier == :erlang.binary_to_term(binary) end)

    put_action(server, :round_trip_result, result: result)
  end

  defp put_lookup_result(component, map) do
    result = Enum.map(component.state.identifiers, &Map.get(map, &1))
    put_state(component, :result, result)
  end
end
