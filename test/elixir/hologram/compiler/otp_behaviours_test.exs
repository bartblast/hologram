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

    test "every exported function of arity 3 is a state function of a :gen_statem module" do
      exports = [open: 3, closed: 3, closed: 2, init: 1]

      assert callbacks([:gen_statem], exports) == [closed: 3, init: 1, open: 3]
      assert callbacks([GenServer], exports) == [init: 1]
    end

    test "macro is not a state function" do
      assert callbacks([:gen_statem], init: 1, "MACRO-my_macro": 3) == [init: 1]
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

    test "no OTP behaviour" do
      assert callbacks([], @exports) == []
      assert callbacks([Access, Hologram.Component], @exports) == []
    end
  end
end
