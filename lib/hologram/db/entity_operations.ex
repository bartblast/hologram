defmodule Hologram.DB.EntityOperations do
  @moduledoc false

  # The entity row and edge operations of the database gateway. The public surface lives
  # on Hologram.DB - these functions back its delegates, which also carry the docs.

  # SQL statements in this module interpolate ONLY framework-derived identifiers (always
  # through Mapper.quote_identifier/1) and $n placeholders - every value travels as a bound
  # param. The sobelow_skip markers on the emitting functions record that invariant.

  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.Commons.KernelUtils
  alias Hologram.DB
  alias Hologram.DB.Authority
  alias Hologram.DB.Clock
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.DB.Revisions
  alias Hologram.DB.SetLock
  alias Hologram.DB.SortKey
  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator
  alias Hologram.MisuseError
  alias Hologram.Policy

  # The :stamp option gives the moment a writer elsewhere made the change, which only the log keeps: an
  # edge has no revision and no times of its own. The :clock_stamp option gives the node's clock reading,
  # as for an update. Without them the node's own clock answers for both of the log's times.
  @doc false
  @spec add_relationship(module, String.t(), atom, String.t(), keyword) :: :ok
  # sobelow_skip ["SQL.Query"]
  def add_relationship(entity_type, id, relationship_name, target_id, opts \\ []) do
    join_table = fetch_join_table!(entity_type, relationship_name)
    validate_id!(id)
    validate_id!(target_id)

    statement =
      ~s|INSERT INTO #{qualified_table(join_table.name)} ("source_id", "target_id") VALUES ($1, $2) ON CONFLICT DO NOTHING|

    encoded_id = Codec.encode(id, :id)
    encoded_target_id = Codec.encode(target_id, :id)

    effect =
      opts
      |> effect_times()
      |> Map.merge(%{
        op: :add_relationship,
        entity_type: entity_type,
        entity_id: id,
        relationship: relationship_name,
        target_id: target_id
      })

    {:ok, :ok} =
      Connection.transaction(fn ->
        target_type = Entity.related_type(entity_type, relationship_name)

        Policy.locked_set_links()
        |> SetLock.edge_owners(entity_type, id, relationship_name, target_id)
        |> SetLock.enter!([{entity_type, id}, {target_type, target_id}])

        run_edge_change!(statement, [encoded_id, encoded_target_id], effect)
      end)

    :ok
  end

  # Every column gets the write's stamp as its revision, but for the given ones, by field, which get the
  # given revision.
  @doc false
  @spec create(struct, %{atom => non_neg_integer}) ::
          {:ok, struct} | {:error, %{atom => list(atom | {atom, any})}}
  def create(entity, revisions \\ %{}) do
    entity_type = entity.__struct__

    # Values are judged first - no write is attempted for an entity the declarations already
    # refuse.
    result =
      case Entity.validate(entity) do
        :ok ->
          # The transaction's own shape is the contract: its value is the stamped entity, and
          # whatever refused the write rolls back as its reason.
          Connection.transaction(fn ->
            {stamped_entity, %Postgrex.Result{rows: [[seq]]}} = insert(entity, "", revisions)

            Oplog.append([create_effect(stamped_entity, seq)])

            # The grants ride in the create's own transaction rather than opening one each -
            # a row never exists without its creator's roles, and a nested transaction per
            # grant would be a savepoint per grant once transactions nest.
            insert_creator_grants(stamped_entity)

            stamped_entity
          end)

        {:error, violations} ->
          {:error, violations}
      end

    # Whatever refused it, the answer is completed the same way - one merge point, so a caller
    # cannot tell from the map's shape which layer got there first.
    case result do
      {:ok, stamped_entity} ->
        {:ok, stamped_entity}

      {:error, refusal} ->
        violations = write_violations!(entity_type, refusal)
        values = Map.from_struct(entity)

        {:error, advisory_violations(entity_type, values, %{}, entity.id, violations)}
    end
  end

  @doc false
  @spec create_if_absent(struct) :: :created | :present
  def create_if_absent(entity) do
    # Answers which of the two happened, because a caller writing on somebody's behalf has
    # something to say about it: a batch reports a grant the server already held as a write that
    # took no effect, where the framework's own grant writing has no use for the distinction.
    #
    # The framework writes its own grants through here, so a database refusal is a broken
    # invariant rather than something a caller can answer - it raises where create/1 explains.
    case Connection.transaction(fn -> insert_if_absent(entity) end) do
      {:ok, outcome} -> outcome
      {:error, error} -> raise error
    end
  end

  # The values a statement returned for one row, in the order `persisted_columns/1` gives - which
  # is the order every statement selecting a whole row builds its column list in.
  @doc false
  @spec decode_row(module, list) :: struct
  def decode_row(entity_type, values) do
    %{columns: columns} = Map.fetch!(DB.mapping(), entity_type)

    # Exactly one revisions column per table, by construction - it is framework state rather
    # than a value the entity declares, so it lands in the metadata and never as a field.
    {[{revisions_column, revisions_value}], field_pairs} =
      entity_type
      |> persisted_columns()
      |> Enum.zip(values)
      |> Enum.split_with(fn {column, _value} -> column.source == :revisions end)

    fields =
      Map.new(field_pairs, fn {column, value} ->
        {field_name(column), Codec.decode(value, column.type)}
      end)

    stored_revisions = Codec.decode(revisions_value, revisions_column.type)

    revisions =
      columns
      |> Revisions.effective(stored_revisions, fields.created_at)
      |> Map.new(fn {column, revision} -> {field_name(column), revision} end)

    struct!(entity_type, Map.put(fields, :__meta__, %Metadata{revisions: revisions}))
  end

  # Takes the options of add_relationship/5. The edges that go with the row have its times in the log.
  @doc false
  @spec delete(module, String.t(), keyword) ::
          :ok | {:error, {:referenced_by, %{entity_type: module, relationship: atom}}}
  def delete(entity_type, id, opts \\ []) do
    validate_id!(id)

    %{table: table, join_tables: join_tables} = Map.fetch!(DB.mapping(), entity_type)

    encoded_id = Codec.encode(id, :id)

    transaction_result =
      Connection.transaction(fn ->
        # The row is locked before its edges go. An edge added from it meanwhile would otherwise
        # commit between the two statements, and the join table's key on the source would refuse
        # the row. Locked, a write adding one first is waited for, and its edge goes with the row;
        # a new edge added after waits on the lock and fails once the row is gone. A type with no
        # to-many has no edge to race, and the row's own delete takes the lock. The struct verb
        # and the batch already hold the row, so this takes the locks in the order they do.
        if join_tables == [] or lock_row?(table, encoded_id) do
          delete_locked_row(entity_type, id, table, join_tables, encoded_id, opts)
        end

        :ok
      end)

    case transaction_result do
      {:ok, :ok} -> :ok
      {:error, _reason} = error -> error
    end
  end

  # The row of the given type and id as the newest delete with a seq above the given one removed it,
  # for a row that is gone: its fields, and its created_at and updated_at as it last held them. Every
  # settable field's revision is the delete's stamp, so once restore/1 puts the row back, an edit made
  # before the delete loses against it and one made after it wins, whatever order they arrive in. The
  # metadata's stamp is the delete's too, for a caller to weigh an edit of a type with no settable
  # fields against it. Returned with the delete's seq, which restore/1 checks is still the newest.
  # Nil when the row stands, when no delete sits above the seq, when the newest was written under
  # another model or by a batch of the given replica, whose writer knew the row was gone, or when a
  # value it kept doesn't read back as its field's type.
  @doc false
  @spec deleted_since(module, String.t(), non_neg_integer, String.t()) ::
          {struct, pos_integer} | nil
  def deleted_since(entity_type, id, seq, replica_id) do
    with nil <- get(entity_type, id),
         %{old_data: old_data, seq: delete_seq, written_at: deleted_at} <-
           Oplog.last_delete_after(entity_type, id, seq, Model.digest(), replica_id),
         {:ok, fields} <- decode_deleted(entity_type, old_data) do
      revision = DateTime.to_unix(deleted_at, :microsecond)

      revisions =
        for column <- persisted_columns(entity_type),
            Revisions.settable?(column),
            into: %{},
            do: {field_name(column), revision}

      entity =
        struct!(
          entity_type,
          Map.merge(fields, %{id: id, __meta__: %Metadata{revisions: revisions, stamp: revision}})
        )

      {entity, delete_seq}
    else
      _not_deleted -> nil
    end
  end

  # Puts a row deleted_since/4 returned back, under its id, with the values, the created_at and
  # updated_at and the revisions it carries, and new server times and numbers. The log records a
  # create written at its updated_at, its last edit. No creator grants: the roles granted on the
  # row when it was created were never revoked, so they hold again.
  #
  # A row already standing under the id is left as it is and answered, so two writers restoring one
  # row at once both end with it. The insert waits for the other's to commit, and the read takes the
  # row FOR KEY SHARE, like a reference to it would, so it stays until the caller's transaction ends.
  # The values are judged as a create's are, and a refusal, like a unique value taken since or a
  # to-one target that's gone too, rolls back whatever this wrote. The refusal names what refused
  # first, not every field that would: a caller asks only whether the row came back. A row deleted
  # again since it was read, standing again or not, is refused with :deleted_again, for the caller
  # to read it once more.
  @doc false
  @spec restore({struct, pos_integer}) ::
          {:ok, struct} | {:error, %{atom => list(atom | {atom, any})} | :deleted_again}
  def restore({entity, delete_seq}) do
    entity_type = entity.__struct__

    result =
      case Entity.validate(entity) do
        :ok ->
          Connection.transaction(fn -> insert_restored(entity, delete_seq) end)

        {:error, violations} ->
          {:error, violations}
      end

    case result do
      {:ok, row} ->
        {:ok, row}

      # The conflict clause skips only a row under the same id. Two writers restoring a row with
      # another unique value at once both pass that check before either inserts, and the second then
      # waits for the first and is refused on the other value - by the row it was restoring, which is
      # read here once the refusal is rolled back.
      {:error, %Postgrex.Error{} = refusal} ->
        case get(entity_type, entity.id, lock: :key_share) do
          nil -> {:error, write_violations!(entity_type, refusal)}
          row -> {:ok, row}
        end

      {:error, violations} ->
        {:error, violations}
    end
  end

  # Takes the options of add_relationship/5.
  @doc false
  @spec delete_relationship(module, String.t(), atom, String.t(), keyword) :: :ok
  # sobelow_skip ["SQL.Query"]
  def delete_relationship(entity_type, id, relationship_name, target_id, opts \\ []) do
    join_table = fetch_join_table!(entity_type, relationship_name)
    validate_id!(id)
    validate_id!(target_id)

    statement =
      ~s|DELETE FROM #{qualified_table(join_table.name)} WHERE "source_id" = $1 AND "target_id" = $2|

    encoded_id = Codec.encode(id, :id)
    encoded_target_id = Codec.encode(target_id, :id)

    effect =
      opts
      |> effect_times()
      |> Map.merge(%{
        op: :delete_relationship,
        entity_type: entity_type,
        entity_id: id,
        relationship: relationship_name,
        target_id: target_id
      })

    {:ok, :ok} =
      Connection.transaction(fn ->
        run_edge_change!(statement, [encoded_id, encoded_target_id], effect)
      end)

    :ok
  end

  # With lock: :update the row is read FOR UPDATE, so it stays as read until the enclosing
  # transaction ends - what a write evaluated against the row as it stands needs, since nothing
  # can change the row between the evaluation and the write. With lock: :share it is read FOR
  # SHARE: other readers may share it, and a change to it waits for the transaction - what a
  # write's evaluation needs of a row it only reads.
  #
  # With lock: :no_key_update it is read FOR NO KEY UPDATE, the lock an update of columns other than
  # the key takes anyway: held like :update's, except that a row being inserted with a reference to
  # this one does not wait for it, nor this read for that insert.
  #
  # With lock: :key_share it is read FOR KEY SHARE, the lock an insert's foreign key check takes on
  # the row it references: the row can't be deleted or have its key changed until the transaction
  # ends, while an update of its other columns goes ahead.
  @doc false
  @spec get(module, String.t(), keyword) :: struct | nil
  # sobelow_skip ["SQL.Query"]
  def get(entity_type, id, opts \\ []) do
    validate_id!(id)

    %{table: table} = Map.fetch!(DB.mapping(), entity_type)

    column_list =
      entity_type
      |> persisted_columns()
      |> Enum.map_join(", ", &Mapper.quote_identifier(&1.name))

    lock_clause = lock_clause(opts[:lock])

    statement =
      ~s|SELECT #{column_list} FROM #{qualified_table(table)} WHERE "id" = $1#{lock_clause}|

    encoded_id = Codec.encode(id, :id)

    case Connection.query(statement, [encoded_id]) do
      {:ok, %Postgrex.Result{rows: []}} ->
        nil

      {:ok, %Postgrex.Result{rows: [row]}} ->
        decode_row(entity_type, row)

      {:error, error} ->
        raise error
    end
  end

  # The :stamp option gives the revision every column this statement sets takes, for a write
  # authored elsewhere. Without it the node's own clock answers, which is every server-side write.
  # The :deltas option gives the counters to move by an amount rather than set - `%{name => amount}`
  # over required integer attributes, applied in the statement as `column + amount` and judged
  # against the declarations on the value the statement leaves.
  # A sort-key or search-key companion is derived from the value beside it rather than stored as a
  # field, so it is not part of a row as an entity holds one - which makes this the column list of
  # every statement that reads or returns a whole row.
  @doc false
  @spec persisted_columns(module) :: list(map)
  def persisted_columns(entity_type) do
    %{columns: columns} = Map.fetch!(DB.mapping(), entity_type)

    Enum.reject(columns, &Mapper.derived?/1)
  end

  # Every row that points at the row with the given id now, over every relationship of every type
  # whose target is the given type: a to-one by its reference, a to-many by an edge. What can refuse
  # the row's delete, all of it rather than the first the database names.
  @doc false
  @spec referrers(module, String.t()) :: list({:reference | :edge, module, atom, String.t()})
  # sobelow_skip ["SQL.Query"]
  def referrers(entity_type, id) do
    validate_id!(id)

    mapping = DB.mapping()
    %{table: table} = Map.fetch!(mapping, entity_type)
    encoded_id = Codec.encode(id, :id)

    mapping
    |> Enum.sort_by(fn {referrer_type, _entry} -> inspect(referrer_type) end)
    |> Enum.flat_map(fn {referrer_type, entry} ->
      references =
        for %{references: ^table, source: {:relationship, relationship}} = column <-
              entry.columns,
            [referrer_id] <-
              referrer_rows(
                ~s|SELECT "id" FROM #{qualified_table(entry.table)} | <>
                  ~s|WHERE #{Mapper.quote_identifier(column.name)} = $1 ORDER BY "id"|,
                encoded_id
              ),
            do: {:reference, referrer_type, relationship, Codec.decode(referrer_id, :id)}

      edges =
        for %{target_table: ^table} = join_table <- entry.join_tables,
            [source_id] <-
              referrer_rows(
                ~s|SELECT "source_id" FROM #{qualified_table(join_table.name)} | <>
                  ~s|WHERE "target_id" = $1 ORDER BY "source_id"|,
                encoded_id
              ),
            do: {:edge, referrer_type, join_table.relationship, Codec.decode(source_id, :id)}

      references ++ edges
    end)
  end

  # The rows of a set relationship of the row with the given id, as stored and in id order: an
  # inverse of a to-one by the reference its rows hold, a to-many by its join table, an inverse of a
  # to-many by the join table of the relationship it reverses, read the other way. With lock: :share
  # the rows are read FOR SHARE, and so are the pairs of a join table - a pair removed takes a row
  # out of the set as surely as the row's own change does.
  @doc false
  @spec related_rows(module, String.t(), atom, keyword) :: list(struct)
  # sobelow_skip ["SQL.Query"]
  def related_rows(entity_type, id, relationship_name, opts \\ []) do
    validate_id!(id)

    target_type = Entity.related_type(entity_type, relationship_name)
    %{table: target_table} = Map.fetch!(DB.mapping(), target_type)

    column_list =
      target_type
      |> persisted_columns()
      |> Enum.map_join(", ", &~s|"$r".#{Mapper.quote_identifier(&1.name)}|)

    from_sql =
      related_rows_from_sql(entity_type, relationship_name, qualified_table(target_table))

    statement =
      ~s|SELECT #{column_list} FROM #{from_sql} ORDER BY "$r"."id"#{lock_clause(opts[:lock])}|

    case Connection.query(statement, [Codec.encode(id, :id)]) do
      {:ok, %Postgrex.Result{rows: rows}} -> Enum.map(rows, &decode_row(target_type, &1))
      {:error, error} -> raise error
    end
  end

  @doc false
  @spec update(module, String.t(), map | keyword, keyword) ::
          :ok | {:error, :entity_not_found | %{atom => list(atom | {atom, any})}}
  def update(entity_type, id, changes, opts \\ [])

  # A grant's id is derived from who holds which role where, so a grant with any of those changed in
  # place would no longer be the grant its id names. Nor would the log say what it granted before:
  # the entity a grant names is an attribute rather than a reference, so its old value is not
  # recorded. Revoking and granting again says the same thing, and leaves both in the log.
  def update(RoleGrant, _id, _changes, _opts), do: raise_grant_update!()

  # sobelow_skip ["SQL.Query"]
  def update(entity_type, id, changes, opts) do
    %{table: table, columns: columns} = Map.fetch!(DB.mapping(), entity_type)
    columns_by_field = columns_by_field(entity_type)

    changes_map = Map.new(changes)
    sorted_changes = Enum.sort(changes_map)

    deltas_map =
      opts
      |> Keyword.get(:deltas, %{})
      |> Map.new()

    sorted_deltas = Enum.sort(deltas_map)

    validate_changes!(entity_type, sorted_changes, sorted_deltas, columns_by_field)
    validate_id!(id)

    # Values are judged before the statement is built - nothing is written for changes the
    # declarations already refuse, or for an amount the statement couldn't be handed.
    result =
      case validate_update(entity_type, changes_map, deltas_map) do
        :ok ->
          change_entries =
            Enum.map(sorted_changes, fn {name, value} ->
              column = columns_by_field[name]

              {column, Codec.encode(value, column.type)}
            end)

          delta_entries =
            Enum.map(sorted_deltas, fn {name, amount} ->
              column = columns_by_field[name]

              {column, Codec.encode(amount, column.type)}
            end)

          # A value entry sets its column, a delta entry moves it - in the statement, never
          # read-then-set, so two updates that overlap add up whether or not a lock is held.
          set_entries =
            Enum.map(change_entries ++ companion_entries(columns, sorted_changes), &{&1, :value}) ++
              Enum.map(delta_entries, &{&1, :delta})

          set_list =
            set_entries
            |> Enum.with_index(1)
            |> Enum.map_join(", ", fn {{{column, _value}, form}, index} ->
              assignment(form, column, index)
            end)

          stamp_placeholder = length(set_entries) + 1
          updated_at_placeholder = length(set_entries) + 2
          server_updated_at_placeholder = length(set_entries) + 3
          id_placeholder = length(set_entries) + 4

          # One stamp for the whole statement, so every column it sets reads as set together.
          set_columns =
            set_entries
            |> Enum.map(fn {{column, _value}, _form} -> column end)
            |> Enum.filter(&Revisions.settable?/1)

          revisions_assignment = revisions_assignment(set_columns, stamp_placeholder)

          reference_fields = reference_fields(sorted_changes, columns_by_field)

          # A moved column comes back: the value the statement left is the only one the
          # declarations can be judged on, and what the effect records.
          delta_columns = Enum.map(delta_entries, fn {column, _amount} -> column end)

          returning_list =
            Enum.join(
              [
                ~s|"server_updated_seq"|
                | Enum.map(delta_columns, &Mapper.quote_identifier(&1.name))
              ],
              ", "
            )

          # GREATEST in the statement, never read-then-set, since the row isn't always locked before
          # it: an older edit that lands late leaves updated_at at the newer one's moment.
          statement =
            ~s|UPDATE #{qualified_table(table)} SET #{set_list}, #{revisions_assignment}, "updated_at" = GREATEST("updated_at", $#{updated_at_placeholder}), "server_updated_at" = $#{server_updated_at_placeholder}, "server_updated_seq" = #{Oplog.next_seq_sql()} WHERE "id" = $#{id_placeholder} RETURNING #{returning_list}|

          changed_values = Enum.map(set_entries, fn {{_column, value}, _form} -> value end)

          # A caller that judged the row this leaves read the clock for it, so what it ranked by
          # these timestamps is what lands.
          clock_stamp = opts[:clock_stamp]

          stamp = Keyword.get_lazy(opts, :stamp, fn -> clock_stamp || Clock.stamp() end)
          written_at = written_at(stamp)
          server_updated_at = server_written_at(opts[:stamp], written_at, clock_stamp)
          encoded_written_at = Codec.encode(written_at, :datetime)
          encoded_server_updated_at = Codec.encode(server_updated_at, :datetime)
          encoded_id = Codec.encode(id, :id)

          params =
            changed_values ++ [stamp, encoded_written_at, encoded_server_updated_at, encoded_id]

          # The transaction's reason is whatever refused the write, the way create/1's is - a
          # refusal rolls the update back rather than raising.
          Connection.transaction(fn ->
            old_data = prepare_update!(entity_type, id, changes_map, reference_fields)

            effect = %{
              op: :update,
              entity_type: entity_type,
              entity_id: id,
              new_data: changes_map,
              old_data: old_data,
              server_written_at: server_updated_at,
              written_at: written_at
            }

            run_update!(statement, params, effect, delta_columns)
          end)

        {:error, violations} ->
          {:error, violations}
      end

    # Whatever refused it, the answer is completed the same way - one merge point, so a caller
    # cannot tell from the map's shape which layer got there first.
    case result do
      {:ok, _appended} ->
        :ok

      # A missing row is an answer of its own, and nothing the violations below could explain.
      {:error, :entity_not_found} ->
        {:error, :entity_not_found}

      {:error, refusal} ->
        violations =
          overflow_violations(entity_type, id, deltas_map, refusal) ||
            write_violations!(entity_type, refusal)

        {:error, advisory_violations(entity_type, changes_map, deltas_map, id, violations)}
    end
  end

  @doc false
  @spec validate_id!(any) :: :ok
  def validate_id!(id) do
    if not Validator.attribute_value_valid?(id, :id) do
      raise MisuseError,
            "invalid id #{KernelUtils.inspect(id)} - entity ids are strings of 22 base62 characters"
    end

    :ok
  end

  # The timestamps an update leaves on the given row, given the stamp it was authored under (nil
  # being this node) and the node's clock reading - for a caller judging the row the update will
  # leave. updated_at follows the rule update/4 states in SQL: a later one the row holds stays.
  @doc false
  @spec written_timestamps(struct, pos_integer | nil, pos_integer) :: %{
          server_updated_at: DateTime.t(),
          updated_at: DateTime.t()
        }
  def written_timestamps(row, stamp, clock_stamp) do
    written_at = written_at(stamp || clock_stamp)

    %{
      server_updated_at: server_written_at(stamp, written_at, clock_stamp),
      updated_at: later_updated_at(row.updated_at, written_at)
    }
  end

  # The names update/4 refuses, refused for a caller that judges the update before making it - so a
  # misspelt field reads as the misuse it is, not as a field no rule covers.
  @doc false
  @spec validate_update!(module, map | keyword) :: :ok
  def validate_update!(RoleGrant, _changes), do: raise_grant_update!()

  def validate_update!(entity_type, changes) do
    given_changes =
      changes
      |> Map.new()
      |> Map.to_list()

    validate_changes!(entity_type, given_changes, [], columns_by_field(entity_type))
  end

  # A unique attribute is worth asking about only when the value could be compared at all: a
  # field carrying a violation of its value is not comparable, and nil never conflicts. One the
  # write already answered :unique for is answered.
  defp advisory_candidate?({name, _type, opts}, values, violations) do
    Keyword.get(opts, :unique) == true and comparable?(violations, name) and
      :unique not in Map.get(violations, name, []) and not is_nil(values[name])
  end

  # A key is worth asking about when the write sets or moves at least one of its fields - an
  # update leaving all of them alone cannot make the row repeat it - and every field it touches
  # could be compared: none carries a violation of its value. A field set to nil is compared too,
  # since nil counts as a value in a key, unless the key's condition names it: the row is then
  # outside the key. One the write already answered for is answered.
  defp advisory_key_candidate?(key, values, deltas, violations) do
    touched_fields =
      Enum.filter(key.fields, &(Map.has_key?(values, &1) or Map.has_key?(deltas, &1)))

    reason = {:unique, key.fields}

    touched_fields != [] and
      Enum.all?(touched_fields, &comparable?(violations, &1)) and
      Enum.all?(key.fields, &(reason not in Map.get(violations, &1, []))) and
      not Enum.any?(key.condition_fields, &(Map.fetch(values, &1) == {:ok, nil}))
  end

  # A to-one reference is worth asking about only when it names something to look for: nil is a
  # cleared reference rather than a missing one, and a field carrying a violation of its value
  # holds one no id column can be compared against - binding it would fail the query rather than
  # answer it. One the write already answered :unique for is answered. To-many relationships
  # have no column here at all; their edges carry their own.
  defp advisory_reference_candidates(entity_type, values, violations) do
    entity_type.__relationships__()
    |> Enum.reject(fn {_name, target, _opts} -> is_list(target) end)
    |> Enum.map(fn {name, target, opts} ->
      {name, String.to_existing_atom("#{name}_id"), target, Keyword.get(opts, :unique) == true}
    end)
    |> Enum.filter(fn {_name, field, _target, _unique?} ->
      comparable?(violations, field) and :unique not in Map.get(violations, field, []) and
        not is_nil(values[field])
    end)
  end

  # Completes an answer that stopped early. The database names the first constraint it refused
  # and abandons the statement, so every unique attribute it never reached is asked about here,
  # as is every one of them when the values failed and no write was attempted at all. References
  # are asked about the same way and for the same reason: a foreign key is enforced by a trigger
  # after the row goes in, and the first one that fails abandons the rest. A unique reference whose
  # target is there is asked whether another row already names it - one whose target is gone has
  # nothing another row could be naming. The candidate filters leave alone a field whose value
  # broke a declaration, and a question the write already answered, so an authoritative answer
  # is never replaced by an advisory one - and each pass reads the result of the one before it
  # rather than the original map, adding its reasons beside the ones a field already carries. A
  # key declared with unique is asked about last, the same way: whether another row holds the
  # values the write leaves its fields with - the ones it sets, the stored ones it moves by an
  # amount, and the stored ones it leaves alone. Advisory by nature: what is taken now may be
  # free by the resubmit, and a target alive now may be gone - the resubmit is answered by the
  # write.
  defp advisory_violations(entity_type, values, deltas, id, violations) do
    %{table: table, columns: columns} = Map.fetch!(DB.mapping(), entity_type)

    attribute_violations =
      entity_type.__attributes__()
      |> Enum.filter(&advisory_candidate?(&1, values, violations))
      |> Enum.reduce(violations, fn {name, type, _opts}, acc ->
        column = Enum.find(columns, &(&1.source == {:attribute, name}))

        if unique_value_taken?(table, column.name, values[name], type, id) do
          put_violation(acc, name, :unique)
        else
          acc
        end
      end)

    reference_violations =
      entity_type
      |> advisory_reference_candidates(values, attribute_violations)
      |> Enum.reduce(attribute_violations, fn {name, field, target, unique?}, acc ->
        cond do
          not reference_target_exists?(target, values[field]) ->
            put_violation(acc, field, :not_found)

          unique? and reference_taken?(table, columns, name, values[field], id) ->
            put_violation(acc, field, :unique)

          true ->
            acc
        end
      end)

    # Keys last, reading what the two passes above found: a reference naming no row is a value
    # nothing can be compared against.
    entity_type
    |> declared_keys(columns)
    |> Enum.reduce(reference_violations, fn key, acc ->
      if advisory_key_candidate?(key, values, deltas, acc) and
           key_taken?(table, key, values, deltas, id) do
        put_key_violation(acc, key)
      else
        acc
      end
    end)
  end

  defp assignment(:value, column, index) do
    "#{Mapper.quote_identifier(column.name)} = $#{index}"
  end

  defp assignment(:delta, column, index) do
    quoted = Mapper.quote_identifier(column.name)

    "#{quoted} = #{quoted} + $#{index}"
  end

  # A counter moved past what its column can hold aborts the statement before the value it would
  # have left can be judged, and the error names no column - it comes from int8 arithmetic rather
  # than from a constraint - so the row is asked which one. The write has rolled back by now, so
  # each counter holds what it held before it, and the move that does not fit is the one to name.
  # Advisory in the same sense the uniqueness questions below are: it describes the moment it was
  # asked. Through the struct verb the row is still locked, so there is nothing to move meanwhile.
  # A row that is gone answers nothing, and the write is refused for every counter it moved -
  # which is all that is known then.
  defp overflow_violations(entity_type, id, deltas_map, %Postgrex.Error{
         postgres: %{code: :numeric_value_out_of_range}
       })
       when deltas_map != %{} do
    case overflowing_names(entity_type, id, deltas_map) do
      [] -> Map.new(deltas_map, fn {name, _amount} -> {name, [{:type, :integer}]} end)
      names -> Map.new(names, &{&1, [{:type, :integer}]})
    end
  end

  defp overflow_violations(_entity_type, _id, _deltas_map, _refusal), do: nil

  defp overflowing_names(entity_type, id, deltas_map) do
    case get(entity_type, id) do
      nil ->
        []

      row ->
        for {name, amount} <- deltas_map,
            not Validator.attribute_value_valid?(Map.fetch!(row, name) + amount, :integer),
            do: name
    end
  end

  # Whether the value a field holds can be bound and compared: a field whose value broke a
  # declaration cannot, while one that is only known to be taken can - being taken says nothing
  # against the value itself.
  defp comparable?(violations, field) do
    violations
    |> Map.get(field, [])
    |> Enum.all?(&(&1 == :unique or match?({:unique, _fields}, &1)))
  end

  # The one place a column name is spliced into SQL as a LITERAL rather than as a quoted
  # identifier. Every name here comes from the mapping and never from a caller - the escape is
  # there because a name is still data, and a literal is the position where that would matter.
  #
  # Escaped rather than validated against a shape: a declaration name is any atom the dev writes,
  # so `attribute :"a$b"` and `attribute :Upper` both derive columns the rest of the mapping
  # handles by quoting them. A guard admitting only lowercase names would refuse an ordinary
  # update on either. This is the same doubling DDL renders its own literals with.
  defp column_literal(name) do
    "'#{String.replace(name, "'", "''")}'"
  end

  defp companion_entries(columns, sorted_changes) do
    changes_map = Map.new(sorted_changes)

    columns
    |> Enum.filter(fn column ->
      Mapper.derived?(column) and Map.has_key?(changes_map, elem(column.source, 1))
    end)
    |> Enum.map(fn %{source: {_kind, attribute_name}} = column ->
      encoded_value =
        changes_map
        |> Map.fetch!(attribute_name)
        |> derived_value(column.source)
        |> Codec.encode(column.type)

      {column, encoded_value}
    end)
  end

  defp counter_column?(%{source: {:attribute, _name}, type: :integer, null: false}), do: true

  defp counter_column?(_column), do: false

  defp derived_value(nil, _source), do: nil

  defp derived_value(value, {:search_key, _name}), do: SortKey.search_key(value)

  defp derived_value(value, {:sort_key, _name}), do: SortKey.compute(value)

  # Returns how many rows the delete removed - deleting an id nothing holds removes none, and
  # is not something that happened to tell anyone about. A foreign key that refuses it is named
  # back to the relationship that derives it, so the caller learns who still needs the row - a
  # constraint the mapping does not know is not ours and raises.
  # sobelow_skip ["SQL.Query"]
  defp delete_entity_row(entity_type, table, encoded_id) do
    column_list =
      entity_type
      |> persisted_columns()
      |> Enum.map_join(", ", &Mapper.quote_identifier(&1.name))

    statement =
      ~s|DELETE FROM #{qualified_table(table)} WHERE "id" = $1 RETURNING #{column_list}|

    case Connection.query(statement, [encoded_id]) do
      {:ok, %Postgrex.Result{rows: []}} ->
        nil

      {:ok, %Postgrex.Result{rows: [row]}} ->
        decode_row(entity_type, row)

      # A row another row references can't go. A RESTRICT key reports that as a restrict
      # violation on PostgreSQL 18 and later, and as a foreign key violation before 18 and
      # for a NO ACTION key on every version.
      {:error, %Postgrex.Error{postgres: %{code: code, constraint: constraint}} = error}
      when code in [:foreign_key_violation, :restrict_violation] ->
        case Mapper.referencing_relationship(DB.mapping(), constraint) do
          {entity_type, relationship} ->
            Connection.rollback(
              {:referenced_by, %{entity_type: entity_type, relationship: relationship}}
            )

          nil ->
            raise error
        end

      {:error, error} ->
        raise error
    end
  end

  defp delete_locked_row(entity_type, id, table, join_tables, encoded_id, opts) do
    # One reading of the clock, so the edges and the row went at the same time.
    times = effect_times(opts)
    edge_effects = delete_outgoing_edges(entity_type, id, join_tables, encoded_id)

    # Every edge the delete takes with it is recorded, ahead of the row. A reader learning the
    # entity is gone knows its own edges went with it, but the targets don't: each one's
    # inverse of the relationship lost a row, and what a read rule reads through that set may
    # have moved. Once the delete commits, nothing else says which rows those were.
    case delete_entity_row(entity_type, table, encoded_id) do
      nil ->
        :ok

      entity ->
        edge_effects
        |> Enum.concat([delete_effect(entity)])
        |> Enum.map(&Map.merge(&1, times))
        |> Oplog.append()
    end
  end

  # The effects of the removed edges, each join table's ordered by target.
  # sobelow_skip ["SQL.Query"]
  defp delete_outgoing_edges(entity_type, id, join_tables, encoded_id) do
    Enum.flat_map(join_tables, fn join_table ->
      statement =
        ~s|DELETE FROM #{qualified_table(join_table.name)} WHERE "source_id" = $1 RETURNING "target_id"|

      case Connection.query(statement, [encoded_id]) do
        {:ok, %Postgrex.Result{rows: rows}} ->
          removed_edge_effects(entity_type, id, join_table.relationship, rows)

        {:error, error} ->
          raise error
      end
    end)
  end

  # The creating user takes the entity type's creator roles as the row is inserted, in the
  # same transaction - so a row never exists without whoever made it holding its roles.
  # Creating with no user grants nothing, which is what the trusted tier wants, and a signed-out
  # visitor or an actor no user entity can be has nobody to grant to, since a grant names a user.
  defp creator_grants(entity) do
    entity_type = entity.__struct__

    case Context.actor_entity_id() do
      nil ->
        []

      actor_user_id ->
        entity_type.__roles__()
        |> Enum.filter(fn {_name, opts} -> Keyword.get(opts, :granted_to) == :creator end)
        |> Enum.map(&creator_grant(&1, entity, entity_type, actor_user_id))
    end
  end

  # The id is derived from the grant, as every writer of the store derives it - a creator's grant
  # and the same grant made later from a browser are one row.
  defp creator_grant({role_name, _opts}, entity, entity_type, actor_user_id) do
    %RoleGrant{
      id: RoleGrant.derive_id(actor_user_id, entity_type, entity.id, role_name),
      entity_id: entity.id,
      entity_type: entity_type,
      granted_by_id: actor_user_id,
      role: role_name,
      user_id: actor_user_id
    }
  end

  defp encoded_column_value(entity, %{source: {kind, attribute_name}} = column)
       when kind in [:search_key, :sort_key] do
    entity
    |> Map.fetch!(attribute_name)
    |> derived_value(column.source)
    |> Codec.encode(column.type)
  end

  defp encoded_column_value(entity, column) do
    entity
    |> Map.fetch!(field_name(column))
    |> Codec.encode(column.type)
  end

  # The row as the update is about to change it, read only when something needs it: the locked
  # sets an update enters, or the references whose values before it the effect records. Read FOR
  # UPDATE, so nothing can move the row between this read and the update - the value read is the
  # one the statement replaces, and a set entered for the row is the set the update takes it
  # into. Read plainly, a move committed in between would leave the update taking the row back into
  # a set it read the row in, without that set's lock. FOR UPDATE rather than the weaker FOR NO KEY
  # UPDATE an update of a non-key column takes: an update changing a unique column takes FOR
  # UPDATE, and upgrading to it from the weaker lock can deadlock against an insert referencing
  # the row.
  #
  # A row that is not there rolls the update back here, as the statement does. Its absence locks
  # nothing, so a row inserted with that id and committed before the statement runs would be the
  # row the statement changes - with nothing read of what it held.
  defp current_row(_entity_type, _id, false = _enters_sets?, []), do: nil

  defp current_row(entity_type, id, _enters_sets?, _reference_fields) do
    get(entity_type, id, lock: :update) || Connection.rollback(:entity_not_found)
  end

  # An update enters the locked sets its changed references name - see Hologram.DB.SetLock. A
  # reference set to the value the row already holds enters nothing, as its foreign key check takes
  # nothing, so the current row (see current_row/4) tells the two apart.
  defp enter_sets!(links, entity_type, changes, current) do
    changed =
      Map.filter(changes, fn {name, value} -> Map.fetch!(current, name) != value end)

    links
    |> SetLock.row_owners(entity_type, changed)
    |> SetLock.enter!(reference_targets(entity_type, changed))
  end

  defp fetch_join_table!(entity_type, relationship_name) do
    %{join_tables: join_tables} = Map.fetch!(DB.mapping(), entity_type)

    case Enum.find(join_tables, &(&1.relationship == relationship_name)) do
      nil ->
        raise MisuseError,
              "invalid relationship for #{inspect(entity_type)} - #{inspect(relationship_name)} is not a declared to-many relationship"

      join_table ->
        join_table
    end
  end

  # The keys the entity type declares with unique, each as the fields a violation names - an
  # attribute by its name, a to-one by its `<name>_id` reference field - beside the columns that
  # hold them, in declared order, and the fields its condition leaves a row out of the key for
  # when they hold nil, named the same way.
  defp declared_keys(entity_type, columns) do
    Enum.map(entity_type.__uniques__(), fn {names, opts} ->
      key_columns = Enum.map(names, &key_column(columns, &1))

      condition_fields =
        opts
        |> Keyword.get(:when, [])
        |> Enum.map(fn {name, _predicate} -> field_name(key_column(columns, name)) end)

      %{
        columns: key_columns,
        condition_fields: condition_fields,
        fields: Enum.map(key_columns, &field_name/1)
      }
    end)
  end

  defp key_column(columns, name) do
    Enum.find(columns, &(&1.source in [{:attribute, name}, {:relationship, name}]))
  end

  defp field_name(%{source: :system, name: name}), do: String.to_existing_atom(name)

  defp field_name(%{source: {:attribute, name}}), do: name

  defp field_name(%{source: {:relationship, name}}), do: String.to_existing_atom("#{name}_id")

  # Given times, the row takes its created_at and updated_at from them rather than from the stamp.
  # sobelow_skip ["SQL.Query"]
  defp insert(entity, conflict_clause, given_revisions \\ %{}, times \\ nil) do
    entity_type = entity.__struct__
    %{table: table, columns: columns} = Map.fetch!(DB.mapping(), entity_type)

    # One stamp for the whole row: every column it sets was set by this write, at this moment. A
    # write authored elsewhere brings its own and it is stored as given - its writer's next write
    # says it was based on that exact value, so re-authoring it here would break that chain.
    stamp = entity.__meta__.stamp || Clock.stamp()

    now = written_at(stamp)
    server_now = server_written_at(entity.__meta__.stamp, now)

    %{created_at: created_at, updated_at: updated_at} =
      times || %{created_at: now, updated_at: now}

    created_revision = DateTime.to_unix(created_at, :microsecond)

    column_revisions =
      for column <- columns,
          Revisions.settable?(column),
          do: {column, Map.get(given_revisions, field_name(column), stamp)}

    revisions =
      Map.new(column_revisions, fn {column, revision} -> {field_name(column), revision} end)

    # The metadata starts over rather than carrying the caller's: what the struct was holding
    # toward this write has been spent by it, the stamp included, and an executor answers what
    # the row IS.
    stamped_entity = %{
      entity
      | created_at: created_at,
        server_created_at: server_now,
        server_created_seq: nil,
        server_updated_at: server_now,
        server_updated_seq: nil,
        updated_at: updated_at,
        __meta__: %Metadata{revisions: revisions}
    }

    encoded_values =
      columns
      |> Enum.reject(&Mapper.sequence?/1)
      |> Enum.map(fn
        # A column whose revision is the row's created_at, like one without a given revision on a
        # create, isn't listed - see Hologram.DB.Revisions.
        %{source: :revisions} ->
          for {column, revision} <- column_revisions,
              revision != created_revision,
              into: %{},
              do: {column.name, revision}

        column ->
          encoded_column_value(stamped_entity, column)
      end)

    column_list = Enum.map_join(columns, ", ", &Mapper.quote_identifier(&1.name))
    value_list = insert_value_list(columns)

    # A row naming an owner whose set a write rests on whole waits for that write - see
    # Hologram.DB.SetLock.
    values = Map.from_struct(entity)

    Policy.locked_set_links()
    |> SetLock.row_owners(entity_type, values)
    |> SetLock.enter!(reference_targets(entity_type, values))

    # Both numbers are one serial, so it's read once from a subquery the planner can't flatten.
    statement =
      "INSERT INTO #{qualified_table(table)} (#{column_list}) " <>
        ~s|SELECT #{value_list} FROM (SELECT #{Oplog.next_seq_sql()} AS "n" OFFSET 0) AS "$serial"| <>
        conflict_clause <> ~s| RETURNING "server_created_seq"|

    case Connection.query(statement, encoded_values) do
      {:ok, result} ->
        {stamped_entity, result}

      # The writer explains nothing: it rolls back with what refused it, and the verb that was
      # asked to write turns that into an answer or re-raises it.
      {:error, error} ->
        Connection.rollback(error)
    end
  end

  # What an insert's select list gives each column: the serial for a sequence number, and for any
  # other column the next bound value.
  defp insert_value_list(columns) do
    {values, _next} =
      Enum.map_reduce(columns, 1, fn column, next ->
        if Mapper.sequence?(column),
          do: {~s|"$serial"."n"|, next},
          else: {"$#{next}", next + 1}
      end)

    Enum.join(values, ", ")
  end

  # The grants rest on the granted_to: :creator declaration, whatever let the create itself through.
  # They are part of what the writer did then, so their effects have the create's written_at.
  defp insert_creator_grants(stamped_entity) do
    grants = creator_grants(stamped_entity)

    Authority.with_authority(:creator_grant, fn ->
      Enum.each(grants, &insert_if_absent(&1, stamped_entity.created_at))
    end)
  end

  # A written_at given is the effect's alone, in place of the row's created_at. The row's own times
  # stay as they are.
  defp insert_if_absent(entity, written_at \\ nil) do
    # The framework writes its own grants through this path, so an invalid one is a broken
    # invariant rather than something a caller can answer - it raises where create/1 returns.
    validate_entity!(entity.__struct__, entity)

    {stamped_entity, result} = insert(entity, " ON CONFLICT DO NOTHING")

    # A row that was already there is not a change, and the conflicting insert wrote
    # nothing - an effect recorded for it would be a change clients never saw happen.
    case result.rows do
      [[seq]] ->
        effect = create_effect(stamped_entity, seq)

        Oplog.append([%{effect | written_at: written_at || effect.written_at}])

        :created

      [] ->
        :present
    end
  end

  defp insert_restored(entity, delete_seq) do
    times = Map.take(entity, [:created_at, :updated_at])

    {stamped_entity, result} =
      insert(entity, ~s| ON CONFLICT ("id") DO NOTHING|, entity.__meta__.revisions, times)

    with [[seq]] <- result.rows do
      effect = create_effect(stamped_entity, seq)

      Oplog.append([%{effect | written_at: stamped_entity.updated_at}])
    end

    # Gone again only when a delete committed between the two statements.
    row =
      case get(entity.__struct__, entity.id, lock: :key_share) do
        nil -> Connection.rollback(%{id: [:not_found]})
        row -> row
      end

    deleted_again!(entity, delete_seq)

    row
  end

  # The delete the row was read from is read without a lock, so others can bring the row back, edit
  # it and delete it again before the insert: the row would then come back older than that delete.
  # A row another writer brought back from that newer delete is refused the same way, so the caller
  # doesn't take it, and keep what it restored for it, as one restored from the delete it read.
  # Checked once the row is held, after which no other delete of it can land.
  defp deleted_again!(%{__struct__: entity_type, id: id}, delete_seq) do
    if Oplog.last_delete_seq(entity_type, id) != delete_seq,
      do: Connection.rollback(:deleted_again)
  end

  # The fields a delete kept in the log, from their JSON form: every settable one, and the row's
  # created_at and updated_at.
  defp decode_deleted(entity_type, old_data) do
    entity_type
    |> persisted_columns()
    |> Enum.filter(&(Revisions.settable?(&1) or &1.name in ["created_at", "updated_at"]))
    |> Enum.reduce_while({:ok, %{}}, fn column, {:ok, fields} ->
      name = field_name(column)

      case Codec.decode_json(old_data[Atom.to_string(name)], column.type) do
        {:ok, value} -> {:cont, {:ok, Map.put(fields, name, value)}}
        :error -> {:halt, :error}
      end
    end)
  end

  # Whether another row holds the key the write would leave the row with: the values it sets,
  # beside the stored row's own for the fields it leaves alone, and the stored ones plus the
  # amount for the fields it moves. Nil counts as a value, as in the key's index: a field set to
  # nil matches the rows holding NULL there, and so does a stored NULL in a column that can hold
  # one. A column that can't hold NULL needs no NULL branch. Nor does one the key's condition
  # names: a stored NULL there leaves the row outside the key, so it matches nothing. The stored
  # values are read in the statement itself, and it asks then whether the row is there at all,
  # since a row that isn't there reads NULL in every column and would match the rows holding
  # NULL - the answer for it is no. A moved value is added up as a numeric, so a move past what the column holds answers
  # no rather than raising. The row itself is excluded, as in unique_value_taken?/5.
  # sobelow_skip ["SQL.Query"]
  defp key_taken?(table, key, values, deltas, id) do
    qualified_table = qualified_table(table)

    # The id is bound first, so the values number from 2 whichever fields the write gives. Both
    # lists are built back to front.
    {conditions, params, reads_stored?} =
      key.columns
      |> Enum.zip(key.fields)
      |> Enum.reduce({[], [Codec.encode(id, :id)], false}, fn {column, field}, acc ->
        put_key_condition(
          acc,
          column,
          {field, key.condition_fields},
          values,
          deltas,
          qualified_table
        )
      end)

    row_condition =
      if reads_stored?,
        do: [~s|EXISTS (SELECT 1 FROM #{qualified_table} WHERE "id" = $1)|],
        else: []

    key_condition =
      conditions
      |> Enum.reverse()
      |> Kernel.++(row_condition)
      |> Enum.join(" AND ")

    statement =
      ~s|SELECT EXISTS (SELECT 1 FROM #{qualified_table} WHERE #{key_condition} AND "id" != $1)|

    case Connection.query(statement, Enum.reverse(params)) do
      {:ok, %Postgrex.Result{rows: [[taken?]]}} -> taken?
      {:error, error} -> raise error
    end
  end

  # One column's condition of key_taken?/5, with its parameter when it binds one, and whether it
  # reads the stored row.
  defp put_key_condition(
         {conditions, params, reads_stored?},
         column,
         {field, condition_fields},
         values,
         deltas,
         table
       ) do
    quoted_column = Mapper.quote_identifier(column.name)
    stored = ~s|(SELECT #{quoted_column} FROM #{table} WHERE "id" = $1)|
    placeholder = "$#{length(params) + 1}"

    case {Map.fetch(values, field), Map.fetch(deltas, field)} do
      {{:ok, nil}, _delta} ->
        {["#{quoted_column} IS NULL" | conditions], params, reads_stored?}

      {{:ok, value}, _delta} ->
        condition = "#{quoted_column} = #{placeholder}"

        {[condition | conditions], [Codec.encode(value, column.type) | params], reads_stored?}

      {:error, {:ok, amount}} ->
        moved = "#{stored}::numeric + #{placeholder}::#{column.sql_type}"

        {["#{quoted_column} = #{moved}" | conditions],
         [Codec.encode(amount, column.type) | params], true}

      {:error, :error} ->
        nullable? = column.null and field not in condition_fields
        {[stored_condition(quoted_column, stored, nullable?) | conditions], params, true}
    end
  end

  # A stored NULL matches a NULL only when the column can hold one the key counts. The OR keeps
  # to forms the key's index serves.
  defp stored_condition(quoted_column, stored, true = _nullable?) do
    "(#{quoted_column} = #{stored} OR (#{quoted_column} IS NULL AND #{stored} IS NULL))"
  end

  defp stored_condition(quoted_column, stored, false), do: "#{quoted_column} = #{stored}"

  # The row holds none when it's a new struct a caller asks about before it's stored.
  defp later_updated_at(nil = _held_at, written_at), do: written_at

  defp later_updated_at(held_at, written_at) do
    if DateTime.compare(held_at, written_at) == :gt, do: held_at, else: written_at
  end

  # One clause per mode and none for anything else, so a misspelled mode fails to match rather
  # than reading the row without a lock.
  defp lock_clause(nil), do: ""

  defp lock_clause(:key_share), do: " FOR KEY SHARE"

  defp lock_clause(:no_key_update), do: " FOR NO KEY UPDATE"

  defp lock_clause(:share), do: " FOR SHARE"

  defp lock_clause(:update), do: " FOR UPDATE"

  # Whether a row holds the id, locking it FOR UPDATE when one does. An id no row holds locks
  # nothing.
  # sobelow_skip ["SQL.Query"]
  defp lock_row?(table, encoded_id) do
    statement = ~s|SELECT 1 FROM #{qualified_table(table)} WHERE "id" = $1 FOR UPDATE|

    case Connection.query(statement, [encoded_id]) do
      {:ok, %Postgrex.Result{num_rows: num_rows}} -> num_rows == 1
      {:error, error} -> raise error
    end
  end

  # What the entity now is, as the oplog records it, under the serial the row's numbers hold.
  defp create_effect(entity, seq) do
    %{
      op: :create,
      entity_type: entity.__struct__,
      entity_id: entity.id,
      new_data: declared_data(entity),
      seq: seq,
      server_written_at: entity.server_created_at,
      written_at: entity.created_at
    }
  end

  # A delete says what the row WAS, the way a create says what it became - so a row that is gone
  # stays readable for as long as the log keeps its entry. Its four times are kept too,
  # as it last held them.
  defp delete_effect(entity) do
    %{
      op: :delete,
      entity_type: entity.__struct__,
      entity_id: entity.id,
      old_data:
        entity
        |> declared_data()
        |> Map.merge(
          Map.take(entity, [:created_at, :server_created_at, :server_updated_at, :updated_at])
        )
    }
  end

  # The times the log gives a delete and a relationship change. The row holds neither, so they're
  # worked out from the options alone.
  defp effect_times(opts) do
    clock_stamp = opts[:clock_stamp] || Clock.stamp()

    %{
      server_written_at: written_at(clock_stamp),
      written_at: written_at(opts[:stamp] || clock_stamp)
    }
  end

  # The fields of a row the app declared, server_only ones included, as the oplog records them. The
  # derived companions are left out, since they're derived from the values beside them.
  defp declared_data(entity) do
    entity.__struct__
    |> persisted_columns()
    |> Enum.filter(&Revisions.settable?/1)
    |> Map.new(fn column ->
      name = field_name(column)

      {name, Map.fetch!(entity, name)}
    end)
  end

  # Every field of the key carries the reason, which names the key by its fields: a form shows
  # it beside whichever of them it holds.
  defp put_key_violation(violations, key) do
    Enum.reduce(key.fields, violations, &put_violation(&2, &1, {:unique, key.fields}))
  end

  # Beside the reasons the field already carries, in the order Entity.validate/2 lists them.
  defp put_violation(violations, field, reason) do
    Map.update(violations, field, [reason], &Enum.sort([reason | &1]))
  end

  # An edge the database already had, or already lacked, is not a change: the statement wrote
  # nothing, and an effect for it would name a moment that never happened.
  defp run_edge_change!(statement, params, effect) do
    case Connection.query(statement, params) do
      {:ok, %Postgrex.Result{num_rows: 1}} ->
        Oplog.append([effect])

      {:ok, %Postgrex.Result{}} ->
        :ok

      {:error, error} ->
        raise error
    end
  end

  # The given effect's new data is the changed fields alone, and the moved columns' values are added
  # here. The derived companions are left out, since they're derived from the values beside them.
  defp run_update!(statement, params, effect, delta_columns) do
    case Connection.query(statement, params) do
      {:ok, %Postgrex.Result{num_rows: 1, rows: [[seq | returned_values]]}} ->
        results =
          delta_columns
          |> Enum.zip(returned_values)
          |> Map.new(fn {column, value} ->
            {field_name(column), Codec.decode(value, column.type)}
          end)

        # A moved column is judged on the value the statement LEFT, which only the statement can
        # answer - a refused result rolls the statement back with the same field-keyed map a
        # refused create gets, and nothing is recorded.
        case Entity.validate(effect.entity_type, results) do
          :ok ->
            new_data = Map.merge(effect.new_data, results)

            Oplog.append([Map.merge(effect, %{new_data: new_data, seq: seq})])

          {:error, violations} ->
            Connection.rollback(violations)
        end

      {:ok, %Postgrex.Result{num_rows: 0}} ->
        Connection.rollback(:entity_not_found)

      # The writer explains nothing, the way insert/2 does not - update/3's merge point turns
      # what refused the write into an answer or re-raises it.
      {:error, error} ->
        Connection.rollback(error)
    end
  end

  # What each reference the update sets held before it, for those whose value it changes - nil for a
  # reference that was unset. A reference set to the value it holds moved nothing, so it is left
  # out, and an update moving no reference records none - nor one whose row was not read, which is
  # an update needing nothing of it.
  defp old_references(nil = _current, _changes, _reference_fields), do: nil

  defp old_references(current, changes, reference_fields) do
    old =
      reference_fields
      |> Enum.map(&{&1, Map.fetch!(current, &1)})
      |> Enum.reject(fn {field, value} -> value == Map.fetch!(changes, field) end)
      |> Map.new()

    if old == %{}, do: nil, else: old
  end

  # Everything the update needs of the row before its statement runs, in one read of it: the locked
  # sets its changed references enter are entered, and what those references held is returned for
  # the effect to record.
  defp prepare_update!(entity_type, id, changes, reference_fields) do
    links = Policy.locked_set_links()
    enters_sets? = SetLock.row_owners(links, entity_type, changes) != []

    current = current_row(entity_type, id, enters_sets?, reference_fields)

    if enters_sets? do
      enter_sets!(links, entity_type, changes, current)
    end

    old_references(current, changes, reference_fields)
  end

  defp qualified_table(table) do
    "#{Mapper.quote_identifier(Mapper.data_schema())}.#{Mapper.quote_identifier(table)}"
  end

  # The references the changes set, whose values before the update the effect records - what points
  # sync at the rows a move took the row away from.
  defp reference_fields(sorted_changes, columns_by_field) do
    for {name, _value} <- sorted_changes,
        match?({:relationship, _name}, columns_by_field[name].source),
        do: name
  end

  defp referrer_rows(statement, encoded_id) do
    case Connection.query(statement, [encoded_id]) do
      {:ok, %Postgrex.Result{rows: rows}} -> rows
      {:error, error} -> raise error
    end
  end

  defp reference_taken?(table, columns, relationship_name, target_id, id) do
    column = Enum.find(columns, &(&1.source == {:relationship, relationship_name}))

    unique_value_taken?(table, column.name, target_id, :id, id)
  end

  # Whether the row a reference names is there, asked of the TARGET type's own table - the one
  # question the mapping cannot answer from a declaration.
  # sobelow_skip ["SQL.Query"]
  defp reference_target_exists?(target, id) do
    %{table: table} = Map.fetch!(DB.mapping(), target)

    statement = ~s|SELECT EXISTS (SELECT 1 FROM #{qualified_table(table)} WHERE "id" = $1)|

    case Connection.query(statement, [Codec.encode(id, :id)]) do
      {:ok, %Postgrex.Result{rows: [[exists?]]}} -> exists?
      {:error, error} -> raise error
    end
  end

  # The rows the reference fields among the given values name - what the statement writing them has
  # its foreign key checks lock.
  defp reference_targets(entity_type, values) do
    Enum.flat_map(entity_type.__relationships__(), fn
      {name, target_type, _opts} when is_atom(target_type) ->
        case Map.get(values, String.to_existing_atom("#{name}_id")) do
          nil -> []
          target_id -> [{target_type, target_id}]
        end

      _to_many ->
        []
    end)
  end

  # A to-one reference column carries the foreign key constraint that names it back, so a target
  # row that is gone is answered the way a value violation is - by field, in Entity.validate/1's
  # shape. Existence is state rather than a value, which is why the validator never reports it.
  defp reference_violations(entity_type, %Postgrex.Error{
         postgres: %{code: :foreign_key_violation, constraint: constraint}
       }) do
    %{columns: columns} = Map.fetch!(DB.mapping(), entity_type)

    case Enum.find(columns, &(&1.fk_constraint == constraint)) do
      %{source: {:relationship, name}} -> %{String.to_existing_atom("#{name}_id") => [:not_found]}
      _no_match -> nil
    end
  end

  defp reference_violations(_entity_type, _error), do: nil

  # Where the rows of a set come from, aliased "$r" - and through a join table aliased "$rj" - with
  # the owner row's id as the only parameter.
  defp related_rows_from_sql(entity_type, relationship_name, quoted_target_table) do
    case Entity.inverse_relationship(entity_type, relationship_name) do
      %{reference?: true, forward: forward, target: target_type} ->
        %{columns: columns} = Map.fetch!(DB.mapping(), target_type)
        column = Enum.find(columns, &(&1.source == {:relationship, forward}))

        ~s|#{quoted_target_table} AS "$r" WHERE "$r".#{Mapper.quote_identifier(column.name)} = $1|

      %{forward: forward, target: target_type} ->
        join_table = fetch_join_table!(target_type, forward)

        ~s|#{qualified_table(join_table.name)} AS "$rj" JOIN #{quoted_target_table} AS "$r" | <>
          ~s|ON "$r"."id" = "$rj"."source_id" WHERE "$rj"."target_id" = $1|

      nil ->
        join_table = fetch_join_table!(entity_type, relationship_name)

        ~s|#{qualified_table(join_table.name)} AS "$rj" JOIN #{quoted_target_table} AS "$r" | <>
          ~s|ON "$r"."id" = "$rj"."target_id" WHERE "$rj"."source_id" = $1|
    end
  end

  # GREATEST is the never-decrease invariant, stated in SQL: a node whose clock runs behind
  # another's cannot lower a revision that node or a client already stored, and a lowered one
  # could equal a revision an older read still holds and so read as unmoved.
  defp revisions_assignment(set_columns, stamp_placeholder) do
    entries =
      Enum.map_join(set_columns, ", ", fn column ->
        literal = column_literal(column.name)

        ~s|#{literal}, GREATEST($#{stamp_placeholder}::int8, #{Revisions.stored_sql(literal)} + 1)|
      end)

    "\"$revisions\" = \"$revisions\" || jsonb_build_object(#{entries})"
  end

  defp removed_edge_effects(entity_type, id, relationship_name, rows) do
    rows
    |> Enum.map(fn [target_id] -> Codec.decode(target_id, :id) end)
    |> Enum.sort()
    |> Enum.map(fn target_id ->
      %{
        op: :delete_relationship,
        entity_type: entity_type,
        entity_id: id,
        relationship: relationship_name,
        target_id: target_id
      }
    end)
  end

  # The row being updated is excluded the way the unique index excludes it, so a resubmitted
  # form holding a row's own unchanged value is not refused. A create passes an id no row
  # carries yet, which excludes nothing.
  # sobelow_skip ["SQL.Query"]
  defp unique_value_taken?(table, column_name, value, type, id) do
    statement =
      ~s|SELECT EXISTS (SELECT 1 FROM #{qualified_table(table)} WHERE #{Mapper.quote_identifier(column_name)} = $1 AND "id" != $2)|

    params = [Codec.encode(value, type), Codec.encode(id, :id)]

    case Connection.query(statement, params) do
      {:ok, %Postgrex.Result{rows: [[taken?]]}} -> taken?
      {:error, error} -> raise error
    end
  end

  # A unique index derived from a `unique: true` attribute or to-one names that declaration back,
  # so a duplicate is answered the way a value violation is - by field, in Entity.validate/2's
  # shape, a reference by its `<name>_id` field. An index derived from a key the type declares
  # with unique is answered on every field of the key, the reason naming the key. Any other
  # unique index is not ours to explain and keeps raising: a duplicate primary key is a
  # framework bug rather than something a caller did, and the grant store's index derives from
  # no declaration - its type declares no key - so neither matches the shapes below.
  #
  # A retired index - one a migration keeps enforcing a replaced key under the old rules while
  # the index replacing it is built - is answered as the unique index of this type's mapping it
  # was renamed from, which a node on the release before the migration still derives.
  defp unique_violations(entity_type, %Postgrex.Error{
         postgres: %{code: :unique_violation, constraint: constraint}
       }) do
    %{columns: columns, indexes: indexes} = Map.fetch!(DB.mapping(), entity_type)

    case indexes[constraint] || retired_index(indexes, constraint) do
      %{unique: true, columns: [column_name]} ->
        case Enum.find(columns, &(&1.name == column_name)) do
          %{source: {kind, _name}} = column when kind in [:attribute, :relationship] ->
            %{field_name(column) => [:unique]}

          _column ->
            nil
        end

      %{unique: true, columns: column_names} ->
        entity_type
        |> declared_keys(columns)
        |> Enum.find(&(Enum.map(&1.columns, fn column -> column.name end) == column_names))
        |> then(&(&1 && put_key_violation(%{}, &1)))

      _index ->
        nil
    end
  end

  defp unique_violations(_entity_type, _error), do: nil

  defp retired_index(indexes, constraint) do
    if Mapper.retired_index?(constraint) do
      Enum.find_value(indexes, fn {name, index} ->
        index.unique and Mapper.retired_index_name(name) == constraint and index
      end)
    end
  end

  defp columns_by_field(entity_type) do
    %{columns: columns} = Map.fetch!(DB.mapping(), entity_type)

    columns
    |> Enum.reject(&(&1.source in [:revisions, :system] or Mapper.derived?(&1)))
    |> Map.new(&{field_name(&1), &1})
  end

  defp raise_grant_update! do
    raise MisuseError,
          "cannot update #{inspect(RoleGrant)} - a role grant is never changed in place, revoke the role and grant the new one instead"
  end

  # The driver raises on an amount its int8 parameter can't hold, before the statement runs, so
  # one is refused here, in the words a move past what the column holds is refused in.
  defp validate_amounts(deltas) do
    violations =
      for {name, amount} <- deltas,
          not Validator.attribute_value_valid?(amount, :integer),
          into: %{},
          do: {name, [{:type, :integer}]}

    if violations == %{}, do: :ok, else: {:error, violations}
  end

  # The refusals below name keys in the order of their printed text, which the client reproduces
  # for any key - their term order can turn on the VM's atom table and a large map's hash.
  #
  # WARNING: must match validateChangeNames in assets/js/elixir/hologram/db.mjs.
  defp validate_changes!(entity_type, changes, deltas, columns_by_field) do
    sorted_changes = sort_by_printed_key(changes)
    sorted_deltas = sort_by_printed_key(deltas)

    if sorted_changes == [] and sorted_deltas == [] do
      raise MisuseError,
            "invalid changes for #{inspect(entity_type)} - at least one declared attribute or to-one relationship must be changed"
    end

    # A derived field has no column - it's computed from its definition - so a change or a move of
    # one is refused in the words the stages refuse it, before the guards below would call it
    # unknown or unmovable.
    validate_not_derived!(entity_type, sorted_changes, "changes")
    validate_not_derived!(entity_type, sorted_deltas, "deltas")

    # The mapper's own guard, for a caller that never met the stage's: a counter is a required
    # integer attribute, so its column is NOT NULL and the statement never meets a null to add to.
    unmovable_names =
      sorted_deltas
      |> Enum.map(fn {name, _amount} -> name end)
      |> Enum.reject(&counter_column?(columns_by_field[&1]))

    if unmovable_names != [] do
      listed_names = Enum.map_join(unmovable_names, ", ", &inspect/1)

      raise MisuseError,
            "invalid deltas for #{inspect(entity_type)} - only required integer attributes can be moved: #{listed_names}"
    end

    # A column set and moved in one statement would be assigned twice - the stage never records
    # both for one attribute, and a hand-built call gets the same refusal.
    both_names =
      sorted_deltas
      |> Keyword.keys()
      |> Enum.filter(&Keyword.has_key?(sorted_changes, &1))

    if both_names != [] do
      listed_names = Enum.map_join(both_names, ", ", &inspect/1)

      raise MisuseError,
            "invalid deltas for #{inspect(entity_type)} - a field is either changed or moved, not both: #{listed_names}"
    end

    unknown_names =
      sorted_changes
      |> Enum.map(fn {name, _value} -> name end)
      |> Enum.reject(&Map.has_key?(columns_by_field, &1))

    if unknown_names != [] do
      listed_names = Enum.map_join(unknown_names, ", ", &KernelUtils.inspect/1)

      raise MisuseError,
            "invalid changes for #{inspect(entity_type)} - only declared attributes and to-one relationships can be updated: #{listed_names}"
    end

    :ok
  end

  defp sort_by_printed_key(entries) do
    Enum.sort_by(entries, fn {key, _value} -> KernelUtils.inspect(key) end)
  end

  defp validate_entity!(entity_type, entity) do
    %{columns: columns} = Map.fetch!(DB.mapping(), entity_type)

    field_names =
      columns
      |> Enum.reject(&(&1.source in [:revisions, :system] or Mapper.derived?(&1)))
      |> Enum.map(&field_name/1)

    data = Map.take(entity, field_names)

    case Validator.validate(entity_type, data) do
      :ok ->
        :ok

      {:error, errors} ->
        raise ArgumentError, Validator.error_message(entity_type, data, errors)
    end
  end

  defp validate_not_derived!(entity_type, sorted_entries, kind) do
    derived_name =
      sorted_entries
      |> Enum.map(fn {name, _value} -> name end)
      |> Enum.find(&Derived.declared?(entity_type, &1))

    if derived_name do
      raise MisuseError,
            "invalid #{kind} for #{inspect(entity_type)} - #{Derived.read_only_message(entity_type, derived_name)}"
    end
  end

  # Both are asked whatever the other answers, because the questions asked after a refusal read
  # the violations to tell which values can still be bound, and an amount the driver can't hold
  # is one that can't. A field is never both changed and moved, so the two answers can't collide.
  defp validate_update(entity_type, changes, deltas) do
    case {Entity.validate(entity_type, changes), validate_amounts(deltas)} do
      {:ok, amounts} -> amounts
      {values, :ok} -> values
      {{:error, values}, {:error, amounts}} -> {:error, Map.merge(values, amounts)}
    end
  end

  # The one place a refusal becomes an answer. A validator's map passes straight through - it was
  # keyed by field before any SQL ran - and a database error is explained against the entity type
  # the CALLER named. A constraint the mapping does not derive to one of that type's own columns
  # is not ours to explain and keeps raising, which is what holds the rows the framework writes
  # for itself in the same transaction - a create's creator grants - out of a caller's map.
  defp write_violations!(entity_type, %Postgrex.Error{} = error) do
    case unique_violations(entity_type, error) || reference_violations(entity_type, error) do
      nil -> raise error
      violations -> violations
    end
  end

  defp write_violations!(_entity_type, violations), do: violations

  # A row carries two pairs of timestamps. created_at and updated_at are the moment its WRITER
  # made it, which is what the stamp says - so a note written offline on Monday and synced on
  # Wednesday is filed as Monday, rather than as the moment the batch happened to arrive. A client
  # cannot send either column, and does not need to: the number it authored says when. An update
  # moves updated_at only forward, so Monday's note synced after someone's Tuesday edit of the same
  # row leaves it at Tuesday.
  defp written_at(stamp), do: DateTime.from_unix!(stamp, :microsecond)

  # server_created_at and server_updated_at are the moment the row reached THIS tier, from the
  # node's own clock. The writer's pair cannot answer what arrived since someone last looked -
  # Wednesday's sync of Monday's note is news to everyone else - nor be trusted where it must not
  # be faked, since a writer's clock may run as far back as it likes. A write the server authored
  # has no other moment, so it takes its own writer's timestamp and the two pairs agree exactly,
  # unless the row already holds a later updated_at; a stamp authored elsewhere is the writer's
  # alone, and the node's clock answers beside it. Both are the microseconds of a stamp, so the two
  # pairs compare cleanly.
  defp server_written_at(given_stamp, own_written_at, clock_stamp \\ nil)

  defp server_written_at(nil = _given_stamp, own_written_at, _clock_stamp), do: own_written_at

  defp server_written_at(_given_stamp, _own_written_at, clock_stamp) do
    written_at(clock_stamp || Clock.stamp())
  end
end
