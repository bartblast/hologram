defmodule HologramFeatureTests.DynamicDispatchTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CallGraph.DynamicDispatchPage
  alias HologramFeatureTests.CallGraph.DynamicDispatchTargetPage

  # The client inspects a struct as a plain map with its keys sorted.
  defp datetime_utc(hour) do
    ~s(%{__struct__: DateTime, calendar: Calendar.ISO, day: 15, hour: #{hour}, microsecond: {0, 0}, minute: 0, month: 6, second: 0, std_offset: 0, time_zone: "Etc/UTC", utc_offset: 0, year: 2024, zone_abbr: "UTC"})
  end

  defp datetime_warsaw(hour) do
    ~s(%{__struct__: DateTime, calendar: Calendar.ISO, day: 15, hour: #{hour}, microsecond: {0, 0}, minute: 0, month: 6, second: 0, std_offset: 3600, time_zone: "Europe/Warsaw", utc_offset: 3600, year: 2024, zone_abbr: "CEST"})
  end

  defp visit_and_put_time_zone_database(session) do
    session
    |> visit(DynamicDispatchPage)
    |> click(button("Calendar.put_time_zone_database/1"))
    |> assert_text(css("#result"), ":time_zone_database_put")
  end

  feature "Date.new/3", %{session: session} do
    expected = "{:ok, %{__struct__: Date, calendar: Calendar.ISO, day: 15, month: 6, year: 2024}}"

    session
    |> visit(DynamicDispatchPage)
    |> click(button("Date.new"))
    |> assert_text(css("#result"), expected)
  end

  describe "default time zone database, Etc/UTC" do
    feature "DateTime.add/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.add/2 (Etc/UTC)"))
      |> assert_text(css("#result"), datetime_utc(13))
    end

    feature "DateTime.from_naive/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.from_naive/2 (Etc/UTC)"))
      |> assert_text(css("#result"), "{:ok, #{datetime_utc(12)}}")
    end

    feature "DateTime.new/3", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.new/3 (Etc/UTC)"))
      |> assert_text(css("#result"), "{:ok, #{datetime_utc(12)}}")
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
      |> assert_text(css("#result"), datetime_utc(13))
    end

    feature "DateTime.shift_zone/2", %{session: session} do
      session
      |> visit(DynamicDispatchPage)
      |> click(button("DateTime.shift_zone/2 (Etc/UTC)"))
      |> assert_text(css("#result"), "{:ok, #{datetime_utc(12)}}")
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
      |> assert_text(css("#result"), "{:ok, %{__struct__: DateTime, ")
      |> assert_text(
        css("#result"),
        ~s(std_offset: 3600, time_zone: "Europe/Warsaw", utc_offset: 3600, )
      )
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
      |> assert_text(css("#result"), datetime_utc(13))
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
