defmodule HologramFeatureTests.SealedWritesPage do
  use Hologram.Page
  use Hologram.DB
  use Hologram.JS

  alias Hologram.UI.Link
  alias HologramFeatureTests.EmptyPage
  alias HologramFeatureTests.Entities.Todo

  js_import from: "./actions/helpers.mjs", as: :helpers

  route "/sealed-writes"

  layout HologramFeatureTests.Components.DefaultLayout

  state :broken?, :boolean

  def init(_params, component, _server) do
    put_state(component, :broken?, false)
  end

  # Each action writes a row and then never gets to the end of its normal path: the render of its
  # result raises, or its result settles after the user has left the page. Nothing else runs in
  # the browser afterwards, so the row reaches the server only if the action's end sends it.
  def template do
    ~HOLO"""
    <p>
      <button $click="add_and_break_render"> Add and break the render </button>
      <button $click="add_and_await"> Add and await </button>
    </p>
    {%if @broken?}
      <p>{raise("render broken")}</p>
    {/if}
    <Link to={EmptyPage}>Empty page link</Link>
    """
  end

  def action(:add_and_await, _params, component) do
    {:ok, _todo} =
      %{title: "awaited"}
      |> Todo.new()
      |> DB.create()

    :helpers
    |> JS.call(:slowValue, [3000])
    |> Task.await()

    component
  end

  def action(:add_and_break_render, _params, component) do
    {:ok, _todo} =
      %{title: "broken"}
      |> Todo.new()
      |> DB.create()

    put_state(component, :broken?, true)
  end
end
