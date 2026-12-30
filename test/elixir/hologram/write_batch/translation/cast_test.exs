defmodule Hologram.WriteBatch.Translation.CastTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.WriteBatch.Translation.Cast

  test "leaves a nil a nil" do
    assert value(nil, :string, :integer) == {:ok, nil}
  end

  test "reads an integer from text the way the pre-flight check does" do
    assert value(" -42 ", :string, :integer) == {:ok, -42}
    assert value("007", :string, :integer) == {:ok, 7}
    assert value("-000", :string, :integer) == {:ok, 0}
    assert value("9223372036854775807", :string, :integer) == {:ok, "9223372036854775807"}

    for text <- ["4x", "4.0", "", "9223372036854775808", "-9223372036854775809"] do
      assert value(text, :string, :integer) == :error
    end
  end

  # Past the digits an Elixir integer can hold.
  test "refuses a text of more digits than any number holds, not counting its leading zeros" do
    nines = String.duplicate("9", 1_400_000)
    zeros = String.duplicate("0", 1_400_000)

    for text <- [nines, "-" <> nines, zeros <> nines, zeros <> "x"] do
      assert value(text, :string, :integer) == :error
      assert value(text, :string, :float) == :error
    end

    assert value("1e" <> nines, :string, :float) == :error

    assert value(zeros, :string, :integer) == {:ok, 0}
    assert value("-" <> zeros <> "7", :string, :integer) == {:ok, -7}
    assert value("+" <> zeros <> "7", :string, :integer) == {:ok, 7}
    assert value(zeros <> "e" <> nines, :string, :float) == {:ok, 0.0}
  end

  test "reads a float from text the way the pre-flight check does" do
    assert value("1.5", :string, :float) == {:ok, 1.5}
    assert value(" .5", :string, :float) == {:ok, 0.5}
    assert value("5.", :string, :float) == {:ok, 5.0}
    assert value("-2e3", :string, :float) == {:ok, -2000.0}
    assert value("0e99999", :string, :float) == {:ok, 0.0}

    for text <- ["nan", "Infinity", "1e400", "1e-400", "1e1000", "1.5x"] do
      assert value(text, :string, :float) == :error
    end
  end

  test "casts an integer to a float" do
    assert value(5, :integer, :float) == {:ok, 5.0}
    assert value("9007199254740993", :integer, :float) == {:ok, 9_007_199_254_740_992.0}
    assert value("28974877699358741856", :integer, :float) == {:ok, 2.897_487_769_935_874e19}
  end

  test "rounds a float to an integer the way PostgreSQL does, a half to the even neighbour" do
    assert value(2.5, :float, :integer) == {:ok, 2}
    assert value(3.5, :float, :integer) == {:ok, 4}
    assert value(-2.5, :float, :integer) == {:ok, -2}
    assert value(2.6, :float, :integer) == {:ok, 3}
    assert value(-2.4, :float, :integer) == {:ok, -2}
    assert value(1.0e16, :float, :integer) == {:ok, "10000000000000000"}
  end

  test "refuses a float past int8" do
    assert value(9.3e18, :float, :integer) == :error
    assert value(9_223_372_036_854_775_808.0, :float, :integer) == :error
    assert value(-9.3e18, :float, :integer) == :error
  end

  test "casts a date to the instant its day starts in UTC, and an instant to its day" do
    assert value("2024-01-05", :date, :datetime) == {:ok, "2024-01-05T00:00:00.000000Z"}
    assert value("2024-01-05T23:30:00+02:00", :datetime, :date) == {:ok, "2024-01-05"}
    assert value("2024-01-05T01:30:00+02:00", :datetime, :date) == {:ok, "2024-01-04"}
    assert value("12024-01-05", :date, :datetime) == :error
  end

  test "spells a value as PostgreSQL's text of it" do
    assert value("shut", :enum, :string, values: [:open, :shut]) == {:ok, "shut"}
    assert value(true, :boolean, :string) == {:ok, "true"}
    assert value("9007199254740993", :integer, :string) == {:ok, "9007199254740993"}
    assert value("12:30:00.500000", :time, :string) == {:ok, "12:30:00.5"}
    assert value("0000-03-01", :date, :string) == {:ok, "0001-03-01 BC"}

    assert value("2024-01-05T12:30:00.120Z", :datetime, :string) ==
             {:ok, "2024-01-05 12:30:00.12+00"}
  end

  test "spells a float as PostgreSQL's shortest text of it" do
    for {float, text} <- [
          {0.0, "0"},
          {-0.0, "-0"},
          {123.456, "123.456"},
          {0.0001, "0.0001"},
          {1.0e-5, "1e-05"},
          {1.0e14, "100000000000000"},
          {1.0e15, "1e+15"},
          {-1.5e-7, "-1.5e-07"},
          {12_345.0e96, "1.2345e+100"}
        ] do
      assert value(float, :float, :string) == {:ok, text}
    end
  end

  test "casts an id to the uuid holding its number, and back" do
    uuid = "0189f7a2-3b4c-7d5e-8f60-123456789abc"

    assert {:ok, id} = value(uuid, :uuid, :id)
    assert value(id, :id, :uuid) == {:ok, uuid}
    assert value(id, :id, :string) == {:ok, uuid}
  end

  test "refuses a value that isn't one of the type it is cast from" do
    assert value(5, :string, :integer) == :error
    assert value("x", :id, :uuid) == :error
    assert value("gone", :enum, :string, values: [:open, :shut]) == :error
  end

  test "refuses a pair of types no column is cast between" do
    assert value(true, :boolean, :integer) == :error
    assert value("open", :string, :enum) == :error
  end
end
