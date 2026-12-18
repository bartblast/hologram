defmodule HologramFeatureTests.NormalizationErrorsTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.NormalizationErrorsPage

  feature ":unicode.characters_to_nfc_list/1 with the bad byte in the middle", %{session: session} do
    session
    |> visit(NormalizationErrorsPage)
    |> click(button("NFC list, bad middle"))
    |> assert_text(css("#result"), ~s({:error, ~c"a", [<<255>>, "b"]}))
  end

  feature ":unicode.characters_to_nfc_list/1 with the bad byte in the last binary", %{
    session: session
  } do
    session
    |> visit(NormalizationErrorsPage)
    |> click(button("NFC list, bad last"))
    |> assert_text(css("#result"), ~s({:error, ~c"ab", <<255>>}))
  end

  feature ":unicode.characters_to_nfc_binary/1", %{session: session} do
    session
    |> visit(NormalizationErrorsPage)
    |> click(button("NFC binary"))
    |> assert_text(css("#result"), ~s({:error, "a", [<<255>>, "b"]}))
  end

  feature ":unicode.characters_to_nfd_binary/1", %{session: session} do
    session
    |> visit(NormalizationErrorsPage)
    |> click(button("NFD binary"))
    |> assert_text(css("#result"), ~s({:error, "a", [<<255>>, "b"]}))
  end

  feature ":unicode.characters_to_nfkc_binary/1", %{session: session} do
    session
    |> visit(NormalizationErrorsPage)
    |> click(button("NFKC binary"))
    |> assert_text(css("#result"), ~s({:error, "a", [<<255>>, "b"]}))
  end

  feature ":unicode.characters_to_nfkd_binary/1", %{session: session} do
    session
    |> visit(NormalizationErrorsPage)
    |> click(button("NFKD binary"))
    |> assert_text(css("#result"), ~s({:error, "a", [<<255>>, "b"]}))
  end
end
