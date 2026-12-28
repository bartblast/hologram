defmodule Hologram.Compiler.UnicodeLiteralsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.UnicodeLiterals

  alias Hologram.Compiler.GraphemeUnicode
  alias Hologram.Compiler.UnicodeDifferences

  test "identifiers/0" do
    assert identifiers() == UnicodeDifferences.identifiers_literal()
  end

  test "js/0" do
    assert js() == "{identifiers:#{identifiers()},graphemes:#{GraphemeUnicode.literal()}}"
  end
end
