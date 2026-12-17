defmodule HologramFeatureTests.MD5Test do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.MD5Page

  feature ":erlang.md5/1 hashes an iolist", %{session: session} do
    session
    |> visit(MD5Page)
    |> click(button("Hash at once"))
    |> assert_text(css("#result"), "804f84678f602c5aa987eeea69795694")
  end

  feature ":erlang.md5_update/2 hashes data in parts", %{session: session} do
    session
    |> visit(MD5Page)
    |> click(button("Hash in parts"))
    |> assert_text(css("#result"), "804f84678f602c5aa987eeea69795694")
  end
end
