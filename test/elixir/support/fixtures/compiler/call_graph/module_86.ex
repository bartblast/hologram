# credo:disable-for-this-file Credo.Check.Readability.Specs
# Exports only one of the functions of a time zone database, and declares no behaviour.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module86 do
  def time_zone_period_from_utc_iso_days(_iso_days, _time_zone) do
    {:error, :time_zone_not_found}
  end
end
