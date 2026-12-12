defmodule Hologram.DB.EntityOperationsTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.DB.EntityOperations

  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Authority
  alias Hologram.DB.Clock
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.DB.SetLock
  alias Hologram.Entity
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.Validator
  alias Hologram.MisuseError
  alias Hologram.Query
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module10
  alias Hologram.Test.Fixtures.Entity.Module13
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module19
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module20
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module27
  alias Hologram.Test.Fixtures.Entity.Module28
  alias Hologram.Test.Fixtures.Entity.Module29
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module32
  alias Hologram.Test.Fixtures.Entity.Module4
  alias Hologram.Test.Fixtures.Entity.Module5
  alias Hologram.Test.Fixtures.Entity.Module53
  alias Hologram.Test.Fixtures.Entity.Module54
  alias Hologram.Test.Fixtures.Entity.Module58
  alias Hologram.Test.Fixtures.Entity.Module65
  alias Hologram.Test.Fixtures.Entity.Module68
  alias Hologram.Test.Fixtures.Policy.Module1, as: PolicyModule1
  alias Hologram.Test.Fixtures.Policy.Module17, as: PolicyModule17
  alias Hologram.Test.Fixtures.Policy.Module19, as: PolicyModule19
  alias Hologram.Test.Fixtures.Policy.Module26, as: PolicyModule26
  alias Hologram.Test.Fixtures.Policy.Module27, as: PolicyModule27
  alias Hologram.Test.Fixtures.Policy.Module29, as: PolicyModule29
  alias Hologram.Test.Fixtures.Role

  @key_range 4_294_967_296

  # The replica a lookup is made for, which wrote none of the deletes it finds.
  @replica_id "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e11"

  # The advisory locks the calling session holds on sets, by mode, under the keys they are named by.
  defp advisory_locks do
    statement = """
    SELECT "classid", "objid", "mode" FROM pg_catalog.pg_locks
    WHERE "locktype" = 'advisory' AND "objsubid" = 2 AND "pid" = pg_backend_pid()
    """

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, [])

    rows
    |> Enum.map(fn [classid, objid, mode] -> {mode, {signed(classid), signed(objid)}} end)
    |> Enum.sort()
  end

  defp count_edges(source_entity, target_entity) do
    count_sql =
      ~s|SELECT count(*) FROM "hologram_data"."test_fixtures_entity_module3_a_$join" WHERE "source_id" = $1 AND "target_id" = $2|

    encoded_source_id = Codec.encode(source_entity.id, :id)
    encoded_target_id = Codec.encode(target_entity.id, :id)

    {:ok, %Postgrex.Result{rows: [[count]]}} =
      Connection.query(count_sql, [encoded_source_id, encoded_target_id])

    count
  end

  defp create_channel! do
    {:ok, channel} =
      %{name: "general"}
      |> Module26.new()
      |> create()

    channel
  end

  # Text PostgreSQL's compression finds nothing to shorten in, and the same on every run: hash
  # digests of a counter, spelled in base64.
  defp incompressible_string(byte_count) do
    1..(div(byte_count, 44) + 1)
    |> Enum.map_join(fn counter ->
      :sha256
      |> :crypto.hash(<<counter::32>>)
      |> Base.encode64()
    end)
    |> binary_part(0, byte_count)
  end

  # The log's entries from the given position on, in order, as {entity type, authority, actor id}.
  defp oplog_authorities_after(seq) do
    statement =
      ~s|SELECT "entity_type", "authority", "actor_id" FROM "hologram_system"."oplog" | <>
        ~s|WHERE "seq" > $1 ORDER BY "seq"|

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, [seq])

    Enum.map(rows, fn [entity_type, authority, actor_id] ->
      {entity_type, authority, Codec.decode(actor_id, :id)}
    end)
  end

  # The times of the log's entries for the given row, in order, as {op, written_at, server_written_at}.
  defp effect_times(id) do
    statement =
      ~s|SELECT "op", "written_at", "server_written_at" FROM "hologram_system"."oplog" | <>
        ~s|WHERE "entity_id" = $1 ORDER BY "seq"|

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, [Codec.encode(id, :id)])

    Enum.map(rows, &List.to_tuple/1)
  end

  defp oplog_effects do
    statement = """
    SELECT "op", "entity_type", "entity_id", "new_data", "old_data"
    FROM "hologram_system"."oplog"
    ORDER BY "seq"
    """

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn [op, entity_type, entity_id, new_data, old_data] ->
      %{
        entity_id: Codec.decode(entity_id, :id),
        entity_type: entity_type,
        new_data: new_data,
        old_data: old_data,
        op: op
      }
    end)
  end

  # PostgreSQL shows a two-key lock's keys as unsigned.
  defp signed(key) when key >= div(@key_range, 2), do: key - @key_range

  defp signed(key), do: key

  # The stamp a writer whose clock reads the given moment authors.
  defp stamp_at(datetime), do: DateTime.to_unix(datetime, :microsecond)

  # What the row's $revisions column holds, by column name.
  defp stored_revisions(entity_type, id) do
    statement =
      ~s|SELECT "$revisions" FROM "hologram_data"."#{Mapper.table_name(entity_type)}" WHERE "id" = $1|

    {:ok, %Postgrex.Result{rows: [[revisions]]}} =
      Connection.query(statement, [Codec.encode(id, :id)])

    revisions
  end

  # The system clock can be coarser than a microsecond (Windows timer granularity reaches
  # ~16ms), making consecutive utc_now readings equal - wait until the clock has visibly
  # advanced, so that a subsequent write provably stamps a later timestamp.
  defp wait_until_clock_advances_past(datetime) do
    now = DateTime.utc_now()

    if DateTime.compare(now, datetime) == :gt do
      :ok
    else
      Process.sleep(1)
      wait_until_clock_advances_past(datetime)
    end
  end

  # The log's entries for the given row, in order, as {op, seq}.
  defp effect_seqs(id) do
    statement =
      ~s|SELECT "op", "seq" FROM "hologram_system"."oplog" WHERE "entity_id" = $1 ORDER BY "seq"|

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, [Codec.encode(id, :id)])

    Enum.map(rows, fn [op, seq] -> {op, seq} end)
  end

  describe "add_relationship/5" do
    test "refuses a source id that isn't a canonical id" do
      expected_msg =
        ~s(invalid id "1" - entity ids are strings of 22 base62 characters)

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(Module3, "1", :a, Entity.generate_id())
      end
    end

    test "refuses a target id that isn't a canonical id" do
      expected_msg =
        ~s(invalid id "1" - entity ids are strings of 22 base62 characters)

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(Module3, Entity.generate_id(), :a, "1")
      end
    end

    test "adds an edge to the join table" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      assert add_relationship(Module3, source_entity.id, :a, target_entity.id) == :ok

      assert count_edges(source_entity, target_entity) == 1
    end

    test "is idempotent" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)
      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)

      assert count_edges(source_entity, target_entity) == 1
    end

    test "records the edge it added" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      add_relationship(Module3, source_entity.id, :a, target_entity.id)

      assert effect = List.last(oplog_effects())
      assert effect.op == "add_relationship"
      assert effect.entity_type == "Hologram.Test.Fixtures.Entity.Module3"
      assert effect.entity_id == source_entity.id
      assert effect.new_data == %{"relationship" => "a", "target_id" => target_entity.id}
      assert effect.old_data == nil
    end

    test "records the server's time as both of the edge's times" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      stamp_before = Clock.stamp()
      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)
      stamp_after = Clock.stamp()

      assert {"add_relationship", written_at, written_at} =
               source_entity.id
               |> effect_times()
               |> List.last()

      assert stamp_at(written_at) in stamp_before..stamp_after
    end

    test "records the writer's time and the server's" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      written_at = ~U[2026-01-15 10:30:00.123456Z]

      stamp_before = Clock.stamp()

      :ok =
        add_relationship(Module3, source_entity.id, :a, target_entity.id,
          stamp: stamp_at(written_at)
        )

      stamp_after = Clock.stamp()

      assert {"add_relationship", ^written_at, server_written_at} =
               source_entity.id
               |> effect_times()
               |> List.last()

      assert stamp_at(server_written_at) in stamp_before..stamp_after
    end

    test "records the clock reading the caller gives as the server's time" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      written_at = ~U[2026-01-15 10:30:00.123456Z]
      clock_at = ~U[2026-01-16 10:30:00.123456Z]

      :ok =
        add_relationship(Module3, source_entity.id, :a, target_entity.id,
          clock_stamp: stamp_at(clock_at),
          stamp: stamp_at(written_at)
        )

      :ok =
        delete_relationship(Module3, source_entity.id, :a, target_entity.id,
          clock_stamp: stamp_at(clock_at)
        )

      assert [
               {"add_relationship", ^written_at, ^clock_at},
               {"delete_relationship", ^clock_at, ^clock_at}
             ] =
               source_entity.id
               |> effect_times()
               |> Enum.take(-2)
    end

    test "records nothing when the edge is already there" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)
      effects_after_first = oplog_effects()

      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)

      assert oplog_effects() == effects_after_first
    end

    test "raises when the relationship is not a declared to-many relationship" do
      expected_msg =
        "invalid relationship for Hologram.Test.Fixtures.Entity.Module3 - :b is not a declared to-many relationship"

      assert_error MisuseError, expected_msg, fn ->
        add_relationship(Module3, Entity.generate_id(), :b, Entity.generate_id())
      end
    end

    test "raises when the source or target entity is missing" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      error =
        try do
          add_relationship(Module3, source_entity.id, :a, Entity.generate_id())
        rescue
          error in Postgrex.Error -> error
        end

      assert error.postgres.code == :foreign_key_violation
    end

    # Module17's :archive holds while none of the project's labels is locked - a set stored on the
    # project itself.
    test "holds the shared lock of the owner row whose locked set a pair added from the owner's side enters" do
      {:ok, project} = create(PolicyModule17.new())
      {:ok, label} = create(PolicyModule19.new())

      assert add_relationship(PolicyModule17, project.id, :labels, label.id) == :ok
      assert advisory_locks() == [{"ShareLock", SetLock.keys(PolicyModule17, project.id)}]
    end

    # Module29's :update holds while none of its comments is flagged - the inverse of the comments'
    # marks, so the pair is added from the comment's side.
    test "holds the shared lock of the owner row whose locked set a pair added from the other side enters" do
      {:ok, comment} = create(PolicyModule27.new())
      {:ok, mark} = create(PolicyModule29.new())

      assert add_relationship(PolicyModule27, comment.id, :marks, mark.id) == :ok
      assert advisory_locks() == [{"ShareLock", SetLock.keys(PolicyModule29, mark.id)}]
    end
  end

  describe "create/2" do
    test "stores one serial as both of the row's sequence numbers" do
      {:ok, created_entity} = create(Module2.new(a: true, c: "some text"))

      stored = get(Module2, created_entity.id)

      assert is_integer(stored.server_created_seq)
      assert stored.server_updated_seq == stored.server_created_seq
    end

    test "stores the row's effect under the row's serial" do
      {:ok, created_entity} = create(Module2.new(a: true, c: "some text"))

      stored = get(Module2, created_entity.id)

      assert effect_seqs(created_entity.id) == [{"create", stored.server_created_seq}]
    end

    test "gives rows written one after another rising sequence numbers" do
      {:ok, first} = create(Module2.new(a: true, c: "first"))
      {:ok, second} = create(Module2.new(a: true, c: "second"))

      first_seq = get(Module2, first.id).server_created_seq
      second_seq = get(Module2, second.id).server_created_seq

      assert is_integer(first_seq)
      assert is_integer(second_seq)
      assert second_seq > first_seq
    end

    test "answers with no sequence numbers, since they aren't final yet" do
      {:ok, created_entity} = create(Module2.new(a: true, c: "some text"))

      assert created_entity.server_created_seq == nil
      assert created_entity.server_updated_seq == nil
    end

    test "ignores sequence numbers the struct carries" do
      {:ok, original} = create(Module2.new(a: true, c: "original"))
      stored = get(Module2, original.id)

      copy = %{stored | id: Entity.generate_id(), c: "copy", __meta__: %Metadata{}}

      {:ok, created_copy} = create(copy)

      copy_seq = get(Module2, created_copy.id).server_created_seq

      assert is_integer(stored.server_created_seq)
      assert is_integer(copy_seq)
      assert copy_seq > stored.server_created_seq
    end

    test "refuses an :id attribute value that is not an id" do
      assert create(Module58.new(a: "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f")) ==
               {:error, %{a: [type: :id]}}
    end

    test "inserts a full row and stamps every timestamp with the same value" do
      entity = Module2.new(a: true, c: "some text")

      {:ok, created_entity} = create(entity)

      assert %DateTime{} = created_entity.created_at
      assert created_entity.updated_at == created_entity.created_at
      assert created_entity.server_created_at == created_entity.created_at
      assert created_entity.server_updated_at == created_entity.created_at

      select_sql =
        ~s|SELECT "a", "b", "c" FROM "hologram_data"."test_fixtures_entity_module2" WHERE "id" = $1|

      encoded_id = Codec.encode(created_entity.id, :id)

      assert {:ok, %Postgrex.Result{rows: [[true, nil, "some text"]]}} =
               Connection.query(select_sql, [encoded_id])
    end

    test "encodes attribute values per type at the driver boundary" do
      written_at = DateTime.utc_now(:microsecond)

      entity = Module4.new(a: ~D[2026-07-19], b: written_at, d: 1.5)

      {:ok, created_entity} = create(entity)

      select_sql =
        ~s|SELECT "a", "b", "c", "d" FROM "hologram_data"."test_fixtures_entity_module4" WHERE "id" = $1|

      encoded_id = Codec.encode(created_entity.id, :id)

      assert {:ok, %Postgrex.Result{rows: [[~D[2026-07-19], ^written_at, "x", 1.5]]}} =
               Connection.query(select_sql, [encoded_id])
    end

    test "writes to-one relationship references into the reference columns" do
      {:ok, target_entity} = create(Module1.new())

      entity = Module3.new(c_id: target_entity.id)

      {:ok, created_entity} = create(entity)

      select_sql =
        ~s|SELECT "b_id", "c_id" FROM "hologram_data"."test_fixtures_entity_module3" WHERE "id" = $1|

      encoded_id = Codec.encode(created_entity.id, :id)
      encoded_target_id = Codec.encode(target_entity.id, :id)

      assert {:ok, %Postgrex.Result{rows: [[nil, ^encoded_target_id]]}} =
               Connection.query(select_sql, [encoded_id])
    end

    test "records the insert as an effect carrying every field the app declared" do
      {:ok, parent} = create(Module65.new(secret: "a", status: :draft, title: "parent"))

      {:ok, created_entity} =
        %{parent_id: parent.id, secret: "b", status: :paid, title: "child"}
        |> Module65.new()
        |> create()

      assert [_parent_effect, effect] = oplog_effects()
      assert effect.op == "create"
      assert effect.entity_type == "Hologram.Test.Fixtures.Entity.Module65"
      assert effect.entity_id == created_entity.id

      assert effect.new_data == %{
               "note" => nil,
               "parent_id" => parent.id,
               "secret" => "b",
               "status" => "paid",
               "title" => "child"
             }

      assert effect.old_data == nil
    end

    test "records the creator's grants after the entity they are granted on" do
      {:ok, user} =
        %{email: "creator@example.com"}
        |> Module14.new()
        |> create()

      {:ok, created_entity} =
        Context.with_actor(user.id, fn ->
          create(PolicyModule1.new())
        end)

      effects = oplog_effects()

      assert [_user, entity_effect | grant_effects] = effects
      assert entity_effect.entity_id == created_entity.id

      assert Enum.map(grant_effects, & &1.entity_type) == [
               "Hologram.Auth.RoleGrant",
               "Hologram.Auth.RoleGrant"
             ]

      assert Enum.map(grant_effects, &Map.fetch!(&1.new_data, "role")) == ["maintainer", "owner"]
    end

    test "stamps every settable column with the insert's stamp" do
      {:ok, required_target} = create(Module1.new())

      {:ok, optional_target} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      {:ok, created_entity} =
        %{b_id: optional_target.id, c_id: required_target.id}
        |> Module3.new()
        |> create()

      revisions = created_entity.__meta__.revisions

      # Module3 declares no attributes and one to-many, which derives no column - so its settable
      # set is exactly its two to-one reference columns.
      stamped_fields =
        revisions
        |> Map.keys()
        |> Enum.sort()

      distinct_stamps =
        revisions
        |> Map.values()
        |> Enum.uniq()

      assert stamped_fields == [:b_id, :c_id]
      assert length(distinct_stamps) == 1
    end

    test "lists no revision in the stored row, which reloads with every one" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      stamp = stamp_at(created_entity.created_at)

      assert stored_revisions(Module2, created_entity.id) == %{}
      assert created_entity.__meta__.revisions == %{a: stamp, b: stamp, c: stamp}
      assert get(Module2, created_entity.id).__meta__.revisions == %{a: stamp, b: stamp, c: stamp}
    end

    test "stores a stamp the struct carries as every column's revision" do
      # Far past anything this node's clock would answer, so a stamp taken here rather than given
      # cannot coincide with it.
      stamp = 4_000_000_000_000_000

      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> Map.put(:__meta__, %Metadata{stamp: stamp})
        |> create()

      reloaded_entity = get(Module2, created_entity.id)

      assert created_entity.__meta__.revisions == %{a: stamp, b: stamp, c: stamp}
      assert reloaded_entity.__meta__.revisions == %{a: stamp, b: stamp, c: stamp}
    end

    test "stores the given revisions in place of the stamp" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> Map.put(:__meta__, %Metadata{stamp: 5_000})
        |> create(%{b: 7})

      assert created_entity.__meta__.revisions == %{a: 5_000, b: 7, c: 5_000}
      assert get(Module2, created_entity.id).__meta__.revisions == %{a: 5_000, b: 7, c: 5_000}
    end

    test "lists only the given revisions that differ from the stamp" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> Map.put(:__meta__, %Metadata{stamp: 5_000})
        |> create(%{b: 7, c: 5_000})

      assert {:ok, %{rows: [[%{"b" => 7} = listed]]}} =
               Connection.query(
                 ~s|SELECT "$revisions" FROM "hologram_data"."#{Mapper.table_name(Module2)}" | <>
                   ~s|WHERE "id" = $1|,
                 [Codec.encode(created_entity.id, :id)]
               )

      assert map_size(listed) == 1
    end

    test "stamps the row from the moment its writer made it" do
      # Months before this node's clock would answer - which is what a row written offline and
      # synced later carries. The moment it arrived is not the moment it was made.
      written_at = ~U[2026-01-15 10:30:00.123456Z]
      stamp = stamp_at(written_at)

      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> Map.put(:__meta__, %Metadata{stamp: stamp})
        |> create()

      assert created_entity.created_at == written_at
      assert created_entity.updated_at == written_at
      assert get(Module2, created_entity.id).created_at == written_at
    end

    # The row reached this node now, whenever its writer made it - so the server's pair is read
    # off this node's clock, between two stamps taken around the write.
    test "stamps the server's pair from this node's clock when its writer authored the stamp" do
      written_at = ~U[2026-01-15 10:30:00.123456Z]
      stamp = stamp_at(written_at)

      stamp_before = Clock.stamp()

      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> Map.put(:__meta__, %Metadata{stamp: stamp})
        |> create()

      stamp_after = Clock.stamp()

      reloaded_entity = get(Module2, created_entity.id)

      assert stamp_at(created_entity.server_created_at) in stamp_before..stamp_after
      assert created_entity.server_updated_at == created_entity.server_created_at
      assert reloaded_entity.server_created_at == created_entity.server_created_at
      assert reloaded_entity.server_updated_at == created_entity.server_created_at
      assert reloaded_entity.created_at == written_at
    end

    test "records the writer's time and the server's" do
      written_at = ~U[2026-01-15 10:30:00.123456Z]

      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> Map.put(:__meta__, %Metadata{stamp: stamp_at(written_at)})
        |> create()

      assert effect_times(created_entity.id) == [
               {"create", written_at, created_entity.server_created_at}
             ]

      assert DateTime.after?(created_entity.server_created_at, written_at)
    end

    test "records the server's time as both when its writer authored no stamp" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      now = created_entity.server_created_at

      assert effect_times(created_entity.id) == [{"create", now, now}]
    end

    # The bounds are inclusive: Windows ticks its wall clock about every 16 ms, so a row created
    # between two stamps can carry the same moment as both.
    test "stamps the row from this node's clock when its writer authored none" do
      stamp_before = Clock.stamp()

      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      stamp_after = Clock.stamp()

      assert stamp_at(created_entity.created_at) in stamp_before..stamp_after
    end

    test "answers a struct carrying nothing of the write it made" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> Map.put(:__meta__, %Metadata{claim: :trust, stamp: 4_000_000_000_000_000})
        |> create()

      assert created_entity.__meta__.claim == nil
      assert created_entity.__meta__.stamp == nil
    end

    test "reloads with the revisions it answered" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      reloaded_entity = get(Module2, created_entity.id)

      assert reloaded_entity.__meta__.revisions == created_entity.__meta__.revisions
    end

    test "returns the violation from the write itself when a unique attribute's value is taken" do
      {:ok, _entity} =
        %{slug: "x"}
        |> Module19.new()
        |> create()

      result =
        %{slug: "x"}
        |> Module19.new()
        |> create()

      assert result == {:error, %{slug: [:unique]}}
    end

    # Uniqueness is over the values an attribute holds, and nil is the absence of one.
    test "admits any number of nils in an optional unique attribute" do
      assert {:ok, _first} =
               %{code: nil, slug: "a"}
               |> Module19.new()
               |> create()

      assert {:ok, _second} =
               %{code: nil, slug: "b"}
               |> Module19.new()
               |> create()
    end

    test "writes nothing and records nothing for a conflicting insert" do
      {:ok, entity} =
        %{slug: "x"}
        |> Module19.new()
        |> create()

      result =
        %{slug: "x"}
        |> Module19.new()
        |> create()

      assert result == {:error, %{slug: [:unique]}}
      assert Enum.map(oplog_effects(), & &1.entity_id) == [entity.id]
    end

    test "returns every value violation without writing a row" do
      entity = Module2.new(b: "nope")

      assert create(entity) == {:error, %{b: [type: :integer], c: [:required]}}
      assert get(Module2, entity.id) == nil
      assert oplog_effects() == []
    end

    test "returns declared constraint option violations" do
      assert create(Module10.new(count: 0)) == {:error, %{count: [min: 1]}}
    end

    # One byte over what the unique index's btree entry carries - refused here, before the insert,
    # so PostgreSQL never gets to raise program_limit_exceeded for it.
    test "returns the byte-bound violation for a unique string its index cannot carry" do
      entity = Module19.new(slug: String.duplicate("a", 2693))

      assert create(entity) == {:error, %{slug: [max_bytes: 2692]}}
    end

    # The strings of a key share one index entry, and the share is conservative: values that
    # hold exactly their bound fit the entry whatever the key is made of. Incompressible on
    # purpose - the engine compresses an entry, and a repetitive value would prove nothing.
    test "stores the strings of a key that hold exactly their share of the index entry" do
      {:ok, owner} = create(Module1.new())

      two_strings =
        keyed(Module53, a: incompressible_string(1335), b: incompressible_string(1335))

      string_enum_reference =
        keyed(Module53, c: incompressible_string(2657), kind: :x, owner_id: owner.id)

      three_strings =
        keyed(Module53,
          d: incompressible_string(886),
          e: incompressible_string(886),
          f: incompressible_string(886)
        )

      enum_string = keyed(Module53, kind: :y, slug: incompressible_string(2673))

      assert {:ok, _entity} = create(two_strings)
      assert {:ok, _entity} = create(string_enum_reference)
      assert {:ok, _entity} = create(three_strings)
      assert {:ok, _entity} = create(enum_string)
    end

    # A string ahead of an integer is padded out to the integer's alignment, up to 7 bytes on
    # top of its 4-byte header, and four of them in one key overflow the entry when a string is
    # charged less. The lengths are the bounds themselves, read from the validator, so a bound
    # the index cannot carry fails here whatever number it is.
    test "stores the strings of a long key that hold exactly their share of the index entry" do
      max_bytes = Validator.unique_string_max_bytes(Module54)

      four_padded_strings =
        keyed(Module54,
          n1: 1,
          n2: 2,
          n3: 3,
          n4: 4,
          s1: incompressible_string(max_bytes.s1),
          s2: incompressible_string(max_bytes.s2),
          s3: incompressible_string(max_bytes.s3),
          s4: incompressible_string(max_bytes.s4),
          u: Entity.id_to_uuid(Entity.generate_id())
        )

      two_padded_strings =
        keyed(Module54,
          n1: 5,
          n2: 6,
          n3: 7,
          s5: incompressible_string(max_bytes.s5),
          s6: incompressible_string(max_bytes.s6)
        )

      assert {:ok, _entity} = create(four_padded_strings)
      assert {:ok, _entity} = create(two_padded_strings)
    end

    test "returns the byte-bound violation for a key's string over its share" do
      entity = Module53.new(a: String.duplicate("a", 1336), b: "b")

      assert create(entity) == {:error, %{a: [max_bytes: 1335]}}
    end

    test "returns reference violations" do
      assert create(Module3.new()) == {:error, %{c_id: [:required]}}

      assert create(Module3.new(c_id: "garbage")) == {:error, %{c_id: [type: :id]}}
    end

    # A well-formed id naming no row is a valid value, so it passes the declarations and the
    # write is the first thing that can know - the foreign key names the column back.
    test "returns a missing reference target from the write itself" do
      assert create(Module3.new(c_id: Entity.generate_id())) ==
               {:error, %{c_id: [:not_found]}}
    end

    test "writes nothing and records nothing for a refused reference" do
      entity = Module3.new(c_id: Entity.generate_id())

      assert create(entity) == {:error, %{c_id: [:not_found]}}
      assert get(Module3, entity.id) == nil
      assert oplog_effects() == []
    end

    # PostgreSQL enforces foreign keys by triggers after the row goes in and abandons the
    # statement at the first one that fails, so the second missing target is never its to
    # report - it is asked about after the write, the way a second taken value is.
    test "reports every missing reference target" do
      assert create(Module3.new(b_id: Entity.generate_id(), c_id: Entity.generate_id())) ==
               {:error, %{b_id: [:not_found], c_id: [:not_found]}}
    end

    # The values failed, so no write was attempted and nothing authoritative was learned - the
    # reference is asked about all the same, and one submit answers for both.
    test "reports a missing reference target beside a value violation" do
      gone_id = Entity.generate_id()

      assert create(Module13.new(parent_id: gone_id, title: nil)) ==
               {:error, %{parent_id: [:not_found], title: [:required]}}
    end

    # A cleared reference names nothing to look for, and an optional one is free to stay empty.
    test "skips a nil reference" do
      assert create(Module13.new(parent_id: nil, title: nil)) ==
               {:error, %{title: [:required]}}
    end

    # A value that is not an id cannot be bound to the existence query at all, so the field keeps
    # the violation it earned - and the reference beside it is still asked about.
    test "skips a reference carrying its own violation" do
      assert create(Module3.new(b_id: Entity.generate_id(), c_id: "garbage")) ==
               {:error, %{b_id: [:not_found], c_id: [type: :id]}}
    end

    test "reports a value violation and a taken unique value together" do
      {:ok, _entity} =
        %{code: "taken", slug: "a"}
        |> Module19.new()
        |> create()

      assert create(Module19.new(code: "taken", slug: 123)) ==
               {:error, %{code: [:unique], slug: [type: :string]}}
    end

    # PostgreSQL abandons the statement at the first constraint it refuses, so the second taken
    # value is never its to report - it is asked about after the write, the way it would be had
    # the values failed and no write been attempted at all.
    test "reports a second taken unique value the write did not reach" do
      {:ok, _entity} =
        %{code: "both_code", slug: "both_slug"}
        |> Module19.new()
        |> create()

      assert create(Module19.new(code: "both_code", slug: "both_slug")) ==
               {:error, %{code: [:unique], slug: [:unique]}}
    end

    test "returns the violation from the write itself on every field of a taken key" do
      {:ok, _entity} = create(keyed(Module53, a: "key_a", b: "key_b"))

      assert create(keyed(Module53, a: "key_a", b: "key_b")) ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]]}}
    end

    # A migration replacing the key keeps its index enforcing under the retired name until the
    # replacement is built. The rename stays in the test's transaction.
    test "returns the violation on every field of a key refused by its retired index" do
      {name, _index} =
        DB.mapping()
        |> Map.fetch!(Module53)
        |> Map.fetch!(:indexes)
        |> Enum.find(fn {_name, index} -> index.columns == ["a", "b"] end)

      Connection.query!(
        ~s|ALTER INDEX "hologram_data"."#{name}" RENAME TO "#{Mapper.retired_index_name(name)}"|
      )

      {:ok, _entity} = create(keyed(Module53, a: "retired_a", b: "retired_b"))

      assert create(keyed(Module53, a: "retired_a", b: "retired_b")) ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]]}}
    end

    test "names a key's to-one by its reference field" do
      {:ok, owner} = create(Module1.new())
      {:ok, _entity} = create(keyed(Module53, c: "key_c", kind: :x, owner_id: owner.id))

      key = [:c, :kind, :owner_id]

      assert create(keyed(Module53, c: "key_c", kind: :x, owner_id: owner.id)) ==
               {:error, %{c: [unique: key], kind: [unique: key], owner_id: [unique: key]}}
    end

    test "stores rows sharing all but one field of a key" do
      {:ok, _entity} = create(keyed(Module53, a: "shared_a", b: "one"))

      assert {:ok, _entity} = create(keyed(Module53, a: "shared_a", b: "other"))
    end

    # Nil counts as a value in a key, as it does in the key's index.
    test "returns the violation from the write itself for a key repeated through nil" do
      {:ok, _entity} = create(keyed(Module53, a: nil, b: "nil_key"))

      assert create(keyed(Module53, a: nil, b: "nil_key")) ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]]}}
    end

    test "returns the violation from the write itself for a key holding nil in every field" do
      {:ok, _entity} = create(keyed(Module53, a: nil, b: nil))

      assert create(keyed(Module53, a: nil, b: nil)) ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]]}}
    end

    test "stores rows holding nil in the same field of a key and different values in the others" do
      {:ok, _entity} = create(keyed(Module53, a: nil, b: "nil_one"))

      assert {:ok, _entity} = create(keyed(Module53, a: nil, b: "nil_other"))
    end

    # No write is attempted, so the key is asked about - and the nil compares as a value there too.
    test "reports a key repeated through nil beside a value violation of another field" do
      {:ok, _entity} = create(keyed(Module53, a: nil, b: "nil_beside"))

      assert create(keyed(Module53, a: nil, b: "nil_beside", title: 123)) ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]], title: [type: :string]}}
    end

    # Whichever of the two indexes PostgreSQL refuses first, the other key is asked about after
    # the fact - and b, which both keys hold, carries both reasons.
    test "reports a second taken key the write did not reach" do
      {:ok, _entity} = create(keyed(Module53, a: "two_a", b: "two_b", d: "two_d"))

      assert create(keyed(Module53, a: "two_a", b: "two_b", d: "two_d")) ==
               {:error,
                %{
                  a: [unique: [:a, :b]],
                  b: [unique: [:a, :b], unique: [:b, :d]],
                  d: [unique: [:b, :d]]
                }}
    end

    test "reports a taken unique value and a taken key holding it together" do
      {:ok, _entity} = create(keyed(Module53, kind: :y, slug: "both_taken"))

      assert create(keyed(Module53, kind: :y, slug: "both_taken")) ==
               {:error,
                %{kind: [unique: [:kind, :slug]], slug: [:unique, {:unique, [:kind, :slug]}]}}
    end

    # No write is attempted for values the declarations refuse, so the key is asked about.
    test "reports a taken key beside a value violation of another field" do
      {:ok, _entity} = create(keyed(Module53, a: "beside_a", b: "beside_b"))

      assert create(keyed(Module53, a: "beside_a", b: "beside_b", title: 123)) ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]], title: [type: :string]}}
    end

    # Asked advisorily, since the bad title stops the write: every value of the key is bound by
    # its own type - a boolean, a datetime, an enum and a reference.
    test "reports a taken key over fields that are not strings" do
      {:ok, owner} = create(Module1.new())

      values = [
        flag: true,
        held_at: ~U[2026-03-01 10:00:00.000000Z],
        kind: :x,
        owner_id: owner.id
      ]

      key = [:flag, :held_at, :kind, :owner_id]

      {:ok, _entity} = create(keyed(Module53, values))

      assert create(keyed(Module53, [title: 123] ++ values)) ==
               {:error,
                %{
                  flag: [unique: key],
                  held_at: [unique: key],
                  kind: [unique: key],
                  owner_id: [unique: key],
                  title: [type: :string]
                }}
    end

    # A reference naming no row is a value nothing can be compared against.
    test "leaves a key alone when its to-one names no row" do
      missing_id = Entity.generate_id()

      assert create(
               keyed(Module53, c: "missing_owner", kind: :x, owner_id: missing_id, title: 123)
             ) ==
               {:error, %{owner_id: [:not_found], title: [type: :string]}}
    end

    # The grant store's own unique index derives from no declared key, so a duplicate under
    # another id is not a caller's to hear about as a violation.
    test "raises on a duplicate the grant store's unique index refuses" do
      {:ok, user} =
        %{email: "grant_duplicate@example.com"}
        |> Module14.new()
        |> create()

      {:ok, _grant} = create(role_grant(user, :owner))

      error =
        try do
          create(role_grant(user, :owner))
        rescue
          error in Postgrex.Error -> error
        end

      assert error.postgres.code == :unique_violation
    end

    # A value that broke its declaration cannot be compared with another row's.
    test "leaves a key alone when one of its fields carries a value violation" do
      {:ok, _entity} = create(keyed(Module53, a: "broken_a", b: "broken_b"))

      assert create(keyed(Module53, a: "broken_a", b: 123)) == {:error, %{b: [type: :string]}}
    end

    # Module68's key leaves out the rows holding nil in number, whatever their workspace.
    test "stores any number of rows holding nil in the field a key's condition names" do
      {:ok, workspace} = create(Module1.new())

      for _index <- 1..3 do
        assert {:ok, _entity} = create(Module68.new(workspace_id: workspace.id, number: nil))
      end
    end

    test "returns the violation from the write itself for a key with a condition holding a value" do
      {:ok, workspace} = create(Module1.new())
      {:ok, _entity} = create(Module68.new(workspace_id: workspace.id, number: 1))

      key = [:workspace_id, :number]

      assert create(Module68.new(workspace_id: workspace.id, number: 1)) ==
               {:error, %{number: [unique: key], workspace_id: [unique: key]}}
    end

    test "returns the violation from the write itself for a key repeated through nil in a field " <>
           "its condition doesn't name" do
      {:ok, _entity} = create(Module68.new(workspace_id: nil, number: 70_001))

      key = [:workspace_id, :number]

      assert create(Module68.new(workspace_id: nil, number: 70_001)) ==
               {:error, %{number: [unique: key], workspace_id: [unique: key]}}
    end

    # No write is attempted, so the key is asked about, and it leaves the row out.
    test "admits a row holding nil in the field a key's condition names, asked beside a value " <>
           "violation" do
      {:ok, workspace} = create(Module1.new())
      {:ok, _entity} = create(Module68.new(workspace_id: workspace.id, number: nil))

      assert create(Module68.new(workspace_id: workspace.id, number: nil, title: 123)) ==
               {:error, %{title: [type: :string]}}
    end

    test "reports a key with a condition holding a value, asked beside a value violation" do
      {:ok, workspace} = create(Module1.new())
      {:ok, _entity} = create(Module68.new(workspace_id: workspace.id, number: 2))

      key = [:workspace_id, :number]

      assert create(Module68.new(workspace_id: workspace.id, number: 2, title: 123)) ==
               {:error,
                %{number: [unique: key], title: [type: :string], workspace_id: [unique: key]}}
    end

    test "reports a key repeated through nil in a field its condition doesn't name, asked beside " <>
           "a value violation" do
      {:ok, _entity} = create(Module68.new(workspace_id: nil, number: 70_002))

      key = [:workspace_id, :number]

      assert create(Module68.new(workspace_id: nil, number: 70_002, title: 123)) ==
               {:error,
                %{number: [unique: key], title: [type: :string], workspace_id: [unique: key]}}
    end

    test "returns the violation from the write itself when a unique reference's target is taken" do
      channel = create_channel!()

      {:ok, _topic} =
        %{channel_id: channel.id, summary: "first"}
        |> Module27.new()
        |> create()

      result =
        %{channel_id: channel.id, summary: "second"}
        |> Module27.new()
        |> create()

      assert result == {:error, %{channel_id: [:unique]}}
    end

    # Uniqueness is over the rows a reference names, and nil names none.
    test "admits any number of nils in an optional unique reference" do
      assert {:ok, _first} =
               %{channel_id: nil, summary: "first"}
               |> Module27.new()
               |> create()

      assert {:ok, _second} =
               %{channel_id: nil, summary: "second"}
               |> Module27.new()
               |> create()
    end

    # Whichever of the two unique indexes PostgreSQL refuses first, the other is asked about after
    # the write - an attribute and a reference are completed the same way.
    test "reports a taken unique attribute and a taken unique reference together" do
      channel = create_channel!()

      {:ok, _topic} =
        %{channel_id: channel.id, code: "taken", summary: "first"}
        |> Module27.new()
        |> create()

      assert create(Module27.new(channel_id: channel.id, code: "taken", summary: "second")) ==
               {:error, %{channel_id: [:unique], code: [:unique]}}
    end

    # The values failed, so no write was attempted - the reference is asked about all the same.
    test "reports a taken unique reference beside a value violation" do
      channel = create_channel!()

      {:ok, _topic} =
        %{channel_id: channel.id, summary: "first"}
        |> Module27.new()
        |> create()

      assert create(Module27.new(channel_id: channel.id, summary: 123)) ==
               {:error, %{channel_id: [:unique], summary: [type: :string]}}
    end

    # No row can reference a row that is not there, so a missing target is the whole answer.
    test "reports a missing target of a unique reference as not found" do
      assert create(Module27.new(channel_id: Entity.generate_id(), summary: 123)) ==
               {:error, %{channel_id: [:not_found], summary: [type: :string]}}
    end

    # A value that is not even the right type cannot be compared against what other rows hold,
    # so the field keeps the violation it earned and nothing is asked about it.
    test "skips the advisory check for a field carrying its own violation" do
      {:ok, _entity} =
        %{code: "held", slug: "b"}
        |> Module19.new()
        |> create()

      assert create(Module19.new(code: 456, slug: 123)) ==
               {:error, %{code: [type: :string], slug: [type: :string]}}
    end

    # An optional unique attribute admits any number of nils, so a nil is never taken.
    test "skips nil values" do
      {:ok, _entity} =
        %{code: nil, slug: "c"}
        |> Module19.new()
        |> create()

      assert create(Module19.new(code: nil, slug: 123)) ==
               {:error, %{slug: [type: :string]}}
    end

    test "raises on constraint violations" do
      entity = Module1.new()
      {:ok, _entity} = create(entity)

      error =
        try do
          {:ok, _entity} = create(entity)
        rescue
          error in Postgrex.Error -> error
        end

      assert error.postgres.code == :unique_violation
    end

    # Module26's :delete holds while none of its comments is flagged.
    test "holds the shared lock of the owner row whose locked set the row enters" do
      {:ok, space} = create(PolicyModule26.new())

      assert {:ok, _comment} =
               %{space_id: space.id}
               |> PolicyModule27.new()
               |> create()

      assert advisory_locks() == [{"ShareLock", SetLock.keys(PolicyModule26, space.id)}]
    end
  end

  describe "create/1 creator grants" do
    defp granted_roles(user_id, entity_id) do
      select_sql =
        ~s|SELECT "role" FROM "hologram_data"."hologram_role_grant" | <>
          ~s|WHERE "user_id" = $1 AND "entity_id" = $2 ORDER BY "role"|

      params = [Codec.encode(user_id, :id), Codec.encode(entity_id, :id)]
      {:ok, %{rows: rows}} = Connection.query(select_sql, params)

      Enum.map(rows, fn [role] -> role end)
    end

    test "grants every creator role of the entity type to the acting user" do
      {:ok, user} =
        %{email: "user_3@example.com"}
        |> Module14.new()
        |> create()

      {:ok, resource} =
        Context.with_actor(user.id, fn ->
          create(PolicyModule1.new())
        end)

      assert granted_roles(user.id, resource.id) == ["maintainer", "owner"]
    end

    # The creator's grants are the one place the store is written outside the grant verbs, so
    # they derive their ids the same way - or a later grant of the same role from a browser
    # would carry a second id for one fact.
    test "mints each creator grant's id from the grant" do
      {:ok, user} =
        %{email: "user_5@example.com"}
        |> Module14.new()
        |> create()

      {:ok, resource} =
        Context.with_actor(user.id, fn ->
          create(PolicyModule1.new())
        end)

      select_sql =
        ~s|SELECT "role", "id" FROM "hologram_data"."hologram_role_grant" | <>
          ~s|WHERE "user_id" = $1 ORDER BY "role"|

      {:ok, %{rows: rows}} = Connection.query(select_sql, [Codec.encode(user.id, :id)])
      granted = Enum.map(rows, fn [role, id] -> {role, Codec.decode(id, :id)} end)

      entity_type = PolicyModule1

      assert granted == [
               {"maintainer",
                RoleGrant.derive_id(user.id, entity_type, resource.id, :maintainer)},
               {"owner", RoleGrant.derive_id(user.id, entity_type, resource.id, :owner)}
             ]
    end

    test "grants nothing outside an actor context" do
      {:ok, resource} = create(PolicyModule1.new())

      select_sql =
        ~s|SELECT count(*) FROM "hologram_data"."hologram_role_grant" WHERE "entity_id" = $1|

      {:ok, %{rows: [[count]]}} =
        Connection.query(select_sql, [Codec.encode(resource.id, :id)])

      assert count == 0
    end

    test "grants nothing for an entity type declaring no creator role" do
      {:ok, user} =
        %{email: "user_4@example.com"}
        |> Module14.new()
        |> create()

      {:ok, resource} =
        Context.with_actor(user.id, fn ->
          create(Module1.new())
        end)

      assert granted_roles(user.id, resource.id) == []
    end

    test "rolls the entity row back when a grant fails" do
      missing_user_id = Entity.generate_id()
      entity = PolicyModule1.new()

      assert_raise Postgrex.Error, fn ->
        Context.with_actor(missing_user_id, fn -> create(entity) end)
      end

      select_sql =
        ~s|SELECT count(*) FROM "hologram_data"."test_fixtures_policy_module1" WHERE "id" = $1|

      {:ok, %{rows: [[count]]}} = Connection.query(select_sql, [Codec.encode(entity.id, :id)])

      assert count == 0
    end

    test "records the creator's grants as such, beside the entity under the create's own authority" do
      {:ok, user} =
        %{email: "user_6@example.com"}
        |> Module14.new()
        |> create()

      [{"create", user_seq}] = effect_seqs(user.id)

      {:ok, _resource} =
        Context.with_actor(user.id, fn ->
          Authority.with_authority(:rules, fn -> create(PolicyModule1.new()) end)
        end)

      assert oplog_authorities_after(user_seq) == [
               {"Hologram.Test.Fixtures.Policy.Module1", "rules", user.id},
               {"Hologram.Auth.RoleGrant", "creator_grant", user.id},
               {"Hologram.Auth.RoleGrant", "creator_grant", user.id}
             ]
    end

    # The writer made the grant with the create, and the server got it with the create. The grant row
    # has only the server's time.
    test "records the create's writer's time for the creator's grants" do
      {:ok, user} =
        %{email: "user_8@example.com"}
        |> Module14.new()
        |> create()

      written_at = ~U[2026-01-15 10:30:00.123456Z]
      entity = %{PolicyModule1.new() | __meta__: %Metadata{stamp: stamp_at(written_at)}}

      {:ok, resource} = Context.with_actor(user.id, fn -> create(entity) end)

      for role <- [:maintainer, :owner] do
        grant_id = RoleGrant.derive_id(user.id, PolicyModule1, resource.id, role)
        grant = get(RoleGrant, grant_id)

        assert effect_times(grant_id) == [{"create", written_at, grant.server_created_at}]
        assert grant.created_at == grant.server_created_at
        assert DateTime.after?(grant.created_at, written_at)
      end
    end

    test "records the creator's grants as such for a trusted create" do
      {:ok, user} =
        %{email: "user_7@example.com"}
        |> Module14.new()
        |> create()

      [{"create", user_seq}] = effect_seqs(user.id)

      trusted_entity = Query.trust(PolicyModule1.new())

      {:ok, _resource} =
        Context.with_actor(user.id, fn -> DB.create(trusted_entity) end)

      assert oplog_authorities_after(user_seq) == [
               {"Hologram.Test.Fixtures.Policy.Module1", "trust", user.id},
               {"Hologram.Auth.RoleGrant", "creator_grant", user.id},
               {"Hologram.Auth.RoleGrant", "creator_grant", user.id}
             ]
    end
  end

  describe "create_if_absent/1" do
    defp count_role_grants(user_id) do
      count_sql =
        ~s|SELECT count(*) FROM "hologram_data"."hologram_role_grant" WHERE "user_id" = $1|

      {:ok, %{rows: [[count]]}} = Connection.query(count_sql, [Codec.encode(user_id, :id)])

      count
    end

    defp role_grant(user, role) do
      %RoleGrant{id: Entity.generate_id(), role: role, user_id: user.id}
    end

    test "answers :created and inserts the entity when no conflicting row exists" do
      {:ok, user} =
        %{email: "user_1@example.com"}
        |> Module14.new()
        |> create()

      assert create_if_absent(role_grant(user, :owner)) == :created
      assert count_role_grants(user.id) == 1
    end

    test "answers :present and keeps the existing row when a unique index conflicts" do
      {:ok, user} =
        %{email: "user_2@example.com"}
        |> Module14.new()
        |> create()

      first_grant = role_grant(user, :owner)

      create_if_absent(first_grant)

      assert create_if_absent(role_grant(user, :owner)) == :present
      assert count_role_grants(user.id) == 1

      select_sql = ~s|SELECT "id" FROM "hologram_data"."hologram_role_grant" WHERE "user_id" = $1|
      {:ok, %{rows: [[id]]}} = Connection.query(select_sql, [Codec.encode(user.id, :id)])

      assert Codec.decode(id, :id) == first_grant.id
    end

    test "records the insert as an effect" do
      {:ok, user} =
        %{email: "user_3@example.com"}
        |> Module14.new()
        |> create()

      grant = role_grant(user, :owner)

      create_if_absent(grant)

      assert %{op: "create", entity_type: "Hologram.Auth.RoleGrant", entity_id: entity_id} =
               List.last(oplog_effects())

      assert entity_id == grant.id
    end

    test "records the grant's own times, with its writer's" do
      {:ok, user} =
        %{email: "user_5@example.com"}
        |> Module14.new()
        |> create()

      written_at = ~U[2026-01-15 10:30:00.123456Z]

      grant = %{
        role_grant(user, :owner)
        | __meta__: %Metadata{stamp: stamp_at(written_at)}
      }

      create_if_absent(grant)

      stored = get(RoleGrant, grant.id)

      assert stored.created_at == written_at
      assert effect_times(grant.id) == [{"create", written_at, stored.server_created_at}]
      assert DateTime.after?(stored.server_created_at, written_at)
    end

    test "records nothing when a conflicting row keeps the insert from happening" do
      {:ok, user} =
        %{email: "user_4@example.com"}
        |> Module14.new()
        |> create()

      create_if_absent(role_grant(user, :owner))
      effects_after_first = oplog_effects()

      create_if_absent(role_grant(user, :owner))

      assert oplog_effects() == effects_after_first
    end

    test "raises on an invalid entity" do
      grant = %RoleGrant{id: Entity.generate_id(), role: :owner}

      expected_msg =
        normalize_newlines("""
        invalid data for Hologram.Auth.RoleGrant:
          * reference :user_id is required\
        """)

      assert_error ArgumentError, expected_msg, fn -> create_if_absent(grant) end
    end

    # The framework's own grant rows are not a caller's to answer, so this path keeps raising
    # where create/1 explains - the constraint belongs to a type no caller named.
    test "raises when the grantee does not exist" do
      grant = %RoleGrant{id: Entity.generate_id(), role: :owner, user_id: Entity.generate_id()}

      error =
        try do
          create_if_absent(grant)
        rescue
          error in Postgrex.Error -> error
        end

      assert error.postgres.code == :foreign_key_violation
    end
  end

  describe "delete/3" do
    test "refuses an id that isn't a canonical id" do
      expected_msg =
        ~s(invalid id "1" - entity ids are strings of 22 base62 characters)

      assert_error MisuseError, expected_msg, fn -> delete(Module1, "1") end
    end

    test "deletes the entity row" do
      {:ok, created_entity} = create(Module1.new())

      assert delete(Module1, created_entity.id) == :ok

      assert get(Module1, created_entity.id) == nil
    end

    test "deletes own outgoing edges with the row" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)

      assert delete(Module3, source_entity.id) == :ok

      assert get(Module3, source_entity.id) == nil
      assert count_edges(source_entity, target_entity) == 0
    end

    # The targets' inverses of the relationship lost a row, which nothing else says once the delete
    # commits.
    test "records each edge it takes with the row, ahead of the deletion" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      # Added in descending id order, so the order the edges come back in is not already sorted.
      target_ids =
        1..2
        |> Enum.map(fn _index ->
          {:ok, target_entity} =
            %{c: "some text"}
            |> Module2.new()
            |> create()

          target_entity.id
        end)
        |> Enum.sort(:desc)

      Enum.each(target_ids, &(:ok = add_relationship(Module3, source_entity.id, :a, &1)))

      effects_before = oplog_effects()

      assert delete(Module3, source_entity.id) == :ok

      recorded = Enum.drop(oplog_effects(), length(effects_before))

      edge_effects =
        target_ids
        |> Enum.sort()
        |> Enum.map(fn target_id ->
          %{
            entity_id: source_entity.id,
            entity_type: "Hologram.Test.Fixtures.Entity.Module3",
            new_data: nil,
            old_data: %{"relationship" => "a", "target_id" => target_id},
            op: "delete_relationship"
          }
        end)

      assert [_edge_effect_1, _edge_effect_2, deletion] = recorded
      assert Enum.take(recorded, 2) == edge_effects
      assert deletion.op == "delete"
      assert deletion.entity_id == source_entity.id
    end

    test "records one reading of the server's clock for the row and its edges" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      for _index <- 1..2 do
        {:ok, target_entity} =
          %{a: true, c: "some text"}
          |> Module2.new()
          |> create()

        :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)
      end

      stamp_before = Clock.stamp()
      assert delete(Module3, source_entity.id) == :ok
      stamp_after = Clock.stamp()

      assert [
               {"delete_relationship", deleted_at, deleted_at},
               {"delete_relationship", deleted_at, deleted_at},
               {"delete", deleted_at, deleted_at}
             ] =
               source_entity.id
               |> effect_times()
               |> Enum.take(-3)

      assert stamp_at(deleted_at) in stamp_before..stamp_after
    end

    test "records the writer's time and the server's for the row and its edges" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)

      written_at = ~U[2026-01-15 10:30:00.123456Z]

      stamp_before = Clock.stamp()
      assert delete(Module3, source_entity.id, stamp: stamp_at(written_at)) == :ok
      stamp_after = Clock.stamp()

      assert [
               {"delete_relationship", ^written_at, server_written_at},
               {"delete", ^written_at, server_written_at}
             ] =
               source_entity.id
               |> effect_times()
               |> Enum.take(-2)

      assert stamp_at(server_written_at) in stamp_before..stamp_after
    end

    test "records only the deletion for a row with no edges" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      effects_before = oplog_effects()

      assert delete(Module3, source_entity.id) == :ok

      assert [%{op: "delete"}] = Enum.drop(oplog_effects(), length(effects_before))
    end

    # A delete says what the row WAS, so the row stays readable in the log after it is gone.
    test "records the deletion, with the fields the app declared and the times of the row" do
      {:ok, parent} = create(Module65.new(secret: "a", status: :draft, title: "parent"))

      {:ok, created_entity} =
        %{parent_id: parent.id, secret: "b", status: :paid, title: "child"}
        |> Module65.new()
        |> create()

      written_at = DateTime.add(created_entity.updated_at, 1, :hour)
      clock_at = DateTime.add(created_entity.updated_at, 2, :hour)

      :ok =
        update(Module65, created_entity.id, [status: :sent],
          clock_stamp: stamp_at(clock_at),
          stamp: stamp_at(written_at)
        )

      delete(Module65, created_entity.id)

      assert effect = List.last(oplog_effects())
      assert effect.op == "delete"
      assert effect.entity_type == "Hologram.Test.Fixtures.Entity.Module65"
      assert effect.entity_id == created_entity.id

      assert effect.new_data == nil

      assert effect.old_data == %{
               "created_at" => DateTime.to_iso8601(created_entity.created_at),
               "note" => nil,
               "parent_id" => parent.id,
               "secret" => "b",
               "server_created_at" => DateTime.to_iso8601(created_entity.server_created_at),
               "server_updated_at" => DateTime.to_iso8601(clock_at),
               "status" => "sent",
               "title" => "child",
               "updated_at" => DateTime.to_iso8601(written_at)
             }
    end

    test "records nothing when no entity has the given id" do
      effects_before = oplog_effects()

      assert delete(Module1, Entity.generate_id()) == :ok

      assert oplog_effects() == effects_before
    end

    # A type with to-many edges locks the row before its edges go, and an id no row holds finds
    # nothing to lock.
    test "records nothing when no entity of a type with to-many edges has the given id" do
      effects_before = oplog_effects()

      assert delete(Module3, Entity.generate_id()) == :ok

      assert oplog_effects() == effects_before
    end

    # The write and the record of it share a transaction, so a refusal takes both back.
    test "records nothing when the delete is restricted" do
      {:ok, target_entity} = create(Module1.new())

      {:ok, _entity} =
        %{c_id: target_entity.id}
        |> Module3.new()
        |> create()

      effects_before = oplog_effects()

      assert {:error, {:referenced_by, %{entity_type: _entity_type}}} =
               delete(Module1, target_entity.id)

      assert oplog_effects() == effects_before
    end

    # A regression guard: the edges go first, inside the same transaction, so the refusal has to take
    # them and their effects back too.
    test "records nothing and keeps its edges when the delete of a row with edges is restricted" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{c: "some text"}
        |> Module2.new()
        |> create()

      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)

      {:ok, _referencing_entity} =
        %{a_id: source_entity.id}
        |> Module5.new()
        |> create()

      effects_before = oplog_effects()

      assert {:error, {:referenced_by, %{entity_type: Module5}}} =
               delete(Module3, source_entity.id)

      assert oplog_effects() == effects_before
      assert count_edges(source_entity, target_entity) == 1
    end

    test "restricts when another entity references the entity" do
      {:ok, target_entity} = create(Module1.new())

      {:ok, referencing_entity} =
        %{c_id: target_entity.id}
        |> Module3.new()
        |> create()

      assert delete(Module1, target_entity.id) ==
               {:error, {:referenced_by, %{entity_type: Module3, relationship: :c}}}

      assert unnumbered(get(Module1, target_entity.id)) == target_entity
      assert unnumbered(get(Module3, referencing_entity.id)) == referencing_entity
    end

    test "restricts when the entity is the target of another entity's edges" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)

      assert delete(Module2, target_entity.id) ==
               {:error, {:referenced_by, %{entity_type: Module3, relationship: :a}}}

      assert count_edges(source_entity, target_entity) == 1
    end

    # The grant store is an entity like any other, so its reference to the user is named the
    # same way. The grant is written with user_id alone - granted_by_id stays nil, so exactly
    # one foreign key references the user and the answer is deterministic.
    test "names the grant store when a grant still references the user" do
      {:ok, user} =
        %{email: "granted@example.com"}
        |> Module14.new()
        |> create()

      :ok = insert_global_grant(user.id, Role.Module1)

      assert delete(Module14, user.id) ==
               {:error, {:referenced_by, %{entity_type: RoleGrant, relationship: :user}}}
    end

    test "deleting a nonexistent id is a no-op" do
      assert delete(Module1, Entity.generate_id()) == :ok
    end
  end

  describe "delete_relationship/5" do
    test "refuses a source id that isn't a canonical id" do
      expected_msg =
        ~s(invalid id "1" - entity ids are strings of 22 base62 characters)

      assert_error MisuseError, expected_msg, fn ->
        delete_relationship(Module3, "1", :a, Entity.generate_id())
      end
    end

    test "refuses a target id that isn't a canonical id" do
      expected_msg =
        ~s(invalid id "1" - entity ids are strings of 22 base62 characters)

      assert_error MisuseError, expected_msg, fn ->
        delete_relationship(Module3, Entity.generate_id(), :a, "1")
      end
    end

    test "deletes an edge from the join table" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)

      assert delete_relationship(Module3, source_entity.id, :a, target_entity.id) == :ok

      assert count_edges(source_entity, target_entity) == 0
    end

    test "deleting an absent edge is a no-op" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      assert delete_relationship(Module3, source_entity.id, :a, target_entity.id) == :ok
    end

    test "records the edge it removed" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)

      delete_relationship(Module3, source_entity.id, :a, target_entity.id)

      assert effect = List.last(oplog_effects())
      assert effect.op == "delete_relationship"
      assert effect.entity_id == source_entity.id
      assert effect.new_data == nil
      assert effect.old_data == %{"relationship" => "a", "target_id" => target_entity.id}
    end

    test "records the server's time as both of the removed edge's times" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)

      stamp_before = Clock.stamp()
      :ok = delete_relationship(Module3, source_entity.id, :a, target_entity.id)
      stamp_after = Clock.stamp()

      assert {"delete_relationship", written_at, written_at} =
               source_entity.id
               |> effect_times()
               |> List.last()

      assert stamp_at(written_at) in stamp_before..stamp_after
    end

    test "records the writer's time and the server's" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      :ok = add_relationship(Module3, source_entity.id, :a, target_entity.id)

      written_at = ~U[2026-01-15 10:30:00.123456Z]

      stamp_before = Clock.stamp()

      :ok =
        delete_relationship(Module3, source_entity.id, :a, target_entity.id,
          stamp: stamp_at(written_at)
        )

      stamp_after = Clock.stamp()

      assert {"delete_relationship", ^written_at, server_written_at} =
               source_entity.id
               |> effect_times()
               |> List.last()

      assert stamp_at(server_written_at) in stamp_before..stamp_after
    end

    test "records nothing when the edge was not there" do
      {:ok, required_target} = create(Module1.new())

      {:ok, source_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      {:ok, target_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      effects_before = oplog_effects()

      :ok = delete_relationship(Module3, source_entity.id, :a, target_entity.id)

      assert oplog_effects() == effects_before
    end

    test "raises when the relationship is not a declared to-many relationship" do
      expected_msg =
        "invalid relationship for Hologram.Test.Fixtures.Entity.Module3 - :b is not a declared to-many relationship"

      assert_error MisuseError, expected_msg, fn ->
        delete_relationship(Module3, Entity.generate_id(), :b, Entity.generate_id())
      end
    end
  end

  describe "deleted_since/4" do
    test "returns the row as the newest delete above the seq removed it" do
      {:ok, created} =
        %{a: true, b: 7, c: "first"}
        |> Module2.new()
        |> create()

      :ok = update(Module2, created.id, %{c: "edited"})
      updated = get(Module2, created.id)

      seq = Oplog.last_serial()

      :ok = delete(Module2, created.id)

      {"delete", deleted_at, _server_written_at} =
        created.id
        |> effect_times()
        |> List.last()

      revision = DateTime.to_unix(deleted_at, :microsecond)

      {entity, delete_seq} = deleted_since(Module2, created.id, seq, @replica_id)

      assert delete_seq == Oplog.last_delete_seq(Module2, created.id)

      assert %Module2{a: true, b: 7, c: "edited"} = entity
      assert entity.id == created.id
      assert entity.created_at == created.created_at
      assert entity.updated_at == updated.updated_at

      assert entity.__meta__ == %Metadata{
               revisions: %{a: revision, b: revision, c: revision},
               stamp: revision
             }
    end

    test "reads a to-one reference back" do
      {:ok, target} = create(Module1.new())

      {:ok, created} =
        %{c_id: target.id}
        |> Module3.new()
        |> create()

      :ok = delete(Module3, created.id)

      assert {%Module3{c_id: c_id, b_id: nil}, _delete_seq} =
               deleted_since(Module3, created.id, 0, @replica_id)

      assert c_id == target.id
    end

    test "returns nothing for a row deleted only at or below the seq" do
      {:ok, created} = create(Module2.new(%{c: "gone"}))
      :ok = delete(Module2, created.id)

      assert deleted_since(Module2, created.id, Oplog.last_serial(), @replica_id) == nil
    end

    test "returns nothing for a row created again since its delete" do
      {:ok, created} = create(Module2.new(%{c: "gone"}))
      :ok = delete(Module2, created.id)
      {:ok, _again} = create(Module2.new(%{id: created.id, c: "back"}))

      assert deleted_since(Module2, created.id, 0, @replica_id) == nil
    end

    test "returns nothing when the newest delete was written under another model" do
      {:ok, created} = create(Module2.new(%{c: "gone"}))
      :ok = delete(Module2, created.id)

      {:ok, %Postgrex.Result{num_rows: 1}} =
        Connection.query(
          ~s|UPDATE "hologram_system"."oplog" SET "data_model_id" = 0 | <>
            ~s|WHERE "entity_id" = $1 AND "op" = 'delete'|,
          [Codec.encode(created.id, :id)]
        )

      assert deleted_since(Module2, created.id, 0, @replica_id) == nil
    end

    test "returns nothing when a value the delete kept doesn't read back as its field's type" do
      {:ok, created} = create(Module2.new(%{c: "gone"}))
      :ok = delete(Module2, created.id)

      {:ok, %Postgrex.Result{num_rows: 1}} =
        Connection.query(
          ~s|UPDATE "hologram_system"."oplog" SET "old_data" = "old_data" \|\| '{"b": "seven"}' | <>
            ~s|WHERE "entity_id" = $1 AND "op" = 'delete'|,
          [Codec.encode(created.id, :id)]
        )

      assert deleted_since(Module2, created.id, 0, @replica_id) == nil
    end
  end

  describe "get/3" do
    test "locks the row for no key update with lock: :no_key_update" do
      {:ok, created_entity} = create(Module1.new())

      assert unnumbered(get(Module1, created_entity.id, lock: :no_key_update)) == created_entity
      assert "RowShareLock" in relation_lock_modes(Module1)
    end

    test "locks the row for share with lock: :share" do
      {:ok, created_entity} = create(Module1.new())

      assert unnumbered(get(Module1, created_entity.id, lock: :share)) == created_entity
      assert "RowShareLock" in relation_lock_modes(Module1)
    end

    test "locks the row for update with lock: :update" do
      {:ok, created_entity} = create(Module1.new())

      assert unnumbered(get(Module1, created_entity.id, lock: :update)) == created_entity
      assert "RowShareLock" in relation_lock_modes(Module1)
    end

    test "returns the entity with values decoded back into their logical types" do
      entity = Module4.new(a: ~D[2026-07-19], b: DateTime.utc_now(:microsecond), d: 1.5)

      {:ok, created_entity} = create(entity)

      assert unnumbered(get(Module4, created_entity.id)) == created_entity
    end

    test "returns :id attribute values as they were written" do
      entity =
        Module58.new(a: "02y1zRviSAYGVwSyzxs4q7", b: "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f")

      {:ok, created_entity} = create(entity)

      assert unnumbered(get(Module58, created_entity.id)) == created_entity
      assert created_entity.a == "02y1zRviSAYGVwSyzxs4q7"
    end

    test "stores an :id attribute value as the uuid of the same number" do
      {:ok, created_entity} = create(Module58.new(a: "02y1zRviSAYGVwSyzxs4q7"))

      statement =
        ~s|SELECT "a"::text FROM "hologram_data"."test_fixtures_entity_module58" WHERE "id" = $1|

      assert {:ok, %Postgrex.Result{rows: [["0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f"]]}} =
               Connection.query(statement, [Codec.encode(created_entity.id, :id)])
    end

    test "returns to-one relationship references as target ids" do
      {:ok, target_entity} = create(Module1.new())

      {:ok, created_entity} =
        %{c_id: target_entity.id}
        |> Module3.new()
        |> create()

      assert unnumbered(get(Module3, created_entity.id)) == created_entity
    end

    test "returns nil when no row matches" do
      assert get(Module1, Entity.generate_id()) == nil
    end

    test "takes no row lock without the option" do
      {:ok, created_entity} = create(Module1.new())

      get(Module1, created_entity.id)

      refute "RowShareLock" in relation_lock_modes(Module1)
    end

    test "fills the metadata with the row's revisions, created_at for a column not listed" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      set_revisions(Module2, created_entity.id, %{"a" => 3, "c" => 2})

      created_revision = stamp_at(created_entity.created_at)

      assert get(Module2, created_entity.id).__meta__.revisions ==
               %{a: 3, b: created_revision, c: 2}
    end

    test "ignores a revisions entry naming no column" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      set_revisions(Module2, created_entity.id, %{"gone" => 1})

      created_revision = stamp_at(created_entity.created_at)

      assert get(Module2, created_entity.id).__meta__.revisions ==
               %{a: created_revision, b: created_revision, c: created_revision}
    end
  end

  describe "related_rows/4" do
    defp create_message(channel, body, position) do
      {:ok, message} =
        %{body: body, channel_id: channel && channel.id, position: position}
        |> Module28.new()
        |> create()

      message
    end

    # The positions run against the ids, so the order the relationship declares would differ.
    test "reads an inverse of a to-one through the reference its rows hold, in id order" do
      {:ok, general} = create(Module26.new(name: "general"))
      {:ok, random} = create(Module26.new(name: "random"))
      first = create_message(general, "first", 2)
      second = create_message(general, "second", 1)
      _other = create_message(random, "other", 3)

      assert unnumbered(related_rows(Module26, general.id, :messages)) ==
               Enum.sort_by([first, second], & &1.id)
    end

    test "reads a to-many through its join table, in id order" do
      {:ok, urgent} = create(Module29.new(name: "urgent"))
      {:ok, later} = create(Module29.new(name: "later"))
      {:ok, _unused} = create(Module29.new(name: "unused"))
      message = create_message(nil, "hi", 1)
      :ok = add_relationship(Module28, message.id, :labels, later.id)
      :ok = add_relationship(Module28, message.id, :labels, urgent.id)

      assert unnumbered(related_rows(Module28, message.id, :labels)) ==
               Enum.sort_by([urgent, later], & &1.id)
    end

    test "reads an inverse of a to-many through the join table it reverses, in id order" do
      {:ok, urgent} = create(Module29.new(name: "urgent"))
      first = create_message(nil, "first", 1)
      second = create_message(nil, "second", 2)
      _untagged = create_message(nil, "untagged", 3)
      :ok = add_relationship(Module28, second.id, :labels, urgent.id)
      :ok = add_relationship(Module28, first.id, :labels, urgent.id)

      assert unnumbered(related_rows(Module29, urgent.id, :messages)) ==
               Enum.sort_by([first, second], & &1.id)
    end

    test "reads an inverse holding one row" do
      {:ok, general} = create(Module26.new(name: "general"))

      {:ok, topic} =
        %{channel_id: general.id, summary: "news"}
        |> Module27.new()
        |> create()

      assert unnumbered(related_rows(Module26, general.id, :topic)) == [topic]
    end

    test "locks the rows and a to-many's pairs for share with lock: :share" do
      {:ok, urgent} = create(Module29.new(name: "urgent"))
      message = create_message(nil, "hi", 1)
      :ok = add_relationship(Module28, message.id, :labels, urgent.id)

      assert unnumbered(related_rows(Module28, message.id, :labels, lock: :share)) == [urgent]
      assert "RowShareLock" in relation_lock_modes(Module29)
      assert "RowShareLock" in relation_lock_modes("test_fixtures_entity_module28_labels_$join")
    end

    test "locks the rows and the reversed to-many's pairs for share with lock: :share" do
      {:ok, urgent} = create(Module29.new(name: "urgent"))
      message = create_message(nil, "hi", 1)
      :ok = add_relationship(Module28, message.id, :labels, urgent.id)

      assert unnumbered(related_rows(Module29, urgent.id, :messages, lock: :share)) == [message]
      assert "RowShareLock" in relation_lock_modes(Module28)
      assert "RowShareLock" in relation_lock_modes("test_fixtures_entity_module28_labels_$join")
    end

    test "takes no row lock without the option" do
      {:ok, general} = create(Module26.new(name: "general"))
      _message = create_message(general, "hi", 1)

      related_rows(Module26, general.id, :messages)

      refute "RowShareLock" in relation_lock_modes(Module28)
    end
  end

  describe "restore/1" do
    defp delete_and_read_back(entity_type, id) do
      :ok = delete(entity_type, id)

      deleted_since(entity_type, id, 0, @replica_id)
    end

    test "puts the row back with its values, times and revisions" do
      {:ok, %{id: id}} = create(Module2.new(%{a: true, b: 7, c: "kept"}))
      created = get(Module2, id)
      deleted = delete_and_read_back(Module2, id)
      wait_until_clock_advances_past(created.server_created_at)

      assert {:ok, restored} = restore(deleted)

      assert restored == get(Module2, created.id)
      assert %Module2{a: true, b: 7, c: "kept"} = restored
      assert restored.created_at == created.created_at
      assert restored.updated_at == created.updated_at
      assert restored.__meta__.revisions == elem(deleted, 0).__meta__.revisions
      assert restored.server_created_seq > created.server_created_seq
      assert restored.server_updated_seq == restored.server_created_seq
      assert DateTime.after?(restored.server_created_at, created.server_created_at)
    end

    test "records a create written at the row's updated_at" do
      {:ok, created} = create(Module2.new(%{a: true, b: 7, c: "kept"}))
      :ok = update(Module2, created.id, %{c: "edited"})
      updated = get(Module2, created.id)
      deleted = delete_and_read_back(Module2, created.id)

      {:ok, restored} = restore(deleted)

      times = effect_times(created.id)

      assert List.last(times) == {"create", updated.updated_at, restored.server_created_at}

      assert List.last(oplog_effects()) == %{
               entity_id: created.id,
               entity_type: "Hologram.Test.Fixtures.Entity.Module2",
               new_data: %{"a" => true, "b" => 7, "c" => "edited"},
               old_data: nil,
               op: "create"
             }
    end

    test "grants no creator roles" do
      {:ok, user} = create(Module14.new(%{email: "restorer@example.com"}))

      {:ok, resource} = Context.with_actor(user.id, fn -> create(PolicyModule1.new()) end)
      deleted = delete_and_read_back(PolicyModule1, resource.id)

      {:ok, %Postgrex.Result{num_rows: 2}} =
        Connection.query(
          ~s|DELETE FROM "hologram_data"."hologram_role_grant" WHERE "entity_id" = $1|,
          [Codec.encode(resource.id, :id)]
        )

      assert {:ok, _restored} = Context.with_actor(user.id, fn -> restore(deleted) end)

      {:ok, %Postgrex.Result{rows: [[0]]}} =
        Connection.query(
          ~s|SELECT count(*) FROM "hologram_data"."hologram_role_grant" WHERE "entity_id" = $1|,
          [Codec.encode(resource.id, :id)]
        )
    end

    test "refuses a row another writer restored from the same delete, and writes nothing" do
      {:ok, created} = create(Module2.new(%{c: "kept"}))
      deleted = delete_and_read_back(Module2, created.id)

      {:ok, first} = restore(deleted)
      effects_before = oplog_effects()

      assert restore(deleted) == {:error, :standing}

      assert get(Module2, created.id) == first
      assert oplog_effects() == effects_before
    end

    test "refuses a row deleted again since it was read, and writes nothing" do
      {:ok, created} = create(Module2.new(%{c: "kept"}))
      deleted = delete_and_read_back(Module2, created.id)
      {:ok, _restored} = restore(deleted)
      :ok = update(Module2, created.id, %{c: "edited"})
      :ok = delete(Module2, created.id)
      effects_before = oplog_effects()

      assert restore(deleted) == {:error, :deleted_again}

      assert get(Module2, created.id) == nil
      assert oplog_effects() == effects_before
    end

    test "refuses a row another writer restored from a newer delete, and writes nothing" do
      {:ok, created} = create(Module2.new(%{c: "kept"}))
      deleted = delete_and_read_back(Module2, created.id)
      {:ok, _restored} = restore(deleted)
      :ok = update(Module2, created.id, %{c: "edited"})
      {:ok, standing} = restore(delete_and_read_back(Module2, created.id))
      effects_before = oplog_effects()

      assert restore(deleted) == {:error, :standing}

      assert get(Module2, created.id) == standing
      assert oplog_effects() == effects_before
    end

    test "refuses a unique value another row took since, and writes nothing" do
      {:ok, created} = create(Module19.new(%{slug: "taken"}))
      deleted = delete_and_read_back(Module19, created.id)
      {:ok, _other} = create(Module19.new(%{slug: "taken"}))
      effects_before = oplog_effects()

      assert restore(deleted) == {:error, %{slug: [:unique]}}

      assert get(Module19, created.id) == nil
      assert oplog_effects() == effects_before
    end

    test "refuses a row whose to-one target is gone too, and writes nothing" do
      {:ok, target} = create(Module1.new())
      {:ok, created} = create(Module3.new(%{c_id: target.id}))
      deleted = delete_and_read_back(Module3, created.id)
      :ok = delete(Module1, target.id)
      effects_before = oplog_effects()

      assert restore(deleted) == {:error, %{c_id: [:not_found]}}

      assert get(Module3, created.id) == nil
      assert oplog_effects() == effects_before
    end
  end

  describe "update/4" do
    test "moves the updated number to the update's serial and leaves the created one" do
      {:ok, created_entity} = create(Module2.new(a: true, c: "some text"))
      before = get(Module2, created_entity.id)

      :ok = update(Module2, created_entity.id, c: "other text")

      stored = get(Module2, created_entity.id)

      assert stored.server_created_seq == before.server_created_seq
      assert stored.server_updated_seq > before.server_updated_seq

      assert effect_seqs(created_entity.id) == [
               {"create", before.server_created_seq},
               {"update", stored.server_updated_seq}
             ]
    end

    test "leaves both numbers alone when the update is refused" do
      {:ok, created_entity} = create(Module2.new(a: true, c: "some text"))
      before = get(Module2, created_entity.id)

      assert {:error, _violations} = update(Module2, created_entity.id, c: nil)

      assert get(Module2, created_entity.id) == before
    end

    # The same inputs and messages as the browser's DB.update/3 tests.
    test "names every refused key in the order of its printed text" do
      {:ok, created_entity} =
        %{a: true, c: "before"}
        |> Module2.new()
        |> create()

      changes = %{
        %{} => 1,
        :nope => 2,
        "x" => 3,
        7 => 4,
        {:t} => 5,
        [1] => 6
      }

      expected_msg =
        ~s(invalid changes for #{inspect(Module2)} - only declared attributes and to-one relationships can be updated: "x", %{}, 7, :nope, [1], {:t})

      assert_error MisuseError, expected_msg, fn ->
        update(Module2, created_entity.id, changes)
      end
    end

    test "refuses an id that isn't a canonical id" do
      expected_msg =
        ~s(invalid id "constructor" - entity ids are strings of 22 base62 characters)

      assert_error MisuseError, expected_msg, fn ->
        update(Module2, "constructor", c: "after")
      end
    end

    test "prints a map id with its keys sorted" do
      expected_msg =
        "invalid id %{alpha: 2, zeta: 1} - entity ids are strings of 22 base62 characters"

      assert_error MisuseError, expected_msg, fn ->
        update(Module2, %{zeta: 1, alpha: 2}, c: "after")
      end
    end

    test "refuses a nil id" do
      expected_msg =
        "invalid id nil - entity ids are strings of 22 base62 characters"

      assert_error MisuseError, expected_msg, fn -> update(Module2, nil, c: "after") end
    end

    test "judges the names before the id" do
      expected_msg =
        "invalid changes for #{inspect(Module2)} - only declared attributes and to-one relationships can be updated: :nope"

      assert_error MisuseError, expected_msg, fn -> update(Module2, "constructor", nope: 1) end
    end

    test "orders refused keys equal as numbers by their printed text" do
      {:ok, created_entity} =
        %{a: true, c: "before"}
        |> Module2.new()
        |> create()

      expected_msg =
        "invalid changes for #{inspect(Module2)} - only declared attributes and to-one relationships can be updated: 1, 1.0"

      assert_error MisuseError, expected_msg, fn ->
        update(Module2, created_entity.id, %{1.0 => :a, 1 => :b})
      end
    end

    test "writes under a given clock reading when no stamp is given" do
      clock_stamp = 4_000_000_000_000_000

      {:ok, created_entity} =
        %{a: true, c: "before"}
        |> Module2.new()
        |> create()

      assert update(Module2, created_entity.id, [c: "after"], clock_stamp: clock_stamp) == :ok

      reloaded_entity = get(Module2, created_entity.id)
      clock_at = ~U[2096-10-02 07:06:40.000000Z]

      assert reloaded_entity.__meta__.revisions.c == clock_stamp
      assert reloaded_entity.updated_at == clock_at
      assert reloaded_entity.server_updated_at == clock_at

      assert written_timestamps(created_entity, nil, clock_stamp) ==
               %{server_updated_at: clock_at, updated_at: clock_at}
    end

    test "takes only server_updated_at from a given clock reading beside a stamp" do
      stamp = 3_900_000_000_000_000
      clock_stamp = 4_000_000_000_000_000

      {:ok, created_entity} =
        %{a: true, c: "before"}
        |> Module2.new()
        |> create()

      assert update(Module2, created_entity.id, [c: "after"],
               clock_stamp: clock_stamp,
               stamp: stamp
             ) == :ok

      reloaded_entity = get(Module2, created_entity.id)
      stamp_at = ~U[2093-08-01 21:20:00.000000Z]
      clock_at = ~U[2096-10-02 07:06:40.000000Z]

      assert reloaded_entity.__meta__.revisions.c == stamp
      assert reloaded_entity.updated_at == stamp_at
      assert reloaded_entity.server_updated_at == clock_at

      assert written_timestamps(created_entity, stamp, clock_stamp) ==
               %{server_updated_at: clock_at, updated_at: stamp_at}
    end

    test "sets exactly the changed columns and bumps updated_at" do
      {:ok, created_entity} =
        %{a: true, b: 1, c: "before"}
        |> Module2.new()
        |> create()

      wait_until_clock_advances_past(created_entity.updated_at)

      assert update(Module2, created_entity.id, %{c: "after"}) == :ok

      reloaded_entity = get(Module2, created_entity.id)

      assert reloaded_entity.c == "after"
      assert reloaded_entity.a == created_entity.a
      assert reloaded_entity.b == created_entity.b
      assert reloaded_entity.created_at == created_entity.created_at
      assert DateTime.compare(reloaded_entity.updated_at, created_entity.updated_at) == :gt
      assert reloaded_entity.server_created_at == created_entity.server_created_at
      assert reloaded_entity.server_updated_at == reloaded_entity.updated_at
    end

    test "stamps updated_at from the moment its writer made the change" do
      {:ok, created_entity} =
        %{a: true, c: "before"}
        |> Module2.new()
        |> create()

      # Far past the row, so the moment can't be one this node's clock would answer.
      written_at = ~U[2093-10-13 05:26:40.123456Z]

      assert update(Module2, created_entity.id, [c: "after"], stamp: stamp_at(written_at)) == :ok

      assert get(Module2, created_entity.id).updated_at == written_at
    end

    test "keeps updated_at when an older write to another field lands late" do
      {:ok, created_entity} =
        %{a: true, c: "before"}
        |> Module2.new()
        |> create()

      older_at = DateTime.add(created_entity.updated_at, 1, :hour)
      newer_at = DateTime.add(created_entity.updated_at, 3, :hour)
      clock_at = DateTime.add(created_entity.updated_at, 4, :hour)

      :ok = update(Module2, created_entity.id, [c: "after"], stamp: stamp_at(newer_at))
      before = get(Module2, created_entity.id)

      assert update(Module2, created_entity.id, [a: false],
               clock_stamp: stamp_at(clock_at),
               stamp: stamp_at(older_at)
             ) == :ok

      stored = get(Module2, created_entity.id)

      assert stored.a == false
      assert stored.c == "after"
      assert stored.updated_at == newer_at
      assert stored.server_updated_at == clock_at
      assert stored.server_updated_seq > before.server_updated_seq
    end

    test "keeps an updated_at ahead of this node's clock when the server writes" do
      {:ok, created_entity} =
        %{a: true, c: "before"}
        |> Module2.new()
        |> create()

      clock_at = DateTime.add(created_entity.updated_at, 1, :hour)
      ahead_at = DateTime.add(created_entity.updated_at, 3, :hour)

      :ok = update(Module2, created_entity.id, [c: "after"], stamp: stamp_at(ahead_at))

      assert update(Module2, created_entity.id, [a: false], clock_stamp: stamp_at(clock_at)) ==
               :ok

      stored = get(Module2, created_entity.id)

      assert stored.updated_at == ahead_at
      assert stored.server_updated_at == clock_at
    end

    # The change reached this node now: server_updated_at is read off this node's clock beside the
    # writer's updated_at, and server_created_at stays where the create put it.
    test "stamps server_updated_at from this node's clock when its writer authored the stamp" do
      {:ok, created_entity} =
        %{a: true, c: "before"}
        |> Module2.new()
        |> create()

      written_at = DateTime.add(created_entity.updated_at, 1, :hour)
      stamp_before = Clock.stamp()

      assert update(Module2, created_entity.id, [c: "after"], stamp: stamp_at(written_at)) == :ok

      stamp_after = Clock.stamp()

      reloaded_entity = get(Module2, created_entity.id)

      assert reloaded_entity.updated_at == written_at

      assert stamp_at(reloaded_entity.server_updated_at) in stamp_before..stamp_after
      assert reloaded_entity.server_created_at == created_entity.server_created_at
    end

    test "records the writer's time and the server's" do
      {:ok, created_entity} =
        %{a: true, c: "before"}
        |> Module2.new()
        |> create()

      # Older than the row, so its updated_at stays above what the writer's clock read.
      written_at = ~U[2026-01-15 10:30:00.123456Z]

      :ok = update(Module2, created_entity.id, [c: "after"], stamp: stamp_at(written_at))

      stored = get(Module2, created_entity.id)

      assert stored.updated_at == created_entity.updated_at

      assert [_create, {"update", ^written_at, server_written_at}] =
               effect_times(created_entity.id)

      assert server_written_at == stored.server_updated_at
      assert DateTime.after?(server_written_at, written_at)
    end

    # Server code has no writer's time, and the row's updated_at can be ahead of this node's clock.
    test "records the server's time as both when its writer authored no stamp" do
      {:ok, created_entity} =
        %{a: true, c: "before"}
        |> Module2.new()
        |> create()

      ahead_at = DateTime.add(created_entity.updated_at, 3, :hour)

      :ok = update(Module2, created_entity.id, [c: "after"], stamp: stamp_at(ahead_at))
      :ok = update(Module2, created_entity.id, a: false)

      stored = get(Module2, created_entity.id)
      now = stored.server_updated_at

      assert stored.updated_at == ahead_at

      assert [_create, _update, {"update", ^now, ^now}] = effect_times(created_entity.id)
    end

    test "records the changed fields alone" do
      {:ok, parent} = create(Module65.new(secret: "a", status: :draft, title: "parent"))

      {:ok, created_entity} =
        %{note: "before", secret: "b", status: :draft, title: "child"}
        |> Module65.new()
        |> create()

      changes = %{note: nil, parent_id: parent.id, secret: "c", status: :paid}
      update(Module65, created_entity.id, changes)

      assert %{op: "update", entity_type: "Hologram.Test.Fixtures.Entity.Module65"} =
               effect = List.last(oplog_effects())

      assert effect.entity_id == created_entity.id

      assert effect.new_data == %{
               "note" => nil,
               "parent_id" => parent.id,
               "secret" => "c",
               "status" => "paid"
             }

      assert effect.old_data == %{"parent_id" => nil}
    end

    # The log records what a write did, whole - deciding what may be SHOWN is the wire's, against
    # the model of the moment, because server_only can be added to or removed from an attribute
    # long after the entry was written. wire_data_test.exs holds the twin proving the same value
    # never reaches a frame.
    test "records the value of a server-only attribute it changed" do
      {:ok, created_entity} =
        %{email: "before@example.com"}
        |> Module14.new()
        |> create()

      update(Module14, created_entity.id, %{password_hash: "hashed_secret_v2"})

      assert effect = List.last(oplog_effects())
      assert effect.new_data == %{"password_hash" => "hashed_secret_v2"}
    end

    test "records nothing when no entity has the given id" do
      effects_before = oplog_effects()
      missing_id = Entity.generate_id()

      assert update(Module2, missing_id, %{c: "after"}) == {:error, :entity_not_found}

      assert oplog_effects() == effects_before
    end

    test "sets, reassigns and clears to-one references" do
      {:ok, first_target} = create(Module1.new())

      {:ok, second_target} = create(Module1.new())

      {:ok, optional_target} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      {:ok, created_entity} =
        %{c_id: first_target.id}
        |> Module3.new()
        |> create()

      :ok = update(Module3, created_entity.id, %{c_id: second_target.id})
      assert get(Module3, created_entity.id).c_id == second_target.id

      :ok = update(Module3, created_entity.id, %{b_id: optional_target.id})
      assert get(Module3, created_entity.id).b_id == optional_target.id

      :ok = update(Module3, created_entity.id, %{b_id: nil})
      assert get(Module3, created_entity.id).b_id == nil
    end

    test "raises the touched columns' revisions and leaves the rest" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      :ok = update(Module2, created_entity.id, a: false)

      revisions = get(Module2, created_entity.id).__meta__.revisions

      assert revisions.a > created_entity.__meta__.revisions.a
      assert revisions.c == created_entity.__meta__.revisions.c
    end

    test "stamps every column of one update alike" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      :ok = update(Module2, created_entity.id, a: false, c: "xyz")

      revisions = get(Module2, created_entity.id).__meta__.revisions

      assert revisions.a > created_entity.__meta__.revisions.a
      assert revisions.c == revisions.a
    end

    test "never lowers a revision" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      # A revision a day ahead of this node's clock - what a peer whose clock runs fast, or a
      # client stamping its own write, can leave behind.
      ahead_of_this_node = (System.os_time(:millisecond) + 86_400_000) * 1000

      set_revisions(Module2, created_entity.id, %{"a" => ahead_of_this_node})

      :ok = update(Module2, created_entity.id, a: false)

      revisions = get(Module2, created_entity.id).__meta__.revisions

      assert revisions.a == ahead_of_this_node + 1
    end

    test "stores a given stamp as the revision of the columns it sets" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      stamp = created_entity.__meta__.revisions.a + 1_000_000

      :ok = update(Module2, created_entity.id, [a: false], stamp: stamp)

      revisions = get(Module2, created_entity.id).__meta__.revisions

      assert revisions.a == stamp
      assert revisions.c == created_entity.__meta__.revisions.c
    end

    test "raises a revision by one for a given stamp that isn't above it" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      stamp = created_entity.__meta__.revisions.a + 1_000_000

      :ok = update(Module2, created_entity.id, [a: false], stamp: stamp)
      :ok = update(Module2, created_entity.id, [a: true], stamp: stamp)

      assert get(Module2, created_entity.id).__meta__.revisions.a == stamp + 1

      :ok = update(Module2, created_entity.id, [a: false], stamp: stamp - 1)

      assert get(Module2, created_entity.id).__meta__.revisions.a == stamp + 2
    end

    test "lists the revisions of the columns updates set and no others" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      stamp_1 = stamp_at(created_entity.created_at) + 1_000_000
      stamp_2 = stamp_1 + 1_000_000

      :ok = update(Module2, created_entity.id, [a: false], stamp: stamp_1)

      assert stored_revisions(Module2, created_entity.id) == %{"a" => stamp_1}

      :ok = update(Module2, created_entity.id, [c: "xyz"], stamp: stamp_2)

      assert stored_revisions(Module2, created_entity.id) == %{"a" => stamp_1, "c" => stamp_2}
    end

    test "raises a column not listed to one past created_at for a stamp below it" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      created_revision = stamp_at(created_entity.created_at)

      :ok = update(Module2, created_entity.id, [a: false], stamp: created_revision - 5)

      assert stored_revisions(Module2, created_entity.id) == %{"a" => created_revision + 1}
    end

    test "stores a stamp above created_at for a column not listed" do
      {:ok, created_entity} =
        %{a: true, c: "abc"}
        |> Module2.new()
        |> create()

      stamp = stamp_at(created_entity.created_at) + 1_000_000

      :ok = update(Module2, created_entity.id, [a: false], stamp: stamp)

      assert stored_revisions(Module2, created_entity.id) == %{"a" => stamp}
    end

    test "moves an integer attribute by a delta" do
      {:ok, created_entity} =
        %{count: 5}
        |> Module10.new()
        |> create()

      assert update(Module10, created_entity.id, %{}, deltas: %{count: 3}) == :ok

      assert get(Module10, created_entity.id).count == 8
    end

    test "moves by a negative delta" do
      {:ok, created_entity} =
        %{count: 5}
        |> Module10.new()
        |> create()

      :ok = update(Module10, created_entity.id, %{}, deltas: %{count: -2})

      assert get(Module10, created_entity.id).count == 3
    end

    test "moves a column beside one it sets" do
      {:ok, created_entity} =
        %{count: 5}
        |> Module10.new()
        |> create()

      :ok = update(Module10, created_entity.id, %{bio: "moved"}, deltas: %{count: 1})

      updated_entity = get(Module10, created_entity.id)

      assert updated_entity.bio == "moved"
      assert updated_entity.count == 6
    end

    test "records the value a moved column ends at on the effect" do
      {:ok, created_entity} =
        %{count: 5}
        |> Module10.new()
        |> create()

      :ok = update(Module10, created_entity.id, %{}, deltas: %{count: 3})

      assert [_create_effect, update_effect] = oplog_effects()

      assert update_effect.op == "update"
      assert update_effect.new_data == %{"count" => 8}
    end

    test "keeps updated_at when an older move lands late" do
      {:ok, created_entity} =
        %{count: 1}
        |> Module20.new()
        |> create()

      older_at = DateTime.add(created_entity.updated_at, 1, :hour)
      newer_at = DateTime.add(created_entity.updated_at, 3, :hour)
      clock_at = DateTime.add(created_entity.updated_at, 4, :hour)

      :ok =
        update(Module20, created_entity.id, %{}, deltas: %{count: 2}, stamp: stamp_at(newer_at))

      before = get(Module20, created_entity.id)

      assert update(Module20, created_entity.id, %{},
               clock_stamp: stamp_at(clock_at),
               deltas: %{count: 3},
               stamp: stamp_at(older_at)
             ) == :ok

      stored = get(Module20, created_entity.id)

      assert stored.count == 6
      assert stored.updated_at == newer_at
      assert stored.server_updated_at == clock_at
      assert stored.server_updated_seq > before.server_updated_seq
    end

    test "stamps a moved column" do
      {:ok, created_entity} =
        %{count: 5, priority: 1}
        |> Module10.new()
        |> create()

      :ok = update(Module10, created_entity.id, %{}, deltas: %{count: 3})

      revisions = get(Module10, created_entity.id).__meta__.revisions

      assert revisions.count > created_entity.__meta__.revisions.count
      assert revisions.priority == created_entity.__meta__.revisions.priority
    end

    test "refuses a result below the declared minimum" do
      {:ok, created_entity} =
        %{count: 1}
        |> Module10.new()
        |> create()

      assert update(Module10, created_entity.id, %{}, deltas: %{count: -1}) ==
               {:error, %{count: [{:min, 1}]}}

      assert get(Module10, created_entity.id).count == 1
    end

    test "refuses a result above the declared maximum" do
      {:ok, created_entity} =
        %{count: 10}
        |> Module10.new()
        |> create()

      assert update(Module10, created_entity.id, %{}, deltas: %{count: 1}) ==
               {:error, %{count: [{:max, 10}]}}
    end

    test "changes nothing and records nothing for a refused result" do
      {:ok, created_entity} =
        %{count: 1}
        |> Module10.new()
        |> create()

      {:error, _violations} =
        update(Module10, created_entity.id, %{bio: "kept out"}, deltas: %{count: -1})

      updated_entity = get(Module10, created_entity.id)

      assert updated_entity.bio == nil
      assert updated_entity.count == 1
      assert [%{op: "create"}] = oplog_effects()
    end

    test "refuses a move past what the column can hold" do
      max_int = 9_223_372_036_854_775_807

      {:ok, created_entity} =
        %{count: max_int}
        |> Module20.new()
        |> create()

      assert update(Module20, created_entity.id, %{}, deltas: %{count: 1}) ==
               {:error, %{count: [{:type, :integer}]}}

      assert get(Module20, created_entity.id).count == max_int
    end

    test "refuses a move by an amount its column can't hold, even where the result would fit" do
      {:ok, created_entity} =
        %{count: -5_000_000_000_000_000_000}
        |> Module20.new()
        |> create()

      assert update(Module20, created_entity.id, %{},
               deltas: %{count: 10_000_000_000_000_000_000}
             ) == {:error, %{count: [{:type, :integer}]}}

      assert get(Module20, created_entity.id).count == -5_000_000_000_000_000_000
    end

    test "names only the counter moved by an amount its column can't hold" do
      {:ok, created_entity} =
        %{count: 1, views: 1}
        |> Module20.new()
        |> create()

      assert update(Module20, created_entity.id, %{},
               deltas: %{count: 1, views: -9_223_372_036_854_775_809}
             ) == {:error, %{views: [{:type, :integer}]}}

      reloaded = get(Module20, created_entity.id)

      assert reloaded.count == 1
      assert reloaded.views == 1
    end

    test "doesn't ask a unique key about an amount its column can't hold" do
      {:ok, created_entity} =
        %{count: 1, name: "moved"}
        |> Module54.new()
        |> create()

      assert update(Module54, created_entity.id, %{}, deltas: %{count: 9_223_372_036_854_775_808}) ==
               {:error, %{count: [{:type, :integer}]}}
    end

    test "refuses an amount its column can't hold beside a value that's refused too" do
      {:ok, created_entity} =
        %{count: 1, name: "moved"}
        |> Module54.new()
        |> create()

      assert update(Module54, created_entity.id, %{s1: 123},
               deltas: %{count: 9_223_372_036_854_775_808}
             ) == {:error, %{count: [{:type, :integer}], s1: [{:type, :string}]}}
    end

    test "names only the counter that moved past what its column can hold" do
      max_int = 9_223_372_036_854_775_807

      {:ok, created_entity} =
        %{count: 1, views: max_int}
        |> Module20.new()
        |> create()

      assert update(Module20, created_entity.id, %{}, deltas: %{count: 1, views: 1}) ==
               {:error, %{views: [{:type, :integer}]}}

      reloaded = get(Module20, created_entity.id)

      assert reloaded.count == 1
      assert reloaded.views == max_int
    end

    test "raises when a delta names anything but a required integer attribute" do
      {:ok, created_entity} =
        %{count: 5}
        |> Module10.new()
        |> create()

      expected_msg =
        "invalid deltas for Hologram.Test.Fixtures.Entity.Module10 - only required integer attributes can be moved: :bio, :nope, :priority"

      assert_error MisuseError, expected_msg, fn ->
        update(Module10, created_entity.id, %{}, deltas: %{bio: 1, nope: 1, priority: 1})
      end
    end

    test "raises when a delta names a derived field" do
      {:ok, created_entity} = create(Module32.new(name: "general"))

      expected_msg =
        "invalid deltas for Hologram.Test.Fixtures.Entity.Module32 - :message_count is a derived field of Hologram.Test.Fixtures.Entity.Module32 - it's computed from its definition, so it's read-only"

      assert_error MisuseError, expected_msg, fn ->
        update(Module32, created_entity.id, %{}, deltas: %{message_count: 1})
      end
    end

    test "raises when a field is both changed and moved" do
      {:ok, created_entity} =
        %{count: 5}
        |> Module10.new()
        |> create()

      expected_msg =
        "invalid deltas for Hologram.Test.Fixtures.Entity.Module10 - a field is either changed or moved, not both: :count"

      assert_error MisuseError, expected_msg, fn ->
        update(Module10, created_entity.id, %{count: 7}, deltas: %{count: 1})
      end
    end

    test "returns the violation from the write itself when the new value is taken" do
      {:ok, first} =
        %{slug: "taken"}
        |> Module19.new()
        |> create()

      {:ok, second} =
        %{slug: "free"}
        |> Module19.new()
        |> create()

      assert update(Module19, second.id, slug: first.slug) == {:error, %{slug: [:unique]}}
    end

    test "updates a unique attribute to a free value" do
      {:ok, entity} =
        %{slug: "before"}
        |> Module19.new()
        |> create()

      assert update(Module19, entity.id, slug: "after") == :ok
    end

    # A row is not its own duplicate - the index excludes it, and so must a resubmitted form
    # that changed nothing about the unique value.
    test "updates a unique attribute to its own current value" do
      {:ok, entity} =
        %{slug: "unchanged"}
        |> Module19.new()
        |> create()

      assert update(Module19, entity.id, slug: "unchanged") == :ok
    end

    test "records nothing for a conflicting update" do
      {:ok, first} =
        %{slug: "held"}
        |> Module19.new()
        |> create()

      {:ok, second} =
        %{slug: "other"}
        |> Module19.new()
        |> create()

      assert update(Module19, second.id, slug: first.slug) == {:error, %{slug: [:unique]}}

      assert Enum.map(oplog_effects(), & &1.op) == ["create", "create"]
    end

    test "reports a value violation and a taken unique value together" do
      {:ok, first} =
        %{code: "update_taken", slug: "update_a"}
        |> Module19.new()
        |> create()

      {:ok, second} =
        %{code: "update_free", slug: "update_b"}
        |> Module19.new()
        |> create()

      assert update(Module19, second.id, %{code: first.code, slug: 123}) ==
               {:error, %{code: [:unique], slug: [type: :string]}}
    end

    test "reports a second taken unique value the write did not reach" do
      {:ok, first} =
        %{code: "upd_both_code", slug: "upd_both_slug"}
        |> Module19.new()
        |> create()

      {:ok, second} =
        %{code: "upd_other_code", slug: "upd_other_slug"}
        |> Module19.new()
        |> create()

      assert update(Module19, second.id, %{code: first.code, slug: first.slug}) ==
               {:error, %{code: [:unique], slug: [:unique]}}
    end

    # The unique index excludes the row from its own comparison, and so does the advisory
    # query - a resubmitted form carrying a row's unchanged value must not be refused.
    test "does not count the row's own value as taken" do
      {:ok, entity} =
        %{code: "update_own", slug: "update_c"}
        |> Module19.new()
        |> create()

      assert update(Module19, entity.id, %{code: entity.code, slug: 123}) ==
               {:error, %{slug: [type: :string]}}
    end

    # The key's fields the update leaves alone carry the reason too: the key is what is taken.
    test "returns the violation from the write itself on every field of a taken key" do
      {:ok, _first} = create(keyed(Module53, a: "update_a", b: "update_b"))
      {:ok, second} = create(keyed(Module53, a: "update_a", b: "update_free"))

      assert update(Module53, second.id, b: "update_b") ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]]}}
    end

    test "updates a field of a key to a value that leaves the key free" do
      {:ok, _first} = create(keyed(Module53, a: "free_a", b: "free_b"))
      {:ok, second} = create(keyed(Module53, a: "free_a", b: "free_c"))

      assert update(Module53, second.id, b: "free_d") == :ok
    end

    # The index excludes the row from its own comparison, and so does the advisory question.
    test "updates a field of a key to its own current value" do
      {:ok, entity} = create(keyed(Module53, a: "own_a", b: "own_b"))

      assert update(Module53, entity.id, %{b: "own_b", title: "renamed"}) == :ok

      assert update(Module53, entity.id, %{b: "own_b", title: 123}) ==
               {:error, %{title: [type: :string]}}
    end

    # No write is attempted, so the key is asked about - with the changed value beside the one
    # the stored row keeps.
    test "reports a taken key beside a value violation of another field" do
      {:ok, _first} = create(keyed(Module53, a: "stored_a", b: "stored_b"))
      {:ok, second} = create(keyed(Module53, a: "stored_a", b: "stored_free"))

      assert update(Module53, second.id, %{b: "stored_b", title: 123}) ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]], title: [type: :string]}}
    end

    # Each of these stops at the bad title, so the key is asked about advisorily, and nil compares
    # as a value: a stored nil and a field set to nil both repeat a key.
    test "reports a key whose stored field holds nil, asked beside a value violation" do
      {:ok, _first} = create(keyed(Module53, a: nil, b: "advisory_nil_b"))
      {:ok, second} = create(keyed(Module53, a: nil, b: "advisory_nil_free"))

      assert update(Module53, second.id, %{b: "advisory_nil_b", title: 123}) ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]], title: [type: :string]}}
    end

    test "reports a key one of whose fields is set to nil, asked beside a value violation" do
      {:ok, _first} = create(keyed(Module53, a: "set_nil_a", b: nil))
      {:ok, second} = create(keyed(Module53, a: "set_nil_a", b: "set_nil_b"))

      assert update(Module53, second.id, %{b: nil, title: 123}) ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]], title: [type: :string]}}
    end

    # A row that is not there reads nil in every field, which must not match the rows holding nil.
    test "admits a key for a row that is not there, asked beside a value violation" do
      {:ok, _first} = create(keyed(Module53, a: nil, b: "no_row_b"))

      assert update(Module53, Entity.generate_id(), %{b: "no_row_b", title: 123}) ==
               {:error, %{title: [type: :string]}}
    end

    test "doesn't count the row's own key holding nil as taken, asked beside a value violation" do
      {:ok, entity} = create(keyed(Module53, a: nil, b: "own_nil_b"))

      assert update(Module53, entity.id, %{a: nil, b: "own_nil_b", title: 123}) ==
               {:error, %{title: [type: :string]}}
    end

    # A moved field of a key is compared at the value the move leaves it with, not the one stored.
    test "reports a key a counter's move would repeat, asked beside a value violation" do
      {:ok, _first} = create(keyed(Module54, count: 3, name: "moved"))
      {:ok, second} = create(keyed(Module54, count: 2, name: "moved"))

      assert update(Module54, second.id, %{s1: 123}, deltas: %{count: 1}) ==
               {:error,
                %{
                  count: [unique: [:name, :count]],
                  name: [unique: [:name, :count]],
                  s1: [type: :string]
                }}
    end

    test "reports a key a counter's move repeats beside a stored nil, asked beside a value violation" do
      {:ok, _first} = create(keyed(Module54, count: 3, name: nil))
      {:ok, second} = create(keyed(Module54, count: 2, name: nil))

      assert update(Module54, second.id, %{s1: 123}, deltas: %{count: 1}) ==
               {:error,
                %{
                  count: [unique: [:name, :count]],
                  name: [unique: [:name, :count]],
                  s1: [type: :string]
                }}
    end

    test "admits a key a counter's move leaves free, asked beside a value violation" do
      {:ok, _first} = create(keyed(Module54, count: 2, name: "moved_free"))
      {:ok, second} = create(keyed(Module54, count: 2, name: "other"))

      assert update(Module54, second.id, %{name: "moved_free", s1: 123}, deltas: %{count: 1}) ==
               {:error, %{s1: [type: :string]}}
    end

    # The moved value is added up where it cannot overflow, so a move past what the column holds
    # is a key nothing repeats, not an error of the question's own.
    test "admits a key a counter's move takes past what the column holds" do
      {:ok, entity} = create(keyed(Module54, count: 9_223_372_036_854_775_807, name: "past"))

      assert update(Module54, entity.id, %{s1: 123}, deltas: %{count: 1}) ==
               {:error, %{s1: [type: :string]}}
    end

    test "returns the violation from the write itself for a key a counter's move repeats" do
      {:ok, _first} = create(keyed(Module54, count: 3, name: "moved_write"))
      {:ok, second} = create(keyed(Module54, count: 2, name: "moved_write"))

      assert update(Module54, second.id, %{}, deltas: %{count: 1}) ==
               {:error, %{count: [unique: [:name, :count]], name: [unique: [:name, :count]]}}
    end

    test "asks about no key the changes leave alone" do
      {:ok, _first} = create(keyed(Module53, a: "alone_a", b: "alone_b"))
      {:ok, second} = create(keyed(Module53, a: "alone_a", b: "alone_free"))

      assert update(Module53, second.id, %{title: 123}) == {:error, %{title: [type: :string]}}
    end

    test "returns the violation from the write itself for a key whose stored field holds nil" do
      {:ok, _first} = create(keyed(Module53, a: nil, b: "nil_stored_b"))
      {:ok, second} = create(keyed(Module53, a: nil, b: "nil_stored_free"))

      assert update(Module53, second.id, b: "nil_stored_b") ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]]}}
    end

    test "returns the violation from the write itself for a key one of whose fields is set to nil" do
      {:ok, _first} = create(keyed(Module53, a: "nil_set_a", b: nil))
      {:ok, second} = create(keyed(Module53, a: "nil_set_a", b: "nil_set_b"))

      assert update(Module53, second.id, b: nil) ==
               {:error, %{a: [unique: [:a, :b]], b: [unique: [:a, :b]]}}
    end

    test "updates another field of a row whose key holds nil" do
      {:ok, _first} = create(keyed(Module53, a: nil, b: "nil_kept_b"))
      {:ok, second} = create(keyed(Module53, a: nil, b: "nil_kept_free"))

      assert update(Module53, second.id, title: "renamed") == :ok
    end

    test "updates a field of a key whose other stored field holds nil to a value no row holds" do
      {:ok, _first} = create(keyed(Module53, a: nil, b: "nil_other_b"))
      {:ok, second} = create(keyed(Module53, a: nil, b: "nil_other_free"))

      assert update(Module53, second.id, b: "nil_other_new") == :ok
    end

    test "admits a key whose other stored field holds nil and that no row holds, asked beside a " <>
           "value violation" do
      {:ok, _first} = create(keyed(Module53, a: nil, b: "nil_other_advisory_b"))
      {:ok, second} = create(keyed(Module53, a: nil, b: "nil_other_advisory_free"))

      assert update(Module53, second.id, %{b: "nil_other_advisory_new", title: 123}) ==
               {:error, %{title: [type: :string]}}
    end

    test "returns the violation from the write itself for a row given the value a key with a " <>
           "condition holds" do
      {:ok, workspace} = create(Module1.new())
      {:ok, _first} = create(Module68.new(workspace_id: workspace.id, number: 1))
      {:ok, second} = create(Module68.new(workspace_id: workspace.id, number: nil))

      key = [:workspace_id, :number]

      assert update(Module68, second.id, number: 1) ==
               {:error, %{number: [unique: key], workspace_id: [unique: key]}}
    end

    test "frees a key with a condition for a row that leaves it by holding nil" do
      {:ok, workspace} = create(Module1.new())
      {:ok, first} = create(Module68.new(workspace_id: workspace.id, number: 1))
      {:ok, _other} = create(Module68.new(workspace_id: workspace.id, number: nil))

      assert update(Module68, first.id, number: nil) == :ok
      assert {:ok, _second} = create(Module68.new(workspace_id: workspace.id, number: 1))
    end

    test "updates another field of a row outside a key's condition" do
      {:ok, workspace} = create(Module1.new())
      {:ok, _first} = create(Module68.new(workspace_id: workspace.id, number: nil))
      {:ok, second} = create(Module68.new(workspace_id: workspace.id, number: nil))

      assert update(Module68, second.id, title: "renamed") == :ok
    end

    test "moves a row outside a key's condition to where another such row is" do
      {:ok, workspace} = create(Module1.new())
      {:ok, other_workspace} = create(Module1.new())
      {:ok, _first} = create(Module68.new(workspace_id: workspace.id, number: nil))
      {:ok, second} = create(Module68.new(workspace_id: other_workspace.id, number: nil))

      assert update(Module68, second.id, workspace_id: workspace.id) == :ok
    end

    # Each of these stops at the bad title, so the key is asked about advisorily.
    test "reports a row given the value a key with a condition holds, asked beside a value " <>
           "violation" do
      {:ok, workspace} = create(Module1.new())
      {:ok, _first} = create(Module68.new(workspace_id: workspace.id, number: 3))
      {:ok, second} = create(Module68.new(workspace_id: workspace.id, number: nil))

      key = [:workspace_id, :number]

      assert update(Module68, second.id, %{number: 3, title: 123}) ==
               {:error,
                %{number: [unique: key], title: [type: :string], workspace_id: [unique: key]}}
    end

    test "admits a row leaving a key's condition, asked beside a value violation" do
      {:ok, workspace} = create(Module1.new())
      {:ok, _first} = create(Module68.new(workspace_id: workspace.id, number: nil))
      {:ok, second} = create(Module68.new(workspace_id: workspace.id, number: 4))

      assert update(Module68, second.id, %{number: nil, title: 123}) ==
               {:error, %{title: [type: :string]}}
    end

    # The stored nil in number leaves the row out of the key, so it matches no row holding nil.
    test "admits a row outside a key's condition moved to where another such row is, asked " <>
           "beside a value violation" do
      {:ok, workspace} = create(Module1.new())
      {:ok, other_workspace} = create(Module1.new())
      {:ok, _first} = create(Module68.new(workspace_id: workspace.id, number: nil))
      {:ok, second} = create(Module68.new(workspace_id: other_workspace.id, number: nil))

      assert update(Module68, second.id, %{title: 123, workspace_id: workspace.id}) ==
               {:error, %{title: [type: :string]}}
    end

    test "returns the violation from the write itself when a unique reference's new target is taken" do
      channel = create_channel!()

      {:ok, _first} =
        %{channel_id: channel.id, summary: "first"}
        |> Module27.new()
        |> create()

      {:ok, second} =
        %{channel_id: nil, summary: "second"}
        |> Module27.new()
        |> create()

      assert update(Module27, second.id, channel_id: channel.id) ==
               {:error, %{channel_id: [:unique]}}
    end

    # A row is not its own duplicate - the index excludes it, and so must a resubmitted form that
    # changed nothing about the reference.
    test "updates a unique reference to its own current target" do
      channel = create_channel!()

      {:ok, topic} =
        %{channel_id: channel.id, summary: "own"}
        |> Module27.new()
        |> create()

      assert update(Module27, topic.id, channel_id: channel.id) == :ok
    end

    # The advisory query excludes the row being updated, the way the unique index does.
    test "does not count the row's own reference as taken" do
      channel = create_channel!()

      {:ok, topic} =
        %{channel_id: channel.id, summary: "own"}
        |> Module27.new()
        |> create()

      assert update(Module27, topic.id, %{channel_id: channel.id, summary: 123}) ==
               {:error, %{summary: [type: :string]}}
    end

    test "reports a taken unique reference beside a value violation" do
      channel = create_channel!()

      {:ok, _first} =
        %{channel_id: channel.id, summary: "first"}
        |> Module27.new()
        |> create()

      {:ok, second} =
        %{channel_id: nil, summary: "second"}
        |> Module27.new()
        |> create()

      assert update(Module27, second.id, %{channel_id: channel.id, summary: 123}) ==
               {:error, %{channel_id: [:unique], summary: [type: :string]}}
    end

    test "returns every change violation without writing" do
      {:ok, created_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      assert update(Module2, created_entity.id, %{b: "nope", c: nil}) ==
               {:error, %{b: [type: :integer], c: [:required]}}

      assert get(Module2, created_entity.id).c == "some text"
    end

    test "returns declared constraint option violations" do
      {:ok, created_entity} =
        %{count: 5}
        |> Module10.new()
        |> create()

      assert update(Module10, created_entity.id, %{count: 0}) == {:error, %{count: [min: 1]}}
    end

    test "returns reference change violations" do
      {:ok, required_target} = create(Module1.new())

      {:ok, created_entity} =
        %{c_id: required_target.id}
        |> Module3.new()
        |> create()

      assert update(Module3, created_entity.id, %{c_id: nil}) == {:error, %{c_id: [:required]}}

      assert update(Module3, created_entity.id, %{c_id: "garbage"}) ==
               {:error, %{c_id: [type: :id]}}
    end

    test "returns a missing reference target from the write itself" do
      {:ok, target_entity} = create(Module1.new())

      {:ok, created_entity} =
        %{c_id: target_entity.id}
        |> Module3.new()
        |> create()

      assert update(Module3, created_entity.id, %{c_id: Entity.generate_id()}) ==
               {:error, %{c_id: [:not_found]}}
    end

    test "changes nothing and records nothing for a refused reference" do
      {:ok, target_entity} = create(Module1.new())

      {:ok, created_entity} =
        %{c_id: target_entity.id}
        |> Module3.new()
        |> create()

      effects_before = oplog_effects()

      assert update(Module3, created_entity.id, %{c_id: Entity.generate_id()}) ==
               {:error, %{c_id: [:not_found]}}

      assert get(Module3, created_entity.id).c_id == target_entity.id
      assert oplog_effects() == effects_before
    end

    # The write names the first foreign key it refuses and abandons the rest, so the second
    # missing target is asked about after it - the create half's rule, on the update path.
    test "reports every missing reference target" do
      {:ok, target_entity} = create(Module1.new())

      {:ok, created_entity} =
        %{c_id: target_entity.id}
        |> Module3.new()
        |> create()

      changes = %{b_id: Entity.generate_id(), c_id: Entity.generate_id()}

      assert update(Module3, created_entity.id, changes) ==
               {:error, %{b_id: [:not_found], c_id: [:not_found]}}
    end

    test "reports a missing reference target beside a value violation" do
      {:ok, created_entity} =
        %{title: "some title"}
        |> Module13.new()
        |> create()

      changes = %{parent_id: Entity.generate_id(), title: nil}

      assert update(Module13, created_entity.id, changes) ==
               {:error, %{parent_id: [:not_found], title: [:required]}}
    end

    # An unchanged reference is absent from the changes, so nothing is asked about it. What
    # binds here is the nil filter alone: referential integrity keeps an unchanged reference
    # pointing at a live row, so asking about it would answer "exists" and add nothing - reading
    # the whole row instead of the changes was mutated in and every test still passed.
    test "asks only about changed references" do
      {:ok, target_entity} = create(Module1.new())

      {:ok, created_entity} =
        %{parent_id: target_entity.id, title: "some title"}
        |> Module13.new()
        |> create()

      assert update(Module13, created_entity.id, %{title: nil}) == {:error, %{title: [:required]}}
    end

    test "raises when changes name anything but declared attributes and to-one relationships" do
      {:ok, created_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      expected_unknown_msg =
        "invalid changes for Hologram.Test.Fixtures.Entity.Module2 - only declared attributes and to-one relationships can be updated: :nonexistent"

      assert_error MisuseError, expected_unknown_msg, fn ->
        update(Module2, created_entity.id, %{nonexistent: 1})
      end

      expected_system_msg =
        "invalid changes for Hologram.Test.Fixtures.Entity.Module2 - only declared attributes and to-one relationships can be updated: :created_at"

      assert_error MisuseError, expected_system_msg, fn ->
        update(Module2, created_entity.id, %{created_at: DateTime.utc_now(:microsecond)})
      end

      expected_revisions_msg =
        ~s(invalid changes for Hologram.Test.Fixtures.Entity.Module2 - only declared attributes and to-one relationships can be updated: :"$revisions")

      assert_error MisuseError, expected_revisions_msg, fn ->
        update(Module2, created_entity.id, %{"$revisions": %{}})
      end
    end

    test "raises when changes are empty" do
      {:ok, created_entity} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      expected_msg =
        "invalid changes for Hologram.Test.Fixtures.Entity.Module2 - at least one declared attribute or to-one relationship must be changed"

      assert_error MisuseError, expected_msg, fn ->
        update(Module2, created_entity.id, %{})
      end

      assert_error MisuseError, expected_msg, fn ->
        update(Module2, created_entity.id, %{}, deltas: %{})
      end
    end

    test "returns {:error, :entity_not_found} when the id names no entity" do
      nonexistent_id = Entity.generate_id()

      assert update(Module2, nonexistent_id, %{c: "some text"}) == {:error, :entity_not_found}
    end

    test "returns {:error, :entity_not_found} when the id names no entity and the changes move a counter" do
      nonexistent_id = Entity.generate_id()

      assert update(Module10, nonexistent_id, %{}, deltas: %{count: 1}) ==
               {:error, :entity_not_found}
    end

    # Module26's :delete holds while none of its comments is flagged.
    test "holds the shared lock of the owner row whose locked set a moved reference enters" do
      {:ok, space} = create(PolicyModule26.new())
      {:ok, comment} = create(PolicyModule27.new())

      assert update(PolicyModule27, comment.id, %{space_id: space.id}) == :ok
      assert advisory_locks() == [{"ShareLock", SetLock.keys(PolicyModule26, space.id)}]
    end

    test "records the value a moved reference held before the update" do
      {:ok, first_target} = create(Module1.new())
      {:ok, second_target} = create(Module1.new())

      {:ok, created_entity} =
        %{c_id: first_target.id}
        |> Module3.new()
        |> create()

      :ok = update(Module3, created_entity.id, %{c_id: second_target.id})

      assert %{op: "update", old_data: old_data} = List.last(oplog_effects())
      assert old_data == %{"c_id" => first_target.id}
    end

    test "records the value of every reference the update moved" do
      {:ok, first_target} = create(Module1.new())
      {:ok, second_target} = create(Module1.new())

      {:ok, optional_target} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      {:ok, created_entity} =
        %{b_id: optional_target.id, c_id: first_target.id}
        |> Module3.new()
        |> create()

      :ok = update(Module3, created_entity.id, %{b_id: nil, c_id: second_target.id})

      assert %{op: "update", old_data: old_data} = List.last(oplog_effects())
      assert old_data == %{"b_id" => optional_target.id, "c_id" => first_target.id}
    end

    test "records an unset reference the update set as nil" do
      {:ok, target} = create(Module1.new())

      {:ok, optional_target} =
        %{a: true, c: "some text"}
        |> Module2.new()
        |> create()

      {:ok, created_entity} =
        %{c_id: target.id}
        |> Module3.new()
        |> create()

      :ok = update(Module3, created_entity.id, %{b_id: optional_target.id})

      assert %{op: "update", old_data: old_data} = List.last(oplog_effects())
      assert old_data == %{"b_id" => nil}
    end

    test "returns {:error, :entity_not_found} when the id names no entity and the changes move a reference" do
      {:ok, target} = create(Module1.new())

      nonexistent_id = Entity.generate_id()

      assert update(Module3, nonexistent_id, %{c_id: target.id}) == {:error, :entity_not_found}
    end

    test "returns {:error, :entity_not_found} when the id names no entity and the changes move a reference into a locked set" do
      {:ok, space} = create(PolicyModule26.new())

      nonexistent_id = Entity.generate_id()

      assert update(PolicyModule27, nonexistent_id, %{space_id: space.id}) ==
               {:error, :entity_not_found}
    end

    test "records no old value for a reference set to the value it holds" do
      {:ok, target} = create(Module1.new())

      {:ok, created_entity} =
        %{c_id: target.id}
        |> Module3.new()
        |> create()

      :ok = update(Module3, created_entity.id, %{c_id: target.id})

      assert %{op: "update", old_data: nil} = List.last(oplog_effects())
    end

    test "records no old values for an update moving no reference" do
      {:ok, created_entity} =
        %{a: true, c: "before"}
        |> Module2.new()
        |> create()

      :ok = update(Module2, created_entity.id, %{c: "after"})

      assert %{op: "update", old_data: nil} = List.last(oplog_effects())
    end

    # The row is read FOR UPDATE for the set it enters, and the same read answers the old value.
    test "records the value a reference moved into a locked set held before the update" do
      {:ok, first_space} = create(PolicyModule26.new())
      {:ok, second_space} = create(PolicyModule26.new())

      {:ok, comment} =
        %{space_id: first_space.id}
        |> PolicyModule27.new()
        |> create()

      assert update(PolicyModule27, comment.id, %{space_id: second_space.id}) == :ok

      assert %{op: "update", old_data: old_data} = List.last(oplog_effects())
      assert old_data == %{"space_id" => first_space.id}
    end

    # A grant's id is derived from what it grants, so a grant is created and deleted, never
    # changed.
    test "raises for a role grant" do
      expected_msg =
        "cannot update Hologram.Auth.RoleGrant - a role grant is never changed in place, revoke the role and grant the new one instead"

      assert_error MisuseError, expected_msg, fn ->
        update(RoleGrant, Entity.generate_id(), %{role: :editor})
      end
    end
  end

  describe "written_timestamps/3" do
    setup do
      [
        clock_at: ~U[2026-01-15 12:00:00.000000Z],
        row: %Module2{updated_at: ~U[2026-01-15 10:00:00.000000Z]}
      ]
    end

    test "moves updated_at to a later stamp", %{clock_at: clock_at, row: row} do
      written_at = ~U[2026-01-15 11:00:00.000000Z]

      assert written_timestamps(row, stamp_at(written_at), stamp_at(clock_at)) ==
               %{server_updated_at: clock_at, updated_at: written_at}
    end

    # The earlier stamp is of a later day of an earlier month, which term order would put after.
    test "keeps the row's updated_at for an earlier stamp", %{clock_at: clock_at, row: row} do
      written_at = ~U[2025-12-31 11:00:00.000000Z]

      assert written_timestamps(row, stamp_at(written_at), stamp_at(clock_at)) ==
               %{server_updated_at: clock_at, updated_at: row.updated_at}
    end

    test "keeps an updated_at ahead of the clock when no stamp is given", %{row: row} do
      clock_at = ~U[2026-01-15 09:00:00.000000Z]

      assert written_timestamps(row, nil, stamp_at(clock_at)) ==
               %{server_updated_at: clock_at, updated_at: row.updated_at}
    end

    test "takes the write's moment for a row without updated_at", %{clock_at: clock_at} do
      written_at = ~U[2026-01-15 11:00:00.000000Z]

      assert written_timestamps(%Module2{}, stamp_at(written_at), stamp_at(clock_at)) ==
               %{server_updated_at: clock_at, updated_at: written_at}
    end
  end
end
