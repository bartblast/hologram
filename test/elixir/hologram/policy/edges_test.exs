defmodule Hologram.Policy.EdgesTest do
  # async: false - the index cache is one persistent term for the whole node, and proving it is
  # READ means standing a value in it that is not the real index. Every concurrent read of the index
  # would see that value while it stands.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Policy.Edges

  alias Hologram.Auth.RoleGrant
  alias Hologram.Entity.Model
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module17
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module41
  alias Hologram.Test.Fixtures.Entity.Module42
  alias Hologram.Test.Fixtures.Policy
  alias Hologram.Test.Fixtures.Policy.Readers.Module21, as: ReadersModule21
  alias Hologram.Test.Fixtures.Policy.Readers.Module24, as: ReadersModule24
  alias Hologram.Test.Fixtures.Policy.Readers.Module28, as: ReadersModule28
  alias Hologram.Test.Fixtures.Role
  alias Hologram.Test.Fixtures.Sync.Lens.Related

  @index_key {Hologram.Policy.Edges, :index}

  @index_without_verdicts_key {Hologram.Policy.Edges, :index_without_verdicts}

  @stale_data_model_msg "the code changed since the last compile that validated the data model - fix the compile error, if there is one, and save again"

  describe "derive/1" do
    # A derived field has no column - the rows and attributes its definition reads are what a change
    # to it is a change to.
    test "derives the data a derived field in a condition reads through its definition" do
      assert derive([Module42]) == %{
               {Module42, :read} => [
                 {:attributes, [:note_id]},
                 {:relationship_attributes, [:note], Module41, [:public]}
               ],
               {Module42, :update} => [{:attributes, [:caption]}]
             }
    end

    test "derives the full edge list per operation for a policy-declaring model" do
      assert derive([Policy.Module1]) == %{
               {Policy.Module1, :archive} => [{:attributes, [:author_id]}],
               {Policy.Module1, :delete} => [
                 {:attributes, [:parent_id]},
                 {:relationship_grants, [:parent], Policy.Module2, [:admin]}
               ],
               {Policy.Module1, :grant_role} => [{:own_grants, [:owner]}],
               {Policy.Module1, {:grant_role, :editor}} => [{:own_grants, [:owner]}],
               {Policy.Module1, {:grant_role, :owner}} => [{:own_grants, [:owner]}],
               {Policy.Module1, :publish} => [
                 {:attributes, [:parent_id]},
                 {:relationship_attributes, [:parent], Policy.Module2, [:public]}
               ],
               {Policy.Module1, :read} => [
                 {:attributes, [:public]},
                 {:own_grants, [:viewer]},
                 {:type_grants, Policy.Module2, [:admin]}
               ],
               {Policy.Module1, :revoke_role} => [{:own_grants, [:owner]}],
               {Policy.Module1, {:revoke_role, :editor}} => [{:own_grants, [:owner]}],
               {Policy.Module1, {:revoke_role, :owner}} => [{:own_grants, [:owner]}],
               {Policy.Module1, :update} => [
                 {:attributes, [:priority]},
                 {:own_grants, [:editor, :owner]}
               ],
               {Policy.Module1, {:update, :author}} => [{:attributes, [:author_id]}],
               {Policy.Module1, {:update, :parent}} => [
                 {:attributes, [:parent_id]},
                 {:relationship_attributes, [:parent], Policy.Module2, [:public]}
               ],
               {Policy.Module1, {:verdicts}} => [
                 {:attributes, [:parent_id, :priority]},
                 {:own_grants, [:editor, :owner]},
                 {:relationship_attributes, [:parent], Policy.Module2, [:public]}
               ]
             }
    end

    test "derives the edges a path in a condition reads" do
      defmodule PathFixture1 do
        use Hologram.Entity

        relationship :b, Module3

        allow :read, when: b.c_id == nil
      end

      assert derive([PathFixture1]) == %{
               {PathFixture1, :read} => [
                 {:attributes, [:b_id]},
                 {:relationship_attributes, [:b], Module3, [:c_id]}
               ]
             }
    end

    # Each reference field the path is followed through is an edge of its own, so a related row
    # moving to another one re-evaluates what leans on it.
    test "derives the edges of a path through two relationships" do
      defmodule PathFixture2 do
        use Hologram.Entity

        relationship :d, Module3

        allow :read, when: d.b.a == true
      end

      assert derive([PathFixture2]) == %{
               {PathFixture2, :read} => [
                 {:attributes, [:d_id]},
                 {:relationship_attributes, [:d], Module3, [:b_id]},
                 {:relationship_attributes, [:d, :b], Module2, [:a]}
               ]
             }
    end

    test "derives a global-grant edge for a per-role gate rule with a global holder" do
      defmodule GlobalHolderGateFixture do
        use Hologram.Entity

        role :viewer

        allow :grant_role, to: Hologram.Test.Fixtures.Role.Module1
      end

      edges = derive([GlobalHolderGateFixture])

      assert edges[{GlobalHolderGateFixture, {:grant_role, :viewer}}] == [
               {:global_grants, [Role.Module1, Role.Module2]}
             ]
    end

    test "derives a global-grant edge for a referenced role module" do
      edges = derive([Policy.Module2])

      assert edges[{Policy.Module2, :archive}] == [
               {:global_grants, [Role.Module1, Role.Module2]}
             ]
    end

    test "derives a self-attribute edge for an actor-comparing predicate" do
      assert derive([Module14]) == %{{Module14, :read} => [{:attributes, [:id]}]}
    end

    test "derives resource-grant edges for the grant store" do
      assert derive([RoleGrant]) == %{
               {RoleGrant, :read} => [
                 {:attributes, [:entity_type, :user_id]},
                 {:global_grants, [Role.Module1, Role.Module2]},
                 {:named_grants, Policy.Module1, [:owner]},
                 {:named_grants, Policy.Module2, [:admin, :member]},
                 {:named_grants, Policy.Module40, [:owner]}
               ]
             }
    end

    test "expands delegation chains transitively" do
      defmodule ChainFixture3 do
        use Hologram.Entity

        attribute :approved, :boolean, default: false

        role :moderator

        allow :update, as: :publish, to: :moderator, when: approved == true
      end

      defmodule ChainFixture2 do
        use Hologram.Entity

        relationship :c, ChainFixture3

        allow :update, as: :publish, via: {:publish, c}
      end

      defmodule ChainFixture1 do
        use Hologram.Entity

        relationship :b, ChainFixture2

        allow :update, as: :publish, via: {:publish, b}
      end

      # The named line lands under :update as well, so both keys lean on the same chain.
      chain_edges = [
        {:attributes, [:b_id]},
        {:relationship_attributes, [:b], ChainFixture2, [:c_id]},
        {:relationship_attributes, [:b, :c], ChainFixture3, [:approved]},
        {:relationship_grants, [:b, :c], ChainFixture3, [:moderator]}
      ]

      assert derive([ChainFixture1]) == %{
               {ChainFixture1, :publish} => chain_edges,
               {ChainFixture1, :update} => chain_edges
             }
    end

    # The create asks the related row's update, so its edges are the update rule's, lifted one hop -
    # the related type's create rule is open and reads nothing.
    test "lifts the related type's edges for the operation a delegation names" do
      assert derive([Policy.Module11]) == %{
               {Policy.Module11, :create} => [
                 {:attributes, [:parent_id]},
                 {:relationship_attributes, [:parent], Policy.Module10, [:archived]},
                 {:relationship_grants, [:parent], Policy.Module10, [:editor]}
               ]
             }
    end

    # Every reference field a path is followed through is read, a condition's attribute where the
    # path ends, and a delegation's target edges are lifted under the whole path.
    test "derives the edges of a condition, a delegation and a grant reference through a path" do
      assert derive([Policy.Module12]) == %{
               {Policy.Module12, :archive} => [
                 {:attributes, [:link_id]},
                 {:relationship_attributes, [:link], Module17, [:priority]}
               ],
               {Policy.Module12, :delete} => [
                 {:attributes, [:level, :parent_id]},
                 {:relationship_attributes, [:parent], Policy.Module5, [:parent_id]},
                 {:relationship_attributes, [:parent, :parent], Policy.Module1, [:priority]}
               ],
               {Policy.Module12, :publish} => [
                 {:attributes, [:parent_id]},
                 {:relationship_attributes, [:parent], Policy.Module5, [:parent_id]},
                 {:relationship_attributes, [:parent, :parent], Policy.Module1, [:parent_id]},
                 {:relationship_attributes, [:parent, :parent, :parent], Policy.Module2,
                  [:public]}
               ],
               {Policy.Module12, :read} => [
                 {:attributes, [:parent_id]},
                 {:relationship_attributes, [:parent], Policy.Module5, [:parent_id]},
                 {:relationship_attributes, [:parent, :parent], Policy.Module1, [:public]}
               ],
               {Policy.Module12, :triage} => [
                 {:attributes, [:parent_id]},
                 {:relationship_attributes, [:parent], Policy.Module5, [:parent_id]},
                 {:relationship_attributes, [:parent, :parent], Policy.Module1, [:created_at]}
               ],
               {Policy.Module12, :update} => [
                 {:attributes, [:parent_id]},
                 {:relationship_attributes, [:parent], Policy.Module5, [:parent_id]},
                 {:relationship_grants, [:parent, :parent], Policy.Module1, [:viewer]}
               ],
               {Policy.Module12, {:update, :level}} => [
                 {:attributes, [:parent_id]},
                 {:relationship_attributes, [:parent], Policy.Module5, [:parent_id]},
                 {:relationship_attributes, [:parent, :parent], Policy.Module1, [:created_at]}
               ],
               {Policy.Module12, {:update, :link}} => [
                 {:attributes, [:link_id, :parent_id]},
                 {:relationship_attributes, [:link], Module17, [:priority]},
                 {:relationship_attributes, [:parent], Policy.Module5, [:parent_id]},
                 {:relationship_attributes, [:parent, :parent], Policy.Module1, [:parent_id]},
                 {:relationship_attributes, [:parent, :parent, :parent], Policy.Module2,
                  [:public]}
               ],
               {Policy.Module12, {:verdicts}} => [
                 {:attributes, [:level, :link_id, :parent_id]},
                 {:relationship_attributes, [:link], Module17, [:priority]},
                 {:relationship_attributes, [:parent], Policy.Module5, [:parent_id]},
                 {:relationship_attributes, [:parent, :parent], Policy.Module1,
                  [:created_at, :parent_id, :priority]},
                 {:relationship_attributes, [:parent, :parent, :parent], Policy.Module2,
                  [:public]},
                 {:relationship_grants, [:parent, :parent], Policy.Module1, [:viewer]}
               ]
             }
    end

    # A disjunction reads the row's own attributes, so its alternatives' attributes join the rule's
    # one attribute edge rather than adding a kind of edge.
    test "derives one attribute edge for a condition holding a disjunction" do
      defmodule DisjunctionFixture do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module14

        attribute :shared, :boolean, default: false

        relationship :author, Module14, optional: true

        allow :read, when: author_id == user_id() or shared == true
      end

      assert derive([DisjunctionFixture]) == %{
               {DisjunctionFixture, :read} => [{:attributes, [:author_id, :shared]}]
             }
    end

    # A comparison between two attributes reads both off the row, so both join the rule's one
    # attribute edge rather than adding a kind of edge.
    test "derives one attribute edge naming both sides of an attribute comparison" do
      defmodule AttributeComparisonFixture do
        use Hologram.Entity

        attribute :capacity, :integer
        attribute :guests, :integer

        allow :update, when: guests <= capacity
      end

      assert derive([AttributeComparisonFixture]) == %{
               {AttributeComparisonFixture, :update} => [{:attributes, [:capacity, :guests]}]
             }
    end

    test "derives no pairs for an entity type without policy declarations" do
      assert derive([Module1]) == %{}
    end
  end

  describe "derive/1 - quantifiers" do
    defmodule EdgeProject do
      use Hologram.Entity

      attribute :name, :string

      relationship :labels, [Hologram.Policy.EdgesTest.EdgeLabel]
      relationship :members, [Hologram.Policy.EdgesTest.EdgeMember], inverse: project

      allow :read, when: any(member <- members, member.seat == "full")
      allow :update, when: any(members)
      allow :delete, when: none(label <- labels, label.name == "x")
      allow :update, as: :archive, only: [name], when: any(labels)
    end

    defmodule EdgeMember do
      use Hologram.Entity

      attribute :first, :string
      attribute :last, :string
      attribute :seat, :string

      relationship :project, EdgeProject, optional: true
      relationship :user, Module14, optional: true

      derived :full, :string, fn first, last -> query(first <> last) end

      allow :read
    end

    defmodule EdgeReport do
      use Hologram.Entity

      attribute :reviewed, :boolean, server_only: true

      allow :read, when: reviewed == true
    end

    defmodule EdgeLabel do
      use Hologram.Entity

      attribute :name, :string

      relationship :projects, [EdgeProject], inverse: labels

      allow :read, when: any(project <- projects, project.name == "x")
    end

    defmodule EdgeTask do
      use Hologram.Entity

      relationship :project, EdgeProject, optional: true

      allow :read, when: any(member <- project.members, member.user_id == user_id())
      allow :update, when: any(member <- project.members, member.user.email == "a")

      allow :delete,
        when: any(label <- project.labels, any(project <- label.projects, project.name == "y"))
    end

    defmodule EdgeSeat do
      use Hologram.Entity

      attribute :seat, :string

      relationship :project, EdgeProject, optional: true

      allow :read, when: seat == "a" or any(member <- project.members, member.full == seat)

      allow :update,
        when: any(member <- project.members, any(label <- project.labels, label.name == "x"))
    end

    defmodule EdgeNote do
      use Hologram.Entity

      relationship :task, EdgeTask, optional: true

      allow :read, via: task
    end

    defmodule EdgeBoard do
      use Hologram.Entity

      relationship :cards, [Hologram.Policy.EdgesTest.EdgeCard], inverse: board

      derived :busy_cards, [Hologram.Policy.EdgesTest.EdgeCard], fn cards ->
        filter(cards, tag_count > 1)
      end

      derived :top_cards, [Hologram.Policy.EdgesTest.EdgeCard], fn cards ->
        cards
        |> sort(rank: :desc)
        |> take(2)
      end

      allow :read, when: any(card <- top_cards, card.rank == 1)
      allow :update, when: any(card <- busy_cards, card.rank == 1)
    end

    defmodule EdgeCard do
      use Hologram.Entity

      attribute :rank, :integer

      relationship :board, EdgeBoard, optional: true
      relationship :tags, [Hologram.Policy.EdgesTest.EdgeTag]

      derived :tag_count, :integer, fn tags -> count(tags) end
    end

    defmodule EdgeTag do
      use Hologram.Entity

      attribute :name, :string
    end

    setup do
      put_derived_definitions([EdgeBoard, EdgeCard, EdgeMember])
    end

    # A member joins or leaves the project's set by its reference field, which its edge names beside
    # what the condition reads.
    test "derives the edges of an inverse set of a to-one with a condition and without one" do
      edges = derive([EdgeProject])

      assert edges[{EdgeProject, :read}] == [
               {:set_attributes, [:members], EdgeMember, [:project_id, :seat]}
             ]

      assert edges[{EdgeProject, :update}] == [
               {:set_attributes, [:members], EdgeMember, [:project_id]}
             ]
    end

    # The bound is taken by rank among the board's cards, so a card's rank moving or a card joining
    # can change the set. A normalized query is ordered by its id last.
    test "derives the edges of the set a derived set reads, with its sort keys" do
      assert derive([EdgeBoard])[{EdgeBoard, :read}] == [
               {:set_attributes, [:cards], EdgeCard, [:board_id, :id, :rank]}
             ]
    end

    # Both rules' anys over a derived set are deciding, but only the update verdict reads what its
    # rule reads: the read verdict is true for every row a client is sent.
    test "derives the verdict edges of an any over a derived set" do
      edges = derive([EdgeBoard])

      assert edges[{EdgeBoard, {:verdicts}}] == edges[{EdgeBoard, :update}]
    end

    # The verdict edges are keyed by a tuple, so a line named :verdicts keeps its own edges beside
    # them rather than taking their place.
    test "keeps a line named verdicts apart from the verdict edges" do
      defmodule VerdictsNamedProject do
        use Hologram.Entity

        relationship :labels, [Hologram.Policy.EdgesTest.EdgeLabel]

        allow :read
        allow :update, as: :verdicts, when: any(labels)
        allow :delete, when: none(label <- labels, label.name == "x")
      end

      edges = derive([VerdictsNamedProject])

      assert edges[{VerdictsNamedProject, :verdicts}] == [
               {:set_edges, [:labels], VerdictsNamedProject, [:labels]}
             ]

      assert edges[{VerdictsNamedProject, :update}] == edges[{VerdictsNamedProject, :verdicts}]

      assert edges[{VerdictsNamedProject, {:verdicts}}] == [
               {:set_attributes, [:labels], EdgeLabel, [:name]},
               {:set_edges, [:labels], VerdictsNamedProject, [:labels]}
             ]
    end

    # A tag joining a card moves the count the derived set's filter reads.
    test "derives the edges of the set a count in a derived set's filter counts" do
      assert derive([EdgeBoard])[{EdgeBoard, :update}] == [
               {:set_attributes, [:cards], EdgeCard, [:board_id, :id, :rank]},
               {:set_edges, [:cards, :tags], EdgeCard, [:tags]}
             ]
    end

    test "derives the edges of a to-many set" do
      assert derive([EdgeProject])[{EdgeProject, :delete}] == [
               {:set_attributes, [:labels], EdgeLabel, [:name]},
               {:set_edges, [:labels], EdgeProject, [:labels]}
             ]
    end

    # The labels are never read, but a pair added to the project's to-many puts one into the set.
    test "derives the edges of a to-many set its condition reads nothing on" do
      assert derive([EdgeProject])[{EdgeProject, :archive}] == [
               {:set_edges, [:labels], EdgeProject, [:labels]}
             ]
    end

    test "derives the edges of an inverse set of a to-many" do
      assert derive([EdgeLabel])[{EdgeLabel, :read}] == [
               {:set_attributes, [:projects], EdgeProject, [:name]},
               {:set_edges, [:projects], EdgeProject, [:labels]}
             ]
    end

    test "derives the edges of a set reached through a relationship" do
      assert derive([EdgeTask])[{EdgeTask, :read}] == [
               {:attributes, [:project_id]},
               {:set_attributes, [:project, :members], EdgeMember, [:project_id, :user_id]}
             ]
    end

    test "derives the edges of a path followed from the rows of a set" do
      assert derive([EdgeTask])[{EdgeTask, :update}] == [
               {:attributes, [:project_id]},
               {:set_attributes, [:project, :members], EdgeMember, [:project_id, :user_id]},
               {:set_attributes, [:project, :members, :user], Module14, [:email]}
             ]
    end

    test "derives the edges of a quantifier nested in another's condition" do
      assert derive([EdgeTask])[{EdgeTask, :delete}] == [
               {:attributes, [:project_id]},
               {:set_attributes, [:project, :labels, :projects], EdgeProject, [:name]},
               {:set_edges, [:project, :labels], EdgeProject, [:labels]},
               {:set_edges, [:project, :labels, :projects], EdgeProject, [:labels]}
             ]
    end

    # The row's own seat is read inside the quantifier, beside the alternative reading it outside,
    # and the derived field reads its definition's attributes on the set's rows.
    test "derives the edges of a quantifier in an alternative reading the row it is about" do
      assert derive([EdgeSeat])[{EdgeSeat, :read}] == [
               {:attributes, [:project_id, :seat]},
               {:set_attributes, [:project, :members], EdgeMember, [:first, :last, :project_id]}
             ]
    end

    test "derives the edges of a set a nested quantifier reads on a row above" do
      assert derive([EdgeSeat])[{EdgeSeat, :update}] == [
               {:attributes, [:project_id]},
               {:set_attributes, [:project, :labels], EdgeLabel, [:name]},
               {:set_attributes, [:project, :members], EdgeMember, [:project_id]},
               {:set_edges, [:project, :labels], EdgeProject, [:labels]}
             ]
    end

    # The delete rule's none is answered from the server's verdict, sent with every project, so what
    # it reads is named apart from the operations - beside the operation's own edges. So is the
    # archive line's any over labels, a set a reader may not hold, and the field's verdict answers
    # the whole-row update rule's any over the members too.
    test "names what a deciding operation's rules read under {:verdicts}" do
      assert derive([EdgeProject])[{EdgeProject, {:verdicts}}] == [
               {:set_attributes, [:labels], EdgeLabel, [:name]},
               {:set_attributes, [:members], EdgeMember, [:project_id]},
               {:set_edges, [:labels], EdgeProject, [:labels]}
             ]
    end

    # Only a workshop's owner and members read it and its benches, so a tool's update and delete
    # rules reading them are answered from the server's verdicts, and what they read is named
    # under {:verdicts}: the workshop's archived and the bench's workshop reference among it.
    test "names what the rules reading related rows a reader may not hold read under {:verdicts}" do
      edges = derive([Policy.Module49])[{Policy.Module49, {:verdicts}}]

      assert {:relationship_attributes, [:workshop], Policy.Module46, [:archived]} in edges
      assert {:relationship_attributes, [:bench], Policy.Module47, [:workshop_id]} in edges
    end

    # The delete rule's equality is answered from the row a client holds, but the verdict answers
    # the whole rule, and the field's verdict answers the whole-row update rule beside its own. The
    # read verdict reads nothing, though its rule is deciding.
    test "names what the rules of every operation a verdict answers read under {:verdicts}" do
      defmodule VerdictMixedProject do
        use Hologram.Entity

        attribute :owner_id, :id, optional: true
        attribute :reviewed, :boolean, server_only: true
        attribute :title, :string

        relationship :badge, Hologram.Policy.EdgesTest.EdgeLabel, optional: true
        relationship :labels, [Hologram.Policy.EdgesTest.EdgeLabel]

        allow :read, when: reviewed == true
        allow :delete, when: owner_id == user_id() and none(labels)
        allow :update, only: [title], when: none(label <- labels, label.name == "x")
        allow :update, when: badge.name == "open"
      end

      assert derive([VerdictMixedProject])[{VerdictMixedProject, {:verdicts}}] == [
               {:attributes, [:badge_id, :owner_id]},
               {:relationship_attributes, [:badge], EdgeLabel, [:name]},
               {:set_attributes, [:labels], EdgeLabel, [:name]},
               {:set_edges, [:labels], VerdictMixedProject, [:labels]}
             ]
    end

    # A role a delete rule names moves the delete verdict as surely as a label does, and one
    # granted on the whole type is followed only through this pair: the read rule names no role.
    test "names the grants of a role a verdict operation's rule names under {:verdicts}" do
      defmodule VerdictRoleProject do
        use Hologram.Entity

        relationship :labels, [Hologram.Policy.EdgesTest.EdgeLabel]

        role :admin

        allow :read
        allow :delete, to: :admin
        allow :delete, when: none(label <- labels, label.name == "locked")
      end

      assert derive([VerdictRoleProject])[{VerdictRoleProject, {:verdicts}}] == [
               {:own_grants, [:admin]},
               {:set_attributes, [:labels], EdgeLabel, [:name]},
               {:set_edges, [:labels], VerdictRoleProject, [:labels]}
             ]
    end

    # The read verdict is true for every row a client is sent, and the read edges follow a user's
    # access to the row moving: a server-only value, a path or a role reference through a type
    # nobody may read, and delegations past one.
    test "names no {:verdicts} edges for a type whose read rules alone hold deciding items" do
      for entity_type <- [EdgeReport, ReadersModule21, ReadersModule24, ReadersModule28] do
        refute [entity_type]
               |> derive()
               |> Map.has_key?({entity_type, {:verdicts}})
      end
    end

    test "names no {:verdicts} edges for a type with no deciding quantifier" do
      refute [EdgeLabel]
             |> derive()
             |> Map.has_key?({EdgeLabel, {:verdicts}})
    end

    test "lifts a set's edges through a delegation" do
      assert derive([EdgeNote])[{EdgeNote, :read}] == [
               {:attributes, [:task_id]},
               {:relationship_attributes, [:task], EdgeTask, [:project_id]},
               {:set_attributes, [:task, :project, :members], EdgeMember, [:project_id, :user_id]}
             ]
    end
  end

  describe "derive_stand_ins/2" do
    test "derives nothing for stand-ins reading no related rows" do
      assert derive_stand_ins(Related.Module1, []) == []
    end

    # The place's read rules read its open, and the members whose user it is.
    test "derives the field read through a to-one, its reference, and what the related row's read rules read" do
      paths = [{[:place], Related.Module2, [:city]}]

      assert derive_stand_ins(Related.Module1, paths) == [
               {:attributes, [:place_id]},
               {:relationship_attributes, [:place], Related.Module2, [:city, :open]},
               {:set_attributes, [:place, :members], Related.Module6, [:place_id, :user_id]}
             ]
    end

    test "derives what every step of a path reads" do
      paths = [
        {[:place], Related.Module2, [:region_id]},
        {[:place, :region], Related.Module4, [:name]}
      ]

      assert derive_stand_ins(Related.Module1, paths) == [
               {:attributes, [:place_id]},
               {:relationship_attributes, [:place], Related.Module2, [:open, :region_id]},
               {:relationship_attributes, [:place, :region], Related.Module4, [:name, :open]},
               {:set_attributes, [:place, :members], Related.Module6, [:place_id, :user_id]}
             ]
    end

    test "derives the pairs of a to-many, and what the read rules of its rows read" do
      assert derive_stand_ins(Related.Module1, [{[:tags], Related.Module3, []}]) == [
               {:set_attributes, [:tags], Related.Module3, [:open]},
               {:set_edges, [:tags], Related.Module1, [:tags]}
             ]
    end

    # No relationship of the trip leads to the items, so the link names their type and its to-one.
    test "derives the reference of the rows pointing at the row, beside the field read of them" do
      items = [{Related.Module5, :trip}]

      assert derive_stand_ins(Related.Module1, [{items, Related.Module5, [:kind]}]) == [
               {:set_attributes, items, Related.Module5, [:kind, :open, :trip_id]}
             ]
    end

    test "derives what's read through a to-one and a to-many from the rows pointing at the row" do
      items = [{Related.Module5, :trip}]

      paths = [
        {items, Related.Module5, [:trip_id]},
        {[{Related.Module5, :trip}, :trip], Related.Module1, [:name]},
        {[{Related.Module5, :trip}, :trip, :tags], Related.Module3, []}
      ]

      assert derive_stand_ins(Related.Module1, paths) == [
               {:set_attributes, items, Related.Module5, [:open, :trip_id]},
               {:set_attributes, [{Related.Module5, :trip}, :trip], Related.Module1,
                [:name, :open]},
               {:set_attributes, [{Related.Module5, :trip}, :trip, :tags], Related.Module3,
                [:open]},
               {:set_edges, [{Related.Module5, :trip}, :trip, :tags], Related.Module1, [:tags]}
             ]
    end

    test "derives the reference of the rows pointing at a related row" do
      paths = [
        {[:parent], Related.Module1, []},
        {[:parent, {Related.Module5, :trip}], Related.Module5, []}
      ]

      assert derive_stand_ins(Related.Module1, paths) == [
               {:attributes, [:parent_id]},
               {:relationship_attributes, [:parent], Related.Module1, [:open]},
               {:set_attributes, [:parent, {Related.Module5, :trip}], Related.Module5,
                [:open, :trip_id]}
             ]
    end

    test "derives the grants a related row's read rules name, through a to-one and in a set" do
      assert derive_stand_ins(Policy.Module13, [{[:parent], Policy.Module2, [:public]}]) == [
               {:attributes, [:parent_id]},
               {:relationship_attributes, [:parent], Policy.Module2, [:public]},
               {:relationship_grants, [:parent], Policy.Module2, [:member]}
             ]

      children = [{Policy.Module1, :parent}]

      assert derive_stand_ins(Policy.Module2, [{children, Policy.Module1, []}]) == [
               {:type_grants, Policy.Module2, [:admin]},
               {:relationship_grants, children, Policy.Module1, [:viewer]},
               {:set_attributes, children, Policy.Module1, [:parent_id, :public]}
             ]
    end

    # Module5's read is its parent's, so the parent's rules are read one step further.
    test "derives what a related row's read delegates to, in a set" do
      members = [{Policy.Module12, :parent}, :parent]

      assert derive_stand_ins(Policy.Module5, [{members, Policy.Module5, []}]) == [
               {:type_grants, Policy.Module2, [:admin]},
               {:relationship_grants, [{Policy.Module12, :parent}, :parent, :parent],
                Policy.Module1, [:viewer]},
               {:set_attributes, [{Policy.Module12, :parent}], Policy.Module12, [:parent_id]},
               {:set_attributes, members, Policy.Module5, [:parent_id]},
               {:set_attributes, [{Policy.Module12, :parent}, :parent, :parent], Policy.Module1,
                [:public]}
             ]
    end
  end

  # The cache is one term for the whole node, so these leave it empty, for the next read to derive
  # the project's real index.
  describe "index/1" do
    setup do
      on_exit(&reset_caches/0)

      reset_caches()
    end

    test "derives the index of the project's compiled data model" do
      assert index() == derive(Reflection.list_entities())
    end

    test "answers from the cache" do
      :persistent_term.put(@index_key, :cached)

      assert index() == :cached
    end

    test "keeps the derived index for the calls after it" do
      assert :persistent_term.get(@index_key, nil) == nil

      derived = index()

      assert :persistent_term.get(@index_key, nil) == derived
    end

    test "leaves out every verdicts' pair and keeps the operations' as they are when asked without the verdicts" do
      derived = derive(Reflection.list_entities())
      verdict_keys = for {_entity_type, {:verdicts}} = key <- Map.keys(derived), do: key

      assert length(verdict_keys) > 1
      assert index(false) == Map.drop(derived, verdict_keys)
    end

    test "keeps the index without the verdicts for the calls after it" do
      assert :persistent_term.get(@index_without_verdicts_key, nil) == nil

      derived = index(false)

      assert :persistent_term.get(@index_without_verdicts_key, nil) == derived
    end

    test "answers the index without the verdicts from the cache" do
      :persistent_term.put(@index_without_verdicts_key, :cached)

      assert index(false) == :cached
    end

    test "raises when the model is under a hold, even when cached" do
      on_exit(&Model.release/0)

      index()
      index(false)
      Model.hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn -> index() end
      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn -> index(false) end
    end

    # A dev VM whose compile refused a via cycle has the cycle's modules loaded and named by the
    # model cache. Deriving from them follows delegation forever, so the read is refused instead.
    # Run in a task, so that a derivation that does not end fails the test rather than hanging it.
    test "raises rather than derives when the model is under a hold" do
      defmodule InlineEdgesFixture1 do
        use Hologram.Entity

        relationship :peer, Hologram.Policy.EdgesTest.InlineEdgesFixture2, optional: true

        allow :read, via: peer
      end

      defmodule InlineEdgesFixture2 do
        use Hologram.Entity

        relationship :peer, Hologram.Policy.EdgesTest.InlineEdgesFixture1, optional: true

        allow :read, via: peer
      end

      on_exit(&Model.release/0)

      Model.put_facts([InlineEdgesFixture1, InlineEdgesFixture2], [], nil)
      Model.hold()

      task =
        Task.async(fn ->
          try do
            index()
          rescue
            error -> error
          end
        end)

      result = Task.yield(task, 2_000) || Task.shutdown(task, :brutal_kill)

      assert result == {:ok, %Hologram.StaleDataModelError{message: @stale_data_model_msg}}
    end
  end

  describe "index/2" do
    setup do
      on_exit(&reset_caches/0)

      reset_caches()
    end

    @paths_by_type %{Related.Module1 => [{[:place], Related.Module2, [:city]}]}

    test "puts the stand-ins' edges beside the others" do
      stand_ins = derive_stand_ins(Related.Module1, @paths_by_type[Related.Module1])

      assert stand_ins != []

      for verdicts? <- [true, false] do
        plain = index(verdicts?)

        assert index(verdicts?, @paths_by_type) ==
                 Map.put(plain, {Related.Module1, {:stand_ins}}, stand_ins)
      end
    end

    test "is the plain index for no paths" do
      assert index(true, %{}) == index(true)
      assert index(false, %{}) == index(false)
    end

    test "leaves the plain index as it is" do
      plain = index()
      index(true, @paths_by_type)

      assert index() == plain
    end

    test "answers from the cache, apart for each set of paths" do
      index(true, @paths_by_type)
      [cached_key] = stand_ins_index_keys()
      :persistent_term.put(cached_key, :cached)

      assert index(true, @paths_by_type) == :cached
      assert index(false, @paths_by_type) != :cached

      open_paths = [{[:place], Related.Module2, [:open]}]
      open_stand_ins = derive_stand_ins(Related.Module1, open_paths)
      city_stand_ins = derive_stand_ins(Related.Module1, @paths_by_type[Related.Module1])

      assert open_stand_ins != city_stand_ins

      base_index = index(true)

      assert index(true, %{Related.Module1 => open_paths}) ==
               Map.put(base_index, {Related.Module1, {:stand_ins}}, open_stand_ins)
    end

    test "raises when the model is under a hold, even when cached" do
      on_exit(&Model.release/0)

      index(true, @paths_by_type)
      Model.hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn ->
        index(true, @paths_by_type)
      end
    end
  end

  describe "reset_index_cache/0" do
    setup do
      on_exit(&reset_caches/0)

      reset_caches()
    end

    test "drops the cached index" do
      index()

      assert reset_index_cache() == :ok
      assert :persistent_term.get(@index_key, nil) == nil
    end

    test "drops the cached index without the verdicts" do
      index(false)

      assert reset_index_cache() == :ok
      assert :persistent_term.get(@index_without_verdicts_key, nil) == nil
    end

    test "drops the cached indexes with the stand-ins' edges" do
      index(true, @paths_by_type)
      index(false, @paths_by_type)
      assert length(stand_ins_index_keys()) == 2

      assert reset_index_cache() == :ok
      assert stand_ins_index_keys() == []
    end
  end

  describe "universal_edges/0" do
    test "names the session-wide invalidation kinds" do
      assert universal_edges() == [:auth_change, :deploy]
    end
  end

  defp stand_ins_index_keys do
    for {{{Hologram.Policy.Edges, :stand_ins_index}, _verdicts?, _paths} = key, _index} <-
          :persistent_term.get(),
        do: key
  end

  # The index is derived from the model cache, which an earlier test may have left holding
  # something other than the project's model.
  defp reset_caches do
    Model.reset_caches()
    reset_index_cache()
  end
end
