defmodule Hologram.Sync.SubscriptionTest do
  # async: false - each test writes the query cache's persistent term, shared by the whole node.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.Sync.Subscription
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.Entity
  alias Hologram.Mutation.Record
  alias Hologram.Query.Stage
  alias Hologram.Query.Window
  alias Hologram.Sync.Carry
  alias Hologram.Sync.SubscriptionTest.Catalog
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module62, as: LazyModule
  alias Hologram.Test.Fixtures.Policy.Module17, as: Project
  alias Hologram.Test.Fixtures.Policy.Module66, as: LazyPolicy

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
    derived :computed, :string, fn nickname -> send(self(), {:ran, nickname}) && nickname end

    derived :computed_list, [:string], fn nickname ->
      send(self(), {:ran, nickname}) && [nickname]
    end

    derived :count, :integer, fn -> count(LazyModule) end
    derived :counts, [:integer], fn nickname -> send(self(), {:ran, nickname}) && [1] end
    derived :latest, LazyModule, fn -> one(sort(LazyModule, name)) end
    derived :eager, [Module2], fn -> Module2 end
    derived :exits, [LazyModule], fn -> exit(:boom) end
    derived :held, [LazyModule], fn -> raise(Hologram.StaleModelError, message: "held") end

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
      Record.claim!(replica_id, seq, Entity.generate_id(), nil, "h")
      Record.complete!(replica_id, seq, %{"dropped" => %{}, "status" => "confirmed"})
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

    test "doesn't hold for a window" do
      refute own_columns_of?(Stage.take(LazyModule, 2))
      refute own_columns_of?(Stage.skip(LazyModule, 2))
    end

    test "doesn't hold for one row or a count" do
      refute own_columns_of?(Stage.one(LazyModule))
      refute own_columns_of?(Stage.count(LazyModule))
    end
  end

  describe "read/3" do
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
  end

  describe "read_term/1" do
    test "embeds the rows a set is answered over" do
      term =
        Project
        |> Stage.filter(any: {[:labels], []})
        |> Stage.normalize()

      assert read_term(term) == Window.embed(term, true)
      refute read_term(term) == term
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
      assert_error Hologram.StaleModelError, "held", fn ->
        rebuild(all_key(), @module, "held", [], @opts)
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
