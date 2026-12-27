defmodule Hologram.Conformance.Elixir.StreamTest do
  use Hologram.Test.StdlibCase, async: false

  test "stream_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "stream_test"}, tmp_dir,
      failing: [
        {"send messages to themselves, which needs pausable execution (#2304)",
         [:"doctest Stream.each/2 (22)", :"test transform/5 does not halt twice"]},
        {"sleep, which needs pausable execution (#2304)",
         [
           :"doctest Stream.interval/1 (26)",
           :"doctest Stream.timer/1 (41)",
           :"test interval/1",
           :"test timer/1"
         ]},
        {"spawn a process, which the client can't do yet (#2304)",
         [
           :"test drop/2 with negative count stream entries",
           :"test interval/1 with infinity",
           :"test timer/1 with infinity"
         ]},
        {"opens a StringIO, which starts a process, and the client can't do that yet (#2304)",
         [:"doctest Stream.resource/3 (63)"]},
        {"the client doesn't print structs through their own Inspect implementation yet (#2972)",
         [:"test inspect/1"]}
      ]
    )
  end
end
