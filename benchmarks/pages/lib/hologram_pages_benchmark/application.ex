defmodule HologramPagesBenchmark.Application do
  @moduledoc false

  use Application

  alias HologramPagesBenchmark.Bundles
  alias HologramPagesBenchmark.Products

  @impl Application
  def start(_type, _args) do
    children = [
      {Phoenix.PubSub, name: HologramPagesBenchmark.PubSub},
      %{id: :seed, start: {__MODULE__, :seed, []}},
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

  @doc """
  Fills the database with the products and bundles the data layer pages read, before the endpoint
  serves, and returns :ignore, so no process stays. Only outside dev and test: the dev database
  follows the migration draft and gets them from app/seeds.exs, and tests have no database.
  """
  @spec seed :: :ignore
  def seed do
    if Hologram.env() not in [:dev, :test] do
      Products.seed!()
      Bundles.seed!()
    end

    :ignore
  end
end
