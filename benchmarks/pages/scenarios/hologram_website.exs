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

# The pages timed too, each with its steps. The demos link nowhere, so they have no nav link. The
# docs layout's pages link through its menu, which the browser's 800 px wide window keeps in a
# drawer: it's opened first, and its slide-in transition waited out.
toggle_drawer = fn opens ->
  Enum.flat_map(1..opens//1, fn total ->
    [
      {:click, ~s|button[aria-label="Toggle navigation"]|},
      {:wait, "open_drawer_nav", total},
      {:pause, 400},
      {:click, ~s|button[aria-label="Toggle navigation"]|},
      {:wait, "close_drawer_nav", total},
      {:pause, 400}
    ]
  end)
end

open_drawer = fn done ->
  [
    {:click, ~s|button[aria-label="Toggle navigation"]|},
    {:wait, "open_drawer_nav", done + 1},
    {:pause, 400}
  ]
end

# Runs the steps 1,000 times over, for actions that take a fraction of a millisecond and that a
# page otherwise runs once, see scenarios/pages.exs.
repeat = fn steps -> {:repeat, 1_000, steps} end

drawer_link = fn path -> ~s|.nav-drawer a[href="#{path}"]| end

timed = %{
  # The boot render only.
  "/" => %{steps: [], nav_link: ~s|a[href="/docs/introduction"]|},
  # The game starts ticking itself at boot. 60 ticks, then the left arrow pressed and released 10
  # times while it ticks on. Only the first 60 ticks count, so every load counts as many.
  "/demos/space-invaders" => %{
    steps:
      [{:wait, "tick", 60}] ++
        Enum.flat_map(1..10, fn total ->
          [{:key, "ArrowLeft"}, {:wait, "press_left", total}, {:wait, "release_left", total}]
        end)
  },
  # A stroke of 50 moves across the canvas, each move's action waited on, then a dot drawn and
  # cleared over and over.
  "/demos/svg-drawing" => %{
    steps:
      [{:mouse_down, "svg.cursor-crosshair"}] ++
        Enum.flat_map(1..50, fn total ->
          dy = round(60 * :math.sin(total / 5))

          [
            {:mouse_move, "svg.cursor-crosshair", total * 4 - 100, dy},
            {:wait, "draw_move", total}
          ]
        end) ++
        [
          :mouse_up,
          repeat.([
            {:mouse_down, "svg.cursor-crosshair"},
            {:wait, "start_drawing", 1},
            :mouse_up,
            {:wait, "stop_drawing", 1},
            {:click, "button"},
            {:wait, "clear_canvas", 1}
          ])
        ]
  },
  # 60 animation frames, then pause, then started, paused and reset over and over. A start's first
  # frame comes 16 ms later, when the ball is paused again, and does nothing.
  "/demos/bouncing-ball" => %{
    steps: [
      {:click, "div.gap-3 > button:first-child"},
      {:wait, "animate_ball", 60},
      {:click, "div.gap-3 > button:first-child"},
      {:wait, "pause_animation", 1},
      repeat.([
        {:click, "div.gap-3 > button:first-child"},
        {:wait, "start_animation", 1},
        {:click, "div.gap-3 > button:first-child"},
        {:wait, "pause_animation", 1},
        {:click, "div.gap-3 > button:last-child"},
        {:wait, "reset_ball", 1}
      ])
    ]
  },
  # The video started by the page's init action, which nothing on the page runs again, then the
  # drawer to its menu, opened once, since /docs/actions opens it enough times to judge.
  "/ui" => %{
    one_run: ["play_video", "open_drawer_nav"],
    steps: [{:wait, "play_video", 1} | open_drawer.(0)],
    nav_link: drawer_link.("/docs/introduction")
  },
  # The docs layout's own actions: the drawer opened and closed five times, then opened to its
  # menu.
  "/docs/actions" => %{
    steps: toggle_drawer.(5) ++ open_drawer.(5),
    nav_link: drawer_link.("/docs/events")
  },
  # The showcase's entries share one page template: the video started at boot, then its sound
  # turned on, which hides the button that does it. The video then says its sound is on with an
  # action of its own. Its link to the docs is in the entry's text.
  "/showcase/pipe-racer" => %{
    one_run: ["play_video", "turn_sound_on", "sound_turned_on"],
    steps: [
      {:wait, "play_video", 1},
      {:click, "div.relative > button"},
      {:wait, "turn_sound_on", 1},
      {:wait, "sound_turned_on", 1}
    ],
    nav_link: ~s|a[href="/docs/actions"]|
  }
}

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
  pages: Enum.map(paths, &Map.merge(%{path: &1}, Map.get(timed, &1, %{}))),
  prepare: fn app_path ->
    app_path
    |> Path.join("config/prod.exs")
    |> File.write!(prod_overrides, [:append])
  end
}
