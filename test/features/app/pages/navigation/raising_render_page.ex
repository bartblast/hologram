defmodule HologramFeatureTests.Navigation.RaisingRenderPage do
  use Hologram.Page

  route "/navigation/raising-render"

  layout HologramFeatureTests.Components.DefaultLayout

  # The server renders the page, while the browser's render raises: a browser has no OS process id
  # to give, so :os.getpid/0 isn't there on the client.
  def template do
    ~HOLO"""
    <h1>Raising render title</h1>
    <p>Server process: {os_pid()}</p>
    """
  end

  defp os_pid do
    to_string(:os.getpid())
  end
end
