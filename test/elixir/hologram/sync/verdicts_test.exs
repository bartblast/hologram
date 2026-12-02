defmodule Hologram.Sync.VerdictsTest do
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.Sync.Verdicts
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.DB
  alias Hologram.Entity
  alias Hologram.Policy
  alias Hologram.Sync.Frame
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Policy.Module1, as: PolicyModule1
  alias Hologram.Test.Fixtures.Policy.Module5, as: PolicyModule5
  alias Hologram.Test.Fixtures.Policy.Module65, as: LazyChild
  alias Hologram.Test.Fixtures.Policy.Module66, as: LazyPolicy
  alias Hologram.Test.Fixtures.Policy.Readers.Module24, as: ReadersTask

  use_module_stub :query_cache

  # A task may be deleted while its board holds no card by the user - read through the task's
  # board, so a task with no board has an empty set, answered without reading the database: yes for
  # a user, and no for a visitor, since the rule asks about the actor.
  defmodule VerdictBoard do
    use Hologram.Entity

    relationship :cards, [__MODULE__.Card], inverse: board

    allow :read

    defmodule Card do
      use Hologram.Entity

      relationship :author, Hologram.Test.Fixtures.Entity.Module14, optional: true
      relationship :board, Hologram.Sync.VerdictsTest.VerdictBoard, optional: true

      allow :read
    end
  end

  defmodule VerdictTask do
    use Hologram.Entity

    relationship :board, VerdictBoard, optional: true

    allow :read
    allow :delete, when: none(card <- board.cards, card.author_id == user_id())
  end

  setup do
    stub_with(QueryCacheMock, QueryCacheStub)
    :persistent_term.put(QueryCacheStub.persistent_term_key(), %{permission_checking?: true})

    on_exit(fn -> :persistent_term.erase(QueryCacheStub.persistent_term_key()) end)
  end

  defp delete_key do
    Policy.verdict_key(VerdictTask, :delete)
  end

  defp task, do: %{VerdictTask.new() | id: Entity.generate_id()}

  describe "recheck_stale/4" do
    defp child(attrs) do
      top =
        attrs
        |> PolicyModule1.new()
        |> DB.create!()

      middle =
        [parent_id: top.id]
        |> PolicyModule5.new()
        |> DB.create!()

      [parent_id: middle.id]
      |> LazyChild.new()
      |> DB.create!()
    end

    test "returns the rows whose verdicts differ from what was told, in the order given" do
      author =
        %{email: "author@example.com"}
        |> Module14.new()
        |> DB.create!()

      first = child(author_id: author.id, priority: 1, public: true)
      told = child(priority: 1, public: true)
      last = child(priority: 2, public: true)

      for user_id <- [nil, "not_an_entity_id", 42, Entity.generate_id(), author.id] do
        update_key = Policy.verdict_key(LazyChild, :update)

        stale_verdicts =
          user_id
          |> Frame.row_verdicts(first)
          |> Map.update!(update_key, &(not &1))

        told_verdicts = %{
          first.id => stale_verdicts,
          told.id => Frame.row_verdicts(user_id, told)
        }

        assert [{^last, last_verdicts}, {^first, first_verdicts}] =
                 recheck_stale(LazyChild, [last, told, first], told_verdicts, user_id)

        assert last_verdicts == Frame.row_verdicts(user_id, last)
        assert first_verdicts == Frame.row_verdicts(user_id, first)
        assert first_verdicts[update_key] == (user_id == author.id)
      end
    end

    test "returns the rows of every statement" do
      put_sync_limits(rows_per_frame: 1)

      first = child(public: true)
      last = child(public: true)

      assert [{^first, _first_verdicts}, {^last, _last_verdicts}] =
               recheck_stale(LazyChild, [first, last], %{}, nil)
    end

    test "leaves out a row the user may not read" do
      assert recheck_stale(LazyChild, [child(public: false)], %{}, nil) == []
    end

    test "returns nothing for no rows" do
      assert recheck_stale(LazyChild, [], %{}, nil) == []
    end

    test "returns nothing for a type the server sends no verdict on" do
      row =
        [public: true]
        |> LazyPolicy.new()
        |> DB.create!()

      assert recheck_stale(LazyPolicy, [row], %{row.id => %{"k" => true}}, nil) == []
    end

    test "returns nothing in a build where no client checks permissions" do
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{permission_checking?: false})

      row = child(public: true)

      assert recheck_stale(LazyChild, [row], %{row.id => %{"k" => true}}, nil) == []
    end
  end

  describe "remember/2" do
    test "records the verdicts a put carries, and forgets them for a put carrying none" do
      told = remember(%{}, [%{data: %{"$verdicts": %{"k" => true}}, id: "a", op: :put_entity}])

      assert told == %{"a" => %{"k" => true}}
      assert remember(told, [%{data: %{}, id: "a", op: :put_entity}]) == %{}
    end

    test "replaces the verdicts a patch carries and leaves them for a patch carrying none" do
      told = %{"a" => %{"k" => true}}

      assert remember(told, [%{data: %{"$verdicts": %{"k" => false}}, id: "a", op: :patch_entity}]) ==
               %{"a" => %{"k" => false}}

      assert remember(told, [%{data: %{c: "x"}, id: "a", op: :patch_entity}]) == told
    end

    test "forgets the verdicts of a row that left the client" do
      assert remember(%{"a" => %{"k" => true}}, [%{id: "a", op: :unsync_entity}]) == %{}
    end

    test "forgets the verdicts of a row put and then unsynced in the same deltas" do
      deltas = [
        %{data: %{"$verdicts": %{"k" => true}}, id: "a", op: :put_entity},
        %{id: "a", op: :unsync_entity}
      ]

      assert remember(%{}, deltas) == %{}
    end
  end

  describe "patches/2" do
    test "puts the stale verdicts of a patched row beside its changes" do
      row = task()

      assert patches([{row, %{c: "x"}}], [{row, %{"k" => false}}]) == [
               {row, %{c: "x"}, %{"k" => false}}
             ]
    end

    test "leaves no verdicts on a patched row whose verdicts did not move" do
      row = task()

      assert patches([{row, %{c: "x"}}], []) == [{row, %{c: "x"}, nil}]
    end

    test "adds a patch naming no value for a row whose verdicts alone moved, in id order after the others" do
      patched = %{task() | id: "b"}
      first = %{task() | id: "c"}
      last = %{task() | id: "d"}

      assert patches([{patched, %{c: "x"}}], [{last, %{"k" => true}}, {first, %{"k" => false}}]) ==
               [
                 {patched, %{c: "x"}, nil},
                 {first, %{}, %{"k" => false}},
                 {last, %{}, %{"k" => true}}
               ]
    end
  end

  describe "moved/2" do
    test "returns the verdicts that differ from what was told, in the order given" do
      first = task()
      last = task()
      told = %{first.id => %{delete_key() => true}, last.id => %{delete_key() => true}}

      row_verdicts = [
        {last, %{delete_key() => false}},
        {first, %{delete_key() => true}}
      ]

      assert moved(row_verdicts, told) == [{last, %{delete_key() => false}}]
    end

    test "takes a row nothing was told of as told no verdicts" do
      row = task()

      assert moved([{row, %{}}], %{}) == []
      assert moved([{row, %{delete_key() => true}}], %{}) == [{row, %{delete_key() => true}}]
    end
  end

  describe "stale/3" do
    test "returns a row whose verdicts differ from what was told" do
      row = task()

      assert stale([row], %{}, Entity.generate_id()) == [{row, %{delete_key() => true}}]
    end

    test "returns the rows in the order given" do
      first = task()
      last = task()

      assert stale([last, first], %{}, Entity.generate_id()) == [
               {last, %{delete_key() => true}},
               {first, %{delete_key() => true}}
             ]
    end

    test "returns nothing for a row whose verdicts are what was told" do
      row = task()
      told = %{row.id => %{delete_key() => true}}

      assert stale([row], told, Entity.generate_id()) == []
    end

    test "returns a row whose verdicts moved from what was told" do
      row = task()

      assert stale([row], %{row.id => %{delete_key() => true}}, nil) == [
               {row, %{delete_key() => false}}
             ]
    end

    # The task's read rule holds a role on the team its project names, and no client holds a
    # project, so the server answers its read rules - true for every reader it sends the row to.
    test "returns a row whose read verdict was never told" do
      row = %{ReadersTask.new() | id: Entity.generate_id()}
      key = Policy.verdict_key(ReadersTask, :read)

      assert stale([row], %{}, Entity.generate_id()) == [{row, %{key => true}}]
    end

    test "returns nothing for a row of a type the server sends no verdict on" do
      assert stale([Module2.new(a: true)], %{}, nil) == []
    end
  end
end
