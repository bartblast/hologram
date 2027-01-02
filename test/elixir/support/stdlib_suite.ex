defmodule Hologram.Test.StdlibSuite do
  @moduledoc false

  # Compiles a Common Test suite of OTP or an ExUnit test file of Elixir, and lists its cases.
  #
  # The BEAM files go to a dir the caller gives, which holds nothing else and is put on the code
  # path. The protocols an ExUnit test file implements or consolidates itself go to a "consolidated"
  # dir in it, which is put on the code path too. The caller unloads the suite once it's done with it.

  @compile_script_path Path.join(__DIR__, "stdlib_compile.exs")

  # The functions Common Test calls around the suite, its groups and its cases, all optional.
  @otp_callbacks [
    init_per_suite: 1,
    end_per_suite: 1,
    init_per_group: 2,
    end_per_group: 2,
    init_per_testcase: 2,
    end_per_testcase: 2
  ]

  # The dir beside a suite that has the modules with its property tests.
  @property_dir_name "property_test"

  @enforce_keys [:kind, :modules, :beam_dir, :cases, :callbacks]
  defstruct [
    :kind,
    :modules,
    :beam_dir,
    :cases,
    :callbacks,
    called: [],
    consolidated_protocols: [],
    helpers: [],
    skipped: %{}
  ]

  # A place where a group is used. A group that is used twice has two ids. For an ExUnit module with the
  # :parameterize option, a group is one of its parameter sets: the id is the set's position from 1, and
  # the name is the inspected map.
  @type group :: %{id: pos_integer, name: atom}

  # The groups are the ones the case sits in, outermost first. An ExUnit case has only its
  # parameter set, or none when its module isn't parameterized.
  @type suite_case :: %{module: module, name: atom, groups: [group]}

  # The modules include the ones without cases, like the helpers of an ExUnit test file. The cases
  # are in source order, set by set for a parameterized module, or in the order of all/0 for a Common
  # Test suite. The callbacks are the ones of Common Test the suite's module exports. An ExUnit test
  # file has none. The called modules are the ones the suite calls by a name known only at run time.
  # The consolidated protocols are the ones an ExUnit test file defines, and consolidates and loads
  # itself. The helpers are the modules a Common Test suite calls, by a name known at compile time or
  # only at run time, that aren't suites or a part of OTP. They're apart from its modules, since they
  # have no callbacks. The skipped cases are the tests that ExUnit's tags and the test helper leave out,
  # with the reasons.
  @type t :: %__MODULE__{
          kind: :elixir | :otp,
          modules: [module],
          beam_dir: Path.t(),
          cases: [suite_case],
          callbacks: [{atom, arity}],
          called: [module],
          consolidated_protocols: [module],
          helpers: [module],
          skipped: %{{module, atom} => String.t()}
        }

  @doc """
  Compiles the ExUnit test file, together with the `test_helper.exs` of its tests when there is one,
  and the files they require. The helper is loaded first, from the given folder of the tests, which is
  the test file's own folder by default. The protocols they implement are consolidated again, with their
  implementations. The protocols they define stay unconsolidated, except for the ones they consolidate
  and load themselves, which are consolidated with the same types. The tests of a module with the
  `:parameterize` option are listed once per parameter set, set by set, since ExUnit runs the whole
  module for each.
  """
  @spec compile_elixir!(Path.t(), Path.t(), Path.t() | nil) :: t
  def compile_elixir!(path, beam_dir, tests_dir \\ nil) do
    File.mkdir_p!(beam_dir)

    script_args = [@compile_script_path, path, beam_dir, tests_dir || Path.dirname(path)]

    # In an OS process of its own, since compiling an ExUnit module registers it with the ExUnit
    # that is running, and Elixir's test helper changes the compiler options.
    {output, status} = System.cmd(elixir_path(), script_args, stderr_to_stdout: true)

    if status != 0 do
      raise "compiling #{path} failed with exit status #{status}:\n#{output}"
    end

    Code.prepend_path(beam_dir)

    modules = read_term!(beam_dir, "modules")

    cases =
      for module <- modules,
          exports?(module, :__ex_unit__, 0),
          groups <- parameter_groups(module),
          test <- module.__ex_unit__().tests,
          do: %{module: module, name: test.name, groups: groups}

    own_protocols = read_term!(beam_dir, "consolidated_protocols")
    consolidate_protocols!(modules, own_protocols, beam_dir)

    %__MODULE__{
      kind: :elixir,
      modules: modules,
      beam_dir: beam_dir,
      cases: cases,
      callbacks: [],
      consolidated_protocols: Map.keys(own_protocols),
      skipped: read_term!(beam_dir, "skipped")
    }
  end

  @doc """
  Compiles the Common Test suite and the helper modules that it calls, directly or through another
  helper. The called modules are the ones the suite calls by a name known only at run time, and those
  with a source file among the helpers are compiled too. The ones without, like OTP's own modules, are
  left as they are. A helper is beside the suite, in the suite's data dir, in the `property_test` dir
  beside the suite, or in `erts/emulator/test` of the same sources, and the first of them that has it
  wins. The data dir counts only for the called modules and their helpers, since a suite can compile the
  files there itself, with options of its own. OTP copies helpers from `erts/emulator/test` for its
  stdlib suites. The helpers in `property_test` are compiled for PropEr, as `ct_property_test` does.
  Another suite is never a helper. A case that is in several groups, or several times in one, is listed
  once per place, since Common Test runs it in each. The properties of the groups, like `repeat` or
  `shuffle`, are ignored.
  """
  @spec compile_otp!(Path.t(), Path.t(), [module]) :: t
  def compile_otp!(path, beam_dir, called \\ []) do
    # The suites include their header files.
    Mix.ensure_application!(:common_test)
    Mix.ensure_application!(:eunit)

    # Has the generators the property tests use with PropEr. ct_property_test adds it on the BEAM.
    :common_test
    |> :code.lib_dir()
    |> Path.join("proper_ext")
    |> Code.append_path()

    File.mkdir_p!(beam_dir)

    suite_dir = Path.dirname(path)

    data_dir = Path.rootname(path) <> "_data"
    property_dir = Path.join(suite_dir, @property_dir_name)
    emulator_dir = Path.expand("../../../erts/emulator/test", suite_dir)

    [module | helpers] =
      path
      |> compile_with_helpers!([suite_dir, property_dir, emulator_dir], beam_dir, [])
      |> compile_helpers!(called, [suite_dir, data_dir, property_dir, emulator_dir], beam_dir)
      |> Enum.reverse()

    Code.prepend_path(beam_dir)

    groups = if exports?(module, :groups, 0), do: module.groups(), else: []

    {cases, _next_id} = list_cases(module.all(), %{groups: groups, module: module, path: []}, 1)

    callbacks =
      Enum.filter(@otp_callbacks, fn {name, arity} -> exports?(module, name, arity) end)

    %__MODULE__{
      kind: :otp,
      modules: [module],
      beam_dir: beam_dir,
      cases: cases,
      callbacks: callbacks,
      called: called,
      helpers: helpers
    }
  end

  @doc """
  Takes the suite's BEAM dir and its consolidated protocols off the code path, and purges its modules
  and helpers.
  """
  @spec unload(t()) :: :ok
  def unload(suite) do
    Code.delete_path(suite.beam_dir)

    suite.beam_dir
    |> consolidated_dir()
    |> Code.delete_path()

    for module <- suite.modules ++ suite.helpers do
      :code.purge(module)
      :code.delete(module)
      :code.purge(module)
    end

    :ok
  end

  # Compiles the modules that are helpers and aren't compiled yet, each from the first of the helper
  # dirs that has it, with the helpers they call. Returns all the compiled modules, the last one first.
  defp compile_helpers!(compiled, modules, helper_dirs, beam_dir) do
    Enum.reduce(modules, compiled, fn module, compiled ->
      helper_path = helper_path(module, helper_dirs)

      if module not in compiled and helper_path != nil,
        do: compile_with_helpers!(helper_path, helper_dirs, beam_dir, compiled),
        else: compiled
    end)
  end

  # Compiles the Erlang file, and then the helpers it calls that aren't compiled yet. Returns all the
  # compiled modules, the last one first.
  defp compile_with_helpers!(path, helper_dirs, beam_dir, compiled) do
    include_dir = Path.dirname(path)

    # Tells the property tests which tool they run with.
    macros = if Path.basename(include_dir) == @property_dir_name, do: [{:d, :PROPER}], else: []

    opts = [
      :binary,
      :debug_info,
      :return_errors,
      :nowarn_export_all,
      {:i, String.to_charlist(include_dir)} | macros
    ]

    result =
      path
      |> String.to_charlist()
      |> :compile.file(opts)

    {module, binary} =
      case result do
        {:ok, module, binary} ->
          {module, binary}

        {:error, errors, _warnings} ->
          raise "compiling #{path} failed:\n#{format_errors(errors)}"
      end

    beam_dir
    |> Path.join("#{module}.beam")
    |> File.write!(binary)

    {:ok, {^module, [imports: imports]}} = :beam_lib.chunks(binary, [:imports])

    called =
      imports
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()

    compile_helpers!([module | compiled], called, helper_dirs, beam_dir)
  end

  # Consolidates the protocols the suite's modules implement again, with the suite's implementations
  # added to the ones Mix consolidated them with, as in an app that has these modules. The compiler
  # takes a protocol from the first dir named "consolidated" on the code path (see
  # Hologram.Reflection.list_consolidated_beams/0). The VM keeps the protocols it has loaded.
  #
  # A protocol the suite defines itself isn't consolidated, so it finds its implementations at run
  # time. The exceptions are the given ones, which the suite consolidated while it was compiled. They
  # get the types the suite gave them, even when it has other implementations.
  defp consolidate_protocols!(modules, own_protocols, beam_dir) do
    types_by_protocol =
      modules
      |> Enum.filter(&exports?(&1, :__impl__, 1))
      |> Enum.group_by(& &1.__impl__(:protocol), & &1.__impl__(:for))
      |> Map.drop(modules)
      |> Map.new(fn {protocol, types} ->
        # Raises for a protocol Mix didn't consolidate, since its beam would lack the suite's types.
        {:consolidated, consolidated_types} = protocol.__protocol__(:impls)
        {protocol, Enum.uniq(consolidated_types ++ types)}
      end)
      |> Map.merge(own_protocols)

    if types_by_protocol != %{} do
      dir = consolidated_dir(beam_dir)
      File.mkdir_p!(dir)

      for {protocol, types} <- types_by_protocol do
        {:ok, binary} = Protocol.consolidate(protocol, types)

        dir
        |> Path.join("#{protocol}.beam")
        |> File.write!(binary)
      end

      Code.prepend_path(dir)
    end
  end

  defp consolidated_dir(beam_dir), do: Path.join(beam_dir, "consolidated")

  # The elixir script of the running Elixir, which may not be the one in PATH.
  defp elixir_path do
    :elixir
    |> :code.lib_dir()
    |> Path.join("../../bin/elixir")
    |> Path.expand()
  end

  defp exports?(module, function, arity) do
    Code.ensure_loaded!(module)
    function_exported?(module, function, arity)
  end

  defp format_errors(errors) do
    for {file, file_errors} <- errors, {location, formatter, reason} <- file_errors do
      "#{file}:#{format_location(location)} #{formatter.format_error(reason)}\n"
    end
  end

  defp format_location({line, column}), do: "#{line}:#{column}:"
  defp format_location(:none), do: ""
  defp format_location(line), do: "#{line}:"

  defp group_members({_name, members}), do: members
  defp group_members({_name, _props, members}), do: members

  # Returns nil for a module that isn't a helper.
  defp helper_path(module, helper_dirs) do
    if !String.ends_with?("#{module}", "_SUITE") do
      helper_dirs
      |> Enum.map(&Path.join(&1, "#{module}.erl"))
      |> Enum.find(&File.regular?/1)
    end
  end

  # Returns the cases together with the next free group id. The path in the context is innermost
  # first.
  defp list_cases(members, context, next_id) do
    Enum.flat_map_reduce(members, next_id, fn
      name, next_id when is_atom(name) ->
        {[suite_case(name, context)], next_id}

      {:testcase, name, _props}, next_id ->
        {[suite_case(name, context)], next_id}

      member, next_id ->
        group = resolve_group(member, context.groups)
        path = [%{id: next_id, name: elem(group, 0)} | context.path]

        group
        |> group_members()
        |> list_cases(%{context | path: path}, next_id + 1)
    end)
  end

  # The groups of the module's tests in each of its runs: one run per parameter set, or a single one
  # without groups. The keys are sorted, so that the names don't change between runs.
  defp parameter_groups(module) do
    case module.__ex_unit__(:config).parameterize do
      nil ->
        [[]]

      parameter_sets ->
        for {parameters, position} <- Enum.with_index(parameter_sets, 1) do
          name = inspect(parameters, custom_options: [sort_maps: true])
          # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
          [%{id: position, name: String.to_atom(name)}]
        end
    end
  end

  # Reads what the compile script wrote.
  defp read_term!(beam_dir, name) do
    beam_dir
    |> Path.join(name)
    |> File.read!()
    |> :erlang.binary_to_term()
  end

  defp resolve_group({:group, name}, groups), do: List.keyfind!(groups, name, 0)
  defp resolve_group({:group, name, _props}, groups), do: List.keyfind!(groups, name, 0)

  defp resolve_group({:group, name, _props, _subgroup_props}, groups),
    do: List.keyfind!(groups, name, 0)

  defp resolve_group(group, _groups), do: group

  defp suite_case(name, context),
    do: %{module: context.module, name: name, groups: Enum.reverse(context.path)}
end
