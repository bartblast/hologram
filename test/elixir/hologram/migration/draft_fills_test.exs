defmodule Hologram.Migration.DraftFillsTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Entity.Model
  alias Hologram.Migration.DraftFills
  alias Hologram.Migration.RowEffects

  @base """
  create_entity_type MyApp.Address do
    add_attribute :code, :string
    add_attribute :note, :string, optional: true
    add_attribute :street, :string
  end
  """

  defp ops(version, body), do: compile_migration(version, body).__hologram_migration__().ops

  # The answer for a draft whose first run dev applied on its own before the second.
  defp answer(applied_body, new_body) do
    model = Model.fold(Model.empty(), ops("20261208090000000", @base))
    applied = ops("20261208090000001", applied_body)
    new = ops("20261208090000002", new_body)

    dev = RowEffects.of([applied, new], model)
    production = RowEffects.of([applied ++ new], model)

    refute RowEffects.same?(dev, production)

    DraftFills.backfill_answer(applied ++ new, applied, model, dev, production)
  end

  describe "backfill_answer/5" do
    test "answers a default changed after the run that filled a required add on the add" do
      assert {:ok, answer} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :city, :string, default: "Rome"
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :city, default: "Paris"
                    end)
               )

      assert %{
               column: {"my_app_address", "city"},
               dev: "Rome",
               dev_held: {:value, "Rome"},
               entity_type: MyApp.Address,
               member: {:attribute, :city},
               op: %{op: :add_attribute, name: :city, opts: [default: "Rome"]},
               production: {:value, "Paris"},
               production_backfill?: true
             } = answer
    end

    test "offers no production backfill when production leaves the rows nil" do
      assert {:ok, answer} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :city, :string, default: "Rome"
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :city, optional: true
                    end)
               )

      assert %{
               dev: "Rome",
               member: {:attribute, :city},
               op: %{op: :add_attribute, name: :city},
               production: {:value, nil},
               production_backfill?: false
             } = answer
    end

    test "answers on the update of an existing column tightened with a default then loosened" do
      assert {:ok, answer} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :note, optional: false, default: "none"
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :note, optional: true
                    end)
               )

      assert %{
               dev: "none",
               dev_held: {:nils, "none"},
               member: {:attribute, :note},
               op: %{op: :update_attribute, name: :note},
               production: :other,
               production_backfill?: false
             } = answer
    end

    test "answers a column read by a computed one before the computed one" do
      assert {:ok, answer} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :zone, :string, default: "A"
                    end),
                 ~s{update_entity_type MyApp.Address do
                      update_attribute :zone, default: "B"
                      add_attribute :label, :string, backfill: fn zone -> String.upcase(zone) end
                    end}
               )

      assert %{dev: "A", member: {:attribute, :zone}, op: %{op: :add_attribute, name: :zone}} =
               answer
    end

    # A rename cuts a render chunk, so the renames come after the change of the default.
    test "follows the member back through a rename of it and of its entity type" do
      assert {:ok, answer} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :city, :string, default: "Rome"
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :city, default: "Paris"
                    end

                    rename_entity_type MyApp.Address, MyApp.Place

                    update_entity_type MyApp.Place do
                      rename_attribute :city, :town
                    end)
               )

      assert %{
               dev: "Rome",
               entity_type: MyApp.Place,
               member: {:attribute, :town},
               op: %{op: :add_attribute, entity_type: MyApp.Address, name: :city}
             } = answer
    end

    test "answers an enum attribute with the enum value" do
      assert {:ok, answer} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :phase, :enum, values: [:draft, :live], default: :draft
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :phase, default: :live
                    end)
               )

      assert %{dev: :draft, production: {:value, :live}, production_backfill?: true} = answer
    end

    test "answers with the add's default when a later run retypes the attribute" do
      assert {:ok, answer} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :rank, :integer, default: 1
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :rank, type: :string, default: "x"
                    end)
               )

      assert %{
               dev: 1,
               dev_held: {:value, "1"},
               op: %{op: :add_attribute, name: :rank},
               production: {:value, "x"},
               production_backfill?: false
             } = answer
    end

    test "answers production's value of another enum's type with no production backfill" do
      assert {:ok, answer} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :phase, :enum, values: [:draft, :live], default: :draft
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :phase, type: :string, default: "Fresh Value"
                    end)
               )

      assert %{dev: :draft, production: {:value, "Fresh Value"}, production_backfill?: false} =
               answer
    end

    test "answers with the add's default when a later run renames its enum value" do
      assert {:ok, answer} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :phase, :enum, values: [:draft, :live], default: :draft
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :phase, default: :live
                      rename_enum_value :phase, :draft, :sketch
                    end)
               )

      assert %{dev: :draft, op: %{op: :add_attribute, name: :phase}} = answer
    end

    test "answers one of two columns whose defaults changed, then the other once it's answered" do
      assert {:ok, %{member: {:attribute, :city}, dev: "Rome", production: {:value, "Paris"}}} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :city, :string, default: "Rome"
                      add_attribute :zip, :string, default: "00100"
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :city, default: "Paris"
                      update_attribute :zip, default: "20100"
                    end)
               )

      assert {:ok, %{member: {:attribute, :zip}, dev: "00100", production: {:value, "20100"}}} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :city, :string, default: "Rome", backfill: "Rome"
                      add_attribute :zip, :string, default: "00100"
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :city, default: "Paris"
                      update_attribute :zip, default: "20100"
                    end)
               )
    end

    test "answers a column production would refuse with no production backfill" do
      assert {:ok, answer} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :city, :string, default: "Rome"
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :city, default: nil
                    end)
               )

      assert %{
               dev: "Rome",
               member: {:attribute, :city},
               op: %{op: :add_attribute, name: :city},
               production: :refused,
               production_backfill?: false
             } = answer
    end

    test "answers a column whose constant production's cast refuses as refused" do
      assert {:ok, answer} =
               answer(
                 ~s(update_entity_type MyApp.Address do
                      add_attribute :score, :float, default: 2.0
                    end),
                 ~s(update_entity_type MyApp.Address do
                      update_attribute :score, default: 1.5
                      rename_attribute :score, :points
                      update_attribute :points, type: :integer, default: 3
                    end)
               )

      assert %{
               dev: 2,
               dev_held: {:value, 2},
               member: {:attribute, :points},
               op: %{op: :add_attribute, name: :score},
               production: :refused,
               production_backfill?: false
             } = answer
    end

    test "has no answer for a column production would refuse over a cast before a tightening" do
      assert answer(
               ~s(update_entity_type MyApp.Address do
                    update_attribute :note, type: :integer
                  end),
               ~s(update_entity_type MyApp.Address do
                    update_attribute :note, optional: false, default: 0
                  end)
             ) == :none
    end

    test "has no answer for a cast and its way back in two runs" do
      assert answer(
               ~s(update_entity_type MyApp.Address do
                    update_attribute :code, type: :integer
                  end),
               ~s(update_entity_type MyApp.Address do
                    update_attribute :code, type: :string
                  end)
             ) == :none
    end
  end
end
