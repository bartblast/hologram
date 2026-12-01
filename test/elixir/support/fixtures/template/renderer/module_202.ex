# credo:disable-for-this-file Credo.Check.Readability.Specs
# Functions whose text is the token of the entity with the given id, read from the database.
defmodule Hologram.Test.Fixtures.Template.Renderer.Module202 do
  alias Hologram.DB
  alias Hologram.Entity.ServerOnly
  alias Hologram.Test.Fixtures.Entity.Module15

  def printed_fun(id) do
    fn ->
      case DB.read(Module15, id).token do
        %ServerOnly{} -> "hidden"
        token -> token
      end
    end
  end
end

# Any other function can't be printed, as without the implementation, which other tests rely on.
defimpl String.Chars, for: Function do
  alias Hologram.Test.Fixtures.Template.Renderer.Module202

  def to_string(fun) do
    if Function.info(fun, :module) == {:module, Module202} do
      fun.()
    else
      raise Protocol.UndefinedError, protocol: String.Chars, value: fun
    end
  end
end
