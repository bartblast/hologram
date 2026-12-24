defmodule Hologram.Realtime.RemovalNotesTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Realtime.RemovalNotes

  @sub_key {:room_a, "page"}
  @timestamp 1_700_000_000_000

  describe "get/1" do
    setup do
      start()
    end

    test "returns an empty map when no removal is noted" do
      assert get(@sub_key) == %{}
    end

    test "returns the time of each removal, under any identity" do
      put({{:user, 7}, :room_a, "page"}, @timestamp)
      put({{:session, "session-1"}, :room_a}, @timestamp + 2)
      put({{:instance, "instance-1"}, :room_a, "page"}, @timestamp + 1)

      assert get(@sub_key) == %{
               {{:user, 7}, :room_a, "page"} => @timestamp,
               {{:session, "session-1"}, :room_a} => @timestamp + 2,
               {{:instance, "instance-1"}, :room_a, "page"} => @timestamp + 1
             }
    end

    test "returns the newest time of a removal made twice" do
      put({{:user, 7}, :room_a}, @timestamp)
      put({{:user, 7}, :room_a}, @timestamp + 1)

      assert get(@sub_key) == %{{{:user, 7}, :room_a} => @timestamp + 1}
    end

    test "ignores removals under other channels and cids" do
      put({{:user, 7}, :room_b}, @timestamp)
      put({{:user, 7}, :room_b, "page"}, @timestamp)
      put({{:user, 7}, :room_a, "layout"}, @timestamp)

      assert get(@sub_key) == %{}
    end

    test "doesn't see the notes of another process" do
      put({{:user, 7}, :room_a, "page"}, @timestamp)

      result =
        fn -> get(@sub_key) end
        |> Task.async()
        |> Task.await()

      assert result == %{}
    end
  end

  describe "put/2" do
    test "notes the removal" do
      start()

      assert put({{:user, 7}, :room_a}, @timestamp) == :ok
      assert get(@sub_key) == %{{{:user, 7}, :room_a} => @timestamp}
    end

    test "does nothing when the notes aren't started" do
      assert put({{:user, 7}, :room_a}, @timestamp) == :ok
      assert get(@sub_key) == %{}
    end
  end

  describe "start/0" do
    test "drops the notes of the request before" do
      start()
      put({{:user, 7}, :room_a}, @timestamp)

      assert start() == :ok
      assert get(@sub_key) == %{}
    end
  end
end
