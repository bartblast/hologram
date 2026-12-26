defmodule HologramFeatureTests.RootStaticFileTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.RootStaticFilePage

  # The path of the copy test_helper.exs plants, named as `mix phx.digest` names it.
  defp copy_path do
    digest =
      :hologram_feature_tests
      |> Application.app_dir("priv/static/favicon.ico")
      |> File.read!()
      |> :erlang.md5()
      |> Base.encode16(case: :lower)

    "/favicon-#{digest}.ico"
  end

  defp fetch_status(session, path) do
    script_result(session, "return fetch('#{path}').then((response) => response.status);")
  end

  defp image_src(session, id) do
    script_result(session, "return document.getElementById('#{id}').getAttribute('src');")
  end

  # The endpoint's Plug.Static lists the file by its plain name only, so it passes a request for the
  # copy on, and Hologram has to serve it.
  describe "digested copy of a file at the root of the static dir" do
    feature "loads from the server's render", %{session: session} do
      session = visit(session, RootStaticFilePage)

      # Read from the document the server sends, since the client has rendered the page by now.
      html = script_result(session, "return fetch(location.pathname).then((r) => r.text());")

      assert html =~ ~s(src="#{copy_path()}")
      assert image_src(session, "server_image") == copy_path()
      assert fetch_status(session, copy_path()) == 200
    end

    feature "loads after a client-side render", %{session: session} do
      session =
        session
        |> visit(RootStaticFilePage)
        |> click(css("#button"))
        |> assert_has(css("#client_image"))

      assert image_src(session, "client_image") == copy_path()
      assert fetch_status(session, copy_path()) == 200
    end
  end
end
