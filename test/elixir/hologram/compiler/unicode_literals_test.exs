defmodule Hologram.Compiler.UnicodeLiteralsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.UnicodeLiterals

  alias Hologram.Compiler.GraphemeUnicode
  alias Hologram.Compiler.UnicodeDifferences

  describe "current/3" do
    test "returns the literal for the running PCRE2" do
      assert current("built", :re.version(), fn -> flunk("built again") end) == "built"
    end

    test "builds the literal again for another PCRE2" do
      assert current("built", "8.44 2020-02-12", fn -> "built again" end) == "built again"
    end
  end

  test "identifiers/0" do
    assert identifiers() == UnicodeDifferences.identifiers_literal()
  end

  test "js/0" do
    assert js() == "{identifiers:#{identifiers()},graphemes:#{GraphemeUnicode.literal()}}"
  end

  test "regex/0" do
    assert regex() == UnicodeDifferences.regex_literal()
  end

  test "unassigned/0" do
    assert unassigned() == UnicodeDifferences.unassigned_literal()
  end
end
