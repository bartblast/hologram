defmodule Hologram.Compiler.Bytecode.Differential.DateTimeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module5

  @moduletag :tmp_dir

  setup_all do
    # Application has the function that reads the default time zone database, and Inspect.DateTime
    # prints the times in the texts of the errors. Module5 is a time zone database that knows only
    # "Europe/Warsaw".
    other_modules = [
      Application,
      Calendar.UTCOnlyTimeZoneDatabase,
      Module5,
      Inspect.DateTime | elixir_modules(DateTime)
    ]

    [prepared_other_modules: prepare_other_modules(other_modules, main: DateTime)]
  end

  test "DateTime", %{prepared_other_modules: prepared_other_modules, tmp_dir: tmp_dir} do
    # Without the functions that read the clock, and module_info.
    only =
      DateTime.module_info(:exports) --
        [
          now: 1,
          now: 2,
          now!: 1,
          now!: 2,
          utc_now: 0,
          utc_now: 1,
          utc_now: 2,
          module_info: 0,
          module_info: 1
        ]

    # The seed is one that generates neither of two kinds of calls. A huge number of seconds takes
    # about a second on the BEAM of Elixir 1.19 and over 20 on the client. And a number in :native
    # units can be a valid time on the client but not on Windows, where these units are longer.
    run =
      assert_module_runs_like_beam(DateTime, tmp_dir,
        args: time_zone_args(),
        on_beam_limit: :flunk,
        only: only,
        prepared_other_modules: prepared_other_modules,
        seed: 47
      )

    assert run.skipped_calls == %{}
  end

  # Calls that take a time zone or a time zone database, added to the generated ones. These look a
  # zone up and succeed: the ones for "Europe/Warsaw" with Module5, and, with the UTC only database,
  # add on a UTC time and shift_zone from "Europe/Warsaw" to "Etc/UTC". The UTC only database gives
  # an error for "Europe/Warsaw". It's also the default one, which the calls with no database read
  # from the application's env.
  defp time_zone_args do
    date = ~D[2026-01-02]
    time = ~T[03:04:05.678]
    naive = ~N[2026-01-02 03:04:05.678]
    utc = ~U[2026-01-02 03:04:05.678Z]
    warsaw = %{utc | time_zone: "Europe/Warsaw", zone_abbr: "CET", utc_offset: 3600}

    zones = ["Etc/UTC", "Europe/Warsaw"]

    from_naive = for zone <- zones, do: [naive, zone]
    new = for zone <- zones, do: [date, time, zone]
    shift = [[utc, [month: 1]], [utc, [minute: -5]], [warsaw, [day: 1]]]
    shift_zone = for datetime <- [utc, warsaw], zone <- zones, do: [datetime, zone]

    %{
      {:add, 2} => [[utc, 60], [utc, -86_400], [warsaw, 60]],
      {:add, 3} => [[utc, 1, :day], [utc, 60, :millisecond], [warsaw, 1, :hour]],
      {:add, 4} => with_dbs([[utc, 60, :second], [warsaw, 60, :second]]),
      {:from_naive, 2} => from_naive,
      {:from_naive, 3} => with_dbs(from_naive),
      {:from_naive!, 2} => from_naive,
      {:from_naive!, 3} => with_dbs(from_naive),
      {:new, 2} => [[date, time]],
      {:new, 3} => new,
      {:new, 4} => with_dbs(new),
      {:new!, 2} => [[date, time]],
      {:new!, 3} => new,
      {:new!, 4} => with_dbs(new),
      {:shift, 2} => shift,
      {:shift, 3} => with_dbs(shift),
      {:shift_zone, 2} => shift_zone,
      {:shift_zone, 3} => with_dbs(shift_zone),
      {:shift_zone!, 2} => shift_zone,
      {:shift_zone!, 3} => with_dbs(shift_zone)
    }
  end

  defp with_dbs(calls) do
    for call <- calls,
        db <- [Calendar.UTCOnlyTimeZoneDatabase, Module5],
        do: Enum.concat(call, [db])
  end
end
