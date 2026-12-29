# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module85 do
  @behaviour Calendar.TimeZoneDatabase

  def my_fun, do: :ok

  @impl Calendar.TimeZoneDatabase
  def time_zone_period_from_utc_iso_days(_iso_days, _time_zone) do
    {:error, :time_zone_not_found}
  end

  @impl Calendar.TimeZoneDatabase
  def time_zone_periods_from_wall_datetime(_naive_datetime, _time_zone) do
    {:error, :time_zone_not_found}
  end
end
