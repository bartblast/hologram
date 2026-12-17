defmodule Hologram.Query.OrderingTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Query.Ordering

  alias Hologram.Test.Fixtures.Entity.Module10

  describe "compare/3" do
    test "compares an integer and a float as two floats" do
      assert compare(9_007_199_254_740_993, 9_007_199_254_740_992.0) == :eq
      assert compare(9_007_199_254_740_992.0, 9_007_199_254_740_993) == :eq
    end

    test "compares two integers exactly" do
      assert compare(9_007_199_254_740_993, 9_007_199_254_740_992) == :gt
    end

    test "compares an integer no column can hold with a float without raising" do
      assert compare(10 ** 400, 1.0) == :gt
      assert compare(1.0, 10 ** 400) == :lt
    end
  end

  describe "sort/4" do
    setup do
      %{
        rows: [
          %{priority: nil, name: "cleo"},
          %{priority: 1, name: "ada"},
          %{priority: 5, name: "bob"}
        ]
      }
    end

    test "places a missing value last when ascending", %{rows: rows} do
      sorted = sort(rows, [priority: :asc], Module10, &Map.fetch!/2)

      assert Enum.map(sorted, & &1.name) == ["ada", "bob", "cleo"]
    end

    test "places a missing value last when descending", %{rows: rows} do
      sorted = sort(rows, [priority: :desc], Module10, &Map.fetch!/2)

      assert Enum.map(sorted, & &1.name) == ["bob", "ada", "cleo"]
    end
  end

  describe "widened/2" do
    test "reads an integer as a float for a float field" do
      assert widened(9_007_199_254_740_993, :float) === 9_007_199_254_740_992.0
    end

    test "leaves an integer as it is for any other field" do
      assert widened(9_007_199_254_740_993, :integer) === 9_007_199_254_740_993
    end

    test "reads an integer no column can hold as a float for a float field" do
      assert widened(18_446_744_073_709_551_617, :float) === 18_446_744_073_709_551_616.0
    end

    test "reads an integer of 2^64 or more the way the BEAM converts it to a float" do
      integer = 2 ** 120 + 2 ** 67 + 1

      assert widened(integer, :float) === float_past_2_pow_64()
    end

    test "reads the integer just past the largest float's digits as that float" do
      integer = trunc(1.7_976_931_348_623_157e308) + 1

      assert widened(integer, :float) === 1.7_976_931_348_623_157e308
    end

    test "leaves an integer no float can hold as it is" do
      assert widened(10 ** 400, :float) === 10 ** 400
    end

    test "leaves nil as it is" do
      assert widened(nil, :float) == nil
    end
  end

  # 2 ** 120 + 2 ** 67 + 1 as a float. Erlang/OTP 29.1 rounds an integer once,
  # earlier versions round at each 64-bit digit.
  defp float_past_2_pow_64 do
    otp_version =
      [:code.root_dir(), "releases", System.otp_release(), "OTP_VERSION"]
      |> Path.join()
      |> File.read!()
      |> String.trim()
      |> String.split(".")
      |> Enum.map(&String.to_integer/1)

    if otp_version >= [29, 1], do: 1.329_227_995_784_916_2e36, else: 1.329_227_995_784_916e36
  end
end
