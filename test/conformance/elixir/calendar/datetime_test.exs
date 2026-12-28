defmodule Hologram.Conformance.Elixir.Calendar.DateTimeTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar/datetime_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "calendar/datetime_test"}, tmp_dir,
      # DateTime calls the functions of a datetime's calendar, like Calendar.Holocene, and of a time
      # zone database, like FakeTimeZoneDatabase, on a module held in a variable, and a page doesn't
      # bundle those on its own yet (#1305).
      called: [Calendar.Holocene, Calendar.ISO, FakeCalendar, FakeTimeZoneDatabase],
      failing: [
        {"the client doesn't print structs through their own Inspect implementation yet (#2972)",
         [
           :"doctest DateTime.add/4 (78)",
           :"doctest DateTime.add/4 (80)",
           :"doctest DateTime.add/4 (81)",
           :"doctest DateTime.from_naive!/3 (31)",
           :"doctest DateTime.from_naive/3 (26)",
           :"doctest DateTime.from_naive/3 (27)",
           :"doctest DateTime.from_naive/3 (28)",
           :"doctest DateTime.new!/4 (11)",
           :"doctest DateTime.new!/4 (12)",
           :"doctest DateTime.new!/4 (13)",
           :"doctest DateTime.new/4 (7)",
           :"doctest DateTime.new/4 (8)",
           :"doctest DateTime.new/4 (9)",
           :"doctest DateTime.shift_zone!/3 (34)",
           :"doctest DateTime.shift_zone!/3 (35)",
           :"doctest DateTime.shift_zone/3 (32)",
           :"doctest DateTime.truncate/2 (86)",
           :"doctest DateTime.truncate/2 (87)",
           :"doctest DateTime.truncate/2 (88)",
           :"test inspect/1"
         ]},
        {"evaluates code, which the client can't do yet (#2330)", [:"test sigil_U"]},
        {"set the application's env, which calls a process the client doesn't have (#2304)",
         [
           :"test from_naive uses default time zone database from config",
           :"test shift_zone uses default time zone database from config"
         ]}
      ]
    )
  end
end
