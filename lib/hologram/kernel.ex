# Named the Erlang way, so the compiler takes it from its BEAM file like an OTP module. Only code
# compiled that way can pause, and a supervisor has to wait for messages.
defmodule :hologram_kernel do
  @moduledoc false

  # The servers the client starts on demand. The client scheduler starts one the first time something
  # asks for its name, and registers it right away, so the messages sent before it's initialized wait
  # in its mailbox (see Scheduler.lookupName()). That's why none is started with a function like
  # :supervisor.start_link/3, which registers the name itself and fails when the name is taken. Each
  # server has its own start function, so a page ships only the ones it can reach (see
  # Hologram.Compiler.Bytecode.OnDemandServers and, for elixir_config, Hologram.Compiler.CallGraph).
  #
  # kernel_sup is OTP's top supervisor of the kernel application. erl_signal_server is the event
  # manager that tells its handlers about Unix signals. It has none at first, not even OTP's
  # erl_signal_handler, since no signal reaches a browser and that handler only halts or stops the VM.
  # OTP runs it under kernel_sup, the client on its own, so a page can have it without the supervisor.
  # global_name_server answers the calls that functions of :global send it, like the one of
  # :global.sync/0. The global names and locks aren't in it (see :hologram_global_name_server). OTP runs
  # it under kernel_sup too, the client on its own.
  # elixir_config is Elixir's server that runs changes of its settings one at a time, and the functions
  # that trap signals. Elixir runs it under a supervisor of its own, the client without one.
  #
  # Only the client runs them. The server has OTP's and Elixir's own.

  @behaviour :supervisor

  # The spec of :supervisor.init/1 leaves out the action that the function returns after the state.
  @dialyzer {:nowarn_function, run: 0}

  # The strategy of OTP's kernel_sup, without the processes OTP starts under it: a browser has no use
  # for them. OTP adds the ones it starts on demand, like timer_server.
  @impl :supervisor
  def init([]) do
    {:ok, {%{strategy: :one_for_all, intensity: 0, period: 1}, []}}
  end

  @doc """
  Makes the running process, already registered as kernel_sup, the supervisor. Never returns.
  """
  @spec run() :: no_return
  def run do
    name = {:local, :kernel_sup}
    {:ok, state, action} = :supervisor.init({name, :hologram_kernel, []})

    :gen_server.enter_loop(:supervisor, [], state, name, action)
  end

  @doc """
  The first function of the elixir_config process: runs Elixir's config server as a process that
  proc_lib started from the given parent.
  """
  @spec start_elixir_config(pid) :: no_return
  def start_elixir_config(parent) do
    # The state is the one :elixir_config.init/1 gives, which does nothing else.
    args = [:elixir_config, [], [], {:local, :elixir_config}]

    :proc_lib.init_p(parent, [], :gen_server, :enter_loop, args)
  end

  @doc """
  The first function of the erl_signal_server process: runs the event manager as a process that
  proc_lib started from the given parent.
  """
  @spec start_erl_signal_server(pid) :: no_return
  def start_erl_signal_server(parent) do
    # The event manager tells its starter that it's ready. Nobody waits for that here, and a message to
    # a plain reference is dropped, so it doesn't end up in the parent's mailbox.
    starter = make_ref()
    name = {:local, :erl_signal_server}
    args = [starter, parent, name, :gen_event, [], []]

    :proc_lib.init_p(parent, [], :gen_event, :init_it, args)
  end

  @doc """
  The first function of the global_name_server process: runs the server as a process that proc_lib
  started from the given parent.
  """
  @spec start_global_name_server(pid) :: no_return
  def start_global_name_server(parent) do
    :proc_lib.init_p(parent, [], :hologram_global_name_server, :run, [])
  end

  @doc """
  The first function of the kernel_sup process: runs the supervisor as a process that proc_lib
  started from the given parent.
  """
  @spec start_kernel_sup(pid) :: no_return
  def start_kernel_sup(parent) do
    :proc_lib.init_p(parent, [], :hologram_kernel, :run, [])
  end
end
