defmodule HologramFeatureTests.ErrorPages.Page10 do
  use Hologram.Page

  @dialyzer {:no_return, template: 0}

  route "/error-pages/10"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Error Pages / Page 10</h1>

    <p>{fail()}</p>
    """
  end

  defp fail, do: raise("raised in template")
end
