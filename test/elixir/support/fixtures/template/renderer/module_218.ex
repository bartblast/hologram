# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Template.Renderer.Module218 do
  use Hologram.Page

  alias Hologram.DB.Connection
  alias Hologram.Entity
  alias Hologram.WriteBatch.Record

  @replica_id "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f"

  route "/hologram-test-fixtures-template-renderer-module218"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Confirms the replica's next batch, the way one sent during the render is confirmed.
  @impl Page
  def init(_params, component, _server) do
    seq = Record.highest_confirmed_seq(@replica_id) + 1

    Connection.transaction(fn ->
      Record.claim!(
        @replica_id,
        seq,
        Entity.generate_id(),
        nil,
        "0123456789abcdef0123456789abcdef"
      )

      Record.complete!(@replica_id, seq, %{
        "overridden_values" => %{},
        "replacement_values" => %{},
        "status" => "confirmed"
      })
    end)

    component
  end

  @impl Page
  def template do
    ~HOLO"""
    page template
    """
  end
end
