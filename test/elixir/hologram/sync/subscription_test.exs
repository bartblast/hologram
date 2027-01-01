defmodule Hologram.Sync.SubscriptionTest do
  # async: false - each test writes the query cache's persistent term, shared by the whole node.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.Sync.Subscription
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Query.Window
  alias Hologram.Sync.Carry
  alias Hologram.Sync.Lens
  alias Hologram.Sync.SubscriptionTest.Catalog
  alias Hologram.Sync.SubscriptionTest.Order
  alias Hologram.Sync.SubscriptionTest.Orders
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module62, as: LazyModule
  alias Hologram.Test.Fixtures.Entity.Module70, as: Box
  alias Hologram.Test.Fixtures.Entity.Module71, as: BoxItem
  alias Hologram.Test.Fixtures.Policy.Module17, as: Project
  alias Hologram.Test.Fixtures.Policy.Module66, as: LazyPolicy
  alias Hologram.Test.Fixtures.Policy.Module67, as: LazyInvoice
  alias Hologram.WriteBatch.Record

  use_module_stub :query_cache

  setup :set_mox_global

  @opts [actor_user_id: nil, synced_types: [LazyModule, Module2]]
  @replica_id "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f"

  defmodule Catalog do
    use Hologram.Component
    use Hologram.DB

    alias Hologram.Auth.Context

    prop :nickname, :string

    derived :actor, [LazyModule], fn -> filter(LazyModule, name == ^own_name()) end
    derived :all, [LazyModule], fn -> LazyModule end

    derived :computed, :string, fn nickname ->
      send(self(), {:ran, nickname})
      nickname
    end

    derived :computed_list, [:string], fn nickname ->
      send(self(), {:ran, nickname})
      [nickname]
    end

    derived :count, :integer, fn -> count(LazyModule) end

    derived :counts, [:integer], fn nickname ->
      send(self(), {:ran, nickname})
      [1]
    end

    derived :latest, LazyModule, fn -> one(sort(LazyModule, name)) end
    derived :eager, [Module2], fn -> Module2 end
    derived :exits, [LazyModule], fn -> exit(:boom) end
    derived :held, [LazyModule], fn -> raise(Hologram.StaleDataModelError, message: "held") end

    derived :inspected, [LazyModule], fn nickname ->
      filter(LazyModule, name == ^inspect(nickname))
    end

    derived :mistyped, LazyModule, fn -> filter(LazyModule, name == "a") end
    derived :named, [LazyModule], fn nickname -> filter(LazyModule, name == ^nickname) end
    derived :plain, :string, fn nickname -> nickname end
    derived :raises, [LazyModule], fn -> raise("boom") end
    derived :returned, [LazyModule], fn nickname -> nickname end
    derived :throws, [LazyModule], fn -> throw(:boom) end
    derived :trusted, [LazyModule], fn -> trust(LazyModule) end

    @impl Component
    def template do
      ~HOLO""
    end

    defp own_name, do: inspect(Context.user_id())
  end

  defmodule Order do
    use Hologram.Entity, sync_mode: :lazy

    attribute :parts_id, :string, optional: true
    attribute :status, :enum, values: [:draft, :paid, :sent]
    attribute :title, :string

    relationship :parts, [__MODULE__]

    derived :coded?, :boolean, fn parts_id -> query(parts_id != nil) end

    allow :read
  end

  defmodule Orders do
    use Hologram.Component
    use Hologram.DB

    prop :offset, :integer
    prop :order, Order
    prop :status, :atom
    prop :statuses, :list
    prop :title, :string

    derived :coded, [Order], fn title -> filter(Order, coded? == true and title == ^title) end

    derived :count_titled, :integer, fn title ->
      Order
      |> filter(title == ^title)
      |> count()
    end

    derived :count_past_draft, :integer, fn ->
      Order
      |> filter(status > :draft)
      |> count()
    end

    derived :held_when_sent, [Order], fn status ->
      if status == :sent, do: raise(Hologram.StaleDataModelError, message: "held"), else: Order
    end

    derived :invoices, [LazyInvoice], fn status -> filter(LazyInvoice, status == ^status) end

    derived :like, [Order], fn order -> filter(Order, title == ^order.title) end

    derived :page, [Order], fn offset ->
      Order
      |> sort(status: :desc)
      |> skip(^offset)
      |> take(2)
    end

    derived :raises_unless_sent, [Order], fn status ->
      if status == :sent, do: filter(Order, status == :sent), else: raise("boom")
    end

    derived :settled, [Order], fn -> filter(Order, status in [:sent, :paid]) end

    derived :titled, [Order], fn title -> filter(Order, title == ^title) end

    derived :with_any_status, [Order], fn statuses -> filter(Order, status in ^statuses) end

    derived :with_status, [Order], fn status ->
      send(self(), {:ran, status})

      filter(Order, status == ^status)
    end

    @impl Component
    def template do
      ~HOLO""
    end
  end

  @module inspect(Catalog)

  setup do
    setup_query_cache(QueryCacheStub, false)

    :persistent_term.put(QueryCacheStub.persistent_term_key(), %{permission_checking?: true})
  end

  defp all_key, do: key(LazyModule)

  defp key(query) do
    query
    |> Stage.normalize()
    |> Carry.spell_query()
  end

  defp named(name), do: Stage.filter(LazyModule, name: name)

  defp confirmed(replica_id, seq) do
    Connection.transaction(fn ->
      Record.claim!(
        replica_id,
        seq,
        Entity.generate_id(),
        nil,
        "0123456789abcdef0123456789abcdef"
      )

      Record.complete!(replica_id, seq, %{"overridden_values" => %{}, "status" => "confirmed"})
    end)
  end

  describe "find_field/2" do
    test "returns the module and the field" do
      assert find_field(@module, "all") == {:ok, {Catalog, :all}}
    end

    test "refuses a module that isn't there" do
      assert find_field("MyApp.Missing", "all") == {:refused, :stale}
    end

    test "refuses a module that is no component or page" do
      assert find_field(inspect(LazyModule), "all") == {:refused, :stale}
    end

    test "refuses a field that isn't there" do
      assert find_field(@module, "missing") == {:refused, :stale}
    end
  end

  describe "own_columns?/1" do
    defp own_columns_of?(query) do
      query
      |> Stage.normalize()
      |> read_term()
      |> own_columns?()
    end

    defmodule Listing do
      use Hologram.Entity, sync_mode: :lazy

      attribute :name, :string

      relationship :shop, Module2, optional: true

      allow :read
    end

    test "holds for a set filtered and sorted by columns" do
      query =
        LazyModule
        |> Stage.filter(name: {:in, ["a", "b"]})
        |> Stage.sort(name: :desc)

      assert own_columns_of?(query)
    end

    test "holds for a set filtered by a reference" do
      query = Stage.filter(Listing, shop_id: "01JAAAAAAAAAAAAAAAAAAA")

      assert own_columns_of?(query)
    end

    test "doesn't hold for a filter through a path" do
      refute own_columns_of?(Stage.filter(Listing, [{[:shop, :a], true}]))
    end

    test "doesn't hold for a filter over a set" do
      refute own_columns_of?(Stage.filter(Project, any: {[:labels], []}))
    end

    test "doesn't hold for a set with rows read beside it" do
      refute own_columns_of?(Stage.include(Listing, [:shop]))
    end

    test "doesn't hold for a set sorted by a time the writes move on their own" do
      refute own_columns_of?(Stage.sort(LazyModule, updated_at: :desc))
    end

    test "doesn't hold for a set sorted by a given order of values" do
      ranked = {:ranked, :name, [[:a], [:b]]}

      refute own_columns?(%Query{entity: LazyModule, sort: [{ranked, :asc}, {:id, :asc}]})
    end

    test "doesn't hold for a window" do
      refute own_columns_of?(Stage.take(LazyModule, 2))
      refute own_columns_of?(Stage.skip(LazyModule, 2))
    end

    test "doesn't hold for one row or a count" do
      refute own_columns_of?(Stage.one(LazyModule))
      refute own_columns_of?(Stage.count(LazyModule))
    end
  end

  describe "read/4" do
    test "reads the rows the user may read, with the replica's highest confirmed number" do
      readable =
        %{public: true}
        |> LazyPolicy.new()
        |> DB.create!()

      DB.create!(LazyPolicy.new())
      confirmed(@replica_id, 3)

      assert {:ok, [%LazyPolicy{id: id}], 3} = read(Stage.normalize(LazyPolicy), nil, @replica_id)
      assert id == readable.id
    end

    test "has no number for no replica" do
      assert read(Stage.normalize(LazyModule), nil, nil) == {:ok, [], nil}
    end

    test "reads a count as a number" do
      %{name: "one"}
      |> LazyModule.new()
      |> DB.create!()

      term =
        LazyModule
        |> Stage.count()
        |> Stage.normalize()

      assert read(term, nil, nil) == {:ok, 1, nil}
    end

    test "refuses a value the database can't encode" do
      term = %{Stage.normalize(LazyModule) | filter: [{:name, :==, "\0"}]}

      assert read(term, nil, nil) == {:refused, :raised}
    end

    test "refuses a value the driver can't encode" do
      term =
        LazyModule
        |> Stage.take(2 ** 64)
        |> Stage.normalize()

      assert read(term, nil, nil) == {:refused, :raised}
    end

    # The tab had a member computed from a row, with no value for the ones of the given ids.
    defp hiding_lens(ids) do
      {:ok, built} =
        Lens.build(Model.empty(), [
          %{op: :add_role, entity_type: LazyPolicy, name: :viewer, opts: []}
        ])

      code = %{
        kind: :attribute,
        opts: [],
        required?: true,
        stand_in: {:labels, Map.new(ids, &{&1, Lens.new_since()}), {:field, :id}},
        type: :id
      }

      built
      |> put_in([Access.key(:types), LazyPolicy, Access.key(:given)], %{code: code})
      |> Lens.resolve([LazyPolicy])
    end

    test "reads past the rows a tab is kept from, as the user may read them" do
      DB.create!(LazyPolicy.new())

      readable_ids =
        for _index <- 1..2 do
          %{public: true}
          |> LazyPolicy.new()
          |> DB.create!()
          |> Map.fetch!(:id)
        end

      [hidden_id, shown_id] = Enum.sort(readable_ids)

      confirmed(@replica_id, 3)
      lens = hiding_lens([hidden_id])

      page =
        LazyPolicy
        |> Stage.take(1)
        |> Stage.normalize()

      count =
        LazyPolicy
        |> Stage.count()
        |> Stage.normalize()

      assert {:ok, [%LazyPolicy{id: ^hidden_id}], 3} = read(page, nil, @replica_id)
      assert {:ok, [%LazyPolicy{id: ^shown_id}], 3} = read(page, nil, @replica_id, lens)
      assert read(count, nil, nil) == {:ok, 2, nil}
      assert read(count, nil, nil, lens) == {:ok, 1, nil}
    end

    test "skips only rows the tab is shown" do
      ids =
        for _index <- 1..7 do
          %{public: true}
          |> LazyPolicy.new()
          |> DB.create!()
          |> Map.fetch!(:id)
        end

      [hidden_before, _skipped, hidden_next, first, hidden_inside, second, _past] = Enum.sort(ids)
      lens = hiding_lens([hidden_before, hidden_next, hidden_inside])

      page =
        LazyPolicy
        |> Stage.skip(1)
        |> Stage.take(2)
        |> Stage.normalize()

      assert {:ok, rows, nil} = read(page, nil, nil, lens)
      assert Enum.map(rows, & &1.id) == [first, second]
    end

    test "refuses a value the driver can't encode for a tab too" do
      term =
        LazyPolicy
        |> Stage.take(2 ** 64)
        |> Stage.normalize()

      assert read(term, nil, nil, hiding_lens([Entity.generate_id()])) == {:refused, :raised}
    end
  end

  describe "read_term/2" do
    test "embeds the rows a set is answered over" do
      term =
        Project
        |> Stage.filter(any: {[:labels], []})
        |> Stage.normalize()

      assert read_term(term) == Window.embed(term, true)
      refute read_term(term) == term
    end

    test "embeds the values the server states, and for a tab served through a lens the rows they are computed from" do
      put_derived_definitions([Box])

      term =
        Box
        |> Stage.include(:item_count)
        |> Stage.normalize()

      assert read_term(term).include == %{item_count: nil}
      assert read_term(term, hiding_lens([])).include == %{items: %Query{entity: BoxItem}}
    end

    test "leaves a count as it is" do
      term =
        Project
        |> Stage.filter(any: {[:labels], []})
        |> Stage.count()
        |> Stage.normalize()

      assert read_term(term) == term
    end
  end

  describe "rebuild/5" do
    test "builds the query the field's function returns" do
      assert rebuild(all_key(), @module, "all", [], @opts) == {:ok, Stage.normalize(LazyModule)}
    end

    test "builds a query with the values of the arguments" do
      query = named("shoes")

      assert rebuild(key(query), @module, "named", ["shoes"], @opts) ==
               {:ok, Stage.normalize(query)}
    end

    test "builds a count" do
      query = Stage.count(LazyModule)

      assert rebuild(key(query), @module, "count", [], @opts) == {:ok, Stage.normalize(query)}
    end

    test "builds a query of one row" do
      query =
        LazyModule
        |> Stage.sort(:name)
        |> Stage.one()

      assert rebuild(key(query), @module, "latest", [], @opts) == {:ok, Stage.normalize(query)}
    end

    test "runs the field's function as the given user" do
      opts = Keyword.put(@opts, :actor_user_id, "user_1")

      assert {:ok, _term} = rebuild(key(named(inspect("user_1"))), @module, "actor", [], opts)
    end

    test "makes no atom of a name no module has" do
      name = "Hologram.No#{System.unique_integer([:positive])}Such"

      assert rebuild(all_key(), name, "all", [], @opts) == {:refused, :stale}
      assert_raise ArgumentError, fn -> String.to_existing_atom("Elixir.#{name}") end
    end

    test "refuses as stale a module name no atom spells" do
      assert rebuild(all_key(), "No.Such.Module3F9C", "all", [], @opts) == {:refused, :stale}
    end

    test "refuses as stale a module name too long for an atom" do
      name = String.duplicate("a", 300)

      assert rebuild(all_key(), name, "all", [], @opts) == {:refused, :stale}
    end

    test "refuses as stale a module that is neither a component nor a page" do
      assert rebuild(all_key(), "Enum", "all", [], @opts) == {:refused, :stale}
    end

    test "refuses as stale a module that isn't named by a string" do
      assert rebuild(all_key(), Catalog, "all", [], @opts) == {:refused, :stale}
    end

    test "refuses as stale a field the module doesn't have" do
      assert rebuild(all_key(), @module, "none", [], @opts) == {:refused, :stale}
    end

    test "refuses as stale another number of arguments" do
      assert rebuild(all_key(), @module, "all", ["extra"], @opts) == {:refused, :stale}
    end

    test "refuses as stale arguments that are an improper list" do
      assert rebuild(all_key(), @module, "named", ["a" | "b"], @opts) == {:refused, :stale}
    end

    test "refuses as stale arguments that aren't a list" do
      assert rebuild(all_key(), @module, "all", %{}, @opts) == {:refused, :stale}
    end

    test "refuses as stale a query with another key" do
      assert rebuild(key(named("a")), @module, "named", ["b"], @opts) == {:refused, :stale}
    end

    test "refuses as stale a field that isn't a query" do
      assert rebuild(all_key(), @module, "plain", ["a"], @opts) == {:refused, :stale}
    end

    test "runs no field declared as a type no query answers with" do
      for field <- ["computed", "computed_list", "counts"] do
        assert rebuild(all_key(), @module, field, ["a"], @opts) == {:refused, :stale}
      end

      refute_received {:ran, _nickname}
    end

    test "refuses as stale a query reading no lazy type" do
      assert rebuild(key(Module2), @module, "eager", [], @opts) == {:refused, :stale}
    end

    test "refuses as stale a query reading a type that isn't synced" do
      opts = Keyword.put(@opts, :synced_types, [Module2])

      assert rebuild(all_key(), @module, "all", [], opts) == {:refused, :stale}
    end

    test "refuses as raised a field whose function raises" do
      assert rebuild(all_key(), @module, "raises", [], @opts) == {:refused, :raised}
    end

    test "refuses as raised a field whose function throws" do
      assert rebuild(all_key(), @module, "throws", [], @opts) == {:refused, :raised}
    end

    test "refuses as raised a field whose function exits" do
      assert rebuild(all_key(), @module, "exits", [], @opts) == {:refused, :raised}
    end

    test "refuses as raised a query of another type than the field's" do
      assert rebuild(key(named("a")), @module, "mistyped", [], @opts) == {:refused, :raised}
    end

    test "refuses as raised a query a render refuses" do
      assert rebuild(all_key(), @module, "trusted", [], @opts) == {:refused, :raised}
    end

    test "refuses as raised arguments holding a query" do
      query = named("a")

      assert rebuild(key(query), @module, "returned", [query], @opts) == {:refused, :raised}
      assert rebuild(key(query), @module, "inspected", [[query]], @opts) == {:refused, :raised}
    end

    test "raises while the model is held" do
      assert_error Hologram.StaleDataModelError, "held", fn ->
        rebuild(all_key(), @module, "held", [], @opts)
      end
    end
  end

  describe "rebuild/5 - through a lens" do
    # What the tab calls the orders. Only the name is read, so the module need not exist.
    @purchase MyApp.Purchase

    @orders inspect(Orders)

    @rename_sent %{
      op: :rename_enum_value,
      entity_type: Order,
      attribute: :status,
      from: :shipped,
      to: :sent
    }

    @rename_title %{op: :rename_attribute, entity_type: Order, from: :name, to: :title}

    @rename_type %{op: :rename_entity_type, from: @purchase, to: Order}

    # A tab's paid orders are the ones sent too.
    @share_paid %{
      op: :add_enum_value,
      entity_type: Order,
      attribute: :status,
      value: :sent,
      opts: [old_clients_get: :paid]
    }

    # The key a tab spells, from a term in its own names: the stages refuse ones the model doesn't
    # have.
    defp old_key(fields) do
      Query
      |> struct!(Keyword.merge([entity: Order, sort: [id: :asc]], fields))
      |> Carry.spell_query()
    end

    defp rebuild_old(key, field, args, ops) do
      {:ok, lens} = Lens.build(Model.empty(), ops)
      resolved_lens = Lens.resolve(lens, [Order])

      rebuild(key, @orders, field, args,
        actor_user_id: nil,
        lens: resolved_lens,
        synced_types: [Order]
      )
    end

    defp with_status(status) do
      Order
      |> Stage.filter(status: status)
      |> Stage.normalize()
    end

    defp with_title(title) do
      Order
      |> Stage.filter(title: title)
      |> Stage.normalize()
    end

    test "answers a key in the tab's names with the term in the current ones" do
      key = old_key(entity: @purchase, filter: [{:name, :==, "a"}])

      assert rebuild_old(key, "titled", ["a"], [@rename_type, @rename_title]) ==
               {:ok, with_title("a")}
    end

    test "answers a count" do
      key = old_key(cardinality: :count, filter: [{:name, :==, "a"}], sort: [])

      assert {:ok, %Query{cardinality: :count, filter: [{:title, :==, "a"}]}} =
               rebuild_old(key, "count_titled", ["a"], [@rename_title])
    end

    test "answers a query the changes since don't touch" do
      ops = [%{op: :add_attribute, entity_type: Order, name: :status, type: :enum, opts: []}]

      assert rebuild_old(key(with_title("a")), "titled", ["a"], ops) == {:ok, with_title("a")}
    end

    test "reads an entity among the arguments in the current names" do
      purchase = %{__meta__: %Entity.Metadata{}, __struct__: @purchase, name: "a"}
      key = old_key(entity: @purchase, filter: [{:name, :==, "a"}])

      assert rebuild_old(key, "like", [purchase], [@rename_type, @rename_title]) ==
               {:ok, with_title("a")}
    end

    test "runs the function for no more readings of the arguments once one gives the key" do
      key = old_key(filter: [{:status, :==, :shipped}])

      assert rebuild_old(key, "with_status", [:shipped], [@rename_sent]) ==
               {:ok, with_status(:sent)}

      assert_received {:ran, :sent}
      refute_received {:ran, _status}
    end

    test "tries the next reading of the arguments when one gives another key" do
      ops = [%{op: :rename_attribute, entity_type: Order, from: :paid, to: :title}]

      assert rebuild_old(key(with_status(:paid)), "with_status", [:paid], ops) ==
               {:ok, with_status(:paid)}

      assert_received {:ran, :title}
      assert_received {:ran, :paid}
    end

    test "refuses as stale a key in the current names of something renamed" do
      assert rebuild_old(key(with_title("a")), "titled", ["a"], [@rename_title]) ==
               {:refused, :stale}
    end

    test "refuses as stale a query naming something new since" do
      ops = [%{op: :add_attribute, entity_type: Order, name: :title, type: :string, opts: []}]

      assert rebuild_old(key(with_title("a")), "titled", ["a"], ops) == {:refused, :stale}
    end

    test "answers a value another one goes out as with the rows of both" do
      key = old_key(filter: [{:status, :==, :paid}])

      assert {:ok, %Query{filter: [{:status, :in, [:paid, :sent]}]}} =
               rebuild_old(key, "with_status", [:paid], [@share_paid])
    end

    test "answers a value renamed since that another one goes out as, given in the tab's name" do
      ops = [%{@rename_sent | from: :settled, to: :paid}, @share_paid]

      key = old_key(filter: [{:status, :==, :settled}])

      assert {:ok, %Query{filter: [{:status, :in, [:paid, :sent]}]}} =
               rebuild_old(key, "with_status", [:settled], ops)
    end

    test "answers a list the tab repeats a value in that another one goes out as" do
      key = old_key(filter: [{:status, :in, [:paid, :paid]}])

      assert {:ok, %Query{filter: [{:status, :in, [:paid, :sent]}]}} =
               rebuild_old(key, "with_any_status", [[:paid, :paid]], [@share_paid])
    end

    test "answers a comparison with a value split since, whose parts the function lists" do
      key = old_key(filter: [{:status, :==, :paid}])

      assert {:ok, %Query{filter: [{:status, :in, [:paid, :sent]}]}} =
               rebuild_old(key, "settled", [], [@share_paid])
    end

    test "answers a page and a count in the tab's order" do
      entry = %{
        attributes: [{:status, :enum, values: [:paid, :draft]}],
        relationships: [],
        roles: [],
        uniques: []
      }

      reorder = %{
        op: :reorder_enum_values,
        entity_type: Order,
        attribute: :status,
        values: [:draft, :paid, :sent]
      }

      {:ok, lens} =
        Lens.build(%{Model.empty() | entity_types: %{Order => entry}}, [@share_paid, reorder])

      opts = [actor_user_id: nil, lens: Lens.resolve(lens, [Order]), synced_types: [Order]]
      page_key = old_key(skip: 2, sort: [status: :desc, id: :asc], take: 2)
      count_key = old_key(cardinality: :count, filter: [{:status, :>, :draft}], sort: [])

      assert {:ok, %Query{skip: 2, sort: sort, take: 2}} =
               rebuild(page_key, @orders, "page", [2], opts)

      assert sort == [{{:ranked, :status, [[:paid, :sent], [:draft]]}, :desc}, {:id, :asc}]

      # The tab has no value past a draft.
      assert {:ok, %Query{cardinality: :count, filter: [{:status, :in, []}]}} =
               rebuild(count_key, @orders, "count_past_draft", [], opts)
    end

    test "refuses as stale a key with a value others go out as that the function doesn't build" do
      for {filter, field, args} <- [
            {[{:status, :==, :paid}], "with_status", [:draft]},
            {[{:status, :!=, :paid}], "with_status", [:paid]},
            {[{:status, :in, [:paid, :sent]}], "settled", []},
            {[{:status, :==, :paid}], "titled", ["a"]}
          ] do
        assert rebuild_old(old_key(filter: filter), field, args, [@share_paid]) ==
                 {:refused, :stale}
      end
    end

    test "refuses as stale a query on an attribute deleted since, also with a value in its place" do
      entry = %{
        attributes: [{:name, :string, []}, {:title, :string, []}],
        relationships: [],
        roles: [],
        uniques: []
      }

      ops = [
        %{
          op: :delete_attribute,
          entity_type: Order,
          line: 1,
          name: :name,
          opts: [old_clients_get: %Value{term: {:name, [:title]}}]
        }
      ]

      {:ok, lens} = Lens.build(%{Model.empty() | entity_types: %{Order => entry}}, ops)
      opts = [actor_user_id: nil, lens: Lens.resolve(lens, [Order]), synced_types: [Order]]

      assert rebuild(old_key(filter: [{:name, :==, "a"}]), @orders, "titled", ["a"], opts) ==
               {:refused, :stale}

      assert rebuild(key(with_title("a")), @orders, "titled", ["a"], opts) ==
               {:ok, with_title("a")}
    end

    test "has the access rules judge the value a row has, not the one it goes out with" do
      [_draft, _paid, sent] =
        for status <- [:draft, :paid, :sent] do
          %{status: status}
          |> LazyInvoice.new()
          |> DB.create!()
        end

      {:ok, built} = Lens.build(Model.empty(), [%{@share_paid | entity_type: LazyInvoice}])
      lens = Lens.resolve(built, [LazyInvoice])
      key = old_key(entity: LazyInvoice, filter: [{:status, :==, :paid}])
      opts = [actor_user_id: nil, lens: lens, synced_types: [LazyInvoice]]

      assert {:ok, term} = rebuild(key, @orders, "invoices", [:paid], opts)

      # Only the sent ones may be read, which the tab has as paid.
      assert {:ok, [%LazyInvoice{id: id, status: :sent}], nil} =
               term
               |> read_term()
               |> read(nil, nil, lens)

      assert id == sent.id
    end

    test "answers a derived field read from an attribute called as the reference of a to-many new since" do
      put_derived_definitions([Order])

      attributes = [{:code, :string, []}, {:parts_id, :string, [optional: true]}]
      entry = %{attributes: attributes, relationships: [], roles: [], uniques: []}

      ops = [
        %{
          op: :delete_attribute,
          entity_type: Order,
          line: 1,
          name: :code,
          opts: [old_clients_get: %Value{term: {:coalesce, [name: [:parts_id], value: "none"]}}]
        },
        %{op: :add_relationship, entity_type: Order, name: :parts, opts: [], type: [Order]}
      ]

      model = put_in(Model.empty().entity_types[Order], entry)
      {:ok, lens} = Lens.build(model, ops)

      term =
        Order
        |> Stage.filter(coded?: true, title: "a")
        |> Stage.normalize()

      opts = [
        actor_user_id: nil,
        lens: Lens.resolve(lens, [Order]),
        synced_types: [Order]
      ]

      assert rebuild(key(term), @orders, "coded", ["a"], opts) == {:ok, term}
    end

    test "refuses as stale a query the field's function no longer returns" do
      key = old_key(filter: [{:name, :==, "a"}], take: 10)

      assert rebuild_old(key, "titled", ["a"], [@rename_title]) == {:refused, :stale}
    end

    test "refuses as stale another number of arguments" do
      key = old_key(filter: [{:name, :==, "a"}])

      assert rebuild_old(key, "titled", ["a", "b"], [@rename_title]) == {:refused, :stale}
    end

    test "refuses as raised a field whose function raises for every reading" do
      ops = [%{op: :rename_attribute, entity_type: Order, from: :paid, to: :title}]

      assert rebuild_old(key(Order), "raises_unless_sent", [:paid], ops) == {:refused, :raised}
    end

    test "refuses as the first reading is refused" do
      # Read as :sent the function returns a query, with another key, and read as it came it raises.
      assert rebuild_old(key(Order), "raises_unless_sent", [:shipped], [@rename_sent]) ==
               {:refused, :stale}

      # The other way around: read as :title it raises, and as it came it returns a query.
      ops = [%{op: :rename_attribute, entity_type: Order, from: :sent, to: :title}]

      assert rebuild_old(key(Order), "raises_unless_sent", [:sent], ops) == {:refused, :raised}
    end

    test "raises while the model is held, whichever reading finds out" do
      ops = [%{op: :rename_attribute, entity_type: Order, from: :sent, to: :title}]

      assert_error Hologram.StaleDataModelError, "held", fn ->
        rebuild_old(key(with_title("a")), "held_when_sent", [:sent], ops)
      end
    end
  end

  describe "restrict/2" do
    test "asks only about the rows with the given ids" do
      [asked, other, unmatched] =
        for name <- ["a", "a", "b"] do
          %{name: name}
          |> LazyModule.new()
          |> DB.create!()
        end

      query = named("a")

      term =
        query
        |> Stage.normalize()
        |> restrict([asked.id, unmatched.id])

      assert {:ok, [%LazyModule{id: id}], nil} = read_now(term, nil, nil)
      assert id == asked.id
      refute id == other.id
    end
  end
end
