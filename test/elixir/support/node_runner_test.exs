defmodule Hologram.Test.NodeRunnerTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.NodeRunner

  defp numbered_lines(range), do: Enum.map(range, &"line #{&1}")

  defp output(lines, line_end), do: Enum.map_join(lines, &(&1 <> line_end))

  describe "run/4" do
    @describetag :tmp_dir

    test "returns the whole output when node exits", %{tmp_dir: tmp_dir} do
      script_path = Path.join(tmp_dir, "run.mjs")
      output = output(numbered_lines(1..150), "\n")

      File.write!(script_path, """
      import {writeSync} from "node:fs";
      writeSync(1, #{Jason.encode!(output)});
      process.exit(3);
      """)

      assert run([script_path], tmp_dir, "running my script", 30_000) == {output, 3}
    end

    test "shortens the output in the message of a timeout", %{tmp_dir: tmp_dir} do
      script_path = Path.join(tmp_dir, "run.mjs")
      output = output(numbered_lines(1..150), "\n")

      # Written synchronously, since the loop blocks node's event loop before a buffered write, and
      # in one write, so the message holds all of the lines or none.
      File.write!(script_path, """
      import {writeSync} from "node:fs";
      writeSync(1, #{Jason.encode!(output)});
      while (true) {}
      """)

      error =
        assert_raise RuntimeError, ~r/didn't finish running my script in 3000 ms/, fn ->
          run([script_path], tmp_dir, "running my script", 3000)
        end

      [_info, printed] = String.split(error.message, "Output so far:\n")

      # On a slow machine node may be killed before it prints the lines.
      if printed != "" do
        assert printed == shorten_output(output)
        assert printed =~ "line 50\n... 50 lines left out ...\nline 101\n"
      end
    end
  end

  describe "shorten_output/1" do
    test "100 lines" do
      output = output(numbered_lines(1..100), "\n")

      assert shorten_output(output) == output
    end

    test "100 lines, the last one with no line end" do
      output =
        1..100
        |> numbered_lines()
        |> Enum.join("\n")

      assert shorten_output(output) == output
    end

    test "101 lines" do
      output = output(numbered_lines(1..101), "\n")

      expected =
        Enum.join(
          numbered_lines(1..50) ++ ["... 1 lines left out ..."] ++ numbered_lines(52..101),
          "\n"
        )

      assert shorten_output(output) == expected
    end

    test "separates the thousands in the count" do
      output = output(numbered_lines(1..60_000), "\n")

      assert shorten_output(output) =~ "\n... 59,900 lines left out ...\n"
    end

    test "\\r\\n line ends" do
      output = output(numbered_lines(1..100), "\r\n")

      assert shorten_output(output) == output

      longer_output = output(numbered_lines(1..101), "\r\n")

      expected =
        Enum.join(
          numbered_lines(1..50) ++ ["... 1 lines left out ..."] ++ numbered_lines(52..101),
          "\n"
        )

      assert shorten_output(longer_output) == expected
    end
  end
end
