defmodule Hologram.Compiler.OtpBehavioursTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Compiler.OtpBehaviours

  # Every callback of the table, along with code_change and functions that no behaviour calls.
  @exports [
    __info__: 1,
    callback_mode: 0,
    child_spec: 1,
    code_change: 3,
    code_change: 4,
    format_status: 1,
    format_status: 2,
    handle_call: 2,
    handle_call: 3,
    handle_cast: 2,
    handle_continue: 2,
    handle_event: 2,
    handle_event: 4,
    handle_info: 2,
    init: 1,
    init: 2,
    start_link: 1,
    terminate: 2,
    terminate: 3
  ]

  describe "callback_module_functions/0" do
    test "lists functions that exist, each with the index of one of its arguments" do
      for {{module, function, arity} = mfa, {index, _kind}} <- callback_module_functions() do
        Code.ensure_loaded!(module)
        assert {mfa, function_exported?(module, function, arity)} == {mfa, true}
        assert index in 0..(arity - 1)
      end
    end

    # One with a new arity has to join the table.
    test "lists every arity of a function that takes a module" do
      functions =
        callback_module_functions()
        |> Map.keys()
        |> Enum.group_by(fn {module, name, _arity} -> {module, name} end, &elem(&1, 2))

      # These take options and no module.
      no_module = [{Supervisor, :start_link, 1}, {DynamicSupervisor, :start_link, 1}]

      for {{module, name}, arities} <- functions do
        exported =
          for {^name, arity} <- module.module_info(:exports),
              {module, name, arity} not in no_module,
              do: arity

        assert {module, name, Enum.sort(exported)} == {module, name, Enum.sort(arities)}
      end
    end
  end

  describe "callbacks/2" do
    test "GenServer and :gen_server" do
      expected = [
        format_status: 1,
        format_status: 2,
        handle_call: 3,
        handle_cast: 2,
        handle_continue: 2,
        handle_info: 2,
        init: 1,
        terminate: 2
      ]

      assert callbacks([GenServer], @exports) == expected
      assert callbacks([:gen_server], @exports) == expected
    end

    test "Supervisor, DynamicSupervisor and :supervisor" do
      assert callbacks([Supervisor], @exports) == [init: 1]
      assert callbacks([DynamicSupervisor], @exports) == [init: 1]
      assert callbacks([:supervisor], @exports) == [init: 1]
    end

    test ":supervisor_bridge" do
      assert callbacks([:supervisor_bridge], @exports) == [init: 1, terminate: 2]
    end

    test ":gen_event" do
      assert callbacks([:gen_event], @exports) == [
               format_status: 1,
               format_status: 2,
               handle_call: 2,
               handle_event: 2,
               handle_info: 2,
               init: 1,
               terminate: 2
             ]
    end

    test ":gen_statem" do
      exports = [
        callback_mode: 0,
        code_change: 4,
        format_status: 1,
        format_status: 2,
        handle_event: 4,
        init: 1,
        start_link: 1,
        terminate: 3
      ]

      assert callbacks([:gen_statem], exports) == [
               callback_mode: 0,
               format_status: 1,
               format_status: 2,
               handle_event: 4,
               init: 1,
               terminate: 3
             ]
    end

    test ":gen_fsm" do
      exports = [
        code_change: 4,
        format_status: 2,
        handle_event: 3,
        handle_info: 3,
        handle_sync_event: 4,
        init: 1,
        start_link: 0,
        terminate: 3
      ]

      assert callbacks([:gen_fsm], exports) == exports -- [code_change: 4, start_link: 0]
    end

    test ":sys" do
      exports = [
        format_status: 1,
        format_status: 2,
        init: 1,
        system_code_change: 4,
        system_continue: 3,
        system_get_state: 1,
        system_replace_state: 2,
        system_terminate: 4
      ]

      assert callbacks([:sys], exports) == [
               format_status: 2,
               system_continue: 3,
               system_get_state: 1,
               system_replace_state: 2,
               system_terminate: 4
             ]
    end

    test "every exported function of arity 3 is a state function of a :gen_statem module" do
      exports = [open: 3, closed: 3, closed: 2, init: 1]

      assert callbacks([:gen_statem], exports) == [closed: 3, init: 1, open: 3]
      assert callbacks([GenServer], exports) == [init: 1]
    end

    test "every exported function of arity 2 or 3 is a state function of a :gen_fsm module" do
      exports = [closed: 1, closed: 2, closed: 3, closed: 4, init: 1, open: 2]

      assert callbacks([:gen_fsm], exports) == [closed: 2, closed: 3, init: 1, open: 2]
    end

    test "macro is not a state function" do
      assert callbacks([:gen_statem], init: 1, "MACRO-my_macro": 3) == [init: 1]

      assert callbacks([:gen_fsm], init: 1, "MACRO-my_macro": 2, "MACRO-my_macro": 3) ==
               [init: 1]
    end

    test "server handler of a page or a component is not a state function" do
      exports = [command: 3, init: 1, init: 3, open: 3]

      assert callbacks([Hologram.Page, :gen_statem], exports) == [init: 1, open: 3]
      assert callbacks([:gen_statem, Hologram.Component], exports) == [init: 1, open: 3]
      assert callbacks([:gen_statem], exports) == exports

      assert callbacks([Hologram.Page, :gen_fsm], exports) == [init: 1, open: 3]
      assert callbacks([:gen_fsm], exports) == exports
    end

    test "callback that isn't exported is left out" do
      assert callbacks([GenServer], init: 1, start_link: 1) == [init: 1]
    end

    test "sorts the callbacks" do
      assert callbacks([GenServer], terminate: 2, init: 1, handle_call: 3) ==
               [handle_call: 3, init: 1, terminate: 2]
    end

    test "two OTP behaviours" do
      assert callbacks([:supervisor_bridge, :gen_event], @exports) ==
               callbacks([:gen_event], @exports)

      assert callbacks([Supervisor, :gen_statem], open: 3, init: 1, handle_call: 2) ==
               [init: 1, open: 3]
    end

    test "OTP behaviour next to another behaviour" do
      assert callbacks([Access, Supervisor], @exports) == [init: 1]
    end

    test "undefined function handler is a callback of every OTP behaviour" do
      handler = {:"$handle_undefined_function", 2}

      behaviours = [
        :gen_event,
        :gen_fsm,
        :gen_server,
        :gen_statem,
        :supervisor,
        :supervisor_bridge,
        :sys,
        DynamicSupervisor,
        GenServer,
        Supervisor
      ]

      for behaviour <- behaviours do
        assert {behaviour, callbacks([behaviour], [handler, {:start_link, 0}])} ==
                 {behaviour, [handler]}
      end

      assert callbacks([GenServer], "$handle_undefined_function": 1) == []
      assert callbacks([Access], [handler]) == []
    end

    test "no OTP behaviour" do
      assert callbacks([], @exports) == []
      assert callbacks([Access, Hologram.Component], @exports) == []
    end
  end

  describe "log_formatter_callbacks/1" do
    test "functions of a formatter" do
      exports = [format: 1, format: 2, check_config: 1, check_config: 2, log: 2]
      assert log_formatter_callbacks(exports) == [check_config: 1, format: 2]
    end

    test "undefined function handler" do
      handler = {:"$handle_undefined_function", 2}
      assert log_formatter_callbacks([handler, run: 0]) == [handler]
    end

    test "no callbacks" do
      assert log_formatter_callbacks([]) == []
      assert log_formatter_callbacks(run: 0) == []
    end
  end

  describe "log_handler_callbacks/1" do
    test "functions of a handler" do
      callbacks = [
        adding_handler: 1,
        changing_config: 2,
        changing_config: 3,
        filter_config: 1,
        log: 2,
        removing_handler: 1
      ]

      exports = Enum.reverse(callbacks, format: 2, log: 1, log: 3, start_link: 0)

      assert log_handler_callbacks(exports) == callbacks
    end

    test "undefined function handler" do
      handler = {:"$handle_undefined_function", 2}
      assert log_handler_callbacks([handler, log: 2, run: 0]) == [handler, log: 2]
    end

    test "no callbacks" do
      assert log_handler_callbacks([]) == []
      assert log_handler_callbacks(run: 0) == []
    end
  end

  test "restarts/0" do
    assert restarts() == [:permanent, :temporary, :transient]
  end

  describe "server_callbacks/2" do
    test "callbacks of :gen_event" do
      exports = [
        add: 1,
        format_status: 1,
        format_status: 2,
        handle_call: 2,
        handle_event: 2,
        handle_info: 2,
        init: 1,
        terminate: 2
      ]

      assert server_callbacks([], exports) == exports -- [add: 1]
    end

    test "callbacks of :gen_server" do
      exports = [
        code_change: 3,
        format_status: 1,
        format_status: 2,
        handle_call: 3,
        handle_cast: 2,
        handle_continue: 2,
        handle_info: 2,
        init: 1,
        start_link: 0,
        terminate: 2
      ]

      assert server_callbacks([], exports) == exports -- [code_change: 3, start_link: 0]
    end

    test "callbacks of :supervisor" do
      assert server_callbacks([], init: 1, start_link: 1) == [init: 1]
    end

    test "callbacks of :supervisor_bridge" do
      assert server_callbacks([], init: 1, start_link: 1, terminate: 2) == [init: 1, terminate: 2]
    end

    test "callbacks of :gen_statem, when callback_mode/0 is exported" do
      exports = [
        callback_mode: 0,
        closed: 3,
        handle_event: 4,
        init: 1,
        open: 3,
        start_link: 1,
        terminate: 3
      ]

      assert server_callbacks([], exports) == exports -- [start_link: 1]
    end

    test "no callbacks of :gen_statem, when callback_mode/0 isn't exported" do
      assert server_callbacks([],
               callback_mode: 1,
               handle_event: 4,
               init: 1,
               open: 3,
               terminate: 3
             ) ==
               [init: 1]
    end

    test "callbacks of :gen_fsm, when handle_sync_event/4 is exported" do
      exports = [
        closed: 2,
        code_change: 4,
        format_status: 2,
        handle_event: 3,
        handle_info: 3,
        handle_sync_event: 4,
        init: 1,
        open: 3,
        start_link: 1,
        terminate: 3
      ]

      assert server_callbacks([], exports) == exports -- [code_change: 4, start_link: 1]
    end

    # The shape of oc_fsm, a module of OTP's gen_fsm_SUITE.
    test "callbacks of :gen_fsm, when only the behaviour is declared" do
      exports = [handle_event: 3, handle_info: 3, idle: 2, init: 1, start: 0, terminate: 3]

      assert server_callbacks([:gen_fsm], exports) == exports -- [start: 0]
    end

    test "no callbacks of :gen_fsm, when it's not declared and handle_sync_event/4 isn't exported" do
      assert server_callbacks([],
               handle_event: 3,
               handle_sync_event: 3,
               idle: 2,
               init: 1,
               terminate: 3
             ) == [init: 1]
    end

    test "callbacks of a special process, when system_continue/3 is exported" do
      exports = [
        format_status: 2,
        start_link: 1,
        system_code_change: 4,
        system_continue: 3,
        system_get_state: 1,
        system_replace_state: 2,
        system_terminate: 4
      ]

      assert server_callbacks([], exports) == exports -- [start_link: 1, system_code_change: 4]
    end

    test "no callbacks of a special process, when system_continue/3 isn't exported" do
      assert server_callbacks([],
               init: 1,
               system_continue: 2,
               system_get_state: 1,
               system_replace_state: 2,
               system_terminate: 4
             ) == [init: 1]
    end

    # The first one has the shape of format_status_statem, a module of OTP's gen_statem_SUITE.
    test "callbacks of every OTP behaviour, when an undefined function handler is exported" do
      handler = {:"$handle_undefined_function", 2}

      assert server_callbacks([], [handler, format_status: 1, start_link: 1, terminate: 3]) ==
               [handler, format_status: 1, terminate: 3]

      # A state function of a gen_fsm
      assert server_callbacks([], [handler, idle: 2, start_link: 1]) == [handler, idle: 2]

      assert server_callbacks([], [handler, start_link: 1, system_terminate: 4]) ==
               [handler, system_terminate: 4]
    end

    test "no server handlers of a page or a component with an undefined function handler" do
      handler = {:"$handle_undefined_function", 2}
      exports = [handler, command: 3, init: 3, open: 3]

      assert server_callbacks([Hologram.Page], exports) == [handler, open: 3]
      assert server_callbacks([Hologram.Component], exports) == [handler, open: 3]
    end

    test "same callbacks whatever OTP behaviour other than :gen_fsm is declared" do
      exports = [handle_event: 2, init: 1, open: 3, terminate: 2]
      expected = [handle_event: 2, init: 1, terminate: 2]

      assert server_callbacks([GenServer], exports) == expected
      assert server_callbacks([:gen_statem], exports) == expected
    end

    test "no server handlers of a page or a component" do
      exports = [callback_mode: 0, command: 3, init: 1, init: 3, open: 3]
      expected = [callback_mode: 0, init: 1, open: 3]

      assert server_callbacks([Hologram.Page], exports) == expected
      assert server_callbacks([Hologram.Component], exports) == expected
      assert server_callbacks([], exports) == exports
    end

    test "sorts the callbacks" do
      assert server_callbacks([], terminate: 2, init: 1, handle_call: 3) ==
               [handle_call: 3, init: 1, terminate: 2]
    end

    test "no callbacks" do
      assert server_callbacks([], []) == []
      assert server_callbacks([], init: 2, map: 2, start_link: 1) == []
    end
  end

  test "server_handlers/0" do
    assert server_handlers() == [command: 3, init: 3]
  end

  test "switch_tuples/0" do
    assert switch_tuples() == %{
             {:change_callback_module, 2} => {1, :module},
             {:push_callback_module, 2} => {1, :module},
             {:swap_handler, 5} => {3, :handler},
             {:swap_handler, 6} => {4, :handler}
           }
  end
end
