defmodule Hologram.Test.Fixtures.Compiler.Bytecode.Module4 do
  @compile {:inline, inlined: 2}

  @spec calls_inlined(Date.t()) :: any
  def calls_inlined(date), do: {:ok, inlined(date, 1)}

  @spec calls_not_inlined(Date.t()) :: any
  def calls_not_inlined(date), do: {:ok, not_inlined(date)}

  @spec inlined(Date.t(), integer) :: any
  def inlined(%{calendar: calendar} = date, days) do
    calendar.shift_date(date.year, date.month, date.day, Duration.new!(day: days))
  end

  @spec not_inlined(Date.t()) :: any
  def not_inlined(%{calendar: calendar} = date), do: calendar.leap_year?(date.year)
end
