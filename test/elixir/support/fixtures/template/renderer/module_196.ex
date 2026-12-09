# credo:disable-for-this-file Credo.Check.Readability.Specs
# A struct whose text is the token of the entity with the given id, read from the database.
defmodule Hologram.Test.Fixtures.Template.Renderer.Module196 do
  defstruct [:id]
end

defimpl String.Chars, for: Hologram.Test.Fixtures.Template.Renderer.Module196 do
  alias Hologram.DB
  alias Hologram.Entity.ServerOnly
  alias Hologram.Test.Fixtures.Entity.Module15

  def to_string(struct) do
    case DB.read(Module15, struct.id).token do
      %ServerOnly{} -> "hidden"
      token -> token
    end
  end
end
