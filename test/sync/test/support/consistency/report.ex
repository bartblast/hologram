defmodule HologramSyncTests.Consistency.Report do
  @moduledoc false

  # What a failed randomized run tells: a message short enough for CI's log, naming the seed, how
  # to replay it, the first problems with the commits behind each row and the client's connects,
  # cuts and reloads, and a trace with everything - the plan, every commit in lock order, each
  # client's batches with their answers and its events with the rows and pairs it received, and
  # every problem - written to a file CI keeps.

  alias HologramSyncTests.Consistency.Checks
  alias HologramSyncTests.Consistency.Plan

  @shown 5

  @doc """
  Returns whether the given outcome of a run found anything.
  """
  @spec failed?(map) :: boolean
  def failed?(outcome), do: problems(outcome) != []

  @doc """
  Returns the message of a run of the given seed that raised or exited before it could report, at
  any point of the run, with how to replay it and what went wrong, as `Exception.format/3` spells
  it.
  """
  @spec crash_message(
          String.t(),
          %{runs: pos_integer, seed: integer, steps: pos_integer},
          pos_integer
        ) ::
          String.t()
  def crash_message(error, options, run) do
    """
    The randomized sync run failed for seed #{options.seed} (run #{run} of #{options.runs}) before it could report.

    #{replay(options)}

    #{error}
    """
  end

  @doc """
  Returns the message of a failed run of the given seed, the given run of how many, its trace at
  the given path.
  """
  @spec message(
          map,
          %{runs: pos_integer, seed: integer, steps: pos_integer},
          pos_integer,
          String.t()
        ) :: String.t()
  def message(outcome, options, run, path) do
    problems = problems(outcome)

    """
    The randomized sync run failed for seed #{options.seed} (run #{run} of #{options.runs}).
    The plan is random, so this failure may not come from the change under test.

    #{replay(options)}
    Trace: #{path}

    #{summary(outcome)}

    #{explain_first(problems, outcome)}
    """
  end

  @doc """
  Writes the trace of the given run of the given plan into the given directory, named after the
  seed and the run, and returns its path.
  """
  @spec write(map, Plan.t(), pos_integer, String.t()) :: String.t()
  def write(outcome, plan, run, dir) do
    File.mkdir_p!(dir)
    path = Path.join(dir, "#{plan.seed}-#{run}.log")

    File.write!(path, trace(outcome, plan))

    path
  end

  defp replay(options) do
    "Replay: SYNC_SEED=#{options.seed} SYNC_STEPS=#{options.steps} mix test --include randomized " <>
      "test/consistency_test.exs\nA replay gives the same plan, not the same interleaving: " <>
      "SYNC_RUNS=<n> runs it n times."
  end

  defp summary(outcome) do
    "Check 1, stores that differ once the writes stopped: #{length(outcome.differences)}. " <>
      "Check 2, rows received that their user couldn't read then: #{length(outcome.leaks)}. " <>
      "Check 3, rows missing or misnumbered below a final limit, numbered above it, or a limit " <>
      "short at the end: #{length(outcome.below_final)}. " <>
      "Check 4, batches a frame named as applied while the client held a value from before them: " <>
      "#{length(outcome.landings)}. " <>
      "Check 5, batches not applied exactly once or refused, as their answer and record say: " <>
      "#{length(outcome.batches)}. " <>
      "Failures: #{length(outcome.failures)}. " <>
      "Clients away past the gap limit and never told to start over: #{length(outcome.missed_resyncs)}."
  end

  defp problems(outcome) do
    Enum.map(outcome.differences, &{:difference, &1}) ++
      Enum.map(outcome.leaks, &{:leak, &1}) ++
      Enum.map(outcome.below_final, &{:below_final, &1}) ++
      Enum.map(outcome.landings, &{:landing, &1}) ++
      Enum.map(outcome.batches, &{:batch, &1}) ++
      Enum.map(outcome.failures, &{:failure, &1}) ++
      Enum.map(outcome.missed_resyncs, &{:missed_resync, &1})
  end

  defp explain_first(problems, outcome) do
    problems
    |> Enum.take(@shown)
    |> Enum.with_index(1)
    |> Enum.map_join("\n\n", &explain(&1, outcome))
  end

  defp explain({problem, index}, outcome) do
    {client_name, text, row_id} = describe_problem(problem)
    client = Enum.find(outcome.clients, &(&1.name == client_name))

    lines =
      ["#{index}. #{client_name} (user #{inspect(client && client.user_id)}): #{text}"] ++
        commits_touching(row_id, client, outcome) ++ timeline(client)

    Enum.join(lines, "\n")
  end

  defp describe_problem({:difference, %{client: client, difference: difference}}) do
    {text, row_id} = describe_difference(difference)

    {client, text, row_id}
  end

  defp describe_problem({:leak, leak}) do
    record = leak.record

    what =
      if Map.get(record, :pair?, false),
        do: "a pair under #{inspect(record.type)} #{record.id} naming #{inspect(record.named)}",
        else:
          "#{inspect(record.type)} #{record.id} carrying #{inspect(record.carried)}, naming " <>
            inspect(record.named)

    {leak.client,
     "received #{what}, at #{record.received_at}, on a connection opened at " <>
       "#{record.opened_at}, bounded by seq #{inspect(record.cursor_seq)} - in the commits " <>
       "#{inspect(leak.candidates)} the frame could come from, its user could read it with those " <>
       "values in none, or a row it names in none since the connection opened", record.id}
  end

  defp describe_problem({:below_final, %{problem: :not_final} = problem}) do
    {problem.client,
     "held the numbers final only up to #{inspect(problem.final_seq)} once the writes stopped " <>
       "and the server had read every commit, short of the last commit's serial " <>
       "#{problem.last_seq}", nil}
  end

  defp describe_problem({:below_final, %{problem: :ended_after} = problem}) do
    {problem.client,
     "was told at #{problem.at} the numbers of #{inspect(problem.type)} are final up to " <>
       "#{problem.final_seq}, while commit #{problem.commit}, holding serial " <>
       "#{problem.min_seq}, got the commit lock after that", nil}
  end

  defp describe_problem({:below_final, %{problem: :above_final, final_seq: nil} = problem}) do
    {problem.client,
     "was told at #{problem.at} no number of #{inspect(problem.type)} is final yet, and shows " <>
       "#{problem.id} numbered #{inspect(problem.shown)}", problem.id}
  end

  defp describe_problem({:below_final, %{problem: :above_final} = problem}) do
    {problem.client,
     "was told at #{problem.at} the numbers of #{inspect(problem.type)} are final up to " <>
       "#{problem.final_seq}, and shows #{problem.id} numbered #{inspect(problem.shown)}, above it",
     problem.id}
  end

  defp describe_problem({:below_final, problem}) do
    shown =
      if problem.problem == :missing,
        do: "misses it",
        else: "shows its numbers as #{inspect(problem.shown)}"

    {problem.client,
     "was told at #{problem.at} the numbers of #{inspect(problem.type)} are final up to " <>
       "#{problem.final_seq}, and #{shown}: #{problem.id} is numbered #{inspect(problem.wanted)} " <>
       "and its user could read it from commit #{problem.floor}, the last in lock order " <>
       "holding a serial at or below the limit, through every commit locked before the frame " <>
       "arrived, and no commit holding a serial above the limit, locked before the frame " <>
       "arrived, named it or what its access goes through", problem.id}
  end

  defp describe_problem({:landing, landing}) do
    {replica_id, seq} = landing.batch

    {landing.client,
     "was told at #{landing.received_at} its batch #{seq} (replica #{replica_id}, commit " <>
       "#{landing.commit}) is applied, and holds #{inspect(landing.type)} #{landing.id}'s " <>
       "#{landing.field} as #{inspect(landing.held)}, which neither that commit nor any later one " <>
       "locked before then left it", landing.id}
  end

  defp describe_problem({:batch, %{problem: :unsealed, batch: {replica_id, seq}}}) do
    {"the run", "committed batch #{seq} (replica #{replica_id}), which no client sealed", nil}
  end

  defp describe_problem({:batch, %{batch: {replica_id, seq}} = problem}) do
    {problem.client,
     "sent batch #{seq} (replica #{replica_id}), which #{describe_batch_problem(problem)}", nil}
  end

  defp describe_problem({:failure, failure}) do
    {failure.client, "failed: #{inspect(Map.drop(failure, [:at, :client, :kind]))}", nil}
  end

  defp describe_problem({:missed_resync, client}) do
    {client, "came back after the writers were done and was never told to start over", nil}
  end

  defp describe_batch_problem(%{problem: :unanswered}),
    do: "never got an answer once the writes stopped"

  defp describe_batch_problem(%{problem: :entries} = problem),
    do: "was answered #{problem.status}, and committed #{problem.entries} times"

  defp describe_batch_problem(%{problem: :no_record} = problem),
    do: "was answered, and has no record on the server under batch id #{problem.batch_id}"

  defp describe_batch_problem(%{problem: :record} = problem) do
    "was answered #{problem.status} under batch id #{problem.batch_id}, and the server's record " <>
      "says #{inspect(problem.record.status)} under batch id #{problem.record.batch_id}"
  end

  defp describe_difference({:after_quiet, difference}) do
    {text, row_id} = describe_difference(difference)

    {"once the stores had converged and the server had read every commit: " <> text, row_id}
  end

  defp describe_difference(:incomplete), do: {"was never told it holds everything", nil}

  defp describe_difference({:missing, type, id, row}) do
    {"misses #{inspect(type)} #{id}, which should be #{inspect(row)}", id}
  end

  defp describe_difference({:extra, type, id, row}) do
    {"holds #{inspect(type)} #{id} as #{inspect(row)}, which its user may not read", id}
  end

  defp describe_difference({:fields, type, id, expected, held}) do
    {"holds #{inspect(type)} #{id} as #{inspect(held)}, not #{inspect(expected)}", id}
  end

  defp describe_difference({:set, type, id, name, expected, held}) do
    {"holds #{inspect(type)} #{id}'s #{name} as #{inspect(held)}, not #{inspect(expected)}", id}
  end

  defp commits_touching(nil, _client, _outcome), do: []

  # The commits naming the row, the rows its access goes through - what its fields point at, and
  # what those point at in turn: a card's board and the board's space, a member's space and user -
  # or the client's user, which grants, removals and blocks name.
  defp commits_touching(row_id, client, outcome) do
    user_ids = if client && client.user_id, do: [client.user_id], else: []
    related = Checks.related_ids(row_id, outcome.history.entries) ++ user_ids

    touching =
      for {entry, index} <- Enum.with_index(outcome.history.entries),
          Checks.names_any?(entry, related),
          do:
            "   commit #{index} (#{entry.writer}, seqs #{describe_seqs(entry)}, " <>
              "lock #{entry.after_lock_at}, " <>
              "committed #{entry.committed_at}): #{Enum.join(entry.ops, "; ")}"

    [
      "  commits naming the row or what its access goes through:"
      | if(touching == [], do: ["   none"], else: touching)
    ]
  end

  defp describe_seqs(%{min_seq: nil}), do: "none"

  defp describe_seqs(entry), do: "#{entry.min_seq}..#{entry.max_seq}"

  defp timeline(nil), do: []

  defp timeline(client) do
    steps =
      for event <- client.events, event.kind in [:connect, :closed, :reload] do
        case event.kind do
          :connect -> "   #{event.at} connect, cursor #{inspect(event.cursor)}"
          :closed -> "   #{event.at} closed: #{inspect(event.cause)}"
          :reload -> "   #{event.at} reload"
        end
      end

    ["  its connects, closes and reloads:" | steps]
  end

  defp trace(outcome, plan) do
    [
      "SEED #{plan.seed}",
      "",
      "DATA WRITTEN FIRST",
      Enum.map(plan.seed_ops, &"  #{Plan.describe(&1)}"),
      "",
      "PLANNED TRANSACTIONS",
      for(
        writer <- plan.writers,
        transaction <- writer.transactions,
        do: "  #{transaction.order} #{writer.name}: #{describe_ops(transaction)}"
      ),
      "",
      "PLANNED PAIRED WRITES, by #{Enum.join(plan.pairs.clients, " and ")}",
      Enum.map(plan.pairs.schedule, &"  #{inspect(&1)}"),
      "",
      "COMMITS IN LOCK ORDER",
      for(
        {entry, index} <- Enum.with_index(outcome.history.entries),
        do:
          "  #{index} #{entry.writer} seqs #{describe_seqs(entry)} at " <>
            "#{entry.after_lock_at}..#{entry.committed_at}: " <>
            Enum.join(entry.ops, "; ")
      ),
      "",
      "ROLLED BACK",
      Enum.map(
        outcome.history.aborted,
        &("  #{&1.writer} (#{Map.get(&1, :stage, :ops)}): #{Enum.join(&1.ops, "; ")} - " <>
            &1.reason)
      ),
      "",
      "CLIENTS",
      Enum.map(outcome.clients, &client_trace/1),
      "",
      "PROBLEMS",
      problem_lines(outcome)
    ]
    |> List.flatten()
    |> Enum.join("\n")
  end

  defp problem_lines(outcome) do
    outcome
    |> problems()
    |> Enum.map(&"  #{inspect(&1, limit: :infinity)}")
  end

  defp describe_ops(transaction) do
    transaction.ops
    |> Enum.zip(transaction.holds)
    |> Enum.map_join("; ", fn {op, hold} -> "#{Plan.describe(op)} (hold #{hold} ms)" end)
  end

  # A client's events and the rows and pairs it received, in the order of the monotonic clock both
  # read. A row's time is the arrival of the chunk that completed its frame, read before the events
  # of that chunk's frames, so a chunk's rows come right before its frames' events, each in the
  # order it arrived - a frame's ops count how many of them it brought.
  defp client_trace(client) do
    received = Enum.map(client.records, &received_entry/1)
    events = Enum.map(client.events, &Map.drop(&1, [:request_id]))

    [
      "  #{client.name}, user #{inspect(client.user_id)}, schedule #{inspect(client.schedule)}",
      batches_trace(client.batches),
      (received ++ events)
      |> Enum.sort_by(& &1.at)
      |> Enum.map(&"    #{inspect(&1, limit: :infinity)}")
    ]
  end

  # The client's batches in seq order, each with its writes, its sends and its answer.
  defp batches_trace(%{batches: []}), do: []

  defp batches_trace(%{batches: batches, replica_id: replica_id}) do
    [
      "    batches of replica #{replica_id}:"
      | Enum.map(batches, fn batch ->
          "      #{batch.seq} #{batch.batch_id} sent at #{inspect(batch.sent_at)}: " <>
            "#{Enum.map_join(batch.writes, "; ", &describe_write/1)} - " <>
            describe_answer(batch.answer)
        end)
    ]
  end

  defp describe_write(write) do
    "#{write["op"]} #{write["entity_type"]} #{write["entity_id"]} #{inspect(write["new_data"])}"
  end

  defp describe_answer(nil), do: "no answer"

  defp describe_answer(answer) do
    "#{answer.status} after #{answer.attempts} sends at #{answer.answered_at}: " <>
      inspect(answer.body, limit: :infinity)
  end

  defp received_entry(record) do
    record
    |> Map.drop([:opened_at, :received_at])
    |> Map.merge(%{at: record.received_at, kind: :received})
  end
end
