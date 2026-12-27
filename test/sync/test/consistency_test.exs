defmodule HologramSyncTests.ConsistencyTest do
  # async: false - a run truncates the shared tables and serves every client from this node.
  use HologramSyncTests.TestCase, async: false

  alias Hologram.DB.QueryCache
  alias HologramSyncTests.Consistency.Plan
  alias HologramSyncTests.Consistency.Report
  alias HologramSyncTests.Consistency.Run
  alias HologramSyncTests.Entities.Card
  alias HologramSyncTests.QueryCacheWithoutChecks

  @trace_dir Path.expand("../tmp/sync_consistency", __DIR__)

  # Clients take random writes, access changes, cuts and reconnects, and once the writes stop each
  # holds exactly what its user may read (check 1), having received no row its user couldn't read
  # when it was sent, nor a set or pair naming one (check 2), nor missed a row below a limit it was
  # told is final (check 3). A frame naming a client's batch as applied never leaves it holding a
  # value from before the batch (check 4), and every batch a client sent was applied exactly once
  # or refused, as its answer and the server's record say (check 5). The plan comes from the seed:
  # SYNC_SEED, ExUnit's by default.
  #
  # The rows carry the permission verdicts, and the role grants are synced, only in a build that
  # checks permissions in the browser, so the same plan runs against each kind of build.
  @tag :randomized
  @tag timeout: :infinity
  test "clients converge on what they may read and never receive what they may not" do
    assert QueryCache.permission_checking?()

    run_plan("with_permission_checks")
  end

  @tag :randomized
  @tag timeout: :infinity
  test "clients of a build without permission checks converge and receive only what they may read" do
    QueryCacheWithoutChecks.install()
    refute QueryCache.permission_checking?()

    run_plan("without_permission_checks")
  end

  test "a run that raises names the seed, the replay and the error" do
    message =
      :error
      |> Exception.format(%RuntimeError{message: "the seed rolled back"}, [])
      |> Report.crash_message(%{runs: 2, seed: 7, steps: 3}, 1)

    assert message =~ "seed 7 (run 1 of 2)"

    assert message =~
             "SYNC_SEED=7 SYNC_STEPS=3 mix test --include randomized test/consistency_test.exs"

    assert message =~ "the seed rolled back"
  end

  test "a failed run's message names the seed, the replay and the commits behind the row" do
    plan = Plan.generate(7, 3)

    record = %{
      applied?: true,
      carried: %{"title" => "stale"},
      cursor_seq: 1_234,
      id: "card-1",
      named: [],
      opened_at: 0,
      received_at: 10,
      type: Card
    }

    client = %{
      batches: %{batches: [], replica_id: nil},
      below_final: [],
      differences: [],
      events: [
        %{at: 0, cursor: nil, kind: :connect, request_id: make_ref()},
        %{at: 5, cause: :cut, kind: :closed}
      ],
      leaks: [],
      name: "tab of u",
      records: [record],
      schedule: [],
      user_id: "u"
    }

    state = %{rows: %{Card => %{"card-1" => %{"board_id" => "board-1", "title" => "fresh"}}}}

    outcome = %{
      batches: [],
      below_final: [
        %{
          at: 12,
          client: "tab of u",
          final_seq: 1_233,
          floor: 0,
          id: "card-1",
          problem: :missing,
          type: Card,
          wanted: {1_232, 1_233}
        }
      ],
      clients: [client],
      differences: [
        %{client: "tab of u", difference: {:missing, Card, "card-1", %{"title" => "fresh"}}}
      ],
      failures: [],
      history: %{
        aborted: [
          %{ops: ["tag_card card-1 tag-1"], reason: "no entity with id", writer: "writer 1"},
          %{ops: ["rename x"], reason: "closed", stage: :commit, writer: "writer 2"}
        ],
        entries: [
          %{
            after_lock_at: 1,
            committed_at: 2,
            ops: ["retitle_card card-1 fresh"],
            max_seq: 1_233,
            min_seq: 1_232,
            state: state,
            writer: "writer 1"
          },
          %{
            after_lock_at: 3,
            committed_at: 4,
            ops: ["archive_board board-1 true"],
            max_seq: 1_235,
            min_seq: 1_235,
            state: state,
            writer: "writer 2"
          }
        ]
      },
      landings: [],
      leaks: [%{candidates: [0], client: "tab of u", record: record, user_id: "u"}],
      missed_resyncs: []
    }

    message =
      Report.message(outcome, %{runs: 1, seed: 7, steps: 3}, 1, "tmp/sync_consistency/7-1.log")

    assert message =~ "seed 7"

    assert message =~
             "SYNC_SEED=7 SYNC_STEPS=3 mix test --include randomized test/consistency_test.exs"

    assert message =~ "may not come from the change under test"
    assert message =~ "tmp/sync_consistency/7-1.log"
    assert message =~ "misses HologramSyncTests.Entities.Card card-1"

    assert message =~
             "commit 0 (writer 1, seqs 1232..1233, lock 1, committed 2): retitle_card card-1 fresh"

    assert message =~
             "commit 1 (writer 2, seqs 1235..1235, lock 3, committed 4): archive_board board-1 true"

    assert message =~ "5 closed: :cut"
    assert message =~ "at 10, on a connection opened at 0, bounded by seq 1234"

    assert message =~
             "was told at 12 the numbers of HologramSyncTests.Entities.Card are final up to 1233, " <>
               "and misses it: card-1 is numbered {1232, 1233}"

    dir =
      Path.join(System.tmp_dir!(), "sync_consistency_test_#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm_rf!(dir) end)

    trace =
      outcome
      |> Report.write(plan, 1, dir)
      |> File.read!()

    assert trace =~ "COMMITS IN LOCK ORDER"

    # The card the client received sits among its events by time, right after the cut at 5.
    lines = String.split(trace, "\n")
    received = Enum.find_index(lines, &(&1 =~ "kind: :received"))

    assert received

    assert Enum.at(lines, received - 1) =~ "kind: :closed"
    assert Enum.at(lines, received) =~ ~s(carried: %{"title" => "stale"})
    assert Enum.at(lines, received) =~ "cursor_seq: 1234"

    assert trace =~ "writer 1 (ops): tag_card card-1 tag-1 - no entity with id"
    assert trace =~ "writer 2 (commit): rename x - closed"
  end

  test "a failed run's message names a commit that ended after the limit covering it went out" do
    client = %{events: [], name: "tab of u", user_id: "u"}

    outcome = %{
      batches: [],
      below_final: [
        %{
          at: 12,
          client: "tab of u",
          commit: 1,
          final_seq: 9,
          min_seq: 9,
          problem: :ended_after,
          type: Card
        }
      ],
      clients: [client],
      differences: [],
      failures: [],
      history: %{aborted: [], entries: []},
      landings: [],
      leaks: [],
      missed_resyncs: []
    }

    message =
      Report.message(outcome, %{runs: 1, seed: 7, steps: 3}, 1, "tmp/sync_consistency/7-1.log")

    assert message =~
             "was told at 12 the numbers of HologramSyncTests.Entities.Card are final up to 9, " <>
               "while commit 1, holding serial 9, got the commit lock after that"
  end

  test "a failed run's message and trace name the batches a check found and each client's batches" do
    plan = Plan.generate(7, 3)

    batch = %{
      answer: %{
        answered_at: 30,
        attempts: 2,
        body: %{"status" => "confirmed"},
        status: :confirmed
      },
      batch_id: "batch-1",
      instance_id: "instance-1",
      sent_at: [10, 20],
      seq: 1,
      writes: [
        %{
          "entity_id" => "card-1",
          "entity_type" => "Card",
          "new_data" => %{"title" => "mine"},
          "op" => "update"
        }
      ]
    }

    client = %{
      batches: %{batches: [batch], replica_id: "r-1"},
      events: [],
      name: "tab of u",
      records: [],
      schedule: [],
      user_id: "u"
    }

    outcome = %{
      batches: [
        %{batch: {"r-1", 1}, batch_id: "batch-1", client: "tab of u", problem: :unanswered},
        %{
          batch: {"r-1", 1},
          batch_id: "batch-1",
          client: "tab of u",
          entries: 2,
          problem: :entries,
          status: :confirmed
        },
        %{
          batch: {"r-1", 1},
          batch_id: "batch-1",
          client: "tab of u",
          problem: :record,
          record: %{batch_id: "batch-2", replica_id: "r-1", seq: 1, status: :rejected},
          status: :confirmed
        },
        %{batch: {"r-2", 4}, client: "the run", problem: :unsealed}
      ],
      below_final: [],
      clients: [client],
      differences: [],
      failures: [],
      history: %{aborted: [], entries: []},
      landings: [
        %{
          batch: {"r-1", 1},
          batches: [{"r-1", 1}],
          client: "tab of u",
          commit: 3,
          field: "title",
          held: "before",
          id: "card-1",
          problem: :stale_landing,
          received_at: 40,
          type: Card
        }
      ],
      leaks: [],
      missed_resyncs: []
    }

    message =
      Report.message(outcome, %{runs: 1, seed: 7, steps: 3}, 1, "tmp/sync_consistency/7-1.log")

    assert message =~
             "Check 4, batches a frame named as applied while the client held a value " <>
               "from before them: 1."

    assert message =~
             "Check 5, batches not applied exactly once or refused, as their answer and " <>
               "record say: 4."

    assert message =~
             "was told at 40 its batch 1 (replica r-1, commit 3) is applied, and holds " <>
               ~s(HologramSyncTests.Entities.Card card-1's title as "before")

    assert message =~ "sent batch 1 (replica r-1), which never got an answer"

    assert message =~
             "sent batch 1 (replica r-1), which was answered confirmed, and committed 2 times"

    assert message =~
             "was answered confirmed under batch id batch-1, and the server's record says " <>
               ":rejected under batch id batch-2"

    assert message =~
             "the run (user nil): committed batch 4 (replica r-2), which no client sealed"

    dir =
      Path.join(System.tmp_dir!(), "sync_consistency_test_#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm_rf!(dir) end)

    trace =
      outcome
      |> Report.write(plan, 1, dir)
      |> File.read!()

    assert trace =~ "batches of replica r-1:"

    assert trace =~
             ~s(1 batch-1 sent at [10, 20]: update Card card-1 %{"title" => "mine"} - confirmed ) <>
               ~s(after 2 sends at 30: %{"status" => "confirmed"})
  end

  # The traces go to a folder of the given mode, since each mode runs the same seed.
  defp run_plan(mode) do
    options = Plan.options()
    plan = Plan.generate(options.seed, options.steps)

    for run <- 1..options.runs do
      outcome =
        try do
          Run.run(plan, base_url())
        catch
          kind, reason ->
            kind
            |> Exception.format(reason, __STACKTRACE__)
            |> Report.crash_message(options, run)
            |> flunk()
        end

      if Report.failed?(outcome) do
        path = Report.write(outcome, plan, run, Path.join(@trace_dir, mode))

        flunk(Report.message(outcome, options, run, path))
      end
    end
  end
end
