defmodule Hologram.Test.Fixtures.UmbrellaWithDeps.MixProject do
  use Mix.Project

  @spec project() :: keyword
  def project do
    [
      apps_path: "apps",
      version: "0.0.0"
    ]
  end
end
