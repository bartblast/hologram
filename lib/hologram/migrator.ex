defmodule Hologram.Migrator do
  @moduledoc false

  require Logger

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Config
  alias Hologram.DB.Connection
  alias Hologram.DB.DDL
  alias Hologram.DB.IndexPlan
  alias Hologram.DB.Introspection
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.Preflight
  alias Hologram.DB.Protocol
  alias Hologram.DB.Schema
  alias Hologram.DB.SchemaReconciler
  alias Hologram.DB.SortKey
  alias Hologram.DB.TableLock
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.HistoryCheck
  alias Hologram.Migration.Loader
  alias Hologram.Migration.Renderer
  alias Hologram.Migration.Value.FillCheck
  alias Hologram.Migration.Value.FillLog
  alias Hologram.Migration.Value.RemovalLog
  alias Hologram.Migration.Value.RowCreate
  alias Hologram.Migration.Value.RowFill
  alias Hologram.Reflection
  alias Hologram.Runtime.Deserializer
  alias Hologram.Runtime.Serializer

  # The ops the boot applies when the database holds an object under a name the current naming
  # rule no longer derives - see apply_renames/1.
  @rename_ops [:rename_constraint, :rename_enum_type, :rename_index, :rename_table]

  # Fixed application-defined key for the migration lock - serializes the whole boot
  # procedure of a deploy, whichever node gets there first. The value is frozen forever: a
  # different key breaks mutual exclusion across Hologram versions, so it must survive any
  # code move or rename. Provenance (for uniqueness, not for re-derivation): first 8 bytes
  # of md5("hologram_migrations") as a signed int64.
  #
  # EVERY statement that changes the schema runs under this key, on the one session that
  # holds it: the guard, each file's transaction, each tail's concurrent index build, the
  # index repair, and each step of Hologram.DB.IndexBuilder, which takes it per step on a
  # session of its own. A schema change this key does not cover is a deadlock on every deploy
  # where two nodes reach it together - a concurrent build waits for every transaction that
  # could see its table, and a schema change inside a transaction is exactly that.
  #
  # Taken ONLY with pg_try_advisory_lock, never pg_advisory_lock: a session queued on the
  # blocking form holds a snapshot and a virtual transaction for as long as it waits, and a
  # concurrent build waits for exactly those - so a queued waiter and the builder it waits
  # for deadlock. A loser polls instead, and each poll is a millisecond statement that opens
  # and closes between the build's waits, jamming nothing. Session-scoped rather than
  # transactional because a concurrent build cannot run inside a transaction at all, and
  # because it frees with its session, so a node that dies mid-procedure strands nobody.
  #
  # It covers the PROCEDURE rather than a file: a node holds off even its cheap
  # already-applied skips until it holds the key. At boot that costs nothing measurable -
  # the builds it would otherwise wait for are the same wait - and it is what keeps the rule
  # one sentence instead of a map of which phase runs under which key.
  #
  # Hologram.Migration.ShadowVerifier is the one caller outside this coverage, on purpose:
  # it applies to a throwaway database of its own, one verification at a time under a key of
  # its own, with no second session to exclude.
  #
  # A booting node that needs it also holds @boot_lock_key while it waits, which is what makes
  # Hologram.DB.IndexBuilder give way to it.
  @advisory_lock_key -335_777_576_117_788_795

  # Fixed application-defined key a booting node holds, shared, on the session it takes the
  # migration lock on - from before it starts polling for that lock until the session ends. Frozen
  # forever for the reason @advisory_lock_key is: a builder that reads another key never gives way.
  # Provenance: first 8 bytes of md5("hologram_migrations_boot") as a signed int64.
  #
  # Hologram.DB.IndexBuilder, once it holds the migration lock and before it runs a step, asks
  # whether any session holds this key (see boot_key_held?/0), and gives the lock back without a
  # step if one does. A builder that asked before a boot took the key held the migration lock when
  # the boot started waiting, so its step is the one the boot waits for; every builder taking the
  # lock after it sees the key. So a booting node waits for at most the step holding the lock when
  # it starts waiting, however many builders wait beside it. Its poll can still miss the lock now
  # and then, while a builder holds it just to ask, which costs a poll, never a step.
  #
  # Taken with pg_try_advisory_lock_shared, never queued, for the reason @advisory_lock_key is:
  # nobody takes it exclusively, so the try always wins, and booting nodes hold it side by side.
  # A session holding it between statements has no transaction and no snapshot, so a concurrent
  # build never waits for it. Freed with the session, like the migration lock the boot holds: a
  # node whose host vanishes without closing its connection keeps what it holds until the server
  # drops the session, and builders give way for that long - about a minute on a direct connection
  # once the session is between statements, given its keepalives (see
  # with_migration_connection/1), while a statement it was running runs to its end first.
  #
  # Every release holding the builder holds this key too - the builder never shipped without it.
  @boot_lock_key -8_943_570_201_190_700_407

  # How often a node that missed the migration lock looks again. A politeness knob, not a
  # correctness bound - the loop exits by winning the lock, never by a deadline.
  @migration_lock_poll_interval_ms 1_000

  # How many grants the re-derivation of their ids after a relabel reads at a time - it runs
  # in the file's transaction, and a rename of an entity type relabels every grant held on it.
  @grant_id_page_size 10_000

  @managed_by "migrations"

  # The cursor the first page of a grant id re-derivation reads after: no derived id and no
  # random one is the nil UUID, so every row sorts after it.
  @nil_uuid "00000000-0000-0000-0000-000000000000"

  @doc """
  Returns the versions of the migrations the connected database has applied.
  """
  @spec applied_versions() :: MapSet.t()
  def applied_versions do
    statement = ~s(SELECT "version" FROM "#{Mapper.system_schema()}"."migration")

    {:ok, %{rows: rows}} = Connection.query(statement)

    MapSet.new(rows, fn [version] -> ModelHistory.decode_version(version) end)
  end

  @doc """
  Applies the given ops of the given migration draft (see `Hologram.Migration.Loader.draft/0`) to the
  connected database holding the given model, and returns the model they leave behind.

  The ops are the draft's whole list, or the rest of it after the ops the database applied already,
  which the given model includes. They apply the way one migration file does (see
  `apply_pending/3`): in one transaction, rerun on a deadlock, index builds that can't run in one
  after it commits. In place of a migration row, the same transaction writes the draft row (see
  `draft_row/0`) with the draft's whole ops, its file's text and the digest of the model the ops
  leave, replacing the row there was. So an op failing in the transaction leaves the database and
  the row as they were, while an index build failing after the commit raises with the ops applied
  and the row recorded. The applied versions aren't read: a draft has none.

  The entity types the ops leave, and the ones of the given model, are added to the oplog's enum of
  them before the transaction, the way `apply_pending/3` adds a file's, and stay when it then fails,
  which is harmless.

  The rest of a draft is folded without the check of required members added without a value for
  their rows (see `Hologram.Entity.Model.fold/3`), since it can't tell an entity type the draft's
  applied ops created from one that stood before the draft. The caller folds the draft whole first.

  The migration lock is the caller's to hold. Raises ArgumentError when the ops aren't the end of
  the draft's ops.
  """
  @spec apply_draft_ops!(%{atom => any}, list(%{atom => any}), %{atom => any}, %{atom => any}) ::
          %{atom => any}
  def apply_draft_ops!(draft, ops, pre_model, context) do
    applied_count = length(draft.ops) - length(ops)

    if applied_count < 0 or Enum.drop(draft.ops, applied_count) != ops do
      raise ArgumentError, "the ops to apply aren't the end of the draft's ops"
    end

    render =
      ops
      |> Renderer.render(pre_model, validate_filled_adds: applied_count == 0)
      |> Map.put(:pre_model, pre_model)
      |> Map.put(:path, Map.get(draft, :path))

    add_oplog_entity_types(pre_model, [render])

    apply_rendered(draft, render, fn ->
      apply_transactional(render, [], context, fn ->
        record_draft(
          draft,
          DateTime.utc_now(:microsecond),
          context.hologram_version,
          render.post_model
        )
      end)
    end)

    render.post_model
  end

  @doc """
  Applies the given migrations to the connected database, one transaction each, and
  returns the model the last of them leaves behind.

  A file's statements, its bookkeeping row and the model it produces (see
  `Hologram.DB.ModelHistory`) commit together, so the record can never disagree with the
  schema, and a failure leaves the earlier files applied - every inter-file state is a reviewed
  historical model state, which makes file boundaries the right transaction boundaries. The migration lock is the caller's to hold, and it serializes
  the appliers of a deploy: the first node does the work, the rest wait for the lock, then
  re-read the bookkeeping inside their own transaction and find each file already applied.
  Index builds that cannot run inside a transaction follow after the commit, under that same
  held lock.

  A file PostgreSQL stops as the victim of a deadlock runs again from its start, with a warning in
  the log.

  Every file is rendered before the first one applies, each from the model the one before it
  leaves: a change that meets an unbuilt unique index over rows repeating its key needs to
  know whether a later op takes that index away (see drop_removed_indexes/3). So a file the
  renderer refuses is refused with no file applied.

  The entity types the files leave, and the ones of the given model, are added to the oplog's enum of
  them before the first file applies, outside of any file's transaction, since a file that makes or
  removes rows or values logs them in its own. The ones of a file that then fails stay, which is
  harmless.

  The registry of reconciled schema objects is deliberately left alone - it is schema
  reconciliation's record of what it created, and a migration-managed database has no use for it.
  """
  @spec apply_pending(list(%{atom => any}), %{atom => any}, %{atom => any}) :: %{atom => any}
  def apply_pending(migrations, pre_model, context) do
    {renders, post_model} =
      Enum.map_reduce(migrations, pre_model, fn migration, model ->
        render =
          migration.ops
          |> Renderer.render(model)
          |> Map.put(:pre_model, model)
          |> Map.put(:path, Map.get(migration, :path))

        {render, render.post_model}
      end)

    add_oplog_entity_types(pre_model, renders)

    migrations
    |> Enum.zip(renders)
    |> apply_migrations(context)

    post_model
  end

  @doc """
  Validates that folding the given migrations from the empty model produces the given
  model.

  Pure - it needs no database access, so it runs before anything is touched: a deploy
  whose model changes never became migrations refuses here, whether generation was
  skipped or CI was. A history still holding unanswered resolve! ops refuses first, naming
  each one's file and line - the build refuses unresolved migrations too, but an app can be
  built without the Hologram compiler.
  """
  @spec check_covered!(list(%{atom => any}), %{atom => any}) :: :ok
  def check_covered!(migrations, current_model) do
    unresolved = Loader.unresolved_entries(migrations)

    if unresolved != [] do
      raise "the migrations have unanswered questions:\n" <>
              Loader.unresolved_lines(unresolved) <>
              "\nWrite the ops that express what happened, delete the resolve! lines, " <>
              "then run mix holo.db.migrate."
    end

    replayed = replay(migrations)

    if replayed != current_model do
      differing = differing_changes(replayed, current_model)
      names = Enum.join(differing, ", ")

      raise "migration history does not produce this data model - " <>
              "#{length(differing)} data model #{changes_phrase(differing)} no migration " <>
              "(#{names}) - run mix holo.db.migrate"
    end

    :ok
  end

  @doc """
  Returns whether folding the given migrations from the empty model produces the given model.

  Pure, like `check_covered!/2`, which it is the yes-or-no part of. Raises when a fold op does,
  an unanswered resolve! op included.
  """
  @spec covered?(list(%{atom => any}), %{atom => any}) :: boolean
  def covered?(migrations, current_model) do
    replay(migrations) == current_model
  end

  @doc """
  Validates that the connected database's schema is exactly what the given model derives.

  Any difference refuses, one line per object - in a migration-managed database, removal
  ships as a migration whose drop already ran, so "ours but no longer in the model" never
  exists and every difference is drift: something added by hand, or something the model
  declares hand-dropped. One rule, no classifying - hologram_data is model-managed
  everywhere, and the wrong-database cases never reach this check (the marker refused
  them).

  The indexes the model leaves to the index plan are the one exception: a plain btree index
  named `...$idx` that isn't unique is the plan's (see `Hologram.DB.IndexPlan`), which
  `Hologram.DB.IndexBuilder` converges after the node starts serving, so this check neither asks
  for one nor refuses one. An index added by hand under any other name is still drift.
  """
  @spec check_drift!(%{module => %{atom => any}}) :: :ok
  def check_drift!(mapping) do
    drift_ops = drift_ops(mapping)

    if drift_ops != [] do
      lines = Enum.map_join(drift_ops, "\n", &"  * #{describe_difference(&1)}")

      raise "schema drift detected - the database does not match the data model:\n" <>
              lines <>
              "\n#{Mapper.data_schema()} is derived from the data model - restore what is " <>
              "missing, remove what was added by hand, or express the change as a migration"
    end

    :ok
  end

  @doc """
  Deletes the draft row of the connected database (see `draft_row/0`), and returns :ok whether there
  was one or not.
  """
  @spec delete_draft_row() :: :ok
  def delete_draft_row do
    {:ok, _result} = Connection.query(~s(DELETE FROM "#{Mapper.system_schema()}"."draft"))

    :ok
  end

  @doc """
  Returns a line describing the given schema-diff op as a difference between the
  database and the model - what the model declares that is missing, or what stands
  that the model does not derive.
  """
  @spec describe_difference(%{atom => any}) :: String.t()
  def describe_difference(%{op: :add_column} = op) do
    ~s(column "#{op.column}" on table "#{op.table}" declared by the data model is missing)
  end

  def describe_difference(%{op: :add_enum_value} = op) do
    ~s(enum type "#{op.enum_type}" is missing the declared value '#{op.value}')
  end

  def describe_difference(%{op: :add_foreign_key} = op) do
    ~s(constraint "#{op.constraint}" on table "#{op.table}" declared by the data model is missing)
  end

  def describe_difference(%{op: :alter_column} = op) do
    ~s(column "#{op.column}" on table "#{op.table}" does not match its declaration)
  end

  def describe_difference(%{op: :create_enum_type} = op) do
    ~s(enum type "#{op.enum_type}" declared by the data model is missing)
  end

  def describe_difference(%{op: :create_index} = op) do
    ~s(index "#{op.index}" declared by the data model is missing)
  end

  def describe_difference(%{op: :create_table} = op) do
    ~s(table "#{op.table}" declared by the data model is missing)
  end

  def describe_difference(%{op: :drop_column} = op) do
    ~s(column "#{op.column}" on table "#{op.table}" is not derived from the data model)
  end

  def describe_difference(%{op: :drop_enum_type} = op) do
    ~s(enum type "#{op.enum_type}" is not derived from the data model)
  end

  def describe_difference(%{op: :drop_foreign_key} = op) do
    ~s(constraint "#{op.constraint}" on table "#{op.table}" is not derived from the data model)
  end

  def describe_difference(%{op: :drop_index, non_plain: reasons} = op) do
    ~s(index "#{op.index}" is not derived from the data model ) <>
      "(it has #{Enum.map_join(reasons, ", ", &describe_non_plain_reason/1)})"
  end

  def describe_difference(%{op: :drop_index} = op) do
    ~s(index "#{op.index}" is not derived from the data model)
  end

  def describe_difference(%{op: :drop_table} = op) do
    ~s(table "#{op.table}" is not derived from the data model)
  end

  def describe_difference(%{op: :rebuild_enum_type} = op) do
    ~s(enum type "#{op.enum_type}" does not hold the declared values in their order)
  end

  def describe_difference(%{op: :rename_constraint} = op) do
    ~s(constraint "#{op.from}" on table "#{op.table}" is named outside the derived scheme)
  end

  def describe_difference(%{op: :rename_enum_type} = op) do
    ~s(enum type "#{op.from}" is named outside the derived scheme - ) <>
      ~s(the data model derives "#{op.to}")
  end

  def describe_difference(%{op: :rename_index} = op) do
    ~s(index "#{op.from}" on table "#{op.table}" is named outside the derived scheme - ) <>
      ~s(the data model derives "#{op.to}")
  end

  def describe_difference(%{op: :rename_table} = op) do
    ~s(table "#{op.from}" is named outside the derived scheme - ) <>
      ~s(the data model derives "#{op.to}")
  end

  @doc """
  Returns the row of the migration draft the connected database last applied (see
  `apply_draft_ops!/4`), or nil when it has none: the draft's ops, the text of its file, the time and
  the Hologram version it was applied with, and the digest of the model it left.

  A regex in an op comes back as the tuple it's stored as (see
  `Hologram.Runtime.Serializer.serialize_for_storage!/1`).
  """
  @spec draft_row() ::
          %{
            applied_at: DateTime.t(),
            data_model_digest: String.t(),
            hologram_version: String.t(),
            ops: list(%{atom => any}),
            source_code: String.t() | nil
          }
          | nil
  def draft_row do
    statement = """
    SELECT "ops"::text, "source_code", "applied_at", "hologram_version", "data_model_digest"
    FROM "#{Mapper.system_schema()}"."draft"
    """

    case Connection.query(statement) do
      {:ok, %{rows: []}} ->
        nil

      {:ok, %{rows: [[json, source_code, applied_at, hologram_version, digest]]}} ->
        %{
          applied_at: applied_at,
          data_model_digest: ModelHistory.decode_digest(digest),
          hologram_version: hologram_version,
          ops: Deserializer.deserialize_stored(json),
          source_code: source_code
        }
    end
  end

  @doc """
  Ensures the connected database is managed by migrations, claiming it when virgin -
  runs in the caller's transaction.

  A database containing neither Hologram schema is virgin: both schemas, the bookkeeping
  tables, and the marker are created, and :claimed is returned. A database whose marker
  matches the given context returns :managed. In the dev env, a database of this app and env
  that schema reconciliation manages returns :rebuild_needed: it was built from the data model,
  and mix holo.db.reset rebuilds it from the migrations. Every other state raises with a specific
  message: a virgin database whose encoding isn't UTF8 (see
  Hologram.DB.SchemaReconciler.check_encoding!/0), Hologram schemas without a marker, a marker
  belonging to another app or env, a database managed by schema reconciliation outside dev, or
  system tables at a newer layout than the running one (see Hologram.DB.SchemaReconciler.system_schema_version/1, which reads the context's
  optional :system_upgrades). It never upgrades the system tables of a database it finds managed -
  that is Hologram.DB.SchemaReconciler.upgrade_system_tables!/1, which run/3 runs next, once this
  transaction has committed.

  The migration lock is the caller's to hold - run/3 takes it before this runs and keeps it
  for the whole procedure. That exclusion is what makes a virgin database safe, since it is
  the one state every node of a deploy resolves the same way: without it they all read "no
  schemas" and all run CREATE SCHEMA, and the losers of that race fail their boot. The next
  node looks only once the claim has committed, and finds the marker.
  """
  @spec ensure_managed!(%{atom => any}) :: :claimed | :managed | :rebuild_needed
  def ensure_managed!(context) do
    data_schema = Mapper.data_schema()
    system_schema = Mapper.system_schema()

    case hologram_schemas() do
      [] -> claim(context)
      [^data_schema, ^system_schema] -> check_marker!(context)
      _partial -> raise_not_managed!()
    end
  end

  @doc """
  Returns the given migrations the connected database has not applied yet, in their
  order.
  """
  @spec pending(list(%{atom => any}), MapSet.t()) :: list(%{atom => any})
  def pending(migrations, applied_versions) do
    Enum.reject(migrations, &(&1.version in applied_versions))
  end

  @doc """
  Records the given migration as applied at the given time by the given Hologram version, under
  the digest of the given data model, the one it produces, in the caller's transaction. The model is
  recorded with it (see `Hologram.DB.ModelHistory`).

  The row keeps the migration's ops, and the text of its file when the migration carries it, so what
  ran here stays readable after the file is edited or removed. Its seq is the next one, so a caller
  holding the migration lock records the order the files ran in.

  The digest is of the data model as it stands at that point in the history rather than of the
  current one, so each row pairs a position in the chain with the model shape reached there -
  which is what lets a row written under an older model be traced back to the migration that
  produced it.
  """
  @spec record_applied(%{atom => any}, DateTime.t(), String.t(), %{atom => any}) :: :ok
  def record_applied(migration, timestamp, hologram_version, post_model) do
    data_model_digest = Model.digest(post_model)

    ModelHistory.record_model(data_model_digest, post_model, hologram_version)

    statement = """
    INSERT INTO "#{Mapper.system_schema()}"."migration"
      ("version", "applied_at", "hologram_version", "source_code", "ops", "data_model_digest")
    VALUES ($1, $2, $3, $4, $5::text::jsonb, $6)
    """

    params = [
      ModelHistory.encode_version(migration.version),
      timestamp,
      hologram_version,
      Map.get(migration, :source_code),
      Serializer.serialize_for_storage!(migration.ops),
      ModelHistory.encode_digest(data_model_digest)
    ]

    {:ok, _result} = Connection.query(statement, params)

    :ok
  end

  @doc """
  Converges the indexes the given mapping derives - the primary keys' and the unique ones -
  rebuilding the ones PostgreSQL left invalid and creating the ones that are absent, and returns
  :ok. The index plan's indexes are `Hologram.DB.IndexBuilder`'s, which builds them once the node
  serves.

  Index builds are the one part of a migration that cannot ride its transaction, so they
  run after the file commits. A node dying in that window leaves the file recorded as
  applied and its index unfinished: invalid when the build had started, absent when it
  had not. Neither heals on its own - the file is no longer pending, so no later boot
  revisits it, and an invalid index still reads as present to the drift check.

  Indexes are the one object this repairs rather than reports. They carry no data, the
  model is their only author, and refusing instead would wedge every node of a fleet
  behind a state nothing can reach on its own. Everything else the drift check still
  refuses - an invalid index included, when the model does not derive it under that name
  and with that definition.

  The one state it refuses is rows repeating the key of a unique index it has to build.
  While the index is missing, nothing stops running nodes from writing them, and no build
  can succeed over them. The refusal names the table, the columns and how many keys
  repeat. Each index's rows are counted before it is built or dropped, so a refusal leaves
  that index as it was - the ones repaired before it stay repaired. A repeat written after
  the count fails the build instead, which leaves the index invalid under its name - the
  state the next boot counts and refuses the same way. Either way, the boot after the rows
  are fixed builds it.

  An invalid index is dropped and built again rather than rebuilt in place. REINDEX
  CONCURRENTLY builds a copy beside it, and a copy that fails - over repeated keys, or with
  the node killed partway - stays behind as one more invalid index the model does not
  derive. Dropped first, a node killed during the drop or the build leaves the index
  invalid under its own name, and killed in between leaves it absent, all of which the
  next boot repairs.

  Runs under the migration lock the caller holds, on that lock's own session: a concurrent
  build cannot run inside a transaction, and two nodes building the same index at the same
  moment deadlock each other. Holding the lock across it is also what tells in-progress work
  apart from abandoned work - a build registers its index invalid from the moment it starts,
  so a node able to see another's mid-flight build would read it as broken and rebuild it.

  A node that dies here strands nobody: the lock frees with its session, and the half-built
  index it leaves reads as invalid and is rebuilt by whoever takes the lock next.
  """
  @spec repair_indexes(%{module => %{atom => any}}) :: :ok
  def repair_indexes(mapping) do
    mapping
    |> invalid_derived_indexes()
    |> Enum.each(&rebuild_index!/1)

    mapping
    |> missing_indexes()
    |> Enum.each(&create_index!/1)

    :ok
  end

  @doc """
  Creates the indexes the given model derives - the primary keys' and the unique ones - that the
  connected database lacks, and returns :ok: what the boot does before the pending files apply,
  with the model the applied ones leave (see `run/3`), so a pending type change or fill meets every
  unique index it has to ask whether it makes keys repeat, rather than go through where an earlier
  apply stopped after its commit and before its index build. For a caller applying ops past the
  ones the database applied, with the model those leave, under the migration lock the caller holds,
  on that lock's own session.

  Creating only, never rebuilding, and a build that fails on rows repeating its key leaves the
  index invalid under its name rather than raise: the ops after meet it as it is, and the repair
  after them refuses it if they keep it.
  """
  @spec create_missing_indexes(%{atom => any}) :: :ok
  def create_missing_indexes(model) do
    model
    |> Mapper.derive_from_model!()
    |> missing_indexes()
    |> Enum.each(&build_index(Map.put(&1, :concurrently, true)))
  end

  @doc """
  Replaces the draft row of the connected database (see `draft_row/0`) with the given migration
  draft's ops and file text, and returns :ok, without applying any op: for a draft rewritten to
  ops that leave the database's rows as the applied ones left them, as compacting the draft does.
  The given model is the one the draft's ops leave, recorded as `apply_draft_ops!/4` records it.
  """
  @spec replace_draft_row(%{atom => any}, %{atom => any}, %{atom => any}) :: :ok
  def replace_draft_row(draft, post_model, context) do
    record_draft(draft, DateTime.utc_now(:microsecond), context.hologram_version, post_model)
  end

  @doc """
  Applies the pending migrations the project's migration modules define to the connected
  database as the current model's history.

  Idempotent, so it is safe to run ahead of boot as a release step (`bin/app eval
  "Hologram.Migrator.run()"`) - an apply that already ran leaves nothing pending, and
  the boot-time apply passes through. Same mechanism either way, nothing to configure.
  """
  @spec run() :: :ok
  def run do
    migrations = Loader.list!()
    current_model = Model.from_modules(Reflection.list_entities(), Reflection.list_roles())

    run(migrations, current_model, run_context())
  end

  @doc """
  Applies the given migrations' pending suffix to the connected database as the given
  model's history.

  First, on a database that is managed and at the running system table layout, each applied
  migration whose file changed since or is gone is logged as a warning (see
  `Hologram.Migration.HistoryCheck`). That only reads, and the boot goes on whatever it finds.

  The not-covered check runs next, before any change to the database - then the guard claims
  or verifies the database and brings its system tables to the running layout (one info
  line per step, see Hologram.DB.SchemaReconciler.upgrade_system_tables!/1), objects
  standing under names the current naming rule no longer derives are renamed (one info
  line each), and the pending files apply from the model the applied ones produce - with
  the indexes the applied files derive and the database lacks built before them, when the
  node knows every applied file. A unique one
  whose build fails on rows repeating its key is left invalid for the pending files, and
  the repair after them refuses it if they keep it - or the file that changes a type on its
  table, which rebuilds it, or fills a row repeating its key through it while it takes writes,
  refuses there. When a later op of the pending files removes the index, that file drops it
  ahead of its change instead and applies - unless the pending files also give the table a
  unique index, and a type change, fill or enum rebuild among them could change keys the
  dropped index would have been asked about (see removed_later?/4). Then, still before the
  pending files and only when the node knows every applied file, the boot finishes the key
  replacements a stopped node left behind: a replacing unique index a build left invalid is built
  again when no rows repeat its key (see rebuild_awaited_replacements/1), and each retired index
  whose replacement is built, or that no unique key over its columns needs any more, is dropped
  (see drop_retired_indexes/1). After the files, the entity types the oplog's enum still lacks
  are added to it. The index repair and the drift check come next, then the retired indexes still
  left are dropped, and then the given model is recorded (see `Hologram.DB.ModelHistory`), also
  when no file was pending.

  The context carries the guard facts (:otp_app, :env) and the :hologram_version each applied
  migration's row and the models are recorded under, and may carry :system_upgrades, steps in place
  of Hologram.DB.SchemaReconciler.system_schema_upgrades/0's (see system_schema_version/1), and
  :grant_id_page_size, how many grants a re-derivation of their ids reads at a time, both for tests
  only.
  """
  @spec run(list(%{atom => any}), %{atom => any}, %{atom => any}) :: :ok
  def run(migrations, current_model, context) do
    Connection.with_timeout(:infinity, fn ->
      run_migrations(migrations, current_model, context)
    end)
  end

  @doc """
  Returns the context the migration applier runs with in the running app: the guard facts (otp_app
  and env as strings) and the Hologram version the migrations and the models are recorded under.
  """
  @spec run_context() :: %{atom => any}
  def run_context do
    %{
      otp_app: Atom.to_string(Reflection.otp_app()),
      env: Atom.to_string(Hologram.env()),
      hologram_version: to_string(Application.spec(:hologram, :vsn))
    }
  end

  @doc """
  Runs the given function on a session of its own, opened against the database currently
  connected, and returns what it returns - the session the migration lock is taken on.

  Opened against the database currently connected rather than the configured one: they are the
  same at boot, and following the caller keeps the procedure honest wherever else the applier is
  pointed. A session of its own, because the migration lock is session-scoped and the pool would
  put the lock and the work on different connections. Stopping it releases the lock the boot
  procedure takes, which is why that procedure has no unlock statement - a node that dies
  mid-procedure frees it exactly the same way.

  The session ends for good when its connection is lost: no reconnect and no restart, so a
  statement after the loss fails or exits rather than run on a fresh connection - a new session
  holds no lock, and what the caller ran next would run unlocked. The caller is linked to the
  session, so one that runs on after such a loss traps exits. That includes a first connect that
  fails, which ends the caller's work at once rather than after a few tries: a boot fails loudly,
  for the release to start it again. And its statements run with no timeout of the server's,
  whatever the role or the database sets - an index build over a big table takes as long as it
  takes, and one cut short is left invalid, to be built again. Set by the session's first
  statement rather than as startup parameters, which a pooler may refuse, and only the ones the
  server knows: `transaction_timeout` is PostgreSQL 17's. A pooler's own limit on an idle
  transaction isn't one of them, so it has to be off or longer than the longest the transaction
  sits idle between two statements: the slowest page of an Elixir backfill, or the sort and search
  keys a fill computes for its rows.

  Its type changes, their checks and the backfills convert in UTC, with ISO dates and exact float
  text, whatever the role or the database sets (see Hologram.DB.Config.conversion_statement/0), and
  so does what the index builds on the session run. A server refusing that raises: converting by
  unknown settings can lose data.

  It also runs with the pool's keepalives and user timeout (see
  Hologram.DB.Config.keepalive_statement/0): a node that vanishes holding the migration lock or the
  boot key holds up every other node's boot or index builds until the server drops its session.
  Best effort, as for the pool: a server refusing them is warned about and the session used as it
  is.
  """
  @spec with_migration_connection((-> any)) :: any
  def with_migration_connection(fun) do
    {:ok, %{rows: [[database]]}} = Connection.query("SELECT current_database()")

    connection_opts =
      Config.connection_opts(
        backoff_type: :stop,
        database: database,
        max_restarts: 0
      )

    # TODO(#1696): Postgrex.start_link/1 again, see Hologram.DB.Protocol.
    {:ok, connection_pid} = Protocol.start_link(connection_opts)

    try do
      Connection.with_connection(connection_pid, fn ->
        {:ok, _result} =
          Connection.query("""
          SELECT set_config(name, '0', false)
          FROM pg_catalog.pg_settings
          WHERE name IN (
            'idle_in_transaction_session_timeout',
            'lock_timeout',
            'statement_timeout',
            'transaction_timeout'
          )
          """)

        {:ok, _result} = Connection.query(Config.conversion_statement(), [false])

        apply_keepalives()

        fun.()
      end)
    after
      # A session already gone exits here, which would replace what the function raised.
      catch_exit_quietly(fn -> GenServer.stop(connection_pid) end)
    end
  end

  @doc """
  Returns whether a session on the current database holds the boot key - a booting node waiting
  for the migration lock, or running the procedure under it (see @boot_lock_key in this module).
  Work beside the boot procedure that takes the migration lock asks this once it holds the lock,
  and gives it back without doing anything when it's true.
  """
  @spec boot_key_held?() :: boolean
  def boot_key_held? do
    # pg_locks lists every database's locks, and shows a bigint key's high half in classid, its low
    # half in objid and 1 in objsubid.
    statement = """
    SELECT EXISTS (
      SELECT 1 FROM pg_catalog.pg_locks
      WHERE "locktype" = 'advisory' AND "objsubid" = 1
        AND "database" = (
          SELECT "oid" FROM pg_catalog.pg_database WHERE "datname" = current_database()
        )
        AND (("classid"::bigint << 32) | "objid"::bigint) = $1
    )
    """

    {:ok, %{rows: [[held?]]}} = Connection.query(statement, [@boot_lock_key])

    held?
  end

  @doc """
  Runs the given function on a session of its own (see `with_migration_connection/1`) holding the
  boot key and then the migration lock, the way the boot procedure runs, and returns what it
  returns. Both free with the session once the function returns or raises.
  """
  @spec with_boot_lock((-> any)) :: any
  def with_boot_lock(fun) do
    with_migration_connection(fn ->
      take_boot_key()
      acquire_migration_lock()

      fun.()
    end)
  end

  @doc """
  Runs the given function under the migration lock, taken on the current session by polling (see
  @advisory_lock_key in this module) and released once the function returns or raises, and
  returns what the function returns. For work beside the boot procedure that changes the schema,
  one step at a time - each step holds the lock no longer than it takes. The given function has to
  ask boot_key_held?/0 first, and return without doing anything when it's true, so a booting node
  waits for no step that starts after it started waiting. Polls at the given interval, the boot's
  when absent.
  """
  @spec with_migration_lock((-> any), pos_integer) :: any
  def with_migration_lock(fun, poll_interval_ms \\ @migration_lock_poll_interval_ms) do
    acquire_migration_lock(poll_interval_ms)

    try do
      fun.()
    after
      # Whatever it answers or however it ends: on a session that died, the lock went with it, and
      # matching or exiting here would replace what the function raised.
      catch_exit_quietly(fn ->
        Connection.query("SELECT pg_advisory_unlock($1)", [@advisory_lock_key])
      end)
    end
  end

  # The re-read inside the transaction stays, and is not redundant with the lock: the lock
  # keeps two nodes from applying at once, and this is what tells a node that WAITED for it
  # that the file it was about to apply is already there.
  #
  # READ COMMITTED whatever the database's default: the locks only help while each statement after
  # them reads what committed before it, and a stronger level reads from the transaction's first
  # snapshot, which is older than they are.
  #
  # A file PostgreSQL stops as the victim of a deadlock runs again from its start, which is safe:
  # the file rolls back as a whole, and the other transaction in the cycle holds what the file
  # waited for, so it commits. The rerun re-reads applied_versions/0 inside its own transaction,
  # takes its table locks again, and its fills read the rows as they stand then, while the tail
  # runs only after the commit, so it runs once. Nothing in the transaction leaves state outside
  # the database for a rerun to trip over: temp tables drop on commit, lock_timeout is set
  # locally, the session's migration lock survives a rollback, and fill functions are pure.
  defp apply_migration(migration, render, later_ops, context) do
    record = fn ->
      record_applied(
        migration,
        DateTime.utc_now(:microsecond),
        context.hologram_version,
        render.post_model
      )
    end

    apply_rendered(migration, render, fn ->
      if migration.version in applied_versions() do
        :skipped
      else
        apply_transactional(render, later_ops, context, record)
      end
    end)
  end

  # Each file takes the ops of the files after it, tails included, for the look-ahead of
  # drop_removed_indexes/3.
  defp apply_migrations([], _context), do: :ok

  defp apply_migrations([{migration, render} | rest], context) do
    later_ops =
      Enum.flat_map(rest, fn {_migration, later} -> later.transactional ++ later.tail end)

    apply_migration(migration, render, later_ops, context)
    apply_migrations(rest, context)
  end

  # Runs the given function in a transaction rerun on deadlock, then the render's tail once it
  # returned :applied and committed.
  defp apply_rendered(migration, render, fun) do
    {:ok, status} =
      transaction_rerun_on_deadlock(migration, fn ->
        execute_statements(["SET TRANSACTION ISOLATION LEVEL READ COMMITTED"])
        fun.()
      end)

    if status == :applied and render.tail != [] do
      execute_tail_ops(render.tail)
    end

    :ok
  end

  # The database's schema without its retired indexes, for the comparisons with what a model
  # derives: a node that stopped before the end of a file's tail leaves one, which no model
  # derives and the drift check must not refuse. The plans of the file's own ops read the full
  # schema, since a retired index still checks writes.
  defp actual_schema do
    schema = Introspection.schema()

    tables =
      Map.new(schema.tables, fn {table, definition} ->
        indexes =
          Map.reject(definition.indexes, fn {name, _index} -> Mapper.retired_index?(name) end)

        {table, %{definition | indexes: indexes}}
      end)

    %{schema | tables: tables}
  end

  # Acquired by polling, never by queuing - see @advisory_lock_key. The work behind the lock
  # is ours to do, so there is no done-by-someone-else exit: the loop ends by winning it.
  defp acquire_migration_lock(poll_interval_ms \\ @migration_lock_poll_interval_ms) do
    unless try_migration_lock?() do
      Process.sleep(poll_interval_ms)
      acquire_migration_lock(poll_interval_ms)
    end
  end

  # A required column with no explicit backfill carries its declared default as one - the
  # renderer stamps it, which is what schema reconciliation does for the same declaration when it
  # builds a test database: the two mechanisms have to leave the same rows behind, not merely the
  # same columns. The default is the one the add's chunk leaves, which reconciliation's one diff
  # also uses when the declaration arrives in one go.
  #
  # The fill writes every row, so an invalid unique index that still checks writes, over
  # rows repeating its key, is asked about first - see drop_removed_indexes/3.
  defp apply_op(%{op: :add_column, backfill: value} = op, later_ops) do
    drop_removed_indexes(op.table, :update, later_ops)
    add_column_filled(op, value)
  end

  # The NULLs take the declared default before the column tightens over them. Only when
  # there are any: an enum value the file added can't be used, not even as the parameter of an
  # UPDATE that matches no row, and the rebuild of its type before this op, which makes it usable,
  # is skipped when there are none. The unique indexes are asked about before the fill: under
  # a unique index that stands, a fill making rows repeat a key would fail in PostgreSQL - and so
  # would one writing a row that already repeats the key of an invalid one that still checks writes.
  # The filled rows' ids are kept for their log entries, so a role that may not create temporary
  # tables can't turn a column required over rows holding nil - see FillLog.create_filled!/0.
  defp apply_op(%{op: :alter_column, fill: value} = op, later_ops) do
    if nulls?(op.table, op.column) do
      drop_removed_indexes(op.table, {:fill, op.column}, later_ops)
      Preflight.check_fill!(op)
      fill_with_companions(op, value)
    end

    execute_statements(DDL.statements(op))
  end

  # Validating the key is what meets a constant backfill's id when no row of the target holds it.
  defp apply_op(%{op: :add_foreign_key, fill_target: _target} = op, _later_ops) do
    op
    |> DDL.statements()
    |> Enum.each(&FillCheck.query_fill!(op, &1))
  end

  defp apply_op(%{op: :fill_companions} = op, _later_ops) do
    SchemaReconciler.backfill_companions!(op.columns, op.mapping)
  end

  # The rows are asked about before any is written. What they hold is read back after, as for any
  # computed fill, with their sort and search keys written in the same pass. Both tables are
  # written, the source table only in the rows that get one or whose link keeps a time - see
  # drop_removed_indexes/3.
  defp apply_op(%{op: :create_rows} = op, later_ops) do
    before_insert = &drop_removed_indexes(op.entry.table, {:insert, op, &1}, later_ops)
    before_link = &drop_removed_indexes(op.table, {:link, op.column, &1}, later_ops)

    if RowCreate.run!(op, before_insert: before_insert, before_link: before_link) > 0 do
      FillCheck.create_filled_ids!()
      RowCreate.keep_filled_ids!()

      Enum.each(op.columns, &FillCheck.check!(&1, on_page: fill_companions_writer(&1)))

      FillCheck.drop_filled_ids!()
      RowCreate.drop_created!()
    end
  end

  # An Elixir fn has no SQL, so it can't be asked about beforehand: what it writes meets the
  # column's indexes page by page, and the rules are read back after, as for any computed fill.
  defp apply_op(%{op: :fill_column, function: _function, nulls_only: true} = op, later_ops) do
    if nulls?(op.table, op.column) do
      drop_removed_indexes(op.table, {:fill, op.column}, later_ops)
      FillCheck.create_filled_ids!()

      count = RowFill.run!(op)

      check_filled!(op)
      FillCheck.check!(op, on_page: fill_companions_writer(op))
      FillLog.keep_filled_ids!(op.fill_number)
      FillCheck.drop_filled_ids!()
      log_row_fill(op, count)
    end
  end

  defp apply_op(%{op: :fill_column, function: _function} = op, later_ops) do
    drop_removed_indexes(op.table, :update, later_ops)

    count = RowFill.run!(op)

    if op.required, do: check_filled!(op)

    FillCheck.check!(op)
    log_row_fill(op, count)
  end

  # Only the rows holding nil take the expression, so the ones that already hold a value keep it,
  # and only the filled rows' keys and rules are asked about. With no row holding nil there's
  # nothing to fill, and an enum value the file added can't be used, since the rebuild of its type
  # before this op is skipped then.
  defp apply_op(%{op: :fill_column, nulls_only: true} = op, later_ops) do
    if nulls?(op.table, op.column) do
      drop_removed_indexes(op.table, {:fill, op.column}, later_ops)
      FillCheck.check_bytes!(op)
      Preflight.check_computed_fill!(op)
      FillCheck.fill_nulls!(op)
      check_filled!(op)
      FillCheck.check!(op, on_page: fill_companions_writer(op))
      FillLog.keep_filled_ids!(op.fill_number)
      FillCheck.drop_filled_ids!()
    end
  end

  # A fill of every row writes through every index taking writes - see drop_removed_indexes/3. The
  # tightening after it needs to know no row was left NULL, and a declared default doesn't step
  # in: the expression said what each row holds.
  defp apply_op(%{op: :fill_column} = op, later_ops) do
    drop_removed_indexes(op.table, :update, later_ops)

    FillCheck.fill!(op)

    if op.required, do: check_filled!(op)

    FillCheck.check!(op)
  end

  # A type change asks about the unique indexes standing over its column right before it
  # applies: two values can convert to one, and the names a file's earlier ops leave behind
  # are the ones the database holds at this point. A tightening carrying a fill keeps its
  # type, so the clause above has no cast to ask about. It drops the plan's indexes over a column
  # cast to text then too.
  #
  # The change rebuilds every index on the table, so an invalid unique one over rows that
  # already repeat its key is asked about first - the cast's own check would blame the cast
  # for the repeats. One a later op removes is dropped here instead, which also keeps it out
  # of the cast's check.
  defp apply_op(%{op: :alter_column} = op, later_ops) do
    if op.before.type != op.after.type do
      drop_removed_indexes(op.table, {:rewrite, [op.column]}, later_ops)
    end

    Preflight.check_cast!(op)
    drop_plan_indexes_cast_to_text(op)

    execute_statements(DDL.statements(op))
  end

  # A rebuild making an added enum value usable for a fill of the rows holding NULL in a column does
  # nothing when no row does: the fill after it doesn't run then either, and the rewrite would be
  # for nothing - see Hologram.DB.EnumRebuild.
  defp apply_op(%{op: :rebuild_enum_type, nulls_in: {table, column}} = op, later_ops) do
    if nulls?(table, column) do
      op
      |> Map.delete(:nulls_in)
      |> apply_op(later_ops)
    end
  end

  # Converting each column to the rebuilt type rewrites its table, which rebuilds every index
  # on it - see the alter_column clause above. Without a remap every row keeps its label, so no key
  # of a retired index can come to repeat, and the index stands - see drop_retired_indexes_ahead/3.
  defp apply_op(%{op: :rebuild_enum_type} = op, later_ops) do
    drop_ahead =
      if Map.get(op, :remap, []) == [],
        do: &drop_unbuilt_indexes_ahead/3,
        else: &drop_removed_indexes/3

    op.columns
    |> Enum.group_by(fn {table, _column} -> table end, fn {_table, column} -> column end)
    |> Enum.sort()
    |> Enum.each(fn {table, columns} ->
      drop_ahead.(table, {:rewrite, columns}, later_ops)
    end)

    execute_statements(DDL.statements(op))
  end

  # A rename or a drop of an index skips one that is not there: an earlier op of this boot's
  # pending files may have dropped it ahead of its change - see drop_removed_indexes/3. On a
  # history this node fully knows nothing else leaves it missing, since the indexes the
  # applied files derive were created before the pending files (create_applied_indexes/4).
  #
  # Every caller of apply_pending/3 gets the skip, on purpose - the applier on a history it
  # does not fully know and the shadow verifier's replay included, neither of which drops an
  # index early. A missing index is the one state the boot repairs rather than reports, and a
  # skipped op cannot hide a wrong result: the repair builds what the model derives and is
  # missing, and the drift check and the shadow verifier compare the schema the files leave
  # with the model's.
  #
  # A drop of a unique index on a table that existed before the file also takes the retired
  # indexes over the same columns on its table, which a node that stopped before the end of a
  # replacement's tail left (see drop_retired_indexes/1). The boot keeps one through the pending
  # files while its replacement can't be built, and a file that drops the key's index ends the key,
  # so kept it would check the file's later writes under rules nothing declares any more, and
  # refuse them on every boot. The renderer names the table and columns on the op, since the
  # dropped index may be gone by then - dropped ahead of a change, or never built on a history
  # this node does not fully know - and the file holds the table from its start (TableLock). A key
  # the same file declares again over those columns has its new index built at the end of the
  # file's transaction, and one a later file declares as any new key.
  defp apply_op(%{op: :drop_index} = op, _later_ops) do
    op
    |> Map.put(:if_exists, true)
    |> Map.drop([:columns, :table])
    |> DDL.statements()
    |> execute_statements()

    op
    |> retired_predecessors()
    |> Enum.each(fn index ->
      execute_statements(DDL.statements(%{op: :drop_index, index: index}))

      Logger.info(
        ~s(Hologram: dropping retired unique index "#{index}" on table "#{op.table}" - a ) <>
          "migration op drops the key it kept enforced"
      )
    end)
  end

  defp apply_op(%{op: :rename_index} = op, _later_ops) do
    op
    |> Map.put(:if_exists, true)
    |> DDL.statements()
    |> execute_statements()
  end

  # Decided by the catalog right before it applies. An index the boot dropped ahead of its change
  # (see drop_removed_indexes/3) has nothing to retire. An invalid one is dropped as before: it is
  # the leftover of a deploy that stopped partway, so the key was not properly enforced anyway, and
  # kept it would check the file's later writes against rows it never validated. A valid one takes
  # its retired name - see retire_index/1.
  defp apply_op(%{op: :retire_index} = op, _later_ops) do
    cond do
      count_result(DDL.built_index_check_statement(op.index)) > 0 ->
        retire_index(op)

      count_result(DDL.invalid_index_check_statement(op.index)) > 0 ->
        execute_statements(DDL.statements(%{op: :drop_index, index: op.index}))

      true ->
        :ok
    end
  end

  # A grant's id is derived from its labels, so the grants a rename relabeled take the ids their
  # new labels derive - the id the browser and the server's batches look a grant up by. Grants
  # repeating one another's four identity columns would derive one id, so they are refused
  # first, by name.
  defp apply_op(%{op: :rederive_grant_ids} = op, _later_ops) do
    Preflight.check_grant_repeats!(op)
    rederive_grant_ids(op, @nil_uuid)
  end

  defp apply_op(op, _later_ops), do: execute_statements(DDL.statements(op))

  # Each op is checked right before it applies, against the database the ops before it
  # left: a check read once for the whole file would look for a renamed attribute or entity
  # under its new name in a database that still has the old one. A refusal takes back the
  # ops before it with the transaction.
  defp apply_ops([], _later_ops), do: :ok

  defp apply_ops([op | rest], later_ops) do
    Preflight.check!(op)
    apply_op(op, rest ++ later_ops)
    apply_ops(rest, later_ops)
  end

  # Added nullable, filled, then tightened - the value never travels in the DDL, and the
  # rows that predate the column receive it.
  defp add_column_filled(op, encoded_value) do
    nullable_definition = %{op.definition | null: true}

    execute_statements(DDL.statements(%{op | definition: nullable_definition}))
    fill_column(op.table, op.column, encoded_value)

    if not op.definition.null do
      tighten_op = %{
        op: :alter_column,
        table: op.table,
        column: op.column,
        before: nullable_definition,
        after: op.definition
      }

      execute_statements(DDL.statements(tighten_op))
    end
  end

  # Of every file's model, so a type one file creates and a later one renames or deletes is among
  # them, and of the model before the first, which the entries of what that file removes name.
  defp add_oplog_entity_types(pre_model, renders) do
    [pre_model | Enum.map(renders, & &1.post_model)]
    |> Enum.flat_map(fn model ->
      model
      |> Mapper.derive_from_model!()
      |> Map.keys()
    end)
    |> Enum.uniq()
    |> SchemaReconciler.add_oplog_entity_types()
  end

  # The ops after each one - the rest of the file, its tail, then the later files - are what
  # drop_removed_indexes/3 looks ahead through. The given function writes the record of what applied.
  defp apply_transactional(render, later_ops, context, record) do
    page_size = Map.get(context, :grant_id_page_size, @grant_id_page_size)
    mapping = Mapper.derive_from_model!(render.post_model)

    lock_tables!(render, mapping)

    # What the file removes is logged before its ops run, since this is the one point where every
    # value it removes is still there, under the names of the model before it, which the entries
    # name. That model is recorded only then: a file removing nothing names it nowhere, and a fresh
    # database would otherwise record the empty model.
    if render.removals != [] do
      pre_digest = Model.digest(render.pre_model)

      ModelHistory.record_model(pre_digest, render.pre_model, context.hologram_version)

      RemovalLog.log!(render.removals, Mapper.derive_from_model!(render.pre_model), pre_digest)
    end

    render.transactional
    |> Enum.map(&put_grant_id_page_size(&1, page_size))
    |> Enum.map(&put_retarget_path(&1, render.path))
    |> apply_ops(render.tail ++ later_ops)

    # A companion this file adds is filled AFTER every op has applied, not at its own add:
    # the diff applies add_column before alter_column, so a source column being cast to
    # text in the same file still holds its old type when its companion lands. The renderer
    # names the added columns as the file leaves them, so a rename after the add is followed.
    # It writes only the rows whose source holds a value. A companion comes with a text
    # attribute, so its source either arrives with this file, holding values only when an add
    # filled them or a create made the rows, or turns text with a type change - all of which
    # asked about the invalid unique indexes on the table already, against these same rows (see
    # apply_op/2).
    SchemaReconciler.backfill_companions!(render.added_columns, mapping)

    # The tail's checks run here, against the schema the statements above just produced and
    # before anything commits: a file whose index cannot be built does not apply at all,
    # rather than committing and failing afterwards. They read the schema after every op,
    # companions filled, so a column this file adds and fills is counted like any other - a
    # check against an absent column answers zero, which a backfilled unique column must not
    # get.
    Preflight.run!(render.tail, Introspection.schema(), mapping)

    # The model's row goes in under the locks of the file's DDL, unlike the reconciler's: no node
    # writes under the model of a pending file, since a node records its model before it serves, so
    # no writer holds the row.
    record.()

    # The log names a row's type and fields by the model the file leaves, so the entries of the rows
    # this file filled and made, and of the pairs its widenings made, are read from them here, once
    # every op has run. They name that model by its ID, so they come after the record of it. The
    # fills' go first: they leave the rows the creates made to their create entries, which RowCreate
    # tells until its log! ends.
    post_digest = Model.digest(render.post_model)

    FillLog.log!(render.filled, render.widened, mapping, post_digest)
    RowCreate.log!(render.created_rows, mapping, post_digest)

    :applied
  end

  # A database holding an object under a name the current naming rule no longer derives - one
  # a release that changed the rule left behind - can't be fixed by a migration: replay derives
  # both sides with the current rule, so there is no difference for a file to express. The
  # boot renames it instead, in one transaction and ahead of the pending migrations, whose
  # ops name objects by the current rule and would otherwise fail on the old name. The
  # diff is against what the applied migrations derive, and only its renames apply: anything
  # else it finds is the pending files' to change, the index repair's to rebuild, or the drift
  # check's to refuse.
  #
  # Only a node whose chain holds every applied version heals (see known_history?/2). One that
  # lacks some is most often an older release booting after a newer one migrated the database,
  # which the drift check refuses, so renaming the newer release's objects back would gain
  # nothing. The plan's indexes are Hologram.DB.IndexBuilder's to rename, once the node serves. An
  # older release that differs only by its naming rule does rename back, which is what it needs to
  # boot once the newer nodes are stopped. Old and new nodes running against one database at once
  # is a separate matter, not supported yet (#1627).
  defp apply_renames(pre_model) do
    expected =
      pre_model
      |> Mapper.derive_from_model!()
      |> Schema.from_mapping()

    actual = actual_schema()

    # No aside: a replaced enum type moved aside here would be committed with nothing after it.
    renames =
      actual
      |> Schema.diff(expected, aside: false)
      |> Enum.filter(&(&1.op in @rename_ops))

    if renames != [] do
      {:ok, _result} =
        Connection.transaction(fn ->
          # Every table the renames change, before the first of them, whose own locks a further one
          # would be waited for under.
          renames
          |> TableLock.plan(actual)
          |> TableLock.lock!()

          Enum.each(renames, &execute_statements(DDL.statements(&1)))
        end)

      Enum.each(renames, &log_rename/1)
    end

    :ok
  end

  # A unique_violation is rows repeating the key. A key a running node repeats while the build
  # runs is the same refusal: a count before the build sees only the rows written by then.
  defp build_index(op) do
    [statement] = DDL.statements(op)

    case Connection.query(statement) do
      {:ok, _result} ->
        :ok

      {:error, %Postgrex.Error{postgres: %{code: :unique_violation}} = error} ->
        {:repeated_keys, error}

      {:error, error} ->
        raise error
    end
  end

  # Counted again for the refusal, which names how many keys repeat. Rows fixed between the
  # failed build and the count leave nothing to name, so the build's own error stands.
  defp build_index!(op) do
    with {:repeated_keys, error} <- build_index(op) do
      Preflight.check_unique_index!(op)
      raise error
    end
  end

  defp catch_exit_quietly(fun) do
    fun.()
  catch
    :exit, _reason -> :ok
  end

  defp changed_file_message({:edited, version, path}, row) do
    "migration #{version} (#{path}) no longer matches what this database ran on " <>
      "#{DateTime.to_date(row.applied_at)} - restore the file as it was then, and make the " <>
      "change in a new migration"
  end

  defp changed_file_message({:missing, version, _path}, row) do
    "migration #{version}, which this database ran on #{DateTime.to_date(row.applied_at)}, has " <>
      "no file in this release - if it was deleted, restore it as it was then, and make the " <>
      "change in a new migration"
  end

  defp changes_phrase([_one]), do: "change has"

  defp changes_phrase(_differing), do: "changes have"

  defp check_marker!(context) do
    marker = SchemaReconciler.existing_marker()

    cond do
      marker == nil ->
        raise_not_managed!()

      marker.otp_app != context.otp_app ->
        raise "the configured database belongs to app \"#{marker.otp_app}\" - " <>
                "the current app is \"#{context.otp_app}\" - " <>
                "point the config at the right database"

      marker.env != context.env ->
        raise "the configured database belongs to the \"#{marker.env}\" env - " <>
                "the current env is \"#{context.env}\" - " <>
                "the config points at another env's database"

      # A layout from a newer Hologram is refused before anything asks to rebuild it.
      marker.managed_by == "reconciliation" and context.env == "dev" ->
        SchemaReconciler.check_system_schema_version!(marker, context)
        :rebuild_needed

      marker.managed_by == "reconciliation" ->
        raise_reconciliation_managed!()

      marker.managed_by != @managed_by ->
        raise "the configured database is managed by #{marker.managed_by} - " <>
                "the migration applier never touches it"

      true ->
        SchemaReconciler.check_system_schema_version!(marker, context)
        :managed
    end
  end

  defp check_unique_keys!(%{unique: true} = op), do: Preflight.check_unique_index!(op)

  defp check_unique_keys!(_op), do: :ok

  # The one path that builds the system tables, at the running layout. A database already claimed
  # goes through check_marker!/1 above, which refuses a newer layout, and the upgrade steps carry
  # an older one forward (see Hologram.DB.SchemaReconciler.system_schema_upgrades/0).
  defp claim(context) do
    SchemaReconciler.check_encoding!()

    {:ok, _result} = Connection.query(~s(CREATE SCHEMA "#{Mapper.system_schema()}"))
    {:ok, _result} = Connection.query(~s(CREATE SCHEMA "#{Mapper.data_schema()}"))

    SchemaReconciler.create_system_tables()

    SchemaReconciler.write_marker(%{
      otp_app: context.otp_app,
      env: context.env,
      managed_by: @managed_by,
      system_schema_version: SchemaReconciler.system_schema_version(context)
    })

    :claimed
  end

  defp companion_key(:search_key, value), do: SortKey.search_key(value)

  defp companion_key(:sort_key, value), do: SortKey.compute(value)

  defp count_result(statement) do
    {:ok, %{rows: [[count]]}} = Connection.query(statement)

    count
  end

  defp nulls?(table, column) do
    statement = DDL.null_exists_statement(table, column)
    {:ok, %{rows: [[nulls?]]}} = Connection.query(statement)

    nulls?
  end

  # A file builds some of its indexes after it commits, so a node that stopped in between
  # leaves the file recorded as applied and its index absent. A pending type change or fill
  # asks the unique indexes standing over its column whether it makes keys repeat, and an
  # absent one is not asked: the change would go through, and the repair after the files
  # would refuse over keys the change itself made repeat - two values a cast turned into one
  # included, which nothing tells apart again. So the indexes the applied files derive are
  # created first, and the pending changes meet every index they have to ask. A pending
  # rename or drop of one does not need it there, since it skips an index that is missing (see
  # apply_op/2), so for a pending drop this is a build the file takes back at once - the
  # price of a crash in that window being followed by a release that drops that very index.
  #
  # Creating only, never rebuilding: an invalid index holds its name, so the pending files
  # meet it as it is, and the repair after the files rebuilds whatever survives them.
  # Rebuilding it here would refuse rows repeating its key on every boot, even for a release
  # whose pending file drops that index.
  #
  # For the same reason a build that fails on such rows is not refused here. It leaves the
  # index invalid under its name, where the pending changes find it. A pending file that
  # drops the index, or the table it stands on, takes it away, and the boot gets through.
  # One that keeps it leaves it to the repair after the files, which refuses it there, with
  # the pending files applied. A pending type change on its table rebuilds every index there,
  # this one included, and a pending fill that writes a repeated row through one that takes
  # writes fails on it, so either refuses at its file instead - unless the ops after it take
  # the index away, which is then dropped ahead of the change (see drop_removed_indexes/3).
  # No count first: the failed build is what leaves the index for those changes to meet, so
  # it runs either way.
  #
  # With nothing pending the applied files derive the current model, so the repair after
  # them does the same work. On a history this node does not fully know, what the applied
  # files derive is not what the database holds - see apply_renames/1.
  defp create_applied_indexes(migrations, applied, pending, pre_model) do
    if pending != [] and known_history?(migrations, applied) do
      create_missing_indexes(pre_model)
    end

    :ok
  end

  # Counted before the build, so a refusal leaves nothing behind - a failed build would leave
  # the index invalid under its name.
  defp create_index!(op) do
    check_unique_keys!(op)
    build_index!(Map.put(op, :concurrently, true))
  end

  defp describe_non_plain_reason(:collation), do: "a collation other than its column's"

  defp describe_non_plain_reason(:constraint), do: "an owning constraint"

  defp describe_non_plain_reason(:expression), do: "an expression"

  defp describe_non_plain_reason(:include), do: "INCLUDE columns"

  defp describe_non_plain_reason(:method), do: "an access method other than btree"

  defp describe_non_plain_reason(:operator_class), do: "a non-default operator class"

  defp describe_non_plain_reason(:predicate), do: "a predicate"

  defp describe_non_plain_reason(:sort_order), do: "a non-default sort order"

  # Everything the term carries, so the count can never come out empty while the terms
  # differ. The user entity type names no module of its own - it is a fact about one - so it
  # reads as itself rather than as the type it points at, which is covered on its own.
  defp differing_changes(replayed, current) do
    entity_names =
      replayed.entity_types
      |> Map.keys()
      |> Enum.concat(Map.keys(current.entity_types))
      |> Enum.uniq()
      |> Enum.filter(&(replayed.entity_types[&1] != current.entity_types[&1]))

    role_names =
      replayed.roles
      |> Keyword.keys()
      |> Enum.concat(Keyword.keys(current.roles))
      |> Enum.uniq()
      |> Enum.filter(&(replayed.roles[&1] != current.roles[&1]))

    user_entity_type =
      if replayed.user_entity_type == current.user_entity_type,
        do: [],
        else: ["the user entity type"]

    entity_names
    |> Enum.concat(role_names)
    |> Enum.map(&inspect/1)
    |> Enum.sort()
    |> Enum.concat(user_entity_type)
  end

  # A column cast to text keeps its indexes - PostgreSQL rebuilds them over the raw text, which no
  # plan index holds: a btree entry is capped near 2.7 kB, so a longer value would fail its write
  # until the builder dropped the index. Dropped here instead, in the file's transaction, whose
  # cast locks the table anyway, and the builder builds the plan's index over the sort key once the
  # node serves.
  defp drop_plan_indexes_cast_to_text(
         %{before: %{type: before_type}, after: %{type: "text"}} = op
       )
       when before_type != "text" do
    actual = Introspection.schema()
    owned_names = IndexPlan.owned_index_names(actual)

    for {name, index} <- Enum.sort(actual.tables[op.table].indexes),
        MapSet.member?(owned_names, name),
        op.column in index.columns do
      execute_statements(DDL.statements(%{op: :drop_index, index: name}))
    end

    :ok
  end

  defp drop_plan_indexes_cast_to_text(_op), do: :ok

  # What differs between the database and what the given mapping derives, leaving out the index
  # plan's indexes (see check_drift!/1).
  defp drift_ops(mapping) do
    actual = actual_schema()
    plan_names = IndexPlan.owned_index_names(actual)

    # No aside: a replaced enum type moved aside would be described under a name nobody chose.
    actual
    |> Schema.diff(Schema.from_mapping(mapping), aside: false)
    |> Enum.reject(&(&1.op == :drop_index and MapSet.member?(plan_names, &1.index)))
  end

  # A concurrent build that failed partway leaves the index in the catalog flagged
  # invalid: it holds the name and serves no query. A file's tail runs only when the file
  # applies, so the one it meets stood under the name before - the index of a deploy that
  # crashed after its commit is the repair's to rebuild, since the file is no longer pending.
  # Dropped concurrently, as it was built - see rebuild_index!/1.
  defp drop_invalid_index(index) do
    if count_result(DDL.invalid_index_check_statement(index)) > 0 do
      execute_statements(DDL.statements(%{op: :drop_index, index: index, concurrently: true}))
    end
  end

  # A type change rebuilds every index on its table, and a fill writes through every index
  # that takes writes, so either fails on an invalid unique index over rows repeating its key -
  # the one the build before the pending files leaves over such rows (create_applied_indexes/4),
  # or a tail's build that a running node's write failed. Making rows fails on one that takes
  # writes when a new row repeats its key. When the index stays, the change is
  # refused, naming the rows (Preflight.check_invalid_unique_indexes!/3). When an op after
  # this one takes the index away (removed_later?/4), the rows are about to stop mattering,
  # so the index is dropped here and the change goes on.
  #
  # Dropped inside the file's transaction: a refusal later in the file takes the drop back,
  # and a node stopping after the commit leaves the index absent under an applied file, which
  # the next boot builds again before its pending files - invalid over the same rows, taking
  # no writes - and meets the same way. A plain drop, which needs the lock that keeps reads
  # out until the commit: the file holds it from its start on every table asked about here, a
  # create's target included while an invalid or retired unique index stands on it (see
  # lock_tables!/2).
  #
  # Logged as it runs, like any step of a file, so a refusal later in the file follows a line
  # about a drop the transaction took back.
  #
  # The op that removes the index names one that is gone by then - see the apply_op/2 clause
  # for :drop_index and :rename_index.
  defp drop_removed_indexes(table, change, later_ops) do
    drop_retired_indexes_ahead(table, change, later_ops)
    drop_unbuilt_indexes_ahead(table, change, later_ops)
  end

  defp drop_unbuilt_indexes_ahead(table, change, later_ops) do
    removable? = fn index, covered? -> removed_later?(index, table, covered?, later_ops) end

    table
    |> Preflight.check_invalid_unique_indexes!(change, removable?)
    |> Enum.each(fn index ->
      execute_statements(DDL.statements(%{op: :drop_index, index: index}))

      Logger.info(
        ~s(Hologram: dropping unbuilt unique index "#{index}" on table "#{table}" ahead of a ) <>
          "change it would fail - a later migration op removes it"
      )
    end)
  end

  # A retired index left on the table by a node that stopped (see drop_retired_indexes/1) checks
  # a write under the key's old rules, and refuses one the rows can't pass on every boot when its
  # replacement couldn't be built before the files - though a later op deletes the key, which drops
  # the retired index with it (see the apply_op/2 clause for :drop_index). So it goes ahead of the
  # write, as that op would drop it. A key a node that never stopped retired is enforced by then
  # only under its new rules, so the write isn't checked by anything the rows would lack.
  #
  # Only when the write could make its keys repeat, though: each file commits on its own, so a
  # later file that refuses leaves the drop committed, and the old rules unenforced while running
  # nodes still write by them. A write that leaves the key's columns alone and creates no rows
  # can't be refused by it, so it stands, to go with the key.
  #
  # A plain drop inside the file's transaction, like the drops in drop_removed_indexes/3: the file
  # holds the lock from its start on a table a retired index stands on (see TableLock.plan/3).
  defp drop_retired_indexes_ahead(table, change, later_ops) do
    for %{index: index, columns: columns} <- retired_indexes_on(table),
        Preflight.writes_key?(change, columns),
        key_dropped_later?(index, table, columns, later_ops) do
      execute_statements(DDL.statements(%{op: :drop_index, index: index}))

      Logger.info(
        ~s(Hologram: dropping retired unique index "#{index}" on table "#{table}" ahead of a ) <>
          "change it would check - a later migration op drops its key"
      )
    end
  end

  # Only names are read first: a retired index stands only on a node that stopped.
  defp retired_indexes_on(table) do
    statement = """
    SELECT "indexname" FROM pg_catalog.pg_indexes
    WHERE "schemaname" = $1 AND "tablename" = $2 AND "indexname" LIKE '%$old_uidx%'
    """

    {:ok, %{rows: rows}} = Connection.query(statement, [Mapper.data_schema(), table])

    case Enum.filter(rows, fn [index] -> Mapper.retired_index?(index) end) do
      [] ->
        []

      retired ->
        indexes = Introspection.schema().tables[table].indexes

        for [index] <- retired, is_list(indexes[index].columns) do
          %{index: index, columns: indexes[index].columns}
        end
    end
  end

  # Whether an op after this one drops the unique key over the columns: a key's drop carries its
  # table and columns, as the renderer stamps them, or the table or one of the columns goes. Or a
  # later file replaces the key again, retiring its index on the same table over the same columns -
  # under the same name or not, since renames and a file's numbering (see
  # Mapper.retired_index_name/2) change it - and the boot drops a leftover over the columns of a
  # built replacement. The table and columns are followed through renames, the name needn't be: no
  # op renames a retired index. A retirement over other columns, or a drop of the name over them,
  # is another key's - a column renamed since - and leaves this one alone.
  #
  # A drop of the name over the key's columns the walk meets first, with no retirement before it,
  # is the tail of the file that retired the index - this one, since a later file's comes after its
  # own retirement. That index is no leftover: it enforces the key until the tail builds the new
  # index, whatever a later file does to the key.
  defp key_dropped_later?(index, table, columns, later_ops) do
    initial = %{index: index, table: table, columns: MapSet.new(columns)}

    Enum.reduce_while(later_ops, initial, fn op, walked ->
      case follow_key(op, walked) do
        :dropped -> {:halt, true}
        :kept -> {:halt, false}
        walked -> {:cont, walked}
      end
    end) == true
  end

  defp follow_key(%{op: :retire_index, table: table} = op, %{table: table} = walked) do
    if MapSet.new(op.key_columns) == walked.columns, do: :dropped, else: walked
  end

  defp follow_key(
         %{op: :drop_index, index: index, table: table} = op,
         %{
           index: index,
           table: table
         } = walked
       )
       when is_map_key(op, :key_columns) do
    if MapSet.new(op.key_columns) == walked.columns, do: :kept, else: walked
  end

  defp follow_key(%{op: :drop_index, table: table, columns: columns}, %{table: table} = walked)
       when is_list(columns) do
    if MapSet.new(columns) == walked.columns, do: :dropped, else: walked
  end

  defp follow_key(%{op: :drop_column, table: table, column: column}, %{table: table} = walked) do
    if MapSet.member?(walked.columns, column), do: :dropped, else: walked
  end

  defp follow_key(%{op: :drop_table, table: table}, %{table: table}), do: :dropped

  defp follow_key(%{op: :rename_column, table: table} = op, %{table: table} = walked) do
    if MapSet.member?(walked.columns, op.from) do
      columns = MapSet.delete(walked.columns, op.from)

      %{walked | columns: MapSet.put(columns, op.to)}
    else
      walked
    end
  end

  defp follow_key(%{op: :rename_table, from: table, to: to}, %{table: table} = walked) do
    %{walked | table: to}
  end

  defp follow_key(_op, walked), do: walked

  @doc """
  Finishes the key replacements a stopped node left behind, before pending ops apply on the given
  model: a replacing unique index a build left invalid is built again when no rows repeat its key
  (see rebuild_awaited_replacements/1), then each retired index whose replacement is built, or
  that no unique key over its columns needs any more, is dropped (see drop_retired_indexes/1). The
  pending writes then meet only the key's current rules. Run under the migration lock.
  """
  @spec recover_replacements(%{atom => any}) :: :ok
  def recover_replacements(pre_model) do
    pre_mapping = Mapper.derive_from_model!(pre_model)

    rebuild_awaited_replacements(pre_mapping)
    drop_retired_indexes(pre_mapping)
  end

  @doc """
  Drops the retired unique indexes the given mapping's indexes replace, and returns :ok.

  A node that stopped before the end of a file's tail leaves the index the file retired (see
  `Hologram.DB.Mapper.retired_index_name/2`), still refusing repeats under the key's old rules. It
  goes once the index replacing it is built: a unique index the mapping derives over the same
  columns stands valid on its table, with the definition the mapping gives it. So does one the
  mapping no longer replaces with any unique index over those columns, which nothing needs kept.
  One whose replacement is absent, invalid or defined otherwise stays - until the repair builds it,
  or for the drift check to report. A repair or drift check refusing leaves the key enforced under
  the old rules, rather than not at all, so the boot drops leftovers after both, and so does the
  dev database's repair (see `Hologram.Migrator.Dev`).

  Dropped concurrently, like the tail's own drop, so a node stopping partway leaves it invalid
  under its name, which the next boot drops the same way. Runs under the migration lock the caller
  holds, on that lock's own session, as `repair_indexes/1` does.
  """
  @spec drop_retired_indexes(%{module => %{atom => any}}) :: :ok
  def drop_retired_indexes(mapping) do
    case retired_indexes() do
      [] -> :ok
      retired -> drop_retired_indexes(retired, mapping)
    end
  end

  defp drop_retired_indexes(retired, mapping) do
    derived = Schema.from_mapping(mapping).tables
    actual = actual_schema().tables
    invalid = MapSet.new(invalid_indexes())

    Enum.each(retired, fn %{index: index, table: table, columns: columns} ->
      replacing =
        for {name, %{unique: true} = definition} <- get_in(derived, [table, :indexes]) || %{},
            MapSet.new(definition.columns) == MapSet.new(columns),
            do: {name, definition}

      cond do
        replacing == [] ->
          drop_retired_index(index, table, "no unique key over its columns needs it")

        Enum.any?(replacing, fn {name, definition} ->
          get_in(actual, [table, :indexes, name]) == definition and
              not MapSet.member?(invalid, name)
        end) ->
          drop_retired_index(index, table, "the index replacing it is built")

        true ->
          :ok
      end
    end)
  end

  defp drop_retired_index(index, table, reason) do
    Logger.info(
      ~s(Hologram: dropping retired unique index "#{index}" on table "#{table}" - #{reason})
    )

    %{op: :drop_index, index: index, concurrently: true, if_exists: true}
    |> DDL.statements()
    |> execute_statements()
  end

  # The data schema's retired indexes, valid or not, with their tables and columns.
  defp retired_indexes do
    for {table, definition} <- Introspection.schema().tables,
        {index, %{columns: columns}} <- definition.indexes,
        Mapper.retired_index?(index) do
      %{index: index, table: table, columns: columns}
    end
  end

  # A replacement a build left invalid, beside the retired index it was to replace: kept as it is,
  # the retired index would check the pending files' writes under the key's old rules, and refuse
  # a fill the new rules allow on every boot, since the repair that builds the replacement runs
  # only after the files. So it is built again first, and the retired index then goes before the
  # files (drop_retired_indexes/1).
  #
  # Only over rows that repeat no key of it, counted first. Over repeats it is left invalid, and
  # the retired index keeps the key enforced under the old rules, for the repair after the files
  # to refuse - a pending file may be what fixes the rows. A repeat written between the count and
  # the build fails the build the same way, leaving the replacement invalid under its name.
  defp rebuild_awaited_replacements(mapping) do
    case retired_indexes() do
      [] -> :ok
      retired -> rebuild_awaited_replacements(retired, mapping)
    end
  end

  defp rebuild_awaited_replacements(retired, mapping) do
    retired_keys = MapSet.new(retired, &{&1.table, MapSet.new(&1.columns)})

    mapping
    |> invalid_derived_indexes()
    |> Enum.filter(fn op ->
      op.unique and MapSet.member?(retired_keys, {op.table, MapSet.new(op.columns)})
    end)
    |> Enum.each(fn op ->
      if Preflight.duplicate_key_count(op) == 0 do
        execute_statements(
          DDL.statements(%{op: :drop_index, index: op.index, concurrently: true})
        )

        build_index(Map.put(op, :concurrently, true))
      end
    end)
  end

  # A leftover under the retired name, over the key's columns on its table, is the key's own, which
  # a node that stopped left (see drop_retired_indexes/1): it gives way to the index retiring now.
  # A leftover of another key holds the name only while that key's new index is yet to be built -
  # a table or a column renamed since, whose name a new one took. Neither index can go, since each
  # is all that enforces its key, so the file refuses until the leftover goes: on a boot that knows
  # the history, once that key's new index is built, which the boot does before the files when no
  # rows repeat its key.
  defp retire_index(op) do
    tables = Introspection.schema().tables

    holder = index_table(op.retired)
    held_columns = get_in(tables, [holder, :indexes, op.retired, :columns])
    columns = tables[op.table].indexes[op.index].columns

    cond do
      holder == nil ->
        execute_statements(DDL.statements(op))

      holder == op.table and is_list(held_columns) and
          MapSet.new(held_columns) == MapSet.new(columns) ->
        execute_statements(DDL.statements(%{op: :drop_index, index: op.retired}))
        execute_statements(DDL.statements(op))

      true ->
        raise ~s(cannot replace the unique index "#{op.index}" on table "#{op.table}" - ) <>
                ~s(the name it would keep enforcing under, "#{op.retired}", is held by an index ) <>
                ~s(on table "#{holder}"#{over_columns(held_columns)} that a deploy that stopped ) <>
                "partway left enforcing another unique key until its new index is built - " <>
                "fix any rows that repeat that key, then boot again"
    end
  end

  defp over_columns(columns) when is_list(columns),
    do: " over (" <> Enum.map_join(columns, ", ", &~s("#{&1}")) <> ")"

  defp over_columns(_columns), do: ""

  # The retired indexes on the dropped key's table, over the same columns.
  defp retired_predecessors(%{table: table, columns: columns}) do
    for retired <- retired_indexes(),
        retired.table == table,
        is_list(retired.columns),
        MapSet.new(retired.columns) == MapSet.new(columns),
        do: retired.index
  end

  defp retired_predecessors(_op), do: []

  defp index_table(index) do
    Enum.find_value(Introspection.schema().tables, fn {table, definition} ->
      Map.has_key?(definition.indexes, index) and table
    end)
  end

  defp deadlock?(%Postgrex.Error{postgres: %{code: :deadlock_detected}}), do: true

  defp deadlock?(_error), do: false

  defp execute_statements(statements) do
    Enum.each(statements, fn statement ->
      {:ok, _result} = Connection.query(statement)
    end)
  end

  # Asked for rather than done: the applier records a migration inside its transaction and builds
  # the tail's indexes after it commits, so in between another node finds the chain applied,
  # reaches its own repair, and can build the very index this tail is about to. Both nodes are
  # asking for the same index, and the second one to get the lock finds it already there.
  #
  # An INVALID one is not that - it is a build that died partway, which the line above drops so
  # this one rebuilds it.
  #
  # The file's check found no repeated key before it committed, but nothing enforces the key
  # until this build finishes, so a running node can write one in between. The build then
  # refuses as the check would have, and leaves the index invalid for the next boot's repair,
  # which refuses the same way until the rows are fixed.
  #
  # CONCURRENTLY is not decided here: the renderer decides what belongs in the tail at all, and
  # what it decides IS concurrent - it stamps every op it puts there, because being unable to run
  # inside the migration's transaction is the whole reason the tail exists.
  defp execute_tail_op(%{op: :create_index} = op) do
    drop_invalid_index(op.index)

    if count_result(DDL.built_index_check_statement(op.index)) == 0 do
      build_index!(op)
    end
  end

  # A retired index, which the renderer puts after every build of the tail: a build that raised
  # stops the tail first, leaving the retired index enforcing the key under the old rules. Dropped
  # only when the index under the name is over the key's columns on the table the file leaves the
  # key on: a retirement that found the key's index invalid dropped it rather than renaming it,
  # or found it gone, and another key's leftover under the name - a column renamed since - is not
  # this file's to drop. It goes once its own key's new index is built (see drop_retired_indexes/1).
  defp execute_tail_op(%{op: :drop_index, table: table} = op) do
    columns = get_in(Introspection.schema().tables, [table, :indexes, op.index, :columns])

    if is_list(columns) and MapSet.new(columns) == MapSet.new(op.key_columns) do
      execute_statements(DDL.statements(op))
    end
  end

  # Runs on the migration lock's session, which by now holds no open transaction - the file
  # committed above - which is what a concurrent build needs. The lock is already held and has
  # to be: unlocked, a node applying the NEXT file deadlocks against this build outright, and a
  # node reaching its own repair reads this half-built index as broken and rebuilds it, which
  # is two concurrent builds on one relation waiting on each other's virtual transactions.
  defp execute_tail_ops(tail) do
    Enum.each(tail, &execute_tail_op/1)
  end

  defp check_filled!(op) do
    count = count_result(DDL.null_check_statement(op.table, op.column))

    if count > 0 do
      rows = if count == 1, do: "row", else: "rows"

      fix =
        if Map.has_key?(op, :function),
          do: "return a value from the fn for them",
          else: "give the expression a value for them, like coalesce(..., <value>)"

      raise ~s(the backfill of column "#{op.column}" on table "#{op.table}" leaves #{count} ) <>
              "#{rows} without a value - #{fix}, or #{optional_remedy(op)}"
    end
  end

  # A member staying optional takes the whole tightening out of the op, since a fill of the rows
  # holding nil is there only for it, and the entity type has to keep saying so too.
  defp optional_remedy(op) do
    member = if op.fill_target, do: "relationship", else: "attribute"

    if op.nulls_only,
      do:
        "keep optional: true on the #{member} in the entity type and remove optional: false " <>
          "and backfill: from the op, or the whole op when it changes nothing else",
      else: "make the #{member} optional: true"
  end

  defp log_row_fill(op, count) do
    Logger.info(
      ~s(Hologram: filled #{count} rows of column "#{op.column}" on table "#{op.table}" row by ) <>
        "row with the backfill on line #{op.line}"
    )
  end

  defp fill_companions_writer(%{companions: []}), do: nil

  defp fill_companions_writer(op), do: &write_fill_companions(op, &1)

  defp fill_column(table, column, encoded_value) do
    fill_statement = DDL.fill_statement(table, column)

    {:ok, _result} = Connection.query(fill_statement, [encoded_value])
  end

  # A node whose chain lacks an applied version runs older code than the database, or the version
  # was removed from the chain. Most such gaps change the schema, and the drift check refuses them
  # before anything is built - an index on a column the database lacks included. One that left the
  # schema alone, like a role's change, passes it, and the node repairs the model's indexes as any
  # boot does.
  defp converge_for_unknown_chain(mapping) do
    check_drift!(mapping)
    repair_indexes(mapping)
    drop_retired_indexes(mapping)
  end

  # Every filled row takes the one value, so its companions take one key each, set in the
  # same statement - on the rows the fill reaches only, where the companion fill after the
  # ops would recompute every row of the table.
  # sobelow_skip ["SQL.Query"]
  defp fill_with_companions(op, encoded_value) do
    assignments = [
      {op.column, encoded_value}
      | Enum.map(op.fill_companions, fn {kind, name} ->
          {name, companion_key(kind, encoded_value)}
        end)
    ]

    set_sql =
      assignments
      |> Enum.with_index(1)
      |> Enum.map_join(", ", fn {{name, _value}, position} ->
        "#{Mapper.quote_identifier(name)} = $#{position}"
      end)

    table = ~s("#{Mapper.data_schema()}".#{Mapper.quote_identifier(op.table)})
    column = Mapper.quote_identifier(op.column)
    update = ~s|UPDATE #{table} SET #{set_sql} WHERE #{column} IS NULL RETURNING "id"|

    # The filled rows' ids are kept in the same statement, since nothing tells them apart after.
    statement =
      ~s|WITH "$filled" AS (#{update}) #{FillLog.insert_filled(op.fill_number)} FROM "$filled"|

    FillLog.create_filled!()
    FillCheck.query_fill!(op, statement, Enum.map(assignments, &elem(&1, 1)))
  end

  # One page of the rows a fill of NULLs wrote, as [id, value] lists: their sort and search keys,
  # computed here because they aren't expressible in SQL.
  # sobelow_skip ["SQL.Query"]
  defp write_fill_companions(_op, []), do: :ok

  defp write_fill_companions(op, rows) do
    table = ~s("#{Mapper.data_schema()}".#{Mapper.quote_identifier(op.table)})

    keyed =
      op.companions
      |> Enum.with_index(2)
      |> Enum.map(fn {{kind, name}, position} ->
        {Mapper.quote_identifier(name), "$#{position}::text[]", "k#{position}",
         Enum.map(rows, fn [_id, value] -> companion_key(kind, value) end)}
      end)

    assignments =
      Enum.map_join(keyed, ", ", fn {name, _param, key, _keys} -> ~s(#{name} = "$v".#{key}) end)

    arrays = Enum.map_join(keyed, ", ", fn {_name, param, _key, _keys} -> param end)
    aliases = Enum.map_join(keyed, ", ", fn {_name, _param, key, _keys} -> key end)

    statement =
      ~s|UPDATE #{table} AS "$t" SET #{assignments} | <>
        ~s|FROM unnest($1::text[], #{arrays}) AS "$v"(id, #{aliases}) | <>
        ~s|WHERE "$t"."id" = "$v".id::uuid|

    ids = Enum.map(rows, fn [id, _value] -> id end)

    {:ok, _result} =
      Connection.query(statement, [
        ids | Enum.map(keyed, fn {_name, _param, _key, keys} -> keys end)
      ])
  end

  # A backfill of an added column writes every row of the table, as a fill does.
  defp follow_index(
         %{op: :add_column, table: table, backfill: _value},
         %{removed?: false, table: table} = walked
       ) do
    {:cont, %{walked | written?: true}}
  end

  defp follow_index(
         %{op: :alter_column, table: table} = op,
         %{removed?: false, table: table} = walked
       ) do
    writes? = Map.has_key?(op, :fill) or op.before.type != op.after.type

    {:cont, %{walked | written?: walked.written? or writes?}}
  end

  defp follow_index(%{op: :create_index, table: table, unique: true}, %{table: table} = walked) do
    {:cont, %{walked | unique?: true}}
  end

  # Writes both the target's new rows and the source rows pointing at them.
  defp follow_index(
         %{op: :create_rows, entry: %{table: target}, table: source},
         %{removed?: false, table: table} = walked
       )
       when table in [source, target] do
    {:cont, %{walked | written?: true}}
  end

  # A retirement drops an invalid index rather than renaming it - see its apply_op/2 clause.
  defp follow_index(%{op: kind, index: index}, %{index: index, removed?: false} = walked)
       when kind in [:drop_index, :retire_index] do
    {:cont, %{walked | removed?: true}}
  end

  # The table's rows go with it, so a table a later op creates under the name starts empty,
  # and nothing after this matters.
  defp follow_index(%{op: :drop_table, table: table}, %{table: table} = walked) do
    {:halt, %{walked | removed?: true}}
  end

  defp follow_index(%{op: :fill_column, table: table}, %{removed?: false, table: table} = walked) do
    {:cont, %{walked | written?: true}}
  end

  defp follow_index(%{op: :rebuild_enum_type} = op, %{removed?: false} = walked) do
    writes? = Enum.any?(op.columns, fn {table, _column} -> table == walked.table end)

    {:cont, %{walked | written?: walked.written? or writes?}}
  end

  defp follow_index(
         %{op: :rename_index, from: index} = op,
         %{index: index, removed?: false} = walked
       ) do
    {:cont, %{walked | index: op.to}}
  end

  defp follow_index(%{op: :rename_table, from: table} = op, %{table: table} = walked) do
    {:cont, %{walked | table: op.to}}
  end

  defp follow_index(_op, walked), do: {:cont, walked}

  defp hologram_schemas do
    statement = """
    SELECT nspname
    FROM pg_catalog.pg_namespace
    WHERE nspname IN ('#{Mapper.data_schema()}', '#{Mapper.system_schema()}')
    ORDER BY nspname
    """

    {:ok, %{rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn [name] -> name end)
  end

  # Only the invalid indexes the model derives under that name, with the definition the
  # model gives it: the repair builds the model's definition, so rebuilding one that differs
  # would replace an object nobody derived. Those are drift for the check to report. So is
  # an invalid index under a name the model doesn't derive, like the copy a REINDEX
  # CONCURRENTLY run by hand leaves when it fails.
  defp invalid_derived_indexes(mapping) do
    case invalid_indexes() do
      [] -> []
      invalid -> invalid_derived_indexes(invalid, actual_schema(), mapping)
    end
  end

  defp invalid_derived_indexes(invalid, actual, mapping) do
    derived =
      for {table, table_definition} <- Schema.from_mapping(mapping).tables,
          {index, definition} <- table_definition.indexes,
          into: %{} do
        {index, {table, definition}}
      end

    for index <- invalid,
        {table, definition} <- List.wrap(derived[index]),
        get_in(actual.tables, [table, :indexes, index]) == definition do
      Map.merge(%{op: :create_index, table: table, index: index}, definition)
    end
  end

  defp invalid_indexes do
    statement = DDL.invalid_indexes_statement(true)
    {:ok, %{rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn [index, _ready?, _live?] -> index end)
  end

  defp known_history?(migrations, applied) do
    known_versions = MapSet.new(migrations, & &1.version)

    Enum.all?(applied, &MapSet.member?(known_versions, &1))
  end

  # Every table the file's transactional ops change or read, before the first of them: what one of
  # them checks or reads then holds until the commit. The companions filled after the ops are an op
  # of their own here.
  defp lock_tables!(render, mapping) do
    fill_op = %{op: :fill_companions, columns: render.added_columns, mapping: mapping}

    render.transactional
    |> Enum.concat([fill_op])
    |> TableLock.plan(Introspection.schema(), invalid_indexes())
    |> TableLock.lock!()
  end

  defp log_changed_files(migrations, context) do
    recorded = ModelHistory.fetch_migrations()
    rows_by_version = Map.new(recorded, &{&1.version, &1})

    recorded
    |> HistoryCheck.changed(migrations, context.hologram_version)
    |> Enum.each(fn {_kind, version, _path} = change ->
      message = changed_file_message(change, Map.fetch!(rows_by_version, version))
      Logger.warning("Hologram: " <> message)
    end)
  rescue
    error ->
      Logger.warning(
        "Hologram: could not check the applied migrations against their files: " <>
          Exception.message(error)
      )
  end

  defp log_rename(op) do
    kind =
      case op.op do
        :rename_constraint -> "constraint"
        :rename_enum_type -> "enum type"
        :rename_index -> "index"
        :rename_table -> "table"
      end

    Logger.info(
      ~s(Hologram: renamed #{kind} "#{op.from}" to "#{op.to}" to follow the current naming rule)
    )
  end

  # Whether the database is claimed for this app and env and has its system tables at the running
  # layout. False for a database it can't read that of, like a virgin one.
  defp managed_at_running_layout?(context) do
    hologram_schemas() == Enum.sort([Mapper.data_schema(), Mapper.system_schema()]) and
      check_marker!(context) == :managed and
      SchemaReconciler.pending_system_upgrades(context) == []
  rescue
    _error -> false
  end

  defp put_grant_id_page_size(%{op: :rederive_grant_ids} = op, page_size) do
    Map.put(op, :page_size, page_size)
  end

  defp put_grant_id_page_size(op, _page_size), do: op

  # The refusal of a change of target names the file, which the renderer doesn't know.
  defp put_retarget_path(%{retarget: retarget} = op, path) do
    %{op | retarget: Map.put(retarget, :path, path)}
  end

  defp put_retarget_path(op, _path), do: op

  # A statement of the file's transaction matches {:ok, _} on its result, so a deadlock reaches the
  # transaction as a MatchError. Raised as the PostgreSQL error, it reaches rerun_on_deadlock/2.
  defp raise_deadlock_match_errors(fun) do
    fun.()
  rescue
    error in MatchError ->
      case error.term do
        {:error, %Postgrex.Error{postgres: %{code: :deadlock_detected}} = deadlock} ->
          reraise deadlock, __STACKTRACE__

        _other ->
          reraise error, __STACKTRACE__
      end
  end

  defp raise_not_managed! do
    raise "the configured database contains Hologram schemas but no managed-database " <>
            "marker - it is not managed by migrations - drop the " <>
            ~s("#{Mapper.system_schema()}" and "#{Mapper.data_schema()}" schemas or point the config ) <>
            "at another database"
  end

  # Read again inside the lock: the node that held it before may have finished everything
  # already, which is the common case for every node of a deploy but the first. Read before it too,
  # to tell whether the boot needs the lock at all (see up_to_date?/3).
  # Only what the model derives: an index the mapping does not name is drift for the
  # check to report, never something to create. A table the database does not have is
  # drift as well, and is skipped - creating its indexes would raise a relation error here,
  # before check_drift!/1 gets to name the missing table as the cause - and so is a column it
  # does not have, for the same reason. So is a name an index
  # already holds, whatever its definition, and an index the diff recognises as renamed:
  # building the derived one beside it would leave two, and the drift check names both.
  defp missing_indexes(mapping) do
    actual = actual_schema()

    held_names =
      actual.tables
      |> Enum.flat_map(fn {_table, definition} -> Map.keys(definition.indexes) end)
      |> MapSet.new()

    actual
    |> Schema.diff(Schema.from_mapping(mapping))
    |> Enum.filter(fn op ->
      op.op == :create_index and Map.has_key?(actual.tables, op.table) and
        Enum.all?(op.columns, &Map.has_key?(actual.tables[op.table].columns, &1)) and
        not MapSet.member?(held_names, op.index)
    end)
  end

  defp missing_oplog_entity_types(mapping) do
    mapping
    |> Map.keys()
    |> SchemaReconciler.missing_oplog_entity_types()
  end

  # Counted before the drop, so a refusal leaves the index as it was: a build that failed on
  # repeated keys enforces nothing, but one killed while validating its rows already refuses
  # new writes that repeat the key, and dropping it would let them through. Dropped
  # concurrently, as it was built: a plain drop locks every query on the table out until the
  # longest transaction reading it ends.
  defp rebuild_index!(op) do
    check_unique_keys!(op)
    execute_statements(DDL.statements(%{op: :drop_index, index: op.index, concurrently: true}))
    build_index!(Map.put(op, :concurrently, true))
  end

  # Records the model as record_applied/4 does, and replaces the draft row with one in the same
  # statement, the unique index on true being its conflict target.
  defp record_draft(draft, timestamp, hologram_version, post_model) do
    data_model_digest = Model.digest(post_model)

    ModelHistory.record_model(data_model_digest, post_model, hologram_version)

    statement = """
    INSERT INTO "#{Mapper.system_schema()}"."draft"
      ("ops", "source_code", "applied_at", "hologram_version", "data_model_digest")
    VALUES ($1::text::jsonb, $2, $3, $4, $5)
    ON CONFLICT ((true)) DO UPDATE SET
      "ops" = EXCLUDED."ops",
      "source_code" = EXCLUDED."source_code",
      "applied_at" = EXCLUDED."applied_at",
      "hologram_version" = EXCLUDED."hologram_version",
      "data_model_digest" = EXCLUDED."data_model_digest"
    """

    params = [
      Serializer.serialize_for_storage!(draft.ops),
      Map.get(draft, :source_code),
      timestamp,
      hologram_version,
      ModelHistory.encode_digest(data_model_digest)
    ]

    {:ok, _result} = Connection.query(statement, params)

    :ok
  end

  # Paged by id, from just past the last id read. A row not read yet keeps its old id, so it
  # stays ahead of the cursor until its page comes; a row given a new id lands either behind
  # the cursor, never read again, or ahead of it, where it is read again and derives the id it
  # now has. So each row moves once, and the pages end. Within one page a new id never meets
  # another row's: a row holding it would hold the same four columns, which the store's unique
  # index refuses (see Hologram.Auth.RoleGrant.identity_columns/0) - and, where that index was
  # missing or unbuilt, the count before the first page (see the apply_op/2 clause).
  #
  # No grant is written meanwhile: the file locks the store from its start, so one committed before
  # that is read here, and one written after it waits for the commit.
  defp rederive_grant_ids(op, after_id) do
    statement = DDL.grant_identity_statement(op.table, op.column)

    {:ok, %{rows: rows}} = Connection.query(statement, [op.value, after_id, op.page_size])

    # The page holds the ids as text, in the uuid spelling, and the derivation takes and gives
    # entity ids - so they are compared as entity ids, and the new ones written back as text.
    moved =
      for [id, user_id, entity_type, entity_id, role] <- rows,
          derived =
            user_id
            |> Entity.uuid_to_id()
            |> RoleGrant.derive_id_from_labels(
              entity_type,
              entity_id && Entity.uuid_to_id(entity_id),
              role
            ),
          derived != Entity.uuid_to_id(id),
          do: {id, Entity.id_to_uuid(derived)}

    if moved != [] do
      {old_ids, new_ids} = Enum.unzip(moved)

      update_statement = DDL.grant_id_update_statement(op.table)

      {:ok, _result} = Connection.query(update_statement, [old_ids, new_ids])
    end

    if length(rows) == op.page_size do
      [last_id | _identity] = List.last(rows)

      rederive_grant_ids(op, last_id)
    else
      :ok
    end
  end

  # Whether the ops after a change take the given index away, so the change may go on
  # without it - see drop_removed_indexes/3. The walk follows the index through the renames of
  # itself and of its table to the op that drops it, or drops its table.
  #
  # Dropping the index early also takes away what it would have told the changes before its
  # removal: a type change or a fill asks only the unique indexes standing over its column
  # whether it makes keys repeat (Preflight.check_cast!/1, check_fill!/1), and two values a
  # cast turns into one cannot be told apart again. That loss is harmless while no unique
  # index comes back to the table. So when the pending ops also create one there, the index
  # has to be one no change could have asked: not covering a column the change at hand
  # converts or fills, and with no type change, fill, created rows or enum rebuild on its table
  # before its removal. Creating rows counts as covering the index, which is asked about only when
  # a new row repeats its key. Any unique index on the table and any such change count, whatever their columns -
  # following columns through the renames would buy a release that swaps one unique key for
  # another while converting one of them, which can update its rows instead.
  defp removed_later?(index, table, covered?, later_ops) do
    initial = %{index: index, removed?: false, table: table, unique?: false, written?: covered?}
    walked = Enum.reduce_while(later_ops, initial, &follow_index/2)

    walked.removed? and not (walked.written? and walked.unique?)
  end

  # Only logs: the database ran those migrations and won't run them again, so the boot has nothing
  # to refuse. A database the procedure is yet to claim, refuse or upgrade is left to it, since what
  # it holds may be nobody's history or lack the columns read here. Past that, a failure here is
  # logged rather than skipped, so a report that stopped working is noticed.
  defp report_changed_files(migrations, context) do
    if managed_at_running_layout?(context), do: log_changed_files(migrations, context)
  end

  # The model the given migrations leave, folded from the empty one.
  defp replay(migrations) do
    Enum.reduce(migrations, Model.empty(), &Model.fold(&2, &1.ops))
  end

  # The deadlock comes as a Postgrex.Error, raised by a statement or by
  # raise_deadlock_match_errors/1 from the MatchError holding it.
  defp rerun_on_deadlock(migration, fun) do
    Connection.transaction(fun)
  rescue
    error in Postgrex.Error ->
      if deadlock?(error) do
        Logger.warning(
          "Hologram: migration #{migration.version} was stopped by a deadlock, running it again"
        )

        rerun_on_deadlock(migration, fun)
      else
        reraise error, __STACKTRACE__
      end
  end

  # The not-covered check is pure, so it runs BEFORE the lock is taken: a deploy whose model
  # never became migrations refuses without first making the fleet queue for the privilege.
  # The changed files are reported ahead of it, since an edited file can be why it refuses.
  # Everything after it that touches the schema runs on the locked session - unless a read-only
  # look finds nothing to do (see up_to_date?/3), which is every boot of a deploy but the first.
  defp run_migrations(migrations, current_model, context) do
    report_changed_files(migrations, context)

    check_covered!(migrations, current_model)

    mapping = Mapper.derive_from_model!(current_model)

    if !up_to_date?(migrations, mapping, context) do
      with_boot_lock(fn -> run_locked(migrations, mapping, context) end)
    end

    # The files that applied recorded theirs, but with none pending the model can still be new to
    # the database: another Hologram version can hash the same declarations differently.
    ModelHistory.record_model(current_model, context.hologram_version)
  end

  @spec raise_reconciliation_managed!() :: no_return
  defp raise_reconciliation_managed! do
    raise "the configured database is managed by schema reconciliation, which builds test " <>
            "databases from the data model - migrations never apply to one - point the config " <>
            "at a database of this environment"
  end

  # A dev database schema reconciliation manages is refused here too: only the dev boot leaves it
  # for a rebuild.
  defp run_locked(migrations, mapping, context) do
    {:ok, status} = Connection.transaction(fn -> ensure_managed!(context) end)

    if status == :rebuild_needed do
      raise_reconciliation_managed!()
    end

    SchemaReconciler.upgrade_system_tables!(context)

    applied = applied_versions()

    pre_model =
      migrations
      |> Enum.filter(&(&1.version in applied))
      |> Enum.reduce(Model.empty(), &Model.fold(&2, &1.ops))

    history_known? = known_history?(migrations, applied)

    if history_known?, do: apply_renames(pre_model)

    pending = pending(migrations, applied)

    create_applied_indexes(migrations, applied, pending, pre_model)

    if pending != [] and history_known?, do: recover_replacements(pre_model)

    apply_pending(pending, pre_model, context)

    # The files add the types they leave. This is for a type renamed by editing a file that's already
    # applied, which no pending file names, and which is no drift when its table keeps its name
    # (MyApp.BlogPost and MyApp.Blog.Post have the same one).
    mapping
    |> Map.keys()
    |> SchemaReconciler.add_oplog_entity_types()

    if history_known? do
      repair_indexes(mapping)
      check_drift!(mapping)
      drop_retired_indexes(mapping)
    else
      converge_for_unknown_chain(mapping)
    end
  end

  # Whether the database is claimed for this app and env with its system tables at the running layout
  # (see managed_at_running_layout?/1), has every migration of the chain applied, no model index
  # missing or invalid, no entity type missing from the oplog's enum, no drift and no retired index
  # left (see drop_retired_indexes/1) - what the locked procedure would end with, so the boot skips
  # it, and a node never waits for the lock behind another node's index builds (see
  # Hologram.DB.IndexBuilder). Read-only, so taking no lock is safe: a node seeing a state another
  # node is changing at that moment finds something to do, or finds it already done. Anything it
  # can't read - a virgin database, another app's, a newer layout - is something to do, which the
  # locked procedure claims or refuses.
  #
  # The invalid indexes are read last: a build in flight lists its index as present, invalid, from
  # its first moment, and an index only goes from invalid to valid, so one the reads before found
  # standing is either still invalid then, or built.
  defp up_to_date?(migrations, mapping, context) do
    managed_at_running_layout?(context) and
      pending(migrations, applied_versions()) == [] and
      missing_oplog_entity_types(mapping) == [] and
      missing_indexes(mapping) == [] and drift_ops(mapping) == [] and retired_indexes() == [] and
      invalid_indexes() == []
  rescue
    _error -> false
  end

  # A connection lost here ends the session, which the next statement, or the exit the session
  # sends, reports.
  defp apply_keepalives do
    case Connection.query(Config.keepalive_statement()) do
      {:ok, _result} -> :ok
      {:error, %DBConnection.ConnectionError{}} -> :ok
      {:error, error} -> Config.warn_keepalives_refused(error)
    end
  end

  # Never let go by hand: it frees with the session, as the migration lock the boot takes does.
  defp take_boot_key do
    {:ok, %{rows: [[true]]}} =
      Connection.query("SELECT pg_try_advisory_lock_shared($1)", [@boot_lock_key])

    :ok
  end

  # Only a transaction this call opens is rerun, by the rule of Connection.retry_on_deadlock/1: inside
  # an enclosing transaction, the test sandbox's included, the rollback reaches the savepoint alone,
  # and a cycle through a lock the enclosing one took before would be found again on every rerun.
  # Not that function itself, since it has no place for the log line.
  defp transaction_rerun_on_deadlock(migration, fun) do
    transaction_fun = fn -> raise_deadlock_match_errors(fun) end

    if Connection.in_transaction?() or Connection.sandboxed?() do
      Connection.transaction(transaction_fun)
    else
      rerun_on_deadlock(migration, transaction_fun)
    end
  end

  defp try_migration_lock? do
    {:ok, %{rows: [[acquired?]]}} =
      Connection.query("SELECT pg_try_advisory_lock($1)", [@advisory_lock_key])

    acquired?
  end
end
