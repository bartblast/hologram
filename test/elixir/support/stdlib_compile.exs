# Compiles an ExUnit test file without running it. Hologram.Test.StdlibSuite runs this script in an
# OS process of its own:
#
#   elixir stdlib_compile.exs <test file> <beam dir> <tests dir>
#
# The test_helper.exs in the tests dir, when there is one, is loaded before the test file compiles.
#
# The beam dir gets the BEAM files, and a "modules" file with the list of the modules, as an Erlang
# term. They are in the order they were compiled, with the ones the tracer misses at the end. It
# also gets a "skipped" file with a map of the tests ExUnit wouldn't run, as {module, name}, to the
# reasons, and a "consolidated_protocols" file with a map of the protocols the test file consolidated
# and loaded itself to the types it gave them.

defmodule Hologram.Test.StdlibCompileTracer do
  @moduledoc false

  # Collects every compiled module, also the ones of the files a test file requires, which
  # Code.compile_file/1 doesn't return.

  use Agent

  @spec compiled_modules() :: [{module, binary}]
  def compiled_modules do
    __MODULE__
    |> Agent.get(& &1)
    |> Enum.reverse()
  end

  @spec start_link() :: Agent.on_start()
  def start_link, do: Agent.start_link(fn -> [] end, name: __MODULE__)

  @spec trace(tuple | atom, Macro.Env.t()) :: :ok
  def trace({:on_module, binary, _none}, env),
    do: Agent.update(__MODULE__, &[{env.module, binary} | &1])

  def trace(_event, _env), do: :ok
end

alias Hologram.Test.StdlibCompileTracer

[path, beam_dir, tests_dir] = System.argv()

# A test helper calls ExUnit.start/1, which would run the tests when this script ends. Set after
# the start, since loading the application sets the option to its default.
{:ok, _apps} = Application.ensure_all_started(:ex_unit)
Application.put_env(:ex_unit, :autorun, false)

{:ok, _pid} = StdlibCompileTracer.start_link()
Code.put_compiler_option(:tracers, [StdlibCompileTracer])

helper_path = Path.join(tests_dir, "test_helper.exs")

# Required, so a test file that requires its helper itself doesn't compile it again.
if File.exists?(helper_path), do: Code.require_file(helper_path)

file_modules = Code.compile_file(path)
traced_modules = StdlibCompileTracer.compiled_modules()

# The tracer misses modules the test file creates with Code.eval_string/1 and the like.
missed_modules =
  Enum.reject(file_modules, fn {module, _binary} ->
    List.keymember?(traced_modules, module, 0)
  end)

modules =
  for {module, binary} <- traced_modules ++ missed_modules do
    beam_dir
    |> Path.join("#{module}.beam")
    |> File.write!(binary)

    module
  end

beam_dir
|> Path.join("modules")
|> File.write!(:erlang.term_to_binary(modules))

# The tracer only gets these protocols as they were before, and what the test file loaded is gone with
# this process.
consolidated_protocols =
  for module <- modules,
      function_exported?(module, :__protocol__, 1),
      {:consolidated, types} <- [module.__protocol__(:impls)],
      into: %{},
      do: {module, types}

beam_dir
|> Path.join("consolidated_protocols")
|> File.write!(:erlang.term_to_binary(consolidated_protocols))

# What ExUnit's runner does to pick the tests to run. The filters are the ones of the test helper, so
# they're only known here.
ex_unit_config = ExUnit.configuration()

{include, exclude} =
  ExUnit.Filters.normalize(ex_unit_config[:include], ex_unit_config[:exclude])

skipped =
  for module <- modules,
      function_exported?(module, :__ex_unit__, 0),
      %{async?: async?, group: group} = module.__ex_unit__(:config),
      %{tests: tests} = module.__ex_unit__(),
      test <- tests,
      # ExUnit ignores the group of a module that isn't async.
      runner_tags = %{
        test: test.name,
        module: module,
        async: async?,
        test_group: if(async?, do: group)
      },
      tags = Map.merge(test.tags, runner_tags),
      {_kind, reason} <- [ExUnit.Filters.eval(include, exclude, tags, tests)],
      into: %{},
      do: {{module, test.name}, reason}

beam_dir
|> Path.join("skipped")
|> File.write!(:erlang.term_to_binary(skipped))
