import Config

config :hologram_no_user_tests, HologramNoUserTestsWeb.Endpoint,
  check_origin: false,
  code_reloader: true,
  debug_errors: true,
  http: [ip: {127, 0, 0, 1}, port: 4000],
  secret_key_base: "259132e8216e1bc288b6c8dbcf49845bdb4af066dc1dcccd66b7fbce051bc491",
  watchers: []

config :logger, :console, format: "[$level] $message\n"

config :phoenix, :stacktrace_depth, 20
