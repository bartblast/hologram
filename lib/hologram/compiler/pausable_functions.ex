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
    3. calls only plain functions,
    4. calls or captures no private function by its module's name. Such a call doesn't run the
       function: the error handler that the process sets answers for it, or the module's undefined
       function handler, and either can wait. The function itself can still be plain, since its own
       module's local calls do run it.

  A function that its module doesn't define, or whose module has no BEAM file, can pause for the same
  reason. The client enters both through the entry the module's proxy gives for a missing function.

  So the set holds `{module, name, arity}` for a function that can pause, and
  `{:call_ext, {module, name, arity}}` for a private function whose calls by its module's name can.
  Whether the function itself can pause never depends on who calls it, so an edit of a caller doesn't
  change the code of the function's module, which the edit's walk of the call graph doesn't reach.

  Any other function that isn't compiled counts as plain, unless it's:

    1. one of the hand ports listed as calling callbacks (see
       `Hologram.Compiler.CallGraph.pausable_ported_erlang_mfas/0`), since a callback can pause,
    2. one of the hand ports that wait for a promise (see
       `Hologram.Compiler.CallGraph.waiting_ported_mfas/0`),
    3. a function of an Elixir-named module: it's hand-ported, one the compiler can't compile, or
       of a module with no info, and a hand-ported one can call callbacks.
  """

  alias Hologram.Commons.PLT
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @typedoc """
  A function that can pause, or a private function whose calls by its module's name can.
  """
  @type pausable :: mfa | {:call_ext, mfa}

  @doc """
  Returns the compiled functions that can pause, by the given Erlang info PLT (see
  `Hologram.Compiler.CompiledErlang.info/3`), the missing functions that compiled ones call, and the
  private functions they call by their module's name, each of those as `{:call_ext, mfa}`. A
  function of a module that has no info in the PLT isn't known to be missing, nor is one of a module
  whose info lists no functions though it has a BEAM file (see
  `Hologram.Compiler.CompiledErlang.unlisted_info/3`).

  The functions of the given async set are left out: each has one version, which waits for what it
  calls. They still count as functions that can pause for their callers. So do the given hand ports
  that wait for a promise (by default the ones of
  `Hologram.Compiler.CallGraph.waiting_ported_mfas/0`), which aren't compiled, so they aren't in the
  result either.
  """
  @spec list(PLT.t(), MapSet.t(mfa), [mfa]) :: MapSet.t(pausable)
  def list(erlang_info_plt, async_mfas, waiting_ports \\ CallGraph.waiting_ported_mfas()) do
    infos = PLT.get_all(erlang_info_plt)

    called = called_mfas(infos)
    missing = MapSet.filter(called, &missing?(infos, &1))
    private = MapSet.filter(called, &private?(infos, &1))

    compiled =
      for {module, info} <- infos,
          {{name, arity} = function, targets} <- info.pause_targets,
          into: %{} do
        calls_private? = not MapSet.disjoint?(info.compiled[function], private)
        {{module, name, arity}, if(calls_private?, do: :pauses, else: targets)}
      end

    plain = plain_mfas(compiled, missing, waiting_ports)
    private_calls = MapSet.new(private, &{:call_ext, &1})

    pausable =
      for {mfa, _targets} <- compiled,
          not is_map_key(plain, mfa),
          into: MapSet.union(missing, private_calls),
          do: mfa

    MapSet.reject(pausable, &MapSet.member?(async_mfas, &1))
  end

  # The functions that compiled ones call or capture by their module's name. Taken from all the calls,
  # since the pause targets don't say which calls are local, nor what a function that pauses anyway
  # calls.
  defp called_mfas(infos) do
    for {_module, info} <- infos,
        {function, calls} <- info.compiled,
        is_map_key(info.pause_targets, function),
        {_module, _name, _arity} = mfa <- calls,
        into: MapSet.new(),
        do: mfa
  end

  # Whether no module defines the function.
  defp missing?(infos, {module, name, arity}) do
    function = {name, arity}

    case infos do
      %{^module => info} ->
        not CompiledErlang.unlisted?(info) and not is_map_key(info.compiled, function) and
          not MapSet.member?(info.skipped, function)

      _no_info ->
        false
    end
  end

  # Whether the module defines the function, compiled and used, and doesn't export it.
  defp private?(infos, {module, name, arity}) do
    function = {name, arity}

    case infos do
      %{^module => info} ->
        is_map_key(info.pause_targets, function) and not MapSet.member?(info.exports, function)

      _no_info ->
        false
    end
  end

  # The plain functions, as the keys of a map. The set starts with the functions that call no
  # compiled one and grows by each function whose callees are all in it, so a function that can
  # pause, a function of a cycle and their callers never get in.
  defp plain_mfas(compiled, missing, waiting_ports) do
    pausing_ports = MapSet.new(CallGraph.pausable_ported_erlang_mfas() ++ waiting_ports)

    # The compiled functions each function that may be plain calls.
    callees =
      for {mfa, targets} when targets != :pauses <- compiled,
          {compiled_targets, others} = Enum.split_with(targets, &is_map_key(compiled, &1)),
          Enum.all?(others, &plain_uncompiled?(&1, missing, pausing_ports)),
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

  defp plain_uncompiled?({module, _name, _arity} = mfa, missing, pausing_ports) do
    not Reflection.alias?(module) and not MapSet.member?(missing, mfa) and
      not MapSet.member?(pausing_ports, mfa)
  end
end
