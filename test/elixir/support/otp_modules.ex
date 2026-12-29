defmodule Hologram.Test.OtpModules do
  @moduledoc false

  # Cuts Erlang modules, and the Elixir ones a test names, down to the functions a page would get, so
  # that a run on them (see Hologram.Test.BytecodeRunner) shows whether the call graph finds the code it
  # needs.

  alias Hologram.Commons.PLT
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.Digraph
  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # How many seconds before the clock a BEAM file's times must be for what's made of it to be kept.
  @stamp_min_age_s 2

  @type opts :: [elixir_modules: [module]]

  @doc """
  Returns the modules the call graph reaches from the given functions, each with only its
  reached functions that a build compiles, for the `:other_modules` option of
  `Hologram.Test.BytecodeRunner.run_js/4`. A call of a function that was cut out raises: one the
  modules name gives a missing result, and one made on a module in a variable gives undef, which OTP
  code can catch. In another process than the run's, like a server, either one ends that process, so
  a test has to check what the server does.

  Hand-ported functions are cut out too, and the runtime's ports run in their place. Every port is
  there whether it's reached or not, so a run doesn't show a missing edge to one. It doesn't show a
  missing edge to a function the code looks for with `function_exported/3` either.

  Elixir modules are left out, except the ones in the `:elixir_modules` option, which are followed
  and cut like the Erlang ones. One that is reached by its name brings the callbacks of the OTP
  behaviours it declares (see `Hologram.Compiler.CallGraph.otp_vertex/1`), and one that a server is
  started with brings the callbacks it doesn't declare too (see
  `Hologram.Compiler.CallGraph.server_vertex/1`). A call of a function of one that was left out
  raises like a call of a function that was cut out. An edge to it doesn't show whether the code past
  it is reached.

  Needs pausable execution on (see `Hologram.pausable_execution?/0`), since a function with a
  receive isn't compiled without it.
  """
  @spec reached_modules([mfa], opts) :: [BeamFile.t()]
  def reached_modules(mfas, opts \\ []) do
    {reached_mfas, infos} = walk(mfas, opts)

    reached_mfas
    |> Enum.group_by(&elem(&1, 0), fn {_module, name, arity} -> {name, arity} end)
    |> Enum.map(fn {module, functions} -> cut_module(infos[module], functions) end)
    |> Enum.reject(&is_nil/1)
  end

  @doc """
  Returns the functions the call graph reaches from the given functions, hand-ported ones included.
  They are the ones of Erlang modules and of the Elixir modules in the `:elixir_modules` option. Needs
  pausable execution on, like `reached_modules/2`.
  """
  @spec reached_mfas([mfa], opts) :: [mfa]
  def reached_mfas(mfas, opts \\ []) do
    {reached_mfas, _infos} = walk(mfas, opts)
    reached_mfas
  end

  defp beam_file(beam_path) do
    cached(:beam_file, beam_path, fn ->
      beam_path
      |> File.read!()
      |> CompiledErlang.beam_file()
    end)
  end

  # Adds the modules the walk reaches, by a function or by name, to the graph until it reaches no new
  # one. Returns the reached functions of the modules it follows and the info of each of those modules.
  defp build_reached(call_graph, mfas, elixir_modules, infos) do
    reached_vertices =
      call_graph
      |> CallGraph.get_graph()
      |> Digraph.reachable(mfas)

    reached_mfas = Enum.filter(reached_vertices, &followed_mfa?(&1, elixir_modules))
    named_modules = Enum.filter(reached_vertices, &(&1 in elixir_modules))

    new_modules =
      reached_mfas
      |> Enum.map(&elem(&1, 0))
      |> Enum.concat(named_modules)
      |> Enum.uniq()
      |> Enum.reject(&Map.has_key?(infos, &1))

    new_infos = Map.new(new_modules, &{&1, info(&1)})

    if new_infos == %{} do
      {reached_mfas, infos}
    else
      for {module, info} <- new_infos,
          do: CallGraph.build_beam_module(call_graph, module, info, nil)

      build_reached(call_graph, mfas, elixir_modules, Map.merge(infos, new_infos))
    end
  end

  # Keeps what the function makes of the BEAM file for the later calls of the VM, since most walks reach
  # the same modules. An entry is never replaced with another value, since that starts a garbage
  # collection of every process, so processes that work out one key at the same time have to get equal
  # values. Nothing is kept for a file written a moment ago, like by a test.
  defp cached(name, beam_path, fun) do
    case file_stamp(beam_path) do
      nil ->
        fun.()

      stamp ->
        key = {__MODULE__, name, beam_path, stamp}

        case :persistent_term.get(key, nil) do
          nil ->
            value = fun.()
            :persistent_term.put(key, value)
            value

          value ->
            value
        end
    end
  end

  # Returns nil when none of the functions is compiled.
  defp cut_module(info, functions) do
    kept =
      functions
      |> Enum.filter(&CompiledErlang.compiled?(info, &1))
      |> MapSet.new()

    if MapSet.size(kept) > 0 do
      beam_file = beam_file(info.beam_path)

      %{
        beam_file
        | exports: MapSet.intersection(beam_file.exports, kept),
          functions: Enum.filter(beam_file.functions, &({&1.name, &1.arity} in kept))
      }
    end
  end

  defp followed_mfa?({module, _function, _arity}, elixir_modules) do
    not Reflection.alias?(module) or module in elixir_modules
  end

  defp followed_mfa?(_vertex, _elixir_modules), do: false

  # What tells that a file is still the same one. It's nil when the file is gone, or was written so
  # recently that another write could give the same stamp, since the times are whole seconds. See
  # trusted_stamp/2 in Hologram.Compiler.CompiledErlang.
  defp file_stamp(path) do
    clock = System.os_time(:second)

    with {:ok, stat} <- File.stat(path, time: :posix),
         true <- max(stat.ctime, stat.mtime) <= clock - @stamp_min_age_s do
      {stat.ctime, stat.inode, stat.mtime, stat.size}
    else
      _missing_or_new -> nil
    end
  end

  defp info(module) do
    case CompiledErlang.beam_path(module) do
      nil ->
        read_info(module)

      beam_path ->
        # The info's digest depends on both settings.
        name =
          {:info, module, Hologram.pausable_execution?(), Hologram.client_stacktraces?()}

        cached(name, beam_path, fn -> read_info(module) end)
    end
  end

  # The info of an Elixir module lists its hand-ported functions as compiled too. Without them, the
  # walk doesn't follow the calls of their Elixir code, which the client doesn't run. The stamp is
  # dropped, since it depends on when the file is read.
  defp read_info(module) do
    info = CompiledErlang.info(module, @erlang_js_dir)
    %{info | beam_stamp: nil, compiled: Map.drop(info.compiled, MapSet.to_list(info.skipped))}
  end

  # The reached functions of the modules the walk follows, and the info of each of those modules.
  defp walk(mfas, opts) do
    if not Hologram.pausable_execution?() do
      raise ArgumentError, "pausable execution is off"
    end

    elixir_modules = opts[:elixir_modules] || []

    # The graph reads which callbacks an Elixir module has from here.
    module_info_plt = PLT.start()

    for module <- elixir_modules do
      beam_info =
        module
        |> :code.which()
        |> Reflection.beam_info()

      PLT.put(module_info_plt, module, beam_info)
    end

    call_graph = CallGraph.start(erlang_js_dir: @erlang_js_dir, module_info_plt: module_info_plt)
    CallGraph.add_non_discoverable_edges(call_graph)
    Enum.each(mfas, &CallGraph.add_vertex(call_graph, &1))

    result = build_reached(call_graph, mfas, elixir_modules, %{})
    CallGraph.stop(call_graph)
    PLT.stop(module_info_plt)

    result
  end
end
