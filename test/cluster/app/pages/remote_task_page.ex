defmodule HologramClusterTests.RemoteTaskPage do
  use Hologram.Page
  use Hologram.DB

  alias Hologram.Auth
  alias Hologram.MisuseError
  alias HologramClusterTests.Entities.User
  alias HologramClusterTests.TaskSupervisor

  # Bounds that stay above the 30 seconds a test waits in the browser, so a slow run fails there.
  @await_timeout 60_000

  route "/remote-task"

  layout HologramClusterTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, "none")
  end

  # No label may be a substring of another - Wallaby matches a button by substring.
  def template do
    ~HOLO"""
    <p>
      <button $click={command: :carried_read}> Carried read </button>
      <button $click={command: :erpc_read}> Erpc read </button>
      <button $click={command: :sign_in_viewer}> Sign in viewer </button>
      <button $click={command: :spawned_read}> Spawned read </button>
      <button $click={command: :supervised_read}> Supervised read </button>
      <button $click={command: :trusted_read}> Trusted read </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:show_result, params, component) do
    put_state(component, :result, params.result)
  end

  def command(:carried_read, _params, server) do
    user_id = other_user_id()

    result =
      fn -> read(user_id) end
      |> Auth.as_current_user()
      |> supervised_on_task_node()

    put_action(server, :show_result, result: "carried_read_#{result}")
  end

  def command(:erpc_read, _params, server) do
    user_id = other_user_id()

    result = :erpc.call(task_node(), fn -> refusing(fn -> read(user_id) end) end, @await_timeout)

    put_action(server, :show_result, result: "erpc_read_#{result}")
  end

  def command(:sign_in_viewer, _params, server) do
    put_action(%{server | user_id: user_id("viewer@example.com")}, :show_result,
      result: "signed_in_viewer"
    )
  end

  def command(:spawned_read, _params, server) do
    user_id = other_user_id()
    caller = self()

    reader =
      Node.spawn(task_node(), fn ->
        send(caller, {:spawned_result, self(), refusing(fn -> read(user_id) end)})
      end)

    result =
      receive do
        {:spawned_result, ^reader, result} -> result
      after
        @await_timeout -> raise "the spawned reader didn't answer"
      end

    put_action(server, :show_result, result: "spawned_read_#{result}")
  end

  def command(:supervised_read, _params, server) do
    user_id = other_user_id()

    result = supervised_on_task_node(fn -> refusing(fn -> read(user_id) end) end)

    put_action(server, :show_result, result: "supervised_read_#{result}")
  end

  def command(:trusted_read, _params, server) do
    user_id = other_user_id()

    result =
      supervised_on_task_node(fn ->
        User
        |> filter(id: ^user_id)
        |> one()
        |> trust()
        |> DB.read()
        |> visibility()
      end)

    put_action(server, :show_result, result: "trusted_read_#{result}")
  end

  defp other_user_id, do: user_id("other@example.com")

  defp read(user_id) do
    User
    |> DB.read(user_id)
    |> visibility()
  end

  # Only the refusal of request work counts, so another misuse fails the test.
  defp refusing(fun) do
    fun.()
  rescue
    error in MisuseError ->
      if error.message =~ "started for a request's work" do
        "refused"
      else
        reraise error, __STACKTRACE__
      end
  end

  defp supervised_on_task_node(fun) do
    {TaskSupervisor, task_node()}
    |> Task.Supervisor.async(fun)
    |> Task.await(@await_timeout)
  end

  # The node the work moves to, set by the test - the page itself is served by another one.
  defp task_node, do: Application.fetch_env!(:hologram_cluster_tests, :task_node)

  defp user_id(email) do
    User
    |> filter(email: ^email)
    |> one()
    |> trust()
    |> DB.read()
    |> Map.fetch!(:id)
  end

  defp visibility(nil), do: "hidden"

  defp visibility(_user), do: "visible"
end
