defmodule Hologram.DB.ClockTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.DB.Clock

  describe "stamp/0" do
    test "returns the system time in microseconds" do
      time_before = System.os_time(:microsecond)
      stamp = stamp()
      time_after = System.os_time(:microsecond)

      assert stamp in time_before..time_after
    end
  end
end
