defmodule Hologram.Test.Fixtures.UmbrellaWithDeps.OwnAppFixtureB.MixProject do
  use Mix.Project

  @spec project() :: keyword
  def project do
    [
      app: :own_app_fixture_b,
      build_path: "../../_build",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      version: "0.0.0"
    ]
  end
end
