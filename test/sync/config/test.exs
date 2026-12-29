import Config

# The test node serves the app itself: the simulated clients reach it over HTTP and SSE, as a
# browser would. Port 0 has the OS pick a free port, so runs that overlap on one machine never
# share one. The test helper reads the port the listener got, and puts it into the URL
# `Endpoint.url/0` names.
config :hologram_sync_tests, HologramSyncTestsWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 0],
  secret_key_base: "aa602d960c615cd84814af51fbbcddd7ff7c8bccc77bcb8f0a1e792f254d5e79",
  server: true

# These tests share the run's database, and a process that belongs to no test uses it too instead of
# raising. They don't get a database each, since the consistency run is about the pools and the
# dispatcher the app runs with on its own database. On a test's own database, one small pool does the
# work of all those pools.
config :hologram, :shared_test_database, true

config :logger, level: :warning
