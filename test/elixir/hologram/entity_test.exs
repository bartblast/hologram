defmodule Hologram.EntityTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Entity

  alias Hologram.Component.Action
  alias Hologram.Entity.NotIncluded
  alias Hologram.Entity.ServerOnly
  alias Hologram.MisuseError
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module10
  alias Hologram.Test.Fixtures.Entity.Module11
  alias Hologram.Test.Fixtures.Entity.Module12
  alias Hologram.Test.Fixtures.Entity.Module13
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module15
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module20
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module27
  alias Hologram.Test.Fixtures.Entity.Module28
  alias Hologram.Test.Fixtures.Entity.Module29
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module30
  alias Hologram.Test.Fixtures.Entity.Module32
  alias Hologram.Test.Fixtures.Entity.Module33
  alias Hologram.Test.Fixtures.Entity.Module35
  alias Hologram.Test.Fixtures.Entity.Module4
  alias Hologram.Test.Fixtures.Entity.Module5
  alias Hologram.Test.Fixtures.Entity.Module64
  alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1
  alias Hologram.Test.Fixtures.Policy.Module11, as: PolicyModule11
  alias Hologram.Test.Fixtures.Policy.Readers.Module18, as: ReadersModule18

  defp fixture_file(name), do: Path.expand("test/elixir/support/fixtures/entity/#{name}")

  # The number of the first line of the given file holding the given text.
  defp line_of(file, text) do
    file
    |> File.read!()
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.find_value(fn {line, number} -> if String.contains?(line, text), do: number end)
  end

  describe "__attributes__/0" do
    test "returns empty list for entity type with no attribute declarations" do
      assert Module1.__attributes__() == []
    end

    test "returns attribute definitions sorted by name regardless of declaration order" do
      assert Module2.__attributes__() == [
               {:a, :boolean, [default: false]},
               {:b, :integer, [optional: true]},
               {:c, :string, []}
             ]
    end
  end

  describe "__derived__/0" do
    test "returns empty list for entity type with no derived field declarations" do
      assert Module1.__derived__() == []
    end

    test "returns derived field definitions sorted by name" do
      assert Module33.__derived__() == [
               {:channel_name, :string, []},
               {:later_count, :integer, []},
               {:tier, :enum, [values: [:low, :high]]}
             ]
    end
  end

  describe "__derived_builder_calls__/0" do
    test "returns empty list for entity type whose derived fields call no query builder" do
      assert Module33.__derived_builder_calls__() == []
    end

    test "returns the derived fields calling a query builder, sorted by name" do
      assert Module35.__derived_builder_calls__() == [:latest, :recent]
    end

    test "returns the derived fields calling a query builder named like a query stage" do
      assert Module64.__derived_builder_calls__() == [:latest, :skipped]
    end
  end

  describe "__derived_locations__/0" do
    test "returns the file and line of each derived field declaration" do
      file = fixture_file("module_33.ex")

      assert Module33.__derived_locations__() == %{
               channel_name: {file, line_of(file, "derived :channel_name")},
               later_count: {file, line_of(file, "derived :later_count")},
               tier: {file, line_of(file, "derived :tier")}
             }
    end
  end

  test "__is_hologram_entity__/0" do
    assert Module1.__is_hologram_entity__()
  end

  describe "__inverse_relationships__/0" do
    test "returns empty list for entity type with no inverse relationship declarations" do
      assert Module1.__inverse_relationships__() == []
    end

    test "returns inverse relationship definitions sorted by name" do
      assert Module26.__inverse_relationships__() == [
               {:messages, [Module28], [inverse: :channel, sort: :position]},
               {:topic, Module27, [inverse: :channel]}
             ]
    end
  end

  describe "__is_hologram_user_entity__/0" do
    test "is defined by the user option" do
      assert Module14.__is_hologram_user_entity__()
    end

    test "is not defined without the user option" do
      Code.ensure_loaded!(Module1)

      refute function_exported?(Module1, :__is_hologram_user_entity__, 0)
    end
  end

  describe "__policies__/0" do
    test "returns empty list for entity type with no policy declarations" do
      assert Module1.__policies__() == []
    end

    test "returns policy definitions in declaration order, splitting grant references off the predicates" do
      assert Module13.__policies__() == [
               {:read, nil, nil, [public: {:==, true}], nil, nil},
               {:read, [:editor, :owner], nil, [], nil, nil},
               {:update, nil, nil, [public: {:==, true}], :publish, {:only, [:title]}},
               {:update, nil, nil, [priority: {:>=, 3}], :triage, {:only, [:title]}},
               {:update, nil, nil, [parent_id: {:==, nil}], :unlink, {:only, [:parent]}}
             ]
    end

    test "keeps a delegation naming its operation as written" do
      assert PolicyModule11.__policies__() == [{:create, nil, {:update, :parent}, [], nil, nil}]
    end
  end

  describe "__policy_hints__/0" do
    test "returns empty list for entity type with no policy declarations" do
      assert Module1.__policy_hints__() == []
    end

    test "lines up with __policies__/0, a line with nothing to hint holding none" do
      defmodule PolicyHintsEntityFixture do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module33

        relationship :messages, [Module33]

        allow :read, to: :viewer
        allow :update, to: :viewer, when: any(message <- messages, message.position > 1)
      end

      assert PolicyHintsEntityFixture.__policy_hints__() == [
               [],
               [{:key, 1, :position, nil, ["message.position", "position"]}]
             ]
    end
  end

  describe "__policy_sources__/0" do
    test "returns empty list for entity type with no policy declarations" do
      assert Module1.__policy_sources__() == []
    end

    test "lines up with __policies__/0 across taken and local lines" do
      defmodule PolicySourcesEntityFixture do
        use Hologram.Entity

        policy Hologram.Test.Fixtures.Policy.Shared.Module1

        allow :delete, to: :viewer
      end

      assert PolicySourcesEntityFixture.__policies__() == [
               {:read, :viewer, nil, [], nil, nil},
               {:delete, :viewer, nil, [], nil, nil}
             ]

      assert PolicySourcesEntityFixture.__policy_sources__() == [
               Hologram.Test.Fixtures.Policy.Shared.Module1,
               PolicySourcesEntityFixture
             ]
    end
  end

  describe "__relationship_locations__/0" do
    test "returns the file and line of each inverse relationship declaration" do
      file = fixture_file("module_26.ex")

      assert Module26.__relationship_locations__() == %{
               messages: {file, line_of(file, "relationship :messages")},
               topic: {file, line_of(file, "relationship :topic")}
             }
    end

    test "returns the file and line of each stored relationship declaration" do
      file = fixture_file("module_28.ex")

      assert Module28.__relationship_locations__() == %{
               channel: {file, line_of(file, "relationship :channel")},
               labels: {file, line_of(file, "relationship :labels")}
             }
    end
  end

  describe "__relationships__/0" do
    test "returns empty list for entity type with no relationship declarations" do
      assert Module1.__relationships__() == []
    end

    test "leaves out inverse relationships" do
      assert Module26.__relationships__() == []
    end

    test "returns relationship definitions sorted by name regardless of declaration order" do
      assert Module3.__relationships__() == [
               {:a, [Module2], []},
               {:b, Module2, [optional: true]},
               {:c, Module1, []}
             ]
    end
  end

  describe "__role_declarations__/0" do
    test "returns empty list for entity type with no role declarations" do
      assert Module1.__role_declarations__() == []
    end

    test "keeps every declaration of a unioned role beside the module it was written in" do
      defmodule RoleDeclarationsEntityFixture do
        use Hologram.Entity

        policy Hologram.Test.Fixtures.Policy.Shared.Module1

        role :viewer, granted_to: :creator
      end

      assert RoleDeclarationsEntityFixture.__roles__() == [{:viewer, [granted_to: :creator]}]

      assert RoleDeclarationsEntityFixture.__role_declarations__() == [
               {:viewer, [], Hologram.Test.Fixtures.Policy.Shared.Module1},
               {:viewer, [granted_to: :creator], RoleDeclarationsEntityFixture}
             ]
    end
  end

  describe "__roles__/0" do
    test "returns empty list for entity type with no role declarations" do
      assert Module1.__roles__() == []
    end

    test "returns role definitions sorted by name regardless of declaration order" do
      assert Module11.__roles__() == [{:editor, []}, {:owner, []}]
    end
  end

  describe "__struct__/0" do
    test "defines only the metadata and system attribute fields for entity type with no declarations" do
      field_names =
        %Module1{}
        |> Map.from_struct()
        |> Map.keys()
        |> Enum.sort()

      assert field_names == [
               :__meta__,
               :created_at,
               :id,
               :server_created_at,
               :server_created_seq,
               :server_updated_at,
               :server_updated_seq,
               :updated_at
             ]
    end

    test "derives one field per inverse relationship and no reference field" do
      field_names =
        %Module26{}
        |> Map.from_struct()
        |> Map.keys()
        |> Enum.sort()

      assert field_names == [
               :__meta__,
               :created_at,
               :id,
               :messages,
               :name,
               :server_created_at,
               :server_created_seq,
               :server_updated_at,
               :server_updated_seq,
               :topic,
               :updated_at
             ]

      assert %Module26{}.messages == %NotIncluded{__meta__: %{field: :messages}}
      assert %Module26{}.topic == %NotIncluded{__meta__: %{field: :topic}}
    end

    test "derives one field per derived field, holding the sentinel" do
      field_names =
        %Module32{}
        |> Map.from_struct()
        |> Map.keys()
        |> Enum.sort()

      assert field_names == [
               :__meta__,
               :created_at,
               :first_message,
               :first_messages,
               :id,
               :message_count,
               :messages,
               :name,
               :recent_messages,
               :server_created_at,
               :server_created_seq,
               :server_updated_at,
               :server_updated_seq,
               :updated_at
             ]

      assert %Module32{}.message_count == %NotIncluded{__meta__: %{field: :message_count}}
      assert %Module32{}.recent_messages == %NotIncluded{__meta__: %{field: :recent_messages}}
    end

    test "includes declared attribute fields" do
      field_names =
        %Module2{}
        |> Map.from_struct()
        |> Map.keys()
        |> Enum.sort()

      assert field_names == [
               :__meta__,
               :a,
               :b,
               :c,
               :created_at,
               :id,
               :server_created_at,
               :server_created_seq,
               :server_updated_at,
               :server_updated_seq,
               :updated_at
             ]
    end

    test "carries the declared attribute defaults" do
      assert %Module2{}.a == false
      assert %Module4{}.c == :x
      assert %Module20{}.count == 0
    end

    test "leaves an attribute declaring no default nil" do
      assert %Module2{}.b == nil
      assert %Module2{}.c == nil
    end

    test "carries a job's queued status" do
      assert %JobModule1{}.status == :queued
    end

    test "defaults relationship embed and to-many fields to the NotIncluded sentinel" do
      entity = %Module3{}

      assert entity.a == %NotIncluded{__meta__: %{field: :a}}
      assert entity.b == %NotIncluded{__meta__: %{field: :b}}
      assert entity.c == %NotIncluded{__meta__: %{field: :c}}
      assert entity.b_id == nil
      assert entity.c_id == nil
    end

    test "splits relationships into reference and embed fields" do
      field_names =
        %Module3{}
        |> Map.from_struct()
        |> Map.keys()
        |> Enum.sort()

      assert field_names == [
               :__meta__,
               :a,
               :b,
               :b_id,
               :c,
               :c_id,
               :created_at,
               :id,
               :server_created_at,
               :server_created_seq,
               :server_updated_at,
               :server_updated_seq,
               :updated_at
             ]
    end
  end

  describe "__system_attributes__/0" do
    test "returns system attribute definitions sorted by name on every entity type" do
      expected = [
        {:created_at, :datetime, []},
        {:id, :id, []},
        {:server_created_at, :datetime, []},
        {:server_created_seq, :integer, []},
        {:server_updated_at, :datetime, []},
        {:server_updated_seq, :integer, []},
        {:updated_at, :datetime, []}
      ]

      assert Module1.__system_attributes__() == expected
      assert Module2.__system_attributes__() == expected
    end
  end

  describe "__uniques__/0" do
    test "returns empty list for entity type with no unique declarations" do
      assert Module1.__uniques__() == []
    end

    test "returns the declared keys sorted, each in the order it names its fields" do
      defmodule InlineEntityFixture174 do
        use Hologram.Entity

        unique [workspace, slug]
        unique [position, workspace]

        attribute :position, :integer
        attribute :slug, :string

        relationship :workspace, Module1
      end

      assert InlineEntityFixture174.__uniques__() == [
               {[:position, :workspace], []},
               {[:workspace, :slug], []}
             ]
    end

    test "returns a key's condition in the order the key names its fields, with no repeat" do
      defmodule InlineEntityFixture176 do
        use Hologram.Entity

        unique [workspace, team, number], when: number != nil and team != nil and number != nil

        attribute :number, :integer, optional: true
        attribute :team, :string, optional: true

        relationship :workspace, Module1
      end

      assert InlineEntityFixture176.__uniques__() == [
               {[:workspace, :team, :number], [when: [team: {:!=, nil}, number: {:!=, nil}]]}
             ]
    end
  end

  describe "unique/2" do
    test "raises the lowering's compile error on a condition naming a field outside the key" do
      code = """
      defmodule Hologram.EntityTest.InlineEntityFixture177 do
        use Hologram.Entity

        unique [workspace, slug], when: title != nil
      end
      """

      assert_error Hologram.CompileError,
                   "nofile:4: a key's condition names title, which is not a field of the key [workspace, slug] - it takes only != nil checks on the key's own fields",
                   fn -> Code.eval_string(code) end
    end

    test "raises the lowering's compile error on a to-one named by its reference field" do
      code = """
      defmodule Hologram.EntityTest.InlineEntityFixture178 do
        use Hologram.Entity

        unique [workspace, slug], when: workspace_id != nil
      end
      """

      assert_error Hologram.CompileError,
                   "nofile:4: a key's condition names workspace_id, which is not a field of the key [workspace, slug] - it takes only != nil checks on the key's own fields - a condition names a to-one as the key does: write workspace != nil",
                   fn -> Code.eval_string(code) end
    end

    test "raises the lowering's compile error on empty options" do
      code = """
      defmodule Hologram.EntityTest.InlineEntityFixture179 do
        use Hologram.Entity

        unique [workspace, slug], []
      end
      """

      assert_error Hologram.CompileError,
                   "nofile:4: unique takes when: in its options, like unique [workspace, number], when: number != nil, got: []",
                   fn -> Code.eval_string(code) end
    end

    test "raises the field list's compile error before the options'" do
      code = """
      defmodule Hologram.EntityTest.InlineEntityFixture180 do
        use Hologram.Entity

        unique slug, []
      end
      """

      assert_error Hologram.CompileError,
                   "nofile:4: unique takes a list of fields written in place, or a pinned expression when the list comes from the surrounding code, got: slug - a single field is unique through its own option, unique: true on the attribute or the relationship",
                   fn -> Code.eval_string(code) end
    end
  end

  describe "allow/2" do
    test "raises the lowering's compile error" do
      code = """
      defmodule Hologram.EntityTest.InlineEntityFixture3 do
        use Hologram.Entity

        allow :read, when: id == user_id
      end
      """

      assert_error Hologram.CompileError,
                   "nofile:4: paren-less user_id - did you mean user_id()?",
                   fn -> Code.eval_string(code) end
    end

    test "stores a condition comparing two attributes in the lowered form" do
      defmodule InlineEntityFixture5 do
        use Hologram.Entity

        attribute :capacity, :integer
        attribute :guests, :integer

        allow :update, when: guests <= capacity
      end

      assert InlineEntityFixture5.__policies__() == [
               {:update, nil, nil, [guests: {:<=, {:attribute, :capacity}}], nil, nil}
             ]
    end

    test "stores a disjunction in the lowered form" do
      defmodule InlineEntityFixture4 do
        use Hologram.Entity

        attribute :shared, :boolean

        relationship :author, Module14, optional: true

        allow :read, when: author_id == user_id() or shared == true
      end

      assert InlineEntityFixture4.__policies__() == [
               {:read, nil, nil, [or: [[author_id: {:==, {:actor}}], [shared: {:==, true}]]], nil,
                nil}
             ]
    end

    test "stores a when condition as the line's predicates" do
      defmodule InlineEntityFixture1 do
        use Hologram.Entity

        allow :read, when: id == user_id()
      end

      assert InlineEntityFixture1.__policies__() == [
               {:read, nil, nil, [id: {:==, {:actor}}], nil, nil}
             ]
    end

    test "stores every option of one line" do
      defmodule InlineEntityFixture2 do
        use Hologram.Entity

        attribute :archived, :boolean

        relationship :parent, Module1

        role :editor

        allow :update, to: :editor, via: parent, when: archived == false
      end

      assert InlineEntityFixture2.__policies__() == [
               {:update, :editor, :parent, [archived: {:==, false}], nil, nil}
             ]
    end
  end

  describe "attribute/3" do
    test "accepts all valid attribute types" do
      assert Module4.__attributes__() == [
               {:a, :date, []},
               {:b, :datetime, []},
               {:c, :enum, [values: [:x, :y], default: :x]},
               {:d, :float, []}
             ]
    end
  end

  describe "derived/3" do
    test "counts an import a derived field's body calls as used" do
      {_result, diagnostics} =
        Code.with_diagnostics(fn ->
          Code.eval_string("""
          defmodule Hologram.EntityTest.DerivedImportedBuilder do
            use Hologram.Entity

            import Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53, only: [member_messages: 1]

            alias Hologram.Test.Fixtures.Entity.Module33
            alias Hologram.Test.Fixtures.Entity.Module34

            relationship :member, Module34, optional: true

            derived :member_messages, [Module33], fn member -> member_messages(member) end

            allow :read
          end
          """)
        end)

      assert diagnostics == []
    end

    test "counts an import named like a query stage a derived field's body calls as used" do
      for {import_code, body} <- [
            {"import Hologram.Test.Fixtures.Entity.Derived.Module3, only: [take: 2]",
             "take(channel.messages, 2)"},
            {"import Hologram.Query, only: [take: 2]", "take(channel.messages, 2)"},
            {"import Hologram.Query, only: [take: 2]", "query(take(channel.messages, 2))"}
          ] do
        {_result, diagnostics} =
          Code.with_diagnostics(fn ->
            Code.eval_string("""
            defmodule Hologram.EntityTest.InlineEntityFixture217 do
              use Hologram.Entity

              #{import_code}

              alias Hologram.Test.Fixtures.Entity.Module32
              alias Hologram.Test.Fixtures.Entity.Module33

              relationship :channel, Module32, optional: true

              derived :first_messages, [Module33], fn channel -> #{body} end

              allow :read
            end
            """)
          end)

        assert Enum.reject(diagnostics, &(&1.message =~ "redefining module")) == []
      end
    end

    test "counts an alias only a derived field's body names as used" do
      {_result, diagnostics} =
        Code.with_diagnostics(fn ->
          Code.eval_string("""
          defmodule Hologram.EntityTest.DerivedAliasedBuilder do
            use Hologram.Entity

            alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53
            alias Hologram.Test.Fixtures.Entity.Module33
            alias Hologram.Test.Fixtures.Entity.Module34

            relationship :member, Module34, optional: true

            derived :member_messages, [Module33], fn member -> Module53.member_messages(member) end

            allow :read
          end
          """)
        end)

      assert diagnostics == []
    end

    test "reads a module attribute where the field is declared" do
      defmodule InlineEntityFixture208 do
        use Hologram.Entity

        @limit 3

        derived :first_limit, :integer, fn -> @limit end

        @limit 10

        derived :second_limit, :integer, fn -> @limit end

        @limit 20

        @spec limit() :: integer
        def limit, do: @limit
      end

      assert InlineEntityFixture208.__derived_definition__(:first_limit) == {:value, 3}
      assert InlineEntityFixture208.__derived_definition__(:second_limit) == {:value, 10}
      assert InlineEntityFixture208.limit() == 20
    end

    test "reads a module attribute set in a for around the field" do
      defmodule InlineEntityFixture209 do
        use Hologram.Entity

        relationship :mentors, [Hologram.Test.Fixtures.Entity.Module34]

        for {name, points} <- [over_1: 1, over_2: 2] do
          @points points

          derived name, :integer, fn mentors ->
            count(filter(mentors, score > ^@points))
          end
        end
      end

      assert {:query, %{filter: [{:score, :>, 1}]}} =
               InlineEntityFixture209.__derived_definition__(:over_1)

      assert {:query, %{filter: [{:score, :>, 2}]}} =
               InlineEntityFixture209.__derived_definition__(:over_2)
    end

    test "takes a declaration a macro writes with its own unquote" do
      # Evaluated from a string, since the test's own function would take the unquote.
      {{:module, module, _binary, _result}, _binding} =
        Code.eval_string("""
        defmodule Hologram.EntityTest.DerivedMacro do
          defmacro derived_over(name, field, points) do
            quote do
              derived unquote(name), :integer, fn mentors ->
                count(filter(mentors, unquote(field) > unquote(points)))
              end
            end
          end
        end

        defmodule Hologram.EntityTest.InlineEntityFixture211 do
          use Hologram.Entity

          import Hologram.EntityTest.DerivedMacro

          relationship :mentors, [Hologram.Test.Fixtures.Entity.Module34]

          derived_over(:over_2, score, 2)
        end
        """)

      assert {:query, %{filter: [{:score, :>, 2}]}} = module.__derived_definition__(:over_2)
    end

    test "raises on an unquote in the function" do
      code = """
      defmodule Hologram.EntityTest.InlineEntityFixture210 do
        use Hologram.Entity

        relationship :mentors, [Hologram.Test.Fixtures.Entity.Module34]

        for points <- [1, 2] do
          derived :over, :integer, fn mentors ->
            count(filter(mentors, score > unquote(points)))
          end
        end
      end
      """

      assert_error Hologram.CompileError,
                   ~r/^nofile:8: derived field :over in Hologram\.EntityTest\.InlineEntityFixture210 uses unquote - a derived field's function reads a value of the module body through a module attribute, pinned in a query: \^@name$/,
                   fn -> Code.eval_string(code) end
    end

    test "names a field declared in a for by its name when it calls an undefined function" do
      code = """
      defmodule Hologram.EntityTest.InlineEntityFixture212 do
        use Hologram.Entity

        attribute :score, :integer

        for number <- [1, 2] do
          derived :"points_\#{number}", :integer, fn score -> points(score) end
        end
      end
      """

      assert_error Hologram.CompileError,
                   ~r/^nofile:7: derived field :points_1 in Hologram\.EntityTest\.InlineEntityFixture212 calls points\/1 - /,
                   fn -> Code.eval_string(code) end
    end

    test "counts an import of the query stages only a derived field's body calls as used" do
      {_result, diagnostics} =
        Code.with_diagnostics(fn ->
          Code.eval_string("""
          defmodule Hologram.EntityTest.DerivedImportedStage do
            use Hologram.Entity

            import Hologram.Query, only: [count: 1]

            relationship :mentors, [Hologram.Test.Fixtures.Entity.Module34]

            derived :mentor_count, :integer, fn mentors -> count(mentors) end

            allow :read
          end
          """)
        end)

      assert diagnostics == []
    end

    test "counts an import of the query stages below the derived field calling one as used" do
      {_result, diagnostics} =
        Code.with_diagnostics(fn ->
          Code.eval_string("""
          defmodule Hologram.EntityTest.DerivedStageImportedBelow do
            use Hologram.Entity

            relationship :mentors, [Hologram.Test.Fixtures.Entity.Module34]

            derived :mentor_count, :integer, fn mentors -> count(mentors) end

            import Hologram.Query, only: [count: 1]

            allow :read
          end
          """)
        end)

      assert diagnostics == []
    end

    test "counts an import of a query stage as used when a macro importing another function of the name calls it" do
      {_result, diagnostics} =
        Code.with_diagnostics(fn ->
          Code.eval_string("""
          defmodule Hologram.EntityTest.DerivedStageMacro do
            defmacro derived_first do
              import Hologram.Test.Fixtures.Entity.Derived.Module3, only: [take: 2], warn: false

              quote do
                derived :first_mentors,
                        [Hologram.Test.Fixtures.Entity.Module34],
                        fn mentors -> query(take(mentors, 2)) end
              end
            end
          end

          defmodule Hologram.EntityTest.DerivedStageFromMacro do
            use Hologram.Entity

            import Hologram.EntityTest.DerivedStageMacro
            import Hologram.Query, only: [take: 2]

            relationship :mentors, [Hologram.Test.Fixtures.Entity.Module34]

            derived_first()

            allow :read
          end
          """)
        end)

      assert diagnostics == []
    end

    test "names the pin on an argument a derived query compares a field with itself beside" do
      code = """
      defmodule Hologram.EntityTest.InlineEntityFixture175 do
        use Hologram.Entity

        attribute :points, :integer

        relationship :mentors, [Hologram.Test.Fixtures.Entity.Module34]

        derived :higher_count, :integer, fn mentors, points ->
          count(filter(mentors, points >= points))
        end
      end
      """

      assert_error Hologram.CompileError,
                   "nofile:9: points >= points compares points with itself, which only says points isn't nil - a value from the surrounding code is pinned: ^points",
                   fn -> Code.eval_string(code) end
    end

    test "raises on a capture of a zero-arity function of the entity type's own" do
      line = __ENV__.line + 9

      expected_msg =
        "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: derived field :featured in Hologram.EntityTest.InlineEntityFixture167 is a capture of featured/0, which reads no field of the row - an entity's derived field is computed from its row, so name the fields it reads: fn ... -> featured(...) end"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture167 do
          use Hologram.Entity

          derived :featured, :integer, &featured/0
        end
      end
    end

    test "raises on a capture of a zero-arity function of another module" do
      line = __ENV__.line + 9

      expected_msg =
        "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: derived field :constant in Hologram.EntityTest.InlineEntityFixture170 is a capture of Module53.constant/0, which reads no field of the row - an entity's derived field is computed from its row, so name the fields it reads: fn ... -> Module53.constant(...) end"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture170 do
          use Hologram.Entity

          derived :constant, :integer, &Module53.constant/0
        end
      end
    end

    test "raises on a capture of a function with arguments" do
      line = __ENV__.line + 9

      expected_msg =
        "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: derived field :recent in Hologram.EntityTest.InlineEntityFixture171 is a capture of recent/1, which hides the fields it reads - write fn ... -> recent(...) end, naming them in the head"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture171 do
          use Hologram.Entity

          derived :recent, :integer, &recent/1
        end
      end
    end
  end

  describe "describe_inverse/2" do
    test "names the reference column an inverse of a to-one reads" do
      assert describe_inverse(Module26, :messages) ==
               "the channel_id reference of Hologram.Test.Fixtures.Entity.Module28"
    end

    test "names the reference column a single inverse of a unique to-one reads" do
      assert describe_inverse(Module26, :topic) ==
               "the channel_id reference of Hologram.Test.Fixtures.Entity.Module27"
    end

    test "names the to-many relationship an inverse of one reads" do
      assert describe_inverse(Module29, :messages) ==
               "the labels relationship of Hologram.Test.Fixtures.Entity.Module28"
    end
  end

  describe "expand_role/2" do
    test "returns the role name alone when no other role extends it" do
      assert expand_role(Module12, :admin) == [:admin]
    end

    test "returns the roles extending the given one through any number of hops" do
      assert expand_role(Module12, :viewer) == [:admin, :editor, :owner, :viewer]
    end

    test "returns the roles listing the given one among several extended roles" do
      assert expand_role(Module12, :owner) == [:admin, :owner]
    end

    test "returns the role name alone for entity type with no role declarations" do
      assert expand_role(Module1, :owner) == [:owner]
    end
  end

  describe "fill_server_only/1" do
    test "replaces a placeholder in a server-only attribute with its default, or nil with none" do
      stripped = strip_server_only(new(ReadersModule18, reviewed: true))

      assert %ReadersModule18{reviewed: false, steward_id: nil} = fill_server_only(stripped)
    end

    test "keeps a set value" do
      entity = new(Module15, secret_note: "internal", token: "tok_1")

      assert fill_server_only(entity) == entity
    end

    test "leaves a placeholder in another attribute" do
      entity = new(Module15, label: %ServerOnly{__meta__: %{field: :label}}, token: "tok_1")

      assert fill_server_only(entity) == entity
    end
  end

  # IMPORTANT!
  # Each test in this describe block has a related JavaScript test in test/javascript/utils_test.mjs (describe "entityId()")
  # except "returns ids that sort in the order they were made across processes", since a tab makes
  # its ids on one thread.
  # Always update both together.
  describe "generate_id/0" do
    test "returns 22 base62 characters holding the bits of a version 7 UUID" do
      id = generate_id()

      assert id =~ ~r/^[0-9A-Za-z]{22}$/

      assert id_to_uuid(id) =~
               ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
    end

    test "returns a different id on each call" do
      assert generate_id() != generate_id()
    end

    test "embeds the number of milliseconds since the Unix epoch in the leading bits" do
      unix_ms_before = System.system_time(:millisecond)
      id = generate_id()
      unix_ms_after = System.system_time(:millisecond)

      embedded_unix_ms =
        id
        |> id_to_uuid()
        |> String.replace("-", "")
        |> String.slice(0, 12)
        |> String.to_integer(16)

      assert embedded_unix_ms >= unix_ms_before
      assert embedded_unix_ms <= unix_ms_after
    end

    test "returns ids that sort as strings in the order they were made, across milliseconds" do
      ids =
        Enum.map(1..3, fn _index ->
          id = generate_id()
          Process.sleep(2)
          id
        end)

      assert Enum.sort(ids) == ids
    end

    test "returns ids that sort as strings in the order of the calls within one millisecond" do
      ids = Enum.map(1..100, fn _index -> generate_id() end)

      assert ids
             |> Enum.chunk_every(2, 1, :discard)
             |> Enum.all?(fn [previous, current] -> previous < current end)
    end

    test "returns ids that sort in the order they were made across processes" do
      ids =
        Enum.flat_map(1..100, fn _index ->
          [generate_id(), Task.await(Task.async(&generate_id/0))]
        end)

      assert ids
             |> Enum.chunk_every(2, 1, :discard)
             |> Enum.all?(fn [previous, current] -> previous < current end)
    end
  end

  describe "id_to_uuid/1" do
    test "returns the 36-character spelling of the same number" do
      assert id_to_uuid("02y9GOZb4QYpMlaccFSmK2") == "0192f3a0-7b1e-7c2d-9a4b-1f2e3d4c5b6a"
    end

    test "converts the smallest and the largest id" do
      assert id_to_uuid("0000000000000000000000") == "00000000-0000-0000-0000-000000000000"
      assert id_to_uuid("7n42DGM5Tflk9n8mt7Fhc7") == "ffffffff-ffff-ffff-ffff-ffffffffffff"
    end

    test "is undone by uuid_to_id/1" do
      id = generate_id()

      assert uuid_to_id(id_to_uuid(id)) == id
    end

    test "raises on an id past the largest 128-bit number" do
      assert_error ArgumentError,
                   ~s[expected an entity id (22 base62 characters), got: "7n42DGM5Tflk9n8mt7Fhc8"],
                   fn -> id_to_uuid("7n42DGM5Tflk9n8mt7Fhc8") end
    end

    test "raises on the 36-character form" do
      assert_error ArgumentError,
                   ~s[expected an entity id (22 base62 characters), got: "0192f3a0-7b1e-7c2d-9a4b-1f2e3d4c5b6a"],
                   fn -> id_to_uuid("0192f3a0-7b1e-7c2d-9a4b-1f2e3d4c5b6a") end
    end

    test "raises on a value that is not a string" do
      assert_error ArgumentError,
                   "expected an entity id (22 base62 characters), got: 123",
                   fn -> id_to_uuid(123) end
    end
  end

  describe "includable_names/1" do
    test "returns the stored and inverse relationship names, sorted" do
      defmodule IncludableNamesFixture do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module28

        relationship :a, Module1
        relationship :b, [Module28], inverse: channel
        relationship :c, Module1
      end

      assert includable_names(IncludableNamesFixture) == [:a, :b, :c]
    end

    test "returns the names of each kind of relationship" do
      assert includable_names(Module26) == [:messages, :topic]
      assert includable_names(Module28) == [:channel, :labels]
      assert includable_names(Module29) == [:messages]
    end

    test "returns no names for an entity type with no relationships" do
      assert includable_names(Module1) == []
    end
  end

  describe "included?/1" do
    test "returns false for a not-included placeholder" do
      refute included?(%NotIncluded{__meta__: %{field: :project}})
    end

    test "returns true for nil" do
      assert included?(nil)
    end

    test "returns true for a list" do
      assert included?([])
    end

    test "returns true for an entity" do
      assert included?(new(Module2, a: true, b: 5, c: "abc"))
    end

    test "returns true for a server-only placeholder" do
      assert included?(%ServerOnly{__meta__: %{field: :token}})
    end

    test "returns true for a plain value" do
      assert included?("abc")
    end
  end

  describe "inverse_relationship/2" do
    test "describes an inverse set of a to-one" do
      assert inverse_relationship(Module26, :messages) == %{
               forward: :channel,
               reference?: true,
               sort: :position,
               target: Module28,
               to_many?: true
             }
    end

    test "describes a single inverse of a unique to-one" do
      assert inverse_relationship(Module26, :topic) == %{
               forward: :channel,
               reference?: true,
               sort: [],
               target: Module27,
               to_many?: false
             }
    end

    test "describes an inverse set of a to-many" do
      assert inverse_relationship(Module29, :messages) == %{
               forward: :labels,
               reference?: false,
               sort: [],
               target: Module28,
               to_many?: true
             }
    end

    test "describes an inverse set of a to-one of the type's own" do
      assert inverse_relationship(Module30, :replies) == %{
               forward: :parent,
               reference?: true,
               sort: :body,
               target: Module30,
               to_many?: true
             }
    end

    test "describes an inverse set of a to-many of the type's own" do
      assert inverse_relationship(Module30, :followers) == %{
               forward: :follows,
               reference?: false,
               sort: [],
               target: Module30,
               to_many?: true
             }
    end

    test "returns nil for a stored relationship" do
      assert inverse_relationship(Module28, :channel) == nil
    end
  end

  describe "inverses_of_to_many/3" do
    test "returns the inverses reversing the given to-many" do
      assert inverses_of_to_many(Module29, Module28, "labels") == [:messages]
    end

    test "returns the inverses reversing a to-many of the type's own" do
      assert inverses_of_to_many(Module30, Module30, "follows") == [:followers]
    end

    test "returns nothing for a to-many of another type" do
      assert inverses_of_to_many(Module29, Module3, "labels") == []
    end

    test "returns nothing for a name the type declares no to-many under" do
      assert inverses_of_to_many(Module29, Module28, "tags") == []
    end

    test "returns nothing for an inverse of a to-one" do
      assert inverses_of_to_many(Module26, Module28, "channel") == []
    end
  end

  describe "loadable_names/1" do
    test "returns the relationship, inverse and derived field names, sorted" do
      assert loadable_names(Module32) == [
               :first_message,
               :first_messages,
               :message_count,
               :messages,
               :recent_messages
             ]
    end

    test "returns the relationship names of an entity type with no derived fields" do
      assert loadable_names(Module28) == [:channel, :labels]
    end
  end

  describe "merge_copies/2" do
    test "takes a derived field the kept copy did not include from the other copy" do
      channel = Module32.new(name: "general")

      merged = merge_copies(channel, %{channel | message_count: 3})

      assert merged.message_count == 3
    end

    test "takes a relationship the kept copy did not include from the other copy" do
      message = Module28.new(body: "hi", position: 1)
      label = Module29.new(name: "urgent")

      merged = merge_copies(label, %{label | messages: [message]})

      assert merged.messages == [message]
    end

    test "keeps a relationship the kept copy included" do
      message = Module28.new(body: "hi", position: 1)
      label = Module29.new(name: "urgent")

      merged = merge_copies(%{label | messages: []}, %{label | messages: [message]})

      assert merged.messages == []
    end

    test "keeps the kept copy's values" do
      label = Module29.new(name: "urgent")

      merged = merge_copies(label, %{label | name: "renamed"})

      assert merged.name == "urgent"
    end
  end

  describe "new/1" do
    test "builds the struct the engine builds for the type" do
      entity = Module2.new(c: "text_4")

      assert is_struct(entity, Module2)

      assert entity.id =~ ~r/^[0-9A-Za-z]{22}$/

      assert entity.a == false
      assert entity.c == "text_4"
      assert entity.created_at == nil
    end

    test "accepts values as a map" do
      assert Module2.new(%{c: "text_5"}).c == "text_5"
    end

    test "takes no values" do
      entity = Module1.new()

      assert is_struct(entity, Module1)

      assert entity.id =~ ~r/^[0-9A-Za-z]{22}$/
    end

    test "builds a job through its own type" do
      assert JobModule1.new().status == :queued
    end

    # An override reaches the generated constructor through super, which is resolved by Elixir
    # before the compiler sees the module - so it transpiles to an ordinary private call and the
    # override applies in the browser as well as on the server.
    test "lets an entity type override the generated constructor" do
      defmodule InlineConstructorFixture1 do
        use Hologram.Entity

        attribute :a, :string

        @spec new(keyword) :: struct
        def new(values), do: super(Keyword.put(values, :a, "overridden"))
      end

      assert InlineConstructorFixture1.new(a: "given").a == "overridden"
      assert InlineConstructorFixture1.new().a == "overridden"
    end

    # The spec is written in __using__ and names a type generated in __before_compile__ - legal,
    # because types are resolved at module end rather than where they are mentioned.
    test "is typed as answering the entity type's own struct" do
      {:ok, specs} = Code.Typespec.fetch_specs(Module1)

      forms_by_name = Map.new(specs)

      [form] = Map.fetch!(forms_by_name, {:new, 1})

      quoted_spec = Code.Typespec.spec_to_quoted(:new, form)

      assert Macro.to_string(quoted_spec) ==
               "new(%{optional(atom()) => any()} | keyword()) :: t()"
    end

    test "refuses what the engine refuses, in its words" do
      expected_msg =
        "relationship :c of Hologram.Test.Fixtures.Entity.Module3 cannot be assigned at construction - set a to-one reference via the :c_id field, to-many edges via add_relationship"

      assert_error MisuseError, expected_msg, fn ->
        Module3.new(c: "id_2")
      end
    end
  end

  describe "new/2" do
    test "returns a struct of the given entity type with a generated id and nil system timestamps" do
      entity = new(Module1)

      assert is_struct(entity, Module1)

      assert entity.id =~ ~r/^[0-9A-Za-z]{22}$/

      assert entity.created_at == nil
      assert entity.updated_at == nil
    end

    test "leaves a derived field at the sentinel" do
      assert new(Module33, body: "hi").later_count == %NotIncluded{
               __meta__: %{field: :later_count}
             }
    end

    test "applies declared defaults to absent attributes" do
      entity = new(Module2)

      assert entity.a == false
      assert entity.b == nil
      assert entity.c == nil
    end

    test "keeps given attribute values over declared defaults" do
      assert new(Module2, %{a: true}).a == true
    end

    test "accepts values as a map" do
      assert new(Module2, %{c: "text_1"}).c == "text_1"
    end

    test "accepts values as a keyword list" do
      assert new(Module2, c: "text_2").c == "text_2"
    end

    test "keeps a given id" do
      assert new(Module2, %{id: "id_1"}).id == "id_1"
    end

    test "sets given to-one relationship references" do
      assert new(Module3, %{c_id: "id_2"}).c_id == "id_2"
    end

    test "builds a job queued, with nothing recorded of a run" do
      job = new(JobModule1)

      assert job.status == :queued
      assert job.actor_id == nil
      assert job.error == nil
    end

    test "raises on a role grant" do
      expected_msg = "role grants are written only through grant_role/revoke_role"

      assert_error MisuseError, expected_msg, fn ->
        new(Hologram.Auth.RoleGrant)
      end
    end

    test "raises on an assigned inverse value" do
      expected_msg =
        "relationship :messages of Hologram.Test.Fixtures.Entity.Module26 cannot be assigned at construction - it is an inverse that reads the channel_id reference of Hologram.Test.Fixtures.Entity.Module28, so write that instead"

      assert_error MisuseError, expected_msg, fn -> new(Module26, messages: []) end
    end

    test "raises on an assigned relationship value" do
      expected_msg =
        "relationship :c of Hologram.Test.Fixtures.Entity.Module3 cannot be assigned at construction - set a to-one reference via the :c_id field, to-many edges via add_relationship"

      assert_error MisuseError, expected_msg, fn ->
        new(Module3, %{c: "id_2"})
      end
    end

    test "raises on an assigned job status" do
      expected_msg =
        ":status of Hologram.Test.Fixtures.Job.Module1 is set by the framework - a job is enqueued as queued, and the worker records the rest"

      assert_error MisuseError, expected_msg, fn ->
        new(JobModule1, %{status: :done})
      end
    end

    test "raises on an assigned job actor" do
      expected_msg =
        ":actor_id of Hologram.Test.Fixtures.Job.Module1 is set by the framework - a job is enqueued as queued, and the worker records the rest"

      assert_error MisuseError, expected_msg, fn ->
        new(JobModule1, %{actor_id: "02wTiQpCtbKJxz7pUTfNFB"})
      end
    end

    test "raises on an assigned job actor entity" do
      expected_msg =
        ":actor of Hologram.Test.Fixtures.Job.Module1 is set by the framework - a job is enqueued as queued, and the worker records the rest"

      assert_error MisuseError, expected_msg, fn ->
        new(JobModule1, %{actor: nil})
      end
    end

    test "raises on an assigned job actor kind" do
      expected_msg =
        ":actor_kind of Hologram.Test.Fixtures.Job.Module1 is set by the framework - a job is enqueued as queued, and the worker records the rest"

      assert_error MisuseError, expected_msg, fn ->
        new(JobModule1, %{actor_kind: :server})
      end
    end

    test "raises on a job field the framework sets before a relationship" do
      defmodule InlineJobFixture1 do
        use Hologram.Job

        relationship :d, Module1, optional: true

        @impl Hologram.Job
        def run(_job), do: :ok
      end

      expected_msg =
        ":status of Hologram.EntityTest.InlineJobFixture1 is set by the framework - a job is enqueued as queued, and the worker records the rest"

      assert_error MisuseError, expected_msg, fn ->
        new(InlineJobFixture1, %{d: nil, status: :done})
      end
    end

    test "raises on a derived field" do
      expected_msg =
        ":message_count is a derived field of Hologram.Test.Fixtures.Entity.Module32 - it's computed from its definition, so it's read-only"

      assert_error MisuseError, expected_msg, fn ->
        new(Module32, message_count: 3)
      end
    end

    test "raises on an undeclared field" do
      error = assert_raise KeyError, "key :zzz not found", fn -> new(Module2, %{zzz: 1}) end

      assert error.key == :zzz
      assert error.term == nil
    end

    test "raises for a key that isn't an atom" do
      error = assert_raise KeyError, fn -> new(Module2, %{"c" => "text_1"}) end

      assert error.key == "c"
    end

    # A map holds an integer key before an atom one.
    test "names the undeclared field a map of the values holds first" do
      for values <- [%{:zzz => 1, 7 => 2}, [{:zzz, 1}, {7, 2}], [{7, 2}, {:zzz, 1}]] do
        error = assert_raise KeyError, fn -> new(Module2, values) end

        assert error.key == 7
      end
    end
  end

  describe "path_target/2" do
    test "follows one relationship" do
      assert path_target(Module3, [:b]) == Module2
    end

    test "follows several relationships" do
      assert path_target(Module5, [:a, :b]) == Module2
    end

    test "follows a to-one and then an inverse set" do
      assert path_target(Module28, [:channel, :messages]) == Module28
    end

    test "follows a to-many" do
      assert path_target(Module28, [:labels, :messages]) == Module28
    end

    test "follows the rows of a type pointing at a row, and a relationship from them" do
      assert path_target(Module26, [{Module28, :channel}, :labels]) == Module29
    end
  end

  # The taken policy is the shared fixture rather than an inline module: this file imports
  # Hologram.Entity, and a nested defmodule with use Hologram.Policy inherits that import,
  # which collides on role/1 and allow/1.
  describe "policy/1" do
    test "takes the roles and rules of the given policy module" do
      defmodule TakingEntityFixture do
        use Hologram.Entity

        policy Hologram.Test.Fixtures.Policy.Shared.Module1
      end

      assert TakingEntityFixture.__roles__() == [{:viewer, []}]
      assert TakingEntityFixture.__policies__() == [{:read, :viewer, nil, [], nil, nil}]
    end

    test "keeps the entity's own declarations beside the taken ones, taken first" do
      defmodule CoexistEntityFixture do
        use Hologram.Entity

        policy Hologram.Test.Fixtures.Policy.Shared.Module1

        role :owner

        allow :delete, to: :owner
      end

      assert CoexistEntityFixture.__roles__() == [{:owner, []}, {:viewer, []}]

      assert CoexistEntityFixture.__policies__() == [
               {:read, :viewer, nil, [], nil, nil},
               {:delete, :owner, nil, [], nil, nil}
             ]
    end

    test "contributes roles that a locally declared extends option can name" do
      defmodule ExtendsEntityFixture do
        use Hologram.Entity

        policy Hologram.Test.Fixtures.Policy.Shared.Module1

        role :owner, extends: :viewer
      end

      assert ExtendsEntityFixture.__roles__() == [{:owner, [extends: :viewer]}, {:viewer, []}]
    end
  end

  describe "related_type/2" do
    test "a to-one's target" do
      assert related_type(Module28, :channel) == Module26
    end

    test "a to-many's element type" do
      assert related_type(Module28, :labels) == Module29
    end

    test "an inverse set's target" do
      assert related_type(Module26, :messages) == Module28
    end

    test "an inverse set of a to-many's target" do
      assert related_type(Module29, :messages) == Module28
    end

    test "a single inverse's target" do
      assert related_type(Module26, :topic) == Module27
    end

    test "the type of the rows pointing at a row, with the name of its to-one" do
      assert related_type(Module26, {Module28, :channel}) == Module28
    end
  end

  describe "relationship/3" do
    test "keeps options read from module attributes" do
      defmodule AttributeOptionsFixture do
        use Hologram.Entity

        @optional true

        relationship :owner, Module1, optional: @optional
      end

      assert AttributeOptionsFixture.__relationships__() == [{:owner, Module1, [optional: true]}]
    end

    test "refuses a relationship option naming entity vocabulary with an atom" do
      code = """
      defmodule Hologram.EntityTest.AtomInverseFixture do
        use Hologram.Entity

        relationship :owners, [Hologram.Test.Fixtures.Entity.Module1], inverse: :owner
      end
      """

      assert_error Hologram.CompileError,
                   "nofile:4: inverse names the relationship it reverses with a bare name, got: :owner - write owner",
                   fn -> Code.eval_string(code) end
    end
  end

  describe "resolve_relationships/2" do
    test "fills a placeholder target in with the given user entity type" do
      declared = [
        {:actor, :user_entity, [optional: true]},
        {:owner, Module1, []},
        {:tags, [Module2], []}
      ]

      assert resolve_relationships(declared, Module14) == [
               {:actor, Module14, [optional: true]},
               {:owner, Module1, []},
               {:tags, [Module2], []}
             ]
    end

    test "leaves out a relationship with a placeholder target without a user entity type" do
      declared = [{:actor, :user_entity, [optional: true]}, {:owner, Module1, []}]

      assert resolve_relationships(declared, nil) == [{:owner, Module1, []}]
    end
  end

  describe "role/2" do
    test "unifies an identical re-declaration" do
      defmodule InlineRoleFixture1 do
        use Hologram.Entity

        role :owner, granted_to: :creator
        role :owner, granted_to: :creator
      end

      assert InlineRoleFixture1.__roles__() == [{:owner, [granted_to: :creator]}]
    end

    test "unifies a re-declaration written with the options in a different order" do
      defmodule InlineRoleFixture2 do
        use Hologram.Entity

        role :editor
        role :owner, extends: :editor, granted_to: :creator
        role :owner, granted_to: :creator, extends: :editor
      end

      assert InlineRoleFixture2.__roles__() == [
               {:editor, []},
               {:owner, [extends: [:editor], granted_to: :creator]}
             ]
    end

    test "unions the extends targets of several declarations" do
      defmodule InlineRoleFixture3 do
        use Hologram.Entity

        role :editor
        role :viewer
        role :owner, extends: :viewer
        role :owner, extends: :editor
      end

      assert InlineRoleFixture3.__roles__() == [
               {:editor, []},
               {:owner, [extends: [:editor, :viewer]]},
               {:viewer, []}
             ]
    end

    test "keeps granted_to declared by one declaration and unmentioned by the other" do
      defmodule InlineRoleFixture4 do
        use Hologram.Entity

        role :owner, granted_to: :creator
        role :owner, extends: :editor
        role :editor
      end

      assert InlineRoleFixture4.__roles__() == [
               {:editor, []},
               {:owner, [extends: [:editor], granted_to: :creator]}
             ]
    end

    test "lets the last declaration mentioning granted_to switch the grant off" do
      defmodule InlineRoleFixture5 do
        use Hologram.Entity

        role :owner, granted_to: :creator
        role :owner, granted_to: nil
      end

      assert InlineRoleFixture5.__roles__() == [{:owner, []}]
    end

    test "lets the last declaration mentioning granted_to switch the grant on" do
      defmodule InlineRoleFixture6 do
        use Hologram.Entity

        role :owner, granted_to: nil
        role :owner, granted_to: :creator
      end

      assert InlineRoleFixture6.__roles__() == [{:owner, [granted_to: :creator]}]
    end

    test "accepts a lone granted_to: nil declaration" do
      defmodule InlineRoleFixture7 do
        use Hologram.Entity

        role :owner, granted_to: nil
      end

      assert InlineRoleFixture7.__roles__() == [{:owner, []}]
    end

    test "merges a role reached through a policy with a local declaration of the same name" do
      defmodule PolicyRoleEntityFixture do
        use Hologram.Entity

        policy Hologram.Test.Fixtures.Policy.Shared.Module1

        role :viewer, granted_to: :creator
      end

      assert PolicyRoleEntityFixture.__roles__() == [{:viewer, [granted_to: :creator]}]
    end

    test "validates a re-declaration of a role already declared" do
      expected_msg =
        "invalid granted_to option false for role :owner in Hologram.EntityTest.InlineRoleFixture8 - the granted_to option must be :creator or nil"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineRoleFixture8 do
          use Hologram.Entity

          role :owner, granted_to: :creator
          role :owner, granted_to: false
        end
      end
    end
  end

  describe "server_only?/1" do
    test "returns true for a server-only placeholder" do
      assert server_only?(%ServerOnly{__meta__: %{field: :token}})
    end

    test "returns false for nil" do
      refute server_only?(nil)
    end

    test "returns false for a list" do
      refute server_only?([])
    end

    test "returns false for an entity" do
      refute server_only?(new(Module2, a: true, b: 5, c: "abc"))
    end

    test "returns false for a not-included placeholder" do
      refute server_only?(%NotIncluded{__meta__: %{field: :project}})
    end

    test "returns false for a plain value" do
      refute server_only?("abc")
    end
  end

  describe "server_only_attribute_names/1" do
    test "returns the server-only attribute names sorted" do
      assert server_only_attribute_names(Module15) == [:secret_note, :token]
    end

    test "returns empty list for an entity type without server-only attributes" do
      assert server_only_attribute_names(Module2) == []
    end
  end

  describe "server_only_placeholder_field/2" do
    test "returns the attribute holding the placeholder" do
      values = %{label: "Report", token: %ServerOnly{__meta__: %{field: :token}}}

      assert server_only_placeholder_field(Module15, values) == :token
    end

    test "returns the reference field holding the placeholder in a struct" do
      entity = new(Module3, b_id: %ServerOnly{__meta__: %{field: :b_id}})

      assert server_only_placeholder_field(Module3, entity) == :b_id
    end

    test "returns nil when no field holds one" do
      assert server_only_placeholder_field(Module15, new(Module15)) == nil
    end
  end

  describe "strip_server_only/1" do
    test "replaces every server-only value with the sentinel, leaving the rest untouched" do
      entity = new(Module15, label: "Report", secret_note: "internal", token: "tok_9xK2")

      stripped = strip_server_only(entity)

      assert stripped.secret_note == %ServerOnly{__meta__: %{field: :secret_note}}
      assert stripped.token == %ServerOnly{__meta__: %{field: :token}}
      assert stripped.label == "Report"
      assert stripped.id == entity.id
    end

    test "returns an entity type without server-only attributes unchanged" do
      entity = new(Module2, a: true, b: 5, c: "abc")

      assert strip_server_only(entity) == entity
    end
  end

  describe "strip_server_only_deep/1" do
    test "strips entity structs nested in lists" do
      entity = new(Module15, label: "Report", token: "tok_A1")

      assert strip_server_only_deep([[entity], []]) == [[strip_server_only(entity)], []]
    end

    test "strips an entity struct held in a relationship embed field" do
      child = new(Module15, token: "tok_B2")
      parent = %Module13{parent: child}

      assert strip_server_only_deep(parent) == %Module13{parent: strip_server_only(child)}
    end

    test "strips an entity struct nested in a map inside a non-entity struct" do
      entity = new(Module15, token: "tok_C3")
      action = %Action{name: :save, params: %{row: entity}}

      expected_params = %{row: strip_server_only(entity)}

      assert strip_server_only_deep(action) == %Action{name: :save, params: expected_params}
    end

    test "strips entity structs held in an improper list, its last tail among them" do
      entity_1 = new(Module15, token: "tok_E5")
      entity_2 = new(Module15, token: "tok_F6")

      assert strip_server_only_deep([entity_1 | entity_2]) ==
               [strip_server_only(entity_1) | strip_server_only(entity_2)]
    end

    test "strips an entity struct used as a map key" do
      entity = new(Module15, label: "Report", token: "tok_D4")

      assert strip_server_only_deep(%{entity => "held"}) == %{strip_server_only(entity) => "held"}
    end

    test "returns a value struct unchanged" do
      datetime = ~U[2026-01-01 00:00:00Z]

      assert strip_server_only_deep(datetime) == datetime
    end

    test "returns a term holding no entity structs unchanged" do
      term = %{a: [1, {:b, "c"}], d: nil}

      assert strip_server_only_deep(term) == term
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "strips an entity struct held in a native record value" do
        entity = new(Module15, label: "Report", token: "tok_G7")
        record = :records.create(:nr, :row, [entity: entity, n: 1], %{is_exported: false})

        expected =
          :records.create(:nr, :row, [entity: strip_server_only(entity), n: 1], %{
            is_exported: false
          })

        assert strip_server_only_deep(record) === expected
      end
    end
  end

  describe "system_attributes/0" do
    test "returns the attributes every entity type has" do
      assert system_attributes() == [
               {:created_at, :datetime, []},
               {:id, :id, []},
               {:server_created_at, :datetime, []},
               {:server_created_seq, :integer, []},
               {:server_updated_at, :datetime, []},
               {:server_updated_seq, :integer, []},
               {:updated_at, :datetime, []}
             ]
    end
  end

  describe "t/0" do
    test "types a declared enum attribute as its declared values" do
      assert struct_field_types(Module4) == %{
               __meta__: "Hologram.Entity.Metadata.t()",
               a: "Date.t() | nil",
               b: "DateTime.t() | nil",
               c: ":x | :y | nil",
               created_at: "DateTime.t() | nil",
               server_created_at: "DateTime.t() | nil",
               server_created_seq: "integer() | nil",
               server_updated_at: "DateTime.t() | nil",
               server_updated_seq: "integer() | nil",
               d: "float() | nil",
               id: "Hologram.Entity.id() | nil",
               updated_at: "DateTime.t() | nil"
             }
    end

    # The self-reference reads back as a bare t() rather than as the module's own name - that is
    # how Erlang stores a type naming the module it is defined in, not something to correct.
    test "types a self-referencing relationship as the entity type's own type" do
      assert struct_field_types(Module5) == %{
               __meta__: "Hologram.Entity.Metadata.t()",
               a:
                 "Hologram.Test.Fixtures.Entity.Module3.t() | Hologram.Entity.NotIncluded.t() | nil",
               a_id: "Hologram.Entity.id() | nil",
               b: "t() | Hologram.Entity.NotIncluded.t() | nil",
               b_id: "Hologram.Entity.id() | nil",
               created_at: "DateTime.t() | nil",
               server_created_at: "DateTime.t() | nil",
               server_created_seq: "integer() | nil",
               server_updated_at: "DateTime.t() | nil",
               server_updated_seq: "integer() | nil",
               id: "Hologram.Entity.id() | nil",
               updated_at: "DateTime.t() | nil"
             }
    end

    test "types a job's actor as any struct, since its target isn't known while the job compiles" do
      types = struct_field_types(JobModule1)

      assert types.actor == "struct() | Hologram.Entity.NotIncluded.t() | nil"
      assert types.actor_id == "Hologram.Entity.id() | nil"
    end

    test "types an inverse set as a list and a single inverse as one row or nil" do
      assert struct_field_types(Module26) == %{
               __meta__: "Hologram.Entity.Metadata.t()",
               created_at: "DateTime.t() | nil",
               server_created_at: "DateTime.t() | nil",
               server_created_seq: "integer() | nil",
               server_updated_at: "DateTime.t() | nil",
               server_updated_seq: "integer() | nil",
               id: "Hologram.Entity.id() | nil",
               messages:
                 "[Hologram.Test.Fixtures.Entity.Module28.t()] | Hologram.Entity.NotIncluded.t()",
               name: "String.t() | nil",
               topic:
                 "Hologram.Test.Fixtures.Entity.Module27.t() | Hologram.Entity.NotIncluded.t() | nil",
               updated_at: "DateTime.t() | nil"
             }
    end

    test "types a derived field as its declared type or the sentinel" do
      assert struct_field_types(Module33) == %{
               __meta__: "Hologram.Entity.Metadata.t()",
               body: "String.t() | nil",
               channel:
                 "Hologram.Test.Fixtures.Entity.Module32.t() | Hologram.Entity.NotIncluded.t() | nil",
               channel_id: "Hologram.Entity.id() | nil",
               channel_name: "String.t() | Hologram.Entity.NotIncluded.t() | nil",
               created_at: "DateTime.t() | nil",
               server_created_at: "DateTime.t() | nil",
               server_created_seq: "integer() | nil",
               server_updated_at: "DateTime.t() | nil",
               server_updated_seq: "integer() | nil",
               id: "Hologram.Entity.id() | nil",
               later_count: "integer() | Hologram.Entity.NotIncluded.t() | nil",
               position: "integer() | nil",
               tier: ":low | :high | Hologram.Entity.NotIncluded.t() | nil",
               updated_at: "DateTime.t() | nil"
             }
    end

    test "types a derived set as a list of rows or the sentinel" do
      types = struct_field_types(Module32)

      assert types.recent_messages ==
               "[Hologram.Test.Fixtures.Entity.Module33.t()] | Hologram.Entity.NotIncluded.t()"
    end

    test "types a derived row as one row, the sentinel or nil" do
      types = struct_field_types(Module32)

      assert types.first_message ==
               "Hologram.Test.Fixtures.Entity.Module33.t() | Hologram.Entity.NotIncluded.t() | nil"
    end

    test "types a server-only attribute as admitting its sentinel" do
      assert struct_field_types(Module15) == %{
               __meta__: "Hologram.Entity.Metadata.t()",
               created_at: "DateTime.t() | nil",
               server_created_at: "DateTime.t() | nil",
               server_created_seq: "integer() | nil",
               server_updated_at: "DateTime.t() | nil",
               server_updated_seq: "integer() | nil",
               id: "Hologram.Entity.id() | nil",
               label: "String.t() | nil",
               secret_note: "String.t() | Hologram.Entity.ServerOnly.t() | nil",
               token: "String.t() | Hologram.Entity.ServerOnly.t() | nil",
               updated_at: "DateTime.t() | nil"
             }
    end

    test "types declared attributes from the types their declarations name" do
      assert struct_field_types(Module2) == %{
               __meta__: "Hologram.Entity.Metadata.t()",
               a: "boolean() | nil",
               b: "integer() | nil",
               c: "String.t() | nil",
               created_at: "DateTime.t() | nil",
               server_created_at: "DateTime.t() | nil",
               server_created_seq: "integer() | nil",
               server_updated_at: "DateTime.t() | nil",
               server_updated_seq: "integer() | nil",
               id: "Hologram.Entity.id() | nil",
               updated_at: "DateTime.t() | nil"
             }
    end

    test "types relationship fields from the entity types they target" do
      assert struct_field_types(Module3) == %{
               __meta__: "Hologram.Entity.Metadata.t()",
               a: "[Hologram.Test.Fixtures.Entity.Module2.t()] | Hologram.Entity.NotIncluded.t()",
               b:
                 "Hologram.Test.Fixtures.Entity.Module2.t() | Hologram.Entity.NotIncluded.t() | nil",
               b_id: "Hologram.Entity.id() | nil",
               c:
                 "Hologram.Test.Fixtures.Entity.Module1.t() | Hologram.Entity.NotIncluded.t() | nil",
               c_id: "Hologram.Entity.id() | nil",
               created_at: "DateTime.t() | nil",
               server_created_at: "DateTime.t() | nil",
               server_created_seq: "integer() | nil",
               server_updated_at: "DateTime.t() | nil",
               server_updated_seq: "integer() | nil",
               id: "Hologram.Entity.id() | nil",
               updated_at: "DateTime.t() | nil"
             }
    end

    test "types the framework's own names for an entity struct, an entity id and an entity operation" do
      {:ok, types} = Code.Typespec.fetch_types(Hologram.Entity)

      sources =
        Enum.map(types, fn {_kind, type} ->
          Macro.to_string(Code.Typespec.type_to_quoted(type))
        end)

      assert Enum.sort(sources) == [
               "id() :: String.t()",
               "operation() :: atom() | {atom(), atom() | [atom()]}",
               "t() :: struct()"
             ]
    end

    test "types the metadata and system attribute fields on an entity type declaring nothing" do
      assert struct_field_types(Module1) == %{
               __meta__: "Hologram.Entity.Metadata.t()",
               created_at: "DateTime.t() | nil",
               server_created_at: "DateTime.t() | nil",
               server_created_seq: "integer() | nil",
               server_updated_at: "DateTime.t() | nil",
               server_updated_seq: "integer() | nil",
               id: "Hologram.Entity.id() | nil",
               updated_at: "DateTime.t() | nil"
             }
    end
  end

  describe "uuid_to_id/1" do
    test "returns the entity id spelling of the same number" do
      assert uuid_to_id("0192f3a0-7b1e-7c2d-9a4b-1f2e3d4c5b6a") == "02y9GOZb4QYpMlaccFSmK2"
    end

    test "converts the smallest and the largest UUID" do
      assert uuid_to_id("00000000-0000-0000-0000-000000000000") == "0000000000000000000000"
      assert uuid_to_id("ffffffff-ffff-ffff-ffff-ffffffffffff") == "7n42DGM5Tflk9n8mt7Fhc7"
    end

    test "is undone by id_to_uuid/1" do
      uuid = id_to_uuid(generate_id())

      assert id_to_uuid(uuid_to_id(uuid)) == uuid
    end

    test "raises on an uppercase UUID" do
      assert_error ArgumentError,
                   ~s(expected a lowercase 8-4-4-4-12 UUID, got: "0192F3A0-7B1E-7C2D-9A4B-1F2E3D4C5B6A"),
                   fn -> uuid_to_id("0192F3A0-7B1E-7C2D-9A4B-1F2E3D4C5B6A") end
    end

    test "raises on an entity id" do
      assert_error ArgumentError,
                   ~s(expected a lowercase 8-4-4-4-12 UUID, got: "02y9GOZb4QYpMlaccFSmK2"),
                   fn -> uuid_to_id("02y9GOZb4QYpMlaccFSmK2") end
    end

    test "raises on a value that is not a string" do
      assert_error ArgumentError, "expected a lowercase 8-4-4-4-12 UUID, got: nil", fn ->
        uuid_to_id(nil)
      end
    end
  end

  describe "validate/1" do
    test "returns :ok for a valid entity struct" do
      entity = new(Module10, count: 5)

      assert validate(entity) == :ok
    end

    test "reports violations grouped by field name" do
      entity = new(Module2, b: "nope")

      assert validate(entity) == {:error, %{b: [{:type, :integer}], c: [:required]}}
    end

    test "accumulates multiple reasons per field" do
      entity = new(Module10, count: 5, handle: "A?")

      assert {:error, %{handle: [format_reason, {:min_length, 3}]}} = validate(entity)

      assert {:format, format} = format_reason
      assert Regex.source(format) == "^[a-z_]+$"
    end

    test "reports missing required reference" do
      entity = new(Module3)

      assert validate(entity) == {:error, %{c_id: [:required]}}
    end

    test "judges the placeholder in a server-only attribute as its default" do
      entity = new(ReadersModule18)

      assert validate(%{entity | reviewed: %ServerOnly{__meta__: %{field: :reviewed}}}) == :ok
    end

    test "judges the placeholder in a server-only attribute with no default as nil" do
      entity = strip_server_only(new(Module15))

      assert validate(entity) == {:error, %{token: [:required]}}
    end

    test "reports a server-only attribute the struct doesn't have as required" do
      entity =
        Module15
        |> new(token: "tok_1")
        |> Map.delete(:token)

      assert validate(entity) == {:error, %{token: [:required]}}
    end
  end

  describe "validate/2" do
    test "returns :ok for valid changes given as a keyword list" do
      assert validate(Module10, count: 5) == :ok
    end

    test "does not require absent fields" do
      assert validate(Module2, %{}) == :ok
    end

    test "reports violations grouped by field name" do
      assert validate(Module10, %{count: 0, username: 5}) ==
               {:error, %{count: [{:min, 1}], username: [{:type, :string}]}}
    end

    test "reports nil for non-optional attribute as required" do
      assert validate(Module2, %{c: nil}) == {:error, %{c: [:required]}}
    end
  end
end
