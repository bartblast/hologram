defmodule HologramFeatureTests.RoutingTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.Routing.FloatParamPage
  alias HologramFeatureTests.Routing.ParamFallbackPage
  alias HologramFeatureTests.Routing.ParamFallbackStaticPage
  alias HologramFeatureTests.Routing.QueryParamsLinksPage
  alias HologramFeatureTests.Routing.RouteWithoutParamsPage
  alias HologramFeatureTests.Routing.RouteWithParamsPage
  alias HologramFeatureTests.Routing.RouteWithQueryParamsPage

  feature "route without params", %{session: session} do
    session
    |> visit(RouteWithoutParamsPage)
    |> assert_text("Route Without Params Page")
    |> assert_text(css("#page_module"), inspect(RouteWithoutParamsPage))
    |> assert_text(css("#page_params"), inspect(%{}))
  end

  feature "route with params", %{session: session} do
    expected = inspect(%{a: "abc", b: 123})

    session
    |> visit(RouteWithParamsPage, a: "abc", b: 123)
    |> assert_text("Route With Params Page")
    |> assert_text(css("#page_module"), inspect(RouteWithParamsPage))
    |> assert_text(css("#page_params"), expected)
  end

  # The client builds the URL of the page it navigates to, and JavaScript prints -0 as "0".
  feature "float param, negative zero", %{session: session} do
    session
    |> visit(FloatParamPage, amount: 1.5)
    |> assert_text(css("#page_params"), inspect(%{amount: 1.5}))
    |> click(button("Put page with negative zero"))
    |> assert_text(css("#page_params"), inspect(%{amount: -0.0}))
  end

  # Use hardcoded path with percent-encoded params to test server-side decoding.
  # Non-hardcoded call: visit(RouteWithPercentEncodedParamsPage, a: "hello world", b: "foo/bar")
  # would test the same decoding, but with encoding done by the test framework.
  # Client-side encoding is tested in navigation_test.exs.
  feature "route with percent-encoded params", %{session: session} do
    session
    |> visit("/routing/route-with-percent-encoded-params/hello%20world/foo%2Fbar")
    |> assert_text("Route With Percent Encoded Params Page")
    |> assert_text(css("#param_a"), ~s'"hello world"')
    |> assert_text(css("#param_b"), ~s'"foo/bar"')
  end

  # The request falls through to the app's router, which matches no route either.
  feature "route with an empty path segment", %{session: session} do
    session
    |> visit("/routing/route-with-params//abc/123")
    |> assert_script_result(
      "return performance.getEntriesByType('navigation')[0].responseStatus;",
      404
    )
    |> refute_has(css("h1", text: "Route With Params Page"))
  end

  feature "route with a trailing slash", %{session: session} do
    session
    |> visit("/routing/route-with-params/abc/123/")
    |> assert_text("Route With Params Page")
    |> assert_text(css("#page_params"), inspect(%{a: "abc", b: 123}))
  end

  # Use hardcoded paths so the server resolves the URL (a link click navigates by page module).
  describe "param route next to a deeper static route" do
    feature "param value that a deeper static route also uses", %{session: session} do
      session
      |> visit("/routing/param-fallback/shoes")
      |> assert_page(ParamFallbackPage, category: "shoes")
      |> assert_text(css("#category"), ~s'"shoes"')
    end

    feature "other param value", %{session: session} do
      session
      |> visit("/routing/param-fallback/shirts")
      |> assert_page(ParamFallbackPage, category: "shirts")
      |> assert_text(css("#category"), ~s'"shirts"')
    end

    feature "deeper static route", %{session: session} do
      session
      |> visit("/routing/param-fallback/shoes/size-guide")
      |> assert_page(ParamFallbackStaticPage)
      |> assert_text("Param Fallback Static Page")
    end
  end

  describe "query params" do
    # The undeclared utm_source param is ignored.
    feature "first load with query params", %{session: session} do
      session
      |> visit("/routing/route-with-query-params/x?category=elixir&page=2&utm_source=abc")
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 2)
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: "elixir", page: 2}))
    end

    feature "first load without query params", %{session: session} do
      session
      |> visit(RouteWithQueryParamsPage, a: "x")
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: nil, page: 1}))
    end

    feature "first load with an empty query param", %{session: session} do
      session
      |> visit("/routing/route-with-query-params/x?category=")
      |> assert_page(RouteWithQueryParamsPage, a: "x")
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: nil, page: 1}))
    end

    feature "link with query params", %{session: session} do
      session
      |> visit(QueryParamsLinksPage)
      |> click(link("Query params link"))
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 2)
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: "elixir", page: 2}))
    end

    feature "link with default params only", %{session: session} do
      session
      |> visit(QueryParamsLinksPage)
      |> assert_has(css("a[href='/routing/route-with-query-params/x']", text: "Defaults link"))
      |> click(link("Defaults link"))
      |> assert_page(RouteWithQueryParamsPage, a: "x")
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: nil, page: 1}))
    end

    feature "link leaves out a param equal to its default", %{session: session} do
      session
      |> visit(QueryParamsLinksPage)
      |> assert_has(
        css("a[href='/routing/route-with-query-params/x?category=elixir']",
          text: "Default page link"
        )
      )
    end

    feature "reload after a link click", %{session: session} do
      session
      |> visit(QueryParamsLinksPage)
      |> click(link("Query params link"))
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 2)
      |> reload()
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 2)
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: "elixir", page: 2}))
    end

    feature "go back to the same page with other query params", %{session: session} do
      session
      |> visit(QueryParamsLinksPage)
      |> click(link("Query params link"))
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 2)
      |> click(link("Next page link"))
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 3)
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: "elixir", page: 3}))
      |> go_back()
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 2)
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: "elixir", page: 2}))
    end

    feature "go back to the same page with other query params after reload", %{session: session} do
      session
      |> visit(QueryParamsLinksPage)
      |> click(link("Query params link"))
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 2)
      |> click(link("Next page link"))
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 3)
      |> reload()
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 3)
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: "elixir", page: 3}))
      |> go_back()
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 2)
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: "elixir", page: 2}))
    end

    feature "redirect to a page with query params", %{session: session} do
      session
      |> visit(QueryParamsLinksPage)
      |> click(link("Redirect with query link"))
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir")
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: "elixir", page: 1}))
    end

    feature "redirect to a page without query params", %{session: session} do
      session
      |> visit(QueryParamsLinksPage)
      |> click(link("Redirect without query link"))
      |> assert_page(RouteWithQueryParamsPage, a: "x")
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: nil, page: 1}))
    end

    feature "put_page with query params", %{session: session} do
      session
      |> visit(QueryParamsLinksPage)
      |> click(button("Put page with query params"))
      |> assert_page(RouteWithQueryParamsPage, a: "x", category: "elixir", page: 2)
      |> assert_text(css("#page_params"), inspect(%{a: "x", category: "elixir", page: 2}))
    end
  end
end
