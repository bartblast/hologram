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

# Stops the test processes and all they started, when the script is stopped before they end. They
# would otherwise go on without their build dir, and share their test dirs with the next run.
#
# It walks the process tree, since the BEAM starts each OS process in a session of its own, which
# a kill of the process group misses. The ps of Git Bash knows -ef, but not -o.
stop_processes() {
  local pids
  pids="$(
    ps -ef | awk -v root="$$" '
      { parents[$2] = $3 }
      END {
        for (pid in parents) {
          ancestor = pid
          for (depth = 0; depth < 100 && ancestor in parents && ancestor != root; depth++)
            ancestor = parents[ancestor]
          if (ancestor == root && pid != root) printf "%s ", pid
        }
      }'
  )" || true

  # The list also has the ps and the awk above, which are gone by now. The pids are split on purpose.
  # The redirect drops most of bash's reports of killed processes.
  # The jobs are in it already, unless ps failed, and the wait would then last until the tests end.
  # shellcheck disable=SC2046,SC2086
  { kill -KILL $pids $(jobs -p) || true; wait || true; } 2> /dev/null
}

# Runs on every exit. The copy would otherwise end up in the job's build cache.
clean_up() {
  local status=$?
  trap '' HUP INT TERM
  stop_processes
  rm -rf "$second_build_dir" "$logs_dir" || true
  exit "$status"
}

trap clean_up EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# The share of the given process, 1 or 2, counted from 0.
process_share() {
  echo "$((2 * (part - 1) + $1 - 1))"
}

# The lines of the tests that aren't in the given share, counted from 0, each with a colon before it.
#
# A process excludes the other shares rather than including its own, so a test the pattern misses
# runs in every process instead of in none.
list_other_lines() {
  grep -n "$test_pattern" "$test_file" |
    cut -d: -f1 |
    awk -v share="$1" -v shares="$((2 * parts))" '(NR - 1) % shares != share { printf ":%s", $0 }'
}

# The number of tests in the given share, without the ones a :skip_on_unix or :skip_on_windows tag
# may exclude. A line that defines several tests in a loop counts once.
count_required_tests() {
  awk -v pattern="$test_pattern" -v share="$1" -v shares="$((2 * parts))" '
    /^ *@tag :skip_on_/ { may_skip = 1 }
    $0 ~ pattern {
      if (tests++ % shares == share && !may_skip) required++
      may_skip = 0
    }
    END { print required + 0 }' "$test_file"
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
  other_lines="$(list_other_lines "$(process_share "$process")")"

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

# Fails unless the summary of the given process, which has passed, shows that the filter by line
# worked: the tests of its share ran, and others were excluded.
#
# Elixir 1.19 prints "3 tests, 0 failures, 1 skipped (533 excluded)", where the 3 include the skipped
# test. Elixir 1.20 prints "Result: 2 passed, 1 skipped, 533 excluded", or "Result: 0 tests, ...".
check_summary() {
  local process="$1"
  local summary ran required

  # Without the color codes, and without the carriage returns of Windows. The locale and -a are for
  # bytes that aren't valid text, which a test may print.
  summary="$(
    export LC_ALL=C
    sed -e $'s/\033\\[[0-9;]*m//g' -e $'s/\r$//' "$logs_dir/$process" |
      grep -aE '^(Result: [0-9]+ (passed|tests)|[0-9]+ tests?, [0-9]+ failures?)' |
      tail -n 1
  )" || true

  if [[ ! "$summary" =~ ^(Result:\ )?([0-9]+)\  ]]; then
    fail "process $process printed no summary that the script can read"
    return
  fi

  ran="${BASH_REMATCH[2]}"

  if [[ "$summary" =~ ^Result:.*\ ([0-9]+)\ skipped ]]; then
    ran="$((ran + BASH_REMATCH[1]))"
  fi

  required="$(count_required_tests "$(process_share "$process")")"

  if [[ "$ran" -lt "$required" ]]; then
    fail "process $process ran $ran tests, but its share has $required, so the filter by line excludes too much"
  fi

  if [[ ! "$summary" =~ [1-9][0-9]*\ excluded ]]; then
    fail "process $process excluded no tests, so the filter by line doesn't work"
  fi
}

# Waits for the process with the given number and pid.
finish_process() {
  if wait "$2"; then
    check_summary "$1"
  else
    fail "process $1 failed"
  fi
}

git_status="$(git status --porcelain)"

# Both processes start from a finished build, so neither compiles anything.
#
# It runs in the background, since bash handles a signal only once a foreground command ends.
mix compile --warnings-as-errors &
wait "$!"

# A killed run leaves its copy behind, and cp would copy into it.
rm -rf "$second_build_dir"
cp -a _build/test "$second_build_dir"

run_process 1 &
first_pid=$!

MIX_BUILD_PATH="$second_build_dir" run_process 2 &
second_pid=$!

finish_process 1 "$first_pid"
finish_process 2 "$second_pid"

# The processes share the checkout, so a test that edits a tracked file can break the other process.
# This only catches an edit that the test leaves behind.
if [[ "$(git status --porcelain)" != "$git_status" ]]; then
  fail "the tests changed files in the checkout"
  git status --short >&2
fi

exit "$status"
