defmodule Hologram.DB.SchemaReconciler do
  @moduledoc false

  require Logger

  alias Hologram.DB.Codec
  alias Hologram.DB.Config
  alias Hologram.DB.Connection
  alias Hologram.DB.DDL
  alias Hologram.DB.EnumRebuild
  alias Hologram.DB.IndexPlan
  alias Hologram.DB.Introspection
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.Oplog
  alias Hologram.DB.Preflight
  alias Hologram.DB.Schema
  alias Hologram.DB.SortKey
  alias Hologram.DB.TableLock

  # Fixed application-defined key for pg_advisory_xact_lock - serializes concurrent
  # reconciliations from multiple VMs against one database (the second waits, then
  # introspects the converged state and gets an empty diff). The value is frozen
  # forever: a different key breaks mutual exclusion across Hologram versions, so it
  # must survive any code move or rename. Provenance (for uniqueness, not for
  # re-derivation): first 8 bytes of md5("hologram_schema_reconciliation") as a
  # signed int64.
  @advisory_lock_key 4_787_000_136_577_093_832

  # The ops the schema diff's pairing pass emits - a recognised rename, applied ahead of the
  # rest of the run.
  @rename_ops [:rename_enum_type, :rename_index, :rename_table]

  @typedoc """
  A hologram_system layout step: the layout version it produces, and either the SQL statements
  that produce it or a plain, non-unique index to build on one of the system tables.
  """
  @type system_upgrade ::
          {pos_integer, list(String.t())}
          | {pos_integer,
             {:index, %{table: String.t(), name: String.t(), columns: list(String.t())}}}

  # Adds the labels of the given entity types that the enum of the oplog's entity_type column doesn't
  # have yet. Nothing removes or renames one, since the rows of a type that was renamed or deleted
  # keep its old name.
  #
  # PostgreSQL refuses a label used in the transaction that added it, so this has to commit before
  # anything writes a row with one. Two nodes can add the same label at once: the second waits for the
  # first and then finds it there.
  @doc false
  @spec add_oplog_entity_types(list(module)) :: :ok
  def add_oplog_entity_types(entity_types) do
    entity_types
    |> missing_oplog_entity_types()
    |> Enum.map(fn label ->
      ~s(ALTER TYPE "#{Mapper.system_schema()}"."oplog_entity_type_$enum" ) <>
        "ADD VALUE IF NOT EXISTS #{literal(label)}"
    end)
    |> execute_statements()
  end

  @doc """
  Fills every derived companion column the given ops add - a sort key or a search key - from the
  companion's source column, one row at a time in the caller's transaction. The companion of a
  nil value is nil. Ops adding no companion are passed over. Returns :ok.
  """
  @spec backfill_companions!(list(%{atom => any}), %{module => %{atom => any}}) :: :ok
  def backfill_companions!(ops, mapping) do
    ops
    |> Enum.filter(&match?(%{op: :add_column}, &1))
    |> Enum.each(&backfill_op!(&1, mapping))
  end

  @doc """
  Raises when the connected database's encoding isn't UTF8, returns :ok otherwise.

  Hologram writes its text as UTF-8, and a server whose database has another encoding doesn't read
  it as that, so what it does with the text, like its length, its case or a pattern match, comes out
  wrong. An encoding can't change after the database is created, so only a claim checks it.
  """
  @spec check_encoding!() :: :ok
  def check_encoding! do
    {:ok, %{rows: [[encoding]]}} = Connection.query("SHOW server_encoding")

    if encoding != "UTF8" do
      raise "the configured database's encoding is #{encoding} - Hologram needs a UTF8 " <>
              "database, and a database's encoding can't change after it's created - create a " <>
              "UTF8 database and point the config at it"
    end

    :ok
  end

  @doc """
  Raises when the given marker's hologram_system layout is newer than the running Hologram's - a
  database a later release claimed or upgraded, booted by an earlier one, whose code would read
  and write tables it doesn't know. Returns :ok otherwise. The running version follows the
  context (see system_schema_version/1).
  """
  @spec check_system_schema_version!(%{atom => any}, %{atom => any}) :: :ok
  def check_system_schema_version!(marker, context) do
    known_version = system_schema_version(context)

    if marker.system_schema_version > known_version do
      raise "the configured database's system tables are at layout version " <>
              "#{marker.system_schema_version}, from a newer Hologram - this Hologram knows " <>
              "layout versions up to #{known_version} - upgrade Hologram or point the config " <>
              "at another database"
    end

    :ok
  end

  @doc """
  Creates the control-plane bookkeeping tables in the hologram_system schema. The oplog can name the
  given entity types from the start, in the same transaction too, which a type added later by
  add_oplog_entity_types/1 can't be.
  """
  @spec create_system_tables(list(module)) :: :ok
  def create_system_tables(entity_types \\ []) do
    entity_types
    |> system_statements()
    |> execute_statements()
  end

  @doc """
  Ensures the connected database is managed by schema reconciliation, claiming it when
  virgin - runs in the caller's transaction.

  A database containing neither Hologram schema is virgin (other schemas may exist -
  claiming touches nothing outside the two Hologram schemas): both schemas, the
  bookkeeping tables, and the marker are created, and :claimed is returned. A database
  whose marker matches the given context (:otp_app and :env) returns :managed. Every other state
  raises with a specific message: a virgin database whose encoding isn't UTF8 (see
  check_encoding!/0), Hologram schemas without a marker, a marker belonging to another app or env,
  a database managed by migrations, or system tables at a newer layout than the running one (see
  system_schema_version/1, which reads the context's optional :system_upgrades). A database with
  only one of the two schemas raises as having no marker once a marker left in it passes the app,
  env and managed-by checks. It never upgrades the system tables of a database it finds managed -
  reconcile/1 upgrades them next in the same transaction.
  """
  @spec ensure_managed!(%{atom => any}) :: :claimed | :managed
  def ensure_managed!(context) do
    data_schema = Mapper.data_schema()
    system_schema = Mapper.system_schema()

    case hologram_schemas() do
      [] -> claim(context)
      [^data_schema, ^system_schema] -> check_marker!(context)
      _partial -> check_partial!(context)
    end
  end

  @doc """
  Logs one info line per given system table layout version, called once the transaction that
  applied them has committed, so a line never names an upgrade that rolled back. Returns :ok.
  """
  @spec log_system_upgrades(list(pos_integer)) :: :ok
  def log_system_upgrades(versions) do
    Enum.each(versions, fn version ->
      Logger.info("Hologram: upgraded the system tables to layout version #{version}")
    end)
  end

  # The labels of the given entity types that the enum of the oplog's entity_type column doesn't have
  # yet, sorted.
  @doc false
  @spec missing_oplog_entity_types(list(module)) :: list(String.t())
  def missing_oplog_entity_types(entity_types) do
    {:ok, %{rows: rows}} =
      Connection.query("""
      SELECT "enumlabel" FROM pg_catalog.pg_enum
      WHERE "enumtypid" =
        '"#{Mapper.system_schema()}"."oplog_entity_type_$enum"'::pg_catalog.regtype
      """)

    existing = List.flatten(rows)

    entity_types
    |> oplog_entity_type_labels()
    |> Enum.reject(&(&1 in existing))
  end

  @doc """
  Returns the upgrade steps above the layout the connected database's marker records, in order -
  the ones upgrade_system_tables!/1 would run. The steps follow the context (see
  system_schema_version/1). The marker has to exist.
  """
  @spec pending_system_upgrades(%{atom => any}) :: list(system_upgrade)
  def pending_system_upgrades(context) do
    stored_version = read_marker().system_schema_version

    context
    |> system_upgrades()
    |> Enum.filter(fn {version, _change} -> version > stored_version end)
  end

  @doc """
  Returns the managed-database marker, or nil when the marker table is missing or holds none - what
  a database with Hologram schemas a partial restore left reads as, where read_marker/0 would fail.
  """
  @spec existing_marker() :: %{atom => any} | nil
  def existing_marker do
    if marker_table_exists?(), do: read_marker()
  end

  @doc """
  Returns the managed-database marker, or nil when none has been written.

  The marker is a map with :otp_app, :env, and :managed_by (the guard facts, as
  strings) plus :system_schema_version (the layout version of the hologram_system tables).
  """
  @spec read_marker() :: %{atom => any} | nil
  def read_marker do
    statement = """
    SELECT "otp_app", "env", "managed_by", "system_schema_version"
    FROM "#{Mapper.system_schema()}"."database"
    """

    {:ok, %{rows: rows}} = Connection.query(statement)

    case rows do
      [] ->
        nil

      [[otp_app, env, managed_by, system_schema_version]] ->
        %{
          otp_app: otp_app,
          env: env,
          managed_by: managed_by,
          system_schema_version: system_schema_version
        }
    end
  end

  @doc """
  Converges the database schema to the given mapping and returns %{status:, ops:} -
  status is :claimed (virgin database) or :managed, ops are the applied change ops
  (empty when the schema already matched).

  The whole run is one crash-atomic transaction serialized by an advisory lock: guard
  check (claiming when virgin), upgrade the system tables to the running layout (every pending
  step of pending_system_upgrades/1, each recording its version in the marker), add the
  mapping's entity types to the oplog's enum of them (see add_oplog_entity_types/1), introspect
  the actual schema, project the target from the mapping, diff, alien check (dropping or renaming an object the registry does not know
  fails loudly - hologram_data is model-managed, and the renames the diff recognised are
  checked and registered first, so the changes are checked by the names they leave), lock the
  tables the ops change (see `Hologram.DB.TableLock`), apply the renames and introspect again, pre-flight data validation
  (transformations the existing rows cannot follow fail with the ways out before the DDL that
  would apply them runs), render and apply the DDL, and update the registry of reconciled schema
  objects from the changes. An enum value the run adds is usable before the commit only in a type
  created anew, so the type is rebuilt before a fill writing that value, a rebuild left out of the
  returned ops (see `Hologram.DB.EnumRebuild`). After the transaction commits, each system table
  upgrade, each destructive action and each join table rename is logged as one concise line, and the data model
  the context carries is recorded (see `Hologram.DB.ModelHistory`). The context carries :mapping
  plus the guard facts (:otp_app, :env), and optionally :plan, the indexes the model leaves to `Hologram.DB.IndexPlan` -
  the target holds them beside the model's own, and they go through the same diff, alien check and
  registry. Without one, the plan is the framework's own lookups'. It may also carry :model, the
  term of the data model the mapping is derived from, without which none is recorded, together with
  :hologram_version, the version the model is recorded under, and :system_upgrades, steps in place
  of system_schema_upgrades/0's (see system_schema_version/1).

  Type changes and their checks convert in UTC, with ISO dates and exact float text, whatever the
  session's settings are (see Hologram.DB.Config.conversion_statement/0). Those are set for the
  transaction only, and a server refusing them raises: converting by unknown settings can lose
  data.
  """
  @spec reconcile(%{atom => any}) :: %{atom => any}
  def reconcile(context) do
    {:ok, {result, upgraded}} =
      Connection.transaction(fn ->
        # READ COMMITTED whatever the database's default: a stronger level reads from a snapshot
        # older than the table locks, and would miss what was written just before them.
        {:ok, _result} = Connection.query("SET TRANSACTION ISOLATION LEVEL READ COMMITTED")

        {:ok, _result} =
          Connection.query("SELECT pg_advisory_xact_lock($1)", [@advisory_lock_key])

        {:ok, _result} = Connection.query(Config.conversion_statement(), [true])

        status = ensure_managed!(context)
        {ops, upgraded} = converge!(context)

        {%{status: status, ops: ops}, upgraded}
      end)

    log_system_upgrades(upgraded)
    log_notable_ops(result.ops, context.mapping)

    record_model(context)

    result
  end

  @doc """
  Returns the registry of reconciled schema objects as a set of {kind, table_name, name} tuples -
  kind is one of :table, :column, :constraint, :index, or :enum, and table_name is the table the
  object is on (nil for a table and an enum, which are on none).
  """
  @spec registry() :: MapSet.t()
  def registry do
    statement = """
    SELECT "kind", "table_name", "name"
    FROM "#{Mapper.system_schema()}"."reconciled_schema_object"
    """

    {:ok, %{rows: rows}} = Connection.query(statement)

    MapSet.new(rows, fn [kind, table_name, name] ->
      {String.to_existing_atom(kind), table_name, name}
    end)
  end

  @doc """
  Returns the hologram_system layout steps, in order. Layout 1 is what v0.13.0 claims, and a
  release that changes the system tables adds one step, numbered one above the last, so the
  versions run 2, 3 and on. Step N brings layout N - 1 to N, and the last one's version is the
  running layout (see system_schema_version/1). A step has one of two shapes:

    * {version, statements} - a list of SQL statements. At boot they run in a transaction of their
      own, which also records the step's version (see upgrade_system_tables!/1), and for a test
      database in reconciliation's transaction (see reconcile/1). So none of them can be
      CONCURRENTLY, and the locks they take hold until that transaction commits.
    * {version, {:index, %{table: table, name: name, columns: columns}}} - a plain, non-unique
      index on the given columns of the given hologram_system table. At boot it's built
      CONCURRENTLY, so writes to the table go on while it builds, and plainly in reconciliation's
      transaction. Its name is what finds it again at boot, after a node died mid-build, so it
      stays within PostgreSQL's 63 bytes, which would otherwise truncate it.

  The rules for a step:

    1. A statement step holds only statements that don't read or rewrite the tables' rows, since
       its locks block the app's writes until it commits: a new table, a nullable column without a
       default, a comment. A new CHECK on an existing table goes in NOT VALID, and a later step
       may VALIDATE CONSTRAINT it, which takes only a SHARE UPDATE EXCLUSIVE lock, so writes go
       on. A function is replaced only while no save runs, which is so at boot (#1627), and the
       step first takes the lock its callers take, as step 2 does, to wait for the calls already
       running.
    2. Every index is a step of its own.
    3. A released step is never edited: databases out there already ran it.
    4. Steps only add, nothing is dropped or renamed: once old and new nodes serve one database
       at once (#1627), the old ones still need what they read. The marker table, with every
       column read_marker/0 selects, stays readable at every layout in both directions: the marker
       is read before any step runs, and an earlier release reads it to refuse a newer layout.
    5. Every change also goes into the bookkeeping DDL (system_statements/1), so a claim builds the
       latest layout directly. The definition is the same, a function's body byte for byte, since
       PostgreSQL keeps it verbatim, and a new column goes last in its CREATE TABLE, since a step
       can only append one. A CHECK a step added NOT VALID goes in with the same ALTER TABLE ...
       NOT VALID after its CREATE TABLE, followed by the VALIDATE CONSTRAINT when a step ran one,
       since the catalog shows whether it's validated. A test checks an upgraded database matches
       a new one.
    6. A backfill isn't a step: filling existing rows reads and rewrites them.
    7. Steps ship in patch releases from master.
    8. The release notes of a release that adds a step say at the top that once an app boots it,
       going back to an earlier release needs a database restore.
  """
  @spec system_schema_upgrades() :: list(system_upgrade)
  def system_schema_upgrades do
    [
      # Gives next_oplog_seq() the lowest-serial lock a database claimed by v0.13.0 lacks (see
      # `Hologram.DB.Oplog.lowest_serial_in_flight/0`). The serial lock, taken exclusively, waits
      # for the saves already holding a serial. The step is safe because no save runs while it
      # does, which is so at boot, since old and new nodes don't serve one database at once
      # (#1627): a save that took serials from both bodies would hold its lowest-serial lock on a
      # serial above its lowest. The values are written out, not read from Oplog, since a released
      # step never changes.
      {2,
       [
         "SELECT pg_catalog.pg_advisory_xact_lock(-7797217468688855007)",
         """
         CREATE OR REPLACE FUNCTION "hologram_system"."next_oplog_seq"() RETURNS bigint
         LANGUAGE plpgsql VOLATILE AS $body$
         DECLARE
           next_serial bigint;
         BEGIN
           PERFORM pg_catalog.pg_advisory_xact_lock_shared((-7797217468688855007)::bigint);
           next_serial := pg_catalog.nextval('"hologram_system"."oplog_seq_$seq"'::pg_catalog.regclass);

           IF pg_catalog.current_setting('hologram.lowest_serial', true) IS DISTINCT FROM 'locked'
              AND next_serial < (281474976710656)::bigint THEN
             PERFORM pg_catalog.pg_advisory_xact_lock_shared(
               (2277976986519339008)::bigint | next_serial
             );

             PERFORM pg_catalog.set_config('hologram.lowest_serial', 'locked', true);
           END IF;

           RETURN next_serial;
         END
         $body$
         """
       ]},
      # The deletes each confirmed batch dropped. Written out, not read from Mapper, since a
      # released step never changes.
      {3,
       [
         """
         ALTER TABLE "hologram_system"."write_batch" ADD COLUMN "dropped_deletes" jsonb
         """,
         """
         COMMENT ON COLUMN "hologram_system"."write_batch"."dropped_deletes" IS
         'The deletes the batch dropped, each as its entity type and ID, because they lost to a newer edit or to an entity pointed at the deleted one after the browser''s copy. Empty when it dropped none.'
         """
       ]},
      # A row's entries from a seq up, which a write batch reads when a delete or a write points
      # past the writer's copy (see `Hologram.DB.Oplog.last_delete_after/5` and
      # `Hologram.DB.Oplog.reference_writers_after/4`).
      {4,
       {:index,
        %{table: "oplog", name: "oplog_entity_id_seq_$idx", columns: ["entity_id", "seq"]}}}
    ]
  end

  @doc """
  Returns the running layout version of the hologram_system tables: the last upgrade step's
  version, or 1 when there is none. The steps are the context's :system_upgrades when it carries
  one - a test's, standing in for a later release's - and system_schema_upgrades/0's otherwise.

  Every marker stores the version its database's tables are at, so a database states which layout
  it has: the alternative is introspecting the tables, which only works while the differences show
  in the catalog. An integer rather than the package version, so the check is a monotonic
  comparison, and a release that changes no system table leaves it alone. Derived from the steps
  rather than held beside them, so the two can't disagree.
  """
  @spec system_schema_version(%{atom => any}) :: pos_integer
  def system_schema_version(context) do
    last_step =
      context
      |> system_upgrades()
      |> List.last()

    case last_step do
      nil -> 1
      {version, _change} -> version
    end
  end

  @doc """
  Applies the given change ops to the registry of reconciled schema objects, in the caller's
  transaction.

  Create and add ops register the objects they produce (a created table registers
  itself, its columns, and its primary key constraint) - drop ops deregister them (a
  dropped table takes everything on it) - a constraint, index or enum type rename
  updates the registered name, and a table rename updates the table's own row and the
  table name in the rows of everything on it. Ops that change an object without changing
  its identity (column alterations, enum value changes, rebuilds) leave the registry
  untouched.
  Registration is idempotent - stale rows from out-of-contract edits never fail it.
  """
  @spec update_registry(list(%{atom => any})) :: :ok
  def update_registry(ops) do
    Enum.each(ops, &record_op/1)
  end

  @doc """
  Carries the connected database's hologram_system tables to the running layout at boot, one step
  at a time (see pending_system_upgrades/1), each recording its version in the marker, and once
  a step is recorded an info line names the version. Returns the versions applied - empty for a
  database at the running layout.

  A statement step's statements run in a transaction of their own, which records its version. A
  statement the database refuses raises, naming the step's version, and rolls back that step
  alone: the steps before it stay committed and logged.

  An index step builds its index CONCURRENTLY, outside any transaction, after an info line saying
  the build can take a while, then records its version. An index of the step's name left invalid
  by a build that crashed is dropped and built again, and a valid one - built by a node that died
  before recording the step - is kept as it is. A build or drop the database refuses raises,
  naming the step's version.

  Runs on the caller's session, with no transaction open. The caller holds a lock no other boot
  can hold beside it - the migrator's migration lock - so a node that saw a pending step before
  the lock finds it done inside, and no step runs twice.
  """
  @spec upgrade_system_tables!(%{atom => any}) :: list(pos_integer)
  def upgrade_system_tables!(context) do
    context
    |> pending_system_upgrades()
    |> Enum.map(fn {version, _change} = step ->
      run_boot_upgrade_step!(step)
      log_system_upgrades([version])

      version
    end)
  end

  @doc """
  Writes the given marker as the single row of the managed-database marker table,
  replacing any previous row.

  The marker's system_schema_version is the layout the database has, so only a claim, which
  builds the tables at the running layout, writes one here - an upgrade step records its own
  (see upgrade_system_tables!/1), and a reconciliation writes nothing else to the marker.
  """
  @spec write_marker(%{atom => any}) :: :ok
  def write_marker(marker) do
    system_schema = Mapper.system_schema()

    {:ok, _result} = Connection.query(~s(DELETE FROM "#{system_schema}"."database"))

    insert_statement = """
    INSERT INTO "#{system_schema}"."database"
      ("otp_app", "env", "managed_by", "system_schema_version")
    VALUES ($1, $2, $3, $4)
    """

    params = [
      marker.otp_app,
      marker.env,
      marker.managed_by,
      marker.system_schema_version
    ]

    {:ok, _result} = Connection.query(insert_statement, params)

    :ok
  end

  # A required add with a declared default applies as add-nullable, parameterized fill,
  # then tighten - so existing rows receive the default and the DDL never carries values.
  defp apply_op(%{op: :add_column} = op, mapping) do
    case op_fill(op, mapping) do
      :none ->
        execute_statements(DDL.statements(op))

      {:ok, encoded_value} ->
        nullable_definition = %{op.definition | null: true}
        execute_statements(DDL.statements(%{op | definition: nullable_definition}))
        fill_column(op.table, op.column, encoded_value)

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

  # Pure null-tightening with a declared default fills the NULLs first - a combined
  # type change never fills (the default holds a new-type value, the column still has
  # the old type), so pre-flight lets only NULL-free combined changes through.
  defp apply_op(%{op: :alter_column} = op, mapping) do
    # A type change can convert two values to one, so it asks about the unique indexes
    # standing over the column right before it applies.
    Preflight.check_cast!(op)

    case op_fill(op, mapping) do
      :none ->
        :ok

      # Only when a row holds NULL: an enum value this run added can't be used, not even as the
      # parameter of an UPDATE that matches no row, and the rebuild of its type before this op,
      # which makes it usable, is skipped when there are none.
      {:ok, encoded_value} ->
        if nulls?(op.table, op.column), do: fill_nulls!(op, encoded_value, mapping)
    end

    execute_statements(DDL.statements(op))
  end

  # Asked again here, with the run's added columns in place: one filled with its default, or one
  # left NULL in every row, can make rows repeat a key the preflight could not ask about. A
  # tightening fill is asked about before it runs (see Preflight.check_fill!/4).
  defp apply_op(%{op: :create_index, unique: true} = op, _mapping) do
    Preflight.check_unique_index!(op)

    execute_statements(DDL.statements(op))
  end

  # A rebuild making an added enum value usable for a fill of the rows holding NULL in a column does
  # nothing when no row does: the fill after it doesn't run then either, and the rewrite would be
  # for nothing - see Hologram.DB.EnumRebuild.
  defp apply_op(%{op: :rebuild_enum_type, nulls_in: {table, column}} = op, _mapping) do
    if nulls?(table, column), do: execute_statements(DDL.statements(op))
  end

  defp apply_op(op, _mapping), do: execute_statements(DDL.statements(op))

  # The indexes the model leaves to the plan, which the context carries (see
  # Hologram.DB.reconciliation_context/0) - or, for a context built without one, as the tests
  # build theirs, the ones the framework's own lookups need.
  defp index_plan(%{plan: plan}), do: plan

  defp index_plan(context), do: IndexPlan.framework_plan(context.mapping)

  defp apply_ops(ops, mapping) do
    Enum.each(ops, &apply_op(&1, mapping))
  end

  # An update slipping between the read and the companion write would get its fresh companion
  # value overwritten from the stale read. The table locks of reconcile/1 and of the migrator keep
  # it out, and the row locks do so without them.
  # sobelow_skip ["SQL.Query"]
  defp backfill_companion!(table, companion_name, source_name, derive) do
    select_sql =
      ~s(SELECT "id", #{Mapper.quote_identifier(source_name)} FROM #{qualified_table(table)} FOR UPDATE)

    update_sql =
      ~s(UPDATE #{qualified_table(table)} SET #{Mapper.quote_identifier(companion_name)} = $1 WHERE "id" = $2)

    {:ok, %{rows: rows}} = Connection.query(select_sql, [])

    Enum.each(rows, fn
      [_id, nil] ->
        :ok

      [id, value] ->
        {:ok, _result} = Connection.query(update_sql, [derive.(value), id])
    end)
  end

  defp backfill_op!(op, mapping) do
    {_entity_type, entity_mapping} =
      Enum.find(mapping, fn {_entity_type, table_mapping} -> table_mapping.table == op.table end)

    column = Enum.find(entity_mapping.columns, &(&1.name == op.column))

    case column do
      %{source: {kind, attribute_name}} when kind in [:search_key, :sort_key] ->
        source_column =
          Enum.find(entity_mapping.columns, &(&1.source == {:attribute, attribute_name}))

        derive = if kind == :sort_key, do: &SortKey.compute/1, else: &SortKey.search_key/1

        backfill_companion!(entity_mapping.table, column.name, source_column.name, derive)

      _other_column ->
        :ok
    end
  end

  defp check_alien!(%{op: :drop_column} = op, registry) do
    if {:column, op.table, op.column} not in registry do
      raise_alien!(~s(column "#{op.column}" on table "#{op.table}"))
    end
  end

  defp check_alien!(%{op: :drop_enum_type} = op, registry) do
    if {:enum, nil, op.enum_type} not in registry do
      raise_alien!(~s(enum type "#{op.enum_type}"))
    end
  end

  defp check_alien!(%{op: :drop_foreign_key} = op, registry) do
    if {:constraint, op.table, op.constraint} not in registry do
      raise_alien!(~s(constraint "#{op.constraint}" on table "#{op.table}"))
    end
  end

  defp check_alien!(%{op: :drop_index} = op, registry) do
    index = op.index

    if not Enum.any?(registry, &match?({:index, _table_name, ^index}, &1)) do
      raise_alien!(~s(index "#{op.index}"))
    end
  end

  defp check_alien!(%{op: :drop_table} = op, registry) do
    if {:table, nil, op.table} not in registry do
      raise_alien!(~s(table "#{op.table}"))
    end
  end

  # Renaming an object the registry doesn't know would adopt it under a derived name - an index,
  # a join-shaped table or an enum type made by hand that the model happens to match - so it
  # raises as its drop would.
  defp check_alien!(%{op: :rename_enum_type} = op, registry) do
    check_alien!(%{op: :drop_enum_type, enum_type: op.from}, registry)
  end

  defp check_alien!(%{op: :rename_index} = op, registry) do
    check_alien!(%{op: :drop_index, index: op.from}, registry)
  end

  defp check_alien!(%{op: :rename_table} = op, registry) do
    check_alien!(%{op: :drop_table, table: op.from}, registry)
  end

  defp check_alien!(_op, _registry), do: :ok

  defp check_aliens!(ops, registry) do
    Enum.each(ops, &check_alien!(&1, registry))
  end

  defp check_guard_facts!(marker, context) do
    cond do
      marker.otp_app != context.otp_app ->
        raise "the configured database belongs to app \"#{marker.otp_app}\" - " <>
                "the current app is \"#{context.otp_app}\" - " <>
                "point the config at the right database"

      marker.env != context.env ->
        raise "the configured database belongs to the \"#{marker.env}\" env - " <>
                "the current env is \"#{context.env}\" - " <>
                "the config points at another env's database"

      marker.managed_by != "reconciliation" ->
        raise "the configured database is managed by #{marker.managed_by} - " <>
                "schema reconciliation never touches it"

      true ->
        :ok
    end
  end

  defp check_marker!(context) do
    marker = existing_marker()

    if marker == nil do
      raise_not_managed!()
    end

    check_guard_facts!(marker, context)
    check_system_schema_version!(marker, context)

    :managed
  end

  # A marker left beside one Hologram schema still says whose database it is, so a marker of
  # another app, env or mechanism is refused as that.
  @spec check_partial!(%{atom => any}) :: no_return
  defp check_partial!(context) do
    marker = existing_marker()

    if marker != nil do
      check_guard_facts!(marker, context)
    end

    raise_not_managed!()
  end

  defp claim(context) do
    check_encoding!()

    {:ok, _result} = Connection.query(~s(CREATE SCHEMA "#{Mapper.system_schema()}"))
    {:ok, _result} = Connection.query(~s(CREATE SCHEMA "#{Mapper.data_schema()}"))

    context
    |> Map.get(:mapping, %{})
    |> Map.keys()
    |> create_system_tables()

    write_marker(%{
      otp_app: context.otp_app,
      env: context.env,
      managed_by: "reconciliation",
      system_schema_version: system_schema_version(context)
    })

    :claimed
  end

  # Every companion of the given column, as ops naming them.
  defp companion_ops(mapping, table, column_name) do
    {_entity_type, %{columns: columns}} =
      Enum.find(mapping, fn {_entity_type, table_mapping} -> table_mapping.table == table end)

    case Enum.find(columns, &(&1.name == column_name)) do
      %{source: {:attribute, name}} ->
        for %{source: {_kind, ^name}} = column <- columns, Mapper.derived?(column) do
          %{table: table, column: column.name}
        end

      _other_column ->
        []
    end
  end

  # Everything past the guard: upgrade the system tables, then converge hologram_data to the
  # mapping. Returns the applied ops and the system table versions upgraded to.
  defp converge!(context) do
    upgraded = upgrade_in_transaction!(context)

    # This transaction writes no oplog row, so the labels are committed before they're used.
    context.mapping
    |> Map.keys()
    |> add_oplog_entity_types()

    actual = Introspection.schema()
    target = Schema.from_mapping(context.mapping, index_plan(context))

    {renames, diff_changes} =
      actual
      |> Schema.diff(target)
      |> Enum.split_with(&(&1.op in @rename_ops))

    {changes, _added} =
      EnumRebuild.insert(
        diff_changes,
        MapSet.new(),
        fn -> target end,
        &enum_uses(&1, context.mapping)
      )

    # The renames register before the changes' alien check and apply before the preflight, so both
    # see what the renames leave - the changes name objects by their target names. A refusal still
    # rolls the renames back.
    check_aliens!(renames, registry())
    update_registry(renames)
    check_aliens!(changes, registry())

    # After the alien checks, so a table the run refuses to touch is never locked, and before the
    # renames, whose own locks a further one would be waited for under.
    lock_tables!(renames, changes, actual, context.mapping)

    apply_ops(renames, context.mapping)

    renamed = if renames == [], do: actual, else: Introspection.schema()

    Preflight.run!(changes, renamed, context.mapping)

    apply_ops(changes, context.mapping)

    # A companion this run adds is filled AFTER every op has applied, not at its own add: the
    # diff applies add_column before alter_column, so a source column being cast to text in the
    # same run still holds its old type when its companion lands.
    backfill_companions!(changes, context.mapping)

    update_registry(changes)

    # A rebuild made for a fill may have been skipped, and it removes and reorders no values, so it's
    # neither returned nor logged.
    applied_changes = Enum.reject(changes, &is_map_key(&1, :nulls_in))

    {renames ++ applied_changes, upgraded}
  end

  defp deregister(kind, table_name, name) do
    statement = """
    DELETE FROM "#{Mapper.system_schema()}"."reconciled_schema_object"
    WHERE "kind" = $1 AND "table_name" IS NOT DISTINCT FROM $2 AND "name" = $3
    """

    {:ok, _result} = Connection.query(statement, [Atom.to_string(kind), table_name, name])

    :ok
  end

  defp drop_system_index_statement(name) do
    ~s(DROP INDEX CONCURRENTLY "#{Mapper.system_schema()}".#{Mapper.quote_identifier(name)})
  end

  # The enum values an op uses, as pairs of a type and a value. A tightening's fill of a column of
  # another type gives a pair no enum type has. An added column's enum type is new, so an add uses no
  # value added to a standing one, unless a column dropped by hand left its type behind.
  defp enum_uses(%{op: :alter_column} = op, mapping) do
    case op_fill(op, mapping) do
      :none -> []
      {:ok, value} -> [{op.after.type, value}]
    end
  end

  defp enum_uses(_op, _mapping), do: []

  defp execute_statements(statements) do
    Enum.each(statements, fn statement ->
      {:ok, _result} = Connection.query(statement)
    end)
  end

  defp execute_upgrade_statement!(statement, version) do
    case Connection.query(statement) do
      {:ok, _result} ->
        :ok

      {:error, error} ->
        raise "upgrading the system tables to layout version #{version} failed - " <>
                Exception.message(error)
    end
  end

  defp fill_column(table, column, encoded_value) do
    fill_statement = DDL.fill_statement(table, column)

    {:ok, _result} = Connection.query(fill_statement, [encoded_value])
  end

  # The unique keys are asked about before the fill: under a unique index that stands, a fill making
  # rows repeat a key would fail in PostgreSQL.
  defp fill_nulls!(op, encoded_value, mapping) do
    Preflight.check_fill!(mapping, op.table, op.column, encoded_value)
    fill_column(op.table, op.column, encoded_value)

    # The filled rows held no value, so their companions are NULL too - and a string's
    # equality reads its sort key, so a row left without one would match no `==`.
    mapping
    |> companion_ops(op.table, op.column)
    |> Enum.each(&backfill_op!(&1, mapping))
  end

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

  defp literal(value), do: "'" <> String.replace(value, "'", "''") <> "'"

  # Every table the run's ops change, before the first of them: what the preflight and the fills
  # read then holds until the commit. The companions filled after the ops are an op of their own
  # here.
  defp lock_tables!(renames, changes, actual, mapping) do
    added_columns = Enum.filter(changes, &match?(%{op: :add_column}, &1))
    fill_op = %{op: :fill_companions, columns: added_columns, mapping: mapping}

    changes
    |> Enum.flat_map(&with_fills(&1, mapping))
    |> then(&Enum.concat([renames, &1, [fill_op]]))
    |> TableLock.plan(actual)
    |> TableLock.lock!()
  end

  defp log_notable_op(%{op: :drop_column} = op, _mapping) do
    Logger.warning(
      ~s(Hologram: schema reconciliation dropped column "#{op.column}" on table "#{op.table}")
    )
  end

  defp log_notable_op(%{op: :drop_enum_type} = op, _mapping) do
    Logger.warning(~s(Hologram: schema reconciliation dropped enum type "#{op.enum_type}"))
  end

  defp log_notable_op(%{op: :drop_table} = op, _mapping) do
    Logger.warning(~s(Hologram: schema reconciliation dropped table "#{op.table}"))
  end

  defp log_notable_op(%{op: :rebuild_enum_type} = op, _mapping) do
    Logger.warning(~s(Hologram: schema reconciliation rebuilt enum type "#{op.enum_type}"))
  end

  # A join table rename is a guess - the pairing can't tell a renamed relationship from one
  # deleted and another added between the same two tables - so it is logged like the drops,
  # naming the relationship that now holds the links.
  defp log_notable_op(%{op: :rename_table} = op, mapping) do
    {entity_type, relationship} =
      Enum.find_value(mapping, fn {entity_type, entity_mapping} ->
        Enum.find_value(entity_mapping.join_tables, fn join_table ->
          join_table.name == op.to && {entity_type, join_table.relationship}
        end)
      end)

    Logger.warning(
      ~s(Hologram: schema reconciliation renamed join table "#{op.from}" to "#{op.to}", ) <>
        "keeping its links. If relationship #{inspect(relationship)} of #{inspect(entity_type)} " <>
        "is a new relationship, not a rename, delete its links or reset the database"
    )
  end

  defp log_notable_op(_op, _mapping), do: :ok

  # A replaced enum type is renamed aside before it drops, so its drop is logged under the name
  # the developer knows. A rename pairing two types never targets a dropped one.
  defp log_notable_ops(ops, mapping) do
    original_names =
      for %{op: :rename_enum_type, from: from, to: to} <- ops, into: %{}, do: {to, from}

    Enum.each(ops, fn
      %{op: :drop_enum_type, enum_type: name} = op when is_map_key(original_names, name) ->
        log_notable_op(%{op | enum_type: original_names[name]}, mapping)

      op ->
        log_notable_op(op, mapping)
    end)
  end

  defp marker_table_exists? do
    statement = """
    SELECT 1
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = '#{Mapper.system_schema()}' AND c.relname = 'database' AND c.relkind = 'r'
    """

    {:ok, %{rows: rows}} = Connection.query(statement)

    rows != []
  end

  defp nulls?(table, column) do
    statement = DDL.null_exists_statement(table, column)
    {:ok, %{rows: [[nulls?]]}} = Connection.query(statement)

    nulls?
  end

  # The encoded declared default the given op fills rows with, or :none.
  defp op_fill(%{op: :add_column, definition: %{null: false}} = op, mapping) do
    Preflight.fill_value(mapping, op.table, op.column)
  end

  defp op_fill(
         %{
           op: :alter_column,
           before: %{null: true, type: type},
           after: %{null: false, type: type}
         } =
           op,
         mapping
       ) do
    Preflight.fill_value(mapping, op.table, op.column)
  end

  defp op_fill(_op, _mapping), do: :none

  defp oplog_entity_type_labels(entity_types) do
    entity_types
    |> Enum.map(&Codec.encode_enum_value/1)
    |> Enum.sort()
  end

  defp raise_alien!(description) do
    raise "unknown #{description} in the #{Mapper.data_schema()} schema - " <>
            "this schema is derived from the data model - " <>
            "move the object to another schema or remove it"
  end

  @spec raise_not_managed!() :: no_return
  defp raise_not_managed! do
    raise "the configured database contains Hologram schemas but no managed-database " <>
            "marker - it is not managed by schema reconciliation - drop the " <>
            ~s("#{Mapper.system_schema()}" and "#{Mapper.data_schema()}" schemas or point the config ) <>
            "at another database"
  end

  defp qualified_table(table) do
    ~s("#{Mapper.data_schema()}".#{Mapper.quote_identifier(table)})
  end

  # A run that changes no schema records too: a model can change without its schema changing.
  #
  # Runs after the run's transaction, which holds the locks of its DDL until it ends: recording
  # waits for a writer that is recording the same model, and that writer can need a table locked
  # there, so the two would deadlock. A write landing in between records the model itself (see
  # Hologram.DB.Oplog.append/1).
  defp record_model(%{model: model} = context) do
    ModelHistory.record_model(model, context.hologram_version)
  end

  defp record_model(_context), do: :ok

  defp record_op(%{op: :add_column} = op), do: register(:column, op.table, op.column)

  defp record_op(%{op: :add_enum_value}), do: :ok

  defp record_op(%{op: :add_foreign_key} = op), do: register(:constraint, op.table, op.constraint)

  defp record_op(%{op: :alter_column}), do: :ok

  defp record_op(%{op: :create_enum_type} = op), do: register(:enum, nil, op.enum_type)

  defp record_op(%{op: :create_index} = op), do: register(:index, op.table, op.index)

  defp record_op(%{op: :create_table} = op) do
    register(:table, nil, op.table)

    op.columns
    |> Map.keys()
    |> Enum.each(&register(:column, op.table, &1))

    register(:constraint, op.table, op.primary_key.constraint)
  end

  defp record_op(%{op: :drop_column} = op), do: deregister(:column, op.table, op.column)

  defp record_op(%{op: :drop_enum_type} = op), do: deregister(:enum, nil, op.enum_type)

  defp record_op(%{op: :drop_foreign_key} = op) do
    deregister(:constraint, op.table, op.constraint)
  end

  defp record_op(%{op: :drop_index} = op) do
    statement = """
    DELETE FROM "#{Mapper.system_schema()}"."reconciled_schema_object"
    WHERE "kind" = 'index' AND "name" = $1
    """

    {:ok, _result} = Connection.query(statement, [op.index])

    :ok
  end

  defp record_op(%{op: :drop_table} = op) do
    statement = """
    DELETE FROM "#{Mapper.system_schema()}"."reconciled_schema_object"
    WHERE ("kind" = 'table' AND "name" = $1) OR "table_name" = $1
    """

    {:ok, _result} = Connection.query(statement, [op.table])

    :ok
  end

  defp record_op(%{op: :rebuild_enum_type}), do: :ok

  # Registered again rather than updated, so a stale row under the new name doesn't fail it. Only
  # when the registry had it under the old name: no alien check comes before this rename.
  defp record_op(%{op: :rename_constraint} = op) do
    statement = """
    DELETE FROM "#{Mapper.system_schema()}"."reconciled_schema_object"
    WHERE "kind" = 'constraint' AND "table_name" = $1 AND "name" = $2
    """

    {:ok, %{num_rows: deleted_count}} = Connection.query(statement, [op.table, op.from])

    if deleted_count > 0, do: register(:constraint, op.table, op.to), else: :ok
  end

  # A stale row under the new name goes first, so registration stays idempotent.
  defp record_op(%{op: :rename_enum_type} = op) do
    statement = """
    DELETE FROM "#{Mapper.system_schema()}"."reconciled_schema_object"
    WHERE "kind" = 'enum' AND "name" IN ($1, $2)
    """

    {:ok, _result} = Connection.query(statement, [op.from, op.to])

    register(:enum, nil, op.to)
  end

  defp record_op(%{op: :rename_enum_value}), do: :ok

  # By name alone, the way the alien check found it and a drop deregisters it: index names are
  # unique in the data schema, whatever table a row states. Every row under either name goes,
  # stale ones included, and the index registers again under its new name and table - so
  # registration stays idempotent.
  defp record_op(%{op: :rename_index} = op) do
    statement = """
    DELETE FROM "#{Mapper.system_schema()}"."reconciled_schema_object"
    WHERE "kind" = 'index' AND "name" IN ($1, $2)
    """

    {:ok, _result} = Connection.query(statement, [op.from, op.to])

    register(:index, op.table, op.to)
  end

  # The table's own row, and the table name in the rows of everything on it - its columns,
  # constraints and indexes move with it. Stale rows under the new name go first, so registration
  # stays idempotent.
  defp record_op(%{op: :rename_table} = op) do
    system_schema = Mapper.system_schema()

    stale_statement = """
    DELETE FROM "#{system_schema}"."reconciled_schema_object"
    WHERE ("kind" = 'table' AND "name" = $1) OR "table_name" = $1
    """

    table_statement = """
    UPDATE "#{system_schema}"."reconciled_schema_object"
    SET "name" = $1
    WHERE "kind" = 'table' AND "name" = $2
    """

    table_name_statement = """
    UPDATE "#{system_schema}"."reconciled_schema_object"
    SET "table_name" = $1
    WHERE "table_name" = $2
    """

    {:ok, _result} = Connection.query(stale_statement, [op.to])
    {:ok, _result} = Connection.query(table_statement, [op.to, op.from])
    {:ok, _result} = Connection.query(table_name_statement, [op.to, op.from])

    :ok
  end

  # Records the given system table layout version in the marker.
  defp record_system_schema_version(version) do
    statement = ~s(UPDATE "#{Mapper.system_schema()}"."database" SET "system_schema_version" = $1)
    {:ok, _result} = Connection.query(statement, [version])

    :ok
  end

  defp register(kind, table_name, name) do
    statement = """
    INSERT INTO "#{Mapper.system_schema()}"."reconciled_schema_object"
      ("kind", "table_name", "name")
    VALUES ($1, $2, $3)
    ON CONFLICT DO NOTHING
    """

    {:ok, _result} = Connection.query(statement, [Atom.to_string(kind), table_name, name])

    :ok
  end

  # Runs an upgrade step at boot, on a session with no transaction open (see
  # upgrade_system_tables!/1).
  defp run_boot_upgrade_step!({version, {:index, index}}) do
    case system_index_validity(index.name) do
      :valid ->
        :ok

      validity ->
        Logger.info(
          ~s(Hologram: building index "#{index.name}" on the system tables for layout version #{version}, which can take a while)
        )

        if validity == :invalid do
          index.name
          |> drop_system_index_statement()
          |> execute_upgrade_statement!(version)
        end

        index
        |> system_index_statement(true)
        |> execute_upgrade_statement!(version)
    end

    record_system_schema_version(version)
  end

  defp run_boot_upgrade_step!({version, statements}) do
    {:ok, :ok} = Connection.transaction(fn -> run_upgrade_step!({version, statements}) end)
    :ok
  end

  # Runs an upgrade step and records its version in the marker, in the caller's transaction.
  defp run_upgrade_step!({version, {:index, index}}) do
    index
    |> system_index_statement(false)
    |> execute_upgrade_statement!(version)

    record_system_schema_version(version)
  end

  defp run_upgrade_step!({version, statements}) do
    Enum.each(statements, &execute_upgrade_statement!(&1, version))
    record_system_schema_version(version)
  end

  # The statement building an index step's index - CONCURRENTLY at boot, plainly in a transaction.
  defp system_index_statement(index, concurrently?) do
    columns = Enum.map_join(index.columns, ", ", &Mapper.quote_identifier/1)

    concurrently = if concurrently?, do: "CONCURRENTLY ", else: ""

    ~s[CREATE INDEX #{concurrently}#{Mapper.quote_identifier(index.name)} ON "#{Mapper.system_schema()}".#{Mapper.quote_identifier(index.table)} (#{columns})]
  end

  # Whether hologram_system has an index of the given name, and whether it's valid: :absent,
  # :invalid (left by a CONCURRENTLY build that failed) or :valid.
  defp system_index_validity(name) do
    statement = """
    SELECT i."indisvalid"
    FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class c ON c."oid" = i."indexrelid"
    JOIN pg_catalog.pg_namespace n ON n."oid" = c."relnamespace"
    WHERE n."nspname" = $1 AND c."relname" = $2
    """

    case Connection.query(statement, [Mapper.system_schema(), name]) do
      {:ok, %{rows: []}} -> :absent
      {:ok, %{rows: [[false]]}} -> :invalid
      {:ok, %{rows: [[true]]}} -> :valid
    end
  end

  # Control-plane bookkeeping DDL - static and framework-owned, never model-derived. A change to
  # it also takes an upgrade step - see system_schema_upgrades/0.
  #
  # The database table is the managed-database marker (single row, written by write_marker/1 at
  # the claim) - the reconciled_schema_object table is the registry of the objects schema
  # reconciliation created, each with the table it is on, which a table and an enum don't have -
  # the migration table records the applied migration versions - the data_model table keeps the
  # definition of each data model under its digest (see `Hologram.DB.ModelHistory`) -
  # the oplog table records the effect each write had, written in the writing transaction and read
  # by the dispatcher -
  # the write_batch table records each batch of client writes the server ANSWERED, by the
  # replica that sent it and that replica's sequence number, and by the batch's own id. Either key
  # stops a second record, and the id is what answers a batch arriving twice, under whichever
  # replica. The table also keeps a refused batch's writes as they arrived, since its rows reached
  # no log.
  #
  # The rejected_writes column is filled for a refused batch only. A batch that LANDED has its rows
  # in the oplog under the same replica and number, so keeping them here would keep every write
  # twice - a refused batch's rows are nowhere else, which is what this column is for. A refused
  # batch's claim rolls back with its transaction, and its row is written afterwards, on its own
  # statement.
  #
  # The oplog is read in seq order, up to the serial every save at or below has ended at (see
  # `Hologram.Sync.FinalLimit`), so a row whose transaction is still open is never passed. The
  # transaction_id column, defaulted to the writing transaction's own id, and server_written_at
  # tell an entry from a later one given the same seq after the server lost the first's commit.
  #
  # The oplog's written_at and server_written_at have no default: the app server gives them, so
  # server_written_at is the time the row itself got from the change. The writer's time is never moved
  # to match the row's updated_at, which keeps the later time.
  #
  # The migration table's seq is the order the files ran in, which differs from version when an older
  # file is merged late. It only goes up, since files run one at a time under the migration lock, and
  # it can have gaps, since a number taken by a transaction that didn't commit isn't used again. What
  # runs next is still decided by version.
  #
  # The data_model table's id can have gaps too: a rolled back transaction leaves one, and so do two
  # nodes recording the same new model at once, which each take a number while only one row is kept.
  #
  # The marker's local_database_rebuild columns count the rebuilds of the browsers' local databases
  # and hold whether the last boot had the option on (see `Hologram.Sync.Rebuild`).
  #
  # The oplog's new_data column holds what a change wrote, and old_data what it replaced or removed.
  # An update has only its changed to-one references in old_data, which is what points sync at the
  # rows a move took a row away from, so it's NULL for an update that changed none. An update a
  # migration made by dropping fields is the exception: its new_data is empty and its old_data holds
  # the values the dropped fields held. So is one a migration made by filling fields, whose old_data
  # holds only the references it knows were nil: of to-ones the migration added, or filled only
  # where they held nil.
  #
  # The oplog's replica_id and write_batch_seq columns name the batch of client writes that wrote the
  # row, by the replica_id and seq of its write_batch row. Both are NULL for a change made outside a
  # batch. The batch's own id must never get into the oplog: for a batch with no actor it's the only
  # proof that a resend is its sender's.
  #
  # The oplog's job_type, job_id and job_attempt columns name the job whose code wrote the row, and
  # which attempt of it (see `Hologram.Job.Ref`). All three are NULL for any other change, like
  # Hologram's own update claiming a job or recording how its run ended.
  #
  # The oplog's authority column says how the write got through access control (see
  # `Hologram.DB.Authority`). It has no default, so a write that names none fails. Its type and the
  # op column's are enums for the same reason as the type of the marker's managed_by column, below.
  #
  # The oplog's entity_type column has an enum of the entity types the app has had, jobs and the role
  # grants' included, and job_type has the same one. It only grows (see add_oplog_entity_types/1),
  # since the rows of a type that was renamed or deleted keep its old name.
  #
  # The oplog's data_model_id is the id of a data_model row. No foreign key ties it, or another table's
  # data_model_digest, to the data_model table: checking one locks the model's row, the same row for
  # every write of the fleet.
  #
  # A unique index on the constant true keeps its table at one row, since every row has the same
  # value in it. Its name has no middle part: names follow <table>_<columns>_$uidx, and it covers no
  # column.
  #
  # The marker's managed_by column has a fixed set of values, so its type is an enum, named
  # <table>_<column>_$enum as in entity tables, and PostgreSQL refuses any other value. A later
  # value is added with ALTER TYPE ... ADD VALUE. An upgrade step can run that, but nothing can use
  # the new value until the transaction that added it commits. At boot that's the step's own, so a
  # later step can use it, but reconciliation runs every pending step in one transaction, so there
  # no later step can.
  #
  # The draft table holds the migration draft the dev database last applied, app/migrations/draft.ex:
  # its ops whole, the text of its file and the digest of the model it left. It has one row at most,
  # replaced each time more of the draft applies. Unlike the migration table it has no version, and
  # it's dev's alone: the build refuses a draft anywhere else.
  #
  # The database, draft and reconciled_schema_object tables have no primary key: the first two have
  # one row, and a key can't cover the third's table_name, which can be NULL. With a publication for
  # all tables, PostgreSQL refuses updates and deletes on a table it can't identify the rows of, so
  # the three have the replica identity FULL, which identifies a row by all its columns. The table of the sync token
  # renewed on write loss has no key either and needs none of this: it's unlogged, so it's never
  # published.
  #
  # Every environment gets the same tables, and which of them a database uses follows
  # from how it is managed: reconciliation writes the registry and never the migration
  # table, the migration applier the other way around. One schema everywhere keeps
  # existence checks and the framework's own system-table evolution uniform.
  defp system_statements(entity_types) do
    system_schema = Mapper.system_schema()

    entity_type_labels =
      entity_types
      |> oplog_entity_type_labels()
      |> Enum.map_join(", ", &literal/1)

    [
      """
      CREATE TYPE "#{system_schema}"."database_managed_by_$enum"
      AS ENUM ('migrations', 'reconciliation')
      """,
      """
      CREATE TABLE "#{system_schema}"."database" (
        "otp_app" text NOT NULL,
        "env" text NOT NULL,
        "managed_by" "#{system_schema}"."database_managed_by_$enum" NOT NULL,
        "system_schema_version" integer NOT NULL,
        "local_database_rebuild_seq" integer NOT NULL DEFAULT 0,
        "local_database_rebuild_enabled" boolean NOT NULL DEFAULT false
      )
      """,
      # Loading a data-only dump into a database that's already set up would add a second row, and
      # then there are two answers to whose database it is.
      """
      CREATE UNIQUE INDEX "database_$uidx" ON "#{system_schema}"."database" ((true))
      """,
      """
      ALTER TABLE "#{system_schema}"."database" REPLICA IDENTITY FULL
      """,
      """
      CREATE SEQUENCE "#{system_schema}"."migration_seq_$seq" AS integer
      """,
      """
      CREATE TABLE "#{system_schema}"."migration" (
        "version" bigint NOT NULL,
        "seq" integer NOT NULL
          DEFAULT pg_catalog.nextval('"#{system_schema}"."migration_seq_$seq"'::pg_catalog.regclass),
        "applied_at" timestamptz NOT NULL,
        "hologram_version" text NOT NULL,
        "source_code" text,
        "ops" jsonb NOT NULL,
        "data_model_digest" bytea NOT NULL,
        CONSTRAINT "migration_$pk" PRIMARY KEY ("version"),
        CONSTRAINT "migration_seq_$uidx" UNIQUE ("seq")
      )
      """,
      """
      ALTER SEQUENCE "#{system_schema}"."migration_seq_$seq"
      OWNED BY "#{system_schema}"."migration"."seq"
      """,
      """
      CREATE TABLE "#{system_schema}"."draft" (
        "ops" jsonb NOT NULL,
        "source_code" text,
        "applied_at" timestamptz NOT NULL,
        "hologram_version" text NOT NULL,
        "data_model_digest" bytea NOT NULL
      )
      """,
      """
      CREATE UNIQUE INDEX "draft_$uidx" ON "#{system_schema}"."draft" ((true))
      """,
      """
      ALTER TABLE "#{system_schema}"."draft" REPLICA IDENTITY FULL
      """,
      """
      CREATE SEQUENCE "#{system_schema}"."data_model_id_$seq" AS integer
      """,
      """
      CREATE TABLE "#{system_schema}"."data_model" (
        "id" integer NOT NULL
          DEFAULT pg_catalog.nextval('"#{system_schema}"."data_model_id_$seq"'::pg_catalog.regclass),
        "digest" bytea NOT NULL,
        "recorded_at" timestamptz NOT NULL,
        "hologram_version" text NOT NULL,
        "definition" jsonb NOT NULL,
        CONSTRAINT "data_model_$pk" PRIMARY KEY ("id"),
        CONSTRAINT "data_model_digest_$uidx" UNIQUE ("digest")
      )
      """,
      """
      ALTER SEQUENCE "#{system_schema}"."data_model_id_$seq"
      OWNED BY "#{system_schema}"."data_model"."id"
      """,
      # In the database, for whoever reads the table without this code.
      """
      COMMENT ON COLUMN "#{system_schema}"."data_model"."digest" IS
      'Calculated from the Elixir value of the data model, not from the JSON in definition, so hashing definition does not give it.'
      """,
      """
      CREATE TYPE "#{system_schema}"."oplog_op_$enum"
      AS ENUM ('create', 'update', 'delete', 'add_relationship', 'delete_relationship')
      """,
      """
      CREATE TYPE "#{system_schema}"."oplog_authority_$enum"
      AS ENUM ('rules', 'trust', 'outside_session', 'creator_grant', 'migration', 'framework')
      """,
      """
      CREATE TYPE "#{system_schema}"."oplog_entity_type_$enum" AS ENUM (#{entity_type_labels})
      """,
      """
      CREATE SEQUENCE "#{system_schema}"."oplog_seq_$seq"
      """,
      # Every serial comes from here, so no save can hold one without holding the lock (see
      # `Hologram.DB.Oplog.serial_lock_key/0`). The lock is taken per serial because a rolled back
      # savepoint gives it up. A function call rather than a subquery, so that an update waiting
      # for a row's lock takes its serial again once it holds it.
      #
      # The first serial also takes the lowest-serial lock, keyed by that serial (see
      # `Hologram.DB.Oplog.lowest_serial_in_flight/0`), and marks the transaction as holding it in a
      # transaction-local setting, so later serials cost one read of it. A rolled back savepoint
      # undoes the lock and the mark together, so the next serial takes it again, and a released
      # one hands both to its parent: every serial a running save can still commit is at or above
      # its lowest-serial lock. An unset setting reads as NULL, and as '' once set on the connection
      # and undone, by a rolled back savepoint or the end of an earlier transaction.
      """
      CREATE FUNCTION "#{system_schema}"."next_oplog_seq"() RETURNS bigint
      LANGUAGE plpgsql VOLATILE AS $body$
      DECLARE
        next_serial bigint;
      BEGIN
        PERFORM pg_catalog.pg_advisory_xact_lock_shared((#{Oplog.serial_lock_key()})::bigint);
        next_serial := pg_catalog.nextval('"#{system_schema}"."oplog_seq_$seq"'::pg_catalog.regclass);

        IF pg_catalog.current_setting('hologram.lowest_serial', true) IS DISTINCT FROM 'locked'
           AND next_serial < (#{Oplog.lowest_serial_lock_capacity()})::bigint THEN
          PERFORM pg_catalog.pg_advisory_xact_lock_shared(
            (#{Oplog.lowest_serial_lock_base()})::bigint | next_serial
          );

          PERFORM pg_catalog.set_config('hologram.lowest_serial', 'locked', true);
        END IF;

        RETURN next_serial;
      END
      $body$
      """,
      """
      CREATE TABLE "#{system_schema}"."oplog" (
        "seq" bigint NOT NULL DEFAULT "#{system_schema}"."next_oplog_seq"(),
        "transaction_id" xid8 NOT NULL DEFAULT pg_current_xact_id(),
        "written_at" timestamptz NOT NULL,
        "server_written_at" timestamptz NOT NULL,
        "actor_id" uuid,
        "replica_id" uuid,
        "write_batch_seq" bigint,
        "job_type" "#{system_schema}"."oplog_entity_type_$enum",
        "job_id" uuid,
        "job_attempt" integer,
        "authority" "#{system_schema}"."oplog_authority_$enum" NOT NULL,
        "data_model_id" integer NOT NULL,
        "op" "#{system_schema}"."oplog_op_$enum" NOT NULL,
        "entity_type" "#{system_schema}"."oplog_entity_type_$enum" NOT NULL,
        "entity_id" uuid NOT NULL,
        "new_data" jsonb,
        "old_data" jsonb,
        CONSTRAINT "oplog_$pk" PRIMARY KEY ("seq"),
        CONSTRAINT "oplog_write_batch_$check"
          CHECK (num_nulls("replica_id", "write_batch_seq") IN (0, 2)),
        CONSTRAINT "oplog_job_$check"
          CHECK (num_nulls("job_type", "job_id", "job_attempt") IN (0, 3))
      )
      """,
      """
      ALTER SEQUENCE "#{system_schema}"."oplog_seq_$seq" OWNED BY "#{system_schema}"."oplog"."seq"
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."oplog"."transaction_id" IS
      'PostgreSQL''s ID of the transaction that wrote the row. It can repeat after a restore on another PostgreSQL server.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."oplog"."written_at" IS
      'When the writer made the change. The browser''s time for a change made there, also when it was offline, and the app server''s time for any other change and for cancelling a job.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."oplog"."server_written_at" IS
      'When the server made the change, by the app server''s clock.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."oplog"."replica_id" IS
      'The replica whose write batch made the change, as in write_batch. Empty for a change made outside a batch.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."oplog"."write_batch_seq" IS
      'The batch''s number among its replica''s batches, which is seq in write_batch. Empty for a change made outside a batch.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."oplog"."job_type" IS
      'The type of the job whose code made the change. Empty for a change made outside a job''s code, like Hologram''s own update when a job starts or ends.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."oplog"."job_id" IS
      'The ID of the job whose code made the change. Empty when job_type is.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."oplog"."job_attempt" IS
      'Which attempt of the job made the change, 1 for the first. Two attempts can overlap. Empty when job_type is.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."oplog"."new_data" IS
      'What the change wrote. All fields the app declared for a create, the changed fields for an update (none for one a migration made by dropping fields), relationship and target_id for an add_relationship. Empty for a delete and a delete_relationship. The entity''s ID and times are left out.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."oplog"."old_data" IS
      'What the change replaced or removed. All fields the app declared and the entity''s four times for a delete, the old values of the changed references for an update that changed any (for an update a migration made by filling fields, only the ones of to-ones it added or filled only where they held nil, which were nil), the values the dropped fields held for an update a migration made by dropping fields, relationship and target_id for a delete_relationship. Empty for a create and an add_relationship. The entity''s ID is left out.'
      """,
      # A row's entries from a seq up (see system_schema_upgrades/0's step 4).
      """
      CREATE INDEX "oplog_entity_id_seq_$idx" ON "#{system_schema}"."oplog" ("entity_id", "seq")
      """,
      # One row, which all nodes share, holding one of the sync tokens (see
      # `Hologram.DB.Oplog.sync_tokens_digest/0`). It's renewed when PostgreSQL may have lost
      # writes: after a crash, on a promoted standby, after a physical backup of a running server is
      # restored, or when Hologram finds a loss itself (see
      # `Hologram.DB.Oplog.rotate_sync_tokens_digest/1`). Hologram can't always tell whether writes
      # were lost, so it's also renewed when none were. A clean restart keeps it, and so does
      # restoring a physical backup of a cleanly stopped server, which starts with no recovery.
      # Refreshing the view below by hand is what changes the digest then.
      #
      # Unlogged for what that does to it: PostgreSQL empties it after recovery from a crash, and a
      # promoted standby holds it empty. Seeded here, so a first round has nothing to write.
      """
      CREATE UNLOGGED TABLE "#{system_schema}"."sync_token_renewed_on_write_loss" (
        "value" uuid NOT NULL DEFAULT gen_random_uuid()
      )
      """,
      """
      CREATE UNIQUE INDEX "sync_token_renewed_on_write_loss_$uidx"
      ON "#{system_schema}"."sync_token_renewed_on_write_loss" ((true))
      """,
      """
      INSERT INTO "#{system_schema}"."sync_token_renewed_on_write_loss" DEFAULT VALUES
      """,
      # One row holding another of the sync tokens (see `Hologram.DB.Oplog.sync_tokens_digest/0`).
      # It's renewed when a dump is restored, and not by a crash or the other restores, which the
      # one above is for.
      #
      # A materialized view for what a dump does with it: it carries the query and not the row, and
      # the restore runs the query again.
      """
      CREATE MATERIALIZED VIEW "#{system_schema}"."sync_token_renewed_on_dump_restore"
      AS SELECT gen_random_uuid() AS "value"
      """,
      """
      CREATE TYPE "#{system_schema}"."write_batch_status_$enum" AS ENUM ('confirmed', 'rejected')
      """,
      # A batch that isn't rejected has no rejection columns. A rejected one has a reason and none of
      # a confirmed one's columns, and its write index and its writes can be empty.
      """
      CREATE TABLE "#{system_schema}"."write_batch" (
        "id" uuid NOT NULL,
        "processed_at" timestamptz NOT NULL,
        "actor_id" uuid,
        "replica_id" uuid NOT NULL,
        "seq" bigint NOT NULL,
        "data_model_digest" bytea NOT NULL,
        "status" "#{system_schema}"."write_batch_status_$enum",
        "translation" jsonb,
        "untranslated_values" jsonb,
        "overridden_values" jsonb,
        "replacement_values" jsonb,
        "rejection_write_index" integer,
        "rejection_reason" text,
        "rejected_writes" jsonb,
        "dropped_deletes" jsonb,
        CONSTRAINT "write_batch_$pk" PRIMARY KEY ("id"),
        CONSTRAINT "write_batch_replica_id_seq_$uidx" UNIQUE ("replica_id", "seq"),
        CONSTRAINT "write_batch_status_$check" CHECK (
          CASE WHEN "status" = 'rejected'
            THEN "rejection_reason" IS NOT NULL
              AND num_nonnulls("translation", "untranslated_values", "overridden_values", "replacement_values") = 0
            ELSE num_nonnulls("rejection_write_index", "rejection_reason", "rejected_writes") = 0
          END
        )
      )
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."id" IS
      'The batch''s ID, the same when another replica sends the batch again.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."processed_at" IS
      'When the server processed the batch, by the app server''s clock.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."actor_id" IS
      'The user who sent the batch. Empty for a visitor, and for a user whose ID isn''t an entity ID.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."replica_id" IS
      'The replica that sent the batch, which is one browser''s copy of the data.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."seq" IS
      'The batch''s number among its replica''s batches, which is the order the replica sends them in.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."data_model_digest" IS
      'The data model the batch was made under, which can be older than the server''s.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."status" IS
      'confirmed or rejected. Empty only inside the transaction that applies the batch.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."translation" IS
      'How a batch from an older data model was rewritten for the current one.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."untranslated_values" IS
      'Values of a batch from an older data model that weren''t saved, because the current data model has no place for them.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."overridden_values" IS
      'Values that weren''t saved because the database kept what it had. For a delete that lost to a newer edit, the entity''s fields, with empty values unless it''s a role grant.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."replacement_values" IS
      'What the browser puts in place of its own values.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."rejection_write_index" IS
      'The position of the write the batch was rejected for. Empty when the reason is about the whole batch.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."rejection_reason" IS
      'Why the batch was rejected.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."rejected_writes" IS
      'The writes of a rejected batch as they arrived, without the rest of the message.'
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."write_batch"."dropped_deletes" IS
      'The deletes the batch dropped, each as its entity type and ID, because they lost to a newer edit or to an entity pointed at the deleted one after the browser''s copy. Empty when it dropped none.'
      """,
      """
      CREATE TYPE "#{system_schema}"."reconciled_schema_object_kind_$enum"
      AS ENUM ('column', 'constraint', 'enum', 'index', 'table')
      """,
      """
      CREATE TABLE "#{system_schema}"."reconciled_schema_object" (
        "kind" "#{system_schema}"."reconciled_schema_object_kind_$enum" NOT NULL,
        "table_name" text,
        "name" text NOT NULL,
        CONSTRAINT "reconciled_schema_object_kind_table_name_name_$uidx"
          UNIQUE NULLS NOT DISTINCT ("kind", "table_name", "name"),
        CONSTRAINT "reconciled_schema_object_table_name_$check"
          CHECK (("table_name" IS NULL) = ("kind" IN ('table', 'enum')))
      )
      """,
      """
      COMMENT ON COLUMN "#{system_schema}"."reconciled_schema_object"."table_name" IS
      'The table a column, a constraint or an index is on. Empty for a table and for an enum.'
      """,
      """
      ALTER TABLE "#{system_schema}"."reconciled_schema_object" REPLICA IDENTITY FULL
      """
    ]
  end

  defp system_upgrades(context) do
    Map.get(context, :system_upgrades, system_schema_upgrades())
  end

  # Runs every pending system upgrade step in the caller's transaction, each recording its version in
  # the marker - an index step builds its index without CONCURRENTLY, which a transaction refuses.
  # Returns the versions applied, for log_system_upgrades/1 once the transaction commits.
  defp upgrade_in_transaction!(context) do
    context
    |> pending_system_upgrades()
    |> Enum.map(fn {version, _change} = step ->
      run_upgrade_step!(step)
      version
    end)
  end

  # The given op as TableLock.plan/2 takes it: marked with the default it fills rows with, and for a
  # tightening followed by the companions its fill writes.
  defp with_fills(op, mapping) do
    case {op_fill(op, mapping), op} do
      {:none, op} ->
        [op]

      {{:ok, value}, %{op: :add_column}} ->
        [Map.put(op, :backfill, value)]

      {{:ok, value}, %{op: :alter_column}} ->
        companions = companion_ops(mapping, op.table, op.column)

        [
          Map.put(op, :fill, value),
          %{op: :fill_companions, columns: companions, mapping: mapping}
        ]
    end
  end
end
