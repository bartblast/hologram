defmodule HologramClusterTests.Components.Contacts do
  use Hologram.Component
  use Hologram.DB

  alias HologramClusterTests.Entities.Contact

  derived :contacts, [Contact], &contacts_query/0

  def template do
    ~HOLO"""
    <p>Contacts: <strong id="contacts">{Enum.map_join(@contacts, ",", & &1.display_name)}</strong></p>
    <button $click="add">Add contact</button>
    """
  end

  def action(:add, _params, component) do
    %{display_name: "Ann Lee"}
    |> Contact.new()
    |> DB.create!()

    component
  end

  defp contacts_query do
    sort(Contact, display_name)
  end
end
