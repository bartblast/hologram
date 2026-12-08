defmodule HologramFeatureTests.Routing.QueryParamsLinksPage do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Routing.QueryParamsRedirectPage
  alias HologramFeatureTests.Routing.RouteWithQueryParamsPage

  route "/routing/query-params-links"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Query Params Links Page</h1>
    <Link to={RouteWithQueryParamsPage, a: "x", category: "elixir", page: 2}>Query params link</Link>
    <Link to={RouteWithQueryParamsPage, a: "x"}>Defaults link</Link>
    <Link to={RouteWithQueryParamsPage, a: "x", category: "elixir", page: 1}>Default page link</Link>
    <Link to={QueryParamsRedirectPage, category: "elixir"}>Redirect with query link</Link>
    <Link to={QueryParamsRedirectPage}>Redirect without query link</Link>
    <button $click="put_page_with_query_params">Put page with query params</button>
    """
  end

  def action(:put_page_with_query_params, _params, component) do
    put_page(component, RouteWithQueryParamsPage, a: "x", category: "elixir", page: 2)
  end
end
