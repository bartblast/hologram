# Named the Erlang way, so the compiler takes it from its BEAM file like an OTP module. Only code
# compiled that way can pause, and a supervisor has to wait for messages.
defmodule :hologram_kernel do
  @moduledoc false

  # The servers the client starts on demand. The client scheduler starts one the first time something
  # asks for its name, and registers it right away, so the messages sent before it's initialized wait
  # in its mailbox (see Scheduler.lookupName()). That's why none is started with a function like
  # :supervisor.start_link/3, which registers the name itself and fails when the name is taken. Each
  # server has its own start function, so a page ships only the ones it can reach (see
  # Hologram.Compiler.Bytecode.OnDemandServers and, for elixir_config, hologram_log_events and
  # logger, Hologram.Compiler.CallGraph).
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
  # logger is OTP's server that changes the settings of the log. Logging reads them from a table without
  # it. On the BEAM it starts with the node, under no supervisor.
  # hologram_log_events isn't on the BEAM. It runs the log's filters and handlers for the events logged
  # in code that can't wait (see :hologram_logger).
  #
  # Each server is its own parent, as OTP makes a process that is started without a link. A server of
  # OTP's ends when its parent sends it an exit signal, even a normal one, so no process of the page can
  # be the parent. Two things differ from the BEAM: $ancestors has the server itself instead of its
  # supervisor, and a server that traps exits ends when it sends itself an exit signal, which doesn't
  # end it there. The scheduler makes all of them but elixir_config trap exits before they first run, so
  # an exit signal sent before that doesn't end them either.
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
  proc_lib started, with itself as its parent.
  """
  @spec start_elixir_config() :: no_return
  def start_elixir_config do
    # The state is the one :elixir_config.init/1 gives, which does nothing else.
    args = [:elixir_config, [], [], {:local, :elixir_config}]

    :proc_lib.init_p(self(), [], :gen_server, :enter_loop, args)
  end

  @doc """
  The first function of the erl_signal_server process: runs the event manager as a process that
  proc_lib started, with itself as its parent.
  """
  @spec start_erl_signal_server() :: no_return
  def start_erl_signal_server do
    # The event manager tells its starter that it's ready. Nobody waits for that here, and a message to
    # a plain reference is dropped, so it doesn't end up in the server's own mailbox.
    starter = make_ref()
    name = {:local, :erl_signal_server}
    args = [starter, self(), name, :gen_event, [], []]

    :proc_lib.init_p(self(), [], :gen_event, :init_it, args)
  end

  @doc """
  The first function of the global_name_server process: runs the server as a process that proc_lib
  started, with itself as its parent.
  """
  @spec start_global_name_server() :: no_return
  def start_global_name_server do
    :proc_lib.init_p(self(), [], :hologram_global_name_server, :run, [])
  end

  @doc """
  The first function of the kernel_sup process: runs the supervisor as a process that proc_lib
  started, with itself as its parent.
  """
  @spec start_kernel_sup() :: no_return
  def start_kernel_sup do
    :proc_lib.init_p(self(), [], :hologram_kernel, :run, [])
  end

  @doc """
  The first function of the hologram_log_events process: runs its loop as a process that proc_lib started,
  with itself as its parent.
  """
  @spec start_log_events() :: no_return
  def start_log_events do
    :proc_lib.init_p(self(), [], :hologram_logger, :run_events, [])
  end

  @doc """
  The first function of the logger process: runs the server of OTP's logger as a process that proc_lib
  started, with itself as its parent.
  """
  @spec start_logger() :: no_return
  def start_logger do
    # This and the state are what :logger_server.init/1 gives, which also makes the table with the
    # settings. Here the table is there before the server, and keeps them when the server ends. The
    # scheduler has set the trap_exit flag. With the mark, a function of :logger that runs in the server
    # returns an error instead of calling it, which would never return.
    Process.put(:"$logger_cb_process", true)
    state = {:state, :ets.whereis(:logger), :undefined, :queue.new(), :undefined}
    args = [:logger_server, [], state, {:local, :logger}]

    :proc_lib.init_p(self(), [], :gen_server, :enter_loop, args)
  end
end
