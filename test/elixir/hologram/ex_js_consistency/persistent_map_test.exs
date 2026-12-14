defmodule Hologram.ExJsConsistency.PersistentMapTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/persistent_map/persistent_map_test.mjs (consistency tests section)
  Always update both together.
  """
  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # Builds a map by putting the expected keys in the given order of their
  # indexes, then checks it iterates in the expected order.
  defp assert_key_order(expected, put_order) do
    map = Map.new(put_order, &{Enum.at(expected, &1), :v})

    assert Map.keys(map) == expected
  end

  test "orders integers before floats" do
    assert_key_order([1, 3, 0.5, 2.0], [3, 1, 2, 0])
  end

  test "orders keys of mixed types" do
    assert_key_order(
      [
        1,
        3,
        0.5,
        2.0,
        {},
        {1},
        {:a, 2},
        {:b, 1},
        %{},
        %{1 => 2},
        [],
        [1 | 2],
        [1, 2],
        <<1::3>>,
        "b"
      ],
      [7, 12, 2, 14, 9, 1, 4, 11, 13, 6, 10, 0, 8, 5, 3]
    )
  end

  test "orders one top-level atom key among other keys" do
    assert_key_order([1, 2.5, :zz_only_atom, {1}, "s"], [4, 2, 3, 1, 0])
  end

  test "orders 32 keys of mixed types other than atoms" do
    expected = [
      -1,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      8,
      -0.5,
      0.5,
      1.5,
      2.5,
      3.5,
      4.5,
      5.5,
      {},
      {1},
      {2},
      {1, 2},
      %{},
      %{1 => 2},
      [],
      [1 | 2],
      [1],
      [2],
      <<2::5>>,
      <<1::3>>,
      "a",
      "aa",
      "b",
      "ba"
    ]

    assert_key_order(
      expected,
      [
        31,
        14,
        25,
        7,
        19,
        26,
        2,
        9,
        20,
        28,
        5,
        18,
        11,
        23,
        0,
        29,
        15,
        16,
        8,
        24,
        10,
        21,
        3,
        27,
        13,
        1,
        17,
        22,
        6,
        12,
        30,
        4
      ]
    )

    assert length(expected) == 32
  end
end
