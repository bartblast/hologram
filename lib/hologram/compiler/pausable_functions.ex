defmodule Hologram.Compiler.PausableFunctions do
  @moduledoc """
  Decides which compiled Erlang functions can pause, so run as blocks of the scheduler loop (see
  "Pausable functions" in `Hologram.Compiler.Bytecode`).

  Every other compiled function is plain. A function is plain when it:

    1. has no fun call, no apply, no receive and no hibernate or yield, and isn't a protocol's
       function that dispatches to an implementation (see
       `Hologram.Compiler.Bytecode.PauseTargets.list/1`),
    2. isn't a part of a call cycle of compiled functions, since a process has to be able to stop in
       a long loop (a function that calls itself is a cycle too),
    3. calls only plain functions.

  A function that isn't compiled counts as plain, unless it's:

    1. one of the hand ports listed as calling callbacks (see
       `Hologram.Compiler.CallGraph.pausable_ported_erlang_mfas/0`), since a callback can pause,
    2. one of the hand ports that wait for a promise (see
       `Hologram.Compiler.CallGraph.waiting_ported_mfas/0`),
    3. a function of an Elixir-named module: it's hand-ported, one the compiler can't compile, or
       missing, and a hand-ported one can call callbacks.
  """

  alias Hologram.Commons.PLT
  alias Hologram.Compiler.CallGraph
  alias Hologram.Reflection

  @doc """
  Returns the compiled functions that can pause, by the given Erlang info PLT (see
  `Hologram.Compiler.CompiledErlang.info/3`).

  The functions of the given async set are left out: each has one version, which waits for what it
  calls. They still count as functions that can pause for their callers. So do the given hand ports
  that wait for a promise (by default the ones of
  `Hologram.Compiler.CallGraph.waiting_ported_mfas/0`), which aren't compiled, so they aren't in the
  result either.
  """
  @spec list(PLT.t(), MapSet.t(mfa), [mfa]) :: MapSet.t(mfa)
  def list(erlang_info_plt, async_mfas, waiting_ports \\ CallGraph.waiting_ported_mfas()) do
    compiled =
      for {module, info} <- PLT.get_all(erlang_info_plt),
          {{name, arity}, targets} <- info.pause_targets,
          into: %{},
          do: {{module, name, arity}, targets}

    plain = plain_mfas(compiled, waiting_ports)

    for {mfa, _targets} <- compiled,
        not is_map_key(plain, mfa),
        not MapSet.member?(async_mfas, mfa),
        into: MapSet.new(),
        do: mfa
  end

  # The plain functions, as the keys of a map. The set starts with the functions that call no
  # compiled one and grows by each function whose callees are all in it, so a function that can
  # pause, a function of a cycle and their callers never get in.
  defp plain_mfas(compiled, waiting_ports) do
    pausing_ports = MapSet.new(CallGraph.pausable_ported_erlang_mfas() ++ waiting_ports)

    # The compiled functions each function that may be plain calls.
    callees =
      for {mfa, targets} when targets != :pauses <- compiled,
          {compiled_targets, others} = Enum.split_with(targets, &is_map_key(compiled, &1)),
          Enum.all?(others, &plain_uncompiled?(&1, pausing_ports)),
          into: %{},
          do: {mfa, compiled_targets}

    callers =
      Enum.group_by(
        for({caller, targets} <- callees, callee <- targets, do: {callee, caller}),
        &elem(&1, 0),
        &elem(&1, 1)
      )

    pending = Map.new(callees, fn {mfa, targets} -> {mfa, length(targets)} end)
    ready = for {mfa, 0} <- pending, do: mfa

    grow(ready, pending, callers, %{})
  end

  # pending holds how many callees of each function aren't known to be plain yet.
  defp grow([], _pending, _callers, plain), do: plain

  defp grow([mfa | rest], pending, callers, plain) do
    {ready, new_pending} =
      callers
      |> Map.get(mfa, [])
      |> Enum.reduce({rest, pending}, fn caller, {ready, pending} ->
        count = pending[caller] - 1
        new_ready = if count == 0, do: [caller | ready], else: ready

        {new_ready, %{pending | caller => count}}
      end)

    grow(ready, new_pending, callers, Map.put(plain, mfa, true))
  end

  defp plain_uncompiled?({module, _name, _arity} = mfa, pausing_ports),
    do: not Reflection.alias?(module) and not MapSet.member?(pausing_ports, mfa)
end
