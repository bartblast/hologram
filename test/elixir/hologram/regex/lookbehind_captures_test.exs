defmodule Hologram.Regex.LookbehindCapturesTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Regex.Parser

  # The parser calls put/2, which puts the start option in front.
  defp unsafe?(source, opts \\ []) do
    {:ok, ast} = Parser.parse(source, opts)

    elem(ast, 0) == :concatenation and
      {:start_option, "unsafeLookbehindCapture", nil} in elem(ast, 1)
  end

  describe "put/2" do
    test "is true for a group in a lookbehind that tries a shorter branch first" do
      assert unsafe?("(?<=(a|ba))c")
      assert unsafe?("(?<=(?:a|ba)(c))d|(?<=((?:a|ba)c))d")
      assert unsafe?("(?<=(?:(a)|(ba)))c")
    end

    test "is false for a group in a lookbehind with longer branches first" do
      refute unsafe?("(?<=(ba|a))c")
      refute unsafe?("(?<=(ba|[a]|\\b))c")
      refute unsafe?("(?<=(a|b))c")
      refute unsafe?("(?<=(?:(a)|(b)))c")
    end

    test "is false for a group in a lookbehind with branches that end in different literals" do
      refute unsafe?("(?<=(Mr|Mrs|Dr)\\.)x")
      refute unsafe?("(?<=(\\$|USD))\\d")
    end

    test "is true for a group in a lookbehind with branches that can end in the same character" do
      assert unsafe?("(?<=(a|bA))c")
      assert unsafe?("(?<=(ſ|as))c", [:unicode])
      assert unsafe?("(?<=(a|b\\w))c")
    end

    test "is true for a group in a lookbehind with literal branches that V8 can reorder" do
      assert unsafe?("(?<=(x|ba|a))c")
    end

    test "is false for a group in a lookbehind with top-level branches of different lengths" do
      refute unsafe?("(?<=(a)|(ba))c")
    end

    test "is false for a group in a lookbehind with a greedy quantifier" do
      refute unsafe?("(?<=(\\d{1,3}))px")
      refute unsafe?("(?<=\\$(\\d{1,3}))\\.\\d+")
      refute unsafe?("(?<=x(a)?)b")
      refute unsafe?("(?<=x(a\\d?)?)b")
      refute unsafe?("(?<=(?:ab){1,2}(c))d")
    end

    test "is true for a group in a lookbehind with a lazy quantifier" do
      assert unsafe?("(?<=(b??a))c")
      assert unsafe?("(?<=(a)??)c")
      assert unsafe?("(?<=(a)b??)c")
    end

    test "is true for a group in a lookbehind with a variable quantifier and the ungreedy option" do
      assert unsafe?("(?<=(a{1,2}))c", [:ungreedy])
      assert unsafe?("(?U)(?<=(a{1,2}))c")
    end

    test "is false for a group in a lookbehind with a fixed quantifier and the ungreedy option" do
      refute unsafe?("(?<=(a{2}))c", [:ungreedy])
    end

    test "is true for a group in a lookbehind with two parts of varying length" do
      assert unsafe?("(?<=(\\d{1,2})(\\d{1,2}))x")
      assert unsafe?("(?<=\\d{1,2}(\\d{1,2}))x")
      assert unsafe?("(?<=(?:a?){2}(b?))x")
    end

    test "is false for a group in a lookbehind with only fixed lengths from the group on" do
      refute unsafe?("(?<=\\d{1,2}\\w??(b)c)x")
    end

    test "is true for a repeated group in a lookbehind" do
      assert unsafe?("(?<=(\\d){2})x")
      assert unsafe?("(?<=(?:(a)|b){2})x")
    end

    test "is true for an optional group that can match nothing in a lookbehind" do
      assert unsafe?("(?<=(a?)?)x")
    end

    test "is true for an atomic group next to or around a group in a lookbehind" do
      assert unsafe?("(?<=(?>(a)))x")
      assert unsafe?("(?<=(?>a)(b))c")
      assert unsafe?("(?<=(a)(?>b))c")
    end

    test "is false for a group in a lookbehind that can also match at the subject start" do
      refute unsafe?("(?<=(^|\\s))#")
      refute unsafe?("(?<=(\\A|, ?))a")
    end

    test "is true for a group in a lookbehind that can also match at a line start" do
      assert unsafe?("(?<=(^|\\s))#", [:multiline])
      assert unsafe?("(?m)(?<=(^|\\s))#")
    end

    test "is true for a group in a lookbehind that can match nothing at the subject start in two ways" do
      assert unsafe?("(?<=(^|\\s?))#")
    end

    test "is false for a backreference next to a group in a lookbehind" do
      refute unsafe?("(a|ab)(?<=(b)\\1)c")
      refute unsafe?("(a|ab)(?<=(b\\1))c")
    end

    test "is true for a backreference and another part of varying length in a lookbehind" do
      assert unsafe?("(a|ab)(?<=(b?)\\1)c")
    end

    test "is false for a group in a lookahead in a lookbehind with nothing else that varies the captures" do
      refute unsafe?("(?<=(?=(a|ab))a)b")
      refute unsafe?("(?<=(?=(a|ab))ab?)b")
    end

    test "is true for a group in a lookahead in a lookbehind with a lazy quantifier" do
      assert unsafe?("(?<=(?=(a|ab))a.??)b")
    end

    test "is true for a lookbehind with a group nested in a lookaround" do
      assert unsafe?("(?=(?<=(a|ba))c)")
      assert unsafe?("(?<=(?<=(a|ba))c)d")
      assert unsafe?("(?!(?<=(a|ba))c\\1)")
    end

    test "is false for a lookbehind without a visible capture" do
      refute unsafe?("(?<=a|ba)c")
      refute unsafe?("(?<=(?:a|ba))c")
      refute unsafe?("(?<=a??b??)c")
      refute unsafe?("(?<!(a|ba))c")
      refute unsafe?("(?<=(?!(a|ba))a??)c")
      refute unsafe?("(a|ba)(?<=b??a)c")
    end

    test "is true for a possessive quantifier next to a group in a lookbehind" do
      assert unsafe?("(?<=a?+(b))c")
      assert unsafe?("(?<=(?=\\R{1,2}+)(b))c")
      refute unsafe?("(?<=(?=\\R{1,2})(b))c")
    end

    test "is true for a quantifier that PCRE2 makes possessive next to a group in a lookbehind" do
      assert unsafe?("(?<=\\R?\\N(b))c")
      refute unsafe?("(*NO_AUTO_POSSESS)(?<=\\R?\\N(b))c")
    end

    test "is false for an unlimited quantifier in a lookahead in a lookbehind" do
      refute unsafe?("(?<=(?=(a*))a)b")
      refute unsafe?("(?<=(?=a)*(b))c")
    end

    test "is true for a group and a backreference repeated 0 times in a lookbehind" do
      assert unsafe?("(a)(?<=(b?)\\1{0})c")
    end

    test "comes after the other start options that the parser adds" do
      {:ok, {:concatenation, items}} = Parser.parse("(*CRLF)a+(?<=(a|ba))c", [])

      assert for({:start_option, name, _value} <- items, do: name) == [
               "neededCharacter",
               "unsafeLookbehindCapture",
               "skipsStartInsideCrlf",
               "CRLF"
             ]
    end
  end
end
