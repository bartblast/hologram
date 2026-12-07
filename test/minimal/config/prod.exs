import Config

# Only the release test builds this env, and it boots the release without serving anything.
config :hologram_minimal_tests, HologramMinimalTestsWeb.Endpoint,
  secret_key_base: "Wq3bS9tXfV7mKpL2yHn8RdC4uZjE6gAoT1iBvN5sPcY0xMkQlGwFhJrUaDe7Oz2I",
  server: false

config :logger, level: :warning
