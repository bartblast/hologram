# Pages benchmark

Bundle sizes and action and render times of real pages, for two Git refs of Hologram side by side. Run it after any big change to the compiler or the runtime. By default it measures 14 pages of its own app, which each stress one kind of work, and it can measure any other Hologram app given by path. One more page times plain computation, see [Raw speed](#raw-speed).

## Running it

In this folder:

```
mix deps.get
mix run --no-start bench.exs <ref_a> <ref_b> [options]
```

`--no-start` keeps the app from booting in the driver, which only builds, serves and drives the copies.

A ref is anything Git takes for a commit, like a branch, a tag or a sha. `WORKTREE` stands for the working tree as it is, uncommitted changes included. Side a is the baseline and side b is compared against it.

This folder's app uses Hologram's data layer, which came in v0.13.0, so it doesn't build against older refs.

Options:

1. `--app PATH` measures the Hologram app at the path instead of this folder's app.
2. `--scenario NAME` takes `scenarios/NAME.exs` as the app's scenario. By default it's the one named like the app's folder, and `pages` for this folder's app.
3. `--runs N` sets the counted loads per side in each of the two passes, 30 by default.
4. `--warmup N` sets the warm-up loads per side, 5 by default.
5. `--dry-run` builds and serves both sides, prints their URLs and stops them, to check the setup.

It needs:

1. Postgres on localhost with the `postgres`/`postgres` user, for this folder's app. Each side's server gets a database of its own, `hologram_pages_benchmark_a` and `hologram_pages_benchmark_b`, which a run drops at its start and the server creates and seeds when it boots.
2. Network access, since every build is from scratch and downloads its deps and tools.
3. Ports 4100 and 4101 free, for side a's and side b's servers, and port 4099, which a run holds so that no other can start.
4. Google Chrome, at `/Applications/Google Chrome.app` or the path in `CHROME_PATH`. It must be recent enough to take `urlPatterns` in the DevTools protocol's `Network.setBlockedURLs`, which the run blocks other origins with. Chrome 159 is.

Only one run at a time can go on a machine, dry runs and other clones of the repo included, since runs share the ports and the databases. A second one stops with an error before it changes anything. Port 4099 frees itself when a run ends, however it ends. A run started right after another was killed first waits for what that one started to stop.

## How it runs

1. Each ref's Hologram is exported into `tmp/bench/a-hologram` and `tmp/bench/b-hologram` with `git archive`, so the run never checks anything out or changes the repo. `WORKTREE` copies the working tree without `_build`, `deps`, `node_modules` and `tmp` folders. Both are exported before the first build, so edits made after that don't count.
2. The app is copied once into `tmp/bench/app`, so both sides build from the same files even when its folder changes during the run. That copy is then copied per side into `tmp/bench/a-app` and `tmp/bench/b-app`, without `_build`, `deps`, `.git`, `node_modules`, `tmp`, `results` and `*.env` files. Its Hologram dep is pointed at that side's export, and `deps/hologram` links to it too. The scenario's `prepare` then adjusts the copy for a local prod run.
3. Each copy fetches its deps and runs the scenario's build steps in prod. The copy keeps the app's own `.tool-versions`, so it builds with the Elixir and OTP the app pins, which the run prints. `mix deps.get` may move other deps to newer patch versions than the app's lock has.
4. Both sides start in prod at once, side a on port 4100 and side b on 4101, each as an OS process of its own with a throwaway secret. Each server is up once the scenario's first page answers, and both are stopped with everything they started when the run ends, fails or is interrupted.

5. Headless Chrome measures both sides' pages, driven by `benchmarks/javascript/pages/browser.mjs` over the DevTools protocol, and the run writes its report to `results/<date>-<scenario>-<sha_a>-<sha_b>.md`. A report is never overwritten: when the name is taken, the new one gets a counter, like `-2`.

Logs land in `tmp/bench`: `app-copy.log` for the app's copy, `a-build.log` and `b-build.log` for the builds, `a-server.log` and `b-server.log` for the servers, `browser.log` for the browser part. Chrome's profile is in `tmp/bench/chrome-profile` during a run, and the next run removes the one an interrupted run left.

## What it measures

Each page of the scenario loads once per side, each load in a browser context of its own, so the sides share no cookies or storage. Pages reach only their own server: other origins and `/assets/analytics.js` are blocked, so third-party scripts neither count nor run. The frames, workers and WebSockets of a page could still reach the other side's server, and nothing else. A timed load ends only once the server has answered every request the page made to it, so what its steps wrote is saved before the next load. A load that throws, logs a console error, answers with an error status or leads to another page, like a login one, fails the run, since a broken bundle or the wrong page would make every number meaningless. So does a page that stops answering for 5 minutes, like one stuck in an endless loop, and the error names the page and the step.

Each load gets a window 800 by 600 pixels, narrow enough that a page's drawer menu is there to use.

Sizes count the Hologram bundles a page loads, the files under `/hologram/`: the runtime, the page bundle and any chunk bundles. Other scripts and styles don't count.

Timings are taken on the pages whose scenario entry has steps or a nav link. Before each such load, the browser puts an array at `globalThis.Hologram.timings`, where the runtime then records how long each action and render took. The runtime records nothing without that array, and it turns its per-function profiling off while it records, so the logging never counts. Each load runs the page's steps, then clicks its nav link when it has one. The measurements of a load:

1. `first load`: from the start of the navigation to the end of the boot render.
2. `boot render`: the boot render.
3. An action's name, like `change_row`: each run of the action. When the steps wait for a number of its runs, only that many count, so a page that keeps acting, like a game that ticks on, counts as many runs on every load.
4. The action's name followed by `render`, like `change_row render`: the render right after each counted run of the action.
5. `navigation`: from pressing the nav link to the end of the next page's render. The press comes at a random moment of the browser's frame, so neither side gains from where in the frame it lands.
6. A name a step gives: a timed wait for sync, from the start of the navigation to the sync stream saying the browser holds everything, or a reload, from the start of the reload to the end of its boot render.

Each timed page first loads `--warmup` times per side, then `--runs` times per side in each of two passes, the sides taking turns, which one goes first switching every load, and the pages one after the other in each pass. A side whose Hologram has no timing recorder, like a ref from before it, gets sizes only, and the report says why the timings were skipped.

A full run of the `pages` scenario takes a little over two hours: with the defaults, each of its 14 timed pages loads 65 times per side, and a load takes a few seconds, most of all on the pages that fill the browser's replica with the 10,000 products. The actions repeated 1,000 times per load on the animation and big list pages take about 10 minutes of it.

## Reading the report

The setup table names each side's ref, commit, Elixir and OTP, and how long its build took. Under it are the machine, its load average before measuring, the Chrome and Node versions, and the commit the app was copied from, with whether its folder had uncommitted changes. Two reports compare only when they measured the same app.

The sizes table gives per page the sum of the Brotli sizes (quality 11) of its bundles on each side, in bytes, and side b's sum over side a's. A ratio above 1 means side b ships more. The line under it names the page with the largest ratio, and the next ones list the pages where side b's sum is more than 2 times side a's, by the exact bytes, since a ratio just over 2 shows as 2.00. The files list after it gives each bundle a page loads per side, as served, gzipped (level 9) and Brotli compressed. File names carry a digest of their content, so they differ between the sides when the content does.

The timings give per timed page and measurement each side's median, in milliseconds, of the per-load means over both passes, with the 25th and 75th percentiles, side b's median over side a's, each side's noise gap and the verdict. A side's noise gap is how far apart the medians of its two passes are, over its median. Side b is slower when its median is above side a's by more than the larger of the two gaps, and by more than 3%. The line above the tables counts the measurements that pass and lists the slower ones, and any measurement a side lacks in some of its loads, which gets no verdict.

The browser coarsens its timer to 0.1 ms, since the pages aren't cross-origin isolated. A per-load mean over many runs moves in finer steps than one run, so the scenarios run the tiny actions a page can cheaply repeat, like starting and stopping the animation, 1,000 times per load, with the `{:repeat, times, steps}` step. Small ones whose render is the costly part, like sorting the catalog, run 20 times. The other small actions run a few times per load, so read a "slower" on one of those with care. An action a page can run only once per load, and that is too small to judge by one run, is named in the page's `one_run`: its row keeps its times, says "one run per load, too small to judge" and counts neither as passing nor as slower. A load where it ran any other number of times fails the run. A ratio of medians under about a millisecond still says less than one of larger medians.

A "slower" is a reason to look again, not yet a finding. Confirm it with a rerun with the sides swapped, the same two refs in the other order. A real slowdown stays with its ref, so the ratio then comes out below 1. When it comes out around or above 1 again, it was noise or something about the side, not the ref. To rerun only the pages in question, use a scenario that lists just those.

### An example

[`results/2026-12-19-pages-50af1d9-9ccc7d9.md`](results/2026-12-19-pages-50af1d9-9ccc7d9.md) is the report of a full run of this folder's app. Both its refs have the same library code, so it shows how much the numbers move by themselves. It still calls 3 of 111 measurements slower: the `navigation` of `/animation` (1.06) and of `/featured` (1.12), and the `next_filter` of `/catalog` (1.03, 0.36 against 0.38 ms). The library can't have caused any of them, since it's the same on both sides, so they are false alarms. The two `navigation` ones come partly from how the run clicked: the report is from before nav links were clicked at a random moment of the frame. It's also from before reports named the app's commit. Expect a false alarm now and then in any run. These weren't rerun with the sides swapped.

Git ignores the other reports in `results/`. To commit one on purpose, add it with `git add -f`.

## Raw speed

The `raw` scenario measures one page, `/raw`, whose buttons run plain computation with hardly any rendering. On the other pages most of the time can go to rendering, which hides a change in the compiled code. Here it shows in full. Run it after a change to how Elixir is compiled to JS, or to the runtime functions that compiled code calls:

```
mix run --no-start bench.exs <ref_a> <ref_b> --scenario raw
```

While working on a change, a quick run against the working tree is enough:

```
mix run --no-start bench.exs dev WORKTREE --scenario raw --runs 5 --warmup 1
```

That takes 5 to 10 minutes, builds included, and the full run 20 to 30.

Each load clicks every button 10 times. The buttons, by the name of the action they run:

| Action | What it measures |
| --- | --- |
| `fib` | a function calling itself, not in tail position |
| `nested` | nested `case`, `if`, `cond` and `with` |
| `loop` | a tail-recursive loop that does almost nothing |
| `integer_match` | picking a clause by a literal integer |
| `arithmetic` | `<`, `>`, `+`, `*` and `div` on small integers |
| `raising_guard` | guards that raise, so their clause doesn't match |
| `constant_match` | matching a whole constant tuple, like `{:num, 0}` |
| `remote_call` | calls to functions of another module |
| `fun_call` | calls of a captured function and of an anonymous one |
| `binary_match` | walking a binary with `<<char, rest::binary>>` |

To read the report, go to the `/raw` table under Timings:

1. Look at the rows named like an action. Their `b / a` is side b's time over side a's, so 0.50 means side b takes half the time and 2.00 means twice the time.
2. Skip the `render` rows, `first load` and `boot render`. They time the page around the code.
3. Every action but `fib` is a loop, so its time includes the loop's own steps. When `loop` changed too, part of the change in the others comes from there.
4. A row tells about one kind of code, not about an app. Whether real pages got faster is what the `pages` scenario is for.
5. `raising_guard` does something else with code compiled from Elixir source instead of bytecode. There the error gets out of the guard (#1310), so the page rescues it, and the row times the raise and the rescue.

The verdicts work as in the other reports, and so does the advice on confirming a "slower" one.

To add a case:

1. In `app/pages/raw_page.ex`, add a button and an action that puts its result in the state, so the work can't be dropped. Say in a comment what it stresses and why it's that size.
2. Loop in chunks of `@chunk` steps, like the other actions. A much longer recursion overflows the browser's stack with code compiled from Elixir source.
3. Add the action's name to the list in `scenarios/raw.exs`. The button's id is the same name with dashes, like `fun-call` for `fun_call`.
4. Add a row to the table above.
5. Do a quick run, and change the number of chunks until the faster side takes at least 1 ms. The browser's clock moves in steps of 0.1 ms.

The Erlang compiler can simplify a small example until the code it was meant to measure is gone, like turning a call of a known fun into a plain call. When a number looks too good, check the BEAM code with `:beam_disasm.file/1`.

## Scenarios

A scenario file says how to build and measure one app: its pages, the steps to take on each timed one and its nav link, its build steps, its `prepare` and its database. `bench/hologram_pages_benchmark/scenario.ex` lists the keys and `scenarios/pages.exs` the steps. This folder's app has two, `pages.exs` and `raw.exs`, and the Hologram website has `hologram_website.exs`. To measure another app, write a scenario for it.

The website stops its compile when its client runtime reference cache was made from another Hologram commit than its `mix.lock` holds. To measure it anyway, set the site's own switch for the run:

```
SKIP_CLIENT_RUNTIME_REFERENCE_CACHE_CHECK=true mix run --no-start bench.exs <ref_a> <ref_b> --app <path to the website>
```
