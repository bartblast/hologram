defmodule Hologram.Auth.RoleGrantTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.NotIncluded
  alias Hologram.Entity.Validator
  alias Hologram.MisuseError
  alias Hologram.Test.Fixtures.Compiler.ImplReach
  alias Hologram.Test.Fixtures.Compiler.QueryChains
  alias Hologram.Test.Fixtures.Entity
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Job
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram, as: CompileHologram
  alias Hologram.Test.Fixtures.Policy
  alias Hologram.Test.Fixtures.Role
  alias Hologram.Test.Fixtures.Sync.Lens.Related
  alias Hologram.Test.Fixtures.WriteBatch

  @other_user_id "02y1zRviSAYGVwSyzxs4qB"
  @entity_id "02y1zRviSAYGVwSyzxs4q8"
  @entity_type Policy.Module2
  @user_id "02y1zRviSAYGVwSyzxs4qA"

  describe "__attributes__/0" do
    test "computes the enum value sets from the compiled data model" do
      assert RoleGrant.__attributes__() == [
               {:entity_id, :id, [optional: true]},
               {:entity_type, :enum,
                [
                  optional: true,
                  values: [
                    ImplReach.Entity1,
                    ImplReach.Entity10,
                    ImplReach.Entity11,
                    ImplReach.Entity12,
                    ImplReach.Entity13,
                    ImplReach.Entity15,
                    ImplReach.Entity2,
                    ImplReach.Entity3,
                    ImplReach.Entity4,
                    ImplReach.Entity5,
                    ImplReach.Entity6,
                    ImplReach.Entity7,
                    ImplReach.Entity8,
                    ImplReach.Entity9,
                    QueryChains.Module3,
                    Entity.Module1,
                    Entity.Module10,
                    Entity.Module11,
                    Entity.Module12,
                    Entity.Module13,
                    Entity.Module14,
                    Entity.Module15,
                    Entity.Module16,
                    Entity.Module17,
                    Entity.Module18,
                    Entity.Module19,
                    Entity.Module2,
                    Entity.Module20,
                    Entity.Module21,
                    Entity.Module22,
                    Entity.Module23,
                    Entity.Module24,
                    Entity.Module25,
                    Entity.Module26,
                    Entity.Module27,
                    Entity.Module28,
                    Entity.Module29,
                    Entity.Module3,
                    Entity.Module30,
                    Entity.Module31,
                    Entity.Module32,
                    Entity.Module33,
                    Entity.Module34,
                    Entity.Module35,
                    Entity.Module36,
                    Entity.Module37,
                    Entity.Module38,
                    Entity.Module39,
                    Entity.Module4,
                    Entity.Module40,
                    Entity.Module41,
                    Entity.Module42,
                    Entity.Module43,
                    Entity.Module44,
                    Entity.Module45,
                    Entity.Module46,
                    Entity.Module47,
                    Entity.Module48,
                    Entity.Module49,
                    Entity.Module5,
                    Entity.Module50,
                    Entity.Module51,
                    Entity.Module52,
                    Entity.Module53,
                    Entity.Module54,
                    Entity.Module55,
                    Entity.Module56,
                    Entity.Module57,
                    Entity.Module58,
                    Entity.Module59,
                    Entity.Module6,
                    Entity.Module60,
                    Entity.Module61,
                    Entity.Module62,
                    Entity.Module63,
                    Entity.Module64,
                    Entity.Module65,
                    Entity.Module66,
                    Entity.Module67,
                    Entity.Module68,
                    Entity.Module69,
                    Entity.Module7,
                    Entity.Module70,
                    Entity.Module71,
                    Entity.Module72,
                    Entity.Module8,
                    Entity.Module9,
                    Job.Module1,
                    Job.Module2,
                    Job.Module3,
                    Job.Module4,
                    Job.Module5,
                    Job.Module6,
                    Job.Module7,
                    Job.Module8,
                    CompileHologram.Module12,
                    Policy.Module1,
                    Policy.Module10,
                    Policy.Module11,
                    Policy.Module12,
                    Policy.Module13,
                    Policy.Module14,
                    Policy.Module15,
                    Policy.Module16,
                    Policy.Module17,
                    Policy.Module18,
                    Policy.Module19,
                    Policy.Module2,
                    Policy.Module20,
                    Policy.Module21,
                    Policy.Module22,
                    Policy.Module23,
                    Policy.Module24,
                    Policy.Module25,
                    Policy.Module26,
                    Policy.Module27,
                    Policy.Module28,
                    Policy.Module29,
                    Policy.Module3,
                    Policy.Module30,
                    Policy.Module31,
                    Policy.Module32,
                    Policy.Module33,
                    Policy.Module34,
                    Policy.Module35,
                    Policy.Module36,
                    Policy.Module37,
                    Policy.Module38,
                    Policy.Module39,
                    Policy.Module4,
                    Policy.Module40,
                    Policy.Module41,
                    Policy.Module42,
                    Policy.Module43,
                    Policy.Module44,
                    Policy.Module45,
                    Policy.Module46,
                    Policy.Module47,
                    Policy.Module48,
                    Policy.Module49,
                    Policy.Module5,
                    Policy.Module50,
                    Policy.Module51,
                    Policy.Module52,
                    Policy.Module53,
                    Policy.Module54,
                    Policy.Module55,
                    Policy.Module56,
                    Policy.Module57,
                    Policy.Module58,
                    Policy.Module59,
                    Policy.Module6,
                    Policy.Module60,
                    Policy.Module61,
                    Policy.Module62,
                    Policy.Module63,
                    Policy.Module64,
                    Policy.Module65,
                    Policy.Module66,
                    Policy.Module67,
                    Policy.Module68,
                    Policy.Module69,
                    Policy.Module7,
                    Policy.Module70,
                    Policy.Module71,
                    Policy.Module72,
                    Policy.Module8,
                    Policy.Module9,
                    Policy.Readers.Module1,
                    Policy.Readers.Module10,
                    Policy.Readers.Module11,
                    Policy.Readers.Module12,
                    Policy.Readers.Module13,
                    Policy.Readers.Module14,
                    Policy.Readers.Module15,
                    Policy.Readers.Module16,
                    Policy.Readers.Module17,
                    Policy.Readers.Module18,
                    Policy.Readers.Module19,
                    Policy.Readers.Module2,
                    Policy.Readers.Module20,
                    Policy.Readers.Module21,
                    Policy.Readers.Module22,
                    Policy.Readers.Module23,
                    Policy.Readers.Module24,
                    Policy.Readers.Module25,
                    Policy.Readers.Module26,
                    Policy.Readers.Module27,
                    Policy.Readers.Module28,
                    Policy.Readers.Module29,
                    Policy.Readers.Module3,
                    Policy.Readers.Module30,
                    Policy.Readers.Module31,
                    Policy.Readers.Module32,
                    Policy.Readers.Module33,
                    Policy.Readers.Module4,
                    Policy.Readers.Module5,
                    Policy.Readers.Module6,
                    Policy.Readers.Module7,
                    Policy.Readers.Module8,
                    Policy.Readers.Module9,
                    Related.Module1,
                    Related.Module2,
                    Related.Module3,
                    Related.Module4,
                    Related.Module5,
                    Related.Module6,
                    WriteBatch.Module1,
                    WriteBatch.Module10,
                    WriteBatch.Module11,
                    WriteBatch.Module12,
                    WriteBatch.Module13,
                    WriteBatch.Module14,
                    WriteBatch.Module15,
                    WriteBatch.Module16,
                    WriteBatch.Module17,
                    WriteBatch.Module18,
                    WriteBatch.Module2,
                    WriteBatch.Module3,
                    WriteBatch.Module4,
                    WriteBatch.Module5,
                    WriteBatch.Module6,
                    WriteBatch.Module7,
                    WriteBatch.Module8,
                    WriteBatch.Module9
                  ]
                ]},
               {:role, :enum,
                [
                  values: [
                    Role.Module1,
                    Role.Module2,
                    :admin,
                    :editor,
                    :maintainer,
                    :member,
                    :owner,
                    :viewer
                  ]
                ]}
             ]
    end
  end

  describe "__declared_relationships__/0" do
    test "targets the user entity placeholder" do
      assert RoleGrant.__declared_relationships__() == [
               {:granted_by, :user_entity, [optional: true]},
               {:user, :user_entity, []}
             ]
    end

    test "resolves to the relationships of the compiled data model" do
      resolved =
        Hologram.Entity.resolve_relationships(RoleGrant.__declared_relationships__(), Module14)

      assert resolved == RoleGrant.__relationships__()
    end
  end

  test "__is_hologram_entity__/0" do
    assert RoleGrant.__is_hologram_entity__()
  end

  test "__policies__/0" do
    assert RoleGrant.__policies__() == []
  end

  test "__policy_hints__/0" do
    assert RoleGrant.__policy_hints__() == []
  end

  test "__policy_sources__/0" do
    assert RoleGrant.__policy_sources__() == []
  end

  describe "__relationships__/0" do
    test "targets the designated user entity type" do
      assert RoleGrant.__relationships__() == [
               {:granted_by, Module14, [optional: true]},
               {:user, Module14, []}
             ]
    end
  end

  test "__role_declarations__/0" do
    assert RoleGrant.__role_declarations__() == []
  end

  test "__roles__/0" do
    assert RoleGrant.__roles__() == []
  end

  test "__uniques__/0" do
    assert RoleGrant.__uniques__() == []
  end

  describe "__struct__/0" do
    test "defines the fields a generated entity struct would derive" do
      entity = %RoleGrant{}

      assert Map.from_struct(entity) == %{
               __meta__: %Metadata{},
               created_at: nil,
               granted_by: %NotIncluded{__meta__: %{field: :granted_by}},
               granted_by_id: nil,
               id: nil,
               entity_id: nil,
               entity_type: nil,
               role: nil,
               server_created_at: nil,
               server_created_seq: nil,
               server_updated_at: nil,
               server_updated_seq: nil,
               updated_at: nil,
               user: %NotIncluded{__meta__: %{field: :user}},
               user_id: nil
             }
    end

    # The fixed shape is what the model term carries and the data model digest covers, so a field
    # the struct gains without it would be a store column no digest change announces.
    test "defines, beyond the metadata and the system attributes, exactly the fixed shape's fields" do
      %{attributes: attributes, relationships: relationships} = RoleGrant.fixed_shape()

      system_fields =
        Enum.map(RoleGrant.__system_attributes__(), fn {name, _type, _opts} -> name end)

      shape_fields =
        Enum.map(attributes, fn {name, _type, _opts} -> name end) ++
          Enum.flat_map(relationships, fn {name, _target, _opts} ->
            [name, String.to_existing_atom("#{name}_id")]
          end)

      struct_fields =
        %RoleGrant{}
        |> Map.from_struct()
        |> Map.keys()
        |> Kernel.--([:__meta__ | system_fields])

      assert Enum.sort(struct_fields) == Enum.sort(shape_fields)
    end

    # The hardcoded map above states the fields but cannot notice one the macro GAINS - it kept
    # passing when every generated entity grew a __meta__ and this hand-written struct did not.
    # Module1 declares nothing, so its exported functions are exactly the set use Hologram.Entity
    # owns. The struct-field twin below cannot see a FUNCTION the macro gains, which is how
    # __meta__ slipped in once already - this one binds every future addition.
    test "exports every function the entity macro puts on an entity that declares nothing" do
      macro_functions = Module1.__info__(:functions)
      own_functions = RoleGrant.__info__(:functions)

      missing = macro_functions -- own_functions

      assert missing == []
    end

    # Module1 declares nothing, so its fields are exactly the set use Hologram.Entity owns.
    test "carries every field the entity macro puts on an entity that declares nothing" do
      macro_fields =
        %Module1{}
        |> Map.from_struct()
        |> Map.keys()
        |> MapSet.new()

      own_fields =
        %RoleGrant{}
        |> Map.from_struct()
        |> Map.keys()
        |> MapSet.new()

      assert MapSet.difference(macro_fields, own_fields) == MapSet.new()
    end
  end

  test "__system_attributes__/0" do
    assert RoleGrant.__system_attributes__() == [
             {:created_at, :datetime, []},
             {:id, :id, []},
             {:server_created_at, :datetime, []},
             {:server_created_seq, :integer, []},
             {:server_updated_at, :datetime, []},
             {:server_updated_seq, :integer, []},
             {:updated_at, :datetime, []}
           ]
  end

  describe "derive_id/4" do
    test "answers the same id for the same grant" do
      first = RoleGrant.derive_id(@user_id, @entity_type, @entity_id, :member)
      second = RoleGrant.derive_id(@user_id, @entity_type, @entity_id, :member)

      assert first == second
    end

    test "answers a different id for a different role on the same resource" do
      member_id = RoleGrant.derive_id(@user_id, @entity_type, @entity_id, :member)
      admin_id = RoleGrant.derive_id(@user_id, @entity_type, @entity_id, :admin)

      assert member_id != admin_id
    end

    test "answers a different id for the same role held by a different user" do
      first = RoleGrant.derive_id(@user_id, @entity_type, @entity_id, :member)
      second = RoleGrant.derive_id(@other_user_id, @entity_type, @entity_id, :member)

      assert first != second
    end

    # Asked of the validator rather than of a regex written here, so the two cannot drift: the
    # derivation has to answer something every other entity id would be accepted as.
    test "answers an id the entity id validator accepts" do
      id = RoleGrant.derive_id(@user_id, @entity_type, @entity_id, :member)

      assert Validator.attribute_value_valid?(id, :id)
    end

    test "answers a version 5 id under the RFC variant" do
      id = RoleGrant.derive_id(@user_id, @entity_type, @entity_id, :member)

      <<_time_low_and_mid::binary-size(14), version::binary-size(1), _rest::binary-size(4),
        variant::binary-size(1), _tail::binary>> = Hologram.Entity.id_to_uuid(id)

      assert version == "5"
      assert variant in ["8", "9", "a", "b"]
    end

    test "derives a type-wide grant, which names no entity id" do
      type_wide_id = RoleGrant.derive_id(@user_id, @entity_type, nil, :member)
      instance_id = RoleGrant.derive_id(@user_id, @entity_type, @entity_id, :member)

      assert Validator.attribute_value_valid?(type_wide_id, :id)
      assert type_wide_id != instance_id
    end

    test "derives a global grant, which names neither and whose role is a module" do
      global_id = RoleGrant.derive_id(@user_id, nil, nil, Role.Module1)

      assert Validator.attribute_value_valid?(global_id, :id)
    end

    # The vector the client's hand-written twin asserts against - deriveGrantId in
    # assets/js/elixir/hologram/auth.mjs answers these same strings from these same inputs,
    # which is what keeps the pair from drifting. They are the numbers a reference UUIDv5
    # implementation gives over the ids' 8-4-4-4-12 spelling, so either side can be rewritten
    # against the standard alone.
    test "answers the pinned vectors the client twin is held to" do
      instance_id = RoleGrant.derive_id(@user_id, @entity_type, @entity_id, :member)
      global_id = RoleGrant.derive_id(@user_id, nil, nil, Role.Module1)
      # A role name outside ASCII: the name is hashed as UTF-8 bytes, which a twin reading
      # UTF-16 code units would get wrong while passing the two vectors above.
      accented_id = RoleGrant.derive_id(@user_id, @entity_type, @entity_id, :café)

      assert instance_id == "1Lf1ua2cLkzFFU7EXpk9WA"
      assert global_id == "7Kk20ttSQPWqmKPr4oRnay"
      assert accented_id == "41DGUEuAJu7pquECzp0tqS"
    end
  end

  describe "derive_id_from_labels/4" do
    test "answers derive_id/4's id for an entity grant spelled as the store holds it" do
      label_id =
        RoleGrant.derive_id_from_labels(@user_id, inspect(@entity_type), @entity_id, "member")

      assert label_id == RoleGrant.derive_id(@user_id, @entity_type, @entity_id, :member)
    end

    test "answers derive_id/4's id for a global grant spelled as the store holds it" do
      label_id = RoleGrant.derive_id_from_labels(@user_id, nil, nil, inspect(Role.Module1))

      assert label_id == RoleGrant.derive_id(@user_id, nil, nil, Role.Module1)
    end
  end

  describe "entity_type/1" do
    test "answers the entity type whose resource type label it is given" do
      assert RoleGrant.entity_type(Module14) == Module14
    end

    test "answers nil for a label naming no entity type of this build" do
      assert RoleGrant.entity_type(NoSuchEntityTypeInThisBuild) == nil
    end

    # The store's own type is left out of its scope enum: a grant is never held on a grant row.
    test "answers nil for the role grant entity type itself" do
      assert RoleGrant.entity_type(RoleGrant) == nil
    end
  end

  describe "fill_shape/4" do
    test "fills the placeholders in with the given values and user entity type" do
      assert RoleGrant.fill_shape(
               RoleGrant.fixed_shape(),
               [Module1, Module14],
               [:editor],
               Module14
             ) ==
               %{
                 attributes: [
                   {:entity_id, :id, [optional: true]},
                   {:entity_type, :enum, [optional: true, values: [Module1, Module14]]},
                   {:role, :enum, [values: [:editor]]}
                 ],
                 identity_columns: ["user_id", "entity_type", "entity_id", "role"],
                 relationships: [
                   {:granted_by, Module14, [optional: true]},
                   {:user, Module14, []}
                 ]
               }
    end

    test "raises on an enum values placeholder it doesn't know" do
      shape = %{RoleGrant.fixed_shape() | attributes: [{:role, :enum, [values: :scopes]}]}

      assert_raise ArgumentError, "unknown enum values placeholder :scopes", fn ->
        RoleGrant.fill_shape(shape, [], [], Module14)
      end
    end

    test "raises on a relationship target placeholder it doesn't know" do
      shape = %{RoleGrant.fixed_shape() | relationships: [{:user, :account_entity, []}]}

      assert_raise ArgumentError, "unknown relationship target placeholder :account_entity", fn ->
        RoleGrant.fill_shape(shape, [], [], Module14)
      end
    end
  end

  describe "fixed_shape/0" do
    test "states the store's fields and identity, with placeholders for what the model supplies" do
      assert RoleGrant.fixed_shape() == %{
               attributes: [
                 {:entity_id, :id, [optional: true]},
                 {:entity_type, :enum, [optional: true, values: :entity_types]},
                 {:role, :enum, [values: :roles]}
               ],
               identity: [:user, :entity_type, :entity_id, :role],
               relationships: [
                 {:granted_by, :user_entity_type, [optional: true]},
                 {:user, :user_entity_type, []}
               ]
             }
    end
  end

  describe "identity_columns/0" do
    test "spells the fixed shape's identity as columns, in index order" do
      assert RoleGrant.identity_columns() == ["user_id", "entity_type", "entity_id", "role"]
    end

    # Read from the derived mapping rather than from the mapper's source, so this binds what the
    # database is actually given: the store's unique index is over the identity and nothing else.
    # The applier reads a present grant back by the id these columns derive, which is right only
    # while a conflict on the index IS a conflict on the derived primary key.
    test "names exactly the columns the grant store's unique index is over" do
      %{columns: index_columns} =
        DB.mapping()[RoleGrant].indexes[
          "hologram_role_grant_user_id_entity_type_entity_id_role_$uidx"
        ]

      assert index_columns == RoleGrant.identity_columns()
    end
  end

  describe "new/1" do
    test "refuses construction the way the engine does" do
      expected_msg = "role grants are written only through grant_role/revoke_role"

      assert_error MisuseError, expected_msg, fn ->
        RoleGrant.new()
      end
    end
  end

  describe "t/0" do
    # Module1 declares nothing, so its field types are exactly the set use Hologram.Entity owns.
    # The two parity tests above cannot see a TYPE the macro gains, which is the same blind spot
    # that let __meta__ slip in once already.
    test "types every field the entity macro types on an entity that declares nothing" do
      macro_types = struct_field_types(Module1)

      own_types = struct_field_types(RoleGrant)

      assert Map.take(own_types, Map.keys(macro_types)) == macro_types
    end
  end
end
