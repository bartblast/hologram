# The benchmark app's default scenario: how a run builds the app, the pages it measures and the
# steps it takes on each. The /raw page isn't here, raw.exs measures it. See
# bench/hologram_pages_benchmark/scenario.ex for the keys.
#
# Each page is loaded, which times its boot render, then its steps run in order, and then its nav
# link is clicked, which times the navigation to the next page. Steps:
#
#   {:click, selector} - clicks the element the CSS selector finds
#   {:wait, action, total} - waits until the page has recorded total entries of the action, named
#     without its colon, since it loaded. A total rather than a count since the step before, since
#     a click runs its action before it returns, and a burst's chained ones right after, or one by
#     one after their delay.
#   {:key, key} - presses and releases the key, named as in KeyboardEvent.key, on the focused
#     element. A one-character key types the character.
#   :wait_synced - waits until the sync stream has said the browser holds every entity it may
#     read: a synced event whose scope is all, the marker the feature tests' sync gate waits for.
#   {:wait_synced, name} - waits as :wait_synced does, and times the load's navigation start to
#     that synced event as the measurement name, which can't be first load, boot render,
#     navigation or end in render, the names the benchmark gives its own measurements.
#   {:reload, name} - reloads the page in the same browser context, which keeps what the browser
#     saved in IndexedDB, and times the new load's boot render as the measurement name. The waits
#     after it count the new load's entries. The browser saves what sync sent after the synced
#     event, so a reload after a wait for it measures reading the replica back only once the wait
#     has also let the saving end (no IndexedDB writes for a while). Otherwise it fills again.
#   {:pause, ms} - waits the given milliseconds, like for a CSS transition to end before a click.
#   {:mouse_down, selector} - presses the left mouse button in the middle of the element the
#     selector finds, with no move before it, so a move action runs only for the moves that
#     follow.
#   {:mouse_move, selector, dx, dy} - moves the mouse to the given offset in pixels from the
#     middle of the element, the button still pressed after a :mouse_down.
#   :mouse_up - releases the left button where the mouse is.
#   {:repeat, times, steps} - runs the steps the given times, which may be :click, :wait,
#     :mouse_down and :mouse_up. A wait's total counts from the start of each run. Every run it
#     waits for counts toward the action's per-load mean. The steps run in the page, with events
#     made by a script, so a run costs little more than its actions and their renders.
#
# A click or mouse step takes the first element the selector finds that's shown, scrolled into
# view, so a selector can match links a hidden menu holds too.
#
# The app has entity types, so every load fills an empty replica with the 10,000 products and the
# bundles in the background, whatever page it loads. Every page waits for that first, so no fill
# runs under its measured actions, and the data layer pages query a whole replica. A page whose
# steps start with a timed wait for it keeps that one.
#
# A scaled action is clicked a few times per load, and its per-load mean is what the report
# takes. An action under half a millisecond whose render is the costly part, like the catalog's
# sorting, is clicked 20 times, which keeps one 0.1 ms step of the browser's clock at 2 to 4% of
# its mean. A burst is one click that chains its 100 actions, like the animation page's ticks.
#
# An action that takes a fraction of a millisecond and that a load would run once, like the one
# that starts a burst, is repeated 1,000 times per load, since one run is hardly longer than a step
# of the clock. The page is emptied first, see its stop action, so a run's renders
# are small. What a render of the full page takes, the page's other actions measure.
#
# The nav links point at the next page, so a page's navigation timing is the render of the page
# after it.

# Clicks the selector the given times, each click waited on. Done is how many entries of the
# action the page recorded before.
clicks = fn selector, action, done, times ->
  Enum.flat_map((done + 1)..(done + times)//1, fn total ->
    [{:click, selector}, {:wait, action, total}]
  end)
end

# Clicks the input, which focuses it, then types the text one key at a time, each keystroke's
# action waited on. Done is as in clicks.
type = fn selector, action, done, text ->
  keys =
    text
    |> String.graphemes()
    |> Enum.with_index(done + 1)
    |> Enum.flat_map(fn {key, total} -> [{:key, key}, {:wait, action, total}] end)

  [{:click, selector} | keys]
end

# Runs each click, given as its selector and the action it runs, in turn, 1,000 times over.
repeat = fn clicks ->
  steps =
    Enum.flat_map(clicks, fn {selector, action} ->
      [{:click, selector}, {:wait, action, 1}]
    end)

  {:repeat, 1_000, steps}
end

# The catalog sorted 20 times, by another field each time, ending on the name it starts with.
catalog_sorts =
  ["#sort-stock", "#sort-name", "#sort-price"]
  |> Stream.cycle()
  |> Enum.take(20)
  |> Enum.with_index()
  |> Enum.flat_map(fn {selector, done} -> clicks.(selector, "sort_by", done, 1) end)

nav_link = fn path -> "nav a[href=\"#{path}\"]" end

