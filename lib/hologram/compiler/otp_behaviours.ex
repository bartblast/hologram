defmodule Hologram.Compiler.OtpBehaviours do
  @moduledoc false

  # The callbacks that OTP's behaviours call on the module that implements them. The module is only
  # known at runtime, so no code names these functions together with it. A special process, which runs
  # its own loop and hands its system messages to sys, has the ones sys calls (the :sys behaviour).
  # code_change and system_code_change are left out, since there is no code upgrade in a browser.

  @gen_server_callbacks [
    format_status: 1,
    format_status: 2,
    handle_call: 3,
    handle_cast: 2,
    handle_continue: 2,
    handle_info: 2,
    init: 1,
    terminate: 2
  ]

  # The BEAM calls it for any function its module doesn't export, so it can answer for every callback.
  @undefined_function_handler {:"$handle_undefined_function", 2}

  # What the logger calls on a formatter and on a handler. They are no servers, so no function of
  # callback_module_functions/0 takes them. logger_server calls changing_config/2 on a handler without
  # changing_config/3.
  @log_formatter_callbacks [check_config: 1, format: 2]
  @log_handler_callbacks [
    adding_handler: 1,
    changing_config: 2,
    changing_config: 3,
    filter_config: 1,
    log: 2,
    removing_handler: 1
  ]

  # The behaviours of OTP whose callbacks can be told by their names alone. The callbacks of Elixir's
  # behaviours are among these.
  @plain_behaviours [:gen_event, :gen_server, :supervisor, :supervisor_bridge]

  # The behaviours whose callbacks a module that declares none has only when it exports the given one,
  # which the behaviour requires, or an undefined function handler, which can answer for it. gen_fsm runs
  # a module without its one too, as long as nothing calls it, so a module that declares gen_fsm has its
  # callbacks either way.
  @marker_callbacks [
    gen_fsm: {:handle_sync_event, 4},
    gen_statem: {:callback_mode, 0},
    sys: {:system_continue, 3}
  ]

  # The functions of a page or a component that run on the server only.
  @server_handlers [command: 3, init: 3]

  @supervisor_callbacks [init: 1]

  @callbacks %{
    :gen_event => [
      format_status: 1,
      format_status: 2,
      handle_call: 2,
      handle_event: 2,
      handle_info: 2,
      init: 1,
      terminate: 2
    ],
    # The state functions, all of arity 2 or 3, are added in callback?/2.
    :gen_fsm => [
      format_status: 2,
      handle_event: 3,
      handle_info: 3,
      handle_sync_event: 4,
      init: 1,
      terminate: 3
    ],
    :gen_server => @gen_server_callbacks,
    # The state functions, all of arity 3, are added in callback?/2.
    :gen_statem => [
      callback_mode: 0,
      format_status: 1,
      format_status: 2,
      handle_event: 4,
      init: 1,
      terminate: 3
    ],
    :supervisor => @supervisor_callbacks,
    :supervisor_bridge => [init: 1, terminate: 2],
    :sys => [
      format_status: 2,
      system_continue: 3,
      system_get_state: 1,
      system_replace_state: 2,
      system_terminate: 4
    ],
    DynamicSupervisor => @supervisor_callbacks,
    GenServer => @gen_server_callbacks,
    Supervisor => @supervisor_callbacks
  }

  # The restart types of a child spec.
  @restarts [:permanent, :temporary, :transient]

  @callback_module_functions %{
    {:gen_event, :add_handler, 3} => {1, :handler},
    {:gen_event, :add_sup_handler, 3} => {1, :handler},
    {:gen_event, :swap_handler, 3} => {2, :new_handler},
    {:gen_event, :swap_sup_handler, 3} => {2, :new_handler},
    {:gen_fsm, :enter_loop, 4} => {0, :module},
    {:gen_fsm, :enter_loop, 5} => {0, :module},
    {:gen_fsm, :enter_loop, 6} => {0, :module},
    {:gen_fsm, :start, 3} => {0, :module},
    {:gen_fsm, :start, 4} => {1, :module},
    {:gen_fsm, :start_link, 3} => {0, :module},
    {:gen_fsm, :start_link, 4} => {1, :module},
    {:gen_server, :enter_loop, 3} => {0, :module},
    {:gen_server, :enter_loop, 4} => {0, :module},
    {:gen_server, :enter_loop, 5} => {0, :module},
    {:gen_server, :start, 3} => {0, :module},
    {:gen_server, :start, 4} => {1, :module},
    {:gen_server, :start_link, 3} => {0, :module},
    {:gen_server, :start_link, 4} => {1, :module},
    {:gen_server, :start_monitor, 3} => {0, :module},
    {:gen_server, :start_monitor, 4} => {1, :module},
    {:gen_statem, :enter_loop, 4} => {0, :module},
    {:gen_statem, :enter_loop, 5} => {0, :module},
    {:gen_statem, :enter_loop, 6} => {0, :module},
    {:gen_statem, :start, 3} => {0, :module},
    {:gen_statem, :start, 4} => {1, :module},
    {:gen_statem, :start_link, 3} => {0, :module},
    {:gen_statem, :start_link, 4} => {1, :module},
    {:gen_statem, :start_monitor, 3} => {0, :module},
    {:gen_statem, :start_monitor, 4} => {1, :module},
    {:supervisor, :start_link, 2} => {0, :module},
    {:supervisor, :start_link, 3} => {1, :module},
    {:supervisor_bridge, :start_link, 2} => {0, :module},
    {:supervisor_bridge, :start_link, 3} => {1, :module},
    {:sys, :handle_system_msg, 6} => {3, :module},
    {:sys, :handle_system_msg, 7} => {3, :module},
    {DynamicSupervisor, :start_link, 2} => {0, :module},
    {DynamicSupervisor, :start_link, 3} => {0, :module},
    {GenServer, :start, 2} => {0, :module},
    {GenServer, :start, 3} => {0, :module},
    {GenServer, :start_link, 2} => {0, :module},
    {GenServer, :start_link, 3} => {0, :module},
    {Supervisor, :start_link, 2} => {0, :module},
    {Supervisor, :start_link, 3} => {0, :module}
  }

  # The tuples that make a running server call another module, when a callback returns them or, for a
  # gen_statem, enter_loop takes them as actions. Their tags and sizes are specific enough to tell them
  # apart from other data.
  @switch_tuples %{
    {:change_callback_module, 2} => {1, :module},
    {:push_callback_module, 2} => {1, :module},
    {:swap_handler, 5} => {3, :handler},
    # The result of a gen_event's handle_call/2, which has the reply too.
    {:swap_handler, 6} => {4, :handler}
  }

  # What the argument of a function that takes a callback module or the element of a switch tuple holds:
  # the module, a gen_event handler, which is the module or a tuple of the module and an id, or the
  # {handler, args} tuple of a handler that replaces another.
  @type module_holder :: :handler | :module | :new_handler

  @doc """
  Returns the functions that take a module whose callbacks OTP then calls, each with the index of the
  argument that holds the module and what that argument is. They start a server with the module, or, for
  `:sys.handle_system_msg/6,7`, handle a system message that a special process got.
  """
  @spec callback_module_functions() :: %{mfa => {non_neg_integer, module_holder}}
  def callback_module_functions, do: @callback_module_functions

  @doc """
  Returns the functions among the given exports of a module that the OTP behaviours among the given
  behaviours of the module call, sorted. Returns an empty list for a module with no OTP behaviour.
  `$handle_undefined_function/2` is a callback of every OTP behaviour, since the BEAM calls it for the
  callbacks that the module doesn't export.

  The `command/3` and `init/3` of a page or a component are never listed, though they could be state
  functions of a `:gen_statem` or a `:gen_fsm`, because they run on the server only and their code must
  not get to the browser.
  """
  @spec callbacks([module], [{atom, arity}]) :: [{atom, arity}]
  def callbacks(behaviours, exports) do
    case Enum.filter(behaviours, &is_map_key(@callbacks, &1)) do
      [] ->
        []

      otp_behaviours ->
        exports
        |> reject_server_handlers(behaviours)
        |> Enum.filter(fn export -> Enum.any?(otp_behaviours, &callback?(&1, export)) end)
        |> Enum.sort()
    end
  end

  @doc """
  Returns the functions among the given exports of a module that the logger calls when the module is the
  formatter of a handler, sorted. The module doesn't have to declare the `:logger_formatter` behaviour.
  `$handle_undefined_function/2` is among them, as in `callbacks/2`.
  """
  @spec log_formatter_callbacks([{atom, arity}]) :: [{atom, arity}]
  def log_formatter_callbacks(exports), do: log_callbacks(exports, @log_formatter_callbacks)

  @doc """
  Returns the functions among the given exports of a module that the logger calls when the module is a
  handler, sorted. The module doesn't have to declare the `:logger_handler` behaviour.
  `$handle_undefined_function/2` is among them, as in `callbacks/2`.
  """
  @spec log_handler_callbacks([{atom, arity}]) :: [{atom, arity}]
  def log_handler_callbacks(exports), do: log_callbacks(exports, @log_handler_callbacks)

  @doc """
  Returns the values that the restart type of a child spec can have.
  """
  @spec restarts() :: [atom]
  def restarts, do: @restarts

  @doc """
  Returns the functions among the given exports of a module that OTP calls when the module is started as
  a server, a running server switches to it or it hands `:sys` a system message, sorted. The module
  doesn't have to declare its OTP behaviour, so they are the callbacks of every OTP behaviour, except
  that some are there only when the module exports a function that every module of the behaviour has to:
  the ones of `:gen_statem` with `callback_mode/0`, the ones of a special process, which `:sys` calls,
  with `system_continue/3`, and the ones of `:gen_fsm` with `handle_sync_event/4`. The ones of `:gen_fsm`
  are also there when the module declares that behaviour, since it can run without
  `handle_sync_event/4`. A module that exports `$handle_undefined_function/2` has them all, since that
  function can answer for the ones it doesn't export.

  The given behaviours are the ones the module declares. Apart from `:gen_fsm`, they only tell whether
  it's a page or a component, whose `command/3` and `init/3` are never listed (see `callbacks/2`).
  """
  @spec server_callbacks([module], [{atom, arity}]) :: [{atom, arity}]
  def server_callbacks(behaviours, exports) do
    handler? = @undefined_function_handler in exports

    marked_behaviours =
      for {behaviour, export} <- @marker_callbacks,
          handler? or export in exports or (behaviour == :gen_fsm and :gen_fsm in behaviours),
          do: behaviour

    callbacks(
      marked_behaviours ++ @plain_behaviours,
      reject_server_handlers(exports, behaviours)
    )
  end

  @doc """
  Returns the functions of a page or a component that run on the server only, as `{name, arity}` tuples.
  """
  @spec server_handlers() :: [{atom, arity}]
  def server_handlers, do: @server_handlers

  @doc """
  Returns the tuples that make a running server call the callbacks of another module, when one of its
  callbacks returns them or `:gen_statem.enter_loop/5,6` takes them, on their own or in a list of
  actions. They are given as `{tag, size}`, each with the index of the element that holds the module
  and what that element is.
  """
  @spec switch_tuples() :: %{{atom, pos_integer} => {pos_integer, module_holder}}
  def switch_tuples, do: @switch_tuples

  defp callback?(_behaviour, @undefined_function_handler), do: true

  # A gen_statem calls the function named after its current state, and the states are only known at
  # runtime, so every exported function of arity 3 counts as one. A gen_fsm does the same with arity 2,
  # for an event sent without waiting for a reply, and arity 3, for one that waits.
  defp callback?(:gen_fsm, {function, arity}) when arity in [2, 3], do: not macro?(function)

  defp callback?(:gen_statem, {function, 3}), do: not macro?(function)

  defp callback?(behaviour, export), do: export in @callbacks[behaviour]

  defp log_callbacks(exports, callbacks) do
    exports
    |> Enum.filter(&(&1 == @undefined_function_handler or &1 in callbacks))
    |> Enum.sort()
  end

  # A macro is exported too, but it isn't a function that a state can name.
  defp macro?(function) do
    function
    |> Atom.to_string()
    |> String.starts_with?("MACRO-")
  end

  defp reject_server_handlers(exports, behaviours) do
    if Hologram.Component in behaviours or Hologram.Page in behaviours,
      do: exports -- @server_handlers,
      else: exports
  end
end
