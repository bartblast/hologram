defmodule Hologram.DB.QueryRunnerFinalLimitTest do
  # Not async: the published limit is one for the whole node.
  use Hologram.Test.FixtureDatabaseCase, async: false
  use Hologram.DB

  import Hologram.DB.QueryRunner

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Instance
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.Query.Stage
  alias Hologram.Sync.Carry
  alias Hologram.Sync.FinalSeq
  alias Hologram.Test.Fixtures.Entity.Module2

  @mapping Mapper.derive!([Module2], [])

  @other_run "0123456789abcdef0123456789abcdef/1765500000000000"

  # The cell is put back whole, so the run it names and the count it was vouched at stay too.
  setup do
    published_before = :persistent_term.get({FinalSeq, :published}, nil)

    on_exit(fn ->
      if published_before do
        :persistent_term.put({FinalSeq, :published}, published_before)
      else
        :persistent_term.erase({FinalSeq, :published})
      end
    end)

    created =
      %{a: true, c: "cherry"}
      |> Module2.new()
      |> DB.create!()

    row = DB.read(Module2, created.id)

    # Vouched for under the server's run, as the dispatcher's round does.
    {:ok, %{rows: [[run]]}} = Connection.query(Oplog.run_statement(), [])
    :ok = FinalSeq.publish(row.server_created_seq, nil, run)
    :ok = FinalSeq.vouch(run, FinalSeq.doubts())

    %{row: row}
  end

  defp term(row) do
    Module2
    |> filter(id == ^row.id)
    |> one()
    |> Stage.normalize()
  end

  # Runs the function in a process of its own, which no sandbox keeps from the published limit, on
  # the test's connection.
  defp read_in_task(fun) do
    test_pid = self()

    Task.async(fn ->
      :ok = DBConnection.Ownership.ownership_allow(DB.pool_name(), test_pid, self(), [])
      fun.()
    end)
  end

  defp blocked_on_checkout?(task) do
    case Process.info(task.pid, [:status, :current_stacktrace]) do
      [status: :waiting, current_stacktrace: stacktrace] ->
        Enum.any?(stacktrace, &match?({FinalSeq, _function, _arity, _location}, &1)) and
          Enum.any?(stacktrace, &match?({DBConnection, :checkout, _arity, _location}, &1))

      _running_or_gone ->
        false
    end
  end

  # A page's render: one row at or below the limit, one above it, read under one pin, the doubt
  # given found before the rows are taken, or nothing when none is.
  defp carry_in_task(shown, hidden, doubt) do
    read_in_task(fn -> FinalSeq.with_pinned(fn -> carry_page(shown, hidden, doubt) end) end)
  end

  defp carry_page(shown, hidden, doubt) do
    Carry.start()

    for row <- [shown, hidden] do
      row
      |> term()
      |> run(@mapping)
      |> Carry.collect()
    end

    if doubt do
      FinalSeq.doubt(Instance.default(), doubt)
      FinalSeq.with_limit(fn _limit -> :read end)
    end

    %{put_entity: %{"Hologram.Test.Fixtures.Entity.Module2" => carried}} = Carry.take(nil)

    Map.new(carried, &{&1.id, &1})
  end

  defp create_above_limit! do
    created =
      %{a: false, c: "plum"}
      |> Module2.new()
      |> DB.create!()

    DB.read(Module2, created.id)
  end

  test "carries the numbers of a page's rows under its pin", %{row: row} do
    above = create_above_limit!()

    task = carry_in_task(row, above, nil)
    carried = Task.await(task)

    assert carried[row.id].server_created_seq == row.server_created_seq
    assert carried[above.id][:"$waiting"].server_created_seq == above.server_created_seq
  end

  # The rows read before the doubt came from the server as it was, while the page names no digest.
  test "carries no number of a page's rows once a statement finds the limit doubted", %{row: row} do
    above = create_above_limit!()

    task = carry_in_task(row, above, @other_run)
    carried = Task.await(task)

    for id <- [row.id, above.id] do
      assert carried[id].server_created_seq == nil
      assert carried[id].server_updated_seq == nil
      refute Map.has_key?(carried[id], :"$waiting")
    end
  end

  test "reads the numbers at or below the published limit as final", %{row: row} do
    task = read_in_task(fn -> run(term(row), @mapping) end)

    assert Task.await(task).server_created_seq == row.server_created_seq
  end

  test "reads no number as final once the published limit is doubted", %{row: row} do
    FinalSeq.doubt(Instance.default(), @other_run)

    task = read_in_task(fn -> run(term(row), @mapping) end)

    assert Task.await(task).server_created_seq == nil
  end

  # A read that took the limit while the server was down, and then ran on a connection that opened
  # in the new run, after that connection doubted the limit.
  test "reads no number as final when the limit is doubted while the read waits", %{row: row} do
    task_ref = make_ref()
    test_pid = self()

    DBConnection.run(DB.pool_name(), fn _conn ->
      task =
        read_in_task(fn ->
          send(test_pid, task_ref)
          run(term(row), @mapping)
        end)

      assert_receive ^task_ref
      wait_until(fn -> blocked_on_checkout?(task) end)

      FinalSeq.doubt(Instance.default(), @other_run)

      send(test_pid, {task_ref, task})
    end)

    assert_receive {^task_ref, task}
    assert Task.await(task).server_created_seq == nil
  end
end
