defmodule HologramFeatureTests.ByteOrderMarkPage do
  use Hologram.Page

  route "/byte-order-mark"

  layout HologramFeatureTests.Components.DefaultLayout

  # The equality action compares the 4-byte binary with "a" on purpose, which Dialyzer knows can
  # never be true on the server.
  @dialyzer {:no_match, action: 3}

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  # Each action builds its binary from bytes on the client. A binary from init would reach the
  # client as text that already holds the byte order mark, so it would never be decoded there.
  def template do
    ~HOLO"""
    <p>
      <button $click="characters_to_list"> Characters to list </button>
      <button $click="binary_to_atom"> Binary to atom </button>
      <button $click="equality"> Equality </button>
      <button $click="utf8_segment"> UTF-8 segment </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:characters_to_list, _params, component) do
    put_result(component, :unicode.characters_to_list(binary()))
  end

  def action(:binary_to_atom, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    atom = :erlang.binary_to_atom(binary(), :utf8)
    put_result(component, Atom.to_charlist(atom))
  end

  def action(:equality, _params, component) do
    bin = binary()
    _chars = :unicode.characters_to_list(bin)
    put_result(component, bin == "a")
  end

  def action(:utf8_segment, _params, component) do
    <<"a", c::utf8>> = <<"a", 0xEF, 0xBB, 0xBF>>
    put_result(component, c)
  end

  defp binary do
    <<0xEF, 0xBB, 0xBF, "a">>
  end

  defp put_result(component, result) do
    put_state(component, :result, inspect(result))
  end
end
