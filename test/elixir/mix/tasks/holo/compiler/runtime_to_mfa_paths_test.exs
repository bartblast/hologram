defmodule Mix.Tasks.Holo.Compiler.RuntimeToMfaPathsTest do
  # async: false - the task builds the call graph of the whole project, which takes a few
  # seconds alone. Run concurrently with the other compiler task tests and the async suite, the
  # builds contend for the runner's cores - on Windows CI they took up to 56 s, and sometimes ran
  # past the 60 s timeout.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO

  alias Mix.Tasks.Holo.Compiler.RuntimeToMfaPaths, as: Task

  describe "run/1" do
    test "destination included in the runtime" do
      output = capture_io(fn -> Task.run(["{String.Chars, :impl_for!, 1}"]) end)

      expected =
        normalize_newlines("""
        {String.Chars, :to_string, 1} -> {String.Chars, :impl_for!, 1}
        [{String.Chars, :to_string, 1}, {String.Chars, :impl_for!, 1}]
        """)

      assert String.contains?(output, expected)
    end

    test "destination not included in the runtime" do
      output =
        capture_io(fn ->
          Task.run([
            "{String.Chars.Hologram.Test.Fixtures.Compiler.CallGraph.Module12, :to_string, 1}"
          ])
        end)

      assert output == ""
    end
  end
end
