defmodule Hologram.Migration.History.NamesTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.History.Names

  alias Hologram.Entity.Model
  alias Hologram.Test.Fixtures.Entity.Module39
  alias Hologram.Test.Fixtures.Entity.Module40

  @role_1 Hologram.Test.Fixtures.Role.Left
  @role_2 Hologram.Test.Fixtures.Role.Right

  @model Model.fold(Model.empty(), [
           %{op: :create_entity_type, entity_type: Module39},
           %{op: :create_entity_type, entity_type: Module40},
           %{op: :add_attribute, entity_type: Module39, name: :left, type: :integer, opts: []},
           %{op: :add_attribute, entity_type: Module39, name: :right, type: :integer, opts: []},
           %{
             op: :add_attribute,
             entity_type: Module39,
             name: :kind,
             type: :enum,
             opts: [values: [:x, :y]]
           },
           %{
             op: :add_relationship,
             entity_type: Module39,
             name: :owner,
             type: Module40,
             opts: []
           },
           %{
             op: :add_relationship,
             entity_type: Module39,
             name: :author,
             type: Module40,
             opts: []
           },
           %{op: :add_role, entity_type: Module39, name: :editor, opts: []},
           %{op: :add_role, entity_type: Module39, name: :viewer, opts: []},
           %{op: :create_role, role: @role_1, opts: []},
           %{op: :create_role, role: @role_2, opts: []}
         ])

  # The renames that swap the two names.
  defp swap(op, left, right) do
    for {from, to} <- [{left, :middle}, {right, left}, {:middle, right}],
        do: Map.merge(op, %{from: from, to: to})
  end

  describe "kept?/2" do
    test "holds when nothing is renamed" do
      assert kept?(@model, [%{op: :delete_role_grants}])
    end

    test "holds when a rename is taken back" do
      ops =
        for {from, to} <- [left: :middle, middle: :left],
            do: %{op: :rename_attribute, entity_type: Module39, from: from, to: to}

      assert kept?(@model, ops)
    end

    test "holds when a name goes with what it named and is given again" do
      ops = [
        %{op: :delete_attribute, entity_type: Module39, name: :left},
        %{op: :add_attribute, entity_type: Module39, name: :left, type: :integer, opts: []}
      ]

      assert kept?(@model, ops)
    end

    test "holds when what goes is given again and renamed after" do
      for {delete, add, rename, name} <- [
            {%{op: :delete_attribute, entity_type: Module39, name: :left},
             %{op: :add_attribute, entity_type: Module39, name: :left, type: :integer, opts: []},
             %{op: :rename_attribute, entity_type: Module39}, :left},
            {%{op: :delete_attribute, entity_type: Module39, name: :kind},
             %{op: :add_attribute, entity_type: Module39, name: :kind, type: :enum, opts: []},
             %{op: :rename_attribute, entity_type: Module39}, :kind},
            {%{op: :delete_entity_type, entity_type: Module39},
             %{op: :create_entity_type, entity_type: Module39}, %{op: :rename_entity_type},
             Module39},
            {%{op: :delete_enum_value, entity_type: Module39, attribute: :kind, value: :x},
             %{op: :add_enum_value, entity_type: Module39, attribute: :kind, value: :x},
             %{op: :rename_enum_value, entity_type: Module39, attribute: :kind}, :x},
            {%{op: :delete_relationship, entity_type: Module39, name: :owner},
             %{
               op: :add_relationship,
               entity_type: Module39,
               name: :owner,
               type: Module40,
               opts: []
             }, %{op: :rename_relationship, entity_type: Module39}, :owner},
            {%{op: :delete_role, entity_type: Module39, name: :editor},
             %{op: :add_role, entity_type: Module39, name: :editor, opts: []},
             %{op: :rename_role, entity_type: Module39}, :editor},
            {%{op: :delete_role, role: @role_1}, %{op: :create_role, role: @role_1, opts: []},
             %{op: :rename_role}, @role_1}
          ] do
        assert kept?(@model, [delete, add, Map.merge(rename, %{from: name, to: :other})])
      end
    end

    test "doesn't hold when another member takes the name of a deleted one" do
      ops = [
        %{op: :delete_attribute, entity_type: Module39, name: :left},
        %{op: :rename_attribute, entity_type: Module39, from: :right, to: :left},
        %{op: :add_attribute, entity_type: Module39, name: :right, type: :integer, opts: []}
      ]

      refute kept?(@model, ops)
    end

    test "doesn't hold when two of a kind swap names" do
      for {op, left, right} <- [
            {%{op: :rename_attribute, entity_type: Module39}, :left, :right},
            {%{op: :rename_entity_type}, Module39, Module40},
            {%{op: :rename_enum_value, entity_type: Module39, attribute: :kind}, :x, :y},
            {%{op: :rename_relationship, entity_type: Module39}, :owner, :author},
            {%{op: :rename_role, entity_type: Module39}, :editor, :viewer},
            {%{op: :rename_role}, @role_1, @role_2}
          ] do
        refute kept?(@model, swap(op, left, right))
      end
    end

    test "follows the members of a renamed type" do
      away = %{op: :rename_entity_type, from: Module39, to: Module41}
      back = %{op: :rename_entity_type, from: Module41, to: Module39}

      swap = swap(%{op: :rename_attribute, entity_type: Module41}, :left, :right)

      assert kept?(@model, [away, back])
      refute kept?(@model, Enum.concat([[away], swap, [back]]))
    end

    test "follows the values of a renamed enum" do
      to_sort = %{op: :rename_attribute, entity_type: Module39, from: :kind, to: :sort}
      to_kind = %{op: :rename_attribute, entity_type: Module39, from: :sort, to: :kind}

      swap = swap(%{op: :rename_enum_value, entity_type: Module39, attribute: :sort}, :x, :y)

      assert kept?(@model, [to_sort, to_kind])
      refute kept?(@model, Enum.concat([[to_sort], swap, [to_kind]]))
    end
  end
end
