defmodule Hologram.Test.Fixtures.UmbrellaWithDeps.OwnAppFixtureA.MixProject do
  use Mix.Project

  @spec project() :: keyword
  def project do
    [
      app: :own_app_fixture_a,
      build_path: "../../_build",
      deps: [
        {:own_app_fixture_b, in_umbrella: true},
        {:path_dep_fixture, path: "../../path_dep_fixture"}
      ],
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      version: "0.0.0"
    ]
  end
end
