defmodule Hologram.Test.StdlibCaseTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.StdlibCase, only: [problems: 3]

  @cases [my_module: :a, my_module: :b, my_module: :c]

  describe "problems/3" do
    test "finds none when only the listed cases fail" do
      results = [result(:a, :passed), result(:b, {:failed, "my message"})]

      assert problems(@cases, results, failing: [{"my reason", [:b]}], not_run: [{"slow", [:c]}]) ==
               []
    end

    test "accepts a skipped case" do
      assert problems(@cases, [result(:a, {:skipped, :my_reason})], failing: [], not_run: []) ==
               []
    end

    test "finds a failed case that isn't listed" do
      results = [result(:a, {:failed, "my message"})]

      assert problems(@cases, results, failing: [], not_run: []) == [":a failed: my message"]
    end

    test "finds a case listed as failing that passed or was skipped" do
      results = [result(:a, :passed), result(:b, {:skipped, :my_reason})]

      assert problems(@cases, results, failing: [{"", [:a, :b]}], not_run: []) == [
               ":a is listed as failing, but it didn't fail",
               ":b is listed as failing, but it didn't fail"
             ]
    end

    test "finds a suite without cases" do
      assert problems([], [], failing: [], not_run: []) == ["the suite has no cases"]
    end

    test "finds a listed name no case has, in both lists" do
      assert problems(@cases, [], failing: [{"", [:x]}], not_run: [{"", [:y]}]) ==
               [":x is listed, but isn't a case", ":y is listed, but isn't a case"]
    end

    test "finds a name listed more than once, in one list or across both" do
      assert problems(@cases, [], failing: [{"", [:a, :b]}, {"", [:a]}], not_run: [{"", [:b]}]) ==
               [":a is listed more than once", ":b is listed more than once"]
    end

    test "finds all of them together" do
      results = [result(:a, {:failed, "my message"}), result(:b, :passed)]

      assert problems(@cases, results, failing: [{"", [:b, :x]}], not_run: [{"", [:c, :c]}]) == [
               ":a failed: my message",
               ":b is listed as failing, but it didn't fail",
               ":x is listed, but isn't a case",
               ":c is listed more than once"
             ]
    end
  end

  defp result(name, status), do: %{module: :my_module, name: name, status: status, time_ms: 1}
end
