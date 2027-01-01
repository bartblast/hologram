defmodule Hologram.ExJsConsistency.InterpreterTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related unit JavaScript or Elixir feature test.
  Always update both together.
  """
  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "case" do
    test "bitstring pattern with a repeated variable that gets different values" do
      value = wrap_term(<<1, 2>>)

      result =
        case value do
          <<y, y>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == :no_match
    end

    test "bitstring pattern with a repeated variable that gets the same value" do
      value = wrap_term(<<1, 1>>)

      result =
        case value do
          <<y, y>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == {:matched, 1}
    end

    test "bitstring pattern with a repeated float variable that gets different values" do
      value = wrap_term(<<1.0::float-size(32), 2.0::float-size(32)>>)

      result =
        case value do
          <<y::float-size(32), y::float-size(32)>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == :no_match
    end
  end
end