pages = [
  %{
    path: "/big-list",
    steps:
      clicks.("#change-row", "change_row", 0, 5) ++
        [
          {:click, "#start-burst"},
          {:wait, "burst_row", 100},
          repeat.([{"#stop-burst", "stop_burst"}, {"#start-burst", "start_burst"}])
        ],
    nav_link: nav_link.("/sorted-list")
  },
  %{
    path: "/sorted-list",
    steps:
      clicks.("#sort-value", "sort_by", 0, 1) ++
        clicks.("#sort-label", "sort_by", 1, 1) ++
        clicks.("#sort-value", "sort_by", 2, 2) ++
        clicks.("#next-filter", "next_filter", 0, 3),
    nav_link: nav_link.("/deep-tree")
  },
  %{
    path: "/deep-tree",
    steps:
      clicks.("#bump-version", "bump_version", 0, 20) ++
        clicks.("#mark-leaf", "mark_leaf", 0, 3),
    nav_link: nav_link.("/many-components")
  },
  %{
    path: "/many-components",
    steps:
      clicks.("#toggle-highlight", "toggle_highlight", 0, 4) ++
        clicks.("#bump-card", "bump_card", 0, 5) ++
        clicks.("#counter-7", "increment", 0, 20),
    nav_link: nav_link.("/strings")
  },
  %{
    path: "/strings",
    steps: clicks.("#reformat", "reformat", 0, 3) ++ clicks.("#censor", "censor", 0, 4),
    nav_link: nav_link.("/big-state")
  },
  %{
    path: "/big-state",
    steps:
      clicks.("#restock", "restock", 0, 3) ++
        clicks.("#retune", "retune", 0, 3) ++
        clicks.("#sell", "sell", 0, 5),
    nav_link: nav_link.("/tree-walk")
  },
  %{
    path: "/tree-walk",
    steps: clicks.("#evaluate", "evaluate", 0, 4) ++ clicks.("#simplify", "simplify", 0, 4),
    nav_link: nav_link.("/math")
  },
  %{
    path: "/math",
    steps: clicks.("#recompute", "recompute", 0, 4) ++ clicks.("#rebucket", "rebucket", 0, 4),
    nav_link: nav_link.("/animation")
  },
  %{
    path: "/animation",
    steps: [
      {:click, "#start"},
      {:wait, "tick", 100},
      repeat.([{"#stop", "stop"}, {"#start", "start"}])
    ],
    nav_link: nav_link.("/form")
  },
  %{
    path: "/form",
    steps:
      type.("#username", "validate", 0, "bodiel7") ++
        type.("#email", "validate", 7, "eve@example.org") ++
        type.("#age", "validate", 22, "42") ++
        type.("#birthday", "validate", 24, "1984-02-29") ++
        type.("#website", "validate", 34, "https://example.org/eve"),
    nav_link: nav_link.("/catalog")
  },
  %{
    path: "/catalog",
    steps:
      clicks.("#next-filter", "next_filter", 0, 4) ++
        catalog_sorts ++
        clicks.("#next-page", "next_page", 0, 20),
    nav_link: nav_link.("/featured")
  },
  %{
    path: "/featured",
    # An even number, so the load features each product it touches and takes it back.
    steps: clicks.("#toggle-featured", "toggle_featured", 0, 10),
    nav_link: nav_link.("/inventory")
  },
  %{
    path: "/inventory",
    # The fill into an empty replica, then a reload, which reads the replica back from IndexedDB
    # and catches up with the server.
    steps: [{:wait_synced, "fill"}, {:reload, "reload"}, {:wait_synced, "catch_up"}],
    nav_link: nav_link.("/bundles")
  },
  %{
    path: "/bundles",
    # Creates a bundle, edits it, creates 100 samples of it and deletes them all, so a load leaves
    # the database as it found it. The edit drops the lead, so the next pick leads, and changes the
    # links. The name sorts before the seeded bundles' names, so the list shows it.
    steps:
      type.("#name", "validate", 0, "Autumn picks 7") ++
        type.("#discount", "validate", 14, "25") ++
        clicks.("#pick-0", "pick", 0, 1) ++
        clicks.("#pick-3", "pick", 1, 1) ++
        clicks.("#pick-5", "pick", 2, 1) ++
        clicks.("#save", "save", 0, 1) ++
        clicks.("#pick-0", "pick", 3, 1) ++
        clicks.("#pick-3", "pick", 4, 1) ++
        clicks.("#pick-8", "pick", 5, 1) ++
        clicks.("#save", "save", 1, 1) ++
        clicks.("#create-samples", "create_samples", 0, 1) ++
        clicks.("#delete", "delete", 0, 1),
    nav_link: nav_link.("/big-list")
  }
]

with_sync_wait = fn
  [{:wait_synced, _name} | _rest] = steps -> steps
  steps -> [:wait_synced | steps]
end

%{
  build: [["compile"]],
  # Each side's server gets a database of its own, named after this one, see the driver.
  database: "hologram_pages_benchmark",
  pages: Enum.map(pages, &%{&1 | steps: with_sync_wait.(&1.steps)})
}
