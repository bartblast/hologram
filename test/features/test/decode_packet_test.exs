defmodule HologramFeatureTests.DecodePacketTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.DecodePacketPage

  feature ":erlang.decode_packet/3 reads an HTTP request line and its headers", %{
    session: session
  } do
    session
    |> visit(DecodePacketPage)
    |> click(button("Read HTTP request"))
    |> assert_text(
      css("#result"),
      ~s({{:http_request, :GET, {:abs_path, "/users?page=2"}, {1, 1}}, {[{:Host, "hologram.page"}, {"X-My-Id", "42"}], "body"}})
    )
  end

  feature ":erlang.decode_packet/3 splits length-prefixed packets", %{session: session} do
    session
    |> visit(DecodePacketPage)
    |> click(button("Split length-prefixed packets"))
    |> assert_text(css("#result"), ~s({["Hello", "Hologram"], {:more, 5}}))
  end

  feature ":erlang.decode_packet/3 explains an unknown packet type", %{session: session} do
    session
    |> visit(DecodePacketPage)
    |> click(button("Unknown packet type"))
    |> assert_text(css("#result"), ~S(* 1st argument: invalid packet type\n))
  end
end
