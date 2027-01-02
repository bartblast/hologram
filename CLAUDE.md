# Hologram

## Test apps and the Hologram dep

The test apps under `test/` that depend on Hologram take it as a path dep, so they build from this checkout, uncommitted changes included. A library change needs no change in their `mix.exs` or `mix.lock`.

- Before running a test app after a change to what the compiler keeps between builds, like the call graph or the module infos, delete `_build/<env>/lib/hologram` in the test app's folder (`test/umbrella` for the umbrella apps). Otherwise the app can read the old data back without an error.
- When the library's `.formatter.exs` changed, delete the formatter caches before checking a test app's format, by running `find test/*/_build -name cached_dot_formatter -delete` from the repo root. If a format check asks for parentheses on `attribute`, `allow`, `relationship`, `role` or `policy`, the cache is stale. Never fix it by formatting the files.
- CI builds the test apps from the unpacked Hex package instead. `.github/scripts/hologram_package.sh` commits the package to a git repo of its own, and the apps take it as a git dep from the URL in the `HOLOGRAM_GIT` env variable. A file the library needs but `package/0` in `mix.exs` doesn't list fails there, not locally.
- To run a test app against the package locally, run `RUNNER_TEMP=<absolute dir> GITHUB_ENV=<absolute dir>/env bash .github/scripts/hologram_package.sh` from the repo root, with a new folder outside the repo as `<dir>`. Then set `HOLOGRAM_GIT=file://<absolute dir>/hologram` on each of the app's commands, `mix deps.get` first. It writes a `hologram` line to the app's `mix.lock`: remove that line by hand afterwards and never commit it.

## Running tests

Run only the tests that cover what changed, never a whole suite. CI runs the rest.

- Elixir unit tests: pass the test files, or `file:line` for single tests, to `mix test`.
- JavaScript unit tests: pass the test file to `mix test.js`, for example `mix test.js test/javascript/client_test.mjs`. It takes one file and ignores the rest, so run it once per file.
- Feature tests: run only the feature tests that cover what changed.
- Don't use `mix t`, it runs the full Elixir and JavaScript suites.

## Checks for changed code

Run these for each project a change touches: the library from the repo root, a test app from its own folder. CI runs the full checks.

- Compile: `mix compile --all-warnings --warnings-as-errors`.
- Elixir format: `mix format <files>`.
- JavaScript format: `mix format.js`, in the library and the features app. It formats the whole tree, which takes a few seconds.
- Elixir lint: `mix credo --strict <files>`.
- JavaScript lint: `mix eslint`, from the repo root. It lints the whole tree, which takes a few seconds.
- Dialyzer: `mix dialyzer`, when the change touches the project's Elixir code. It always checks the whole project. In a test app, run `mix dialyzer --force-check`, since a plain run keeps the old Hologram in its PLT while `mix.lock` is unchanged.
- New Elixir test files: `mix holo.check.test_file_names test/elixir` in the library, or `mix holo.check.test_file_names test/conformance` for the suites of OTP and Elixir, `mix holo.check.test_file_names test` in a test app.
- Consistency tests, in `test/elixir/hologram/ex_js_consistency/` or the `erlang/`, `elixir/` and `ex_js_consistency/` folders of `test/javascript/`: `mix holo.check.consistency_tests <pairs>`, for example `mix holo.check.consistency_tests erlang/zlib`. Each test needs a twin with the same name on the other side. Mark one that can't have a twin with the reason: a `// Client-only: <reason>` comment directly above the JavaScript statement, or `@tag server_only: "<reason>"` in Elixir.

## Bug fixes

New tests for a bug fix must fail without the fix, and fail because of the bug, not a compile error.

- Unit tests: undo the fix by hand, run only the new unit tests, then put the fix back.
- Feature tests: run only the new feature tests, once on the fix and once with the fix undone by hand in the library, then put the fix back. Before each of the two runs, delete `_build/<env>/lib/hologram` in the test app's folder.

## Compiled modules

A change that makes functions of a compiled Erlang or Elixir module work on the client also adds them to the module's differential test, in `differential_test.exs` or the `differential/` folder under `test/elixir/hologram/compiler/bytecode/`. When the module has no test there, add one. Remove functions that now work from its `:skipped` list, and give the test calls that succeed, not only ones that raise.

## Size rules

Write a special case by hand to save bundle size only when it saves at least 1 KB gzipped. When it depends on internal functions of Elixir or Erlang, like most rules in `FixedOptions`, it must save at least 10 KB. This doesn't apply to functions written by hand for speed or because the compiled version can't work.

## Docs

Docs for a change live in two repos:

- Hologram repo: update `llms-full.txt`, `llms.txt` and `usage-rules.md`.
- Hologram website repo: update the related docs pages, and carry the `llms-full.txt` and `llms.txt` changes over to `priv/static/llms-full.txt` and `priv/static/llms.txt` edit for edit, without rewording anything. Don't use `mix sync_llms_txts`, it syncs the whole files, not just your changes.
