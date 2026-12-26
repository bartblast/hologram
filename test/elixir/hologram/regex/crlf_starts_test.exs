defmodule Hologram.Regex.CrlfStartsTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Regex.Parser

  # The parser calls put/3, which puts the start option in front, but the needed character can come
  # before it.
  defp skips?(source, opts \\ [newline: :crlf]) do
    {:ok, ast} = Parser.parse(source, opts)

    match?({:concatenation, _items}, ast) and
      {:start_option, "skipsStartInsideCrlf", nil} in elem(ast, 1)
  end

  describe "put/3" do
    test "is true for a pattern without an explicit newline when the newline can be CR LF" do
      assert skips?("[^a]b", newline: :any)
      assert skips?("[^a]b", newline: :anycrlf)
      assert skips?("[^a]b", newline: :crlf)
    end

    test "is false when the newline can't be CR LF" do
      refute skips?("[^a]b", newline: :cr)
      refute skips?("^a", newline: :cr)
      refute skips?("[^a]b", newline: :lf)
      refute skips?("^a", newline: :lf)
      refute skips?("[^a]b", newline: :nul)
      refute skips?("^a", newline: :nul)
    end

    test "is false for an explicit CR or LF anywhere in the pattern" do
      refute skips?("\\nb")
      refute skips?("\\x0ab")
      refute skips?("\\rb")
      refute skips?("[^a]b|\\n")
      refute skips?("[^a]b\\n{0}")
      refute skips?("[^a](?!\\r)")
      refute skips?("[^a\\n]b")
      refute skips?("[\\nb]|[^a]")
      refute skips?("[\\n-a]b|[^a]")
      refute skips?("[^\\n\\n]b")
    end

    test "doesn't take a negated class of one character for an explicit newline" do
      assert skips?("[^\\n]b")
      assert skips?("[^\\r]b")
      assert skips?("[^\\n-\\n]b")
    end

    test "doesn't take an escape or a range over a newline for an explicit one" do
      assert skips?("\\sb")
      assert skips?("\\Rb")
      assert skips?("\\vb")
      assert skips?("[\\s]b")
      assert skips?("[[:space:]]b")
      assert skips?("[\\x05-\\x20]b")
    end

    test "is true for an explicit newline when every branch starts with ^" do
      assert skips?("^\\n")
      assert skips?("^\\n|^a")
      assert skips?("(^\\n)")
      assert skips?("(?>^)\\n")
      assert skips?("(?i:^)\\n")
      assert skips?("(?|^)\\n")
      assert skips?("(?:^)+\\n")
      assert skips?("(?i)^\\n")
      assert skips?("a{0}^\\n")
      assert skips?("(*MARK:a)^\\n")
      assert skips?("(?(DEFINE)a)^\\n")
      assert skips?("(?=^)\\s\\n{0}")
      assert skips?("(?(?=^)^\\n|a)")
      refute skips?("^\\n|a")
      refute skips?("(?:^)?\\n")
      refute skips?("(?!^)\\n")
      refute skips?("(?<=^)\\n")
      refute skips?("(?:)^\\n")
      refute skips?("()\\n")
      refute skips?("(?(?=a)^\\n|^)")
      refute skips?("(a)?(?(1)^\\n|^)")
      refute skips?("(*F:x)^\\n|^\\n")
      refute skips?("(*ACCEPT:x)^\\n|^\\n")
      assert skips?("(*COMMIT:x)^\\n")
    end

    test "is true for an explicit newline when every branch starts with .* that can stop at a newline" do
      assert skips?(".*\\n")
      assert skips?(".*?\\n")
      assert skips?(".*+\\n")
      assert skips?("\\N*\\n")
      assert skips?("(.*)\\n")
      assert skips?(".{0,}\\n")
      assert skips?("(?-s).*\\n")
      assert skips?("\\N*\\n", [:dotall, newline: :crlf])
      assert skips?("(?-s:.*)\\n", [:dotall, newline: :crlf])
      refute skips?(".+\\n")
      refute skips?(".?\\n")
      refute skips?("(?>.*)\\n")
      refute skips?("(?=.*)[\\n]")
      refute skips?("(.*)\\n\\1")
      refute skips?("(?<x>.*)\\n\\k<x>")
      refute skips?(".*\\n(*PRUNE)")
      refute skips?(".*\\n(*SKIP)")
      refute skips?("(*NO_DOTSTAR_ANCHOR).*\\n")
      refute skips?("(?s).*\\n")
      refute skips?("(?s:.*)\\n")
      refute skips?(".*\\n", [:dotall, newline: :crlf])
    end

    test "judges an alternation repeated 0 times at the start by its second branch" do
      refute skips?("(?:a|b){0}^\\n")
      refute skips?("(a|b|^c){0}^\\n")
      assert skips?("(?:a|^b){0}\\n")
      assert skips?("(?:a){0}^\\n")
      assert skips?("(?>a|.*){0}\\n")
      assert skips?("(?(?=a)a|^b){0}\\n")
      refute skips?("(?(?=a)a|b){0}^\\n")
      assert skips?("(?s:(?-s)a|.*){0}\\n", [:dotall, newline: :crlf])
      refute skips?("(?s:a|.*){0}\\n")
    end

    test "is false for a branch of only an item repeated 0 times" do
      refute skips?("\\n{0}")
      refute skips?("(\\n{0})")
      refute skips?("^a|\\n{0}")
      refute skips?("(?:a{0}|b)\\n")
    end

    test "applies an option setting to the branches after it" do
      assert skips?("(?-s)^a|.*\\n", [:dotall, newline: :crlf])
      assert skips?("^a(?-s)|.*\\n", [:dotall, newline: :crlf])
      assert skips?("(?^m)^a|.*\\n", [:dotall, newline: :crlf])
      assert skips?("(?:(?-s)a|.*){0}\\n", [:dotall, newline: :crlf])
      refute skips?("(?s)^a|.*\\n")
      refute skips?("(?-s:^a)|.*\\n", [:dotall, newline: :crlf])
    end

    test "takes a backreference to a group above 31 for one to each of them" do
      groups = &String.duplicate("()", &1)

      refute skips?("^#{groups.(39)}|(.*)\\n\\32")
      refute skips?("^#{groups.(31)}|(.*)\\n\\32")
      assert skips?("^#{groups.(31)}|(.*)\\n\\31")
      refute skips?("^#{groups.(30)}|(.*)\\n\\31")
      assert skips?("^#{groups.(30)}|(.*)\\n\\30")
    end

    test "is false when every match starts with LF" do
      refute skips?("(?=^)\\n")
      refute skips?("(?=^)\\n|(?=^)(\\n)")
      refute skips?("(?=^)(?!a)[\\n]")
      refute skips?("(?=^)$\\K(?i)(?:)\\n+")
      refute skips?("(?=^)(?(DEFINE)a)\\n")
      refute skips?("(?=^)(?(?=a)\\n|\\n)")
      refute skips?("(?=a|^b){0}\\n")
      assert skips?("(?=^)(?:\\n|a)")
      assert skips?("(?=^)\\n|^a")
      assert skips?("(?=^)\\n?\\n")
      assert skips?("(?=^)a{0}\\n")
      assert skips?("(?=^)[\\n\\n]")
      assert skips?("(?=^)^\\n")
      assert skips?("(?=^)(?(?=a)\\n)")
      assert skips?("(?=a|^b){0}(?:\\n|a)")
    end

    test "looks into the lookahead of a condition, and not into a condition right inside another one" do
      assert skips?("(?(?!^a)^\\n|a)")
      refute skips?("(?(?<!^a)^\\n|a)")
      refute skips?("(?(?!a)^\\n|a)")
      refute skips?("(?(?=^)(?(?=^)^\\n))")
      refute skips?("(?(?=^)(?i)(?(?=^)^\\n){2})")
      assert skips?("(?(?=^)(?:(?(?=^)^\\n)))")
      assert skips?("(?(?=^)(?(?=^)^\\n){1}+)")
      refute skips?("(?(?=^)^\\n)+")
      assert skips?("(?(?=^)^\\n|a)+")
      assert skips?("(?(?=^)^\\n){2}")
      assert skips?("(?(?<=^)^\\n|x)")
      refute skips?("(?(?<=^|a)^\\n|x)")
    end

    test "passes over a condition that is always false" do
      assert skips?("(?(DEFINE)a)+^\\n")
      assert skips?("(?(VERSION>=99)a)^\\n")
      refute skips?("(?(VERSION>=99)a|^)\\n")
      refute skips?("(?(VERSION>=10)^)\\n")
    end

    test "doesn't count .* in a possessive repeat with a counted number of times" do
      assert skips?("(?:.*)++\\n")
      assert skips?("(?:.*){1,2}\\n")
      refute skips?("(?:.*){1}+\\n")
      refute skips?("(?:.*){2,}+\\n")
      assert skips?("(?:^){2}+\\n")
      assert skips?("(?>.*)++\\n")
      refute skips?("(?>.*)+\\n")
      refute skips?("(?>.*){2,}+\\n")
    end

    test "takes an atomic script run repeated 0 times for one branch" do
      assert skips?("(*asr:a|b){0}^\\n")
      refute skips?("(*asr:a|^b){0}\\n")
      refute skips?("(*sr:a|b){0}^\\n")
      assert skips?("(*sr:a|^b){0}\\n")
    end

    test "doesn't look at how the branches start without start optimizations" do
      refute skips?("(*NO_START_OPT)^\\n")
      refute skips?("(*NO_START_OPT).*\\n")
      refute skips?("^\\n", [:no_start_optimize, newline: :crlf])
      assert skips?("^a", [:no_start_optimize, newline: :crlf])
    end
  end
end
