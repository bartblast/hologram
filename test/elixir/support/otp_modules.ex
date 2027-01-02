defmodule Hologram.Test.OtpModules do
  @moduledoc false

  # Cuts Erlang modules, and the Elixir ones a test names, down to the functions a page would get, so
  # that a run on them (see Hologram.Test.BytecodeRunner) shows whether the call graph finds the code it
  # needs.

  import ExUnit.Callbacks, only: [on_exit: 1]

  alias Hologram.Commons.PLT
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.Digraph
  alias Hologram.Reflection
  alias Hologram.Test.BytecodeRunner

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  @type opts :: [elixir_modules: [module], gated_calls: :all | :needed]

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
  started with, or that `:sys` is given with a system message, brings the callbacks it doesn't declare
  too (see `Hologram.Compiler.CallGraph.server_vertex/1`). A call of a function of one that was left out
  raises like a call of a function that was cut out. An edge to it doesn't show whether the code past
  it is reached.

  Every gated call is followed (see `Hologram.Compiler.CallGraph.gated_call_vertex/3`). With
  `gated_calls: :needed`, only the ones a build would follow are.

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
  They are the ones of Erlang modules and of the Elixir modules in the `:elixir_modules` option. Takes
  the options of `reached_modules/2`, and needs pausable execution on like it does.
  """
  @spec reached_mfas([mfa], opts) :: [mfa]
  def reached_mfas(mfas, opts \\ []) do
    {reached_mfas, _infos} = walk(mfas, opts)
    reached_mfas
  end

  @doc """
  Returns the read BEAM file of `Logger.Utils`, given as a binary, without `translator/2`. It's what a
  page has that can't change a log handler or add a translator (see `Hologram.Compiler.FixedOptions`).
  """
  @spec without_translator(binary) :: BeamFile.t()
  def without_translator(logger_utils_binary) do
    beam_file = BeamFile.read(logger_utils_binary)
    translator = {:translator, 2}

    %{
      beam_file
      | exports: MapSet.delete(beam_file.exports, translator),
        functions: Enum.reject(beam_file.functions, &({&1.name, &1.arity} == translator))
    }
  end

  @doc """
  Writes the BEAM file of each module to the given dir and puts the dir on the code path until the test
  ends, so that the call graph finds the modules. Takes each module with its Erlang source.
  """
  @spec write_beams([{module, String.t()}], Path.t()) :: :ok
  def write_beams(sources, dir) do
    for {module, source} <- sources do
      dir
      |> Path.join("#{module}.beam")
      |> File.write!(BytecodeRunner.compile_erlang(source))
    end

    path = String.to_charlist(dir)
    true = :code.add_patha(path)

    on_exit(fn ->
      :code.del_path(path)

      for {module, _source} <- sources do
        :code.purge(module)
        :code.delete(module)
      end
    end)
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
  defp build_reached(call_graph, mfas, elixir_modules, gated_calls, infos) do
    reached_vertices =
      call_graph
      |> CallGraph.get_graph()
      |> reached_vertices(mfas, gated_calls)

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

      build_reached(
        call_graph,
        mfas,
        elixir_modules,
        gated_calls,
        Map.merge(infos, new_infos)
      )
    end
  end

  # Keeps what the function makes of the BEAM file for the later calls of the VM, since most walks reach
  # the same modules. An entry is never replaced with another value, since that starts a garbage
  # collection of every process, so processes that work out one key at the same time have to get equal
  # values. The key has the MD5 of the file, since its times and size can stay the same when it changes,
  # on Windows above all (see trusted_stamp/2 in Hologram.Compiler.CompiledErlang). It only tells files
  # apart, it isn't used for security.
  # sobelow_skip ["Crypto.WeakHash"]
  defp cached(name, beam_path, fun) do
    case File.read(beam_path) do
      {:ok, binary} ->
        key = {__MODULE__, name, beam_path, :erlang.md5(binary)}

        case :persistent_term.get(key, nil) do
          nil ->
            value = fun.()
            :persistent_term.put(key, value)
            value

          value ->
            value
        end

      {:error, _reason} ->
        fun.()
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

  defp reached_vertices(graph, vertices, :all), do: Digraph.reachable(graph, vertices)

  # Stops at the gated calls, then goes on from the functions called by the ones whose option vertex is
  # reached, until there are none left.
  defp reached_vertices(graph, vertices, :needed) do
    reached_vertices =
      Digraph.reachable(graph, vertices,
        opaque_vertex?: &match?({:gated_call, _from, _option_vertex, _to}, &1)
      )

    reached_set = MapSet.new(reached_vertices)

    called_vertices =
      for {:gated_call, _from, option_vertex, to} <- reached_vertices,
          option_vertex in reached_set,
          to not in reached_set,
          do: to

    if called_vertices == [] do
      reached_vertices
    else
      reached_vertices(graph, vertices ++ called_vertices, :needed)
    end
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

    gated_calls = opts[:gated_calls] || :all
    result = build_reached(call_graph, mfas, elixir_modules, gated_calls, %{})
    CallGraph.stop(call_graph)
    PLT.stop(module_info_plt)

    result
  end
end
