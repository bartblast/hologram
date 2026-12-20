# The raw speed scenario: the /raw page alone, whose buttons run plain computation with hardly any
# rendering. Each button times one kind of compiled code, like fun calls or integer matches.
#
# When to run it: after a change to how Elixir is compiled to JS, or to the runtime functions
# compiled code calls. The normal run (pages.exs) says whether real pages got faster or slower.
# This one says which kind of code did, by how much, and shows a gain that rendering hides there.
#
# How to run it, in benchmarks/pages:
#
#   mix run --no-start bench.exs <ref_a> <ref_b> --scenario raw
#
# Side a is the baseline, like dev, and side b the change, like WORKTREE for the working tree. For a
# quick look while working on a change, add --runs 5 --warmup 1.
#
# What to read in the report (results/<date>-raw-<sha_a>-<sha_b>.md): in the /raw table under
# Timings, the rows named like an action, such as fun_call. Their b / a column is side b's time over
# side a's, so 0.50 means side b takes half the time. Skip the rows ending in render, and first load
# and boot render: they time the page, not the code. "Raw speed" in README.md says more.
#
# How to add a case:
#
#   1. In app/pages/raw_page.ex, add a button, an action that puts its result in the state, and a
#      comment that says what it stresses and why it's that size. Loop in chunks of @chunk steps, as
#      the others do.
#   2. Add the action to the list below. Its button's id is the action's name with dashes.
#   3. Add it to the table under "Raw speed" in README.md.
#   4. Do a quick run, and change the number of chunks until the faster side takes at least 1 ms.

actions = [
  "fib",
  "nested",
  "loop",
  "integer_match",
  "arithmetic",
  "raising_guard",
  "constant_match",
  "remote_call",
  "fun_call",
  "binary_match"
]

# Each action is clicked this many times per load, and the report takes their mean.
clicks = 10

steps =
  for action <- actions,
      total <- 1..clicks//1,
      step <- [{:click, "##{String.replace(action, "_", "-")}"}, {:wait, action, total}],
      do: step

# The same app, built and served as in the normal run.
{scenario, _binding} =
  __DIR__
  |> Path.join("pages.exs")
  |> Code.eval_file()

# The wait keeps the replica's fill, which runs in the background on every page, from running under
# the actions.
%{scenario | pages: [%{path: "/raw", steps: [:wait_synced | steps]}]}
