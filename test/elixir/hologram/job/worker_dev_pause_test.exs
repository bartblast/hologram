defmodule Hologram.Job.WorkerDevPauseTest do
  # async: false - the tests set the env through HOLOGRAM_ENV and store the dev database's status in
  # a persistent term, both global. Apart from Hologram.Job.WorkerTest, which runs async.
  use Hologram.Test.BasicCase, async: false

  alias Hologram.Job.Worker
  alias Hologram.Migrator.Dev
  alias Hologram.Test.Fixtures.Job.Module1

  @timeout_ms 2_000

  setup do
    original_env = System.get_env("HOLOGRAM_ENV")
    original_status = :persistent_term.get({Dev, :status}, nil)

    System.put_env("HOLOGRAM_ENV", "dev")

    on_exit(fn ->
      restore_env(original_env)
      restore_status(original_status)
    end)
  end

  defp restore_env(nil), do: System.delete_env("HOLOGRAM_ENV")

  defp restore_env(value), do: System.put_env("HOLOGRAM_ENV", value)

  defp restore_status(nil), do: :persistent_term.erase({Dev, :status})

  defp restore_status(status), do: :persistent_term.put({Dev, :status}, status)

  defp start_worker!(poll_interval_ms) do
    test_pid = self()
    {:ok, queue} = Agent.start_link(fn -> ["a"] end)

    runs = start_supervised!(Supervisor.child_spec(Task.Supervisor, id: make_ref()))

    start_supervised!(
      {Worker,
       cancelled: fn _job_type, _ids -> MapSet.new() end,
       max_concurrency: fn _job_type -> 10 end,
       queued: fn
         Module1, skip_ids, count ->
           queue
           |> Agent.get(& &1)
           |> Enum.reject(&MapSet.member?(skip_ids, &1))
           |> Enum.take(count)
           |> Enum.map(&%{id: &1})

         _job_type, _skip_ids, _count ->
           []
       end,
       release: fn _job_type, _id -> :ok end,
       run: fn job_type, id ->
         Agent.update(queue, &List.delete(&1, id))
         send(test_pid, {:ran, job_type, id})
         :done
       end,
       sweep: fn _job_types, _skip_ids -> :ok end,
       time_out: fn _job_type, _id, _timeout -> :ok end,
       poll_interval_ms: poll_interval_ms,
       runs: runs}
    )
  end

  test "leaves the due jobs queued while the dev database isn't in step" do
    :persistent_term.put({Dev, :status}, :mismatch)

    worker = start_worker!(20)
    Worker.wake(worker)

    refute_receive {:ran, _job_type, _id}, 200
  end

  test "runs the due jobs at the first poll once the dev database is in step" do
    :persistent_term.put({Dev, :status}, :mismatch)

    start_worker!(20)

    refute_receive {:ran, _job_type, _id}, 100

    :persistent_term.put({Dev, :status}, :in_step)

    assert_receive {:ran, Module1, "a"}, @timeout_ms
  end
end
