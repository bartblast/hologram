defmodule Mix.Tasks.Holo.Compiler.PageToMfaPathsTest do
  # async: false - the task builds the call graph of the whole project, which takes a few
  # seconds alone. Run concurrently with the other compiler task tests and the async suite, the
  # builds contend for the runner's cores - on Windows CI they took up to 56 s, and sometimes ran
  # past the 60 s timeout.
  use Hologram.Test.BasicCase, async: false
  import ExUnit.CaptureIO
  alias Mix.Tasks.Holo.Compiler.PageToMfaPaths, as: Task

  describe "run/1" do
    test "prints the path to the destination" do
      page_module_arg = "Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module1"

      dest_mfa_arg =
        "{Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module3, :fun_3c, 0}"

      output =
        capture_io(fn ->
          assert Task.run([page_module_arg, dest_mfa_arg]) == :ok
        end)

      expected =
        normalize_newlines("""

        {Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module1, :template, 0} -> {Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module3, :fun_3c, 0}
        [{Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module1, :template, 0}, {Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module1, :"-template/0-fun-0-", 1}, {Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module1, :fun_1a, 0}, {Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module2, :fun_2b, 0}, {Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module3, :fun_3c, 0}]

        """)

      assert output == expected
    end

    test "follows the calls of compiled Erlang functions" do
      page_module_arg = "Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module4"

      output =
        capture_io(fn ->
          assert Task.run([page_module_arg, "{:queue, :get, 2}"]) == :ok
        end)

      expected =
        normalize_newlines("""

        {Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module4, :template, 0} -> {:queue, :get, 2}
        [{Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module4, :template, 0}, {Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module4, :"-template/0-fun-0-", 1}, {Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module4, :fun_4a, 1}, {:queue, :get, 1}, {:queue, :get, 2}]

        """)

      assert output == expected
    end

    test "prints nothing for a function the page leaves out, though the call graph has a path to it" do
      page_module_arg = "Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module5"

      output =
        capture_io(fn ->
          assert Task.run([page_module_arg, "{:io_lib_pretty, :print, 2}"]) == :ok
        end)

      assert output == ""
    end

    test "prints the path through a gated call when the page needs the function" do
      page_module_arg = "Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module6"

      output =
        capture_io(fn ->
          assert Task.run([page_module_arg, "{:io_lib_pretty, :print, 2}"]) == :ok
        end)

      assert output =~
               "{Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module6, :template, 0} -> {:io_lib_pretty, :print, 2}"

      assert output =~ "{:gated_call, "
    end

    test "prints no path through a function that only the server can run" do
      page_module_arg = "Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module7"

      output =
        capture_io(fn ->
          assert Task.run([page_module_arg, "{:inet, :tcp_close, 1}"]) == :ok
        end)

      assert output =~ ":fun_7c, 1}, {:inet, :tcp_close, 1}]"
      refute output =~ ":gen_tcp"
    end
  end
end
