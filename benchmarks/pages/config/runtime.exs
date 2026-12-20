import Config

# A run starts both sides' servers at once, so each gets its own port, and in prod its own
# database, named by BENCH_DATABASE, so one side's writes never reach the other side's pages. The
# secret comes from the run too, a throwaway one.
if port = System.get_env("PORT") do
  config :hologram_pages_benchmark, HologramPagesBenchmarkWeb.Endpoint,
    http: [ip: {127, 0, 0, 1}, port: String.to_integer(port)]
end

if config_env() == :prod do
  config :hologram_pages_benchmark, HologramPagesBenchmarkWeb.Endpoint,
    secret_key_base: System.fetch_env!("SECRET_KEY_BASE"),
    server: System.get_env("PHX_SERVER") == "true"

  # The local Postgres the sync benchmark uses. Prod has no defaults, so every key is set.
  config :hologram, :database,
    database: System.get_env("BENCH_DATABASE", "hologram_pages_benchmark"),
    host: "localhost",
    password: "postgres",
    user: "postgres"
end
