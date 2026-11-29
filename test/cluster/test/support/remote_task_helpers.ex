defmodule HologramClusterTests.RemoteTaskHelpers do
  @moduledoc """
  The peer-side half of the remote task scenarios: server code that moves a read to another node.

  It lives here rather than in the test module because a peer never loads one: ExUnit compiles
  test files in memory on the runner, while `test/support` is compiled into the app whose code
  paths every peer adds. An `rpc` into a test module answers `:undef`.
  """

  use Hologram.DB

  alias Hologram.MisuseError
  alias HologramClusterTests.Entities.User
  alias HologramClusterTests.TaskSupervisor

  # Caps on waiting for the other side, so a scenario that goes wrong fails instead of hanging.
  @await_timeout 60_000

  @doc """
  Reads the user with the given id in a task on the given node's task supervisor, and returns
  `"visible"`, `"hidden"` or `"refused"`.
  """
  @spec supervised_read(node, String.t()) :: String.t()
  def supervised_read(task_node, user_id) do
    {TaskSupervisor, task_node}
    |> Task.Supervisor.async(fn -> refusing_read(user_id) end)
    |> Task.await(@await_timeout)
  end

  @doc """
  Starts a process that spawns a reader on the given node and then ends, and returns
  `{starter, reader}`.

  The reader waits for `{:read, reply_to}`, then reads the user with the given id and sends
  `{:read_result, reader, result}` to `reply_to`, the result being `"visible"`, `"hidden"` or
  `"refused"`. So the test can let it read once the starter is gone.
  """
  @spec spawn_reader_and_end(node, String.t()) :: {pid, pid}
  def spawn_reader_and_end(task_node, user_id) do
    notify = self()

    starter =
      spawn(fn ->
        reader = Node.spawn(task_node, fn -> read_when_told(user_id) end)
        send(notify, {:reader, self(), reader})
      end)

    receive do
      {:reader, ^starter, reader} -> {starter, reader}
    after
      @await_timeout -> raise "the starter didn't spawn the reader"
    end
  end

  @doc """
  Reads the user with the given id in the calling process, and returns `"visible"`, `"hidden"` or
  `"refused"`.
  """
  @spec read(String.t()) :: String.t()
  def read(user_id) do
    refusing_read(user_id)
  end

  defp read_when_told(user_id) do
    receive do
      {:read, reply_to} -> send(reply_to, {:read_result, self(), refusing_read(user_id)})
    after
      @await_timeout -> :ok
    end
  end

  # Only the refusal of request work counts, so another misuse fails the test.
  defp refusing_read(user_id) do
    case DB.read(User, user_id) do
      nil -> "hidden"
      _user -> "visible"
    end
  rescue
    error in MisuseError ->
      if error.message =~ "started for a request's work" do
        "refused"
      else
        reraise error, __STACKTRACE__
      end
  end
end
