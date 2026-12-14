#!/usr/bin/env bash
# Records what the runner's Postgres server was doing in a test app job, so a query that got
# no answer can be traced to what held it up: a lock, a checkpoint or a stalled machine.
#
#   postgres_diagnostics.sh prepare
#     Run before the server is started. Marks the job as one whose server can be diagnosed, so
#     collect copies its log even when it never came up.
#
#   postgres_diagnostics.sh start
#     Run once the server is up. Turns on the server's own stall logging and starts sampling
#     the machine and the server's sessions into $RUNNER_TEMP/diagnostics.
#
#   postgres_diagnostics.sh collect <job status>
#     Run at the end of the job. Copies the server's log next to the samples, prints a summary
#     and writes upload=true to $GITHUB_OUTPUT when the job failed or the log shows a stall.
#     Writes upload=false when prepare never ran, since then there is nothing to upload.
#
# POSTGRES_LOG_GLOB overrides where the server's log is read from, for testing the script.

set -euo pipefail

# Byte-wise matching, so grep never takes the log for a binary file and hides its lines.
export LC_ALL=C

diagnostics="$RUNNER_TEMP/diagnostics"

# Written by prepare, outside the diagnostics folder so it isn't uploaded.
prepared_marker="$RUNNER_TEMP/postgres_diagnostics.prepared"

# A lock wait that ended with the lock acquired, or a statement, that took at least this long
# uploads a passing job's diagnostics. So does a lock wait the client cancelled, which logs no
# length. A request whose query got no answer was seen to have it cancelled after 15 s and
# tried on another connection, up to four times, so a stall fails nothing unless it outlasts
# all the tries, and shows up only in the server's log. A statement cancelled that way while
# not waiting on a lock, slowed by I/O or a starved machine, logs nothing these rules read.
stall_threshold_ms=5000

# What the session sampler asks the server: the lib database job's query plus when each
# transaction started and which sessions block it. The whitespace of a query is collapsed to
# keep its row on one line.
activity_query="SELECT clock_timestamp(), pid, backend_type, datname, usename, application_name, state, \
wait_event_type, wait_event, backend_start, xact_start, query_start, pg_blocking_pids(pid) AS blocked_by, \
regexp_replace(left(query, 200), '\\s+', ' ', 'g') AS query \
FROM pg_stat_activity ORDER BY pid"

prepare() {
  mkdir -p "$diagnostics"
  touch "$prepared_marker"
}

start() {
  mkdir -p "$diagnostics"

  # Make the server self-report what a stalled query was waiting on: lock waits name the
  # blocking session, checkpoints show an I/O storm, and any statement over two seconds logs
  # its true duration - the backend finishes and logs even when the client has given up on it.
  # The connection lines tie a PID to a user, a database and how far its login got.
  local setting
  for setting in "log_lock_waits = on" "log_min_duration_statement = 2000" "log_checkpoints = on" \
    "log_connections = on" "log_disconnections = on"; do
    sudo -u postgres psql -c "ALTER SYSTEM SET $setting;"
  done
  sudo -u postgres psql -c "SELECT pg_reload_conf();"

  # The st column is CPU stolen by the hypervisor, r is the run queue, so a stalled query can
  # be told apart from a stalled machine.
  nohup vmstat -t 5 > "$diagnostics/vmstat.log" 2>&1 &

  export PGCLIENTENCODING=UTF8
  export PGPASSWORD=postgres

  local query_file="$RUNNER_TEMP/activity.sql"
  printf '%s \\watch 5\n' "$activity_query" > "$query_file"

  # \watch stops for good on an error or a lost connection, so psql is started again.
  # shellcheck disable=SC2016
  nohup bash -c '
    while true; do
      psql -h localhost -U postgres -d postgres -X --csv -f "$1"
      sleep 5
    done
  ' activity "$query_file" > "$diagnostics/activity.csv" 2> "$diagnostics/activity.err" &
}

# Prints the size of the file given, or "missing".
file_size() {
  if [ -f "$1" ]; then
    echo "$(wc -c < "$1" | tr -d ' ') bytes"
  else
    echo missing
  fi
}

# Reads the server's log on stdin and prints each of its entries on one line: a statement's text
# is logged as is, so a multi-line statement goes on in lines without the timestamp prefix.
join_entries() {
  awk '
    /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] / {
      if (entry != "") print entry
      entry = $0
      next
    }
    { entry = entry " " $0 }
    END { if (entry != "") print entry }
  '
}

