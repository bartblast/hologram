# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.Bytecode.Module10 do
  defstruct [:kind]
end

# The code of an app that waits for a message, and then gives the text or raises.
defimpl String.Chars, for: Hologram.Test.Fixtures.Compiler.Bytecode.Module10 do
  def to_string(%{kind: kind}) do
    parent = self()
    ref = make_ref()
    spawn(fn -> send(parent, ref) end)

    receive do
      ^ref -> text(kind)
    end
  end

  defp text(:waits), do: "my text"

  defp text(:raises), do: :erlang.error(:my_error)
end
