defmodule HologramClusterTests.ContactsPage do
  use Hologram.Page

  alias HologramClusterTests.Components.Contacts

  route "/contacts"

  layout HologramClusterTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <Contacts cid="contacts" />
    """
  end
end
