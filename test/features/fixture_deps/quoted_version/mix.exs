defmodule QuotedVersion.MixProject do
  use Mix.Project

  # Mix requires a semantic version in project/0. The vsn given here replaces it in the .app file.
  def application do
    [
      vsn: ~c"1\"2"
    ]
  end

  def project do
    [
      app: :quoted_version,
      version: "1.0.0"
    ]
  end
end
