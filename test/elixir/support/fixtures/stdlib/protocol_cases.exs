# Not named *_test.exs, so that mix test doesn't run it.

defmodule Hologram.Test.Fixtures.Stdlib.StructWithImpl do
  defstruct [:name]

  defimpl String.Chars do
    @spec to_string(struct) :: String.t()
    def to_string(struct), do: "my name is #{struct.name}"
  end
end

defmodule Hologram.Test.Fixtures.Stdlib.StructWithoutImpl do
  defstruct [:name]
end

defprotocol Hologram.Test.Fixtures.Stdlib.OwnProtocol do
  @spec describe(t) :: String.t()
  def describe(term)
end

defimpl Hologram.Test.Fixtures.Stdlib.OwnProtocol,
  for: Hologram.Test.Fixtures.Stdlib.StructWithImpl do
  @spec describe(struct) :: String.t()
  def describe(struct), do: "described #{struct.name}"
end

defmodule Hologram.Test.Fixtures.Stdlib.ProtocolCases do
  use ExUnit.Case, async: true

  alias Hologram.Test.Fixtures.Stdlib.OwnProtocol
  alias Hologram.Test.Fixtures.Stdlib.StructWithImpl
  alias Hologram.Test.Fixtures.Stdlib.StructWithoutImpl

  test "uses the file's implementation" do
    assert to_string(%StructWithImpl{name: "abc"}) == "my name is abc"
  end

  test "uses a built-in implementation" do
    assert to_string(1) == "1"
  end

  test "finds no implementation for a struct without one" do
    assert String.Chars.impl_for(%StructWithoutImpl{name: "abc"}) == nil
  end

  test "dispatches the file's own protocol" do
    assert OwnProtocol.describe(%StructWithImpl{name: "abc"}) == "described abc"
  end

  test "raises without the list of implementations" do
    message = """
    protocol String.Chars not implemented for Tuple

    Got value:

        {1, 2}
    """

    assert_raise Protocol.UndefinedError, message, fn -> to_string({1, 2}) end
  end

  test "answers as an unconsolidated protocol" do
    assert String.Chars.__protocol__(:impls) == :not_consolidated
    refute String.Chars.__protocol__(:consolidated?)
    assert String.Chars.__protocol__(:module) == String.Chars
  end
end
