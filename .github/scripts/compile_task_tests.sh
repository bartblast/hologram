#!/usr/bin/env bash
# Runs one part of the compile task tests (Mix.Tasks.Compile.HologramTest) in two processes side by
# side. The tests are serial, and one process leaves most of a runner's 4 cores idle.
#
#   compile_task_tests.sh <part> <parts>
#     Deals the module's tests out in turn, by their order in the file, into two shares per part,
#     and runs the two shares of the given part, counted from 1. Each output line starts with the
#     number of the process that wrote it.
#
# Each process has a build dir and a test dir of its own, since the tests write to both.
#
# It has to work in the bash 3.2 of macOS and in Git Bash on Windows too.

set -euo pipefail

if [[ $# -ne 2 || ! "$1" =~ ^[1-9][0-9]*$ || ! "$2" =~ ^[1-9][0-9]*$ || "$1" -gt "$2" ]]; then
  echo "usage: compile_task_tests.sh <part> <parts>" >&2
  exit 2
fi

part="$1"
parts="$2"

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

export MIX_ENV=test

# Relative, so Git Bash has no path to rewrite in the filter below.
test_file="test/elixir/mix/tasks/compile/hologram_test.exs"

# The module has a test that this pattern finds the lines of all its tests and no others.
test_pattern='^ *test "'

# Next to the first build dir, so the relative links from it to the deps folder stay valid.
second_build_dir="$PWD/_build/test_2"

# Mix on Windows doesn't know the /c/... paths of Git Bash.
if command -v cygpath > /dev/null; then
  second_build_dir="$(cygpath -m "$second_build_dir")"
fi

logs_dir="$(mktemp -d)"

# Runs on every exit. The copy would otherwise end up in the job's build cache.
clean_up() {
  local status=$?
  rm -rf "$second_build_dir" "$logs_dir" || true
  exit "$status"
}

trap clean_up EXIT

# The lines of the tests that aren't in the given share, counted from 0, each with a colon before it.
#
# A process excludes the other shares rather than including its own, so a test the pattern misses
# runs in every process instead of in none.
list_other_lines() {
  grep -n "$test_pattern" "$test_file" |
    cut -d: -f1 |
    awk -v share="$1" -v shares="$((2 * parts))" '(NR - 1) % shares != share { printf ":%s", $0 }'
}

prefix_lines() {
  local line

  while IFS= read -r line || [[ -n "$line" ]]; do
    printf '[%s] %s\n' "$1" "$line"
  done
}

# Runs the share of the given process, 1 or 2, and keeps its output for the check of the summary.
run_process() {
  local process="$1"
  local other_lines
  other_lines="$(list_other_lines "$((2 * (part - 1) + process - 1))")"

  # The variable keeps Git Bash from taking the filter for a list of paths.
  COMPILE_TASK_TEST_RUN="$process" MSYS2_ARG_CONV_EXCL="location:" \
    mix test --warnings-as-errors --exclude database \
    --exclude "location:$test_file$other_lines" "$test_file" 2>&1 |
    tee "$logs_dir/$process" |
    prefix_lines "$process"
}

status=0

fail() {
  echo "compile_task_tests.sh: $1" >&2
  status=1
}

git_status="$(git status --porcelain)"

# Both processes start from a finished build, so neither compiles anything.
mix compile --warnings-as-errors

# A killed run leaves its copy behind, and cp would copy into it.
rm -rf "$second_build_dir"
cp -a _build/test "$second_build_dir"

run_process 1 &
first_pid=$!

MIX_BUILD_PATH="$second_build_dir" run_process 2 &
second_pid=$!

wait "$first_pid" || fail "process 1 failed"
wait "$second_pid" || fail "process 2 failed"

for process in 1 2; do
  if ! grep -Eq '[1-9][0-9]* excluded' "$logs_dir/$process"; then
    fail "process $process excluded no tests, so the filter by line doesn't work"
  fi
done

# The processes share the checkout, so a test that edits a tracked file can break the other process.
# This only catches an edit that the test leaves behind.
if [[ "$(git status --porcelain)" != "$git_status" ]]; then
  fail "the tests changed files in the checkout"
  git status --short >&2
fi

exit "$status"
