# Reads no files, so it doesn't load the file system's script.
defmodule HologramFeatureTests.Files.Page1 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Files.Page2

  route "/files/1"

  layout HologramFeatureTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <h1>Files / Page 1</h1>
    <Link to={Page2}>Page 2 link</Link>
    """
  end
end
