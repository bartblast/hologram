defmodule Hologram.Compiler.Bytecode.Differential.PrimBufferTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # Every function but new/0 takes a buffer, which can't be an arg of a call, so the calls give what to
  # do with a new one. run/1 gives the result of each step, and last/1 raises the error of the last one.
  @source """
  -module(prim_buffer_test_calls).
  -export([last/1, run/1, wrong_ref/3]).

  run(Steps) ->
      Buffer = prim_buffer:new(),
      [try_step(Buffer, Step) || Step <- Steps].

  try_step(Buffer, {Function, Args}) ->
      try
          apply(prim_buffer, Function, [Buffer | Args])
      catch
          Class:Reason -> {Class, Reason, prim_buffer:size(Buffer)}
      end.

  last(Steps) ->
      Buffer = prim_buffer:new(),
      last(Buffer, Steps).

  last(Buffer, [{Function, Args}]) -> apply(prim_buffer, Function, [Buffer | Args]);
  last(Buffer, [{Function, Args} | Steps]) ->
      apply(prim_buffer, Function, [Buffer | Args]),
      last(Buffer, Steps).

  wrong_ref(Function, Ref, Args) -> apply(prim_buffer, Function, [Ref | Args]).
  """

  defp part(char, size), do: String.duplicate(<<char>>, size)

  defp writes_then_read(sizes, read_size) do
    sizes
    |> Enum.map(&{:write, [[part(?a, &1)]]})
    |> Enum.concat(read_iovec: [read_size])
  end

  test ":prim_buffer", %{tmp_dir: tmp_dir} do
    lines = for index <- 1..200, do: "line #{index}\n"
    large = part(?a, 3_000)
    batch = List.duplicate("ab", 64)
    long_list = for _index <- 1..130, do: part(?a, 50)

    runs = [
      # an empty buffer
      [
        size: [],
        read: [0],
        read_iovec: [0],
        read: [1],
        read_iovec: [65],
        skip: [0],
        skip: [1],
        wipe: [],
        find_byte_index: [?a]
      ],
      # small writes
      [write: [lines], size: [], find_byte_index: [?\n], read: [7], read: [100], read: [5_000]],
      # reads across chunks, from inside one, and copies of small parts of a large one
      [
        write: [["xyz"]],
        write: [[large, part(?b, 2_000), "", part(?c, 1_500)]],
        find_byte_index: [?c],
        read: [2],
        read_iovec: [100],
        read_iovec: [2_500],
        read_iovec: [1_000],
        read: [2_000],
        size: [],
        read_iovec: [1_003],
        size: []
      ],
      # a read past the end takes what is there before it raises
      [write: [[large]], read_iovec: [3_001], size: [], write: [["abc"]], read: [3]],
      # a small read past the end doesn't
      [write: [["abc"]], read: [4], skip: [4], skip: [2], read: [1]],
      # around the sizes that are joined
      writes_then_read([1_023, 1_024, 1_025, 2_047, 2_048], 7_167),
      writes_then_read([1_500, 600, 1_024, 1, 2_046, 1], 5_172),
      writes_then_read([1_500, 1_023, 100], 2_623),
      writes_then_read([1_500, 1_024, 100], 2_624),
      # lists longer than a batch, and wrong ones
      [write: [long_list], read_iovec: [6_500]],
      [
        write: [Enum.concat(batch, [:abc])],
        write: [batch ++ "cd"],
        write: [["abc" | "def"]],
        write: ["abc"],
        write: [[~c"abc"]],
        write: [[<<1::3>>]],
        write: [[]],
        size: []
      ],
      [write: [lines], wipe: [], size: [], write: [["abc"]], find_byte_index: [?c]],
      [try_lock: [], try_lock: [], unlock: [], unlock: [], try_lock: []]
    ]

    raising = [
      [read: [1]],
      [read: [-1]],
      [read: [:abc]],
      [read_iovec: [65]],
      [skip: [1]],
      [skip: [1.0]],
      [find_byte_index: [-1]],
      [find_byte_index: [256]],
      [find_byte_index: [:abc]],
      [unlock: []]
    ]

    wrong_refs =
      for {function, args} <- [
            find_byte_index: [0],
            read: [1],
            read_iovec: [65],
            size: [],
            skip: [0],
            try_lock: [],
            unlock: [],
            wipe: [],
            write: [[]]
          ],
          do: {:wrong_ref, [function, :abc, args]}

    calls = Enum.map(runs, &{:run, [&1]}) ++ Enum.map(raising, &{:last, [&1]}) ++ wrong_refs

    assert_runs_like_beam(@source, calls, tmp_dir, otp_module_opts([:prim_buffer]))
  end
end
