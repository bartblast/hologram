defmodule HologramClusterTests.Migrations.V20261205130000000Test do
  use Hologram.Test.MigrationCase,
    async: true,
    migration: HologramClusterTests.Migrations.V20261205130000000

  alias HologramClusterTests.Entities.Ticket

  test "up keeps the status and the title" do
    assert up(Ticket, %{status: :open, title: "Printer"}) == %{status: :open, title: "Printer"}
  end

  test "old tabs get a waiting ticket as open" do
    assert down(Ticket, %{status: :waiting, title: "Printer"}) == %{
             status: :open,
             title: "Printer"
           }
  end

  test "a closed ticket comes back the same" do
    row = %{status: :closed, title: "Printer"}

    assert up(Ticket, down(Ticket, row)) == row
  end

  test "a waiting ticket comes back open" do
    assert up(Ticket, down(Ticket, %{status: :waiting})) == %{status: :open}
  end
end
