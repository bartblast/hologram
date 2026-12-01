defmodule HologramFeatureTests.InitResponses.Page1 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.InitResponses.Page2
  alias HologramFeatureTests.InitResponses.Page3

  route "/init-responses/1"

  layout HologramFeatureTests.Components.DefaultLayout

  # Where the navigation tests start, so that what a page's init/3 answers is reached by clicking
  # rather than by visiting.
  #
  # The inline script counts its own runs, which is how the tests tell a client-side navigation
  # from a document load: a load runs it again and resets the count.
  def template do
    ~HOLO"""
    <h1>Init Responses / Page 1</h1>

    <Link to={Page3}>Denied link</Link>
    <Link to={Page2}>Redirecting link</Link>

    <p id="result">navigation origin</p>

    <script>
      {%raw}
        window.__documentLoads = (window.__documentLoads || 0) + 1;
      {/raw}
    </script>
    """
  end
end
