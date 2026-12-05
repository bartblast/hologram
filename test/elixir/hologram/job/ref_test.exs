defmodule Hologram.Job.RefTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Job.Ref

  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Job.Module3

  @ref %{attempt: 2, id: "02y1zRviSAYGVwSyzxs4q7", type: Module3}

  describe "get/0" do
    test "answers nil when the calling process is running no job" do
      assert get() == nil
    end
  end

  describe "with_ref/2" do
    test "holds the job for the function's extent" do
      assert with_ref(@ref, fn -> get() end) == @ref
    end

    test "returns the function's result" do
      assert with_ref(@ref, fn -> :done end) == :done
    end

    test "leaves no job behind afterwards" do
      with_ref(@ref, fn -> :ok end)

      assert get() == nil
    end

    test "restores the enclosing job afterwards" do
      inner_ref = %{attempt: 1, id: "02y1zRviSAYGVwSyzxs4q8", type: Module1}

      held =
        with_ref(@ref, fn ->
          with_ref(inner_ref, fn -> get() end)

          get()
        end)

      assert held == @ref
    end

    test "restores the job when the function raises" do
      assert_error RuntimeError, "boom", fn -> with_ref(@ref, fn -> raise "boom" end) end

      assert get() == nil
    end

    test "isn't held in a process the function starts" do
      held =
        with_ref(@ref, fn ->
          task = Task.async(fn -> get() end)

          Task.await(task)
        end)

      assert held == nil
    end
  end
end
