defmodule Hologram.Test.StdlibSuiteTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.StdlibSuite

  alias Hologram.Test.Fixtures.Stdlib.Evaluated
  alias Hologram.Test.Fixtures.Stdlib.FirstByName
  alias Hologram.Test.Fixtures.Stdlib.Helper
  alias Hologram.Test.Fixtures.Stdlib.Required
  alias Hologram.Test.Fixtures.Stdlib.SecondByName
  alias Hologram.Test.StdlibSuite

  @moduletag :skip_on_windows
  @moduletag :tmp_dir

  @elixir_path Path.join(@fixtures_dir, "stdlib/ex_unit_cases.exs")
  @otp_path Path.join(@fixtures_dir, "stdlib/fixture_SUITE.erl")

  setup %{tmp_dir: tmp_dir} do
    beam_dir = Path.join(tmp_dir, "beams")

    on_exit(fn ->
      Code.delete_path(beam_dir)

      for module <- [:fixture_SUITE, Evaluated, FirstByName, Helper, Required, SecondByName] do
        :code.purge(module)
        :code.delete(module)
        :code.purge(module)
      end
    end)

    [beam_dir: beam_dir]
  end

  describe "compile_elixir!/2" do
    test "gives the modules and their cases in source order", %{beam_dir: beam_dir} do
      assert compile_elixir!(@elixir_path, beam_dir) == %StdlibSuite{
               kind: :elixir,
               modules: [Helper, Required, SecondByName, FirstByName, Evaluated],
               beam_dir: beam_dir,
               cases: [
                 {SecondByName, :"test top level"},
                 {SecondByName, :"test block described"},
                 {SecondByName, :"test failing"},
                 {FirstByName, :"test in the other module"}
               ]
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

      assert %{modules: [FirstByName], cases: [{FirstByName, :"test only one"}]} =
               compile_elixir!(path, beam_dir)
    end

    test "raises with the compile error", %{beam_dir: beam_dir, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "broken.exs")
      File.write!(path, "defmodule Broken do\n  def f, do: missing_variable\nend\n")

      error = assert_raise RuntimeError, fn -> compile_elixir!(path, beam_dir) end

      assert error.message =~ "compiling #{path} failed with exit status 1:"
      assert error.message =~ ~s/undefined variable "missing_variable"/
    end
  end

  describe "compile_otp!/2" do
    test "gives each case of all/0 and its groups once", %{beam_dir: beam_dir} do
      assert compile_otp!(@otp_path, beam_dir) == %StdlibSuite{
               kind: :otp,
               modules: [:fixture_SUITE],
               beam_dir: beam_dir,
               cases: [
                 {:fixture_SUITE, :first},
                 {:fixture_SUITE, :in_outer},
                 {:fixture_SUITE, :in_inner},
                 {:fixture_SUITE, :in_no_props},
                 {:fixture_SUITE, :in_flat},
                 {:fixture_SUITE, :with_props},
                 {:fixture_SUITE, :in_top_no_props},
                 {:fixture_SUITE, :in_overridden}
               ]
             }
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

      assert %{cases: [{:fixture_SUITE, :only_one}]} = compile_otp!(path, beam_dir)
    end

    test "raises with the compile errors", %{beam_dir: beam_dir, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "broken_SUITE.erl")
      File.write!(path, "-module(broken_SUITE).\n-export([all/0]).\nall() -> Missing.\n")

      error = assert_raise RuntimeError, fn -> compile_otp!(path, beam_dir) end

      assert error.message ==
               "compiling #{path} failed:\n#{path}:3:10: variable 'Missing' is unbound\n"
    end
  end
end
