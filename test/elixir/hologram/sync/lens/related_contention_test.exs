defmodule Hologram.Sync.Lens.RelatedContentionTest do
  # What's read of related rows and who may read them is asked in separate statements, so access that
  # changes between the two is what one snapshot has to hold against. It takes sessions seeing each
  # other's commits, which only the scratch tier has. The load is parked after it by a lock on the
  # one table only the read rule of the related rows reads.
  #
  # async: false - the tier's modules run one at a time, and calls are counted in every process.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Sync.Lens.Related

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Lens.StandIn
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module1
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module2
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module3
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module4
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module5
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module6

  @entity_types [Module1, Module2, Module3, Module4, Module5, Module6, Module14]

  setup %{scratch: scratch} do
    route(scratch, fn -> SchemaReconciler.reconcile(DB.reconciliation_context()) end)

    :ok
  end

  defp create(entity_type, values) do
    values
    |> entity_type.new()
    |> DB.create!()
  end

  # Locks the given type's table until the test lets go, then runs the given function and commits.
  defp hold_table(entity_type, fun, test_pid) do
    Connection.transaction(fn ->
      table = Mapper.table_name(entity_type)
      statement = ~s|LOCK TABLE "hologram_data"."#{table}" IN ACCESS EXCLUSIVE MODE|
      {:ok, _result} = Connection.query(statement, [])

      send(test_pid, :holding)

      receive do
        :release -> fun.()
      end
    end)
  end

  # The tab's trips had a city, deleted since, which is their place's now.
  defp lens do
    model = Model.from_modules(@entity_types)
    add = %{op: :add_attribute, entity_type: Module1, name: :city, opts: [], type: :string}

    delete = %{
      op: :delete_attribute,
      entity_type: Module1,
      line: 3,
      name: :city,
      opts: [old_clients_get: %Value{term: {:name, [:place, :city]}}]
    }

    {:ok, stand_in} = StandIn.from_option(delete, {Model.fold_op(model, add), model})
    city = %{kind: :attribute, opts: [], required?: true, stand_in: stand_in, type: :string}

    entry = %{
      attributes: %{},
      enums: %{},
      given: %{city: city},
      merged: %{},
      old: Module1,
      relationships: %{},
      required: [],
      reshaped: [],
      roles: %{}
    }

    %Lens{types: %{Module1 => entry}}
  end

  defp on_own_session(scratch_opts, fun) do
    {:ok, session} = Postgrex.start_link(scratch_opts)

    route(session, fun)
  end

  test "a row shown to the user after it was read is still one they couldn't read", %{
    scratch: scratch,
    scratch_opts: scratch_opts
  } do
    {alice, place, trip} =
      route(scratch, fn ->
        alice = create(Module14, %{email: "alice@example.com"})
        place = create(Module2, %{city: "Rome", open: false})

        {alice, place, create(Module1, %{place_id: place.id})}
      end)

    show = fn -> create(Module6, %{place_id: place.id, user_id: alice.id}) end
    test_pid = self()

    holder =
      Task.async(fn ->
        on_own_session(scratch_opts, fn -> hold_table(Module6, show, test_pid) end)
      end)

    assert_receive :holding, 5_000

    reader =
      Task.async(fn ->
        on_own_session(scratch_opts, fn -> given(lens(), Module1, [trip.id], alice.id) end)
      end)

    wait_for_blocked_sessions(scratch_opts, 1)

    send(holder.pid, :release)
    assert {:ok, _member} = Task.await(holder)
    assert Task.await(reader) == %{trip.id => :none}

    trip_id = trip.id

    assert %{^trip_id => {:ok, %{city: "Rome"}, _revisions}} =
             route(scratch, fn -> given(lens(), Module1, [trip.id], alice.id) end)
  end

  # The trips and their places are each read by one statement and checked by another.
  test "many rows take as many statements as one", %{scratch: scratch} do
    route(scratch, fn ->
      ids =
        for city <- ["Oslo", "Paris", "Rome"] do
          place = create(Module2, %{city: city})

          create(Module1, %{place_id: place.id}).id
        end

      counts =
        for asked <- [Enum.take(ids, 1), ids] do
          count_calls({Connection, :query, 3}, fn ->
            given = given(lens(), Module1, asked, nil)

            assert map_size(given) == length(asked)
            refute :none in Map.values(given)
          end)
        end

      assert counts == [4, 4]
    end)
  end
end