# Reads the server's log entries on stdin and prints each lock wait, other than on an advisory
# lock, that never ended with the lock acquired: one the client cancelled, or one still going on.
# A pool connection is disconnected when its query gets no answer in time or its caller exits,
# and Postgrex first cancels the query, so a wait cut off that way logs only "still waiting" and
# then "canceling statement due to user request" from the same backend. A test that kills a
# process while it waits on a lock for over a second counts too. Any other end - lock_timeout, a
# deadlock, a terminated backend - is left out: tests time out on locks on purpose. A cancel
# without a wait before it is left out as well. The backend is told by the PID in the line
# prefix.
unended_waits() {
  awk '
    match($0, /\[[0-9]+/) {
      pid = substr($0, RSTART + 1, RLENGTH - 1)

      if ($0 ~ /LOG:  process [0-9]+ still waiting for /) {
        if ($0 !~ / on advisory lock /) waiting[pid] = $0
      } else if (pid in waiting) {
        if ($0 ~ /ERROR:  canceling statement due to user request/) {
          print waiting[pid]
          delete waiting[pid]
        } else if ($0 ~ /LOG:  process [0-9]+ acquired / || $0 ~ /(ERROR|FATAL|PANIC):  / ||
                   $0 ~ /LOG:  disconnection: /) {
          delete waiting[pid]
        }
      }
    }
    END { for (pid in waiting) print waiting[pid] }
  '
}

# Reads log lines on stdin, each prefixed with a number of milliseconds and a space, and prints
# the lines whose number reaches the stall threshold, without the prefix.
over_threshold() {
  awk -v threshold="$stall_threshold_ms" '$1 + 0 >= threshold + 0' | cut -d ' ' -f 2-
}

collect() {
  local status="${1:?usage: postgres_diagnostics.sh collect <job status>}"

  # A job can fail before the server was started, in compile or Credo, and then there is
  # nothing to upload: an empty upload would only add a warning.
  if [ ! -e "$prepared_marker" ]; then
    echo "Postgres diagnostics weren't prepared, nothing to collect."
    echo "upload=false" >> "$GITHUB_OUTPUT"
    return
  fi

  mkdir -p "$diagnostics"

  local log logs=()
  local pattern="${POSTGRES_LOG_GLOB:-/var/log/postgresql/postgresql-*-main.log}"

  shopt -s nullglob
  # The pattern is expanded on purpose.
  # shellcheck disable=SC2206
  local matches=($pattern)
  shopt -u nullglob

  for log in ${matches[@]+"${matches[@]}"}; do
    # A pattern without a wildcard is kept even when no file has its name.
    [ -e "$log" ] || continue

    local copy
    copy="$diagnostics/$(basename "$log")"

    if [ -r "$log" ]; then
      cp "$log" "$copy" || continue
    else
      sudo install -o "$(id -u)" -m 644 "$log" "$diagnostics" || continue
    fi

    logs+=("$copy")
  done

  local log_text="" entries=""
  if [ "${#logs[@]}" -gt 0 ]; then
    log_text="$(cat "${logs[@]}")"
    entries="$(printf '%s\n' "$log_text" | join_entries)"
  fi

  # log_lock_waits writes "still waiting" after deadlock_timeout (1 s) and "acquired ... after N
  # ms" once the wait ends, so the acquired lines carry the wait's length. Advisory locks are
  # waited on deliberately, by the cluster nodes' schema reconciler and the sync consistency
  # writer.
  local waiting acquired unended durations
  waiting="$(printf '%s\n' "$log_text" | grep -c 'still waiting for' || true)"

  acquired="$(
    printf '%s\n' "$entries" |
      { grep -E 'LOG:  process [0-9]+ acquired .* after [0-9.]+ ms' || true; } |
      { grep -v ' on advisory lock ' || true; } |
      sed -E 's/^(.* after ([0-9.]+) ms.*)$/\2 \1/' |
      over_threshold
  )"

  unended="$(printf '%s\n' "$entries" | unended_waits)"

  # Anchored on "LOG:  duration:", so the STATEMENT and DETAIL lines that follow don't match. Read
  # from whole entries, since a DO block's advisory lock call comes after its first line. A
  # function definition only names the lock in its body, so a slow one still counts.
  durations="$(
    printf '%s\n' "$entries" |
      { grep -E 'LOG:  duration: [0-9.]+ ms' || true; } |
      awk '!/pg_advisory/ || /CREATE (OR REPLACE )?FUNCTION/' |
      sed -E 's/^(.*LOG:  duration: ([0-9.]+) ms.*)$/\2 \1/' |
      over_threshold
  )"

  local stall
  stall="$(printf '%s\n%s\n%s\n' "$acquired" "$unended" "$durations" | { grep -v '^$' || true; } | sed -n 1p)"

  # Printed whether or not anything is uploaded: a passing run uploads nothing, so this is
  # how a broken sampler gets noticed.
  local log_size="missing"
  if [ "${#logs[@]}" -gt 0 ]; then
    log_size="$(printf '%s' "$log_text" | wc -c | tr -d ' ') bytes"
  fi

  local activity_lines=0
  if [ -f "$diagnostics/activity.csv" ]; then
    activity_lines="$(wc -l < "$diagnostics/activity.csv" | tr -d ' ')"
  fi

  echo "Postgres log: $log_size"
  echo "Lock waits over 1 s (still waiting): $waiting"
  echo "Lock waits of ${stall_threshold_ms} ms or more (acquired, not advisory): $(count_lines "$acquired")"
  echo "Lock waits cancelled by the client or still going on (not advisory): $(count_lines "$unended")"
  echo "Statements of ${stall_threshold_ms} ms or more (not advisory): $(count_lines "$durations")"
  echo "activity.csv lines, a header for each sample included: $activity_lines"
  echo "activity.err: $(file_size "$diagnostics/activity.err")"
  echo "vmstat.log: $(file_size "$diagnostics/vmstat.log")"

  local upload=false
  if [ "$status" != "success" ]; then
    upload=true
  elif [ -n "$stall" ]; then
    upload=true

    local message="${stall:0:300}"
    message="${message//\%/%25}"
    message="${message//$'\r'/%0D}"
    message="${message//$'\n'/%0A}"
    echo "::warning::Postgres logged a stall in a passing job: $message"
  fi

  echo "upload=$upload" >> "$GITHUB_OUTPUT"
}

# Prints how many non-empty lines the text given has.
count_lines() {
  if [ -z "$1" ]; then
    echo 0
  else
    printf '%s\n' "$1" | wc -l | tr -d ' '
  fi
}

case "${1:-}" in
  prepare) prepare ;;
  start) start ;;
  collect) shift; collect "$@" ;;
  *)
    echo "usage: postgres_diagnostics.sh prepare | start | collect <job status>" >&2
    exit 1
    ;;
esac
