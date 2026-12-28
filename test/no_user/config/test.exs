import Config

# Port 0 has the OS pick a free port, so runs that overlap on one machine never share one. The
# test helper reads the port the listener got and puts it into the endpoint's URL.
config :hologram_no_user_tests, HologramNoUserTestsWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 0],
  secret_key_base: "e8cdcbbcecd691a6a7168cbc9704149e50c97297a6edb704951383b9bd79a621",
  server: true

# These tests share the run's database: a process that belongs to no test uses it instead of
# raising.
config :hologram, :shared_test_database, true

config :logger, level: :warning

config :wallaby,
  chromedriver: [
    # Optimize for GithHub Actions CI environment, see: https://github.com/elixir-wallaby/wallaby/issues/468#issuecomment-1113520767
    capabilities: %{
      chromeOptions: %{
        args: [
          "--disable-background-timer-throttling",
          "--disable-dev-shm-usage",
          "--disable-gpu",
          "--fullscreen",
          "--headless",
          "--no-sandbox",
          "--user-agent=Mozilla/5.0 (Windows NT 6.1) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/41.0.2228.0 Safari/537.36",
          "--window-size=1280,800"
        ]
      }
    }
  ],
  driver: Wallaby.Chrome,
  # Fixes occasional HTTPoison timeouts, see: https://github.com/elixir-wallaby/wallaby/issues/365
  hackney_options: [timeout: 60_000, recv_timeout: 60_000],
  max_wait_time: 30_000,
  otp_app: :hologram_no_user_tests,
  screenshot_dir: "./tmp/screenshots",
  screenshot_on_failure: true
