defmodule Hologram.Sync.Lens.Term.WithholdTest do
  use Hologram.Test.FixtureDatabaseCase, async: true
  use Hologram.DB

  import Hologram.Sync.Lens.Term

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.QueryRunner
  alias Hologram.Entity.Model
  alias Hologram.Query.Stage
  alias Hologram.Query.Window
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Entity.Module11
  alias Hologram.Test.Fixtures.Entity.Module12
  alias Hologram.Test.Fixtures.Entity.Module14, as: User
  alias Hologram.Test.Fixtures.Entity.Module17, as: Item
  alias Hologram.Test.Fixtures.Entity.Module39
  alias Hologram.Test.Fixtures.Entity.Module40, as: Team
  alias Hologram.Test.Fixtures.Entity.Module41, as: Note
  alias Hologram.Test.Fixtures.Entity.Module63, as: LazyOrder
  alias Hologram.Test.Fixtures.Role.Module1, as: GlobalRole

  @add_high %{
    op: :add_enum_value,
    entity_type: Item,
    attribute: :priority,
    value: :high,
    opts: []
  }
  @add_staff %{
    op: :add_enum_value,
    entity_type: Module39,
    attribute: :kind,
    value: :staff,
    opts: []
  }

  defp lens!(ops) do
    {:ok, lens} = Lens.build(Model.empty(), ops)

    lens
  end

  defp withheld(query, ops) do
    ops
    |> lens!()
    |> withhold(Stage.normalize(query))
  end

  defp create_item(label, priority) do
    %{label: label, priority: priority}
    |> Item.new()
    |> DB.create!()
  end

  # A team with a player of each of the given kinds, scored in order.
  defp create_team(kinds) do
    team =
      %{name: "a"}
      |> Team.new()
      |> DB.create!()

    for {kind, score} <- Enum.with_index(kinds, 1) do
      player =
        %{kind: kind, score: score}
        |> Module39.new()
        |> DB.create!()

      :ok = EntityOperations.add_relationship(Team, team.id, :players, player.id)
    end

    team
  end

  defp read(query, ops) do
    query
    |> withheld(ops)
    |> QueryRunner.run(DB.mapping())
  end

  defp first_players(query) do
    query
    |> sort(score)
    |> take(2)
  end

  setup do
    create_item("a", :high)
    create_item("b", :low)
    create_item("c", nil)
    create_item("d", :high)
    create_item("e", :medium)

    :ok
  end

  test "fills a page past the rows the tab is kept from, and keeps one with no value" do
    page =
      Item
      |> sort(label)
      |> take(3)

    next_page = skip(page, 1)

    assert [%{label: "a"}, %{label: "b"}, %{label: "c"}] = read(page, [])
    assert [%{label: "b"}, %{label: "c"}, %{label: "e"}] = read(page, [@add_high])
    assert [%{label: "c"}, %{label: "e"}] = read(next_page, [@add_high])
  end

  test "reads the first row the tab can be told about" do
    query =
      Item
      |> sort(label)
      |> one()

    assert read(query, [@add_high]).label == "b"
  end

  test "counts without the rows the tab is kept from" do
    assert read(count(Item), []) == 5
    assert read(count(Item), [@add_high]) == 3
  end

  test "fills a paged set included with a row" do
    create_team([:staff, :guest, :staff, :guest])

    query = narrowed_include(Team, :players, &first_players/1)

    assert [%Team{players: players}] = read(query, [@add_staff])
    assert Enum.map(players, & &1.score) == [2, 4]
  end

  test "fills a paged set under a to-one include" do
    team = create_team([:staff, :guest, :staff, :guest])

    %{public: true, team_id: team.id}
    |> Note.new()
    |> DB.create!()

    query =
      narrowed_include(Note, :team, fn _team ->
        narrowed_include(Team, :players, &first_players/1)
      end)

    assert [%Note{team: %Team{players: players}}] = read(query, [@add_staff])
    assert Enum.map(players, & &1.score) == [2, 4]
  end

  test "reads the same role grants as the tab can be told about" do
    user =
      %{email: "a@example.com"}
      |> User.new()
      |> DB.create!()

    for {role, entity_type} <- [editor: Module11, owner: Module11, editor: Module12] do
      Auth.grant_role(user, role, entity_type)
    end

    Auth.grant_role(user, GlobalRole)

    chains = [
      {[], 4},
      {[%{op: :add_role, entity_type: Module11, name: :editor, opts: []}], 3},
      {[%{op: :create_entity_type, entity_type: Module11}], 2},
      {[%{op: :create_role, role: GlobalRole, opts: []}], 3},
      {[
         %{op: :create_entity_type, entity_type: Module12},
         %{op: :add_role, entity_type: Module11, name: :owner, opts: []},
         %{op: :create_role, role: GlobalRole, opts: []}
       ], 1}
    ]

    for {ops, count} <- chains do
      lens = lens!(ops)

      servable =
        RoleGrant
        |> read([])
        |> Enum.filter(&Lens.servable?(lens, &1))

      assert length(servable) == count
      assert read(RoleGrant, ops) == servable
      assert read(count(RoleGrant), ops) == count
    end
  end

  test "reads the same rows holding nil as the tab can be told about" do
    parent =
      %{status: :paid, title: "a"}
      |> LazyOrder.new()
      |> DB.create!()

    %{parent_id: parent.id, status: :paid, title: "b"}
    |> LazyOrder.new()
    |> DB.create!()

    origin = %{
      kind: :relationship,
      opts: [],
      required?: true,
      stand_in: {:reference, :parent_id},
      type: LazyOrder
    }

    built = lens!([%{op: :add_role, entity_type: LazyOrder, name: :viewer, opts: []}])
    lens = put_in(built.types[LazyOrder].given, %{origin: origin})

    rows =
      lens
      |> withhold(Stage.normalize(LazyOrder))
      |> QueryRunner.run(DB.mapping())

    assert [%{title: "b"}] = rows

    servable =
      LazyOrder
      |> read([])
      |> Enum.filter(&Lens.servable?(lens, &1))

    assert servable == rows
  end

  test "judges the set a quantifier reads whole, and sends it without the rows kept back" do
    create_team([:staff, :guest])

    read_term =
      Team
      |> filter(any(player <- players, player.kind == :staff))
      |> Stage.normalize()
      |> Window.embed(false)

    assert [%Team{players: players}] = QueryRunner.run(read_term, DB.mapping())
    assert length(players) == 2

    assert [%Team{players: [%{kind: :guest}]}] = read(read_term, [@add_staff])
  end
end
