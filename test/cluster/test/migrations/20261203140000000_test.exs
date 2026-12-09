defmodule HologramClusterTests.Migrations.V20261203140000000Test do
  use Hologram.Test.MigrationCase,
    async: true,
    migration: HologramClusterTests.Migrations.V20261203140000000

  alias HologramClusterTests.Entities.Trip

  @row %{
    address: %{city: "Paris"},
    area: "EU",
    guides: [%{id: "g1"}],
    leader_id: "g3",
    name: "Paris"
  }

  describe "up" do
    test "the city moves into a new address and the title splits into area and name" do
      assert up(Trip, %{city: "Paris", guide_id: "g1", status: :draft, title: "EU: Paris"}) == %{
               address: %{city: "Paris"},
               area: "EU",
               guides: [%{id: "g1"}],
               name: "Paris",
               status: :draft
             }
    end

    test "a title without the separator leaves the name empty and no guide leaves no guides" do
      assert up(Trip, %{city: "Rome", guide_id: nil, title: "Rome"}) == %{
               address: %{city: "Rome"},
               area: "Rome",
               guides: [],
               name: ""
             }
    end

    test "the driver is deleted and the leader kept" do
      row = %{city: "Rome", driver_id: "g2", guide_id: nil, leader_id: "g3", title: "Rome"}

      assert %{leader_id: "g3"} = trip = up(Trip, row)
      refute Map.has_key?(trip, :driver_id)
    end
  end

  describe "down" do
    test "old tabs get the title, the city, the leader as the driver and the one guide" do
      assert down(Trip, @row) == %{
               city: "Paris",
               driver_id: "g3",
               guide_id: "g1",
               leader_id: "g3",
               title: "EU: Paris"
             }
    end

    test "old tabs get a confirmed trip as booked" do
      assert %{status: :booked} = down(Trip, Map.put(@row, :status, :confirmed))
    end

    test "old tabs aren't given a cancelled trip" do
      assert down(Trip, Map.put(@row, :status, :cancelled)) == :withheld
    end

    test "old tabs aren't given a trip with more than one guide" do
      assert down(Trip, %{@row | guides: [%{id: "g1"}, %{id: "g2"}]}) == :withheld
    end
  end

  describe "round trip" do
    test "a trip comes back the same" do
      assert up(Trip, down(Trip, @row)) == @row
    end

    test "a confirmed trip comes back booked" do
      assert up(Trip, down(Trip, Map.put(@row, :status, :confirmed))) ==
               Map.put(@row, :status, :booked)
    end
  end
end
