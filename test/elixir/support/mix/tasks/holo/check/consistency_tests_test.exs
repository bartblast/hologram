defmodule Mix.Tasks.Holo.Check.ConsistencyTestsTest do
  use Hologram.Test.BasicCase, async: true
  import ExUnit.CaptureIO

  alias Mix.Tasks.Holo.Check.ConsistencyTests, as: Task

  @moduletag :tmp_dir

  @elixir_file "test/elixir/hologram/ex_js_consistency/erlang/zlib_test.exs"

  @js_file "test/javascript/erlang/zlib_test.mjs"

  setup %{tmp_dir: tmp_dir} do
    write_file(tmp_dir, ".tool-versions", "elixir 1.19.0-otp-28\nerlang 28.0\n")

    write_file(tmp_dir, @elixir_file, """
    defmodule Mix.Tasks.Holo.Check.ConsistencyTestsTest.Checked do
      use ExUnit.Case, async: true

      test "first", do: :ok
    end
    """)

    :ok
  end

  defp write_file(tmp_dir, path, content) do
    full_path = Path.join(tmp_dir, path)

    full_path
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(full_path, content)
  end

  test "no problems", %{tmp_dir: tmp_dir} do
    write_file(tmp_dir, @js_file, ~s|describe("Erlang_Zlib", () => it("first", () => {}));|)

    output = capture_io(fn -> assert Task.run([], tmp_dir) == :ok end)

    assert output =~ "All consistency tests have a twin or a mark."
  end

  test "problems", %{tmp_dir: tmp_dir} do
    write_file(tmp_dir, @js_file, """
    describe("Erlang_Zlib", () => it("second", () => {}));
    describe("other", () => {});
    """)

    output =
      capture_io(fn ->
        assert catch_exit(Task.run(["erlang/zlib"], tmp_dir)) == {:shutdown, 1}
      end)

    assert output =~ "Found problems in consistency tests (3):"

    assert output =~
             ~s(  * #{@elixir_file}:4: "first": the test has no twin in #{@js_file} and no mark)

    assert output =~ "  * #{@js_file}:2: the file has more than one top-level describe"
  end

  test "tests that can't be compared", %{tmp_dir: tmp_dir} do
    assert_raise Mix.Error, ~r"^no consistency tests found for erlang/missing,", fn ->
      Task.run(["erlang/missing"], tmp_dir)
    end
  end
end
