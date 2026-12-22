defmodule Hologram.DB.Oplog do
  @moduledoc false

  # The oplog: one row per entity-level effect, appended in the transaction that caused it,
  # so a write and the record of it either both land or neither does. What the rows are read for
  # is which entity types and attributes a transaction touched - the values a client is sent come
  # from reading the rows themselves afresh, never from here. That is what lets the log store a
  # write WHOLE, server-only values included: what may be shown is decided where a row meets the
  # wire, against the model of the moment, rather than by what was stored years earlier.
  #
  # What an effect wrote is in new_data, and what it replaced or removed is in old_data. What an
  # update's to-one references held before it is read from here too. It is never sent either: it
  # names the rows a move took the row away from, which are rows to look at again, and those are
  # read afresh like any other.
  #
  # What a migration's entries hold is read back too, for the writes of tabs built before it: the
  # values it removed and the fields it filled (see row_entries/2).
  #
  # What a delete removed is read back whole for one thing: bringing the row back, when a writer
  # points at it after it was deleted (see last_delete_after/5). Its values go into the row, not to
  # a client, and the row reaches the wire like any other, so its server-only values stay behind.
  #
  # A migration dropping fields logs an update per row that held a value in them, with an empty
  # new_data and those values in old_data. One filling or converting fields logs an update per row
  # it wrote, with the values the row holds once it's done, and only the old references it knows
  # were nil.

  alias Hologram.Auth.Context
  alias Hologram.DB.Authority
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.Entity.Model
  alias Hologram.Job.Ref, as: JobRef
  alias Hologram.WriteBatch.Ref, as: WriteBatchRef

  @channel "hologram_oplog"

  # The rows go in as a few arrays, so the number of parameters doesn't grow with them. This only
  # bounds how many rows one statement's message carries, for a write appending many effects, like the
  # delete of a row with thousands of edges.
  @max_rows_per_insert 5_000

  # The largest number the log's seq can be.
  @max_seq 9_223_372_036_854_775_807

  # The columns every read of effects ends with, after the seq, op, entity type, entity ID, new data
  # and old data.
  @event_tail ~s|"transaction_id", "data_model_id", "actor_id", "replica_id", "write_batch_seq", "server_written_at"|

  # The ops that take something away, which is in old_data. The others' data is in new_data.
  @removal_ops [:delete, :delete_relationship]

  @type log_entry :: %{
          seq: pos_integer,
          server_written_at: DateTime.t(),
          transaction_id: non_neg_integer
        }

  # An entry of one row (see `row_entries/2`). The digest is nil when the entry's model isn't recorded. The
  # late edits are those the record of the entry's batch has (see `Hologram.WriteBatch.Translation`).
  @type row_entry :: %{
          authority: Authority.t() | String.t(),
          data_model_digest: String.t() | nil,
          entity_type: module | String.t(),
          fields: list(String.t()),
          late_edits: list(map),
          new_data: map | nil,
          old_data: map | nil,
          op: atom,
          replica_id: String.t() | nil,
          seq: pos_integer,
          write_batch_seq: non_neg_integer | nil,
          written_at: DateTime.t()
        }

  @type place :: {non_neg_integer, non_neg_integer, integer}

  # Fixed application-defined key every save holds, shared, from before it takes its first serial
  # until it ends. Frozen forever: a node reading another key would not see the saves still
  # running. Provenance (for uniqueness, not for re-derivation): first 8 bytes of
  # md5("hologram_oplog_serial") as a signed 64-bit integer.
  @serial_lock_key -7_797_217_468_688_855_007

  # Fixed tag in the high 16 bits of the key a save holds, shared, from its first serial until it
  # ends, with the lowest serial it can still commit in the low 48 bits. Frozen forever, as the
  # serial lock key is. Provenance (for uniqueness, not for re-derivation): first 2 bytes of
  # md5("hologram_oplog_lowest_serial") as an unsigned 16-bit integer.
  @lowest_serial_lock_tag 8_093

  # How many bits of the lowest-serial lock's key carry the serial.
  @lowest_serial_bits 48

  # Fixed application-defined key a node holds, for its transaction, while it checks whether the
  # view holding the sync token renewed on a dump restore is filled and fills it. Provenance (for
  # uniqueness, not for re-derivation): first 8 bytes of
  # md5("hologram_sync_token_renewed_on_dump_restore") as a signed 64-bit integer.
  @dump_restore_token_lock_key 2_126_211_436_789_114_366

  @doc """
  Appends the given effects to the log in the caller's transaction, and wakes the dispatchers
  listening for them. Appending nothing does nothing. A large append goes in as several statements,
  all in the caller's transaction, and wakes the dispatchers once.

  The rows name the model they were written under by its ID, and it's recorded in the same
  transaction when it isn't yet (see `Hologram.DB.ModelHistory`), so a row in the log always has its
  model beside it. A transaction recording a model waits for one that is recording it already to end,
  and the two deadlock when the first then needs a row the second holds, which is why the boot and the
  reconciliation record the model ahead of the writes.

  An effect names its `:op`, the `:entity_type` and `:entity_id` it happened to, and what the op
  carries: `:new_data` for `:create` (every field the app declared) and `:update` (the changed ones),
  `:old_data` for `:delete` (every field the app declared and the row's four times, as the row held
  them when it was removed), `:relationship` and `:target_id` for the relationship ops, which are
  stored as the new data of an `:add_relationship` and the old data of a `:delete_relationship`.

  A create says what a row became and a delete says what it was, so a row that is gone stays
  readable for as long as the log keeps its entry.

  Every effect carries two times. `:written_at` is when the writer made the change, which for a change
  that brought the browser's time is that time, however long ago it was. It's never moved to match the
  row's `updated_at`, which keeps the later time. `:server_written_at` is the app server's time of the
  change, the one a create or an update gives the row. The two are equal for a change that brought no
  browser's time: one made by server code, or a job cancelled in a browser.

  An effect of a create or an update carries the `:seq` the statement writing the row took, so
  the row's number names its entry in the log. An edge or a delete has no row number to match and
  takes a serial here, and so does an update a migration makes by dropping, filling or converting
  fields (see `append_encoded/2`).

  An `:update` may carry `:old_data` too, the value each to-one reference it changed held before it,
  keyed by field - what points a reader at the rows the move took the row away from. An update
  changing no reference stores none.

  Every value the write set is stored, values of server_only attributes included: the log is kept
  for good, and what an attribute is allowed to show is a fact about the model NOW, which the wire
  applies when a row reaches it. Nothing reads a value from here to send it - the readers below
  take the KEYS, to know what moved, and the old references, to know which rows to look at again.
  `last_delete_after/5` reads values back to put a deleted row back, which then reaches the wire like
  any other row, and `row_entries/2` reads the ones a migration removed or filled, to translate the
  writes of tabs built before it.

  The acting user is read from the ambient context. A write without one records none: a visitor's,
  one server code makes outside a session, the framework's own. A write under a user id no user
  entity can have records none either.

  How the write got through access control is read from the ambient context too, and every effect
  of the append records it (see `Hologram.DB.Authority`).

  The batch of client writes being applied is read from the ambient context the same way, and an
  effect written outside one records none - a command's write, a seed's, the framework's own. It
  is what lets a client tell the effects of its own writes apart from everyone else's when they
  arrive on the stream.

  The job whose code is running is read from the ambient context too (see `Hologram.Job.Ref`), with
  its attempt. An effect written outside a job's code records none, like the updates Hologram makes
  when it claims a job and when it records how the run ended. A job cancelled by a job's code records
  the one whose code it was.
  """
  @spec append(list(map)) :: :ok
  def append([]), do: :ok

  def append(effects) do
    {data_model_digest, model} = Model.identified()
    batch = WriteBatchRef.get()
    job = JobRef.get()

    written = %{
      actor_id: Codec.encode(Context.actor_entity_id(), :id),
      authority: Authority.get(),
      data_model_digest: data_model_digest,
      job_attempt: job[:attempt],
      job_id: Codec.encode(job[:id], :id),
      job_type: job && Codec.encode_enum_value(job.type),
      replica_id: Codec.encode(batch[:replica_id], :uuid),
      write_batch_seq: batch[:seq]
    }

    effects
    |> Stream.map(&Map.merge(&1, %{new_data: new_data(&1), old_data: old_data(&1)}))
    |> insert_all(written, fn ->
      hologram_version = to_string(Application.spec(:hologram, :vsn))
      ModelHistory.record_model(data_model_digest, model, hologram_version)
    end)

    notify()
  end

  @doc """
  Appends one oplog entry for each of the given effects of a migration, in the caller's transaction,
  and announces them the way `append/1` does. The effects are shaped as `append/1` takes them, but
  their `:new_data` and `:old_data` are in JSON form already, since a migration's types need no
  compiled module here that could say how to encode them. The `:relationship` and the `:target_id` of
  a relationship op are in the one of the two its op fills (see `data/1`).

  The given data model digest is the one of the model the entries name, which the running model can
  be past: the model the migration leaves, or, for the entries of what it removes, the model before
  it, since those are written before its ops run, while every removed value is still there. The
  caller has recorded whichever model it names already, in the same transaction, and this raises
  when it isn't recorded. The entries carry no actor, no batch of client writes and no job, and their
  authority is the migration's.

  An update a migration makes by dropping fields has an empty `:new_data` and the values the fields
  held in its `:old_data`. One it makes by filling or converting fields has the values the row holds
  once the migration is done in its `:new_data`, and nil in its `:old_data` for each to-one it filled
  that it knows held nil, because the migration added it or filled only the rows holding nil, the
  only old references it still knows. Neither carries a `:seq`, each takes a serial here: the row
  keeps its number, since the migration isn't a write its revisions record.
  """
  @spec append_encoded(list(map), String.t()) :: :ok
  def append_encoded([], _data_model_digest), do: :ok

  def append_encoded(effects, data_model_digest) do
    written = %{
      actor_id: nil,
      authority: :migration,
      data_model_digest: data_model_digest,
      job_attempt: nil,
      job_id: nil,
      job_type: nil,
      replica_id: nil,
      write_batch_seq: nil
    }

    insert_all(effects, written, fn ->
      raise "can't write a migration's oplog entries - data model #{data_model_digest} isn't recorded"
    end)

    notify()
  end

  @doc """
  Returns the channel an append announces itself on, which is the one a listener waits on - the
  two cannot drift apart while they read it from here.
  """
  @spec channel() :: String.t()
  def channel, do: @channel

  @doc """
  Returns the data the given effect, as the readers below return it, has in the column its op fills:
  the new data of a create, an update or an added pair, the old data of a delete or a removed pair. It
  is nil when the effect was read without it.
  """
  @spec data(map) :: map | nil
  def data(%{op: op, old_data: old_data}) when op in @removal_ops, do: old_data

  def data(%{new_data: new_data}), do: new_data

  @doc """
  Returns the advisory lock key a save holds, shared, while it can still commit a serial.
  """
  @spec serial_lock_key() :: integer
  def serial_lock_key, do: @serial_lock_key

  @doc """
  Returns the key of the lowest-serial lock of serial 0. A save holds, shared, the key this plus the
  lowest serial it can still commit, taken with its first serial, and taken again with the next one
  when a rolled back savepoint gave it up (see `lowest_serial_in_flight/0`).
  """
  @spec lowest_serial_lock_base() :: integer
  def lowest_serial_lock_base, do: Bitwise.bsl(@lowest_serial_lock_tag, @lowest_serial_bits)

  @doc """
  Returns the first serial the lowest-serial lock's key can't carry. A save whose first serial is at
  or above it takes no lowest-serial lock.
  """
  @spec lowest_serial_lock_capacity() :: pos_integer
  def lowest_serial_lock_capacity, do: Bitwise.bsl(1, @lowest_serial_bits)

  @doc """
  Puts the row of the sync token renewed on write loss back, after a crash or a failover emptied
  its table. The row put back holds a new token. A row already there is left alone.

  Naming the index makes PostgreSQL refuse the insert while the index is missing, as it is during a
  restore. A row added then would collide with the restored one and leave the table with two, so
  this returns `:no_index` and adds nothing.
  """
  @spec ensure_sync_token_renewed_on_write_loss() :: :ok | :no_index
  def ensure_sync_token_renewed_on_write_loss do
    statement = """
    INSERT INTO "#{Mapper.system_schema()}"."sync_token_renewed_on_write_loss" DEFAULT VALUES
    ON CONFLICT ((true)) DO NOTHING
    """

    case Connection.query(statement) do
      {:ok, _result} -> :ok
      {:error, %Postgrex.Error{postgres: %{code: :invalid_column_reference}}} -> :no_index
      # Raised as it came, so the dispatcher can retry it on its next round.
      {:error, error} -> raise error
    end
  end

  @doc """
  Fills the view holding the sync token renewed on a dump restore (see `sync_tokens_digest/0`) when
  it's empty, as a schema-only restore leaves it, or one that died before its last step. Reading the
  digest of the sync tokens raises until it's filled. A view already filled is left alone, since
  filling it again renews the token.

  Nodes starting together take turns, so one that finds the view empty fills it before the next
  looks, and the next finds it filled.
  """
  @spec populate_sync_token_renewed_on_dump_restore() :: :ok
  def populate_sync_token_renewed_on_dump_restore do
    schema = Mapper.system_schema()

    statement = """
    DO $body$
    BEGIN
      PERFORM pg_catalog.pg_advisory_xact_lock(#{@dump_restore_token_lock_key});

      IF NOT (SELECT "relispopulated" FROM pg_catalog.pg_class
              WHERE "oid" = '"#{schema}"."sync_token_renewed_on_dump_restore"'::pg_catalog.regclass) THEN
        REFRESH MATERIALIZED VIEW "#{schema}"."sync_token_renewed_on_dump_restore";
      END IF;
    END
    $body$
    """

    {:ok, _result} = Connection.query(statement)

    :ok
  end

  @doc """
  Returns the log's entry at the given seq, or nil when it holds none, with the server run it was
  read in (see `serials_in_flight/0`).

  An entry is its seq, its transaction and the server's time of the change, which together tell it
  from a later entry given the same seq after the server lost the commit of the first.
  """
  @spec entry_at(non_neg_integer) :: {log_entry | nil, String.t() | nil}
  def entry_at(seq) do
    read_entry(~s|"seq" = $1|, seq)
  end

  @doc """
  Returns the log's last entry at or below the given seq, or nil when it holds none, with the server
  run it was read in (see `entry_at/1`).
  """
  @spec last_entry_through(non_neg_integer) :: {log_entry | nil, String.t() | nil}
  def last_entry_through(seq) do
    read_entry(~s|"seq" <= $1|, seq)
  end

  @doc """
  Returns the highest serial handed out so far, 0 before the first, the saves that were holding the
  serial lock right after, each named by its virtual transaction id, which tells a save from the
  next one on the same connection, and the server run both were read in, or nil when that can't be
  said.

  The serial is read first, and that order is what makes the answer safe (see
  `Hologram.Sync.FinalLimit`). A save takes the lock before its serial, so one holding a serial at
  or below the one read already held the lock, and is either among the saves read or has ended.
  Read the other way round, a save starting between the two reads would be missed.

  Postgres drops a save's lock after its commit is visible, so once a save is gone from this list a
  new read sees what it wrote.

  The run names one life of the server: the digest of the sync tokens (see `sync_tokens_digest/0`)
  and the time the server started, which a clean restart moves (see `run_sync_tokens_digest/1`). One
  of the tokens is the one renewed on write loss, a row in an unlogged table, which PostgreSQL
  empties after a crash and leaves empty on a promoted standby. A loss Hologram finds itself renews
  the token too (see `rotate_sync_tokens_digest/1`). Each statement reads the run itself, since one
  statement can't span a crash: two reads naming one run happened in one life of the server. Nil
  means the token's row is gone, or the two reads were in different runs.
  """
  @spec serials_in_flight() :: {non_neg_integer, MapSet.t(String.t()), String.t() | nil}
  def serials_in_flight do
    {high, high_run} = high_serial()
    {running, running_run} = running_saves()

    {high, running, if(high_run == running_run, do: high_run)}
  end

  @doc """
  Returns the highest serial handed out so far, 0 before the first, the lowest serial a running save
  can still commit, and the server run both were read in, or nil when that can't be said (see
  `serials_in_flight/0`, which reads in the same order for the same reason).

  The lowest serial is nil when no save holds the serial lock, and `:unknown` when a save holds it
  without a lowest-serial lock (see `lowest_serial_lock_base/0`): one between its serial and that
  lock, or one whose first serial the key can't carry. Every serial a running save can still commit
  is at or above it, so every entry below it whose save ended is final.

  A lowest-serial lock held without the serial lock still counts. PostgreSQL moves a transaction's
  locks one partition at a time when it prepares or ends it, so a save can show under two ids for a
  moment, and counting every such lock can only make the answer `:unknown` or lower, both safe.
  """
  @spec lowest_serial_in_flight() ::
          {non_neg_integer, non_neg_integer | :unknown | nil, String.t() | nil}
  def lowest_serial_in_flight do
    {high, high_run} = high_serial()
    {lowest, lowest_run} = lowest_running_serial()

    {high, lowest, if(high_run == lowest_run, do: high_run)}
  end

  @doc """
  Returns the SQL calling the function every serial comes from.
  """
  @spec next_seq_sql() :: String.t()
  def next_seq_sql, do: ~s|#{Mapper.quote_identifier(Mapper.system_schema())}."next_oplog_seq"()|

  @doc """
  Returns the digest of the sync tokens (see `sync_tokens_digest/0`) with the seq of the last entry
  (see `last_seq/0`), read in one statement.
  """
  @spec head() :: {String.t() | nil, non_neg_integer}
  def head do
    %Postgrex.Result{rows: [[sync_tokens_digest, last_seq]]} =
      Connection.query!("SELECT #{sync_tokens_digest_sql()}, #{last_seq_sql()}")

    {sync_tokens_digest, last_seq}
  end

  @doc """
  Returns the highest seq in the log, 0 while it's empty. Every logged change in the rows read before
  this, or in the same snapshot, has its entry at or below it. That covers what a migration changed
  too, since it logs the rows it fills, converts or drops.

  Unlike `last_serial/0`, it doesn't count a serial that no entry holds, like one an aborted save took.
  The final limit stops at the last entry too (see `Hologram.Sync.FinalLimit`), so in a quiet app the
  limit reaches this seq, while it can stay below the last serial.
  """
  @spec last_seq() :: non_neg_integer
  def last_seq do
    %Postgrex.Result{rows: [[last_seq]]} = Connection.query!("SELECT #{last_seq_sql()}")

    last_seq
  end

  @doc """
  Returns the highest serial handed out so far, 0 before the first. A save whose every serial is
  above it took them after this was read, so nothing read before saw what it wrote.
  """
  @spec last_serial() :: non_neg_integer
  def last_serial do
    {serial, _run} = high_serial()

    serial
  end

  @doc """
  Returns the digest of the sync tokens, as 32 hex digits, or nil while the table of the sync token
  renewed on write loss is empty (see `ensure_sync_token_renewed_on_write_loss/0`). A place says
  where in the log it is only beside the digest it was taken under.

  The digest changes whenever the server may have lost commits a client was sent: a crash and a
  promoted standby renew one sync token (see `ensure_sync_token_renewed_on_write_loss/0`), a
  restored dump renews another (see `populate_sync_token_renewed_on_dump_restore/0`), a reload of
  the log in place gives it a new file, whose number is the third, and a copy of the database made
  with `CREATE DATABASE ... TEMPLATE` has a number of its own, which is the fourth. A database
  dropped and claimed again, which starts its serials over, has new values of the first two. A clean
  restart loses nothing, and keeps the digest, and so does renaming the database. A client holds rows
  sent above the place it claims, so only a changed digest reaches every one that holds a lost
  commit, offline ones included (see `rotate_sync_tokens_digest/1` for a loss found otherwise).

  Restoring a physical backup of a cleanly stopped server can lose commits but keeps the digest,
  since nothing in the database tells it from a clean restart. Refreshing the view of the sync token
  renewed on a dump restore by hand after it is what changes the digest then:

      REFRESH MATERIALIZED VIEW hologram_system.sync_token_renewed_on_dump_restore;

  Anything else that rewrites the log's file loses nothing but changes the digest too, so every
  client is sent everything again: `VACUUM FULL`, `CLUSTER`, `TRUNCATE`, a column change that
  rewrites the table, or moving it to another tablespace. So does refreshing the view of the sync
  token renewed on a dump restore by hand.
  """
  @spec sync_tokens_digest() :: String.t() | nil
  def sync_tokens_digest do
    %Postgrex.Result{rows: [[sync_tokens_digest]]} =
      Connection.query!("SELECT #{sync_tokens_digest_sql()}")

    sync_tokens_digest
  end

  @doc """
  Changes the digest of the sync tokens (see `sync_tokens_digest/0`) by renewing the token renewed
  on write loss, unless the digest has moved off the given one already. For a server found to have
  lost commits under a digest that stayed the same, so every cursor issued before the loss is
  refused. Nodes finding the same loss rotate it once between them.
  """
  @spec rotate_sync_tokens_digest(String.t()) :: :ok
  def rotate_sync_tokens_digest(sync_tokens_digest) do
    # The updated row's own token, not a read of the table it updates: every update evaluating a
    # subquery over it sees the token before any of them, so each would renew it.
    statement = """
    UPDATE "#{Mapper.system_schema()}"."sync_token_renewed_on_write_loss"
    SET "value" = gen_random_uuid()
    WHERE #{sync_tokens_digest_expression()} = $1
    """

    {:ok, _result} = Connection.query(statement, [sync_tokens_digest])

    :ok
  end

  @doc """
  Returns the statement that reads the server run (see `serials_in_flight/0`): the digest of the
  sync tokens and the server's start time, as one string.
  """
  @spec run_statement() :: String.t()
  def run_statement, do: "SELECT #{run_sql()}"

  @doc """
  Returns the digest of the sync tokens the given server run was read under (see
  `sync_tokens_digest/0`).
  """
  @spec run_sync_tokens_digest(String.t()) :: String.t()
  def run_sync_tokens_digest(run) do
    [sync_tokens_digest, _started_at] = String.split(run, "/")

    sync_tokens_digest
  end

  @doc """
  Returns whether the log holds the entry the given place names (see `place/1`), the same seq with
  the same transaction and server's time. The place before the log's first entry is always held. A
  place the log holds another entry at is one whose commit the server lost.
  """
  @spec holds_place?(place) :: boolean
  def holds_place?({0, 0, 0}), do: true

  def holds_place?({seq, _transaction_id, _server_written_at} = place) do
    statement = """
    SELECT "seq", "transaction_id", "server_written_at"
    FROM "#{Mapper.system_schema()}"."oplog"
    WHERE "seq" = $1
    """

    case Connection.query!(statement, [seq]) do
      %Postgrex.Result{rows: [[^seq, transaction_id, server_written_at]]} ->
        place(%{seq: seq, server_written_at: server_written_at, transaction_id: transaction_id}) ==
          place

      %Postgrex.Result{rows: []} ->
        false
    end
  end

  @doc """
  Returns the place the given entry names: its seq, its transaction and the microsecond of the
  server's time of the change, which together tell it from a later entry given the same seq after the
  server lost the first's commit. No entry is the place before the log's first, `{0, 0, 0}`.
  """
  @spec place(log_entry | nil) :: place
  def place(nil), do: {0, 0, 0}

  def place(%{seq: seq, transaction_id: transaction_id, server_written_at: server_written_at}) do
    {seq, transaction_id, DateTime.to_unix(server_written_at, :microsecond)}
  end

  @doc """
  Returns what a reader starting at the given seq has to name as sent so far for `read_unsent/2` to
  hand over only what commits later: the highest committed seq above it, or the given seq when
  there's none, and the ranges of seqs between the two no committed entry holds, each a
  `{first, last}` pair, inclusive, in seq order. Those are the serials of saves still running, or of
  ones that rolled back.

  Reads only the seqs, so a tail written while a save held the start back costs a scan of the log's
  key and none of the payloads.
  """
  @spec committed_after(non_neg_integer) ::
          {non_neg_integer, list({pos_integer, pos_integer})}
  def committed_after(seq) do
    statement = """
    SELECT max("seq"),
           coalesce(array_agg("seq" + 1 ORDER BY "seq") FILTER (WHERE "next" > "seq" + 1), '{}'),
           coalesce(array_agg("next" - 1 ORDER BY "seq") FILTER (WHERE "next" > "seq" + 1), '{}')
    FROM (
      SELECT "seq", lead("seq") OVER (ORDER BY "seq") AS "next"
      FROM (
        SELECT $1::bigint AS "seq"
        UNION ALL
        SELECT "seq" FROM "#{Mapper.system_schema()}"."oplog" WHERE "seq" > $1
      ) AS "committed"
    ) AS "steps"
    """

    {:ok, %Postgrex.Result{rows: [[sent_through, firsts, lasts]]}} =
      Connection.query(statement, [seq])

    {sent_through, Enum.zip(firsts, lasts)}
  end

  @doc """
  Returns, for each replica with a batch with an effect above the given seq or in one of the given
  ranges of seqs below it, the highest sequence number among those batches - what a read after a
  batch of effects can hold of each replica's writes beyond the batch, given what was sent: every
  seq at or below the given one outside the ranges has gone out, or never will. A replica with none
  is left out. Every committed effect counts, also one above a serial a save still running holds.

  Read through the log's key like `read_unsent/2`, so it costs what was written above the given seq
  and a probe per range, not what a save holding the lowest range back has seen written since.
  """
  @spec replica_seqs_after(non_neg_integer, list({pos_integer, pos_integer})) :: %{
          String.t() => non_neg_integer
        }
  def replica_seqs_after(seq, unsent \\ []) do
    {firsts, lasts} = Enum.unzip(unsent)

    statement = """
    SELECT "replica_id", max("write_batch_seq")
    FROM (
      SELECT "replica_id", "write_batch_seq"
      FROM "#{Mapper.system_schema()}"."oplog"
      WHERE "seq" > $1
      UNION ALL
      SELECT "replica_id", "write_batch_seq"
      FROM "#{Mapper.system_schema()}"."oplog"
      JOIN unnest($2::bigint[], $3::bigint[]) AS "unsent" ("first", "last")
      ON "seq" BETWEEN "unsent"."first" AND "unsent"."last"
    ) AS "unread"
    WHERE "replica_id" IS NOT NULL
    GROUP BY "replica_id"
    """

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, [seq, firsts, lasts])

    Map.new(rows, fn [replica_id, seq] -> {Codec.decode(replica_id, :uuid), seq} end)
  end

  @doc """
  Returns at most `limit` effects with a seq above the given one, in seq order.

  The order is the dispatcher's read's own (see `read_unsent/2`), so a place names the same point
  for a returning client as it did for a connected one. Everything here is committed, but a serial
  below an effect returned can belong to a save still running, which commits after - so a caller
  dating a place by what this returns takes the final limit before (see
  `Hologram.Sync.FinalLimit` and `Hologram.Sync.Catchup.gap/5`).

  The limit is not a page - nothing here resumes from where it stopped. It is what keeps a reader
  from pulling an unbounded tail into memory, and a caller that gets `limit` rows back should treat
  the gap as too big to replay rather than as all of it.

  **The data is read for edges alone.** History is used as an index of ids: it says which rows
  moved, and the values come from reading those rows as they now stand. Leaving the payload behind
  is what keeps an effect here a FIXED size, so a count is an honest bound on what a gap costs to
  hold - a wide entity's `create` carries several times a narrow one's, and a reader that
  fetched it could not tell from the count how much memory it had asked for. An edge's payload is
  the exception, since it names a second row that moved - the target, whose inverse of the
  relationship holds the edge too - and it is two short strings whatever the entity, so the size
  stays fixed. The old references come back too, as the edge's payload does: an id per reference the
  update changed, a few at most, naming rows that moved as surely as the edge's target does. So
  `new_data` is read for an added edge alone, and `old_data` for everything but a delete, whose old
  data is the whole row.

  Effects arrive flat rather than grouped, so that the count stays that bound.
  """
  @spec read_after(non_neg_integer, pos_integer) :: list(map)
  def read_after(seq, limit) do
    statement = """
    SELECT "seq", "op", "entity_type", "entity_id",
           CASE WHEN "op" = 'add_relationship' THEN "new_data" END AS "new_data",
           CASE WHEN "op" <> 'delete' THEN "old_data" END AS "old_data",
           #{@event_tail}
    FROM "#{Mapper.system_schema()}"."oplog"
    WHERE "seq" > $1
    ORDER BY "seq"
    LIMIT $2
    """

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, [seq, limit])

    Enum.map(rows, &event/1)
  end

  @doc """
  Returns how many effects have a seq above the given one, counting no further than `limit`,
  and whether any of the ones counted was written under a model other than the given digest's - the
  two things a returning client's resume is decided by, in one statement, with none of the effects
  read back. Every effect was written under another model when the given digest isn't recorded.
  """
  @spec count_after(non_neg_integer, pos_integer, String.t()) :: {non_neg_integer, boolean}
  def count_after(seq, limit, data_model_digest) do
    statement = """
    SELECT
      count(*),
      coalesce(
        bool_or(
          "data_model_id" IS DISTINCT FROM (
            SELECT "id" FROM "#{Mapper.system_schema()}"."data_model" WHERE "digest" = $3
          )
        ),
        false
      )
    FROM (
      SELECT "data_model_id"
      FROM "#{Mapper.system_schema()}"."oplog"
      WHERE "seq" > $1
      ORDER BY "seq"
      LIMIT $2
    ) AS "gap"
    """

    %Postgrex.Result{rows: [[count, other_model?]]} =
      Connection.query!(statement, [
        seq,
        limit,
        ModelHistory.encode_digest(data_model_digest)
      ])

    {count, other_model?}
  end

  @doc """
  Returns the `:new_data` and the `:old_data` of each effect of the given seqs, keyed by seq, as
  stored: string keys, the values as the write encoded them, and nil for the one the effect doesn't
  have. Only a seq the log doesn't hold is left out.

  What `read_after/2` leaves behind, read back for a few effects at a time: a caller holding a gap
  counted without its payloads fills them in for the part of it it is working on, so it never holds
  every payload of a long gap at once.
  """
  @spec read_data(list(pos_integer)) :: %{
          pos_integer => %{new_data: map | nil, old_data: map | nil}
        }
  def read_data([]), do: %{}

  def read_data(seqs) do
    statement = """
    SELECT "seq", "new_data", "old_data"
    FROM "#{Mapper.system_schema()}"."oplog"
    WHERE "seq" = ANY($1::bigint[])
    """

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, [seqs])

    Map.new(rows, fn [seq, new_data, old_data] ->
      {seq, %{new_data: new_data, old_data: old_data}}
    end)
  end

  @doc """
  Returns whether the old data of any effect of the given seqs, like the row a delete removed, holds
  every pair of the given match, as `read_type_after/3` matches data - without reading any of it back.
  A seq the log doesn't hold matches nothing, and no seqs match nothing.

  For a question about a few effects of a gap of any size, answered without the payloads the gap
  read left behind: the cost follows the seqs asked about, one primary key lookup each.
  """
  @spec any_old_data_match?(list(pos_integer), map) :: boolean
  def any_old_data_match?([], _match), do: false

  def any_old_data_match?(seqs, match) do
    statement = """
    SELECT EXISTS (
      SELECT 1 FROM "#{Mapper.system_schema()}"."oplog"
      WHERE "seq" = ANY($1::bigint[]) AND "old_data" @> $2::jsonb
    )
    """

    {:ok, %Postgrex.Result{rows: [[matched?]]}} = Connection.query(statement, [seqs, match])

    matched?
  end

  @doc """
  Returns the effects written to rows of the given entity type with a seq above the given one, whose
  new data or old data holds every pair of `data_match` - in seq order, and carrying the data each
  was written with. An empty match takes every effect of the type.

  What one type's rows have been through since a place, where `read_after/2` answers WHICH rows
  moved across every type. The payload is read here, which `read_after/2` deliberately does not
  do: this exists for a caller reconstructing what a small, insert-and-delete-only type held, and
  the values are the whole point of asking.

  The order can't say whether a row stands now. An insert takes its serial before it waits for a
  delete of the same id, so that delete can sit above the create that outlived it.

  Deliberately unlimited. It is read for a gap whose size has already been decided, over the same
  range - so it can answer no more rows than that gap holds, and a limit here would be a second
  bound on a thing already bounded.

  An op or entity type this node does not know stays the label it was written with, exactly as
  `read_unsent/2` leaves it.
  """
  @spec read_type_after(module, non_neg_integer, map) :: list(map)
  def read_type_after(entity_type, seq, data_match) do
    # Compared as text, so a type the column's enum doesn't have matches nothing instead of raising.
    statement = """
    SELECT "seq", "op", "entity_type", "entity_id", "new_data", "old_data", #{@event_tail}
    FROM "#{Mapper.system_schema()}"."oplog"
    WHERE "entity_type"::text = $1 AND "seq" > $2
      AND ("new_data" @> $3::jsonb OR "old_data" @> $3::jsonb)
    ORDER BY "seq"
    """

    params = [Codec.encode_enum_value(entity_type), seq, data_match]

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, params)

    Enum.map(rows, &event/1)
  end

  @doc """
  Returns the newest delete of the row of the given entity type and id with a seq above the given
  one, as `%{old_data: old_data, seq: seq, written_at: written_at}`, the old data as stored, with
  string keys. Nil when there is none, when the newest was written under a model other than the
  one of the given digest, whose fields this node may not read the way they were written, or when
  a batch of the given replica wrote it: that writer knew the row was gone. A server write, which
  names no replica, is any writer's to bring back.

  The newest by seq, and the seq doesn't say whether the row stands now: an insert takes its serial
  before it waits for a delete of the same id, so a delete can sit above the create that outlived it.
  A caller asking of a standing row takes that row for one the delete's writer brought back, so a
  create racing a delete of its own id can have a write older than the delete dropped from it.

  Read for a row a writer pointed at after it was deleted, to bring it back as it was, and for a row
  a writer updates, to weigh the write against a delete it never saw: a range scan of the index on
  the log's entity_id and seq, from the seq up.
  """
  @spec last_delete_after(module, String.t(), non_neg_integer, String.t(), String.t()) ::
          %{old_data: map, seq: pos_integer, written_at: DateTime.t()} | nil
  def last_delete_after(entity_type, id, seq, data_model_digest, replica_id) do
    system_schema = Mapper.system_schema()

    # Compared as text, so a type the column's enum doesn't have matches nothing instead of raising.
    statement = """
    SELECT "delete"."seq", "delete"."old_data", "delete"."written_at"
    FROM (
      SELECT "seq", "old_data", "written_at", "data_model_id", "replica_id"
      FROM "#{system_schema}"."oplog"
      WHERE "seq" > $3 AND "op" = 'delete' AND "entity_type"::text = $1 AND "entity_id" = $2
      ORDER BY "seq" DESC
      LIMIT 1
    ) AS "delete"
    JOIN "#{system_schema}"."data_model" AS "model"
      ON "model"."id" = "delete"."data_model_id" AND "model"."digest" = $4
    WHERE "delete"."replica_id" IS DISTINCT FROM $5
    """

    params = [
      Codec.encode_enum_value(entity_type),
      Codec.encode(id, :id),
      seq,
      ModelHistory.encode_digest(data_model_digest),
      Codec.encode(replica_id, :uuid)
    ]

    case Connection.query!(statement, params) do
      %Postgrex.Result{rows: []} ->
        nil

      %Postgrex.Result{rows: [[delete_seq, old_data, written_at]]} ->
        %{old_data: old_data, seq: delete_seq, written_at: written_at}
    end
  end

  @doc """
  Returns the seq of the newest delete of the row of the given entity type and id, whoever wrote it
  and under whichever model. Nil when the log holds none.

  Read once a row last_delete_after/5 found comes back, to tell whether another delete of it landed
  in between: a range scan of the index on the log's entity_id and seq, from the top down.
  """
  @spec last_delete_seq(module, String.t()) :: pos_integer | nil
  def last_delete_seq(entity_type, id) do
    # Compared as text, so a type the column's enum doesn't have matches nothing instead of raising.
    statement = """
    SELECT "seq" FROM "#{Mapper.system_schema()}"."oplog"
    WHERE "op" = 'delete' AND "entity_type"::text = $1 AND "entity_id" = $2
    ORDER BY "seq" DESC
    LIMIT 1
    """

    case Connection.query!(statement, [
           Codec.encode_enum_value(entity_type),
           Codec.encode(id, :id)
         ]) do
      %Postgrex.Result{rows: []} -> nil
      %Postgrex.Result{rows: [[seq]]} -> seq
    end
  end

  @doc """
  Returns, for each of the given references to the row with the given id, the replica whose batch
  last set it with a seq above the given one - nil for a server write - keyed by the reference. A
  reference set at or below the seq only is left out.

  A reference is `{:reference, entity_type, relationship, id}` for a to-one, set by a create or an
  update of the row with that id whose new data holds the row's id in the relationship's field -
  an update only when the field held something else before it, or when a batch of the given
  replica sent it, since that replica's writer pointed the row there again - and
  `{:edge, entity_type, relationship, id}` for an edge, set by an `:add_relationship` from that row.

  Read for a delete of the row its references refuse, to tell the references set since a place from
  the ones a writer at that place could have seen. One statement for all of them, reading each
  row's entries from the place up, through the index on the log's entity_id and seq.
  """
  @spec reference_writers_after(
          list({:reference | :edge, module, atom, String.t()}),
          String.t(),
          non_neg_integer,
          String.t()
        ) :: %{{:reference | :edge, module, atom, String.t()} => String.t() | nil}
  def reference_writers_after([], _target_id, _seq, _replica_id), do: %{}

  def reference_writers_after(references, target_id, seq, replica_id) do
    # Compared as text, so a type the column's enum doesn't have matches nothing instead of raising.
    # An update holds in its old data the references it changed, so one that sent a reference
    # unchanged, with other fields, set nothing, unless the given replica sent it. A migration's
    # fill holds only the ones it filled in where they were nil, so a fill that repointed rows
    # counts as setting nothing, which refuses a delete rather than dropping it.
    statement = """
    SELECT DISTINCT ON (r."index") r."index", o."replica_id"
    FROM unnest($1::text[], $2::uuid[], $3::jsonb[], $4::text[])
      WITH ORDINALITY AS r("entity_type", "entity_id", "data", "field", "index")
    JOIN "#{Mapper.system_schema()}"."oplog" AS o
      ON o."seq" > $5 AND o."entity_type"::text = r."entity_type" AND o."entity_id" = r."entity_id"
        AND o."new_data" @> r."data"
        AND CASE WHEN r."field" IS NULL THEN o."op" = 'add_relationship'
          ELSE o."op" = 'create'
            OR (o."op" = 'update' AND (o."old_data" ? r."field" OR o."replica_id" = $6)) END
    ORDER BY r."index", o."seq" DESC
    """

    params = [
      Enum.map(references, fn {_kind, type, _relationship, _id} ->
        Codec.encode_enum_value(type)
      end),
      Enum.map(references, fn {_kind, _type, _relationship, id} -> Codec.encode(id, :id) end),
      Enum.map(references, &reference_data(&1, target_id)),
      Enum.map(references, &reference_field/1),
      seq,
      Codec.encode(replica_id, :uuid)
    ]

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, params)

    # A row with thousands of edges has thousands of references, each found by its index.
    by_index = List.to_tuple(references)

    Map.new(rows, fn [index, replica_id] ->
      {elem(by_index, index - 1), Codec.decode(replica_id, :uuid)}
    end)
  end

  @doc """
  Returns every committed effect with a seq above `sent_through` or in one of the given ranges of
  seqs, each a `{first, last}` pair, inclusive, in seq order. A reader sending effects as they
  commit names what it has sent so far: the highest seq it sent, and the seqs below it it hasn't
  sent, which are the serials of saves still running, or of ones that rolled back.

  The read is one statement, so a save's effects come back all together or not at all: a commit is
  atomic. A seq below an effect returned can belong to a save still running, which commits after,
  so a reader dating a place by what this returns dates it by the final limit (see
  `Hologram.Sync.FinalLimit`).

  The order is NOT commit order - a save takes its serials as it writes, and one that committed
  later can hold smaller ones. Nothing may materialize state by folding these in order: they say
  which entity types and attributes a save touched, and a reader wanting values reads the rows
  themselves.

  An op or entity type this node does not know stays the label it was written with, and the keys of
  the new and the old data stay strings, because a peer running a newer build can write names this
  node has never heard of - names that match nothing here, which is exactly what they should do.
  """
  @spec read_unsent(non_neg_integer, list({pos_integer, pos_integer})) :: list(map)
  def read_unsent(sent_through, unsent) do
    {firsts, lasts} = Enum.unzip(unsent)

    # The ranges go in as two arrays joined to the log, a range scan of its key each, so the read
    # costs a probe per range beside what it returns: they grow with the serials of saves running
    # while others commit, and with the rollbacks a limit held back hasn't passed yet.
    statement = """
    SELECT "seq", "op", "entity_type", "entity_id", "new_data", "old_data", #{@event_tail}
    FROM "#{Mapper.system_schema()}"."oplog"
    WHERE "seq" > $1
    UNION ALL
    SELECT "seq", "op", "entity_type", "entity_id", "new_data", "old_data", #{@event_tail}
    FROM "#{Mapper.system_schema()}"."oplog"
    JOIN unnest($2::bigint[], $3::bigint[]) AS "unsent" ("first", "last")
    ON "seq" BETWEEN "unsent"."first" AND "unsent"."last"
    ORDER BY "seq"
    """

    params = [sent_through, firsts, lasts]

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, params)

    Enum.map(rows, &event/1)
  end

  @doc """
  Returns the server's time of the log's first entry, the one with the lowest seq, or nil when the log
  is empty. Every entry committed since then is still there as long as the log is only ever cut from
  its start.
  """
  @spec oldest_entry_time() :: DateTime.t() | nil
  def oldest_entry_time do
    statement = """
    SELECT "server_written_at" FROM "#{Mapper.system_schema()}"."oplog" ORDER BY "seq" LIMIT 1
    """

    case Connection.query!(statement) do
      %Postgrex.Result{rows: []} -> nil
      %Postgrex.Result{rows: [[server_written_at]]} -> server_written_at
    end
  end

  @doc """
  Returns every create, update and delete of the row with the given id under any of the given entity
  type labels, in seq order, whatever model it was written under. The labels are the ones the row's
  type has had.

  Each entry has the digest of the model whose names it uses, and the names of the fields its new data
  holds as `:fields`. The data itself is read for a migration's entries alone, as stored, and nil for
  any other. The late edits are the ones recorded for the whole batch the entry is of, none for an entry
  of no batch.

  Read for the writes of a tab built against an older model, to tell what became of the row's fields
  since: a range scan of the index on the log's entity_id and seq.
  """
  @spec row_entries(list(String.t()), String.t()) :: list(row_entry)
  def row_entries(labels, id) do
    system_schema = Mapper.system_schema()

    # Compared as text, so a type the column's enum doesn't have matches nothing instead of raising.
    statement = """
    SELECT "entry"."seq", "entry"."op", "entry"."entity_type", "entry"."written_at",
           "entry"."authority", "model"."digest", "entry"."replica_id", "entry"."write_batch_seq",
           ARRAY(SELECT jsonb_object_keys("entry"."new_data")),
           CASE WHEN "entry"."authority" = 'migration' THEN "entry"."new_data" END,
           CASE WHEN "entry"."authority" = 'migration' THEN "entry"."old_data" END,
           "batch"."translation"->'late_edits'
    FROM "#{system_schema}"."oplog" AS "entry"
    LEFT JOIN "#{system_schema}"."data_model" AS "model" ON "model"."id" = "entry"."data_model_id"
    LEFT JOIN "#{system_schema}"."write_batch" AS "batch"
      ON "batch"."replica_id" = "entry"."replica_id" AND "batch"."seq" = "entry"."write_batch_seq"
    WHERE "entry"."entity_id" = $2 AND "entry"."entity_type"::text = ANY($1::text[])
      AND "entry"."op" IN ('create', 'update', 'delete')
    ORDER BY "entry"."seq"
    """

    %Postgrex.Result{rows: rows} =
      Connection.query!(statement, [labels, Codec.encode(id, :id)])

    Enum.map(rows, &row_entry/1)
  end

  @doc """
  Returns whether a row stopped pointing at the row with the given id at the given writer's time or later, by
  an update or a delete with a seq above the given one that landed before a migration file did. A
  migration's own writes don't count.

  Each reference says what the pointing type and the reference field are called under one data model digest,
  and an entry is read by the one of its own digest. The file's first entry is found by the digests of the
  model before it, which what it removed is logged under, and those of the model it leaves, which its other
  writes are. An earlier file can have logged under the same digests, so only entries later than the time the
  file before it was applied are looked at. A file that logged nothing bounds nothing.

  Reads the log from the seq up, as no index finds an entry by what its old data names.
  """
  @spec left_after?(
          list(%{digest: String.t(), entity_type: module, field: String.t()}),
          String.t(),
          DateTime.t(),
          non_neg_integer,
          %{
            digests_after: list(String.t()),
            digests_before: list(String.t()),
            previous_applied_at: DateTime.t() | nil
          }
        ) :: boolean
  def left_after?([], _id, _written_at, _seq, _file), do: false

  def left_after?(references, id, written_at, seq, file) do
    system_schema = Mapper.system_schema()

    # The type is compared as text, so one the column's enum doesn't have matches nothing instead of raising.
    statement = """
    WITH "file" AS (
      SELECT MIN("entry"."seq") AS "first_seq"
      FROM "#{system_schema}"."oplog" AS "entry"
      JOIN "#{system_schema}"."data_model" AS "model" ON "model"."id" = "entry"."data_model_id"
      WHERE "entry"."seq" > $6 AND "entry"."authority" = 'migration'
        AND "entry"."server_written_at" > $9
        AND ("model"."digest" = ANY($8::bytea[])
          OR ("model"."digest" = ANY($7::bytea[])
            AND ("entry"."op" IN ('delete', 'delete_relationship') OR "entry"."new_data" = '{}'::jsonb)))
    )
    SELECT EXISTS (
      SELECT 1
      FROM "#{system_schema}"."oplog" AS "entry"
      JOIN "#{system_schema}"."data_model" AS "model" ON "model"."id" = "entry"."data_model_id"
      JOIN unnest($1::bytea[], $2::text[], $3::text[]) AS "reference" ("digest", "entity_type", "field")
        ON "reference"."digest" = "model"."digest"
        AND "reference"."entity_type" = "entry"."entity_type"::text
      WHERE "entry"."seq" > $6
        AND "entry"."seq" < COALESCE((SELECT "first_seq" FROM "file"), #{@max_seq})
        AND "entry"."op" IN ('update', 'delete') AND "entry"."authority" <> 'migration'
        AND "entry"."written_at" >= $5
        AND "entry"."old_data"->>"reference"."field" = $4
    )
    """

    params = [
      Enum.map(references, &ModelHistory.encode_digest(&1.digest)),
      Enum.map(references, &Codec.encode_enum_value(&1.entity_type)),
      Enum.map(references, & &1.field),
      Codec.encode_json(id, :id),
      Codec.encode(written_at, :datetime),
      seq,
      Enum.map(file.digests_before, &ModelHistory.encode_digest/1),
      Enum.map(file.digests_after, &ModelHistory.encode_digest/1),
      Codec.encode(file.previous_applied_at, :datetime)
    ]

    %Postgrex.Result{rows: [[left?]]} = Connection.query!(statement, params)

    left?
  end

  defp attribute_type(entity_type, name) do
    definitions = entity_type.__attributes__() ++ entity_type.__system_attributes__()

    case Enum.find(definitions, fn {definition_name, _type, _opts} -> definition_name == name end) do
      # A name matching no attribute definition is a to-one reference field, and every reference
      # column carries the entity id type.
      nil -> :id
      {_name, type, _opts} -> type
    end
  end

  defp encode_fields(fields, entity_type) do
    Map.new(fields, fn {name, value} ->
      {name, Codec.encode_json(value, attribute_type(entity_type, name))}
    end)
  end

  defp entity_type(label) do
    String.to_existing_atom("Elixir." <> label)
  rescue
    ArgumentError -> label
  end

  defp new_data(%{op: op, entity_type: entity_type, new_data: new_data})
       when op in [:create, :update] do
    encode_fields(new_data, entity_type)
  end

  defp new_data(%{op: :add_relationship} = effect), do: pair(effect)

  defp new_data(%{op: op}) when op in @removal_ops, do: nil

  defp old_data(%{op: :delete, entity_type: entity_type, old_data: old_data}) do
    encode_fields(old_data, entity_type)
  end

  defp old_data(%{op: :delete_relationship} = effect), do: pair(effect)

  # The references the update changed, nil for one that was unset.
  defp old_data(%{op: :update, entity_type: entity_type, old_data: old_data})
       when is_map(old_data) do
    encode_fields(old_data, entity_type)
  end

  defp old_data(%{op: op}) when op in [:add_relationship, :create, :update], do: nil

  # An op or an authority this build does not know stays the label it was written with, the same as an entity type
  # it has never compiled. A newer peer writing a sixth op is a thing a rolling deploy produces,
  # and raising here would take the dispatcher down mid-round - it restarts with no cursor and
  # resumes at the log's edge, so everything between would be skipped rather than retried.
  defp known_label(label) do
    String.to_existing_atom(label)
  rescue
    ArgumentError -> label
  end

  defp event([
         seq,
         op,
         entity_type,
         entity_id,
         new_data,
         old_data,
         transaction_id,
         data_model_id,
         actor_id,
         replica_id,
         write_batch_seq,
         server_written_at
       ]) do
    %{
      actor_id: Codec.decode(actor_id, :id),
      data_model_id: data_model_id,
      entity_id: Codec.decode(entity_id, :id),
      entity_type: entity_type(entity_type),
      new_data: new_data,
      old_data: old_data,
      op: known_label(op),
      replica_id: Codec.decode(replica_id, :uuid),
      seq: seq,
      server_written_at: server_written_at,
      transaction_id: transaction_id,
      write_batch_seq: write_batch_seq
    }
  end

  defp high_serial do
    statement = """
    SELECT "last_value", "is_called", #{run_sql()}
    FROM "#{Mapper.system_schema()}"."oplog_seq_$seq"
    """

    {:ok, %Postgrex.Result{rows: [[serial, called?, run]]}} = Connection.query(statement)

    {if(called?, do: serial, else: 0), run}
  end

  # Inserts the given effects, at most @max_rows_per_insert of them, and returns how many rows went in:
  # all of them, or none when the model under the digest isn't recorded. With none inserted, no serial
  # is taken.
  #
  # The model's ID is looked up by the insert itself, so it costs a write no round trip. It's asked of
  # the database each time: a cached ID would outlive a rolled back transaction, or a database reset
  # under a running node.
  #
  # The rows are sorted in a subquery the planner can't flatten because of its OFFSET 0, so the
  # serials go out in the order of the effects.
  defp insert(effects, written) do
    system_schema = Mapper.system_schema()

    statement = """
    INSERT INTO "#{system_schema}"."oplog" (
      "seq", "written_at", "server_written_at", "actor_id", "replica_id", "write_batch_seq",
      "job_type", "job_id", "job_attempt", "authority", "data_model_id", "op", "entity_type",
      "entity_id", "new_data", "old_data"
    )
    SELECT
      COALESCE("effect"."seq", #{next_seq_sql()}),
      "effect"."written_at",
      "effect"."server_written_at",
      $2::uuid,
      $3::uuid,
      $4::bigint,
      $5::text::"#{system_schema}"."oplog_entity_type_$enum",
      $6::uuid,
      $7::integer,
      $8::text::"#{system_schema}"."oplog_authority_$enum",
      "effect"."data_model_id",
      "effect"."op"::"#{system_schema}"."oplog_op_$enum",
      "effect"."entity_type"::"#{system_schema}"."oplog_entity_type_$enum",
      "effect"."entity_id",
      "effect"."new_data",
      "effect"."old_data"
    FROM (
      SELECT "given".*, "model"."id" AS "data_model_id"
      FROM "#{system_schema}"."data_model" AS "model"
      CROSS JOIN unnest(
        $9::bigint[], $10::timestamptz[], $11::timestamptz[], $12::text[], $13::text[], $14::uuid[],
        $15::jsonb[], $16::jsonb[]
      ) WITH ORDINALITY AS "given" (
        "seq", "written_at", "server_written_at", "op", "entity_type", "entity_id", "new_data",
        "old_data", "position"
      )
      WHERE "model"."digest" = $1
      ORDER BY "given"."position"
      OFFSET 0
    ) AS "effect"
    """

    params = [
      ModelHistory.encode_digest(written.data_model_digest),
      written.actor_id,
      written.replica_id,
      written.write_batch_seq,
      written.job_type,
      written.job_id,
      written.job_attempt,
      Atom.to_string(written.authority),
      Enum.map(effects, &Map.get(&1, :seq)),
      Enum.map(effects, &Codec.encode(&1.written_at, :datetime)),
      Enum.map(effects, &Codec.encode(&1.server_written_at, :datetime)),
      Enum.map(effects, &Atom.to_string(&1.op)),
      Enum.map(effects, &Codec.encode_enum_value(&1.entity_type)),
      Enum.map(effects, &Codec.encode(&1.entity_id, :id)),
      Enum.map(effects, &Map.get(&1, :new_data)),
      Enum.map(effects, &Map.get(&1, :old_data))
    ]

    %Postgrex.Result{num_rows: inserted_count} = Connection.query!(statement, params)

    inserted_count
  end

  # Inserts the given effects a statement's worth at a time, so effects encoded by a stream are encoded
  # that way too. When the model isn't recorded, calls the given function, which records it or raises,
  # and inserts them again.
  defp insert_all(effects, written, on_unrecorded_model) do
    effects
    |> Stream.chunk_every(@max_rows_per_insert)
    |> Enum.each(fn chunk ->
      count = length(chunk)

      if insert(chunk, written) != count do
        on_unrecorded_model.()
        ^count = insert(chunk, written)
      end
    end)
  end

  defp last_seq_sql do
    ~s|(SELECT coalesce(max("seq"), 0) FROM "#{Mapper.system_schema()}"."oplog")|
  end

  defp row_entry([
         seq,
         op,
         entity_type,
         written_at,
         authority,
         digest,
         replica_id,
         write_batch_seq,
         fields,
         new_data,
         old_data,
         late_edits
       ]) do
    %{
      authority: known_label(authority),
      data_model_digest: digest && ModelHistory.decode_digest(digest),
      entity_type: entity_type(entity_type),
      fields: fields,
      late_edits: late_edits || [],
      new_data: new_data,
      old_data: old_data,
      op: known_label(op),
      replica_id: Codec.decode(replica_id, :uuid),
      seq: seq,
      write_batch_seq: write_batch_seq,
      written_at: written_at
    }
  end

  # Reads the lowest serial the running saves can still commit, as `lowest_serial_in_flight/0`
  # returns it, with the run. A lowest-serial lock's key shows in pg_locks with the tag and the
  # serial's high 16 bits in classid, and the serial's low 32 bits in objid.
  defp lowest_running_serial do
    <<class_id::32, object_id::32>> = <<@serial_lock_key::signed-64>>
    <<first_tag_class_id::32, _object_id::32>> = <<lowest_serial_lock_base()::signed-64>>
    tag_class_ids = Bitwise.bsl(1, @lowest_serial_bits - 32)

    statement = """
    SELECT count(*) FILTER (WHERE "serial"), bool_or("serial" AND "lowest" IS NULL), min("lowest"),
           #{run_sql()}
    FROM (
      SELECT bool_or("classid" = $1 AND "objid" = $2) AS "serial",
             min((("classid"::bigint & #{tag_class_ids - 1}) << 32) | "objid"::bigint)
               FILTER (WHERE "classid" >= $3 AND "classid" < $4) AS "lowest"
      FROM pg_catalog.pg_locks
      WHERE "locktype" = 'advisory' AND "objsubid" = 1 AND "mode" = 'ShareLock' AND "granted"
        AND ("classid" = $1 AND "objid" = $2 OR "classid" >= $3 AND "classid" < $4)
        AND "database" = (
          SELECT "oid" FROM pg_catalog.pg_database WHERE "datname" = current_database()
        )
      GROUP BY "virtualtransaction"
    ) AS "saves"
    """

    params = [class_id, object_id, first_tag_class_id, first_tag_class_id + tag_class_ids]

    {:ok, %Postgrex.Result{rows: [[serial_holders, unknown?, lowest, run]]}} =
      Connection.query(statement, params)

    cond do
      serial_holders == 0 -> {nil, run}
      unknown? -> {:unknown, run}
      true -> {lowest, run}
    end
  end

  # Wakes the dispatchers.
  defp notify do
    Connection.query!("SELECT pg_notify($1, '')", [@channel])

    :ok
  end

  defp reference_data({:reference, _type, relationship, _id}, target_id) do
    %{"#{relationship}_id" => target_id}
  end

  defp reference_data({:edge, _type, relationship, _id}, target_id) do
    %{"relationship" => relationship, "target_id" => target_id}
  end

  defp reference_field({:reference, _type, relationship, _id}), do: "#{relationship}_id"

  defp reference_field({:edge, _type, _relationship, _id}), do: nil

  defp pair(%{relationship: relationship, target_id: target_id}) do
    %{relationship: relationship, target_id: target_id}
  end

  defp read_entry(condition, seq) do
    statement = """
    SELECT #{run_sql()}, "entry"."seq", "entry"."transaction_id", "entry"."server_written_at"
    FROM (SELECT 1) AS "one"
    LEFT JOIN LATERAL (
      SELECT "seq", "transaction_id", "server_written_at"
      FROM "#{Mapper.system_schema()}"."oplog"
      WHERE #{condition}
      ORDER BY "seq" DESC
      LIMIT 1
    ) AS "entry" ON true
    """

    case Connection.query(statement, [seq]) do
      {:ok, %Postgrex.Result{rows: [[run, nil, nil, nil]]}} ->
        {nil, run}

      {:ok, %Postgrex.Result{rows: [[run, entry_seq, transaction_id, server_written_at]]}} ->
        {%{seq: entry_seq, server_written_at: server_written_at, transaction_id: transaction_id},
         run}

      # Raised as it came, so the dispatcher can retry it on its next round.
      {:error, error} ->
        raise error
    end
  end

  # A sync token is any value whose change has to make browsers download their data again. Hologram
  # keeps two of them in relations of its own, and PostgreSQL keeps the other two, the number of the
  # oplog's file and the database's own number, its oid.
  #
  # The token renewed on a dump restore tells a restored dump apart, in this cluster or another,
  # since the dump carries the token renewed on write loss over and can land the log on the same
  # file. The number of the log's file tells a reload in place apart, since a data-only one into the
  # truncated tables leaves the token renewed on a dump restore as it was. The token renewed on
  # write loss is the value of the row the statement around it reads or updates.
  #
  # The oid tells a database copied with CREATE DATABASE ... TEMPLATE apart, since the copy takes
  # over the other three. It can't replace any of them: a standby and a physical backup have the
  # original's, and a dump can be restored, or the log reloaded, into the same database. A rename
  # keeps it.
  defp sync_tokens_digest_expression do
    schema = Mapper.system_schema()

    ~s|md5("sync_token_renewed_on_write_loss"."value"::text \|\| '/' \|\| | <>
      ~s|(SELECT "value" FROM "#{schema}"."sync_token_renewed_on_dump_restore")::text \|\| '/' \|\| | <>
      ~s|pg_catalog.pg_relation_filenode('"#{schema}"."oplog"'::pg_catalog.regclass)::text \|\| '/' \|\| | <>
      ~s|(SELECT "oid" FROM pg_catalog.pg_database WHERE "datname" = current_database())::text)|
  end

  defp sync_tokens_digest_sql do
    ~s|(SELECT #{sync_tokens_digest_expression()} FROM "#{Mapper.system_schema()}"."sync_token_renewed_on_write_loss")|
  end

  # The digest of the sync tokens and the start time as a number, since its text form follows each
  # session's settings: a clean restart keeps the digest and starts a new run.
  defp run_sql do
    ~s|(#{sync_tokens_digest_sql()} \|\| '/' \|\| | <>
      ~s|(extract(epoch FROM pg_catalog.pg_postmaster_start_time()) * 1000000)::bigint::text)|
  end

  # An advisory key of 64 bits shows in pg_locks as its high and low halves, and is scoped to one
  # database.
  defp running_saves do
    <<class_id::32, object_id::32>> = <<@serial_lock_key::signed-64>>

    statement = """
    SELECT coalesce(array_agg("virtualtransaction"), '{}'), #{run_sql()}
    FROM pg_catalog.pg_locks
    WHERE "locktype" = 'advisory' AND "classid" = $1 AND "objid" = $2 AND "objsubid" = 1
      AND "mode" = 'ShareLock' AND "granted"
      AND "database" = (
        SELECT "oid" FROM pg_catalog.pg_database WHERE "datname" = current_database()
      )
    """

    {:ok, %Postgrex.Result{rows: [[saves, run]]}} =
      Connection.query(statement, [class_id, object_id])

    {MapSet.new(saves), run}
  end
end
