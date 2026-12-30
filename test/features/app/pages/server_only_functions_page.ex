defmodule HologramFeatureTests.ServerOnlyFunctionsPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/server-only-functions"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="connect_in_browser"> Connect in browser </button>
      <button $click={command: :connect_on_server}> Connect on server </button>
      <button $click="rescue_connect_error"> Rescue connect error </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:connect_in_browser, _params, component) do
    result = :gen_tcp.connect(~c"localhost", 80, [])

    put_state(component, :result, result)
  end

  def action(:rescue_connect_error, _params, component) do
    result =
      try do
        :gen_tcp.connect(~c"localhost", 80, [])
      rescue
        error in UndefinedFunctionError -> {:rescued, Exception.message(error)}
      end

    put_state(component, :result, result)
  end

  def action(:show_result, params, component) do
    put_state(component, :result, params.result)
  end

  def command(:connect_on_server, _params, server) do
    put_action(server, :show_result, result: send_over_tcp("hello"))
  end

  # Sends the given text through a connection to a socket opened here, so the command needs no
  # other server to run.
  defp send_over_tcp(text) do
    loopback = {127, 0, 0, 1}

    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: loopback])
    {:ok, port} = :inet.port(listener)
    {:ok, client} = :gen_tcp.connect(loopback, port, [:binary, active: false])
    {:ok, connection} = :gen_tcp.accept(listener, 5_000)

    :ok = :gen_tcp.send(client, text)
    {:ok, received} = :gen_tcp.recv(connection, byte_size(text), 5_000)

    Enum.each([client, connection, listener], &:gen_tcp.close/1)

    {:received, received}
  end
end
