defmodule Mix.Tasks.Holo.Compiler.PageExFunSizesTest do
  # async: false - the task builds the call graph of the whole project, which takes a few
  # seconds alone. Run concurrently with the other compiler task tests and the async suite, the
  # builds contend for the runner's cores - on Windows CI they took up to 56 s, and sometimes ran
  # past the 60 s timeout.
  use Hologram.Test.BasicCase, async: false
  import ExUnit.CaptureIO

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module44
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module52
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module57
  alias Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageExFunSizes.Module1
  alias Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageExFunSizes.Module3
  alias Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageExFunSizes.Module4
  alias Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageExFunSizes.Module5
  alias Mix.Tasks.Holo.Compiler.PageExFunSizes, as: Task

  setup_all do
    {call_graph, gate} = Compiler.build_bundle_pages_graph!(PLT.start())

    [call_graph: call_graph, gate: gate]
  end

  describe "print_sizes/3" do
    test "prints the size of each function, the largest first", %{
      call_graph: call_graph,
      gate: gate
    } do
      output =
        capture_io(fn ->
          assert Task.print_sizes(Module1, call_graph, gate) == :ok
        end)

      expected_pattern =
        normalize_newlines(~S"""
        \[
          \{\{Hologram\.Test\.Fixtures\.Mix\.Tasks\.Holo\.Compiler\.PageExFunSizes\.Module1,
            :"-template/0-fun-0-", 1\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.Mix\.Tasks\.Holo\.Compiler\.PageExFunSizes\.Module1,
            :template, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.LayoutFixture, :template, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.Mix\.Tasks\.Holo\.Compiler\.PageExFunSizes\.Module1,
            :__params__, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.Mix\.Tasks\.Holo\.Compiler\.PageExFunSizes\.Module1,
            :__state__, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.LayoutFixture, :__props__, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.LayoutFixture, :__state__, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.Mix\.Tasks\.Holo\.Compiler\.PageExFunSizes\.Module1,
            :__route__, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.LayoutFixture, :"-template/0-fun-0-", 1\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.Mix\.Tasks\.Holo\.Compiler\.PageExFunSizes\.Module1,
            :__layout_module__, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.Mix\.Tasks\.Holo\.Compiler\.PageExFunSizes\.Module1,
            :__layout_props__, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.Mix\.Tasks\.Holo\.Compiler\.PageExFunSizes\.Module1,
            :__derived__, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.Mix\.Tasks\.Holo\.Compiler\.PageExFunSizes\.Module1,
            :fun_2, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.Mix\.Tasks\.Holo\.Compiler\.PageExFunSizes\.Module1,
            :fun_1, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.LayoutFixture, :__derived__, 0\}, [[:alnum:]]+\},
          \{\{Hologram\.Test\.Fixtures\.LayoutFixture, :init, 2\}, [[:alnum:]]+\}
        \]
        """)

      assert output =~ Regex.compile!(expected_pattern)
    end

    test "lists a reflection function the page's client code calls", %{
      call_graph: call_graph,
      gate: gate
    } do
      output =
        capture_io(fn ->
          assert Task.print_sizes(Module44, call_graph, gate) == :ok
        end)

      assert output =~ "CallGraph.Module24, :__changeset__, 0}"
      refute output =~ "__schema__"
    end

    # Only the String.Chars implementation for a struct the page holds calls the function.
    test "leaves out a reflection function a struct's protocol implementation calls", %{
      call_graph: call_graph,
      gate: gate
    } do
      output =
        capture_io(fn ->
          assert Task.print_sizes(Module57, call_graph, gate) == :ok
        end)

      assert output =~ "CallGraph.Module57"
      refute output =~ "__changeset__"
      refute output =~ "__schema__"
    end

    # The page does not name the struct type the implementation is for, broadcasting code does.
    test "leaves out a reflection function the implementation for a broadcast struct calls", %{
      call_graph: call_graph,
      gate: gate
    } do
      output =
        capture_io(fn ->
          assert Task.print_sizes(Module52, call_graph, gate) == :ok
        end)

      assert output =~ "CallGraph.Module52"
      refute output =~ "__changeset__"
      refute output =~ "__schema__"
    end

    test "lists the compiled functions only", %{call_graph: call_graph, gate: gate} do
      output =
        capture_io(fn ->
          assert Task.print_sizes(Module3, call_graph, gate) == :ok
        end)

      assert output =~ ~r/PageExFunSizes\.Module3,\s+:template, 0\}, \d+\}/
      assert output =~ ~r/\{\{Integer, :digits, 2\}, \d+\}/

      # Ported by hand.
      refute output =~ "ensure_compiled"
    end

    # The error call holds the name of the calling function, so it makes a longer function than a plain
    # call does.
    test "counts the error call in place of a call to a function only the server can run", %{
      call_graph: call_graph,
      gate: gate
    } do
      output =
        capture_io(fn ->
          assert Task.print_sizes(Module4, call_graph, gate) == :ok
        end)

      [_match_1, fun_1_size] =
        Regex.run(~r/PageExFunSizes\.Module4,\s+:fun_1, 1\}, (\d+)\}/, output)

      [_match_2, fun_2_size] =
        Regex.run(~r/PageExFunSizes\.Module4,\s+:fun_2, 1\}, (\d+)\}/, output)

      assert String.to_integer(fun_1_size) > String.to_integer(fun_2_size)
    end

    test "gives the size of the code a build makes of a function that can pause", %{
      call_graph: call_graph,
      gate: gate
    } do
      output =
        capture_io(fn ->
          assert Task.print_sizes(Module5, call_graph, gate) == :ok
        end)

      beam_file =
        Module5
        |> CompiledErlang.beam_path()
        |> File.read!()
        |> BeamFile.read()

      external =
        beam_file.functions
        |> MapSet.new(&{&1.name, &1.arity})
        |> MapSet.delete({:fun_1, 1})

      pausable_js =
        Bytecode.compile(beam_file, Bytecode.families(),
          external: external,
          functions: MapSet.new(fun_1: 1),
          pausable_mfas: MapSet.new([{Module5, :fun_1, 1}]),
          stacktraces?: Hologram.client_stacktraces?()
        )

      assert pausable_js =~ "definePausableFunction"

      assert [_match, size] =
               Regex.run(~r/PageExFunSizes\.Module5,\s+:fun_1, 1\}, (\d+)\}/, output)

      assert String.to_integer(size) == String.length(pausable_js)
    end
  end

  describe "run/1" do
    # The page's init/3 puts an Ecto schema into state, and no client code calls a reflection
    # function on a module it does not name, so the page's bundle holds none of the schema's.
    test "lists no reflection function the page's bundle leaves out" do
      arg = "Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageExFunSizes.Module2"

      output =
        capture_io(fn ->
          assert Task.run([arg]) == :ok
        end)

      assert output =~ "PageExFunSizes.Module2"
      refute output =~ "__changeset__"
      refute output =~ "__schema__"
    end
  end
end
