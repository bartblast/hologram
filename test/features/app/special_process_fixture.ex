defmodule HologramFeatureTests.SpecialProcessFixture do
  @moduledoc """
  A special process: it runs its own loop, and `:sys` calls it back for the system messages it gets.

  It doesn't declare the `:sys` behaviour, so only the call of `:sys.handle_system_msg/6` tells the
  compiler which module `:sys` calls back.
  """

  @doc """
  Sends the given message to the process and returns the state it answers with.
  """
  @spec ask(pid, any) :: any
  def ask(pid, message) do
    send(pid, {:ask, self(), message})

    receive do
      {:answer, ^message, state} -> state
    end
  end

  @doc """
  Runs the process, which `start_link/1` starts.
  """
  @spec init(pid, any) :: no_return
  def init(parent, state) do
    :proc_lib.init_ack(parent, {:ok, self()})
    loop(parent, [], state)
  end

  @doc """
  Starts the process with the given state.
  """
  @spec start_link(any) :: {:ok, pid}
  def start_link(state) do
    :proc_lib.start_link(__MODULE__, :init, [self(), state])
  end

  @doc false
  def system_code_change(state, _module, _old_version, _extra), do: {:ok, state}

  @doc false
  def system_continue(parent, debug, state), do: loop(parent, debug, state)

  @doc false
  def system_get_state(state), do: {:ok, {:from_callback, state}}

  @doc false
  def system_replace_state(fun, state) do
    new_state = fun.(state)
    {:ok, new_state, new_state}
  end

  @doc false
  def system_terminate(reason, _parent, _debug, _state), do: exit(reason)

  defp loop(parent, debug, state) do
    receive do
      {:system, from, request} ->
        :sys.handle_system_msg(request, from, parent, __MODULE__, debug, state)

      {:ask, from, message} ->
        send(from, {:answer, message, state})
        loop(parent, debug, state)
    end
  end
end
