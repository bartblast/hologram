defmodule HologramPagesBenchmark.MixProject do
  use Mix.Project

  def application do
    [
      mod: {HologramPagesBenchmark.Application, []},
      extra_applications: [:logger]
    ]
  end

  # A prod boot fails without the database, which Hologram never creates at boot, so the server
  # creates it first when it's missing. In dev, run mix holo.db.reset instead, which also seeds it.
  defp aliases do
    ["phx.server": ["pages.db.create", "phx.server"]]
  end

  # Hologram by path, like the sync benchmark, so the app builds from the working tree. A run
  # rewrites this line in its copies of the app to point at the exported refs.
  defp deps do
    [
      {:bandit, "~> 1.5"},
      {:credo, "~> 1.0", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.0", only: [:dev, :test], runtime: false},
      {:hologram, path: "../.."},
      {:jason, "~> 1.0"},
      {:phoenix, "~> 1.7"}
    ]
  end

  # The driver's own modules in bench/ build only here, never in the copies of the app a run
  # builds against each ref, so a ref they don't compile against never fails a build.
  defp elixirc_paths(:prod), do: ["app", "lib"]
  defp elixirc_paths(_env), do: ["app", "bench", "lib"]

  def project do
    [
      aliases: aliases(),
      app: :hologram_pages_benchmark,
      # credo:disable-for-next-line Credo.Check.Refactor.AppendSingleItem
      compilers: Mix.compilers() ++ [:hologram],
      deps: deps(),
      elixir: "~> 1.0",
      elixirc_options: [warnings_as_errors: true],
      elixirc_paths: elixirc_paths(Mix.env()),
      dialyzer: [
        # The driver's server polling uses :httpc, and the pages.db.create task calls Mix.
        plt_add_apps: [:inets, :mix],
        plt_core_path: "priv/plts/core.plt",
        plt_local_path: "priv/plts/project.plt"
      ],
      start_permanent: Mix.env() == :prod,
      version: "0.1.0"
    ]
  end
end
