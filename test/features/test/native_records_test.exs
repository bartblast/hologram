defmodule HologramFeatureTests.NativeRecordsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.NativeRecordsPage

  feature "a native record travels from the server to the client and back", %{session: session} do
    printed = ~s'#hologram_feature_tests:point{y = <<"b">>,x = 1}'

    session
    |> visit(NativeRecordsPage)
    |> assert_text(css("#record"), printed)
    |> click(button("Send record"))
    |> assert_text(css("#equal"), "true")
    |> assert_text(css("#returned_record"), printed)
  end
end
