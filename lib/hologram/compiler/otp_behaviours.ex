defmodule Hologram.Compiler.OtpBehaviours do
  @moduledoc false

  # The callbacks that OTP's behaviours call on the module that implements them. The module is only
  # known at runtime, so no code names these functions together with it. code_change is left out,
  # since there is no code upgrade in a browser and the client has no function that calls it.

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
    DynamicSupervisor => @supervisor_callbacks,
    GenServer => @gen_server_callbacks,
    Supervisor => @supervisor_callbacks
  }

  @doc """
  Returns the functions among the given exports of a module that the OTP behaviours among the given
  behaviours of the module call, sorted. Returns an empty list for a module with no OTP behaviour.
  """
  @spec callbacks([module], [{atom, arity}]) :: [{atom, arity}]
  def callbacks(behaviours, exports) do
    case Enum.filter(behaviours, &is_map_key(@callbacks, &1)) do
      [] ->
        []

      otp_behaviours ->
        exports
        |> Enum.filter(fn export -> Enum.any?(otp_behaviours, &callback?(&1, export)) end)
        |> Enum.sort()
    end
  end

  # A gen_statem calls the function named after its current state, and the states are only known at
  # runtime, so every exported function of arity 3 counts as one. A macro is exported too, but it
  # isn't a function that a state can name.
  defp callback?(:gen_statem, {function, 3}) do
    function
    |> Atom.to_string()
    |> String.starts_with?("MACRO-")
    |> Kernel.not()
  end

  defp callback?(behaviour, export), do: export in @callbacks[behaviour]
end
