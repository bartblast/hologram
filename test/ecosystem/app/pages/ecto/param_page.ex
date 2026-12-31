# Takes an Ecto schema as a page param, and its action calls __changeset__/0 on it. No code of this
# page, client or server, may name the schema: the function has to come with the schema's chunks.
defmodule HologramEcosystemTests.Ecto.ParamPage do
  use Hologram.Page

  route "/ecto/param/:schema"

  param :schema, :atom

  layout HologramEcosystemTests.Components.DefaultLayout

  state :fields, :string

  def init(_params, component, _server) do
    put_state(component, :fields, "")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click={:reflect, schema: @schema}> Reflect </button>
    </p>
    <p>
      Fields: <strong id="fields">{@fields}</strong>
    </p>
    """
  end

  def action(:reflect, params, component) do
    fields =
      params.schema.__changeset__()
      |> Map.keys()
      |> Enum.map(&Atom.to_string/1)
      |> Enum.sort()
      |> Enum.join(",")

    put_state(component, :fields, fields)
  end
end
