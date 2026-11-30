defmodule HologramFeatureTests.IdentityChangePage do
  use Hologram.Page
  use Hologram.DB

  alias Hologram.UI.Link
  alias HologramFeatureTests.Components.IdentityChange.Component1
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.IdentityChangeDestinationPage

  route "/identity-change"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, "none")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click={command: :log_in_as_ann}> Log in as Ann </button>
      <button $click={command: :log_in_as_bob}> Log in as Bob </button>
      <button $click={command: :log_out}> Log out </button>
      <button $click={command: :become_bob_and_push}> Become Bob and push </button>
      <button $click={command: :become_nobody_and_push}> Become nobody and push </button>
      <button $click={command: :only_push}> Only push </button>
      <button $click={command: :push_once_let_go}> Push once let go </button>
      <button $click="put_marker"> Put marker </button>
      <Link to={IdentityChangeDestinationPage}>Destination link</Link>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    <Component1 cid="component_1" />
    """
  end

  # State only the page as it was left holds, so a page that shows it after Back was restored.
  def action(:put_marker, _params, component) do
    put_state(component, :result, "marked")
  end

  def action(:show_result, params, component) do
    put_state(component, :result, params.result)
  end

  def command(:become_bob_and_push, _params, server) do
    bob = read_user("bob@example.com")

    push_record_session_user(%{server | user_id: bob.id})
  end

  def command(:become_nobody_and_push, _params, server) do
    push_record_session_user(%{server | user_id: nil})
  end

  def command(:log_in_as_ann, _params, server) do
    log_in(server, "ann@example.com", "logged_in_as_ann")
  end

  def command(:log_in_as_bob, _params, server) do
    log_in(server, "bob@example.com", "logged_in_as_bob")
  end

  def command(:log_out, _params, server) do
    put_action(%{server | user_id: nil}, :show_result, result: "logged_out")
  end

  def command(:only_push, _params, server) do
    push_record_session_user(server)
  end

  # Stands for a slow command, held until the test lets it go. Registered, so the test can find it,
  # and capped, so a test that never lets it go doesn't keep it going for good.
  def command(:push_once_let_go, _params, server) do
    :yes = :global.register_name({__MODULE__, :push_once_let_go}, self())

    receive do
      :go -> :ok
    after
      30_000 -> :ok
    end

    # The process can serve the connection's next request too.
    :global.unregister_name({__MODULE__, :push_once_let_go})

    push_record_session_user(server)
  end

  defp log_in(server, email, result) do
    user = read_user(email)

    put_action(%{server | user_id: user.id}, :show_result, result: result)
  end

  defp push_record_session_user(server) do
    put_action(server, name: :record_session_user, target: "component_1")
  end

  # The test seeds both users before the visit.
  defp read_user(email) do
    [user] =
      User
      |> filter(email: ^email)
      |> trust()
      |> DB.read()

    user
  end
end
