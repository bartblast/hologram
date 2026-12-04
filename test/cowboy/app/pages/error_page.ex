defmodule HologramCowboyTests.ErrorPage do
  use Hologram.ErrorPage

  status :internal_server_error

  layout HologramCowboyTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <p>Status: <strong id="status">{@status}</strong></p>
    """
  end
end
