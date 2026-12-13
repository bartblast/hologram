defmodule HologramFeatureTests.OtherCalendar do
  # A calendar other than Calendar.ISO, with only what the server's validator asks of one. Its days
  # and times are ISO's, so a well-formed value is valid in it, but no date column holds a date in
  # another calendar, so the server refuses it all the same.
  defdelegate valid_date?(year, month, day), to: Calendar.ISO

  defdelegate valid_time?(hour, minute, second, microsecond), to: Calendar.ISO
end
