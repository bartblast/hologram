defmodule Hologram.Regex.CrlfStartsTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Regex.CrlfStarts
  alias Hologram.Regex.Parser

  @multiline [:multiline, newline: :crlf]

  # The trees are built by hand from the ones of the classes in them
  defp operation(operator, operands) do
    {:class_operation, operator,
     Enum.map(operands, fn
       source when is_binary(source) ->
         {:ok, ast} = Parser.parse(source, [:unicode])
         ast

       node ->
         node
     end)}
  end

  # The parser calls put/3, which puts the start option in front, but the needed character can come
  # before it.
  defp option?(name, source, opts) do
    {:ok, ast} = Parser.parse(source, opts)

    match?({:concatenation, _items}, ast) and {:start_option, name, nil} in elem(ast, 1)
  end

  defp skips?(source, opts \\ [newline: :crlf]) do
    option?("skipsStartInsideCrlf", source, opts)
  end

  defp skips_after_skip?(source, opts \\ [newline: :crlf]) do
    option?("skipsLfAfterSkip", source, opts)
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

    test "takes it for one in an extended class" do
      settings = %{newline: :crlf, ucp: false, unicode: false}

      for {code_point, type} <- [{?\n, :class_operation}, {?a, :concatenation}] do
        class = {:class, true, [{:literal, code_point}]}
        operation = {:class_operation, "or", [{:class_operation, "not", [class]}]}

        assert elem(CrlfStarts.put(operation, [], settings), 0) == type
      end
    end

    test "doesn't know the first character of an extended class with only a newline" do
      {:ok, line_start} = Parser.parse("(?=^)", [:multiline])
      settings = %{newline: :crlf, ucp: false, unicode: false}

      for {item, name} <- [
            {{:literal, ?\n}, nil},
            {operation("or", ["[\\n]"]), "skipsStartInsideCrlf"}
          ] do
        ast = {:concatenation, [line_start, item]}
        {:concatenation, [first | _rest]} = CrlfStarts.put(ast, [:multiline], settings)

        assert first == if(name, do: {:start_option, name, nil}, else: line_start)
      end
    end

    test "knows the characters of a folded extended class" do
      all = "[\\x{0}-\\x{10ffff}]"
      lf = "[\\t-\\f]"

      for {operation, expected} <- [
            {operation("or", [lf]), false},
            {operation("not", [operation("not", [lf])]), false},
            {operation("or", [lf, "[\\x{100}]"]), false},
            {operation("xor", ["[^\\t-\\f]", all]), false},
            {operation("subtract", ["[\\s]", "[\\x{d}]"]), false},
            {operation("or", [lf, "[\\x{b}-\\x{e}]"]), true},
            {operation("subtract", [lf, "[\\t-\\x{b}]"]), true},
            # PCRE2 gives up at these
            {operation("or", [lf, "[\\p{L}]"]), true},
            {operation("or", ["[\\t-\\f\\x{100}]", "[\\x{200}]"]), true},
            {operation("or", ["[^a]", "[a]"]), true}
          ] do
        ast = {:concatenation, [operation, {:literal, ?b}]}
        settings = %{newline: :crlf, ucp: false, unicode: true}
        {:concatenation, [first | _rest]} = CrlfStarts.put(ast, [], settings)

        assert {operation, first == {:start_option, "skipsStartInsideCrlf", nil}} ==
                 {operation, expected}
      end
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
      assert skips?("^\\n", @multiline)
      assert skips?("^\\n|^a", @multiline)
      assert skips?("(^\\n)", @multiline)
      assert skips?("(?>^)\\n", @multiline)
      assert skips?("(?i:^)\\n", @multiline)
      assert skips?("(?|^)\\n", @multiline)
      assert skips?("(?:^)+\\n", @multiline)
      assert skips?("(?i)^\\n", @multiline)
      assert skips?("a{0}^\\n", @multiline)
      assert skips?("(*MARK:a)^\\n", @multiline)
      assert skips?("(?(DEFINE)a)^\\n", @multiline)
      assert skips?("(?=^)\\s\\n{0}", @multiline)
      assert skips?("(?(?=^)^\\n|a)", @multiline)
      refute skips?("^\\n|a", @multiline)
      refute skips?("(?:^)?\\n", @multiline)
      refute skips?("(?!^)\\n", @multiline)
      refute skips?("(?<=^)\\n", @multiline)
      refute skips?("(?:)^\\n", @multiline)
      refute skips?("()\\n")
      refute skips?("(?(?=a)^\\n|^)", @multiline)
      refute skips?("(a)?(?(1)^\\n|^)", @multiline)
      refute skips?("(*F:x)^\\n|^\\n", @multiline)
      refute skips?("(*ACCEPT:x)^\\n|^\\n", @multiline)
      assert skips?("(*COMMIT:x)^\\n", @multiline)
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
      refute skips?("(?=^)\\n", @multiline)
      refute skips?("(?=^)\\n|(?=^)(\\n)", @multiline)
      refute skips?("(?=^)(?!a)[\\n]", @multiline)
      refute skips?("(?=^)$\\K(?i)(?:)\\n+", @multiline)
      refute skips?("(?=^)(?(DEFINE)a)\\n", @multiline)
      refute skips?("(?=^)(?(?=a)\\n|\\n)", @multiline)
      refute skips?("(?=a|^b){0}\\n", @multiline)
      assert skips?("(?=^)(?:\\n|a)", @multiline)
      assert skips?("(?=^)\\n|^a", @multiline)
      assert skips?("(?=^)\\n?\\n", @multiline)
      assert skips?("(?=^)a{0}\\n", @multiline)
      assert skips?("(?=^)[\\n\\n]", @multiline)
      assert skips?("(?=^)^\\n", @multiline)
      assert skips?("(?=^)(?(?=a)\\n)", @multiline)
      assert skips?("(?=a|^b){0}(?:\\n|a)", @multiline)
      refute skips?("(?:^|\\K)\\n")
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
      assert skips?("(?(DEFINE)a)+^\\n", @multiline)
      assert skips?("(?(VERSION>=99)a)^\\n", @multiline)
      refute skips?("(?(VERSION>=99)a|^)\\n", @multiline)
      refute skips?("(?(VERSION>=10)^)\\n", @multiline)
    end

    test "doesn't count .* in a possessive repeat with a counted number of times" do
      assert skips?("(?:.*)++\\n")
      assert skips?("(?:.*){1,2}\\n")
      refute skips?("(?:.*){1}+\\n")
      refute skips?("(?:.*){2,}+\\n")
      assert skips?("(?:^){2}+\\n", @multiline)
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

    test "is false when a match can start with LF but not with CR" do
      refute skips?("[\\t-\\f]b")
      refute skips?("[^\\x0b-\\x20]b")
      refute skips?("[a\\t-\\x0b]b")
      refute skips?("[\\t-\\f]b|\\d")
      refute skips?("[\\t-\\f]b|\\h")
      refute skips?("[\\t-\\f]b|^x")
      refute skips?("[\\t-\\f]b|\\bx")
      refute skips?("[\\t-\\f]b|(x)\\1")
      refute skips?("x?[\\t-\\f]b")
      refute skips?("(?:x|[\\t-\\f])b")
      refute skips?("(*UTF)a|[\\t-\\f]b")
      refute skips?("[\\t-\\f\\x{100}]b", [:unicode, newline: :crlf])
    end

    test "is true when a match can start with CR too, or can be empty" do
      assert skips?("[\\x05-\\x20]b")
      assert skips?("[\\t-\\f]b|\\s")
      assert skips?("[\\t-\\f]b|\\W")
      assert skips?("[\\t-\\f]b|\\R")
      assert skips?("[\\t-\\f]b|\\v")
      assert skips?("(?:\\s)?[\\t-\\f]b")
      assert skips?("[\\t-\\f]b|x?")
      assert skips?("[^\\x{100}]a|[\\t-\\f]b", [:unicode, newline: :crlf])
      assert skips?("[^[:cntrl:]]|[\\t-\\f]b", [:ucp, newline: :crlf])
    end

    test "is true for an item where PCRE2 gives up on what a match can start with" do
      assert skips?("[\\t-\\f]b|\\p{L}")
      assert skips?("[\\t-\\f]b|[\\p{L}]")
      assert skips?("[\\t-\\f]b|\\N")
      assert skips?("[\\t-\\f]b|\\X")
      assert skips?("[\\t-\\f]b|$x")
      assert skips?("[\\t-\\f]b|\\Ax")
      assert skips?("[\\t-\\f]b|\\Kx")
      assert skips?("[\\t-\\f]b|[^x]")
      assert skips?("[\\t-\\f]b|(*FAIL)")
      assert skips?("[\\t-\\f]b|(?!)")
      refute skips?("[\\t-\\f]b|(?!){1}x")
      assert skips?("(x)?\\1[\\t-\\f]b")
      assert skips?("([\\t-\\f])b|(?1)x")
      assert skips?("(?(?=a)b|[\\t-\\f])")
      assert skips?("^x|[\\t-\\f]b", [:multiline, newline: :crlf])
      assert skips?("\\d|[\\t-\\f]b", [:ucp, newline: :crlf])
      assert skips?("k?[\\t-\\f]b", [:caseless, :unicode, newline: :crlf])
      refute skips?("k?[\\t-\\f]b", [:caseless, newline: :crlf])
      refute skips?("k[\\t-\\f]b|[\\t-\\f]b", [:caseless, :unicode, newline: :crlf])
    end

    test "looks into a lookahead unless it's before an item that takes a character" do
      refute skips?("(?=\\s)a|[\\t-\\f]b")
      refute skips?("(?=\\s)a{2}|[\\t-\\f]b")
      refute skips?("(?=\\s)\\d|[\\t-\\f]b")
      refute skips?("(?=\\s)\\b(?!x)a|[\\t-\\f]b")
      refute skips?("(?=\\s)[xX]|[\\t-\\f]b")
      assert skips?("(?=\\s)[kK]|[\\t-\\f]b")
      assert skips?("(?=\\s)[ab]|[\\t-\\f]b")
      assert skips?("(?=\\s)a?|[\\t-\\f]b")
      assert skips?("(?=\\s)\\d+|[\\t-\\f]b")
      assert skips?("(?=\\s)(a)|[\\t-\\f]b")
      assert skips?("(?=\\s)[^a]|[\\t-\\f]b")
      refute skips?("(?=[\\t-\\f])[\\s\\S]")
    end

    test "looks into a lookahead before a possessive repeat that's an atomic group" do
      assert skips?("(?=\\s)\\d{1,3}+|[\\t-\\f]b")
      assert skips?("(?=\\s)\\h{1,2}+|[\\t-\\f]b")
      assert skips?("(?=\\s)k{1,2}+|[\\t-\\f]b", [:caseless, :unicode, newline: :crlf])
      refute skips?("(?=\\s)k{1,2}+|[\\t-\\f]b", [:caseless, newline: :crlf])
      refute skips?("(?=\\s)\\d{1}+|[\\t-\\f]b")
      refute skips?("(?=\\s)a{1,3}+|[\\t-\\f]b")
      refute skips?("(?=\\s)\\d{1,3}|[\\t-\\f]b")
      refute skips?("(?=\\s)\\d{1,3}x|[\\t-\\f]b")
    end

    test "takes a repeated (?!) for an ordinary lookahead" do
      refute skips?("(?!){0,2}[\\t-\\f]b")
      refute skips?("(?!){0,3}[\\t-\\f]b")
      refute skips?("(?!){1,3}x|[\\t-\\f]b")
      refute skips?("(?!){1}+x|[\\t-\\f]b")
      refute skips?("(?!){2}+x|[\\t-\\f]b")
    end

    test "gives up after 1000 groups, counting each copy of a repeated one" do
      refute skips?("(?:x?){999}[\\t-\\f]b")
      assert skips?("(?:x?){1000}[\\t-\\f]b")
      refute skips?("(?:x?){0,500}[\\t-\\f]b")
      assert skips?("(?:x?){0,501}[\\t-\\f]b")
      refute skips?("(?:(?:x?){1,3}){199}[\\t-\\f]b")
      assert skips?("(?:(?:x?){1,3}){200}[\\t-\\f]b")
      refute skips?("(?:\\d{1,3}+|){499}[\\t-\\f]b")
      assert skips?("(?:\\d{1,3}+|){500}[\\t-\\f]b")

      assert skips?(
               String.duplicate("(?:", 30) <>
                 "x?" <> String.duplicate("){1,3}", 30) <> "[\\t-\\f]b"
             )
    end

    # Writing the copies out took many seconds
    @tag timeout: 5_000
    test "looks at many big repeats without writing them out" do
      repeats = String.duplicate("(?:b){65535}", 300)

      assert skips?("(?:(?:a#{repeats})?){500}[\\t-\\f]b")
      refute skips?("(?:(?:a#{repeats})?){499}[\\t-\\f]b")
    end

    test "looks at a long optional repeat" do
      assert skips?("(?<!\\b){0,1000}[\\t-\\f]b")
      refute skips?("(?<!\\b){0,999}[\\t-\\f]b")
    end

    test "takes a negative lookahead with only settings that change nothing for an empty one" do
      assert skips?("(?!(?-i))x|[\\t-\\f]b")
      assert skips?("(?!(?^)(?-xJUna))x|[\\t-\\f]b")
      assert skips?("(?i)(?!(?i))x|[\\t-\\f]b")
      assert skips?("(?aP)(?!(?aT))x|[\\t-\\f]b")
      assert skips?("(?xx)(?!(?xx))x|[\\t-\\f]b")

      options = [
        caseless: "i",
        dotall: "s",
        dupnames: "J",
        extended: "x",
        multiline: "m",
        no_auto_capture: "n",
        ungreedy: "U"
      ]

      for {name, letter} <- options do
        source = "(?!(?#{letter}))z|[\\t-\\f]b"

        refute skips?(source)
        assert skips?(source, [name, newline: :crlf])
      end
    end

    test "looks past a negative lookahead with a setting that changes an option" do
      refute skips?("(?i)(?!(?^))x|[\\t-\\f]b")
      refute skips?("(?!(?i)(?-i))x|[\\t-\\f]b")
      refute skips?("(?xx)(?!(?x))x|[\\t-\\f]b")
      refute skips?("(?aT)(?!(?aP))x|[\\t-\\f]b")
      refute skips?("(?!(?-i)){2}x|[\\t-\\f]b")
    end

    test "looks into an optional lookaround and an optional condition" do
      refute skips?("(?!\\s)a|[\\t-\\f]b")
      assert skips?("(?!\\s)?[\\t-\\f]b")
      assert skips?("(?!\\s)+a|[\\t-\\f]b")
      refute skips?("(?!\\s){2}a|[\\t-\\f]b")
      refute skips?("(?<!a)a|[\\t-\\f]b")
      assert skips?("(?<!a)?[\\t-\\f]b")
      refute skips?("(?<!\\b)?[\\t-\\f]b")
      refute skips?("(?(?=a)b|[\\t-\\f])?[\\t-\\f]b")
      assert skips?("(?(?=a)b|[\\t-\\f])*+[\\t-\\f]b")
    end

    test "leaves out an item repeated 0 times when it looks at what a match can start with" do
      refute skips?("\\s{0}[\\t-\\f]b")
      refute skips?("(?:\\s){0}[\\t-\\f]b")
      assert skips?("(?:x|^y){0}[\\t-\\f]b", [:multiline, newline: :crlf])
    end

    test "applies an option setting when it looks at what a match can start with" do
      assert skips?("(?m)^x|[\\t-\\f]b")
      assert skips?("(?m:^x)|[\\t-\\f]b")
      refute skips?("(?-m)^x|[\\t-\\f]b", [:multiline, newline: :crlf])
      assert skips?("(?i)a|k?[\\t-\\f]b", [:unicode, newline: :crlf])
    end

    test "doesn't look at what a match can start with without start optimizations" do
      assert skips?("(*NO_START_OPT)[\\t-\\f]b")
      assert skips?("[\\t-\\f]b", [:no_start_optimize, newline: :crlf])
    end

    test "puts another option for a (*SKIP) when a match can start with LF but not with CR" do
      for newline <- [:any, :anycrlf, :crlf] do
        assert skips_after_skip?("[\\t-\\f](*SKIP)b", newline: newline)
      end

      assert skips_after_skip?("[\\t-\\f](*SKIP:x)b")
      assert skips_after_skip?("[\\t-\\f](?:a|(*SKIP)b)")
      refute skips?("[\\t-\\f](*SKIP)b")
    end

    test "puts no other option without a (*SKIP), with an explicit newline or without a CR LF newline" do
      refute skips_after_skip?("[\\t-\\f]b")
      refute skips_after_skip?("[\\t-\\f](*PRUNE)b")
      refute skips_after_skip?("[\\t-\\f](*SKIP)\\n")
      refute skips_after_skip?("\\n(*SKIP)b")

      for newline <- [:cr, :lf, :nul] do
        refute skips_after_skip?("[\\t-\\f](*SKIP)b", newline: newline)
      end
    end

    test "puts only the first option when a match can't start inside a CRLF pair at all" do
      for {source, opts} <- [
            {"[^a](*SKIP)b", [newline: :crlf]},
            {"[\\t-\\f](*SKIP)b", [:no_start_optimize, newline: :crlf]},
            {"^[\\t-\\f](*SKIP)b", [newline: :crlf]}
          ] do
        assert skips?(source, opts)
        refute skips_after_skip?(source, opts)
      end
    end
  end
end
