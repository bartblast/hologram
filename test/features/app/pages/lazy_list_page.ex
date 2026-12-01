defmodule HologramFeatureTests.LazyListPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.Entities.User

  route "/lazy-list/:category"

  param :category, :string

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  derived :shoes, [Shoe], fn category ->
    Shoe
    |> filter(category == ^category)
    |> sort(name)
  end

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click={command: :log_in}> Log in </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    <p>
      Shoes: <strong id="shoes"><code>{Enum.map_join(@shoes, ",", & &1.name)}</code></strong>
    </p>
    """
  end

  def action(:show_result, params, component) do
    put_state(component, :result, params.result)
  end

  def command(:log_in, _params, server) do
    user =
      %{email: "session@example.com"}
      |> User.new()
      |> trust()
      |> DB.create!()

    put_action(%{server | user_id: user.id}, :show_result, result: "logged_in")
  end
end
