defmodule Hologram.Conformance.Elixir.StreamTest do
  use Hologram.Test.StdlibCase, async: false

  test "stream_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "stream_test"}, tmp_dir,
      failing: [
        {"sleep, which a case can't do until it runs in its own process (#2996)",
         [
           :"doctest Stream.interval/1 (26)",
           :"doctest Stream.timer/1 (41)",
           :"test interval/1",
           :"test timer/1"
         ]},
        {"waits for a message, which a case can't do until it runs in its own process (#2996)",
         [:"test drop/2 with negative count stream entries"]},
        {"opens a StringIO, which waits for a message, and a case can't do that until it runs " <>
           "in its own process (#2996)", [:"doctest Stream.resource/3 (63)"]},
        {"the client doesn't print structs through their own Inspect implementation yet (#2972)",
         [:"test inspect/1"]}
      ]
    )
  end
end
