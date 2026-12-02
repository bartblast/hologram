defmodule Hologram.Sync.FinalSeqTest do
  # Not async: the published limit is one for the whole node.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Sync.FinalSeq

  alias Hologram.DB.Connection
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.Sync.FinalSeq

  @log_id "0123456789abcdef0123456789abcdef"
  @other_log_id "fedcba9876543210fedcba9876543210"

  # Runs the function in a process of its own marked as a test's sandbox, as the database case
  # marks the test process.
  defp sandboxed(fun) do
    fn ->
      Connection.enter_sandbox()
      fun.()
    end
    |> Task.async()
    |> Task.await()
  end

  setup do
    published_before = current()
    log_id_before = log_id()

    on_exit(fn -> publish(published_before, log_id_before) end)
  end

  # Runs the function in a process of its own running under the given instance.
  defp under_instance(instance, fun) do
    fn ->
      Instance.put_current(instance)
      fun.()
    end
    |> Task.async()
    |> Task.await()
  end

  describe "all_final/0" do
    test "is the highest bigint" do
      assert all_final() == 9_223_372_036_854_775_807
    end
  end

  describe "current/0" do
    test "returns the published limit" do
      :ok = publish(4_216)

      assert current() == 4_216
    end

    test "returns the published limit in every process" do
      :ok = publish(4_216)

      task = Task.async(fn -> current() end)

      assert Task.await(task) == 4_216
    end

    test "returns the pinned limit while a pin is set" do
      :ok = publish(4_216)

      assert with_pinned(17, fn -> current() end) == 17
    end

    test "reads every number as final in a test's sandbox" do
      :ok = publish(4_216)

      assert sandboxed(fn -> current() end) == all_final()
    end

    test "returns the pinned limit in a test's sandbox" do
      assert sandboxed(fn -> with_pinned(17, fn -> current() end) end) == 17
    end
  end

  describe "log_id/0" do
    test "returns the published log id" do
      :ok = publish(4_216, @log_id)

      assert log_id() == @log_id
    end

    test "returns the published log id in every process" do
      :ok = publish(4_216, @log_id)

      task = Task.async(fn -> log_id() end)

      assert Task.await(task) == @log_id
    end

    test "returns nil when nothing was published" do
      :persistent_term.erase({FinalSeq, :published})

      assert log_id() == nil
      assert current() == 0
    end

    test "returns the pinned log id while a pin is set" do
      :ok = publish(4_216, @log_id)

      assert with_pinned(17, @other_log_id, fn -> log_id() end) == @other_log_id
    end

    test "returns nil while a pin with no log id is set" do
      :ok = publish(4_216, @log_id)

      assert with_pinned(17, fn -> log_id() end) == nil
    end

    test "returns nil in a test's sandbox" do
      :ok = publish(4_216, @log_id)

      assert sandboxed(fn -> log_id() end) == nil
    end

    test "returns the pinned log id in a test's sandbox" do
      assert sandboxed(fn -> with_pinned(17, @log_id, fn -> log_id() end) end) == @log_id
    end
  end

  describe "publish/1" do
    test "replaces the published limit" do
      :ok = publish(4_216)
      :ok = publish(4_217)

      assert current() == 4_217
    end

    test "publishes a limit nothing is final below" do
      :ok = publish(4_216)
      :ok = publish(0)

      assert current() == 0
    end

    test "keeps the published log id" do
      :ok = publish(4_216, @log_id)
      :ok = publish(4_217)

      assert current() == 4_217
      assert log_id() == @log_id
    end

    test "publishes no log id when nothing was published" do
      :persistent_term.erase({FinalSeq, :published})

      :ok = publish(4_216)

      assert current() == 4_216
      assert log_id() == nil
    end
  end

  describe "publish/2" do
    test "publishes the limit with its log id" do
      :ok = publish(4_216, @log_id)

      assert {current(), log_id()} == {4_216, @log_id}
    end

    test "moves the limit in the same log" do
      :ok = publish(4_216, @log_id)
      :ok = publish(4_217, @log_id)

      assert {current(), log_id()} == {4_217, @log_id}
    end

    test "replaces both with another log's" do
      :ok = publish(4_216, @log_id)
      :ok = publish(17, @other_log_id)

      assert {current(), log_id()} == {17, @other_log_id}
    end

    test "leaves the limit of the log before in its own cell" do
      :ok = publish(4_216, @log_id)
      {ref, @log_id} = :persistent_term.get({FinalSeq, :published})

      :ok = publish(17, @other_log_id)

      assert :atomics.get(ref, 1) == 4_216
    end

    test "publishes nothing final with no log id" do
      :ok = publish(4_216, @log_id)
      :ok = publish(0, nil)

      assert {current(), log_id()} == {0, nil}
    end
  end

  describe "published/0" do
    test "returns the published limit with no pin or sandbox in the way" do
      :ok = publish(4_216, @log_id)

      assert with_pinned(17, fn -> published() end) == 4_216
      assert sandboxed(fn -> published() end) == 4_216
    end
  end

  describe "another instance" do
    setup do
      start_supervised!(Store)

      %{instance: Instance.new("my_db")}
    end

    test "has nothing published until it publishes", %{instance: instance} do
      :ok = publish(4_216, @log_id)

      assert under_instance(instance, fn -> {current(), log_id(), published()} end) ==
               {0, nil, 0}
    end

    test "publishes its own pair, and leaves every other alone", %{instance: instance} do
      :ok = publish(4_216, @log_id)
      other = Instance.new("my_db")

      :ok = under_instance(instance, fn -> publish(17, @other_log_id) end)
      :ok = under_instance(other, fn -> publish(18) end)

      assert {current(), log_id()} == {4_216, @log_id}
      assert under_instance(instance, fn -> {current(), log_id()} end) == {17, @other_log_id}
      assert under_instance(other, fn -> {current(), log_id()} end) == {18, nil}
    end

    test "moves its limit in the same log in the same cell", %{instance: instance} do
      :ok = under_instance(instance, fn -> publish(17, @log_id) end)
      {ref, @log_id} = Store.final_seq(instance.id)

      :ok = under_instance(instance, fn -> publish(18, @log_id) end)

      assert Store.final_seq(instance.id) == {ref, @log_id}
      assert under_instance(instance, fn -> published() end) == 18
    end

    test "takes a new cell with another log", %{instance: instance} do
      :ok = under_instance(instance, fn -> publish(17, @log_id) end)
      {ref, @log_id} = Store.final_seq(instance.id)

      :ok = under_instance(instance, fn -> publish(18, @other_log_id) end)

      assert :atomics.get(ref, 1) == 17
      assert under_instance(instance, fn -> {current(), log_id()} end) == {18, @other_log_id}
    end
  end

  describe "with_pinned/1" do
    test "pins the limit published when it starts" do
      :ok = publish(4_216)

      assert with_pinned(fn ->
               :ok = publish(4_217)
               current()
             end) == 4_216
    end

    test "pins the log id published when it starts" do
      :ok = publish(4_216, @log_id)

      assert with_pinned(fn ->
               :ok = publish(17, @other_log_id)
               {current(), log_id()}
             end) == {4_216, @log_id}
    end

    test "keeps the log id of a pin already set" do
      assert with_pinned(17, @log_id, fn -> with_pinned(fn -> log_id() end) end) == @log_id
    end

    test "keeps a pin already set" do
      :ok = publish(4_216)

      assert with_pinned(17, fn -> with_pinned(fn -> current() end) end) == 17
    end
  end

  describe "with_pinned/2" do
    test "returns what the function returns" do
      assert with_pinned(17, fn -> :done end) == :done
    end

    test "restores the published limit once the function returns" do
      :ok = publish(4_216)

      with_pinned(17, fn -> :done end)

      assert current() == 4_216
    end

    test "restores the pin it replaced once the function returns" do
      assert with_pinned(17, fn ->
               with_pinned(18, fn -> :done end)
               current()
             end) == 17
    end

    test "restores the published limit once the function raises" do
      :ok = publish(4_216)

      assert_raise RuntimeError, fn -> with_pinned(17, fn -> raise "failed" end) end

      assert current() == 4_216
    end
  end

  describe "with_pinned/3" do
    test "returns what the function returns" do
      assert with_pinned(17, @log_id, fn -> :done end) == :done
    end

    test "restores the pin it replaced once the function returns" do
      assert with_pinned(17, @log_id, fn ->
               with_pinned(18, @other_log_id, fn -> :done end)
               {current(), log_id()}
             end) == {17, @log_id}
    end

    test "restores the published pair once the function raises" do
      :ok = publish(4_216, @log_id)

      assert_raise RuntimeError, fn ->
        with_pinned(17, @other_log_id, fn -> raise "failed" end)
      end

      assert {current(), log_id()} == {4_216, @log_id}
    end
  end
end
