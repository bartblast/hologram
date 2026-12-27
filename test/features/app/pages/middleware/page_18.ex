defmodule HologramFeatureTests.Middleware.Page18 do
  use Hologram.Page

  route "/middleware/18"

  layout HologramFeatureTests.Components.DefaultLayout

  # Counts the runs of the middleware and of init/3 in the session, so that a page fetched more than
  # once on the way to being shown says so.
  middleware :count_run

  state :init_runs, :integer
  state :middleware_runs, :integer

  def count_run(server, _opts) do
    put_session(server, :middleware_runs, get_session(server, :middleware_runs, 0) + 1)
  end

  def init(_params, component, server) do
    init_runs = get_session(server, :init_runs, 0) + 1

    new_component =
      put_state(component,
        init_runs: init_runs,
        middleware_runs: get_session(server, :middleware_runs)
      )

    {new_component, put_session(server, :init_runs, init_runs)}
  end

  def template do
    ~HOLO"""
    <h1>Middleware / Page 18</h1>

    <p id="result">middleware runs: {@middleware_runs}, init runs: {@init_runs}</p>
    """
  end
end
