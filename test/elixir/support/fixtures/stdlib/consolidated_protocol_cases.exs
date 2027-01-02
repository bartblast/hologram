# Not named *_test.exs, so that mix test doesn't run it.

defmodule Hologram.Test.Fixtures.Stdlib.ListedStruct do
  defstruct [:name]
end

defmodule Hologram.Test.Fixtures.Stdlib.UnlistedStruct do
  defstruct [:name]
end

{:module, protocol, binary, _result} =
  defprotocol Hologram.Test.Fixtures.Stdlib.ConsolidatedProtocol do
    @spec describe(t) :: String.t()
    def describe(term)
  end

defprotocol Hologram.Test.Fixtures.Stdlib.UnconsolidatedProtocol do
  @spec describe(t) :: String.t()
  def describe(term)
end

defimpl Hologram.Test.Fixtures.Stdlib.ConsolidatedProtocol,
  for: [
    Hologram.Test.Fixtures.Stdlib.ListedStruct,
    Hologram.Test.Fixtures.Stdlib.UnlistedStruct
  ] do
  @spec describe(struct) :: String.t()
  def describe(struct), do: "consolidated #{struct.name}"
end

defimpl Hologram.Test.Fixtures.Stdlib.UnconsolidatedProtocol,
  for: Hologram.Test.Fixtures.Stdlib.ListedStruct do
  @spec describe(struct) :: String.t()
  def describe(struct), do: "unconsolidated #{struct.name}"
end

# Consolidates the protocol and loads it, like Elixir's protocol/consolidation_test.exs.
# Protocol.consolidate/2 reads the protocol from a BEAM file on the code path.
dir = Path.join(System.tmp_dir!(), "hologram_consolidated_protocol_cases_#{System.pid()}")
File.mkdir_p!(dir)

dir
|> Path.join("#{protocol}.beam")
|> File.write!(binary)

Code.prepend_path(dir)
:code.purge(protocol)
:code.delete(protocol)

{:ok, consolidated_binary} =
  Protocol.consolidate(protocol, [Hologram.Test.Fixtures.Stdlib.ListedStruct])

{:module, ^protocol} =
  :code.load_binary(protocol, ~c"consolidated_protocol_cases.exs", consolidated_binary)

Code.delete_path(dir)
File.rm_rf!(dir)

defmodule Hologram.Test.Fixtures.Stdlib.ConsolidatedProtocolCases do
  use ExUnit.Case, async: true

  alias Hologram.Test.Fixtures.Stdlib.ConsolidatedProtocol
  alias Hologram.Test.Fixtures.Stdlib.ListedStruct
  alias Hologram.Test.Fixtures.Stdlib.UnconsolidatedProtocol
  alias Hologram.Test.Fixtures.Stdlib.UnlistedStruct

  test "answers as a consolidated protocol" do
    assert ConsolidatedProtocol.__protocol__(:consolidated?)
    assert ConsolidatedProtocol.__protocol__(:impls) == {:consolidated, [ListedStruct]}
  end

  test "dispatches only to the implementations it was consolidated with" do
    assert ConsolidatedProtocol.describe(%ListedStruct{name: "abc"}) == "consolidated abc"
    assert ConsolidatedProtocol.impl_for(%UnlistedStruct{name: "abc"}) == nil
  end

  test "answers as an unconsolidated protocol for the other one" do
    refute UnconsolidatedProtocol.__protocol__(:consolidated?)
    assert UnconsolidatedProtocol.__protocol__(:impls) == :not_consolidated
    assert UnconsolidatedProtocol.describe(%ListedStruct{name: "abc"}) == "unconsolidated abc"
  end
end
