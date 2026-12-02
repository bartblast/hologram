defmodule HologramFeatureTests.LazyIdentityPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.Entities.User

  route "/lazy-identity"

  layout HologramFeatureTests.Components.DefaultLayout

  state :category, :string
  state :result, :string

  derived :shoes, [Shoe], fn category ->
    Shoe
    |> filter(category == ^category)
    |> sort(name)
  end

  derived :total, :integer, fn category ->
    Shoe
    |> filter(category == ^category)
    |> count()
  end

  def init(_params, component, _server) do
    put_state(component, category: "running", result: "none")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click={command: :log_in_as_ann}> Log in as Ann </button>
      <button $click={command: :log_in_as_bob}> Log in as Bob </button>
      <button $click={command: :log_out}> Log out </button>
      <button $click={:show, category: "hiking"}>Show hiking</button>
      <button $click={:show, category: "running"}>Show running</button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    <div id="list">
      <p>
        Category: <strong id="category"><code>{@category}</code></strong>
      </p>
      <p>
        Shoes: <strong id="shoes"><code>{Enum.map_join(@shoes, ",", & &1.name)}</code></strong>
      </p>
      <p>
        Total: <strong id="total"><code>{@total}</code></strong>
      </p>
      {%if not ready?(:shoes)}
        <p id="loading">Loading</p>
      {/if}
    </div>
    """
  end

  def action(:show, params, component) do
    put_state(component, :category, params.category)
  end

  def action(:show_result, params, component) do
    put_state(component, :result, params.result)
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

  # The test seeds both users before the visit.
  defp log_in(server, email, result) do
    [user] =
      User
      |> filter(email: ^email)
      |> trust()
      |> DB.read()

    put_action(%{server | user_id: user.id}, :show_result, result: result)
  end
end
