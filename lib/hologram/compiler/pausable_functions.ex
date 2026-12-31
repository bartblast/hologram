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
    4. isn't a private function whose module's `'$handle_undefined_function'/2` can pause. The
       handler answers for a call of the function by its module's name, and the calls of a function
       don't tell which way it's called.

  A function that its module doesn't define, or whose module has no BEAM file, can pause as well: the
  module's undefined function handler answers for a call of it when there is one, and it can wait. The
  client enters such a function through the entry its module's proxy gives for a missing one.

  Any other function that isn't compiled counts as plain, unless it's:

    1. one of the hand ports listed as calling callbacks (see
       `Hologram.Compiler.CallGraph.pausable_ported_erlang_mfas/0`), since a callback can pause,
    2. a function of an Elixir-named module: it's hand-ported, one the compiler can't compile, or
       of a module with no info, and a hand-ported one can call callbacks.
  """

  alias Hologram.Commons.PLT
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  # The function the BEAM calls in place of one that its module doesn't export.
  @undefined_function_handler {:"$handle_undefined_function", 2}

  @doc """
  Returns the compiled functions that can pause, by the given Erlang info PLT (see
  `Hologram.Compiler.CompiledErlang.info/3`), and the missing functions that compiled ones call. A
  function of a module that has no info in the PLT isn't known to be missing, nor is one of a module
  whose info lists no functions though it has a BEAM file (see
  `Hologram.Compiler.CompiledErlang.unlisted_info/3`).

  The functions of the given async set are left out: each has one version, which waits for what it
  calls. They still count as functions that can pause for their callers.
  """
  @spec list(PLT.t(), MapSet.t(mfa)) :: MapSet.t(mfa)
  def list(erlang_info_plt, async_mfas) do
    infos = PLT.get_all(erlang_info_plt)

    compiled =
      for {module, info} <- infos,
          {function, targets} <- info.pause_targets,
          {name, arity} = function,
          into: %{},
          do: {{module, name, arity}, add_handlers(targets, info.compiled[function], infos)}

    missing = missing_mfas(infos)
    plain = settled_plain_mfas(compiled, missing, infos, [])

    pausable =
      for {mfa, _targets} <- compiled, not is_map_key(plain, mfa), into: missing, do: mfa

    MapSet.difference(pausable, async_mfas)
  end

  # Adds the handlers that run in place of the private functions called by their module's name, so that
  # a handler that calls itself this way is a cycle too.
  defp add_handlers(:pauses, _calls, _infos), do: :pauses

  defp add_handlers(targets, calls, infos) do
    for {module, name, arity} <- calls,
        %{^module => %{undefined_handler_exports: exports}} when exports != nil <- [infos],
        not MapSet.member?(exports, {name, arity}),
        into: targets,
        do: handler_mfa(module)
  end

  defp handler_mfa(module) do
    {name, arity} = @undefined_function_handler
    {module, name, arity}
  end

  # The functions that compiled ones call and no module defines. Taken from all the calls, since the
  # pause targets don't say what a function that pauses anyway calls.
  defp missing_mfas(infos) do
    for {_module, info} <- infos,
        {function, calls} <- info.compiled,
        is_map_key(info.pause_targets, function),
        {module, name, arity} <- calls,
        missing?(infos, module, {name, arity}),
        into: MapSet.new(),
        do: {module, name, arity}
  end

  defp missing?(infos, module, function) do
    case infos do
      %{^module => info} ->
        not CompiledErlang.unlisted?(info) and not is_map_key(info.compiled, function) and
          not MapSet.member?(info.skipped, function)

      _no_info ->
        false
    end
  end

  # The plain functions, with the private functions of a module whose handler can pause left out. They
  # don't count as calling the handler: one that the handler itself calls would make a cycle that isn't
  # there. Leaving some out can make other handlers able to pause, so it's done until no handler
  # changes. The modules are the ones found so far, sorted.
  defp settled_plain_mfas(compiled, missing, infos, pausing_modules) do
    pausing_private_mfas =
      for module <- pausing_modules,
          %{^module => info} = infos,
          {{name, arity} = function, _targets} <- info.pause_targets,
          not MapSet.member?(info.undefined_handler_exports, function),
          into: %{},
          do: {{module, name, arity}, :pauses}

    plain =
      compiled
      |> Map.merge(pausing_private_mfas)
      |> plain_mfas(missing)

    new_pausing_modules =
      for {module, info} <- infos,
          info.undefined_handler_exports != nil,
          handler = handler_mfa(module),
          is_map_key(compiled, handler) and not is_map_key(plain, handler),
          do: module

    case Enum.sort(new_pausing_modules) do
      ^pausing_modules -> plain
      modules -> settled_plain_mfas(compiled, missing, infos, modules)
    end
  end

  # The plain functions, as the keys of a map. The set starts with the functions that call no
  # compiled one and grows by each function whose callees are all in it, so a function that can
  # pause, a function of a cycle and their callers never get in.
  defp plain_mfas(compiled, missing) do
    callback_ports = MapSet.new(CallGraph.pausable_ported_erlang_mfas())

    # The compiled functions each function that may be plain calls.
    callees =
      for {mfa, targets} when targets != :pauses <- compiled,
          {compiled_targets, others} = Enum.split_with(targets, &is_map_key(compiled, &1)),
          Enum.all?(others, &plain_uncompiled?(&1, missing, callback_ports)),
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

  defp plain_uncompiled?({module, _name, _arity} = mfa, missing, callback_ports) do
    not Reflection.alias?(module) and not MapSet.member?(missing, mfa) and
      not MapSet.member?(callback_ports, mfa)
  end
end
