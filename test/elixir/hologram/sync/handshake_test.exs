defmodule Hologram.Sync.HandshakeTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Sync.Handshake
  import Hologram.Test.Stubs

  alias Hologram.DB.Codec
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Policy
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module3

  use_module_stub :query_cache

  # The rules this build enforces, stood in the cache so a test can name them: hashing the suite's
  # whole model reads derived field definitions no test of the handshake puts.
  @policy_digest "0123456789abcdef0123456789abcdef"

  setup do
    on_exit(&Policy.reset_model_facts_cache/0)
    on_exit(&Lens.reset_cache/0)

    :persistent_term.put({Policy, :digest}, @policy_digest)

    setup_query_cache(QueryCacheStub, false)

    syncing_lazily([])

    :ok
  end

  # This build syncs Module2 and Module3, the given ones of them lazily.
  defp syncing_lazily(lazy_types) do
    :persistent_term.put(QueryCacheStub.persistent_term_key(), %{
      lazy_types: lazy_types,
      permission_checking?: false,
      synced_types: [Module2, Module3]
    })
  end

  @old_version "20260101000000000"

  # What a bundle built at the old point sends (see `Hologram.Migration.History.client_digest/2`).
  @old_client_digest History.client_digest("0ld", [@old_version])
  @current_version "20260201000000000"

  # A history as the migration table and the release's migrations give it, stood in the history's
  # cache so the handshake reads it without a database: the tab's point creates MyApp.OldTask with
  # a `title`, and the file after it renames the type to Module2 and `title` to `c`, or does what
  # the test gives instead. The tab's point also runs the given ops.
  defp stand_history(later_ops \\ nil, more_old_ops \\ []) do
    later_ops =
      later_ops ||
        [
          %{op: :rename_entity_type, from: MyApp.OldTask, to: Module2},
          %{op: :rename_attribute, entity_type: Module2, from: :title, to: :c}
        ]

    migrations = [
      %{
        ops: [
          %{op: :create_entity_type, entity_type: MyApp.OldTask},
          %{op: :add_attribute, entity_type: MyApp.OldTask, name: :title, type: :string, opts: []}
          | more_old_ops
        ],
        version: @old_version
      },
      %{ops: later_ops, version: @current_version}
    ]

    # Folding to the running model, as a consistent release's files do.
    history = %{
      Lens.history(%{@old_version => "0ld", @current_version => Model.digest()}, migrations)
      | data_model_digest: Model.digest()
    }

    :persistent_term.put({History, :history, Model.digest()}, {:ok, history})
  end

  defp old_greeting(overrides \\ %{}) do
    greeting(
      Map.merge(
        %{data_model_digest: @old_client_digest, synced_types: ["MyApp.OldTask"]},
        overrides
      )
    )
  end

  defp greeting(overrides \\ %{}) do
    Map.merge(
      %{
        cursor: nil,
        data_model_digest: Model.digest(),
        page: MyApp.BoardPage,
        protocol_version: Frame.protocol_version()
      },
      overrides
    )
  end

  describe "check/1" do
    test "serves a client speaking this build's protocol and model" do
      assert check(greeting()) ==
               {:sync, MyApp.BoardPage, nil, @policy_digest, false, %{lens: nil, types: nil}}
    end

    test "takes the page the client names at face value" do
      assert check(greeting(%{page: MyApp.SomeOtherPage})) ==
               {:sync, MyApp.SomeOtherPage, nil, @policy_digest, false, %{lens: nil, types: nil}}
    end

    test "passes a returning client's place through without reading it" do
      assert check(greeting(%{cursor: "g8uxAAAAZQ"})) ==
               {:sync, MyApp.BoardPage, "g8uxAAAAZQ", @policy_digest, false,
                %{lens: nil, types: nil}}
    end

    # A place this build cannot read is still the log's business, not the bundle's - answering it
    # here would put the same decision in two places and let them disagree.
    test "passes a place it cannot make sense of through just the same" do
      assert check(greeting(%{cursor: "not a cursor"})) ==
               {:sync, MyApp.BoardPage, "not a cursor", @policy_digest, false,
                %{lens: nil, types: nil}}
    end

    test "serves a client arriving for the first time, which names no place" do
      first_visit = Map.delete(greeting(), :cursor)

      assert check(first_visit) ==
               {:sync, MyApp.BoardPage, nil, @policy_digest, false, %{lens: nil, types: nil}}
    end

    # A deploy that changed only policies leaves the model as it was, so the client is served - and
    # told the rules it is behind on beside its rows.
    test "serves a client built with other rules, saying its rules are behind" do
      assert check(greeting(%{policy_digest: "fedcba9876543210fedcba9876543210"})) ==
               {:sync, MyApp.BoardPage, nil, @policy_digest, true, %{lens: nil, types: nil}}
    end

    test "serves a client built with this build's rules as current" do
      assert check(greeting(%{policy_digest: @policy_digest})) ==
               {:sync, MyApp.BoardPage, nil, @policy_digest, false, %{lens: nil, types: nil}}
    end

    # Every bundle names the rules it answers by, so a greeting naming none is a test client's.
    test "serves a client naming no rules as current" do
      assert check(greeting(%{policy_digest: nil})) ==
               {:sync, MyApp.BoardPage, nil, @policy_digest, false, %{lens: nil, types: nil}}
    end

    test "serves a client whose bundle syncs lazily the types this build does" do
      syncing_lazily([Module3])

      assert check(greeting(%{lazy_types: [inspect(Module3)]})) ==
               {:sync, MyApp.BoardPage, nil, @policy_digest, false, %{lens: nil, types: nil}}
    end

    test "serves a client whose bundle syncs no type lazily, as this build does" do
      assert check(greeting(%{lazy_types: []})) ==
               {:sync, MyApp.BoardPage, nil, @policy_digest, false, %{lens: nil, types: nil}}
    end

    # The sync mode stays out of the data model digest, so a deploy changing only a type's mode
    # leaves the client's model current.
    test "reloads a client whose bundle syncs lazily a type this build syncs whole" do
      assert check(greeting(%{lazy_types: [inspect(Module3)]})) == {:reload, :sync_mode}
    end

    # A deploy reaching a lazy type the bundle never reads widens what this build syncs, and the
    # bundle asks for none of its rows.
    test "serves a client whose bundle doesn't sync a type this build syncs lazily" do
      syncing_lazily([Module3])

      greeting = greeting(%{lazy_types: [], synced_types: [inspect(Module2)]})

      assert check(greeting) ==
               {:sync, MyApp.BoardPage, nil, @policy_digest, false, %{lens: nil, types: nil}}
    end

    test "reloads a client whose bundle syncs whole a type it names that this build syncs lazily" do
      syncing_lazily([Module3])

      greeting = greeting(%{lazy_types: [], synced_types: [inspect(Module2), inspect(Module3)]})

      assert check(greeting) == {:reload, :sync_mode}
    end

    test "reloads a client not naming its types whose bundle syncs lazily a type this build syncs whole" do
      syncing_lazily([Module3])

      assert check(greeting(%{lazy_types: [inspect(Module2)]})) == {:reload, :sync_mode}
    end

    # A test client names none, and so does a bundle whose lists are too long to carry together.
    test "serves a client naming no lazy types as current" do
      syncing_lazily([Module3])

      assert check(greeting()) ==
               {:sync, MyApp.BoardPage, nil, @policy_digest, false, %{lens: nil, types: nil}}
    end

    test "reloads a client speaking another protocol version" do
      assert check(greeting(%{protocol_version: Frame.protocol_version() + 1})) ==
               {:reload, :protocol_version}
    end

    test "reloads a client built against a model the history doesn't know" do
      stand_history()

      assert check(greeting(%{data_model_digest: "a3f9c2", synced_types: []})) ==
               {:reload, :data_model_digest}
    end

    test "serves a client built against an earlier point of the history through a lens" do
      stand_history()

      assert {:sync, MyApp.BoardPage, nil, @policy_digest, false,
              %{data_model_digest: data_model_digest, lens: lens, types: [Module2]}} =
               check(old_greeting(%{cursor: nil}))

      # The model the lens translates from, which the start checks again.
      assert data_model_digest == Model.digest()

      assert Lens.old_type(lens, Module2) == MyApp.OldTask
      assert Lens.old_attribute(lens, Module2, :c) == :title
    end

    # A bundle of a Hologram from before client digests sends the bare digest of its model.
    test "serves a client built before client digests through a lens" do
      stand_history()

      assert {:sync, MyApp.BoardPage, nil, @policy_digest, false, %{lens: lens, types: [Module2]}} =
               check(old_greeting(%{data_model_digest: "0ld"}))

      assert Lens.old_attribute(lens, Module2, :c) == :title
    end

    # The current rules name what the current model calls things, and would be judged over rows in
    # the client's shape.
    test "never says an old client's rules are behind" do
      stand_history()

      assert {:sync, _page, _cursor, _policy_digest, false, _serving} =
               check(old_greeting(%{policy_digest: "fedcba9876543210fedcba9876543210"}))
    end

    test "passes an old client's place through" do
      stand_history()

      assert {:sync, _page, "g8uxAAAAZQ", _policy_digest, _stale_rules?, _serving} =
               check(old_greeting(%{cursor: "g8uxAAAAZQ"}))
    end

    test "reloads an old client whose greeting says nothing of the types its bundle syncs" do
      stand_history()

      assert check(Map.delete(old_greeting(), :synced_types)) == {:reload, :data_model_digest}
    end

    test "serves an old client whose bundle syncs no type nothing" do
      stand_history()

      assert {:sync, _page, _cursor, _policy_digest, false, %{types: []}} =
               check(old_greeting(%{synced_types: []}))
    end

    # No rows of a type only an older build's code read are coming, since this build syncs none.
    test "reloads an old client naming a type this build doesn't sync" do
      stand_history()

      assert check(old_greeting(%{synced_types: ["MyApp.OldTask", "MyApp.Gone"]})) ==
               {:reload, :data_model_digest}
    end

    test "serves an old client whose bundle syncs lazily, under its old name, the type this build does" do
      stand_history()
      syncing_lazily([Module2])

      assert {:sync, _page, _cursor, _policy_digest, false, %{types: [Module2]}} =
               check(old_greeting(%{lazy_types: ["MyApp.OldTask"]}))
    end

    # An old tab never gets a type served the other way round.
    test "reloads an old client whose bundle syncs whole a type this build syncs lazily" do
      stand_history()
      syncing_lazily([Module2])

      assert check(old_greeting(%{lazy_types: []})) == {:reload, :sync_mode}
    end

    test "reloads an old client whose bundle syncs lazily a type this build syncs whole" do
      stand_history()

      assert check(old_greeting(%{lazy_types: ["MyApp.OldTask"]})) == {:reload, :sync_mode}
    end

    # The tab names Module3 nowhere, so it is never served it, whatever its mode.
    test "serves an old client whatever the mode of a type it isn't served" do
      stand_history()
      syncing_lazily([Module3])

      assert {:sync, _page, _cursor, _policy_digest, false, %{types: [Module2]}} =
               check(old_greeting(%{lazy_types: []}))
    end

    # A tab built before a migration whose file swaps its title and subtitle through a temporary
    # name, ending at a model of the same digest: the history places the tab's client digest, of the
    # same model digest with fewer files, at the point before the swap, and the running build's
    # client digest is another, as its files are more.
    defp stand_swap do
      swap =
        for {from, to} <- [title: :middle, subtitle: :title, middle: :subtitle],
            do: %{op: :rename_attribute, entity_type: Module2, from: from, to: to}

      subtitle = %{
        op: :add_attribute,
        entity_type: MyApp.OldTask,
        name: :subtitle,
        type: :string,
        opts: []
      }

      stand_history([%{op: :rename_entity_type, from: MyApp.OldTask, to: Module2} | swap], [
        subtitle
      ])

      {:ok, history} = :persistent_term.get({History, :history, Model.digest()})
      positions = %{History.client_digest(Model.digest(), [@old_version]) => [@old_version]}

      :persistent_term.put(
        {History, :history, Model.digest()},
        {:ok, %{history | positions: positions}}
      )

      :persistent_term.put(
        {History, :client_digest, Model.digest()},
        History.client_digest(Model.digest(), [@old_version, @current_version])
      )
    end

    test "serves a client built before a swap that keeps the model digest through a lens" do
      stand_swap()
      old_client_digest = History.client_digest(Model.digest(), [@old_version])

      assert {:sync, MyApp.BoardPage, nil, @policy_digest, false,
              %{lens: %Lens{} = lens, types: [Module2]}} =
               check(old_greeting(%{data_model_digest: old_client_digest}))

      assert Lens.old_attribute(lens, Module2, :title) == :subtitle
      assert Lens.old_attribute(lens, Module2, :subtitle) == :title
    end

    # The table records the running model's digest for both points, and a bundle of either one
    # from before client digests sends it bare.
    test "reloads a client built before client digests across a swap that keeps the model digest" do
      stand_swap()

      {:ok, %{migrations: migrations}} = :persistent_term.get({History, :history, Model.digest()})
      recorded = %{@old_version => Model.digest(), @current_version => Model.digest()}
      history = %{Lens.history(recorded, migrations) | data_model_digest: Model.digest()}

      :persistent_term.put({History, :history, Model.digest()}, {:ok, history})

      assert check(old_greeting(%{data_model_digest: Model.digest()})) ==
               {:reload, :data_model_digest}
    end

    test "serves a client sending the running build's client digest as current" do
      stand_swap()

      client_digest = History.client_digest(Model.digest(), [@old_version, @current_version])

      assert check(greeting(%{data_model_digest: client_digest})) ==
               {:sync, MyApp.BoardPage, nil, @policy_digest, false, %{lens: nil, types: nil}}
    end

    test "reloads an old client across a change renaming can't give back" do
      stand_history([%{op: :delete_attribute, entity_type: MyApp.OldTask, name: :title}])

      assert check(old_greeting()) == {:reload, :data_model_digest}
    end

    # A tab whose MyApp.OldTask was renamed to Module2, and whose MyApp.Comment and MyApp.Note were
    # deleted.
    defp stand_deletes do
      deletes =
        for entity_type <- [MyApp.Comment, MyApp.Note],
            do: %{op: :delete_entity_type, entity_type: entity_type, opts: [old_clients_get: []]}

      renames = [
        %{op: :rename_entity_type, from: MyApp.OldTask, to: Module2},
        %{op: :rename_attribute, entity_type: Module2, from: :title, to: :c}
      ]

      creates = Enum.map(deletes, &%{op: :create_entity_type, entity_type: &1.entity_type})

      stand_history(renames ++ deletes, creates)
    end

    test "serves an old client naming a deleted type the others, and names the type in its lens" do
      stand_deletes()

      assert {:sync, _page, _cursor, _policy_digest, false,
              %{lens: %Lens{deleted_types: [MyApp.Comment]}, types: [Module2]}} =
               check(old_greeting(%{synced_types: ["MyApp.Comment", "MyApp.OldTask"]}))
    end

    test "serves an old client naming only a deleted type nothing" do
      stand_deletes()

      assert {:sync, _page, _cursor, _policy_digest, false,
              %{lens: %Lens{deleted_types: [MyApp.Comment]}, types: []}} =
               check(old_greeting(%{synced_types: ["MyApp.Comment"]}))
    end

    test "serves an old client a type renamed to a deleted one's name under its own old name" do
      stand_history(
        [
          %{op: :delete_entity_type, entity_type: Module2, opts: [old_clients_get: []]},
          %{op: :rename_entity_type, from: MyApp.OldTask, to: Module2}
        ],
        [%{op: :create_entity_type, entity_type: Module2}]
      )

      greeting =
        old_greeting(%{synced_types: ["MyApp.OldTask", Codec.encode_enum_value(Module2)]})

      assert {:sync, _page, _cursor, _policy_digest, false,
              %{lens: %Lens{deleted_types: [Module2]} = lens, types: [Module2]}} = check(greeting)

      assert Lens.old_type(lens, Module2) == MyApp.OldTask
    end

    test "serves an old client whose bundle syncs a deleted type lazily" do
      stand_deletes()
      syncing_lazily([Module2])

      synced_types = ["MyApp.Comment", "MyApp.OldTask"]

      assert {:sync, _page, _cursor, _policy_digest, false,
              %{lens: %Lens{deleted_types: [MyApp.Comment]}, types: [Module2]}} =
               check(old_greeting(%{lazy_types: synced_types, synced_types: synced_types}))

      assert check(old_greeting(%{lazy_types: ["MyApp.Comment"], synced_types: synced_types})) ==
               {:reload, :sync_mode}
    end

    test "reloads an old client across a deleted type whose op doesn't say what old clients get" do
      stand_history(
        [
          %{op: :rename_entity_type, from: MyApp.OldTask, to: Module2},
          %{op: :delete_entity_type, entity_type: MyApp.Comment}
        ],
        [%{op: :create_entity_type, entity_type: MyApp.Comment}]
      )

      assert check(old_greeting()) == {:reload, :data_model_digest}
    end

    # The protocol decides how the rest of the greeting is even spelled, so a version this build
    # does not speak is answered before anything else in it is believed.
    test "reloads on the protocol version before looking at the model" do
      disagreeing = greeting(%{data_model_digest: "a3f9c2", protocol_version: 99})

      assert check(disagreeing) == {:reload, :protocol_version}
    end

    test "leaves a client that said nothing about sync alone" do
      assert check(%{}) == :no_sync
    end

    # Neither the model nor its digest can be read under a hold, so the answer waits for the
    # release.
    test "holds off a client arriving while the data model is held" do
      on_exit(&Model.release/0)

      arriving = greeting()
      Model.hold()

      assert check(arriving) == :held
    end

    test "leaves a client that said only part of it alone" do
      assert check(%{page: MyApp.BoardPage}) == :no_sync
    end

    # The other side of this - a build with NO entity types answering :no_sync - cannot be shown
    # here, because this suite's own model has twenty of them and nothing stubs the reflection.
    # It is asserted in the umbrella app, which declares none, and which is where the crash this
    # gate exists to prevent actually happened.
    test "serves a client of a build that has a data model" do
      refute Hologram.Reflection.list_entities() == []
      assert {:sync, _page, _cursor, _policy_digest, _stale_rules?, _serving} = check(greeting())
    end
  end
end
