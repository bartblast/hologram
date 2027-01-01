# Named the Erlang way, so the compiler takes it from its BEAM file like an OTP module. Only code
# compiled that way can pause, and a server has to wait for messages.
defmodule :hologram_global_name_server do
  @moduledoc false

  # The client's global_name_server process. OTP's would add 70 KB gzipped to a page, mostly for what
  # it does with other nodes, which the client has none of. This one only answers the calls that the
  # functions of :global still send it, with what OTP's gives on a node without others.
  #
  # The names and the locks aren't in its state. They're in ERTS.globalNames, which hand-ported
  # functions of :global use without the process (see assets/js/erlang/global.mjs). So they're still
  # there after it ends.
  #
  # The messages that only OTP's own servers send each other, like get_known, are unexpected here,
  # since no code on the client sends them. :global.get_locker/0 raises, since it takes the PID of a
  # helper process from the state of OTP's server, and there's none to return here.
  #
  # The client starts it on demand (see :hologram_kernel). The server has OTP's own.

  @behaviour :gen_server

  # Required by the behaviour, but never called, since run/0 enters the loop with the state.
  @impl :gen_server
  def init([]), do: {:ok, []}

  @impl :gen_server
  def handle_call(:disconnect, _from, state), do: {:reply, [], state}

  def handle_call(:info, _from, state), do: {:reply, state, state}

  def handle_call(:stop, _from, state), do: {:stop, :normal, :stopped, state}

  def handle_call({:sync, _nodes}, _from, state), do: {:reply, :ok, state}

  def handle_call(request, from, state) do
    log_unexpected(~c"handle_call(~tp, ~tp, _)\n", [request, from])
    {:noreply, state}
  end

  @impl :gen_server
  def handle_cast(request, state) do
    log_unexpected(~c"handle_cast(~tp, _)\n", [request])
    {:noreply, state}
  end

  @impl :gen_server
  def handle_info({:EXIT, pid, _reason}, state) when is_pid(pid), do: {:noreply, state}

  def handle_info(message, state) do
    log_unexpected(~c"handle_info(~tp, _)\n", [message])
    {:noreply, state}
  end

  @doc """
  Makes the running process, already registered as global_name_server, the server. Never returns.
  """
  @spec run() :: no_return
  def run do
    :erlang.process_flag(:trap_exit, true)

    :gen_server.enter_loop(:hologram_global_name_server, [], [], {:local, :global_name_server})
  end

  # Not Logger, whose macros would bring Elixir's logger to the page.
  defp log_unexpected(format, args) do
    prefix = ~c"The global_name_server received an unexpected message:\n"

    :logger.log(:warning, prefix ++ format, args)
  end
end
