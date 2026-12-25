defmodule Hologram.ExJsConsistency.Elixir.ModuleTest do
  @moduledoc """
  No JavaScript test mirrors these tests, since the function is compiled from its BEAM file.
  Hologram.Compiler.Bytecode.DifferentialTest compares the compiled function with the BEAM.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "concat/1" do
    test "builds a name of 255 characters" do
      part = String.duplicate("A", 248)

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      result = Module.concat([part])

      assert Atom.to_string(result) == "Elixir." <> part
    end

    test "raises SystemLimitError if the name has 256 characters" do
      part = String.duplicate("A", 249)

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {Module, :concat, [[part]]}
    end
  end
end
