defmodule HologramFeatureTests.PortsPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Hologram.Commons.TestUtils, only: [port: 1]
  import Kernel, except: [inspect: 1]

  route "/ports"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any
  state :server_port, :any

  def init(_params, component, _server) do
    put_state(component, result: :none, server_port: port("0.7"))
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="open_port"> Open port </button>
      <button $click="list_and_describe_ports"> List and describe ports </button>
      <button $click="send_data_to_port"> Send data to port </button>
      <button $click="describe_server_port"> Describe server port </button>
      <button $click="run_os_command"> Run OS command </button>
      <button $click="run_program_by_path"> Run program by path </button>
      <button $click="run_program_by_name"> Run program by name </button>
      <button $click="find_program"> Find program </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:describe_server_port, _params, component) do
    put_result(component, fn -> Port.info(component.state.server_port) end)
  end

  def action(:find_program, _params, component) do
    put_result(component, fn -> System.find_executable("nosuch") end)
  end

  def action(:list_and_describe_ports, _params, component) do
    put_result(component, fn -> {Port.list(), Port.info(client_port())} end)
  end

  def action(:open_port, _params, component) do
    put_result(component, fn -> Port.open({:spawn_executable, "/nosuch"}, []) end)
  end

  def action(:run_os_command, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeExec
    put_result(component, fn -> :os.cmd(~c"ls") end)
  end

  def action(:run_program_by_name, _params, component) do
    put_result(component, fn -> System.cmd("nosuch", []) end)
  end

  def action(:run_program_by_path, _params, component) do
    put_result(component, fn -> System.cmd("/nosuch", []) end)
  end

  def action(:send_data_to_port, _params, component) do
    put_result(component, fn -> Port.command(client_port(), "x") end)
  end

  defp client_port do
    :erlang.list_to_port(~c"#Port<0.7>")
  end

  defp put_result(component, fun) do
    result =
      try do
        fun.()
      rescue
        error -> Exception.message(error)
      end

    put_state(component, :result, result)
  end
end
