defmodule Hologram.Migration.History do
  @moduledoc false

  # Where a data model digest sits in the migration history, and what the history holds at that
  # point: the model a bundle built there read, and the ops every migration file after it applied.
  # Read from the migration table and the release's migration files, and kept for the running model,
  # so the lens serving an old tab (see `Hologram.Sync.Lens`) and the translation of an old tab's
  # writes place a digest the same way.

  alias Hologram.Commons.CryptographicUtils
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.Entity.Model
  alias Hologram.Migration.History.Names
  alias Hologram.Migration.Loader
  alias Hologram.Migration.Renderer

  @type t :: %{
          applied: %{String.t() => DateTime.t()},
          bare_positions: %{String.t() => list(String.t())},
          client_digest: String.t(),
          data_model_digest: String.t(),
          digests: %{String.t() => list(String.t())},
          migrations: list(%{atom => any}),
          positions: %{String.t() => list(String.t())},
          recorded: %{String.t() => String.t()}
        }

  # The model a file leaves: the version of the file, when it was applied, nil when the migration
  # table doesn't say, the data model digests log entries written under it can name, and how many of
  # the steps since the batch's point (see `steps_since/1`) lead to it.
  @type point :: %{
          applied_at: DateTime.t() | nil,
          digests: list(String.t()),
          steps: non_neg_integer,
          version: String.t()
        }

  # An op, the model before and after it, and the model the chunk its file renders it in leaves,
  # which is where the rows at rest took an attribute's declared default from.
  @type step :: {%{atom => any}, %{atom => any}, %{atom => any}, %{atom => any}}

  # Bytes of the client digest, as many as a data model digest has, so the two share a shape.
  @digest_bytes 16

  # How long a process waiting for another to work out a cached answer sleeps between looks.
  @wait_ms 5

  # How long an answer not kept is shared with whoever asks for it.
  @shared_ms 1_000

  # How often a waiting process asks for the lock again.
  @lock_ms 100

  # The ops that take a type's or a field's name from what it stood for.
  @renaming_ops [
    :delete_attribute,
    :delete_entity_type,
    :delete_relationship,
    :rename_attribute,
    :rename_entity_type,
    :rename_relationship
  ]

  @doc """
  Returns the client digest of a build of the given data model digest with migration files of the
  given versions: the digest a bundle built from them carries, and every point of the history is
  known by. Two builds share it only when they have the same model and the same files, so a
  migration that ends at a model of the same digest - two attributes swapping names through a
  temporary one, or one deleted and added again - still gives its bundles a digest of their own.
  With no versions it is the data model digest itself. It has a data model digest's shape.

  It travels as `data_model_digest`, a name kept from before it held the versions. To the bundle it
  is the build's name, which it compares and sends back, and only the server reads anything from it.
  """
  @spec client_digest(String.t(), list(String.t())) :: String.t()
  def client_digest(data_model_digest, []), do: data_model_digest

  def client_digest(data_model_digest, versions) do
    # Pins the binary format, like `Hologram.Entity.Model.digest/1`.
    {data_model_digest, Enum.sort(versions)}
    |> :erlang.term_to_binary([:deterministic, minor_version: 2])
    |> CryptographicUtils.short_digest(@digest_bytes)
  end

  @doc """
  Returns the history built from every version the migration table records with its data model
  digest, the release's migrations as `Hologram.Migration.Loader.list!/0` gives them, and when each
  recorded version was applied.

  Each point is known by its client digest (see `client_digest/2`): the digest of the model there
  with the versions of every file up to it. A version is placed under two: the one of the digest the
  table records for it, and the one of the digest this Hologram works out for the model its file
  leaves, since a deploy of a Hologram whose model term differs from the one that applied a file
  builds bundles under a digest the table never recorded. Only the running Hologram's is worked out,
  so a bundle of a release in between whose Hologram spelled the term another way still can't be
  placed. A recorded version the release has no file for is placed nowhere. A client digest names
  one point, listed as the one version it stands for.

  A bundle built before client digests carries the bare data model digest of its point instead. The
  history places that digest too while only one point has it, under either of its two digests,
  counting the recorded versions the release has no file for. When more do, the files between them
  may have swapped or re-added names, which it can't tell from the digest, so it places it nowhere.

  The history also holds the data model digests of each file's point, the digest of the data model all
  the files fold to, which is the running model's when the release is consistent, and the client digest
  of a build with all of them.
  """
  @spec build(
          %{String.t() => String.t()},
          list(%{atom => any}),
          %{String.t() => DateTime.t()}
        ) :: t
  def build(recorded, migrations, applied \\ %{}) do
    {model, _versions, positions, digests_by_version} =
      Enum.reduce(migrations, {Model.empty(), [], %{}, %{}}, fn migration, acc ->
        {model, versions, positions, digests_by_version} = acc
        folded = Model.fold(model, migration.ops)
        versions = [migration.version | versions]

        recorded_digests = List.wrap(Map.get(recorded, migration.version))
        digests = Enum.uniq([Model.digest(folded) | recorded_digests])

        positions =
          Enum.reduce(
            digests,
            positions,
            &Map.put(&2, client_digest(&1, versions), [migration.version])
          )

        {folded, versions, positions, Map.put(digests_by_version, migration.version, digests)}
      end)

    data_model_digest = Model.digest(model)
    filed = MapSet.new(migrations, & &1.version)

    filed_holders =
      for {version, digests} <- digests_by_version, digest <- digests, do: {version, digest}

    # A recorded version the release has no file for still holds its digest, so it counts.
    holders =
      Enum.reduce(filed_holders ++ Map.to_list(recorded), %{}, fn {version, digest}, acc ->
        Map.update(acc, digest, MapSet.new([version]), &MapSet.put(&1, version))
      end)

    %{
      applied: applied,
      bare_positions:
        for(
          {digest, versions} <- holders,
          [version] <- [MapSet.to_list(versions)],
          MapSet.member?(filed, version),
          into: %{},
          do: {digest, [version]}
        ),
      client_digest: client_digest(data_model_digest, Enum.map(migrations, & &1.version)),
      data_model_digest: data_model_digest,
      digests: digests_by_version,
      migrations: migrations,
      positions: positions,
      recorded: recorded
    }
  end

  @doc """
  Returns the client digest of the running build (see `client_digest/2`): the running data model's
  digest with the versions of the release's migration files. It is what a bundle built from the
  same model and files carries, so a tab greeting with it is current.

  Worked out once and kept for the running model, without reading the database. The files can
  change while the model stays - a dev node finalizing or adding a migration - so the compile and
  the app's start drop it (see `reset_cache/0`). Files that fail to list, two of one version for
  instance, count as none, as the build of such files does not finish anyway.
  """
  @spec client_digest() :: String.t()
  def client_digest do
    current_digest = Model.digest()

    cached({__MODULE__, :client_digest, current_digest}, current_digest, fn ->
      {:keep, client_digest(current_digest, release_versions())}
    end)
  end

  @doc """
  Returns the history of the running model, or `:error` when the release's files fold to another
  model, or hold a draft no fold takes. The current data model's digest is given by the caller, so
  an answer it works out with it is checked against the same model.

  Once a history leading to the running model is read, it is kept for that model. It is read by one
  process at a time, so a wave of old tabs after a deploy reads the table once. A history leading
  elsewhere is not kept, nor is a read the database fails, which raises.
  """
  @spec read(String.t()) :: {:ok, t} | :error
  def read(current_digest) do
    # A history whose files fold to another model than the running one - a dev node between a
    # model edit and the migration generated for it - places a digest at a point it may not hold,
    # so it places none. Not kept: the files can change while the data model digest stays.
    cached({__MODULE__, :history, current_digest}, current_digest, fn ->
      case read_history() do
        {:ok, %{data_model_digest: ^current_digest} = history} -> {:keep, {:ok, history}}
        {:ok, _other_model} -> {:pass, :error}
        :error -> {:pass, :error}
      end
    end)
  end

  @doc """
  Returns the versions the given digest stands for in the history, the latest first, or `:error`
  when it names no point of it. A bare data model digest from a bundle built before client digests
  is placed as `build/3` says.
  """
  # The bare digests serve only bundles of a Hologram from before client digests, whose tabs and
  # queued writes would otherwise find no point. A client digest is a hash of the model digest with
  # the versions, so it never equals a bare one.
  @spec positions(t, String.t()) :: {:ok, list(String.t())} | :error
  def positions(history, digest) do
    with :error <- Map.fetch(history.positions, digest) do
      Map.fetch(history.bare_positions, digest)
    end
  end

  @doc """
  Returns the model a bundle built at the given version read, and the migrations after it, or
  `:error` when the history can't say what that point held.

  A recorded point the release has no migration for can't be placed, and neither can one before a
  recorded version the release lacks, since the ops after it are what is read from it. Nor can one
  whose files aren't the ones the database had applied by then - one since removed, or one applied
  out of order, like an older file merged late - unless they still fold to the digest the point
  recorded.
  """
  @spec model_at(String.t(), t) :: {:ok, %{atom => any}, list(%{atom => any})} | :error
  def model_at(version, history) do
    versions = MapSet.new(history.migrations, & &1.version)
    later_recorded = for {recorded, _digest} <- history.recorded, recorded > version, do: recorded

    if MapSet.member?(versions, version) and
         Enum.all?(later_recorded, &MapSet.member?(versions, &1)) do
      {through, later} = Enum.split_with(history.migrations, &(&1.version <= version))

      with {:ok, model} <- fold_through(through),
           true <- model_at?(model, version, versions, history) do
        {:ok, model, later}
      else
        _unplaced -> :error
      end
    else
      :error
    end
  end

  @doc """
  Returns the steps from the point of the migration history the given digest names to the running
  model: each op of every migration file after that point, in order, with the model before and
  after it. `:current` when the digest is the running build's client digest (see
  `client_digest/0`), `:unknown` when it names no point the history can place.

  A client digest names one point (see `build/3`), so a bundle built before two attributes swapped
  names, even when the swap ends at the running model's digest, is told apart from a current one
  and given the swap's steps.

  The model at each point and the ops after it are worked out once and kept for the running model;
  the steps are folded from them on each call, so the models of a long chain aren't kept one per
  op.
  """
  @spec steps_since(String.t()) :: :current | :unknown | {:ok, list(step)}
  def steps_since(digest) do
    if digest == client_digest() do
      :current
    else
      current_digest = Model.digest()

      case read(current_digest) do
        {:ok, history} ->
          since(digest, history, &cached_point(current_digest, &1, history))

        :error ->
          :unknown
      end
    end
  end

  @doc """
  Returns what `steps_since/1` answers for the given digest, given the history (see `build/3`),
  whose client digest stands for the running build's.
  """
  @spec steps_since(String.t(), t) :: :current | :unknown | {:ok, list(step)}
  def steps_since(client_digest, %{client_digest: client_digest}), do: :current

  def steps_since(data_model_digest, history) do
    since(data_model_digest, history, &point(&1, history))
  end

  @doc """
  Returns the point of the migration history the given digest names and the point after each later
  file, in order, for reading log entries written since by the model they name (see `t:point/0`), with
  the data model digests of the points before it as `earlier`. `:current` and `:unknown` as
  `steps_since/1` answers them, and the steps the points count are the ones it gives.

  Two of the points can share a digest, and so can one of them and an earlier point. A digest an
  earlier point shares when a file in between renamed or deleted a type or a field is given under
  neither, since a name in an entry under it can stand for something else at each.

  Also `:unknown` when a file was applied before one of a lower version, like an older file merged late:
  the models the database went through aren't the ones the files lead to then.
  """
  @spec points_since(String.t()) ::
          :current | :unknown | {:ok, %{earlier: list(String.t()), points: list(point)}}
  def points_since(digest) do
    if digest == client_digest() do
      :current
    else
      current_digest = Model.digest()

      case read(current_digest) do
        {:ok, history} ->
          points(digest, history, &cached_point(current_digest, &1, history))

        :error ->
          :unknown
      end
    end
  end

  @doc """
  Returns what `points_since/1` answers for the given digest, given the history (see `build/3`),
  whose client digest stands for the running build's.
  """
  @spec points_since(String.t(), t) ::
          :current | :unknown | {:ok, %{earlier: list(String.t()), points: list(point)}}
  def points_since(client_digest, %{client_digest: client_digest}), do: :current

  def points_since(data_model_digest, history) do
    points(data_model_digest, history, &point(&1, history))
  end

  @doc """
  Returns the steps from an empty model to the point of the migration history the given digest names, the
  latest it stands for, as `steps_since/1` gives the later ones. Returns no steps for a digest that names no
  point the history can place.
  """
  @spec steps_before(String.t()) :: list(step)
  def steps_before(data_model_digest) do
    case read(Model.digest()) do
      {:ok, history} -> steps_before(data_model_digest, history)
      :error -> []
    end
  end

  @doc """
  Returns what `steps_before/1` answers for the given digest, given the history (see `build/3`).
  """
  @spec steps_before(String.t(), t) :: list(step)
  def steps_before(data_model_digest, history) do
    with {:ok, [latest | _earlier]} <- positions(history, data_model_digest),
         {:ok, _model, _later} <- model_at(latest, history) do
      {steps, _model} =
        history.migrations
        |> Enum.filter(&(&1.version <= latest))
        |> chunks()
        |> Enum.flat_map_reduce(Model.empty(), &chunk_steps/2)

      steps
    else
      :error -> []
    end
  end

  @doc """
  Returns the steps of the given ops of one chunk, applied in order to the given model, and the
  model the chunk leaves. Each step is the op, the model before and after it, and the model the
  chunk leaves (see `t:step/0`).
  """
  @spec chunk_steps(list(%{atom => any}), %{atom => any}) :: {list(step), %{atom => any}}
  def chunk_steps(ops, model) do
    {steps, chunk_model} =
      Enum.map_reduce(ops, model, fn op, pre_model ->
        post_model = Model.fold_op(pre_model, op)

        {{op, pre_model, post_model}, post_model}
      end)

    {Enum.map(steps, &Tuple.insert_at(&1, tuple_size(&1), chunk_model)), chunk_model}
  end

  @doc """
  Returns the ops of the given migrations, by the chunk each is rendered in, in order.
  """
  @spec chunks(list(%{atom => any})) :: list(list(%{atom => any}))
  def chunks(migrations),
    do: for(migration <- migrations, {_cut, ops} <- Renderer.chunks(migration.ops), do: ops)

  @doc """
  Returns the answer kept under the given key, working it out with the given function when nothing
  is kept: `{:keep, answer}` keeps it for good, `{:pass, answer}` shares it for a moment. The key's
  third element is the current data model's digest, which a kept answer is kept for.

  Worked out by one process at a time: the others look again every few milliseconds, so a wave of
  old tabs reconnecting after a deploy works it out once and finds the answer as soon as it is
  kept. Kept only while the model is the one it was worked out for: a live reload compiling between
  the two reads would otherwise keep an answer of one model under another's digest.

  An answer not kept for good - and a raise, a read the database failed - is shared for a moment
  with every caller, waiting or arriving, so a wave doesn't work it out again one process after
  another. Except one worked out across a model change, which is of a model no longer running. A
  tab whose stream a failed read ended greets again within that moment and is answered the same.
  Waiting processes look at the answer every few milliseconds and ask for the lock less often,
  since every ask is a call to the node's lock server.
  """
  @spec cached(tuple, String.t(), (-> {:keep, any} | {:pass, any})) :: any
  def cached(key, current_digest, compute) do
    case fresh(key) do
      nil -> compute_or_wait(key, current_digest, compute)
      {:recent, outcome} -> replay(outcome)
      answer -> answer
    end
  end

  @doc """
  Drops what `client_digest/0`, `read/1`, `steps_since/1` and `points_since/1` keep: on each compile
  and start of the app, since the release's files can change while the data model stays, and in tests
  that change the migration table.
  """
  @spec reset_cache() :: :ok
  def reset_cache do
    for {key, _value} <- :persistent_term.get(),
        is_tuple(key) and tuple_size(key) > 1 and elem(key, 0) == __MODULE__ do
      :persistent_term.erase(key)
    end

    :ok
  end

  @doc """
  Returns the versions of the release's finalized migrations, as `Hologram.Migration.Loader.list!/0`
  lists them, or none when their files fail to list, two of one version for instance. The running
  build's client digest takes them (see `client_digest/0`), and so does the bundle's (see
  `Hologram.Compiler.build_sync_constants/3`), so a bundle and the build it came with agree.
  """
  @spec release_versions() :: list(String.t())
  def release_versions do
    # Listed in a process of its own, like the history's files (see uncapped/1).
    uncapped(fn -> Enum.map(Loader.list!(), & &1.version) end)
  rescue
    Hologram.CompileError -> []
  end

  defp since(data_model_digest, history, point_at) do
    with {:ok, versions} <- positions(history, data_model_digest),
         {:ok, model, chunks} <- point_at.(versions) do
      {steps, _model} = Enum.flat_map_reduce(chunks, model, &chunk_steps/2)

      {:ok, steps}
    else
      :error -> :unknown
    end
  end

  defp points(data_model_digest, history, point_at) do
    with {:ok, [latest | _earlier] = versions} <- positions(history, data_model_digest),
         {:ok, _model, _chunks} <- point_at.(versions),
         true <- applied_in_order?(history) do
      {before, since} = Enum.split_while(history.migrations, &(&1.version < latest))
      unclear = unclear_digests(before, since, history)

      # Each op is a step, and the ops of the batch's own point come before the first one.
      steps = Enum.scan([0 | Enum.map(tl(since), &length(&1.ops))], &+/2)

      points =
        for {migration, steps} <- Enum.zip(since, steps) do
          %{
            applied_at: Map.get(history.applied, migration.version),
            digests: history.digests[migration.version] -- unclear,
            steps: steps,
            version: migration.version
          }
        end

      earlier =
        before
        |> Enum.flat_map(&history.digests[&1.version])
        |> Enum.uniq()

      {:ok, %{earlier: earlier -- unclear, points: points}}
    else
      _unplaced -> :unknown
    end
  end

  # Whether the files were applied in the order of their versions, those up to the batch's point too: it's
  # placed also when a late file left the same model (see model_at?/4). One without a time counts as not
  # applied yet, so none after it may have one.
  defp applied_in_order?(history) do
    {applied, pending} =
      history.migrations
      |> Enum.map(&Map.get(history.applied, &1.version))
      |> Enum.split_while(&(&1 != nil))

    Enum.all?(pending, &(&1 == nil)) and applied == Enum.sort(applied, DateTime)
  end

  # The digests a point before the batch's shares with a later one across a rename or a delete.
  defp unclear_digests(before, since, history) do
    for earlier <- before,
        later <- since,
        digest <- history.digests[earlier.version],
        digest in history.digests[later.version],
        Enum.any?(history.migrations, fn migration ->
          migration.version > earlier.version and migration.version <= later.version and
            Enum.any?(migration.ops, &(&1.op in @renaming_ops))
        end),
        uniq: true,
        do: digest
  end

  # Kept under every version the digest stands for: another digest can share the latest one and
  # differ in the earlier ones, which the answer depends on.
  defp cached_point(current_digest, versions, history) do
    cached({__MODULE__, :point, current_digest, versions}, current_digest, fn ->
      {:keep, point(versions, history)}
    end)
  end

  # The model at the latest of the points and the ops of every file after it, by the chunk each is
  # rendered in, when the points agree.
  defp point([latest | earlier], history) do
    with {:ok, model, later} <- model_at(latest, history),
         true <- Enum.all?(earlier, &agrees?(&1, latest, history)) do
      {:ok, model, chunks(later)}
    else
      _unplaced -> :error
    end
  end

  # Whether every name of the model at the earlier point still stands for the same at the latest.
  defp agrees?(earlier, latest, history) do
    case model_at(earlier, history) do
      {:ok, model, later} ->
        ops =
          for migration <- later, migration.version <= latest, op <- migration.ops, do: op

        Names.kept?(model, ops)

      :error ->
        false
    end
  end

  defp fresh(key) do
    case :persistent_term.get(key, nil) do
      {:recent, until, outcome} ->
        if System.monotonic_time(:millisecond) < until, do: {:recent, outcome}

      kept ->
        kept
    end
  end

  defp replay({:value, answer}), do: answer

  defp replay({:raise, kind, reason, stacktrace}), do: :erlang.raise(kind, reason, stacktrace)

  # Listing a release's migrations lists every module it has - in a big app more than a stream's
  # process may hold (see `Hologram.Realtime.SSE.configure_backpressure_safety_net/0`), and the
  # stream asking is killed. So that work runs in a process of its own, with no cap, and only its
  # answer comes back. A raise in that process is raised again in the caller. The caller reads the
  # database itself, through the connection its own process is routed to.
  defp uncapped(fun) do
    caller = self()
    tag = make_ref()

    {worker, monitor} =
      Process.spawn(fn -> send(caller, {tag, outcome(fun)}) end, [:monitor, max_heap_size: 0])

    receive do
      {^tag, outcome} ->
        Process.demonitor(monitor, [:flush])
        replay(outcome)

      {:DOWN, ^monitor, :process, ^worker, reason} ->
        exit(reason)
    end
  end

  defp outcome(fun) do
    {:value, fun.()}
  catch
    kind, reason -> {:raise, kind, reason, __STACKTRACE__}
  end

  defp share(key, outcome) do
    until = System.monotonic_time(:millisecond) + @shared_ms

    :persistent_term.put(key, {:recent, until, outcome})
  end

  defp compute_or_wait(key, current_digest, compute) do
    lock = {key, self()}

    if :global.set_lock(lock, [node()], 0) do
      try do
        compute_once(key, current_digest, compute)
      after
        :global.del_lock(lock, [node()])
      end
    else
      wait(key, current_digest, compute, div(@lock_ms, @wait_ms))
    end
  end

  # A holder that dies keeps nothing, so a waiter asks for the lock again now and then.
  defp wait(key, current_digest, compute, 0), do: cached(key, current_digest, compute)

  defp wait(key, current_digest, compute, looks_left) do
    Process.sleep(@wait_ms)

    case fresh(key) do
      nil -> wait(key, current_digest, compute, looks_left - 1)
      {:recent, outcome} -> replay(outcome)
      answer -> answer
    end
  end

  defp compute_once(key, current_digest, compute) do
    case fresh(key) do
      nil -> kept(compute_outcome(compute), key, current_digest)
      {:recent, outcome} -> replay(outcome)
      answer -> answer
    end
  end

  # A hold is never shared: a caller arriving after the model is released has to read it again.
  defp compute_outcome(compute) do
    {:value, compute.()}
  rescue
    error in Hologram.StaleDataModelError -> reraise error, __STACKTRACE__
  catch
    kind, reason -> {:raise, kind, reason, __STACKTRACE__}
  end

  # An answer worked out across a model change is neither kept nor shared: it is of a model that no
  # longer runs, and whoever asked for it checks the model again and starts over (see
  # `Hologram.Realtime.SSE.read_sync_start/6`).
  defp kept({:value, {:keep, answer}}, key, current_digest) do
    if Model.digest() == current_digest, do: keep(key, answer)

    answer
  end

  defp kept({:value, {:pass, answer}}, key, _current_digest) do
    share(key, {:value, answer})

    answer
  end

  defp kept({:raise, kind, reason, stacktrace} = outcome, key, _current_digest) do
    share(key, outcome)

    :erlang.raise(kind, reason, stacktrace)
  end

  # One current model's answers of each kind at a time: a dev node's model changes with every edit,
  # and the ones kept for the models before are never asked for again.
  defp keep(key, answer) do
    owner = elem(key, 0)
    kind = elem(key, 1)
    current_digest = elem(key, 2)

    for {kept_key, _value} <- :persistent_term.get(),
        is_tuple(kept_key) and tuple_size(kept_key) > 2,
        elem(kept_key, 0) == owner and elem(kept_key, 1) == kind,
        elem(kept_key, 2) != current_digest do
      :persistent_term.erase(kept_key)
    end

    :persistent_term.put(key, answer)
  end

  # Whether the files up to a point fold to the model a bundle built there read. They do when they
  # are the files the database had applied by then, whatever digest this Hologram works out for
  # them. When one was since removed or applied out of order, the point is placed only if they still
  # fold to the digest it recorded. A bundle built from those files later is then refused too, which
  # is safe, where placing a bundle that never held them would read it under the wrong names.
  defp model_at?(model, version, versions, history) do
    Enum.all?(history.recorded, fn {recorded, _digest} ->
      MapSet.member?(versions, recorded) and in_order?(recorded, version, history.applied)
    end) or Model.digest(model) == Map.get(history.recorded, version)
  end

  # Each file has its own time, and the files of one run are applied in version order. Rows recorded
  # by hand or under a coarse clock can share a time, and count as in order. A clock set back between
  # two files makes them look out of order, and the digests are compared then (see model_at?/4).
  defp in_order?(other, version, applied) do
    with %DateTime{} = other_at <- Map.get(applied, other),
         %DateTime{} = version_at <- Map.get(applied, version) do
      case DateTime.compare(other_at, version_at) do
        :gt -> other >= version
        :lt -> other <= version
        :eq -> true
      end
    else
      nil -> true
    end
  end

  defp fold_through(migrations) do
    {:ok, Enum.reduce(migrations, Model.empty(), &Model.fold(&2, &1.ops))}
  rescue
    Hologram.CompileError -> :error
  end

  defp read_history do
    statement =
      ~s(SELECT "version", "data_model_digest", "applied_at" FROM "#{Mapper.system_schema()}"."migration")

    # A read the database fails raises: the stream ends and the browser greets again, where an
    # answer of `:error` would tell it never to expect sync from this page. A read the pool turns
    # away ends it quietly (see `Hologram.Realtime.SSE.check_handshake/1`).
    case Connection.query(statement) do
      {:ok, %Postgrex.Result{rows: rows}} ->
        recorded =
          Map.new(rows, fn [version, digest, _at] ->
            {ModelHistory.decode_version(version), ModelHistory.decode_digest(digest)}
          end)

        applied =
          Map.new(rows, fn [version, _digest, at] ->
            {ModelHistory.decode_version(version), at}
          end)

        {:ok, uncapped(fn -> build(recorded, Loader.list!(), applied) end)}

      {:error, error} ->
        raise error
    end
  rescue
    # A dev build's files can hold a draft no fold takes (see `Hologram.Entity.Model.fold/3`), and
    # a digest is then placed nowhere rather than the read taking its caller down.
    Hologram.CompileError -> :error
  end
end
