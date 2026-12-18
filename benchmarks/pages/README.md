# Pages benchmark

Bundle sizes and action and render times of real pages, for two Git refs of Hologram side by side. Run it after any big change to the compiler or the runtime. By default it measures its own app, 14 pages that each stress one kind of work, and it can measure any other Hologram app given by path.

## Running it

In this folder:

```
mix deps.get
mix run --no-start bench.exs <ref_a> <ref_b> [options]
```

`--no-start` keeps the app from booting in the driver, which only builds, serves and drives the copies.

A ref is anything Git takes for a commit, like a branch, a tag or a sha. `WORKTREE` stands for the working tree as it is, uncommitted changes included. Side a is the baseline and side b is compared against it.

Options:

1. `--app PATH` measures the Hologram app at the path instead of this folder's app.
2. `--scenario NAME` takes `scenarios/NAME.exs` as the app's scenario. By default it's the one named like the app's folder, and `pages` for this folder's app.
3. `--runs N` sets the counted loads per side in each of the two passes, 30 by default.
4. `--warmup N` sets the warm-up loads per side, 5 by default.
5. `--dry-run` builds and serves both sides, prints their URLs and stops them, to check the setup.

It needs:

1. Postgres on localhost with the `postgres`/`postgres` user, for this folder's app. Each side's server gets a database of its own, `hologram_pages_benchmark_a` and `hologram_pages_benchmark_b`, which a run drops at its start and the server creates and seeds when it boots.
2. Network access, since every build is from scratch and downloads its deps and tools.
3. Ports 4100 and 4101 free, for side a's and side b's servers.
4. Google Chrome, at `/Applications/Google Chrome.app` or the path in `CHROME_PATH`.

## How it runs

1. Each ref's Hologram is exported into `tmp/bench/a-hologram` and `tmp/bench/b-hologram` with `git archive`, so the run never checks anything out or changes the repo. `WORKTREE` copies the working tree without `_build`, `deps`, `node_modules` and `tmp` folders.
2. The app is copied per side into `tmp/bench/a-app` and `tmp/bench/b-app`, without `_build`, `deps`, `.git`, `node_modules`, `tmp`, `results` and `*.env` files. Its Hologram dep is pointed at that side's export, and `deps/hologram` links to it too. The scenario's `prepare` then adjusts the copy for a local prod run.
3. Each copy fetches its deps and runs the scenario's build steps in prod. The copy keeps the app's own `.tool-versions`, so it builds with the Elixir and OTP the app pins, which the run prints. `mix deps.get` may move other deps to newer patch versions than the app's lock has.
4. Both sides start in prod at once, side a on port 4100 and side b on 4101, each as an OS process of its own with a throwaway secret. Each server is up once its home page answers, and both are stopped with everything they started when the run ends, fails or is interrupted.

5. Headless Chrome measures both sides' pages, driven by `benchmarks/javascript/pages/browser.mjs` over the DevTools protocol, and the run writes its report to `results/<date>-<sha_a>-<sha_b>.md`.

Logs land in `tmp/bench`: `a-build.log` and `b-build.log` for the builds, `a-server.log` and `b-server.log` for the servers, `browser.log` for the browser part.

## What it measures

Each page of the scenario loads once per side, each load in a browser context of its own, so the sides share no cookies or storage. Pages reach only their own server: other origins and `/assets/analytics.js` are blocked, so third-party scripts neither count nor run. A load that throws, logs a console error or answers with an error status fails the run, since a broken bundle would make every number meaningless.

Sizes count the Hologram bundles a page loads, the files under `/hologram/`: the runtime, the page bundle and any chunk bundles. Other scripts and styles don't count.

## Reading the report

The setup table names each side's ref, commit, Elixir and OTP, and how long its build took. Under it are the machine, its load average before measuring, and the Chrome and Node versions.

The sizes table gives per page the sum of the Brotli sizes (quality 11) of its bundles on each side, in bytes, and side b's sum over side a's. A ratio above 1 means side b ships more. The line under it names the page with the largest ratio. The files list after it gives each bundle a page loads per side, as served, gzipped (level 9) and Brotli compressed. File names carry a digest of their content, so they differ between the sides when the content does.

## Scenarios

A scenario file says how to build and measure one app: its pages and the steps to take on each, its build steps, its `prepare` and its database. `bench/hologram_pages_benchmark/scenario.ex` lists the keys and `scenarios/pages.exs` the steps. This folder's app and the Hologram website ship theirs, `pages.exs` and `hologram_website.exs`. To measure another app, write a scenario for it.
