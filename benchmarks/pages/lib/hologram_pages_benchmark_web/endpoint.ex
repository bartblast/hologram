defmodule HologramPagesBenchmarkWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :hologram_pages_benchmark

  @session_options [
    key: "hologram_pages_benchmark_session",
    same_site: "Lax",
    signing_salt: "Qd4mZk8R",
    store: :cookie
  ]

  plug Plug.Static,
    at: "/",
    from: :hologram_pages_benchmark,
    gzip: false,
    only: ~w(hologram)

  plug Plug.Parsers,
    json_decoder: Phoenix.json_library(),
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"]

  plug Plug.Session, @session_options

  plug Hologram.Router
end
