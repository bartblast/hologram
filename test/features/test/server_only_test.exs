defmodule HologramFeatureTests.ServerOnlyTest do
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Document
  alias HologramFeatureTests.PoliciesPage
  alias HologramFeatureTests.ServerOnlyHtmlPage

  # Other tables reference the user table, so every table truncates with it.
  setup do
    truncate_every_entity_table()
  end

  # The payload is fetched over HTTP rather than read with page_source/1: the browser reports
  # the hydrated DOM, which no longer carries the boot data the row travels in.
  feature "delivers the row while keeping its server-only value out of the page", %{
    session: session
  } do
    %{api_token: "api_token_5rL9", public: true, title: "public_document"}
    |> Document.new()
    |> DB.create!()

    session
    |> visit(PoliciesPage)
    |> assert_text(css("#documents"), "public_document")

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/policies")

    assert String.contains?(html, "syncRows")
    assert String.contains?(html, "public_document")

    refute String.contains?(html, "api_token_5rL9")
  end

  feature "keeps the server-only value out of what the page, a component and a derived field render",
          %{session: session} do
    %{api_token: "api_token_8wQ3", public: true, title: "server_only_html"}
    |> Document.new()
    |> DB.create!()

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/server-only-html")

    refute String.contains?(html, "api_token_8wQ3")

    for id <- ["page_api_token", "component_api_token", "derived_api_token"] do
      assert html =~ ~r/id="#{id}"><code>server_only<\/code>/
    end

    session
    |> visit(ServerOnlyHtmlPage)
    |> assert_text(css("#page_api_token"), "server_only")
    |> assert_text(css("#component_api_token"), "server_only")
    |> assert_text(css("#derived_api_token"), "server_only")
  end

  feature "keeps the server-only value of a prop's default out of what a component renders", %{
    session: session
  } do
    %{api_token: "api_token_2nK6", public: true, title: "server_only_html"}
    |> Document.new()
    |> DB.create!()

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/server-only-html")

    refute String.contains?(html, "default-value-kept-on-server")

    for id <- ["default_template_code", "default_derived_code", "default_init_code"] do
      assert html =~ ~r/id="#{id}"><code>server_only<\/code>/
    end

    session
    |> visit(ServerOnlyHtmlPage)
    |> assert_text(css("#default_template_code"), "server_only")
    |> assert_text(css("#default_derived_code"), "server_only")
    |> assert_text(css("#default_init_code"), "server_only")
  end
end
