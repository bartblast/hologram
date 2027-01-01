defmodule HologramFeatureTests.LazyThreadPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Remark
  alias HologramFeatureTests.Entities.User

  route "/lazy-thread/:id"

  param :id, :id

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  derived :remark, Remark, fn id ->
    Remark
    |> filter(id == ^id)
    |> include(reply_count)
    |> one()
  end

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  # A login takes the remark off the browser until the server answers for the new user.
  def template do
    ~HOLO"""
    <p>
      <button $click={command: :log_in}> Log in </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    {%if @remark}
      <p>
        Remark: <strong id="remark"><code>{@remark.body}</code></strong>
      </p>
      <p>
        Replies: <strong id="reply_count"><code>{@remark.reply_count}</code></strong>
      </p>
    {/if}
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
