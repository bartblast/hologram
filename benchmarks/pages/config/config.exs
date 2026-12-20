import Config

config :hologram_pages_benchmark, HologramPagesBenchmarkWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  check_origin: false,
  http: [ip: {127, 0, 0, 1}, port: 4100],
  pubsub_server: HologramPagesBenchmark.PubSub,
  secret_key_base: "Lr8XwQ2nTf5KcV9yHm3BzJ6dPa1sGu4oEi7NqW0xRtYbMlCkSjAhDvFgZp2UeI8O",
  url: [host: "localhost"]

config :logger, level: :warning

config :phoenix, json_library: Jason
