defmodule HologramFeatureTests.AppVersionTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.AppVersionFixture
  alias HologramFeatureTests.AppVersionPage

  feature "a quote in a dependency's version", %{session: session} do
    result = AppVersionFixture.quoted_version()

    # Makes sure the server's stack trace has the version the test is about.
    assert {{:ok, ~c"1\"2"}, entry, stacktrace} = result
    assert entry =~ ~s/(quoted_version 1"2) /
    assert stacktrace =~ ~s/(quoted_version 1"2) /

    session
    |> visit(AppVersionPage)
    |> click(button("Quoted version"))
    |> assert_text(css("#result"), inspect(result))
  end
end
