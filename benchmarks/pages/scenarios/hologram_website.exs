# The Hologram website's scenario, run with --app <path to the website>: how a run builds the site,
# the pages it measures and the steps it takes on each. See
# bench/hologram_pages_benchmark/scenario.ex for the keys and scenarios/pages.exs for the steps.

# Every page without route params, so each loads at a fixed path: all but the client runtime
# reference's module and function pages.
paths = [
  "/",
  "/blog",
  "/blog/backing-hologram",
  "/blog/elixir-to-javascript-porting-initiative",
  "/blog/hologram-awarded-eef-stipend",
  "/blog/hologram-partners-with-curiosum",
  "/blog/hologram-v0-10",
  "/blog/hologram-v0-11",
  "/blog/hologram-v0-12",
  "/blog/hologram-v0-13",
  "/blog/hologram-v0-5-0-released",
  "/blog/hologram-v0-6-0-released",
  "/blog/hologram-v0-8-0-javascript-interop",
  "/blog/hologram-v0-9",
  "/blog/hologram-vscode-extension-released",
  "/blog/local-first-means-three-different-things",
  "/blog/porting-initiative-delivers-hologram-v0-7-0",
  "/blog/seeking-sustainable-sponsorship",
  "/community",
  "/courses",
  "/courses/confirmed",
  "/demos/bouncing-ball",
  "/demos/space-invaders",
  "/demos/svg-drawing",
  "/docs/actions",
  "/docs/ai-coding-agents",
  "/docs/architecture",
  "/docs/assets",
  "/docs/bundling",
  "/docs/commands",
  "/docs/components",
  "/docs/configuration",
  "/docs/context",
  "/docs/cookies",
  "/docs/data-layer",
  "/docs/data-layer/access-control",
  "/docs/data-layer/database-setup",
  "/docs/data-layer/entities",
  "/docs/data-layer/jobs",
  "/docs/data-layer/migrations",
  "/docs/data-layer/queries",
  "/docs/data-layer/reading-data",
  "/docs/data-layer/roles",
  "/docs/data-layer/sync-and-offline",
  "/docs/data-layer/writing-data",
  "/docs/deploying",
  "/docs/dom",
  "/docs/error-pages",
  "/docs/events",
  "/docs/forms",
  "/docs/installation",
  "/docs/introduction",
  "/docs/javascript-interop",
  "/docs/layouts",
  "/docs/middleware",
  "/docs/navigation",
  "/docs/pages",
  "/docs/quick-start",
  "/docs/realtime",
  "/docs/roadmap",
  "/docs/security",
  "/docs/session",
  "/docs/template-syntax",
  "/docs/testing",
  "/newsletter",
  "/newsletter/check-your-email",
  "/newsletter/confirmed",
  "/reference/client-runtime",
  "/reference/client-runtime/elixir",
  "/reference/client-runtime/erlang",
  "/reference/contributing",
  "/reference/features",
  "/reference/package-naming",
  "/reference/reporting-vulnerabilities",
  "/reference/sponsor",
  "/showcase",
  "/showcase/combat-log",
  "/showcase/fgbmfi-connect",
  "/showcase/holodeck",
  "/showcase/hologram-website",
  "/showcase/pipe-racer",
  "/showcase/playfacetoface",
  "/showcase/scrawly",
  "/showcase/submit",
  "/showcase/submitted",
  "/ui",
  "/ui/confirmed"
]

# Appended to the copy's config/prod.exs, whose later config wins: no errors sent to Sentry, and
# no GitHub stars fetched at boot. The one secret config/runtime.exs needs in prod,
# SECRET_KEY_BASE, the driver gives every server.
prod_overrides = """

# Added by the pages benchmark for a local prod run.
config :sentry, dsn: nil

config :hologram_website, fetch_github_stars?: false
"""

%{
  # The site's own build, in the order its deploy runs it: the asset tools, the minified assets
  # and their digests, then the compile, which builds Hologram's bundles.
  build: [["assets.setup"], ["assets.deploy"], ["compile"]],
  pages: Enum.map(paths, &%{path: &1}),
  prepare: fn app_path ->
    app_path
    |> Path.join("config/prod.exs")
    |> File.write!(prod_overrides, [:append])
  end
}
