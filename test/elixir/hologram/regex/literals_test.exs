defmodule Hologram.Regex.LiteralsTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Regex, as: HologramRegex
  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.Fixtures.Regex.Module1

  # Runs the regex literals of an Elixir module on the client, with its JS compiled from its BEAM
  # file and from its IR. The regex compiler is unset, so a literal that isn't parsed at build time
  # fails.

  @moduletag :tmp_dir

  @compiler_unset_js "ERTS.regexCompiler = null;"

  @caller """
  -module(regex_literals_caller).
  -export([call/3]).

  call(Module, Function, Args) -> apply(Module, Function, Args).
  """

  # The module without the functions Hologram ports by hand, as a build compiles it.
  defp re_beam_file do
    {_module, binary, _path} = :code.get_object_code(:re)
    beam_file = BeamFile.read(binary)
    ported = [compile: 1, compile: 2, import: 1, inspect: 2, run: 2, run: 3, version: 0]

    %{
      beam_file
      | exports: MapSet.difference(beam_file.exports, MapSet.new(ported)),
        functions: Enum.reject(beam_file.functions, &({&1.name, &1.arity} in ported))
    }
  end

  defp run(calls, build, tmp_dir, setup_js \\ @compiler_unset_js) do
    opts =
      case build do
        :beam ->
          {_module, binary, _path} = :code.get_object_code(Module1)
          [other_modules: [binary, re_beam_file()], setup_js: setup_js]

        :ir ->
          [
            other_modules: [re_beam_file()],
            setup_js: BytecodeRunner.ir_js([Module1]) <> "\n" <> setup_js
          ]
      end

    calls = for {function, args} <- calls, do: {:call, [Module1, function, args]}

    @caller
    |> BytecodeRunner.compile_erlang()
    |> BytecodeRunner.run_js(calls, tmp_dir, opts)
  end

  for build <- [:beam, :ir] do
    describe "module compiled from its #{String.upcase(to_string(build))}" do
      @describetag build: build

      test "matches like on the server", %{build: build, tmp_dir: tmp_dir} do
        calls = [
          exported_equal?: [],
          run_exported: ["xAB"],
          run_exported: ["x"],
          run_exported_non_ascii: ["aé"],
          run_exported_utf_verb: ["é"],
          run_plain: ["xAB"],
          run_plain_non_ascii: ["aé"]
        ]

        expected = for {function, args} <- calls, do: {:ok, apply(Module1, function, args)}

        assert run(calls, build, tmp_dir) == expected
      end

      test "gives exported patterns equal to the ones compiled from a string on the client", %{
        build: build,
        tmp_dir: tmp_dir
      } do
        calls = [
          exported_equal_to_compiled?: ["(a)b"],
          exported_equal_to_compiled?: ["(a)c"]
        ]

        assert run(calls, build, tmp_dir, "") == [{:ok, true}, {:ok, false}]
      end

      test "holds exported patterns in the client's form, which the server imports", %{
        build: build,
        tmp_dir: tmp_dir
      } do
        functions = [
          :exported_from_attribute,
          :exported_inline,
          :exported_non_ascii,
          :exported_utf_verb
        ]

        results = run(Enum.map(functions, &{&1, []}), build, tmp_dir)

        for {function, result} <- Enum.zip(functions, results) do
          assert {:ok, client_pattern} = result

          exported = apply(Module1, function, [])

          assert client_pattern == HologramRegex.to_client_pattern(exported)
          assert client_pattern != exported

          for subject <- ["xAB", "aé", "é"] do
            assert :re.run(subject, :re.import(client_pattern)) ==
                     :re.run(subject, :re.import(exported))
          end
        end
      end

      test "raises like on the server where an exported pattern isn't taken", %{
        build: build,
        tmp_dir: tmp_dir
      } do
        calls = [
          compile_exported: [],
          inspect_exported: [],
          replace_exported: ["ab"],
          run_bare: ["ab"],
          split_exported: ["ab"]
        ]

        for {function, args} <- calls do
          assert_raise ArgumentError, fn -> apply(Module1, function, args) end
        end

        assert run(calls, build, tmp_dir) == List.duplicate({:error, :error, :badarg}, 5)
      end
    end
  end
end
