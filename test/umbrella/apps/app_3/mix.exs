defmodule App3.MixProject do
  use Mix.Project

  defp deps do
    [
      {:hologram,
       if(url = System.get_env("HOLOGRAM_GIT"), do: [git: url], else: [path: "../../../.."])}
    ]
  end

  def project do
    [
      app: :app_3,
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps: deps(),
      deps_path: "../../deps",
      elixir: "~> 1.0",
      elixirc_options: [warnings_as_errors: true],
      elixirc_paths: ["app"],
      lockfile: "../../mix.lock",
      start_permanent: Mix.env() == :prod,
      version: "0.1.0"
    ]
  end
end
