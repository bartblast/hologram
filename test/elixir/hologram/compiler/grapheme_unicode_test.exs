defmodule Hologram.Compiler.GraphemeUnicodeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.GraphemeUnicode

  alias Hologram.Compiler.UnicodeRuns

  @hangul_syllables 0xAC00..0xD7A3

  @max_code_point 0x10FFFF

  setup_all do
    [classes: classes()]
  end

  defp class(classes, code_point) do
    case List.keyfind(classes, code_point, 0) do
      {^code_point, class} -> class
      nil -> nil
    end
  end

  defp one_grapheme?(code_points), do: :unicode_util.gc(code_points) == [code_points]

  describe "classes/0" do
    test "control character", %{classes: classes} do
      assert class(classes, 0) == "c"
      assert class(classes, ?\n) == "c"
      assert class(classes, ?\r) == "c"
      assert class(classes, 0x200B) == "c"
    end

    test "extending character", %{classes: classes} do
      assert class(classes, 0x0300) == "e"
      assert class(classes, 0x1F3FB) == "e"
    end

    test "linker", %{classes: classes} do
      assert class(classes, 0x094D) == "k"
    end

    test "zero width joiner", %{classes: classes} do
      assert class(classes, 0x200D) == "z"
    end

    # OTP versions differ in whether it keeps the characters around it apart.
    test "spacing mark", %{classes: classes} do
      expected = if one_grapheme?([0x2764, 0x0903, 0x200D, 0x2764]), do: "e", else: "s"

      assert class(classes, 0x0903) == expected
    end

    # OTP versions differ in whether it keeps the characters around it apart.
    test "zero width non-joiner", %{classes: classes} do
      expected = if one_grapheme?([0x0915, 0x094D, 0x200C, 0x0915]), do: "e", else: "n"

      assert class(classes, 0x200C) == expected
    end

    test "Indic consonant", %{classes: classes} do
      assert class(classes, 0x0915) == "i"
    end

    test "parts of a Hangul syllable", %{classes: classes} do
      assert class(classes, 0x1100) == "L"
      assert class(classes, 0x1160) == "V"
      assert class(classes, 0x11A8) == "T"
    end

    test "character that joins the next one", %{classes: classes} do
      assert class(classes, 0x0600) == "p"
    end

    test "regional indicator", %{classes: classes} do
      assert class(classes, 0x1F1E6) == "r"
      assert class(classes, 0x1F1FF) == "r"
    end

    test "pictograph", %{classes: classes} do
      assert class(classes, 0x00A9) == "x"
      assert class(classes, 0x2764) == "x"
    end

    test "leaves out letters and Hangul syllables", %{classes: classes} do
      assert class(classes, ?a) == nil
      assert class(classes, 0x4E00) == nil
      assert class(classes, 0xAC00) == nil
      assert class(classes, 0xD7A3) == nil
    end

    test "lists each character once, in order", %{classes: classes} do
      code_points = Enum.map(classes, fn {code_point, _class} -> code_point end)

      sorted_code_points = Enum.sort(code_points)

      assert code_points == Enum.dedup(sorted_code_points)
    end

    test "leaves out only characters that join the way a letter does", %{classes: classes} do
      listed = MapSet.new(classes, fn {code_point, _class} -> code_point end)

      others =
        for code_point <- 0..@max_code_point,
            code_point not in listed,
            code_point not in @hangul_syllables,
            do: code_point

      differing =
        Enum.reject(others, fn code_point ->
          one_grapheme?([code_point, 0x0300]) and
            Enum.all?(
              [
                [?a, code_point],
                [code_point, ?b],
                [code_point, 0x1100],
                [code_point, 0x1160],
                [code_point, 0x11A8],
                [code_point, 0x1F1E6],
                [code_point, 0x200D, 0x2764],
                [code_point, 0x094D, 0x0915]
              ],
              &(not one_grapheme?(&1))
            )
        end)

      assert differing == []
    end
  end

  describe "literal/0" do
    test "has the runs of the classes and the flag", %{classes: classes} do
      runs = Enum.map(classes, fn {code_point, class} -> {code_point, code_point, class} end)

      assert literal() ==
               "{classes:#{UnicodeRuns.literal(runs)},zwjJoins:#{zwj_joins?()}}"
    end

    test "is built once" do
      # The call that builds it returns its own copy.
      literal()

      assert :erts_debug.same(literal(), literal())
    end
  end

  test "zwj_joins?/0" do
    assert zwj_joins?() == one_grapheme?([0x2764, 0x200D, 0x0300])
  end
end
