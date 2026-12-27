defmodule Hologram.Sync.InversesTest do
  # async: false - the kept meanings are persistent terms for the whole node.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Sync.Inverses

  alias Hologram.DB.Codec
  alias Hologram.Entity.Model
  alias Hologram.Sync.Inverses
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module30
  alias Hologram.Test.Fixtures.Entity.Module60
  alias Hologram.Test.Fixtures.Entity.Module61

  @stale_data_model_msg "the code changed since the last compile that validated the data model - fix the compile error, if there is one, and save again"

  defp label(entity_type), do: Codec.encode_enum_value(entity_type)

  defp lens!(ops) do
    {:ok, lens} = Lens.build(Model.empty(), ops)

    Lens.resolve(lens, Model.entity_types())
  end

  setup do
    on_exit(&reset_cache/0)

    reset_cache()
  end

  describe "meanings/1" do
    test "gives the source type and the relationship each inverse of a to-many reverses" do
      assert meanings()[label(Module61)] == %{holders: [label(Module60), "items"]}
    end

    # Module30 also has `replies`, and Module26 `messages` and `topic`, each of a to-one.
    test "leaves out an inverse of a to-one, and a type with no other" do
      assert meanings()[label(Module30)] == %{followers: [label(Module30), "follows"]}
      refute is_map_key(meanings(), label(Module26))
    end

    test "gives them in the names of the tab a lens is of" do
      lens =
        lens!([
          %{op: :rename_entity_type, from: MyApp.Holder, to: Module60},
          %{op: :rename_entity_type, from: MyApp.Item, to: Module61},
          %{op: :rename_relationship, entity_type: Module60, from: :things, to: :items}
        ])

      meanings = meanings(lens)

      assert meanings["MyApp.Item"] == %{holders: ["MyApp.Holder", "things"]}
      refute is_map_key(meanings, label(Module61))
      assert meanings[label(Module30)] == meanings()[label(Module30)]
    end

    test "leaves out what is new since for the tab a lens is of" do
      lens =
        lens!([
          %{op: :create_entity_type, entity_type: Module61},
          %{
            op: :add_relationship,
            entity_type: Module30,
            name: :follows,
            opts: [],
            type: [Module30]
          }
        ])

      meanings = meanings(lens)

      refute is_map_key(meanings, label(Module30))
      refute is_map_key(meanings, label(Module61))
      refute is_map_key(meanings, label(Lens.new_since()))
    end

    test "answers from the cache, by the lens" do
      lens = lens!([])

      :persistent_term.put({Inverses, nil}, %{"MyApp.Tag" => %{}})
      :persistent_term.put({Inverses, lens}, %{"MyApp.OldTag" => %{}})

      assert meanings() == %{"MyApp.Tag" => %{}}
      assert meanings(lens) == %{"MyApp.OldTag" => %{}}
    end

    test "keeps what it worked out for the calls after it" do
      lens = lens!([])

      assert :persistent_term.get({Inverses, nil}, nil) == nil
      assert :persistent_term.get({Inverses, lens}, nil) == nil

      assert meanings() == :persistent_term.get({Inverses, nil})
      assert meanings(lens) == :persistent_term.get({Inverses, lens})
    end

    test "keeps one entry for lenses that differ in the deleted types they name alone" do
      lens = lens!([])

      meanings(%{lens | deleted_types: [MyApp.Gone]})
      meanings(%{lens | deleted_types: [MyApp.Gone, MyApp.Lost]})

      assert [{{Inverses, ^lens}, _meanings}] =
               Enum.filter(:persistent_term.get(), &match?({{Inverses, _lens}, _meanings}, &1))
    end

    test "raises when the model is under a hold, even when cached" do
      on_exit(&Model.release/0)

      meanings()
      Model.hold()

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn -> meanings() end
    end
  end

  describe "reset_cache/0" do
    test "drops what was worked out, with and without a lens" do
      lens = lens!([])

      meanings()
      meanings(lens)

      assert reset_cache() == :ok

      assert :persistent_term.get({Inverses, nil}, nil) == nil
      assert :persistent_term.get({Inverses, lens}, nil) == nil
    end
  end
end
