import Config

config :hologram_feature_tests, HologramFeatureTestsWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  pubsub_server: HologramFeatureTests.PubSub,
  render_errors: [
    formats: [json: HologramFeatureTestsWeb.ErrorJSON],
    layout: false
  ],
  url: [host: "localhost"]

# The whole suite runs under Hologram's policy with Trusted Types enforced, so a script sink the
# runtime writes a plain string to fails whatever test reaches it. The img_src override exercises
# the merge with the defaults, and "default" lets a test create the default policy it needs.
config :hologram,
  content_security_policy: [
    img_src: [:self, "data:"],
    require_trusted_types_for: [:script],
    trusted_types: ["default"]
  ]

# Has the browser run this module as erlc compiled it, like the standard library.
# TODO: in #2300, when every module compiles from bytecode, remove this setting.
config :hologram, bytecode_elixir_modules: [HologramFeatureTests.CompiledElixirFixture]

# Lower than the default, so a write over it is refused in the browser only if the setting reached
# the bundles. Only the write queue page's "Create oversized" writes this much.
config :hologram, :sync, max_write_batch_size: 2_000_000

config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

config :phoenix,
  json_library: Jason,
  plug_init_mode: :runtime

import_config "#{config_env()}.exs"
