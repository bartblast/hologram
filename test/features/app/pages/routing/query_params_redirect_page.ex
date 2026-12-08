defmodule HologramFeatureTests.Routing.QueryParamsRedirectPage do
  use Hologram.Page

  alias HologramFeatureTests.Routing.RouteWithQueryParamsPage

  route "/routing/query-params-redirect"

  # Passed on to the redirect target, so a link here without it redirects without a query string.
  param :category, :string, default: nil

  layout HologramFeatureTests.Components.DefaultLayout

  def init(params, _component, server) do
    put_redirect(server, RouteWithQueryParamsPage, a: "x", category: params.category)
  end

  def template do
    ~HOLO"""
    <h1>Query Params Redirect Page</h1>
    """
  end
end
