defmodule HologramNoUserTestsWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :hologram_no_user_tests

  @session_options [
    key: "hologram_no_user_tests_session",
    same_site: "Lax",
    signing_salt: "a9b7d4dc",
    store: :cookie
  ]

  plug Plug.Static,
    at: "/",
    from: :hologram_no_user_tests,
    gzip: false,
    only: ~w(assets fonts images favicon.ico robots.txt)

  if code_reloading? do
    plug Phoenix.CodeReloader
  end

  plug Plug.RequestId

  plug Plug.Parsers,
    json_decoder: Phoenix.json_library(),
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"]

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options

  plug Hologram.Router
end
