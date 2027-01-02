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

# Lower than the default, so a write over it is refused in the browser only if the setting reached
# the bundles. Only the write queue page's "Create oversized" writes this much.
config :hologram, :sync, max_write_batch_size: 2_000_000

# Ships the pool of web workers in the runtime bundle, so the whole suite runs with it. Only the worker
# pool and worker processes tests start workers.
config :hologram, worker_pool: true

# Builds the code that several pages reach into files those pages share, so the whole suite runs with
# it.
config :hologram, share_page_code: true

config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

config :phoenix,
  json_library: Jason,
  plug_init_mode: :runtime

import_config "#{config_env()}.exs"
