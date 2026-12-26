defmodule Hologram.Test.Fixtures.UmbrellaWithDeps.PathDepFixture.MixProject do
  use Mix.Project

  @spec project() :: keyword
  def project do
    [
      app: :path_dep_fixture,
      version: "0.0.0"
    ]
  end
end
