defmodule Hologram.WriteBatch.EnvelopeTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.WriteBatch.Envelope

  alias Hologram.Auth.RoleGrant
  alias Hologram.Test.Fixtures.Entity.Module10
  alias Hologram.Test.Fixtures.Entity.Module15
  alias Hologram.Test.Fixtures.Entity.Module16
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module21
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module4
  alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1
  alias Hologram.Test.Fixtures.Job.Module3, as: JobModule3
  alias Hologram.Test.Fixtures.Policy.Module2, as: PolicyModule2
  alias Hologram.WriteBatch.Envelope
  alias Hologram.WriteBatch.Write

  @batch_id "4fXPgrMlrHtYA9xPEmAuCe"
  @data_model_digest "0123456789abcdef0123456789abcdef"
  @granter_id "02y1zRviSAYGVwSyzxs4q9"
  @id "02y1zRviSAYGVwSyzxs4q7"
  @replica_id "7c9e6679-7425-40de-944b-e07fc1f90ae7"
  @target_id "02y1zRviSAYGVwSyzxs4q8"
  @user_id "02y1zRviSAYGVwSyzxs4qA"

  @malformed_digests [
    nil,
    1,
    "",
    String.slice(@data_model_digest, 1..-1//1),
    @data_model_digest <> "0",
    String.upcase(@data_model_digest),
    String.replace(@data_model_digest, "a", "g"),
    @data_model_digest <> "\n"
  ]

  @malformed_replica_ids [
    nil,
    1,
    "",
    @id,
    String.upcase(@replica_id),
    @replica_id <> "\n"
  ]

  @max_seq 9_223_372_036_854_775_807

  defp edge(op, entity_type, relationship, opts \\ []) do
    %{
      "op" => op,
      "entity_type" => inspect(entity_type),
      "entity_id" => Keyword.get(opts, :id, @id),
      "relationship" => relationship,
      "target_id" => Keyword.get(opts, :target_id, @target_id),
      "claim" => Keyword.get(opts, :claim),
      "stamp" => Keyword.get(opts, :stamp, 5)
    }
  end

  defp cancel(entity_type, id \\ @id) do
    %{"op" => "cancel", "entity_type" => inspect(entity_type), "entity_id" => id}
  end

  defp create(entity_type, new_data, opts \\ []) do
    %{
      "op" => "create",
      "entity_type" => inspect(entity_type),
      "entity_id" => Keyword.get(opts, :id, @id),
      "new_data" => new_data,
      "claim" => Keyword.get(opts, :claim),
      "stamp" => Keyword.get(opts, :stamp, 5)
    }
  end

  defp delete(entity_type, opts \\ []) do
    %{
      "op" => "delete",
      "entity_type" => inspect(entity_type),
      "entity_id" => Keyword.get(opts, :id, @id),
      "old_data" => Keyword.get(opts, :old_data),
      "base_revisions" => Keyword.get(opts, :base_revisions),
      "claim" => Keyword.get(opts, :claim),
      "stamp" => Keyword.get(opts, :stamp, 5)
    }
  end

  defp grant_data(overrides \\ %{}) do
    Map.merge(
      %{
        "granted_by_id" => @granter_id,
        "entity_id" => @target_id,
        "entity_type" => "Hologram.Test.Fixtures.Policy.Module2",
        "role" => "member",
        "user_id" => @user_id
      },
      overrides
    )
  end

  defp raw(writes) do
    %{
      "batch_id" => @batch_id,
      "instance_id" => "i1",
      "replica_id" => @replica_id,
      "data_model_digest" => @data_model_digest,
      "seq" => 1,
      "writes" => writes
    }
  end

  # Marks the entry as part of the call the entry before it came from.
  defp same_call(entry), do: Map.put(entry, "same_call", true)

  defp update(entity_type, new_data, opts \\ []) do
    base = %{
      "op" => "update",
      "entity_type" => inspect(entity_type),
      "entity_id" => Keyword.get(opts, :id, @id),
      "base_revisions" => Keyword.get(opts, :base_revisions),
      "claim" => Keyword.get(opts, :claim),
      "stamp" => Keyword.get(opts, :stamp, 5)
    }

    with_data = if new_data, do: Map.put(base, "new_data", new_data), else: base

    case Keyword.get(opts, :attribute_ops) do
      nil -> with_data
      attribute_ops -> Map.put(with_data, "attribute_ops", attribute_ops)
    end
  end

  describe "data_model_digest/1" do
    test "returns the digest" do
      assert data_model_digest(raw([])) == {:ok, @data_model_digest}
    end

    test "refuses a batch with no digest" do
      assert data_model_digest(%{}) ==
               {:error, "data_model_digest must be 32 lowercase hex characters"}
    end

    test "refuses a malformed digest" do
      for value <- @malformed_digests do
        assert data_model_digest(%{raw([]) | "data_model_digest" => value}) ==
                 {:error, "data_model_digest must be 32 lowercase hex characters"}
      end
    end
  end

  describe "identity/1" do
    test "returns the batch's identity" do
      assert identity(raw([])) ==
               {:ok,
                %{
                  batch_id: @batch_id,
                  data_model_digest: @data_model_digest,
                  replica_id: @replica_id,
                  seq: 1
                }}
    end

    test "returns an error for a malformed replica id" do
      for value <- @malformed_replica_ids do
        assert identity(%{raw([]) | "replica_id" => value}) == :error
      end
    end

    test "returns an error for a malformed data model digest" do
      for value <- @malformed_digests do
        assert identity(%{raw([]) | "data_model_digest" => value}) == :error
      end
    end

    test "returns an error for a sequence number past the largest bigint" do
      assert identity(%{raw([]) | "seq" => @max_seq + 1}) == :error
    end
  end

  describe "parse/1" do
    test "parses a header into an envelope" do
      assert parse(raw([])) ==
               {:ok,
                %Envelope{
                  batch_id: @batch_id,
                  data_model_digest: @data_model_digest,
                  instance_id: "i1",
                  replica_id: @replica_id,
                  seq: 1,
                  writes: []
                }}
    end

    test "parses a create into a write" do
      entry = create(Module2, %{"a" => true, "b" => 2, "c" => "x"})

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write == %Write{
               base_revisions: %{},
               entity_id: @id,
               entity_type: Module2,
               new_data: %{a: true, b: 2, c: "x"},
               op: :create,
               relationship: nil,
               stamp: 5,
               target_id: nil
             }
    end

    test "parses an update into a write" do
      entry = update(Module2, %{"c" => "x"}, base_revisions: %{"c" => 3})

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write == %Write{
               base_revisions: %{c: 3},
               entity_id: @id,
               entity_type: Module2,
               new_data: %{c: "x"},
               op: :update,
               relationship: nil,
               stamp: 5,
               target_id: nil
             }
    end

    test "parses a delete into a write" do
      entry = delete(Module2, base_revisions: %{"a" => 1, "c" => 3})

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write == %Write{
               base_revisions: %{a: 1, c: 3},
               entity_id: @id,
               entity_type: Module2,
               new_data: %{},
               op: :delete,
               relationship: nil,
               stamp: 5,
               target_id: nil
             }
    end

    test "parses a cancel of a job into a write" do
      assert {:ok, %Envelope{writes: [write]}} = parse(raw([cancel(JobModule1)]))

      assert write == %Write{entity_id: @id, entity_type: JobModule1, op: :cancel}
    end

    test "reads empty parts of a cancel as none" do
      entry =
        JobModule1
        |> cancel()
        |> Map.merge(%{
          "attribute_ops" => %{},
          "base_revisions" => %{},
          "claim" => nil,
          "new_data" => %{},
          "old_data" => %{},
          "stamp" => nil
        })

      assert {:ok, %Envelope{writes: [%Write{op: :cancel}]}} = parse(raw([entry]))
    end

    test "refuses a cancel of a type that isn't a job" do
      for entity_type <- [Module2, RoleGrant] do
        assert parse(raw([cancel(entity_type)])) ==
                 {:error,
                  "write 0: #{inspect(entity_type)} is not a job type - only a job can be cancelled"}
      end
    end

    test "refuses a cancel carrying values, old values, amounts, revisions or a stamp" do
      cases = [
        {"attribute_ops", %{"attempt" => %{"increment" => 1}},
         "only an update carries attribute_ops"},
        {"base_revisions", %{"status" => 1}, "a cancel carries no base_revisions"},
        {"base_revisions", "nope", "a cancel carries no base_revisions"},
        {"new_data", %{"status" => "cancelled"}, "a cancel carries no new_data"},
        {"old_data", %{"actor_id" => nil}, "only an update or a revocation carries old_data"},
        {"stamp", 5, "a cancel carries no stamp"}
      ]

      for {key, value, message} <- cases do
        entry =
          JobModule1
          |> cancel()
          |> Map.put(key, value)

        assert parse(raw([entry])) == {:error, "write 0: #{message}"}
      end
    end

    test "answers a cancel's id that is text but no entity id as a refused value" do
      assert {:refused, %Envelope{writes: []}, 0, %{id: [{:type, :id}]}} =
               parse(raw([cancel(JobModule1, "nope")]))
    end

    test "reads missing base_revisions as no revisions" do
      assert {:ok, %Envelope{writes: [write]}} =
               parse(raw([update(Module2, %{"c" => "x"})]))

      assert write.base_revisions == %{}
    end

    test "reads base_revisions through the field a reference is written under" do
      entry = update(Module3, %{"c_id" => @target_id}, base_revisions: %{"c_id" => 3})

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write.base_revisions == %{c_id: 3}
    end

    test "parses an update's attribute_ops into a write" do
      entry = update(Module10, %{"bio" => "x"}, attribute_ops: %{"count" => %{"increment" => 2}})

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write.new_data == %{bio: "x"}
      assert write.attribute_ops == %{count: {:increment, 2}}
    end

    test "reads missing attribute_ops as none" do
      assert {:ok, %Envelope{writes: [write]}} = parse(raw([update(Module2, %{"c" => "x"})]))

      assert write.attribute_ops == %{}
    end

    test "parses an update carrying attribute_ops alone" do
      entry = update(Module10, nil, attribute_ops: %{"count" => %{"increment" => -1}})

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write.new_data == %{}
      assert write.attribute_ops == %{count: {:increment, -1}}
    end

    test "reads an update's previous targets and leaves them out of the write" do
      entry = update(Module3, %{"b_id" => nil, "c_id" => @target_id})

      with_old_data = Map.put(entry, "old_data", %{"b_id" => @user_id, "c_id" => nil})

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([with_old_data]))

      assert {:ok, %Envelope{writes: [^write]}} = parse(raw([entry]))
    end

    test "reads missing previous targets as none" do
      for old_data <- [nil, %{}] do
        entry =
          Module3
          |> update(%{"c_id" => @target_id})
          |> Map.put("old_data", old_data)

        assert {:ok, %Envelope{writes: [%Write{new_data: %{c_id: @target_id}}]}} =
                 parse(raw([entry]))
      end
    end

    test "parses an added edge into a write" do
      entry = edge("add_relationship", Module16, "secrets")

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write == %Write{
               base_revisions: %{},
               entity_id: @id,
               entity_type: Module16,
               new_data: %{},
               op: :add_relationship,
               relationship: :secrets,
               stamp: 5,
               target_id: @target_id
             }
    end

    test "parses a deleted edge into a write" do
      entry = edge("delete_relationship", Module16, "secrets")

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write.op == :delete_relationship
      assert write.relationship == :secrets
      assert write.stamp == 5
      assert write.target_id == @target_id
    end

    test "parses an edge from the same call as an update of the same row before it" do
      entries = [
        update(Module16, %{"name" => "x"}),
        same_call(edge("add_relationship", Module16, "secrets"))
      ]

      assert {:ok, %Envelope{writes: [update, edge]}} = parse(raw(entries))

      refute update.same_call
      assert edge.same_call
    end

    test "parses edges from the same call as a create of the same row before them" do
      entries = [
        create(Module16, %{}),
        same_call(edge("add_relationship", Module16, "secrets")),
        same_call(edge("delete_relationship", Module16, "secrets", target_id: @id))
      ]

      assert {:ok, %Envelope{writes: [create, added, deleted]}} = parse(raw(entries))

      refute create.same_call
      assert added.same_call
      assert deleted.same_call
    end

    test "parses an edge from the same call as an edge of the same row before it" do
      entries = [
        edge("add_relationship", Module16, "secrets"),
        same_call(edge("delete_relationship", Module16, "secrets", target_id: @id))
      ]

      assert {:ok, %Envelope{writes: [_first, second]}} = parse(raw(entries))

      assert second.same_call
    end

    test "reads an absent or null same_call as a write of its own call" do
      unmarked = edge("delete_relationship", Module16, "secrets")

      entries = [
        update(Module16, %{"name" => "x"}),
        edge("add_relationship", Module16, "secrets"),
        Map.put(unmarked, "same_call", nil)
      ]

      assert {:ok, %Envelope{writes: writes}} = parse(raw(entries))

      assert Enum.map(writes, & &1.same_call) == [false, false, false]
    end

    test "refuses a same_call write anywhere but on an edge joining a create, update or edge of its row" do
      update = update(Module16, %{"name" => "x"})
      edge = edge("add_relationship", Module16, "secrets")
      created = create(Module16, %{})
      deleted = delete(Module16)
      not_an_edge = "same_call joins only an edge to the write before it"

      no_row_write =
        "same_call joins a write to a create, update or edge of the same row before it"

      cases = [
        {[update, Map.put(edge, "same_call", "yes")], "same_call must be true when given"},
        {[update, Map.put(edge, "same_call", false)], "same_call must be true when given"},
        {[update, same_call(update)], not_an_edge},
        {[update, same_call(created)], not_an_edge},
        {[update, same_call(deleted)], not_an_edge},
        {[update, same_call(cancel(JobModule1))], not_an_edge},
        {[same_call(edge)], no_row_write},
        {[create(Module16, %{}, id: @target_id), same_call(edge)], no_row_write},
        {[deleted, same_call(edge)], no_row_write},
        {[cancel(JobModule1), same_call(edge)], no_row_write},
        {[update(Module16, %{"name" => "x"}, id: @target_id), same_call(edge)], no_row_write},
        {[update(Module2, %{"c" => "x"}), same_call(edge)], no_row_write}
      ]

      for {entries, message} <- cases do
        index = length(entries) - 1

        assert parse(raw(entries)) == {:error, "write #{index}: #{message}"}
      end
    end

    test "parses every write of a batch, in the order they were sent" do
      entries = [
        create(Module2, %{"c" => "first"}),
        create(Module2, %{"c" => "second"}, id: @target_id)
      ]

      assert {:ok, %Envelope{writes: writes}} = parse(raw(entries))

      assert Enum.map(writes, & &1.new_data) == [%{c: "first"}, %{c: "second"}]
    end

    test "decodes a value by the field's declared type" do
      entry = create(Module4, %{"a" => "2026-07-19", "c" => "y", "d" => 1.5})

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write.new_data == %{a: ~D[2026-07-19], c: :y, d: 1.5}
    end

    # The browser spells a year past 9999 as Date.to_iso8601/1 does, with all its digits.
    test "decodes a date of a year past 9999" do
      entry = create(Module4, %{"a" => "20250-07-19", "c" => "y", "d" => 1.5})

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write.new_data.a == Date.new!(20_250, 7, 19)
    end

    test "reads a to-one reference through its id field" do
      entry = create(Module3, %{"c_id" => @target_id})

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write.new_data == %{c_id: @target_id}
    end

    test "parses a write with no claim" do
      entry =
        Module2
        |> create(%{"c" => "x"})
        |> Map.delete("claim")

      assert {:ok, %Envelope{writes: [%Write{op: :create}]}} = parse(raw([entry]))
    end

    test "accepts a create of a role grant" do
      grant_id = RoleGrant.derive_id(@user_id, PolicyModule2, @target_id, :member)
      entry = create(RoleGrant, grant_data(), id: grant_id)

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write == %Write{
               base_revisions: %{},
               entity_id: grant_id,
               entity_type: RoleGrant,
               new_data: %{
                 granted_by_id: @granter_id,
                 entity_id: @target_id,
                 entity_type: PolicyModule2,
                 role: :member,
                 user_id: @user_id
               },
               op: :create,
               relationship: nil,
               stamp: 5,
               target_id: nil
             }
    end

    # A revocation carries the grant it revokes, as the browser sends it: the identity columns
    # and nothing else, under the id they derive.
    test "accepts a delete of a role grant carrying the grant it revokes" do
      grant_id = RoleGrant.derive_id(@user_id, PolicyModule2, @target_id, :member)
      old_data = Map.delete(grant_data(), "granted_by_id")
      entry = delete(RoleGrant, base_revisions: %{"role" => 3}, old_data: old_data, id: grant_id)

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write == %Write{
               base_revisions: %{role: 3},
               entity_id: grant_id,
               entity_type: RoleGrant,
               old_data: %{
                 entity_id: @target_id,
                 entity_type: PolicyModule2,
                 role: :member,
                 user_id: @user_id
               },
               op: :delete,
               relationship: nil,
               stamp: 5,
               target_id: nil
             }
    end

    # The gate is asked about the grant the delete states, so a delete stating none has nothing
    # to be gated on - an id alone, which anyone can derive, is not a revocation.
    test "refuses a delete of a role grant carrying no grant" do
      grant_id = RoleGrant.derive_id(@user_id, PolicyModule2, @target_id, :member)
      entry = delete(RoleGrant, id: grant_id)

      assert parse(raw([entry])) ==
               {:error, "write 0: a role grant is revoked by the grant it states"}
    end

    test "refuses a delete of a role grant carrying its grant as new values" do
      grant_id = RoleGrant.derive_id(@user_id, PolicyModule2, @target_id, :member)
      grant = Map.delete(grant_data(), "granted_by_id")

      for old_data <- [nil, grant] do
        entry =
          RoleGrant
          |> delete(id: grant_id, old_data: old_data)
          |> Map.put("new_data", grant)

        assert parse(raw([entry])) == {:error, "write 0: a delete carries no new_data"}
      end
    end

    # What binds the grant the gate is asked about to the row the delete takes: a client cannot
    # state one grant and delete another.
    test "refuses a delete of a role grant whose id is not derived from it" do
      old_data = Map.delete(grant_data(), "granted_by_id")
      entry = delete(RoleGrant, old_data: old_data, id: @id)

      assert parse(raw([entry])) ==
               {:error, "write 0: a role grant's id is derived from the grant it names"}
    end

    test "refuses a batch with no batch id" do
      batch =
        []
        |> raw()
        |> Map.delete("batch_id")

      assert parse(batch) == {:error, "batch_id must be an entity id"}
    end

    test "refuses a batch id that is not an entity id" do
      for value <- [nil, 1, "", "nope", @batch_id <> "0", "zzzzzzzzzzzzzzzzzzzzzz"] do
        assert parse(%{raw([]) | "batch_id" => value}) ==
                 {:error, "batch_id must be an entity id"}
      end
    end

    test "parses a batch without a copy into an envelope without one" do
      assert {:ok, %Envelope{copy: nil}} = parse(raw([]))
    end

    test "keeps the copy as sent" do
      for value <- ["", "not a cursor", "c1.abc"] do
        batch =
          []
          |> raw()
          |> Map.put("copy", value)

        assert {:ok, %Envelope{copy: ^value}} = parse(batch)
      end
    end

    test "refuses a copy that is not a string" do
      for value <- [1, true, %{}, []] do
        batch =
          []
          |> raw()
          |> Map.put("copy", value)

        assert parse(batch) == {:error, "copy must be a string"}
      end
    end

    test "parses a batch without answered_through into an envelope without it" do
      assert {:ok, %Envelope{answered_through: nil}} = parse(raw([]))
    end

    test "parses a null answered_through as none" do
      batch =
        []
        |> raw()
        |> Map.put("answered_through", nil)

      assert {:ok, %Envelope{answered_through: nil}} = parse(batch)
    end

    test "keeps answered_through" do
      for value <- [0, 7, 9_223_372_036_854_775_807] do
        batch =
          []
          |> raw()
          |> Map.put("answered_through", value)

        assert {:ok, %Envelope{answered_through: ^value}} = parse(batch)
      end
    end

    test "refuses an answered_through that is not a non-negative integer within the bigint range" do
      for value <- [-1, 1.0, "1", 9_223_372_036_854_775_808] do
        batch =
          []
          |> raw()
          |> Map.put("answered_through", value)

        assert parse(batch) == {:error, "answered_through must be a non-negative integer"}
      end
    end

    test "refuses an instance id that is not a string" do
      assert parse(%{raw([]) | "instance_id" => 1}) == {:error, "instance_id must be a string"}
    end

    test "refuses a replica id that is not a lowercase UUID" do
      for value <- @malformed_replica_ids do
        assert parse(%{raw([]) | "replica_id" => value}) ==
                 {:error, "replica_id must be a lowercase UUID"}
      end
    end

    test "refuses a sequence number that is not a non-negative integer" do
      assert parse(%{raw([]) | "seq" => -1}) == {:error, "seq must be a non-negative integer"}
      assert parse(%{raw([]) | "seq" => "1"}) == {:error, "seq must be a non-negative integer"}
    end

    test "takes a sequence number up to the largest bigint" do
      assert {:ok, %Envelope{seq: @max_seq}} = parse(%{raw([]) | "seq" => @max_seq})

      assert parse(%{raw([]) | "seq" => @max_seq + 1}) ==
               {:error, "seq must be at most 9223372036854775807"}
    end

    test "refuses a data model digest that is not 32 lowercase hex characters" do
      for value <- @malformed_digests do
        assert parse(%{raw([]) | "data_model_digest" => value}) ==
                 {:error, "data_model_digest must be 32 lowercase hex characters"}
      end
    end

    test "refuses writes that are not a list" do
      assert parse(%{raw([]) | "writes" => "nope"}) == {:error, "writes must be a list"}
    end

    test "refuses a write that is not an object" do
      assert parse(raw(["nope"])) == {:error, "write 0: a write must be an object"}
    end

    test "refuses an op this build does not have" do
      entry = %{create(Module2, %{"c" => "x"}) | "op" => "nope"}

      assert parse(raw([entry])) ==
               {:error,
                "write 0: op must be one of create, update, delete, cancel, add_relationship, " <>
                  "delete_relationship"}
    end

    test "names the write a refusal came from" do
      entries = [
        create(Module2, %{"c" => "x"}),
        %{create(Module2, %{"c" => "x"}) | "op" => "nope"}
      ]

      assert {:error, "write 1: op must be one of" <> _rest} = parse(raw(entries))
    end

    test "refuses an entity type that is not a string" do
      entry = %{create(Module2, %{"c" => "x"}) | "entity_type" => 1}

      assert parse(raw([entry])) == {:error, "write 0: entity_type must be a string"}
    end

    test "refuses an entity type this build does not have" do
      entry = %{create(Module2, %{"c" => "x"}) | "entity_type" => "MyApp.NoSuchTypeInThisBuild"}

      assert parse(raw([entry])) ==
               {:error,
                ~s(write 0: entity_type "MyApp.NoSuchTypeInThisBuild" is not an entity type of this build)}
    end

    test "refuses an entity type naming something this build has but does not store" do
      entry = %{create(Module2, %{"c" => "x"}) | "entity_type" => "Hologram.WriteBatch.Envelope"}

      assert parse(raw([entry])) ==
               {:error,
                ~s(write 0: entity_type "Hologram.WriteBatch.Envelope" is not an entity type of this build)}
    end

    # A browser can queue one, and a bad request would hold its queue for good.
    test "answers an id that is text but no entity id as a refused value" do
      entry = create(Module2, %{"c" => "x"}, id: "nope")

      assert {:refused, %Envelope{writes: []}, 0, %{id: [{:type, :id}]}} = parse(raw([entry]))
    end

    test "refuses an id that isn't text as a bad request" do
      for id <- [nil, 7] do
        entry = create(Module2, %{"c" => "x"}, id: id)

        assert parse(raw([entry])) == {:error, "write 0: entity_id must be an entity id"}
      end
    end

    test "refuses new_data that is not an object" do
      entry = %{create(Module2, %{"c" => "x"}) | "new_data" => ["c", "x"]}

      assert parse(raw([entry])) == {:error, "write 0: new_data must be an object"}
    end

    test "refuses a field the entity type does not declare" do
      entry = create(Module2, %{"nope" => 1})

      assert parse(raw([entry])) ==
               {:error,
                ~s[write 0: "nope" is not a field of Hologram.Test.Fixtures.Entity.Module2 a client can write]}
    end

    test "refuses a server-only attribute as a field" do
      entry = create(Module15, %{"token" => "t"})

      assert parse(raw([entry])) ==
               {:error,
                ~s[write 0: "token" is not a field of Hologram.Test.Fixtures.Entity.Module15 a client can write]}
    end

    test "parses a job's own attribute into a create" do
      entry = create(JobModule3, %{"outcome" => "ok"})

      assert {:ok, %Envelope{writes: [write]}} = parse(raw([entry]))

      assert write == %Write{
               base_revisions: %{},
               entity_id: @id,
               entity_type: JobModule3,
               new_data: %{outcome: :ok},
               op: :create,
               relationship: nil,
               stamp: 5,
               target_id: nil
             }
    end

    test "refuses a job's status as a field" do
      entry = create(JobModule1, %{"status" => "done"})

      assert parse(raw([entry])) ==
               {:error,
                ~s[write 0: "status" is not a field of Hologram.Test.Fixtures.Job.Module1 a client can write]}
    end

    test "refuses a job's actor as a field" do
      entry = create(JobModule1, %{"actor_id" => @id})

      assert parse(raw([entry])) ==
               {:error,
                ~s[write 0: "actor_id" is not a field of Hologram.Test.Fixtures.Job.Module1 a client can write]}
    end

    test "refuses a job's attempt count as a field" do
      entry = create(JobModule1, %{"attempt" => 0})

      assert parse(raw([entry])) ==
               {:error,
                ~s[write 0: "attempt" is not a field of Hologram.Test.Fixtures.Job.Module1 a client can write]}
    end

    test "refuses an increment on a job's attempt count" do
      entry = update(JobModule1, nil, attribute_ops: %{"attempt" => %{"increment" => -1}})

      assert {:error, message} = parse(raw([entry]))
      assert message =~ ~s("attempt")
    end

    test "refuses a job's due time as a field" do
      entry = create(JobModule1, %{"scheduled_at" => "2000-01-01T00:00:00Z"})

      assert parse(raw([entry])) ==
               {:error,
                ~s[write 0: "scheduled_at" is not a field of Hologram.Test.Fixtures.Job.Module1 a client can write]}
    end

    test "refuses what a job records of its run as a field" do
      for {field, value} <- [
            {"ended_at", "2000-01-01T00:00:00Z"},
            {"node", "app@host"},
            {"started_at", "2000-01-01T00:00:00Z"}
          ],
          entry <- [
            create(JobModule1, %{field => value}),
            update(JobModule1, %{field => value})
          ] do
        assert parse(raw([entry])) ==
                 {:error,
                  ~s[write 0: "#{field}" is not a field of Hologram.Test.Fixtures.Job.Module1 a client can write]}
      end
    end

    test "refuses a job's actor as a field, by its relationship name and by its reference" do
      for field <- ["actor", "actor_id"] do
        for entry <- [
              create(JobModule1, %{field => nil}),
              create(JobModule1, %{field => @id}),
              update(JobModule1, %{field => nil})
            ] do
          assert parse(raw([entry])) ==
                   {:error,
                    ~s[write 0: "#{field}" is not a field of Hologram.Test.Fixtures.Job.Module1 a client can write]}
        end
      end
    end

    test "refuses a job's actor kind as a field" do
      entry = create(JobModule1, %{"actor_kind" => "server"})

      assert parse(raw([entry])) ==
               {:error,
                ~s[write 0: "actor_kind" is not a field of Hologram.Test.Fixtures.Job.Module1 a client can write]}
    end

    test "refuses a job's error as a field" do
      entry = create(JobModule1, %{"error" => "boom"})

      assert parse(raw([entry])) ==
               {:error,
                ~s[write 0: "error" is not a field of Hologram.Test.Fixtures.Job.Module1 a client can write]}
    end

    test "refuses a value that is not the field's spelling" do
      assert parse(raw([create(Module2, %{"b" => "2"})])) ==
               {:error, ~s(write 0: "b" is not a valid integer)}

      assert parse(raw([create(Module4, %{"c" => "no_such_enum_label_in_this_build"})])) ==
               {:error, ~s(write 0: "c" is not a valid enum value)}

      assert parse(raw([create(Module3, %{"c_id" => 1})])) ==
               {:error, ~s(write 0: "c_id" is not a valid entity id)}
    end

    # A browser could queue one of these before its own validator refused it, and a bad request
    # would hold its queue for good.
    test "answers a date or datetime it can't read as a refused value of the write" do
      for {name, field, type, value} <- [
            {"a", :a, :date, "-10000-01-01"},
            {"a", :a, :date, "6000000-01-01"},
            {"a", :a, :date, "NaN-NaN-NaN"},
            {"b", :b, :datetime, "10000-01-01T00:00:00.000000Z"},
            {"b", :b, :datetime, "-10000-01-01T00:00:00.000000Z"},
            {"b", :b, :datetime, "0NaN-NaN-NaNTNaN:NaN:NaN.000000Z"}
          ] do
        writes = [create(Module2, %{"b" => 1}), create(Module4, %{name => value})]

        assert {:refused, %Envelope{seq: 1, writes: []}, 1, violations} = parse(raw(writes))
        assert violations == %{field => [{:type, type}]}
      end
    end

    test "answers an update's date it can't read as a refused value too" do
      assert {:refused, %Envelope{}, 0, %{a: [{:type, :date}]}} =
               parse(raw([update(Module4, %{"a" => "-10000-01-01"})]))
    end

    test "keeps the envelope's identity beside a refused value" do
      entries = [create(Module4, %{"a" => "-10000-01-01"})]
      batch = raw(entries)

      assert {:refused, envelope, 0, _violations} = parse(batch)

      assert %Envelope{
               batch_id: batch_id,
               data_model_digest: data_model_digest,
               instance_id: instance_id,
               replica_id: replica_id,
               seq: seq
             } = envelope

      assert {batch_id, instance_id, data_model_digest, replica_id, seq} ==
               {batch["batch_id"], batch["instance_id"], batch["data_model_digest"],
                batch["replica_id"], batch["seq"]}
    end

    test "still answers a date or datetime that isn't text as a bad request" do
      assert parse(raw([create(Module4, %{"a" => 20_260_101})])) ==
               {:error, ~s(write 0: "a" is not a valid date)}

      assert parse(raw([create(Module4, %{"b" => true})])) ==
               {:error, ~s(write 0: "b" is not a valid datetime)}
    end

    test "reads an integer past what a number holds exactly from its text" do
      assert {:ok, %Envelope{writes: [write]}} =
               parse(raw([create(Module2, %{"b" => "9007199254740993"})]))

      assert write.new_data.b == 9_007_199_254_740_993
    end

    test "refuses an integer past what a number holds exactly, spelled as a number" do
      assert parse(raw([create(Module2, %{"b" => 9_007_199_254_740_992})])) ==
               {:error, ~s(write 0: "b" is not a valid integer)}
    end

    test "refuses an integer a number holds exactly, spelled as text" do
      assert parse(raw([create(Module2, %{"b" => "5"})])) ==
               {:error, ~s(write 0: "b" is not a valid integer)}
    end

    # Membership in the declared values is Entity.validate's to judge, not this layer's: a label
    # naming an atom the build has decodes here and is refused at the write as a value violation,
    # which is what puts it on a form field rather than in a bad request.
    test "reads an enum label outside the declared values as the value it names" do
      assert {:ok, %Envelope{writes: [write]}} = parse(raw([create(Module4, %{"c" => "z"})]))

      assert write.new_data == %{c: :z}
    end

    test "refuses an update changing nothing" do
      assert parse(raw([update(Module2, %{})])) ==
               {:error, "write 0: an update must change at least one field"}

      assert parse(raw([update(Module2, %{}, attribute_ops: %{})])) ==
               {:error, "write 0: an update must change at least one field"}

      assert parse(raw([update(Module2, nil)])) ==
               {:error, "write 0: an update must change at least one field"}
    end

    test "refuses attribute_ops that are not an object" do
      assert parse(raw([update(Module10, nil, attribute_ops: [1])])) ==
               {:error, "write 0: attribute_ops must be an object"}
    end

    test "refuses an attribute operation that isn't one increment" do
      expected_msg =
        ~s[write 0: attribute_ops."count" must be an object with one operation, increment]

      ops = [
        # an unknown operation
        %{"multiply" => 2},
        # no operation
        %{},
        # two operations
        %{"increment" => 1, "multiply" => 2},
        # a bare number
        1,
        nil
      ]

      for op <- ops do
        assert parse(raw([update(Module10, nil, attribute_ops: %{"count" => op})])) ==
                 {:error, expected_msg}
      end
    end

    # Module2's :c is required and a string - the one shape that separates "not an integer" from
    # "optional", since every non-integer attribute Module10 declares is optional as well.
    test "refuses an increment naming a field that is not an integer attribute" do
      expected_msg =
        ~s[write 0: "c" is not a counter of Hologram.Test.Fixtures.Entity.Module2 a client can move - a counter is a required integer attribute]

      assert parse(raw([update(Module2, nil, attribute_ops: %{"c" => %{"increment" => 1}})])) ==
               {:error, expected_msg}
    end

    test "refuses an increment naming an optional integer attribute" do
      expected_msg =
        ~s[write 0: "priority" is not a counter of Hologram.Test.Fixtures.Entity.Module10 a client can move - a counter is a required integer attribute]

      assert parse(
               raw([update(Module10, nil, attribute_ops: %{"priority" => %{"increment" => 1}})])
             ) ==
               {:error, expected_msg}
    end

    # The counters a client may move are the settable fields narrowed to required integers, and the
    # settable fields already withhold the server-only names - so this holds by composition, and
    # this test is what keeps it holding when either half is rewritten.
    test "refuses an increment naming a server-only counter" do
      expected_msg =
        ~s[write 0: "balance" is not a counter of Hologram.Test.Fixtures.Entity.Module21 a client can move - a counter is a required integer attribute]

      assert parse(
               raw([update(Module21, nil, attribute_ops: %{"balance" => %{"increment" => 1}})])
             ) ==
               {:error, expected_msg}
    end

    test "refuses an increment by anything but a non-zero integer" do
      assert parse(raw([update(Module10, nil, attribute_ops: %{"count" => %{"increment" => 0}})])) ==
               {:error, ~s[write 0: attribute_ops."count" must increment by a non-zero integer]}

      assert parse(
               raw([update(Module10, nil, attribute_ops: %{"count" => %{"increment" => "1"}})])
             ) ==
               {:error, ~s[write 0: attribute_ops."count" must increment by a non-zero integer]}

      assert parse(
               raw([update(Module10, nil, attribute_ops: %{"count" => %{"increment" => nil}})])
             ) ==
               {:error, ~s[write 0: attribute_ops."count" must increment by a non-zero integer]}
    end

    test "refuses an increment out of range for an integer attribute" do
      expected_msg = ~s[write 0: attribute_ops."count" is out of range for an integer attribute]

      assert parse(
               raw([
                 update(Module10, nil,
                   attribute_ops: %{"count" => %{"increment" => "9223372036854775808"}}
                 )
               ])
             ) ==
               {:error, expected_msg}

      assert parse(
               raw([
                 update(Module10, nil,
                   attribute_ops: %{"count" => %{"increment" => "-9223372036854775809"}}
                 )
               ])
             ) ==
               {:error, expected_msg}
    end

    test "refuses an increment past what a number holds exactly, spelled as a number" do
      assert parse(
               raw([
                 update(Module10, nil,
                   attribute_ops: %{"count" => %{"increment" => 9_007_199_254_740_992}}
                 )
               ])
             ) ==
               {:error, ~s[write 0: attribute_ops."count" must increment by a non-zero integer]}
    end

    test "refuses an increment a number holds exactly, spelled as text" do
      assert parse(
               raw([update(Module10, nil, attribute_ops: %{"count" => %{"increment" => "5"}})])
             ) ==
               {:error, ~s[write 0: attribute_ops."count" must increment by a non-zero integer]}
    end

    test "admits an increment past what a number holds exactly, spelled as text" do
      assert {:ok, %Envelope{writes: [write]}} =
               parse(
                 raw([
                   update(Module10, nil,
                     attribute_ops: %{"count" => %{"increment" => "9007199254740993"}}
                   )
                 ])
               )

      assert write.attribute_ops == %{count: {:increment, 9_007_199_254_740_993}}
    end

    test "admits an increment at the edge of an integer attribute's range" do
      assert {:ok, %Envelope{writes: [write]}} =
               parse(
                 raw([
                   update(Module10, nil,
                     attribute_ops: %{"count" => %{"increment" => "-9223372036854775808"}}
                   )
                 ])
               )

      assert write.attribute_ops == %{count: {:increment, -9_223_372_036_854_775_808}}
    end

    test "refuses a field both set and moved by one write" do
      entry = update(Module10, %{"count" => 7}, attribute_ops: %{"count" => %{"increment" => 1}})

      assert parse(raw([entry])) ==
               {:error, ~s[write 0: "count" is both set and moved by one write]}
    end

    test "refuses attribute_ops on a create" do
      entry =
        Module10
        |> create(%{"count" => 5})
        |> Map.put("attribute_ops", %{"count" => %{"increment" => 1}})

      assert parse(raw([entry])) == {:error, "write 0: only an update carries attribute_ops"}
    end

    test "refuses attribute_ops on a delete" do
      entry =
        Module10
        |> delete()
        |> Map.put("attribute_ops", %{"count" => %{"increment" => 1}})

      assert parse(raw([entry])) == {:error, "write 0: only an update carries attribute_ops"}
    end

    test "refuses attribute_ops on an edge" do
      entry =
        "add_relationship"
        |> edge(Module16, "secrets")
        |> Map.put("attribute_ops", %{"count" => %{"increment" => 1}})

      assert parse(raw([entry])) == {:error, "write 0: only an update carries attribute_ops"}
    end

    test "refuses previous targets that are not an object" do
      entry =
        Module3
        |> update(%{"c_id" => @target_id})
        |> Map.put("old_data", [@target_id])

      assert parse(raw([entry])) == {:error, "write 0: old_data must be an object"}
    end

    test "refuses the previous target of a reference the update doesn't set" do
      entry =
        Module3
        |> update(%{"c_id" => @target_id})
        |> Map.put("old_data", %{"b_id" => @target_id})

      assert parse(raw([entry])) ==
               {:error, ~s[write 0: old_data."b_id" is not a to-one reference the update sets]}
    end

    test "refuses the previous target of a field that is no to-one reference" do
      attribute_entry =
        Module2
        |> update(%{"c" => "x"})
        |> Map.put("old_data", %{"c" => @target_id})

      assert parse(raw([attribute_entry])) ==
               {:error, ~s[write 0: old_data."c" is not a to-one reference the update sets]}

      to_many_entry =
        Module3
        |> update(%{"c_id" => @target_id})
        |> Map.put("old_data", %{"a" => @target_id})

      assert parse(raw([to_many_entry])) ==
               {:error, ~s[write 0: old_data."a" is not a to-one reference the update sets]}
    end

    test "refuses a previous target that isn't text or null" do
      entry =
        Module3
        |> update(%{"c_id" => @target_id})
        |> Map.put("old_data", %{"c_id" => 7})

      assert parse(raw([entry])) ==
               {:error, ~s[write 0: old_data."c_id" must be an entity id or null]}
    end

    test "answers a previous target that is text but no entity id as a refused value" do
      entry =
        Module3
        |> update(%{"c_id" => @target_id})
        |> Map.put("old_data", %{"c_id" => "nope"})

      assert {:refused, %Envelope{writes: []}, 0, %{c_id: [{:type, :id}]}} = parse(raw([entry]))
    end

    test "refuses previous targets on a create" do
      entry =
        Module3
        |> create(%{"c_id" => @target_id})
        |> Map.put("old_data", %{"c_id" => nil})

      assert parse(raw([entry])) ==
               {:error, "write 0: only an update or a revocation carries old_data"}
    end

    test "refuses old values on a delete of a row that is no role grant" do
      entry =
        Module3
        |> delete()
        |> Map.put("old_data", %{"c_id" => @target_id})

      assert parse(raw([entry])) ==
               {:error, "write 0: only an update or a revocation carries old_data"}
    end

    test "refuses previous targets on an edge" do
      entry =
        "add_relationship"
        |> edge(Module16, "secrets")
        |> Map.put("old_data", %{"c_id" => @target_id})

      assert parse(raw([entry])) ==
               {:error, "write 0: only an update or a revocation carries old_data"}
    end

    test "refuses a delete carrying new values" do
      entry =
        Module2
        |> delete()
        |> Map.put("new_data", %{"c" => "x"})

      assert parse(raw([entry])) == {:error, "write 0: a delete carries no new_data"}
    end

    test "refuses base_revisions that are not an object" do
      entry = update(Module2, %{"c" => "x"}, base_revisions: [3])

      assert parse(raw([entry])) == {:error, "write 0: base_revisions must be an object"}
    end

    test "refuses base_revisions naming a field a client cannot write" do
      entry = update(Module2, %{"c" => "x"}, base_revisions: %{"nope" => 3})

      assert parse(raw([entry])) ==
               {:error,
                ~s[write 0: "nope" is not a field of Hologram.Test.Fixtures.Entity.Module2 a client can write]}
    end

    test "refuses a revision in base_revisions that is not a positive integer" do
      assert parse(raw([update(Module2, %{"c" => "x"}, base_revisions: %{"c" => 0})])) ==
               {:error, ~s(write 0: base_revisions."c" must be a positive integer)}

      assert parse(raw([update(Module2, %{"c" => "x"}, base_revisions: %{"c" => "3"})])) ==
               {:error, ~s(write 0: base_revisions."c" must be a positive integer)}
    end

    test "refuses a relationship that is not a string" do
      entry = %{edge("add_relationship", Module16, "secrets") | "relationship" => 1}

      assert parse(raw([entry])) == {:error, "write 0: relationship must be a string"}
    end

    test "refuses a relationship the entity type does not declare" do
      entry = edge("add_relationship", Module16, "nope")

      assert parse(raw([entry])) ==
               {:error,
                ~s[write 0: "nope" is not a to-many relationship of Hologram.Test.Fixtures.Entity.Module16]}
    end

    test "refuses a to-one relationship as an edge" do
      entry = edge("add_relationship", Module3, "c")

      assert parse(raw([entry])) ==
               {:error,
                ~s[write 0: "c" is not a to-many relationship of Hologram.Test.Fixtures.Entity.Module3]}
    end

    # A browser can queue one, and a bad request would hold its queue for good.
    test "answers a target id that is text but no entity id as a refused value" do
      entry = edge("add_relationship", Module16, "secrets", target_id: "nope")

      assert {:refused, %Envelope{writes: []}, 0, %{secrets: [{:type, :id}]}} =
               parse(raw([entry]))
    end

    test "names the write a call starts at when a later edge of it holds a bad target" do
      other = create(Module2, %{"c" => "x"})
      lead = edge("add_relationship", Module16, "secrets")
      good = same_call(edge("add_relationship", Module16, "secrets"))
      bad = same_call(edge("add_relationship", Module16, "secrets", target_id: "nope"))

      assert {:refused, %Envelope{}, 1, %{secrets: [{:type, :id}]}} =
               parse(raw([other, lead, good, bad]))
    end

    test "counts back only through the call the bad edge belongs to" do
      lead = edge("add_relationship", Module16, "secrets")
      follower = same_call(edge("add_relationship", Module16, "secrets"))
      bad = same_call(edge("add_relationship", Module16, "secrets", target_id: "nope"))

      assert {:refused, %Envelope{}, 2, _violations} = parse(raw([lead, follower, lead, bad]))
    end

    test "names the write itself when a bad edge marked same_call has nothing before it" do
      bad = same_call(edge("add_relationship", Module16, "secrets", target_id: "nope"))

      assert {:refused, %Envelope{}, 0, _violations} = parse(raw([bad]))
    end

    test "refuses a target id that isn't text as a bad request" do
      entry = edge("add_relationship", Module16, "secrets", target_id: 7)

      assert parse(raw([entry])) == {:error, "write 0: target_id must be an entity id"}
    end

    test "refuses an edge without a stamp" do
      for op <- ["add_relationship", "delete_relationship"] do
        entry =
          op
          |> edge(Module16, "secrets")
          |> Map.delete("stamp")

        assert parse(raw([entry])) == {:error, "write 0: stamp must be a positive integer"}
      end
    end

    test "refuses an edge with a stamp that is not a positive integer" do
      for op <- ["add_relationship", "delete_relationship"], stamp <- [nil, 0, -5, 5.0, "5"] do
        entry = edge(op, Module16, "secrets", stamp: stamp)

        assert parse(raw([entry])) == {:error, "write 0: stamp must be a positive integer"}
      end
    end

    # The whole point of parsing here: a value the model cannot hold is answered as a bad envelope
    # rather than raised out of the applier, which the endpoint would turn into a 500.
    test "refuses an integer too large for the float attribute it names" do
      too_large =
        "9"
        |> String.duplicate(400)
        |> String.to_integer()

      assert parse(raw([create(Module4, %{"d" => too_large})])) ==
               {:error, ~s(write 0: "d" is not a valid float)}
    end

    # The server judges a write by what it does, so a claim could only ask for more: one naming
    # the operation a reader holds would let them delete the row (#1633). Refused whatever it
    # names, on every kind of write.
    test "refuses a write carrying a claim" do
      claims = [
        ["authorize", "read"],
        ["authorize", "update"],
        ["authorize", "publish"],
        "trust",
        ["nope"],
        false,
        "",
        %{}
      ]

      entries = [
        create(PolicyModule2, %{"public" => true}),
        update(PolicyModule2, %{"public" => true}),
        delete(PolicyModule2),
        cancel(JobModule1),
        edge("add_relationship", Module16, "secrets"),
        edge("delete_relationship", Module16, "secrets"),
        create(RoleGrant, grant_data()),
        delete(RoleGrant, old_data: grant_data())
      ]

      for claim <- claims, entry <- entries do
        assert parse(raw([Map.put(entry, "claim", claim)])) ==
                 {:error,
                  "write 0: a write claims nothing - the server judges it by what it does"}
      end
    end

    test "refuses a stamp that is not a positive integer" do
      assert parse(raw([create(Module2, %{"c" => "x"}, stamp: 0)])) ==
               {:error, "write 0: stamp must be a positive integer"}

      assert parse(raw([create(Module2, %{"c" => "x"}, stamp: nil)])) ==
               {:error, "write 0: stamp must be a positive integer"}
    end

    test "refuses an update of a role grant" do
      entry = update(RoleGrant, grant_data(), base_revisions: %{"role" => 3})

      assert parse(raw([entry])) ==
               {:error, "write 0: a role grant is created or deleted whole"}
    end

    # The store declares no to-many relationship, so an edge naming it is refused one step earlier
    # than the grant guard - by the relationship it has to name and cannot. The guard stands behind
    # that rather than instead of it, for a store that ever gains one.
    test "refuses an edge on a role grant" do
      entry = edge("add_relationship", RoleGrant, "user")

      assert parse(raw([entry])) ==
               {:error,
                ~s(write 0: "user" is not a to-many relationship of Hologram.Auth.RoleGrant)}
    end

    test "refuses a role grant naming a role its resource type does not declare" do
      entry = create(RoleGrant, grant_data(%{"role" => "owner"}))

      assert parse(raw([entry])) ==
               {:error,
                "write 0: role :owner is not declared on Hologram.Test.Fixtures.Policy.Module2"}
    end

    test "refuses a role grant naming a resource type this build does not store" do
      entry = create(RoleGrant, grant_data(%{"entity_type" => "map"}))

      assert parse(raw([entry])) ==
               {:error, ~s(write 0: entity_type "map" is not an entity type of this build)}
    end

    test "refuses a role grant naming no user" do
      grant_id = RoleGrant.derive_id(nil, PolicyModule2, @target_id, :member)
      new_data = Map.delete(grant_data(), "user_id")
      entry = create(RoleGrant, new_data, id: grant_id)

      assert parse(raw([entry])) ==
               {:error, "write 0: a role grant names the user it is granted to"}
    end

    # The id derives for this shape too, and nothing downstream can resolve a nil type - so the
    # parser is the one place that can say no.
    test "refuses a role grant naming an entity id but no entity type" do
      grant_id = RoleGrant.derive_id(@user_id, nil, @target_id, :member)
      entry = create(RoleGrant, grant_data(%{"entity_type" => nil}), id: grant_id)

      assert parse(raw([entry])) ==
               {:error, "write 0: a role grant naming an entity id names its entity type too"}
    end

    # The same shape with the type left out rather than sent as nil - a key a pattern on the data
    # would not see, and the applier would raise on the same nothing.
    test "refuses a role grant naming an entity id and no entity type at all" do
      grant_id = RoleGrant.derive_id(@user_id, nil, @target_id, :member)
      new_data = Map.delete(grant_data(), "entity_type")
      entry = create(RoleGrant, new_data, id: grant_id)

      assert parse(raw([entry])) ==
               {:error, "write 0: a role grant naming an entity id names its entity type too"}
    end

    # @id is a well-formed entity id that no derivation produces - the shape a client minting
    # its own v7 for the store would send.
    test "refuses a role grant whose id is not derived from it" do
      entry = create(RoleGrant, grant_data(), id: @id)

      assert parse(raw([entry])) ==
               {:error, "write 0: a role grant's id is derived from the grant it names"}
    end

    # A grant id is derived from the ids a grant names, and an id in the 36-character form - or
    # one that isn't an id at all - derives none, so the write is refused rather than raising.
    test "refuses a role grant naming a user id that isn't an entity id" do
      for user_id <- ["0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f", "not an id!"] do
        entry = create(RoleGrant, grant_data(%{"user_id" => user_id}), id: @id)

        assert parse(raw([entry])) ==
                 {:error, "write 0: a role grant's id is derived from the grant it names"}
      end
    end

    test "refuses a role grant naming an entity id that isn't an entity id" do
      entry =
        create(RoleGrant, grant_data(%{"entity_id" => "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f"}),
          id: @id
        )

      assert parse(raw([entry])) ==
               {:error, "write 0: a role grant's id is derived from the grant it names"}
    end
  end
end
