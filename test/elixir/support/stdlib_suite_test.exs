defmodule Hologram.Test.StdlibSuiteTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.StdlibSuite

  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Stdlib.ConsolidatedProtocol
  alias Hologram.Test.Fixtures.Stdlib.Evaluated
  alias Hologram.Test.Fixtures.Stdlib.FirstByName
  alias Hologram.Test.Fixtures.Stdlib.Helper
  alias Hologram.Test.Fixtures.Stdlib.ListedStruct
  alias Hologram.Test.Fixtures.Stdlib.Required
  alias Hologram.Test.Fixtures.Stdlib.SecondByName
  alias Hologram.Test.Fixtures.Stdlib.SkippedCases
  alias Hologram.Test.Fixtures.Stdlib.SkippedModule
  alias Hologram.Test.Fixtures.Stdlib.StructWithImpl
  alias Hologram.Test.StdlibSuite

  @moduletag :skip_on_windows
  @moduletag :tmp_dir

  @consolidated_protocol_path Path.join(@fixtures_dir, "stdlib/consolidated_protocol_cases.exs")
  @elixir_path Path.join(@fixtures_dir, "stdlib/ex_unit_cases.exs")
  @protocol_path Path.join(@fixtures_dir, "stdlib/protocol_cases.exs")
  @skipped_path Path.join(@fixtures_dir, "stdlib/skipped_cases.exs")
  @otp_path Path.join(@fixtures_dir, "stdlib/fixture_SUITE.erl")

  setup %{tmp_dir: tmp_dir} do
    beam_dir = Path.join(tmp_dir, "beams")

    on_exit(fn ->
      Code.delete_path(beam_dir)

      for module <- [
            :fixture_SUITE,
            :fixture_direct,
            :fixture_indirect,
            :fixture_named,
            Evaluated,
            FirstByName,
            Helper,
            Required,
            SecondByName,
            SkippedCases,
            SkippedModule
          ] do
        :code.purge(module)
        :code.delete(module)
        :code.purge(module)
      end
    end)

    [beam_dir: beam_dir]
  end

  describe "compile_elixir!/3" do
    test "gives the modules and their cases in source order", %{beam_dir: beam_dir} do
      assert compile_elixir!(@elixir_path, beam_dir) == %StdlibSuite{
               kind: :elixir,
               modules: [Helper, Required, SecondByName, FirstByName, Evaluated],
               beam_dir: beam_dir,
               cases: [
                 %{module: SecondByName, name: :"test top level", groups: []},
                 %{module: SecondByName, name: :"test block described", groups: []},
                 %{module: SecondByName, name: :"test failing", groups: []},
                 %{module: FirstByName, name: :"test in the other module", groups: []}
               ],
               callbacks: []
             }
    end

    test "puts the modules on the code path", %{beam_dir: beam_dir} do
      %{modules: modules} = compile_elixir!(@elixir_path, beam_dir)

      for module <- modules do
        assert to_string(:code.which(module)) == Path.join(beam_dir, "#{module}.beam")
      end
    end

    test "doesn't run the tests", %{beam_dir: beam_dir, tmp_dir: tmp_dir} do
      marker_path = Path.join(tmp_dir, "ran")
      path = Path.join(tmp_dir, "marking.exs")

      File.write!(path, """
      ExUnit.start()

      defmodule #{inspect(FirstByName)} do
        use ExUnit.Case
        test "marks", do: File.write!(#{inspect(marker_path)}, "")
      end
      """)

      compile_elixir!(path, beam_dir)

      refute File.exists?(marker_path)
    end

    test "doesn't register the modules with the running ExUnit", %{beam_dir: beam_dir} do
      compile_elixir!(@elixir_path, beam_dir)

      server_state = :sys.get_state(ExUnit.Server)

      refute inspect(server_state, limit: :infinity) =~ "Fixtures.Stdlib"
    end

    test "compiles a file with no test helper beside it", %{beam_dir: beam_dir, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "no_helper.exs")

      File.write!(path, """
      defmodule #{inspect(FirstByName)} do
        use ExUnit.Case
        test "only one", do: :ok
      end
      """)

      assert %{modules: [FirstByName], cases: [%{module: FirstByName, name: :"test only one"}]} =
               compile_elixir!(path, beam_dir)
    end

    test "loads the test helper in the given folder of the tests before a file in a subfolder", %{
      beam_dir: beam_dir,
      tmp_dir: tmp_dir
    } do
      tests_dir = Path.join(tmp_dir, "tests")
      path = Path.join(tests_dir, "nested/deeper/importing.exs")

      path
      |> Path.dirname()
      |> File.mkdir_p!()

      tests_dir
      |> Path.join("test_helper.exs")
      |> File.write!("""
      ExUnit.start()

      defmodule #{inspect(Helper)} do
        def helper_name, do: "from helper"
      end
      """)

      # The import expands before the file's own code runs, so the file can't require the helper in
      # time.
      File.write!(path, """
      Code.require_file("../../test_helper.exs", __DIR__)

      import #{inspect(Helper)}

      defmodule #{inspect(FirstByName)} do
        use ExUnit.Case
        test helper_name(), do: :ok
      end
      """)

      assert %{
               modules: [Helper, FirstByName],
               cases: [%{module: FirstByName, name: :"test from helper"}]
             } = compile_elixir!(path, beam_dir, tests_dir)
    end

    test "gives the tests that ExUnit's tags and the test helper leave out", %{beam_dir: beam_dir} do
      assert compile_elixir!(@skipped_path, beam_dir).skipped == %{
               {SkippedCases, :"test skipped"} => "due to skip tag",
               {SkippedCases, :"test skipped with a reason"} => "my reason",
               {SkippedCases, :"test left out"} => "due to left_out filter",
               {SkippedCases, :"test brought back, but skipped"} => "due to skip tag",
               {SkippedModule, :"test in a skipped module"} => "due to skip tag"
             }
    end

    test "leaves out tests by the tags ExUnit's runner adds", %{
      beam_dir: beam_dir,
      tmp_dir: tmp_dir
    } do
      tmp_dir
      |> Path.join("test_helper.exs")
      |> File.write!("""
      ExUnit.start(exclude: [test: :"test by name", test_group: :my_group, async: false])
      """)

      path = Path.join(tmp_dir, "runner_tags.exs")

      # ExUnit ignores the group of a module that isn't async.
      File.write!(path, """
      defmodule #{inspect(FirstByName)} do
        use ExUnit.Case, async: true
        test "by name", do: :ok
        test "other", do: :ok
      end

      defmodule #{inspect(SecondByName)} do
        use ExUnit.Case, async: true, group: :my_group
        test "by group", do: :ok
      end

      defmodule #{inspect(SkippedCases)} do
        use ExUnit.Case, async: false, group: :my_group
        test "by async", do: :ok
      end
      """)

      assert compile_elixir!(path, beam_dir).skipped == %{
               {FirstByName, :"test by name"} => "due to test filter",
               {SecondByName, :"test by group"} => "due to test_group filter",
               {SkippedCases, :"test by async"} => "due to async filter"
             }
    end

    test "consolidates the protocols the suite implements, and only those", %{beam_dir: beam_dir} do
      {:consolidated, project_types} = String.Chars.__protocol__(:impls)

      suite = compile_elixir!(@protocol_path, beam_dir)
      on_exit(fn -> unload(suite) end)

      dir = Path.join(beam_dir, "consolidated")
      beam_path = Path.join(dir, "Elixir.String.Chars.beam")

      assert to_string(Reflection.list_consolidated_beams()[String.Chars]) == beam_path
      assert consolidated_types(beam_path) == Enum.sort([StructWithImpl | project_types])

      # The suite defines a protocol of its own too.
      assert File.ls!(dir) == ["Elixir.String.Chars.beam"]
    end

    test "consolidates a protocol the suite consolidates itself, with the types it gave", %{
      beam_dir: beam_dir
    } do
      suite = compile_elixir!(@consolidated_protocol_path, beam_dir)
      on_exit(fn -> unload(suite) end)

      assert suite.consolidated_protocols == [ConsolidatedProtocol]

      dir = Path.join(beam_dir, "consolidated")
      beam_path = Path.join(dir, "#{ConsolidatedProtocol}.beam")

      assert to_string(Reflection.list_consolidated_beams()[ConsolidatedProtocol]) == beam_path

      # The suite implements the protocol for another struct too.
      assert consolidated_types(beam_path) == [ListedStruct]

      # The suite defines and implements a protocol it doesn't consolidate too.
      assert File.ls!(dir) == ["#{ConsolidatedProtocol}.beam"]
    end

    test "makes no dir for a suite that implements no protocols", %{beam_dir: beam_dir} do
      compile_elixir!(@elixir_path, beam_dir)

      refute beam_dir
             |> Path.join("consolidated")
             |> File.exists?()
    end

    test "gives the cases of a parameterized module once per parameter set, set by set", %{
      beam_dir: beam_dir,
      tmp_dir: tmp_dir
    } do
      path = Path.join(tmp_dir, "parameterized.exs")

      File.write!(path, """
      defmodule #{inspect(FirstByName)} do
        use ExUnit.Case, parameterize: [%{b: :x, a: 1}, %{a: 2}]
        test "first", do: :ok
        test "second", do: :ok
      end

      defmodule #{inspect(SecondByName)} do
        use ExUnit.Case
        test "first", do: :ok
      end

      defmodule #{inspect(Evaluated)} do
        use ExUnit.Case, parameterize: []
        test "never runs", do: :ok
      end
      """)

      first_set = %{id: 1, name: :"%{a: 1, b: :x}"}
      second_set = %{id: 2, name: :"%{a: 2}"}

      assert compile_elixir!(path, beam_dir).cases == [
               %{module: FirstByName, name: :"test first", groups: [first_set]},
               %{module: FirstByName, name: :"test second", groups: [first_set]},
               %{module: FirstByName, name: :"test first", groups: [second_set]},
               %{module: FirstByName, name: :"test second", groups: [second_set]},
               %{module: SecondByName, name: :"test first", groups: []}
             ]
    end

    test "raises with the compile error", %{beam_dir: beam_dir, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "broken.exs")
      File.write!(path, "defmodule Broken do\n  def f, do: missing_variable\nend\n")

      error = assert_raise RuntimeError, fn -> compile_elixir!(path, beam_dir) end

      assert error.message =~ "compiling #{path} failed with exit status 1:"
      assert error.message =~ ~s/undefined variable "missing_variable"/
    end
  end

  describe "compile_otp!/3" do
    test "gives the cases of all/0 once per group they're in, each place of a group with its own id",
         %{beam_dir: beam_dir} do
      outer = %{id: 1, name: :outer}
      first_flat = %{id: 4, name: :flat}
      second_flat = %{id: 5, name: :flat}
      overridden = %{id: 7, name: :overridden}

      assert compile_otp!(@otp_path, beam_dir) == %StdlibSuite{
               kind: :otp,
               modules: [:fixture_SUITE],
               beam_dir: beam_dir,
               cases: [
                 fixture_case(:first, []),
                 fixture_case(:in_outer, [outer]),
                 fixture_case(:in_inner, [outer, %{id: 2, name: :inner}]),
                 fixture_case(:in_no_props, [outer, %{id: 3, name: :no_props}]),
                 fixture_case(:in_flat, [outer, first_flat]),
                 fixture_case(:first, [outer, first_flat]),
                 fixture_case(:with_props, []),
                 fixture_case(:in_flat, [second_flat]),
                 fixture_case(:first, [second_flat]),
                 fixture_case(:in_top_no_props, [%{id: 6, name: :top_no_props}]),
                 fixture_case(:in_overridden, [overridden, %{id: 8, name: :nested}])
               ],
               callbacks: [
                 init_per_suite: 1,
                 end_per_suite: 1,
                 init_per_group: 2,
                 end_per_group: 2,
                 init_per_testcase: 2,
                 end_per_testcase: 2
               ]
             }
    end

    test "gives a case listed twice in one group twice", %{beam_dir: beam_dir, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "fixture_SUITE.erl")

      File.write!(path, """
      -module(fixture_SUITE).
      -export([all/0, groups/0, my_case/1]).
      all() -> [{group, my_group}].
      groups() -> [{my_group, [], [my_case, my_case]}].
      my_case(_Config) -> ok.
      """)

      suite_case = fixture_case(:my_case, [%{id: 1, name: :my_group}])

      assert %{cases: [^suite_case, ^suite_case]} = compile_otp!(path, beam_dir)
    end

    test "gives only the callbacks the suite exports", %{beam_dir: beam_dir, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "fixture_SUITE.erl")

      # Common Test doesn't call the ones with another arity.
      File.write!(path, """
      -module(fixture_SUITE).
      -export([all/0, end_per_testcase/1, end_per_testcase/2, init_per_testcase/3]).
      all() -> [].
      end_per_testcase(_Config) -> ok.
      end_per_testcase(_Name, _Config) -> ok.
      init_per_testcase(_Name, _Config, _Other) -> ok.
      """)

      assert %{callbacks: [end_per_testcase: 2]} = compile_otp!(path, beam_dir)
    end

    test "puts the module on the code path", %{beam_dir: beam_dir} do
      compile_otp!(@otp_path, beam_dir)

      assert to_string(:code.which(:fixture_SUITE)) == Path.join(beam_dir, "fixture_SUITE.beam")
    end

    test "compiles a suite with no groups/0", %{beam_dir: beam_dir, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "fixture_SUITE.erl")

      File.write!(path, """
      -module(fixture_SUITE).
      -export([all/0, only_one/1]).
      all() -> [only_one].
      only_one(_Config) -> ok.
      """)

      assert %{cases: [%{module: :fixture_SUITE, name: :only_one, groups: []}]} =
               compile_otp!(path, beam_dir)
    end

    test "compiles the helpers beside the suite, but no other suite", %{
      beam_dir: beam_dir,
      tmp_dir: tmp_dir
    } do
      suite = compile_with_helpers!(tmp_dir, beam_dir)

      assert %{modules: [:fixture_SUITE], helpers: [:fixture_direct, :fixture_indirect]} = suite

      assert beam_dir
             |> File.ls!()
             |> Enum.sort() == [
               "fixture_SUITE.beam",
               "fixture_direct.beam",
               "fixture_indirect.beam"
             ]
    end

    test "compiles a helper that isn't beside the suite from the emulator's tests", %{
      beam_dir: beam_dir,
      tmp_dir: tmp_dir
    } do
      stdlib_dir = Path.join(tmp_dir, "lib/stdlib/test")
      emulator_dir = Path.join(tmp_dir, "erts/emulator/test")

      # The suite's own dir wins, also for a helper that one from the other dir calls.
      write_modules!([
        {stdlib_dir, :fixture_SUITE, "fixture_direct:run()"},
        {stdlib_dir, :fixture_indirect, "beside_suite"},
        {emulator_dir, :fixture_direct, "fixture_indirect:run()"},
        {emulator_dir, :fixture_indirect, "in_emulator"}
      ])

      %{modules: [suite_module], helpers: helpers} =
        stdlib_dir
        |> Path.join("fixture_SUITE.erl")
        |> compile_otp!(beam_dir)

      assert helpers == [:fixture_direct, :fixture_indirect]
      assert suite_module.run() == :beside_suite
    end

    test "compiles the called modules beside the suite or in its data dir, with their helpers", %{
      beam_dir: beam_dir,
      tmp_dir: tmp_dir
    } do
      write_modules!([
        {tmp_dir, :fixture_SUITE, "ok"},
        {tmp_dir, :fixture_named, "beside_suite"},
        {Path.join(tmp_dir, "fixture_SUITE_data"), :fixture_direct, "fixture_indirect:run()"},
        {Path.join(tmp_dir, "fixture_SUITE_data"), :fixture_indirect, "in_data_dir"}
      ])

      called = [:fixture_named, :fixture_direct]

      suite =
        tmp_dir
        |> Path.join("fixture_SUITE.erl")
        |> compile_otp!(beam_dir, called)

      assert %{
               modules: [:fixture_SUITE],
               called: ^called,
               helpers: [:fixture_named, :fixture_direct, :fixture_indirect]
             } = suite

      assert Enum.map(called, & &1.run()) == [:beside_suite, :in_data_dir]
    end

    test "leaves out the called modules that have no source there, or are compiled already", %{
      beam_dir: beam_dir,
      tmp_dir: tmp_dir
    } do
      write_modules!([
        {tmp_dir, :fixture_SUITE, "fixture_direct:run()"},
        {tmp_dir, :fixture_direct, "ok"}
      ])

      called = [:fixture_SUITE, :fixture_direct, :gen_server]

      assert %{modules: [:fixture_SUITE], called: ^called, helpers: [:fixture_direct]} =
               tmp_dir
               |> Path.join("fixture_SUITE.erl")
               |> compile_otp!(beam_dir, called)
    end

    test "leaves out a module in the suite's data dir that isn't one of the called modules", %{
      beam_dir: beam_dir,
      tmp_dir: tmp_dir
    } do
      write_modules!([
        {tmp_dir, :fixture_SUITE, "fixture_direct:run()"},
        {Path.join(tmp_dir, "fixture_SUITE_data"), :fixture_direct, "undefined_function()"}
      ])

      assert %{modules: [:fixture_SUITE], helpers: []} =
               tmp_dir
               |> Path.join("fixture_SUITE.erl")
               |> compile_otp!(beam_dir)
    end

    test "takes a helper from the suite's dir, its data dir, property_test, then the emulator's",
         %{
           beam_dir: beam_dir,
           tmp_dir: tmp_dir
         } do
      suite_dir = Path.join(tmp_dir, "lib/stdlib/test")
      data_dir = Path.join(suite_dir, "fixture_SUITE_data")
      property_dir = Path.join(suite_dir, "property_test")
      emulator_dir = Path.join(tmp_dir, "erts/emulator/test")

      write_modules!([
        {suite_dir, :fixture_SUITE, "ok"},
        {suite_dir, :fixture_named, "beside_suite"},
        {data_dir, :fixture_named, "in_data_dir"},
        {data_dir, :fixture_direct, "in_data_dir"},
        {property_dir, :fixture_direct, "in_property_test"},
        {property_dir, :fixture_property, "in_property_test"},
        {emulator_dir, :fixture_property, "in_emulator"},
        {emulator_dir, :fixture_indirect, "in_emulator"}
      ])

      called = [:fixture_named, :fixture_direct, :fixture_property, :fixture_indirect]

      suite_dir
      |> Path.join("fixture_SUITE.erl")
      |> compile_otp!(beam_dir, called)

      assert Enum.map(called, & &1.run()) ==
               [:beside_suite, :in_data_dir, :in_property_test, :in_emulator]
    end

    test "compiles the helpers in the property_test dir for PropEr, but no others", %{
      beam_dir: beam_dir,
      tmp_dir: tmp_dir
    } do
      property_dir = Path.join(tmp_dir, "property_test")

      # The suite's own dir wins. One helper is called by the suite, one by its name only, and one by
      # another helper.
      write_modules!([
        {tmp_dir, :fixture_SUITE, "{fixture_direct:run(), ?TOOL}"},
        {tmp_dir, :fixture_indirect, "{beside_suite, ?TOOL}"},
        {property_dir, :fixture_direct, "{fixture_indirect:run(), ?TOOL}"},
        {property_dir, :fixture_indirect, "{in_property_test, ?TOOL}"},
        {property_dir, :fixture_named, "{in_property_test, ?TOOL}"}
      ])

      %{modules: [suite_module], helpers: helpers} =
        tmp_dir
        |> Path.join("fixture_SUITE.erl")
        |> compile_otp!(beam_dir, [:fixture_named])

      assert helpers == [:fixture_direct, :fixture_indirect, :fixture_named]
      assert suite_module.run() == {{{:beside_suite, :none}, :proper}, :none}
      assert Enum.map([:fixture_named], & &1.run()) == [{:in_property_test, :proper}]
    end

    test "puts the generators for PropEr on the code path", %{beam_dir: beam_dir} do
      compile_otp!(@otp_path, beam_dir)

      assert Code.ensure_loaded?(:ct_proper_ext)
    end

    test "raises with the compile errors", %{beam_dir: beam_dir, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "broken_SUITE.erl")
      File.write!(path, "-module(broken_SUITE).\n-export([all/0]).\nall() -> Missing.\n")

      error = assert_raise RuntimeError, fn -> compile_otp!(path, beam_dir) end

      assert error.message ==
               "compiling #{path} failed:\n#{path}:3:10: variable 'Missing' is unbound\n"
    end
  end

  test "unload/1 purges the suite's modules and helpers", %{beam_dir: beam_dir, tmp_dir: tmp_dir} do
    suite = compile_with_helpers!(tmp_dir, beam_dir)
    modules = [:fixture_SUITE, :fixture_direct, :fixture_indirect]

    for module <- modules, do: Code.ensure_loaded!(module)

    assert unload(suite) == :ok

    for module <- modules, do: refute(Code.ensure_loaded?(module))
  end

  test "unload/1 gives the project's protocols back to the compiler", %{beam_dir: beam_dir} do
    project_path = Reflection.list_consolidated_beams()[String.Chars]
    assert project_path

    suite = compile_elixir!(@protocol_path, beam_dir)
    on_exit(fn -> unload(suite) end)

    suite_path = Path.join(beam_dir, "consolidated/Elixir.String.Chars.beam")
    assert to_string(Reflection.list_consolidated_beams()[String.Chars]) == suite_path

    assert unload(suite) == :ok
    assert Reflection.list_consolidated_beams()[String.Chars] == project_path
  end

  # The suite calls a helper and another suite. The helper calls a second one, which calls it back.
  defp compile_with_helpers!(tmp_dir, beam_dir) do
    sources = [
      fixture_SUITE: "run() -> {fixture_direct:run(), other_SUITE:run()}.",
      fixture_direct: "run() -> fixture_indirect:run().",
      fixture_indirect: "run() -> fixture_direct:run().",
      other_SUITE: "run() -> ok."
    ]

    for {module, source} <- sources do
      tmp_dir
      |> Path.join("#{module}.erl")
      |> File.write!("-module(#{module}).\n-export([all/0, run/0]).\nall() -> [].\n#{source}\n")
    end

    tmp_dir
    |> Path.join("fixture_SUITE.erl")
    |> compile_otp!(beam_dir)
  end

  # Reads the types from the beam's debug info, since loading the beam would replace the protocol the
  # VM uses.
  defp consolidated_types(beam_path) do
    {:ok, {_module, [debug_info: {:debug_info_v1, _backend, {:elixir_v1, module_map, _specs}}]}} =
      beam_path
      |> String.to_charlist()
      |> :beam_lib.chunks([:debug_info])

    {_name_arity, _kind, _meta, clauses} =
      List.keyfind!(module_map.definitions, {:__protocol__, 1}, 0)

    Enum.find_value(clauses, fn
      {_meta, [:impls], [], {:consolidated, types}} -> types
      _clause -> nil
    end)
  end

  defp fixture_case(name, groups), do: %{module: :fixture_SUITE, name: name, groups: groups}

  # Writes each module, given with its dir and the body of its run/0, to a file. It has no cases. The
  # body can use the macro TOOL, which tells whether the module is compiled for PropEr.
  defp write_modules!(sources) do
    for {dir, module, body} <- sources do
      File.mkdir_p!(dir)

      dir
      |> Path.join("#{module}.erl")
      |> File.write!("""
      -module(#{module}).
      -export([all/0, run/0]).
      -ifdef(PROPER).
      -define(TOOL, proper).
      -else.
      -define(TOOL, none).
      -endif.
      all() -> [].
      run() -> #{body}.
      """)
    end
  end
end
