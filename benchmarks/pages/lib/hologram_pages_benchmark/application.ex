defmodule HologramPagesBenchmark.Application do
  @moduledoc false

  use Application

  @impl Application
  def start(_type, _args) do
    children = [
      {Phoenix.PubSub, name: HologramPagesBenchmark.PubSub},
      HologramPagesBenchmarkWeb.Endpoint
    ]

    opts = [strategy: :one_for_one, name: HologramPagesBenchmark.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @impl Application
  def config_change(changed, _new, removed) do
    HologramPagesBenchmarkWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
