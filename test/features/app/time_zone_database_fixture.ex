defmodule HologramFeatureTests.TimeZoneDatabaseFixture do
  # A time zone database that knows only Europe/Warsaw, with the offsets of its summer time all year.
  @behaviour Calendar.TimeZoneDatabase

  @impl Calendar.TimeZoneDatabase
  def time_zone_period_from_utc_iso_days(_iso_days, time_zone), do: period(time_zone)

  @impl Calendar.TimeZoneDatabase
  def time_zone_periods_from_wall_datetime(_naive_datetime, time_zone), do: period(time_zone)

  defp period("Europe/Warsaw"),
    do: {:ok, %{std_offset: 3600, utc_offset: 3600, zone_abbr: "CEST"}}

  defp period(_time_zone), do: {:error, :time_zone_not_found}
end
