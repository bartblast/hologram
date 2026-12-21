defmodule Hologram.ExJsConsistency.Erlang.IoTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/io_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "printable_range/0" do
    test "returns latin1" do
      assert :io.printable_range() == :latin1
    end
  end
end
