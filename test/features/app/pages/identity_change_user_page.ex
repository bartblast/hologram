defmodule HologramFeatureTests.IdentityChangeUserPage do
  use Hologram.Page

  alias HologramFeatureTests.Components.IdentityChange.Component2
  alias HologramFeatureTests.IdentityChangeDestinationPage

  route "/identity-change-user"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <p>
      <button $click={command: :log_out}> Log out </button>
    </p>
    <Component2 />
    """
  end

  def action(:leave, _params, component) do
    put_page(component, IdentityChangeDestinationPage)
  end

  def command(:log_out, _params, server) do
    put_action(%{server | user_id: nil}, :leave)
  end
end
