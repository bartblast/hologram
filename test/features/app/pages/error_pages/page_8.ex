defmodule HologramFeatureTests.ErrorPages.Page8 do
  use Hologram.Page

  route "/error-pages/8"

  layout HologramFeatureTests.Components.DefaultLayout

  middleware :fail

  def fail(_server, _opts), do: raise("raised in middleware")

  def template do
    ~HOLO"""
    <h1>Error Pages / Page 8</h1>
    """
  end
end
