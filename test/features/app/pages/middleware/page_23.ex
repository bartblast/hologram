defmodule HologramFeatureTests.Middleware.Page23 do
  use Hologram.Page

  # Also an address of page 22's route. The router gives it to this page, since its route is static.
  route "/middleware/22/stats"

  layout HologramFeatureTests.Components.DefaultLayout

  # Shows the request fields its middleware and its init/3 get.
  middleware :record_request

  state :init_request, :string
  state :middleware_request, :string

  def record_request(server, _opts) do
    put_stash(server, :middleware_request, describe_request(server))
  end

  def init(_params, component, server) do
    put_state(component,
      init_request: describe_request(server),
      middleware_request: get_stash(server, :middleware_request)
    )
  end

  def template do
    ~HOLO"""
    <h1>Middleware / Page 23</h1>

    <p>
      Middleware request: <strong id="middleware_request"><code>{@middleware_request}</code></strong>
    </p>

    <p>
      Init request: <strong id="init_request"><code>{@init_request}</code></strong>
    </p>
    """
  end

  defp describe_request(server) do
    inspect({server.method, server.path, server.raw_query, request_url(server)})
  end
end
