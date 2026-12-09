defmodule Hologram.WriteBatch.WriteTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.WriteBatch.Write

  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.NotIncluded
  alias Hologram.Test.Fixtures.Entity.Module10
  alias Hologram.Test.Fixtures.Entity.Module15
  alias Hologram.Test.Fixtures.Entity.Module16
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1
  alias Hologram.Test.Fixtures.Policy.Module2, as: PolicyModule2
  alias Hologram.WriteBatch.Write

  @actor_id "02y1zRviSAYGVwSyzxs4qB"
  @granter_id "02y1zRviSAYGVwSyzxs4q9"
  @id "02y1zRviSAYGVwSyzxs4q7"
  @target_id "02y1zRviSAYGVwSyzxs4q8"
  @user_id "02y1zRviSAYGVwSyzxs4qA"

  defp grant_write do
    %Write{
      entity_id: @id,
      entity_type: RoleGrant,
      new_data: %{
        granted_by_id: @granter_id,
        entity_id: @target_id,
        entity_type: PolicyModule2,
        role: :member,
        user_id: @user_id
      },
      op: :create,
      stamp: 5
    }
  end

  defp revocation_write do
    %Write{
      base_revisions: %{role: 3},
      entity_id: @id,
      entity_type: RoleGrant,
      old_data: %{
        entity_id: @target_id,
        entity_type: PolicyModule2,
        role: :member,
        user_id: @user_id
      },
      op: :delete,
      stamp: 5
    }
  end

  describe "edge_op/1" do
    test "answers an added edge" do
      write = %Write{op: :add_relationship, relationship: :secrets, target_id: @target_id}

      assert edge_op(write) == {{:secrets, @target_id}, :add}
    end

    test "answers a deleted edge" do
      write = %Write{op: :delete_relationship, relationship: :secrets, target_id: @target_id}

      assert edge_op(write) == {{:secrets, @target_id}, :delete}
    end
  end

  describe "to_entity/1" do
    test "builds a create as a new struct with its declared defaults filled" do
      write = %Write{
        entity_id: @id,
        entity_type: Module2,
        new_data: %{c: "x"},
        op: :create,
        stamp: 5
      }

      assert to_entity(write) == %Module2{
               __meta__: %Metadata{claim: :client, stamp: 5},
               a: false,
               b: nil,
               c: "x",
               created_at: nil,
               id: @id,
               updated_at: nil
             }
    end

    test "records an update's changes as put ops on the struct and on its metadata" do
      write = %Write{
        base_revisions: %{c: 3},
        entity_id: @id,
        entity_type: Module2,
        new_data: %{c: "x"},
        op: :update,
        stamp: 5
      }

      assert to_entity(write) == %Module2{
               __meta__: %Metadata{
                 attribute_ops: %{c: {:put, "x"}},
                 claim: :client,
                 revisions: %{c: 3},
                 stamp: 5
               },
               a: false,
               b: nil,
               c: "x",
               created_at: nil,
               id: @id,
               updated_at: nil
             }
    end

    test "records an update's operations on attributes on its metadata alone" do
      write = %Write{
        attribute_ops: %{count: {:increment, 2}},
        entity_id: @id,
        entity_type: Module10,
        op: :update,
        stamp: 5
      }

      entity = to_entity(write)

      assert entity.__meta__ == %Metadata{
               attribute_ops: %{count: {:increment, 2}},
               claim: :client,
               stamp: 5
             }

      assert entity.count == nil
    end

    test "records a delete with the revisions it was based on" do
      write = %Write{
        base_revisions: %{a: 1, c: 3},
        entity_id: @id,
        entity_type: Module2,
        op: :delete,
        stamp: 5
      }

      assert to_entity(write) == %Module2{
               __meta__: %Metadata{
                 claim: :client,
                 revisions: %{a: 1, c: 3},
                 stamp: 5
               },
               a: false,
               b: nil,
               c: nil,
               created_at: nil,
               id: @id,
               updated_at: nil
             }
    end

    test "builds a cancel of nothing but the job's id" do
      write = %Write{entity_id: @id, entity_type: JobModule1, op: :cancel}

      assert to_entity(write) == struct!(JobModule1, id: @id, __meta__: %Metadata{claim: :client})
    end

    test "records an added edge and leaves its stamp off the metadata" do
      write = %Write{
        entity_id: @id,
        entity_type: Module16,
        op: :add_relationship,
        relationship: :secrets,
        stamp: 5,
        target_id: @target_id
      }

      assert to_entity(write) == %Module16{
               __meta__: %Metadata{
                 claim: :client,
                 relationship_ops: %{{:secrets, @target_id} => :add}
               },
               created_at: nil,
               id: @id,
               name: nil,
               secrets: %Hologram.Entity.NotIncluded{__meta__: %{field: :secrets}},
               updated_at: nil
             }
    end

    test "records a deleted edge and leaves its stamp off the metadata" do
      write = %Write{
        entity_id: @id,
        entity_type: Module16,
        op: :delete_relationship,
        relationship: :secrets,
        stamp: 5,
        target_id: @target_id
      }

      assert to_entity(write).__meta__ == %Metadata{
               claim: :client,
               relationship_ops: %{{:secrets, @target_id} => :delete}
             }
    end

    # A client is never the trusted tier: a server-side verb writes raw when nobody is acting,
    # and a batch instead evaluates the verb's own operation under whatever authority there is.
    test "gives every write the client claim" do
      create = %Write{
        entity_id: @id,
        entity_type: Module15,
        new_data: %{label: "x"},
        op: :create,
        stamp: 5
      }

      added_edge = %Write{
        entity_id: @id,
        entity_type: Module16,
        op: :add_relationship,
        relationship: :secrets,
        stamp: 5,
        target_id: @target_id
      }

      writes = [
        create,
        %{create | op: :update},
        %{create | op: :delete},
        %Write{entity_id: @id, entity_type: JobModule1, op: :cancel},
        added_edge,
        %{added_edge | op: :delete_relationship}
      ]

      assert Enum.map(writes, &to_entity(&1).__meta__.claim) == [
               :client,
               :client,
               :client,
               :client,
               :client,
               :client
             ]
    end

    # The write carries a granter of its own and it is overwritten: a browser says which role it
    # is handing to whom, never who is handing it.
    test "builds a role grant with the acting user as its granter" do
      entity = Context.with_actor(@actor_id, fn -> to_entity(grant_write()) end)

      assert entity == %RoleGrant{
               __meta__: %Metadata{stamp: 5},
               created_at: nil,
               granted_by: %NotIncluded{__meta__: %{field: :granted_by}},
               granted_by_id: @actor_id,
               id: @id,
               entity_id: @target_id,
               entity_type: PolicyModule2,
               role: :member,
               updated_at: nil,
               user: %NotIncluded{__meta__: %{field: :user}},
               user_id: @user_id
             }
    end

    test "leaves the granter unset with no acting user" do
      entity = Context.with_actor(nil, fn -> to_entity(grant_write()) end)

      assert entity.granted_by_id == nil
    end

    # The struct the revocation gate is asked about: the grant the write states, under the write's
    # id, with the revisions it was based on - a granter is nothing a revocation says.
    test "builds a role grant from the grant a revocation carries" do
      entity = Context.with_actor(@actor_id, fn -> to_entity(revocation_write()) end)

      assert entity == %RoleGrant{
               __meta__: %Metadata{revisions: %{role: 3}, stamp: 5},
               created_at: nil,
               granted_by: %NotIncluded{__meta__: %{field: :granted_by}},
               granted_by_id: nil,
               id: @id,
               entity_id: @target_id,
               entity_type: PolicyModule2,
               role: :member,
               updated_at: nil,
               user: %NotIncluded{__meta__: %{field: :user}},
               user_id: @user_id
             }
    end
  end
end
