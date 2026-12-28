defmodule HologramClusterTests.MixProject do
  use Mix.Project

  defp aliases do
    [
      f: ["format", "format.js"],
      "format.js":
        "cmd ../../assets/node_modules/.bin/prettier 'assets/js/**' --config '../../assets/.prettierrc.json' --write",
      "format.js.check":
        "cmd ../../assets/node_modules/.bin/prettier 'assets/js/**' --check --config '../../assets/.prettierrc.json' --no-error-on-unmatched-pattern"
    ]
  end

  # With NEXT_BUILD set, the app is built as its newer version, the one test/deploy_test.exs deploys:
  # the files in next/app are added to the ones in app, or replace those at the same path there.
  defp app_paths do
    if System.get_env("NEXT_BUILD") do
      replaced =
        "next/app/**/*.ex"
        |> Path.wildcard()
        |> Enum.map(&Path.relative_to(&1, "next"))

      kept =
        "app/**/*.ex"
        |> Path.wildcard()
        |> Enum.reject(&(&1 in replaced or String.starts_with?(&1, "app/migrations/")))

      # Hologram refuses a build whose paths don't have the migrations folder itself.
      ["app/migrations", "next/app" | kept]
    else
      ["app"]
    end
  end

  def application do
    [
      mod: {HologramClusterTests.Application, []},
      extra_applications: [:iex, :logger, :runtime_tools]
    ]
  end

  defp deps do
    [
      {:bandit, "~> 1.5"},
      {:credo, "~> 1.0", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.0", only: [:dev, :test], runtime: false},
      {:hologram,
       if(url = System.get_env("HOLOGRAM_GIT"), do: [git: url], else: [path: "../.."])},
      {:jason, "~> 1.0"},
      {:mint, "~> 1.0", only: :test},
      {:phoenix, "~> 1.7"},
      {:wallaby, "~> 0.30", only: :test}
    ]
  end

  defp elixirc_paths(:test) do
    ["lib", "test/support" | app_paths()]
  end

  defp elixirc_paths(_env) do
    ["lib" | app_paths()]
  end

  def project do
    [
      aliases: aliases(),
      app: :hologram_cluster_tests,
      # credo:disable-for-next-line Credo.Check.Refactor.AppendSingleItem
      compilers: Mix.compilers() ++ [:hologram],
      deps: deps(),
      elixir: "~> 1.0",
      elixirc_options: [warnings_as_errors: true],
      elixirc_paths: elixirc_paths(Mix.env()),
      dialyzer: [
        plt_add_apps: [:ex_unit, :iex, :mix],
        plt_core_path: "priv/plts/core.plt",
        plt_local_path: "priv/plts/project.plt"
      ],
      listeners: [Phoenix.CodeReloader],
      start_permanent: Mix.env() == :prod,
      version: "0.1.0"
    ]
  end
end
