defmodule HologramFeatureTests.DynamicDispatchTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CallGraph.DynamicDispatchPage
  alias HologramFeatureTests.CallGraph.DynamicDispatchTargetPage

  defp datetime_warsaw(hour) do
    "#DateTime<2024-06-15 #{hour}:00:00+02:00 CEST Europe/Warsaw>"
  end

  defp visit_and_put_time_zone_database(session) do
    session
    |> visit(DynamicDispatchPage)
    |> click(button("Calendar.put_time_zone_database/1"))
    |> assert_text(css("#result"), ":time_zone_database_put")
  end

  feature "Date.new/3", %{session: session} do
    session
    |> visit(DynamicDispatchPage)
    |> click(button("Date.new"))
    |> assert_text(css("#result"), "{:ok, ~D[2024-06-15]}")
  end

  describe "default time zone database, Etc/UTC" do
    feature "DateTime.add/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.add/2 (Etc/UTC)"))
      |> assert_text(css("#result"), "~U[2024-06-15 13:00:00Z]")
    end

    feature "DateTime.from_naive/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.from_naive/2 (Etc/UTC)"))
      |> assert_text(css("#result"), "{:ok, ~U[2024-06-15 12:00:00Z]}")
    end

    feature "DateTime.new/3", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.new/3 (Etc/UTC)"))
      |> assert_text(css("#result"), "{:ok, ~U[2024-06-15 12:00:00Z]}")
    end

    feature "DateTime.now/1", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.now/1 (Etc/UTC)"))
      |> assert_text(css("#result"), inspect("Etc/UTC"))
    end

    feature "DateTime.shift/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.shift/2 (Etc/UTC)"))
      |> assert_text(css("#result"), "~U[2024-06-15 13:00:00Z]")
    end

    feature "DateTime.shift_zone/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.shift_zone/2 (Etc/UTC)"))
      |> assert_text(css("#result"), "{:ok, ~U[2024-06-15 12:00:00Z]}")
    end
  end

  describe "default time zone database, Europe/Warsaw" do
    feature "DateTime.add/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.add/2 (Europe/Warsaw)"))
      |> assert_text(css("#result"), "{ArgumentError, ")
      |> assert_text(css("#result"), ~s(reason: :utc_only_time_zone_database"}))
    end

    feature "DateTime.from_naive/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.from_naive/2 (Europe/Warsaw)"))
      |> assert_text(css("#result"), inspect({:error, :utc_only_time_zone_database}))
    end

    feature "DateTime.from_naive!/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.from_naive!/2 (Europe/Warsaw)"))
      |> assert_text(css("#result"), "{ArgumentError, ")
      |> assert_text(css("#result"), ~s(reason: :utc_only_time_zone_database"}))
    end

    feature "DateTime.new/3", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.new/3 (Europe/Warsaw)"))
      |> assert_text(css("#result"), inspect({:error, :utc_only_time_zone_database}))
    end

    feature "DateTime.new!/3", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.new!/3 (Europe/Warsaw)"))
      |> assert_text(css("#result"), "{ArgumentError, ")
      |> assert_text(css("#result"), ~s(reason: :utc_only_time_zone_database"}))
    end

    feature "DateTime.now/1", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.now/1 (Europe/Warsaw)"))
      |> assert_text(css("#result"), inspect({:error, :utc_only_time_zone_database}))
    end

    feature "DateTime.now!/1", %{session: session} do
      expected_msg =
        ~s(cannot get current datetime in "Europe/Warsaw" time zone, reason: :utc_only_time_zone_database)

      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.now!/1 (Europe/Warsaw)"))
      |> assert_text(css("#result"), inspect({ArgumentError, expected_msg}))
    end

    feature "DateTime.shift_zone/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.shift_zone/2 (Europe/Warsaw)"))
      |> assert_text(css("#result"), inspect({:error, :utc_only_time_zone_database}))
    end

    feature "DateTime.shift_zone!/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.shift_zone!/2 (Europe/Warsaw)"))
      |> assert_text(css("#result"), "{ArgumentError, ")
      |> assert_text(css("#result"), ~s(reason: :utc_only_time_zone_database"}))
    end
  end

  describe "time zone database set with Calendar.put_time_zone_database/1" do
    feature "DateTime.add/2", %{session: session} do
      session
      |> visit_and_put_time_zone_database()
      |> click(button("DateTime.add/2 (Europe/Warsaw)"))
      |> assert_text(css("#result"), datetime_warsaw(13))
    end

    feature "DateTime.from_naive/2", %{session: session} do
      session
      |> visit_and_put_time_zone_database()
      |> click(button("DateTime.from_naive/2 (Europe/Warsaw)"))
      |> assert_text(css("#result"), "{:ok, #{datetime_warsaw(12)}}")
    end

    feature "DateTime.now/1", %{session: session} do
      session
      |> visit_and_put_time_zone_database()
      |> click(button("DateTime.now/1 (Europe/Warsaw)"))
      |> assert_text(css("#result"), "{:ok, #DateTime<")
      |> assert_text(css("#result"), "+02:00 CEST Europe/Warsaw>}")
    end

    feature "DateTime.shift_zone/2", %{session: session} do
      session
      |> visit_and_put_time_zone_database()
      |> click(button("DateTime.shift_zone/2 (Europe/Warsaw)"))
      |> assert_text(css("#result"), "{:ok, #{datetime_warsaw(14)}}")
    end

    feature "on another page, after client-side navigation", %{session: session} do
      session
      |> visit_and_put_time_zone_database()
      |> click(link("Target page"))
      |> assert_page(DynamicDispatchTargetPage)
      |> click(button("DateTime.shift_zone/2 (Europe/Warsaw)"))
      |> assert_text(css("#result"), "{:ok, #{datetime_warsaw(14)}}")
    end
  end

  describe "time zone database passed explicitly" do
    feature "DateTime.add/4", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.add/4 (explicit database)"))
      |> assert_text(css("#result"), "~U[2024-06-15 13:00:00Z]")
    end

    feature "DateTime.shift_zone/3, custom database", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.shift_zone/3 (explicit custom database)"))
      |> assert_text(css("#result"), "{:ok, #{datetime_warsaw(14)}}")
    end

    feature "DateTime.shift_zone/3", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.shift_zone/3 (explicit database)"))
      |> assert_text(css("#result"), inspect({:error, :utc_only_time_zone_database}))
    end
  end
end
