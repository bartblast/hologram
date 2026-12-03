# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module207 do
  use Hologram.Page
  use Hologram.DB

  alias Hologram.Test.Fixtures.Policy.Module1, as: PolicyEntity
  alias Hologram.Test.Fixtures.Template.Renderer.Module180

  route "/hologram-test-fixtures-template-renderer-module207"

  layout Hologram.Test.Fixtures.Template.Renderer.Module49

  state :user_id, :string

  # Read before the child signs the user in, so the page is rendered again.
  derived :page_total, :integer, fn -> count(PolicyEntity) end

  @impl Page
  def init(params, component, %{user_id: nil}) do
    put_state(component, :user_id, params.user_id)
  end

  def init(_params, _component, server) do
    put_status(server, 403)
  end

  @impl Page
  def template do
    ~HOLO"""
    total = {@page_total};
    <Module180 cid="signing_in" user_id={@user_id} />
    """
  end
end
