defmodule Hologram.Compiler.Bytecode.Differential.DateTimeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "DateTime", %{tmp_dir: tmp_dir} do
    # The rest read the clock.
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

    # Application has the function that reads the default time zone database, and Inspect.DateTime
    # prints the times in the texts of the errors.
    other_modules = [
      Application,
      Calendar.UTCOnlyTimeZoneDatabase,
      Inspect.DateTime | elixir_modules(DateTime)
    ]

    run =
      assert_module_runs_like_beam(DateTime, tmp_dir,
        args: time_zone_args(),
        only: only,
        other_modules: other_modules
      )

    assert run.skipped_calls == %{}
  end

  # Calls that reach the time zone database, added to the generated ones. Those with "Etc/UTC"
  # succeed, and looking up "Europe/Warsaw" gives the error of the UTC only database.
  defp time_zone_args do
    date = ~D[2026-01-02]
    time = ~T[03:04:05.678]
    naive = ~N[2026-01-02 03:04:05.678]
    utc = ~U[2026-01-02 03:04:05.678Z]
    warsaw = %{utc | time_zone: "Europe/Warsaw", zone_abbr: "CET", utc_offset: 3600}

    db = Calendar.UTCOnlyTimeZoneDatabase
    zones = ["Etc/UTC", "Europe/Warsaw"]

    from_naive = for zone <- zones, do: [naive, zone]
    new = for zone <- zones, do: [date, time, zone]
    shift = [[utc, [month: 1]], [utc, [minute: -5]], [warsaw, [day: 1]]]
    shift_zone = for datetime <- [utc, warsaw], zone <- zones, do: [datetime, zone]

    %{
      {:add, 2} => [[utc, 60], [utc, -86_400], [warsaw, 60]],
      {:add, 3} => [[utc, 1, :day], [utc, 60, :millisecond], [warsaw, 1, :hour]],
      {:add, 4} => [[utc, 60, :second, db], [warsaw, 60, :second, db]],
      {:from_naive, 2} => from_naive,
      {:from_naive, 3} => with_db(from_naive, db),
      {:from_naive!, 2} => from_naive,
      {:from_naive!, 3} => with_db(from_naive, db),
      {:new, 2} => [[date, time]],
      {:new, 3} => new,
      {:new, 4} => with_db(new, db),
      {:new!, 2} => [[date, time]],
      {:new!, 3} => new,
      {:new!, 4} => with_db(new, db),
      {:shift, 2} => shift,
      {:shift, 3} => with_db(shift, db),
      {:shift_zone, 2} => shift_zone,
      {:shift_zone, 3} => with_db(shift_zone, db),
      {:shift_zone!, 2} => shift_zone,
      {:shift_zone!, 3} => with_db(shift_zone, db)
    }
  end

  defp with_db(calls, db), do: Enum.map(calls, &Enum.concat(&1, [db]))
end
