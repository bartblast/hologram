# The benchmark app's own scenario: the pages a run measures and the steps it takes on each.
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
#
# The app has entity types, so every load fills an empty replica with the 10,000 products in the
# background, whatever page it loads. Every page waits for that first, so no fill runs under its
# measured actions, and the data layer pages query a whole replica.
#
# A scaled action is clicked a few times per load, and its per-load mean is what the report
# takes. A burst is one click that chains its 100 actions, like the animation page's ticks.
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

nav_link = fn path -> "nav a[href=\"#{path}\"]" end

pages = [
  %{
    path: "/big-list",
    steps:
      clicks.("#change-row", "change_row", 0, 5) ++
        [{:click, "#start-burst"}, {:wait, "burst_row", 100}],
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
      clicks.("#bump-version", "bump_version", 0, 3) ++
        clicks.("#mark-leaf", "mark_leaf", 0, 3),
    nav_link: nav_link.("/many-components")
  },
  %{
    path: "/many-components",
    steps:
      clicks.("#toggle-highlight", "toggle_highlight", 0, 4) ++
        clicks.("#bump-card", "bump_card", 0, 5) ++
        clicks.("#counter-7", "increment", 0, 5),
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
    steps: [{:click, "#start"}, {:wait, "tick", 100}],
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
        clicks.("#sort-price", "sort_by", 0, 1) ++
        clicks.("#sort-stock", "sort_by", 1, 1) ++
        clicks.("#sort-name", "sort_by", 2, 1) ++
        clicks.("#next-page", "next_page", 0, 4),
    nav_link: nav_link.("/featured")
  },
  %{
    path: "/featured",
    # An even number, so the load features each product it touches and takes it back.
    steps: clicks.("#toggle-featured", "toggle_featured", 0, 10),
    nav_link: nav_link.("/big-list")
  }
]

%{pages: Enum.map(pages, &%{&1 | steps: [:wait_synced | &1.steps]})}
