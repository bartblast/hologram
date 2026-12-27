defmodule Hologram.ExJsConsistency.Erlang.StringTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/string_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "list_to_float/1" do
    test "float without sign" do
      assert :string.list_to_float(~c"1.5") === {1.5, []}
    end

    test "float with plus sign" do
      assert :string.list_to_float(~c"+1.5") === {1.5, []}
    end

    test "float with minus sign" do
      assert :string.list_to_float(~c"-1.5") === {-1.5, []}
    end

    test "negative zero" do
      assert :string.list_to_float(~c"-0.0") === {-0.0, []}
    end

    test "comma as the decimal separator" do
      assert :string.list_to_float(~c"1,5") === {1.5, []}
    end

    test "exponent without sign" do
      assert :string.list_to_float(~c"1.5e3") === {1500.0, []}
    end

    test "exponent with sign" do
      assert :string.list_to_float(~c"1.5E-3") === {0.0015, []}
    end

    test "comma and exponent" do
      assert :string.list_to_float(~c"1,5e2") === {150.0, []}
    end

    test "rest after the fraction" do
      assert :string.list_to_float(~c"1.5 abc") === {1.5, ~c" abc"}
    end

    test "rest after the exponent" do
      assert :string.list_to_float(~c"1.5e3.2") === {1500.0, ~c".2"}
    end

    test "rest that starts with a sign" do
      assert :string.list_to_float(~c"1.5-3") === {1.5, ~c"-3"}
    end

    test "rest that starts with a decimal separator" do
      assert :string.list_to_float(~c"1.5.5") === {1.5, ~c".5"}
    end

    test "exponent marker without digits" do
      assert :string.list_to_float(~c"1.5e") === {1.5, ~c"e"}
    end

    test "exponent marker and sign without digits" do
      assert :string.list_to_float(~c"1.5e+") === {1.5, ~c"e+"}
    end

    test "exponent marker followed by another character" do
      assert :string.list_to_float(~c"1.5eX") === {1.5, ~c"eX"}
    end

    test "value too small for a float" do
      assert :string.list_to_float(~c"1.5e-400") === {0.0, []}
    end

    test "value too large for a float" do
      assert :string.list_to_float(~c"1.5e400") === {:error, :no_float}
    end

    test "no fraction digits" do
      assert :string.list_to_float(~c"1.") === {:error, :no_float}
    end

    test "no fraction digits before the exponent" do
      assert :string.list_to_float(~c"1.e5") === {:error, :no_float}
    end

    test "no integer digits" do
      assert :string.list_to_float(~c".5") === {:error, :no_float}
    end

    test "integer" do
      assert :string.list_to_float(~c"1") === {:error, :no_float}
    end

    test "integer with exponent" do
      assert :string.list_to_float(~c"1e5") === {:error, :no_float}
    end

    test "only a sign" do
      assert :string.list_to_float(~c"-") === {:error, :no_float}
    end

    test "two signs" do
      assert :string.list_to_float(~c"--1.5") === {:error, :no_float}
    end

    test "leading whitespace" do
      assert :string.list_to_float(~c" 1.5") === {:error, :no_float}
    end

    test "non-integer element right after the float" do
      assert :string.list_to_float([?1, ?., ?5, :a]) === {1.5, [:a]}
    end

    test "integer element above a byte right after the float" do
      # The low byte of 304 is the character 0
      assert :string.list_to_float([?1, ?., ?5, 304]) === {1.5, [304]}
    end

    test "non-integer element before the float ends" do
      assert :string.list_to_float([?1, :a]) === {:error, :no_float}
    end

    test "improper list with the tail right after the float" do
      assert :string.list_to_float([?1, ?., ?5 | :a]) === {1.5, :a}
    end

    test "improper list with a digit as the tail" do
      assert :string.list_to_float([?1, ?., ?5 | ?2]) === {1.5, ?2}
    end

    test "improper list that ends before the float does" do
      assert :string.list_to_float([?1 | :a]) === {:error, :no_float}
    end

    test "empty list" do
      assert :string.list_to_float([]) === {:error, :no_float}
    end

    test "not a list" do
      assert :string.list_to_float("1.5") === {:error, :not_a_list}
    end
  end
end
