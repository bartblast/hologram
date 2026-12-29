defmodule Hologram.Regex.RiskyLengthTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Regex.RiskyLength

  alias Hologram.Regex.Parser

  defp risky_length(source, opts \\ []) do
    settings =
      Map.new([newline: :lf, ucp: false, unicode: false], fn {name, default} ->
        {name, :proplists.get_value(name, opts, default)}
      end)

    {:ok, ast} = Parser.parse(source, opts)

    case put(ast, opts, settings) do
      {:concatenation, [{:start_option, "riskyLength", length} | _items]} -> length
      ^ast -> nil
    end
  end

  describe "put/3" do
    test "puts the length in front of the tree" do
      items = [
        {:quantifier, 1, nil, "greedy",
         {:group, 1, nil, {:quantifier, 1, nil, "greedy", {:literal, ?a}}}},
        {:literal, ?b}
      ]

      settings = %{newline: :lf, ucp: false, unicode: false}

      assert put({:concatenation, items}, [], settings) ==
               {:concatenation, [{:start_option, "riskyLength", 16} | items]}
    end

    test "leaves the tree alone when the next character always settles what to do" do
      assert risky_length("(a|b)*c") == nil
      assert risky_length("(foo|bar|baz)+x") == nil
      assert risky_length("^\\d+(,\\d+)*$") == nil
      assert risky_length("^[a-z0-9]+(-[a-z0-9]+)*$") == nil
      assert risky_length("\"(?:[^\"\\\\]|\\\\.)*\"") == nil
      assert risky_length("^(?:.*\\n)*x") == nil
    end

    test "gives a short length when the number of ways grows exponentially" do
      assert risky_length("(a+)+b") == 16
      assert risky_length("(a+)+$") == 16
      assert risky_length("(a|a)*$") == 20
      assert risky_length("(a|aa)+$") == 20
      assert risky_length("(.*)*x$") == 9
      assert risky_length("(?:\\w+\\s?)+$") == 11
    end

    test "gives a longer length when the number of ways grows with a power of the length" do
      assert risky_length("a*a*a*c$") == 1_413
      assert risky_length("<(\\w+)[^>]*>.*?</\\1>") == 1_413
      assert risky_length(".*a.*b.*c") == 180
    end

    test "gives 0 when even an empty text is risky" do
      assert risky_length("(?:a?|b?){9}(?!)") == nil
      assert risky_length("(?:a?|b?){10}(?!)") == 3
      assert risky_length("(?:a?|b?){20}(?!)") == 0
    end

    test "multiplies the ways on an empty text across a sequence" do
      row = fn count -> String.duplicate("(?:a?|b?)", count) end

      assert risky_length("(?:a?|b?){6}(?:c?|d?){6}(?:e?|f?){6}(?:g?|h?){6}(?!)") == 0
      assert risky_length("#{row.(20)}(?!)") == 0
      assert risky_length("#{row.(19)}(?!)") == 1
      assert risky_length("#{String.duplicate("(?:a?)?", 20)}(?!)") == 0
      assert risky_length("x#{row.(20)}(?!)") == 0
    end

    test "leaves out the ways on an empty text that an atomic group drops" do
      row = String.duplicate("(?:a?|b?)", 12)

      assert risky_length("(?>#{row}(?!))(?>#{row}(?!))") != 0
      assert risky_length("(?>#{row}#{row}(?!))c") == 0
    end

    test "counts the ways on an empty text again in each round that takes characters" do
      row = String.duplicate("(?:a?|b?)", 12)

      assert risky_length("(?:#{row}c)*(?!)") == 1
      assert risky_length("(?:#{row}c){0,2}(?!)") == 1
    end

    test "counts the ways on an empty text again in each call" do
      assert risky_length("((?:a?|b?){6})(?1)(?1)(?1)(?!)") == 0
      assert risky_length("(a?+|b?+)#{String.duplicate("(?1)", 24)}(?!)") == 0
    end

    test "counts all the choices again in each call" do
      assert risky_length("((?:a?){10})(?1){10}(?!)") == 3
      assert risky_length("((?:a?){40})(?1){40}(?!)") == 2
    end

    test "takes branches that can match nothing for ones that start alike whatever comes next" do
      assert risky_length("(?:(?:a?|b?)$){24}(?!)") == 0
      assert risky_length("(?:(?:a?|b?)\\z){24}(?!)") == 0
      assert risky_length("#{String.duplicate("(?:|)$", 24)}(?!)") == 0
    end

    test "takes a repeat that can match nothing for a choice whatever comes next" do
      row = Enum.map_join(?a..?x, &"(?:#{<<&1>>}?)?")

      assert risky_length("#{row}[YZ]") == 0
      assert risky_length("#{String.duplicate("(?:a?+)*", 24)}(?!)") == 0
    end

    test "leaves out the ways that need a character on an empty text" do
      assert risky_length("^(?:a?){10}(?:b?){10}$") == 5
      assert risky_length("^(?:\\d?[.,]?){1,5}(?:\\d?[.,]?){1,5}$") == 4
    end

    test "leaves out a length above 500,000" do
      assert risky_length("a*b") == nil
      assert risky_length("a*ac") == nil
    end

    test "counts repeats with a limit" do
      assert risky_length("([ab]{1,9}){1,9}\\x{e9}") == 7
      assert risky_length("(a|a){19}b") == nil
      assert risky_length("(a|a){20}b") == 20
      assert risky_length("^(.{2,9}a{2,9}){1,3}aa*?[xy]") == 5
    end

    test "gives a short length when many rounds of a repeat can match nothing" do
      assert risky_length("(?:a?){100}b") == 3
      assert risky_length("(?:a{0,3}){40}b") == 3
      assert risky_length("(?:(?:a?){10}){3}b") == 5
      assert risky_length("(?:a?){25,}b") == 4
      assert risky_length("(?:a?|c?){25}b") == 0
      assert risky_length("(?:a*){25}b") == 7
      assert risky_length("(?:a*)*b") == 9
    end

    test "takes a round that has only an end for one that can match nothing" do
      assert risky_length("(?m)(?:\\n?$){30}b") == 5
      assert risky_length("(?m)(?:$|\\n){30}b") == 5
    end

    test "counts a repeat before a check that takes no character" do
      assert risky_length("a+a+b") == nil
      assert risky_length("a+a+\\b") == 1_413
      assert risky_length("a+a+(?=b)") == 1_413
      assert risky_length("a+a+(?<!a)") == 1_413
      assert risky_length("a+a+c\\b") == nil
      assert risky_length("a+a+ad?\\b") == 999
      assert risky_length("a+a+\\Kb") == 1_413
      assert risky_length("(x)?a+a+(?(1)c|d)") == 1_413
    end

    test "leaves out what is repeated zero times" do
      assert risky_length("(?:(?:a+)+b){0}c") == nil
      assert risky_length("a*(?:a{0}|b)c") == nil
    end

    test "leaves out a choice that nothing after it can fail" do
      assert risky_length("(a+)+") == nil
      assert risky_length("(a|a)*") == nil
      assert risky_length("(a+)+b?") == nil
      assert risky_length("(a+)+(?=)") == 9
      assert risky_length("(a+)+\\b") == 9
      assert risky_length("(a+)+(*FAIL)") == 9
      assert risky_length("(a|a){2,}") == 20
    end

    test "counts the choices of an atomic part only inside it" do
      assert risky_length("(a++)+b") == nil
      assert risky_length("(a+)++b") == nil
      assert risky_length("(?>(a+)+)b") == nil
      assert risky_length("(?>(?:a|a)*)$") == nil
      assert risky_length("(?>(a+)+b)") == 16
      assert risky_length("(?:(a+)+b)++") == 16
    end

    test "counts the choices of a lookaround only inside it" do
      assert risky_length("(?=(a+)+)b") == nil
      assert risky_length("(?=(a+)+b)a") == 16
      assert risky_length("(?!(a+)+b)a") == 16
    end

    test "counts the choices of a lookaround that isn't atomic also after it" do
      assert risky_length("(?*(a+)+)b") == 9
    end

    test "counts the choices of a script run, which can fail at its end" do
      assert risky_length("(*sr:(a+)+)") == 9
      assert risky_length("(*asr:(a+)+)") == nil
    end

    test "leaves out a repeat that has one place to stop" do
      assert risky_length("\\w+@\\w+") == nil
      assert risky_length("(?:[a-z.]+;,)+x") == nil

      # The regex of HTML5 for an email address
      assert risky_length(
               "^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$"
             ) == nil
    end

    test "compares the branches by the characters they start with" do
      assert risky_length("(?:ab|ac)*x") == nil
      assert risky_length("(?:ab|a[bc])*x") == 20
      assert risky_length("(?:ab|a)*x") == 20
      assert risky_length("(?:a(?:b)|ac)*x") == nil
    end

    test "leaves out ends and lookarounds when it compares branches" do
      assert risky_length("(?m)^(?:a$\\nb|a\\nb)*c") == 20
      assert risky_length("(?:(?=a)a|(?=b)b)*c") == nil
      assert risky_length("(?:(?!x)a|(?!y)b)*c") == nil
      assert risky_length("(?:(?*a)ab|ab)*c") == 11
    end

    test "stops comparing branches after an item that can take more than one character" do
      assert risky_length("(?:\\Ra|\\r\\na)*x") == 20
      assert risky_length("(?:\\Xa|bc)*x") == 11
    end

    test "takes an empty branch for one that starts like what follows" do
      assert risky_length("(?:(?:a|)a)*x") == 20
      assert risky_length("(?:(?:a|)b)*x") == nil
    end

    test "takes the branches for ones that start alike when there are too many to compare" do
      branches = fn count ->
        Enum.map_join(0x4000..(0x4000 + count - 1), "|", &<<&1::utf8>>)
      end

      assert risky_length("(?:#{branches.(2_000)})*x", [:unicode]) == nil
      assert risky_length("(?:#{branches.(2_001)})*x", [:unicode]) == 2

      # An empty branch counts too
      assert risky_length("(?:(?:#{branches.(1_999)}|)a)*x", [:unicode]) == nil
      assert risky_length("(?:(?:#{branches.(2_000)}|)a)*x", [:unicode]) == 2

      # The branches of a group count too
      assert risky_length("(?:(?:#{branches.(2_000)})|x)*y", [:unicode]) == 20
    end

    test "finds the characters that newlines and spaces share with other items" do
      for opts <- [[], [:unicode]],
          {item_1, item_2, length} <- [
            {".", "\\R", 11},
            {".", "\\h", 11},
            {".", "\\v", 11},
            {"\\s", "\\R", 20},
            {"\\s", "\\h", 20},
            {"\\s", "\\v", 20},
            {"\\S", "\\R", 11},
            {"\\S", "\\h", 11},
            {"\\S", "\\v", 11}
          ] do
        assert {item_1, item_2, risky_length("(?:#{item_1}|#{item_2})*x", opts)} ==
                 {item_1, item_2, length}

        assert {item_2, item_1, risky_length("(?:#{item_2}|#{item_1})*x", opts)} ==
                 {item_2, item_1, length}
      end

      assert risky_length("/\\*(?:.|\\R)*?\\*/") == 11
    end

    test "finds that items share no character" do
      assert risky_length("(?:\\d|\\D)*x") == nil
      assert risky_length("(?:\\h|\\v)*,") == nil
      assert risky_length("(?:\\h|\\v)*,", [:unicode]) == nil
      assert risky_length("(?:\\w|\\s)*,") == nil
    end

    test "takes two items that match many characters above U+00FF for ones that share some" do
      assert risky_length("(?:[^\\x00-\\x7f]|[^\\x80-\\xff])*,") == nil
      assert risky_length("(?:[^\\x00-\\x7f]|[^\\x80-\\xff])*,", [:unicode]) == 11
      assert risky_length("(?:\\p{Greek}|\\p{Cyrillic})*,", [:unicode]) == 20
      assert risky_length("(?:\\x{3b1}|\\x{3b2})*,", [:unicode]) == nil
      assert risky_length("(?:\\x{3b1}|\\p{Greek})*,", [:unicode]) == 20
    end

    test "uses the characters of the newline option for the dot" do
      assert risky_length("(?:.|\\n)*,") == nil
      assert risky_length("(?:.|\\r)*,") == 11
      assert risky_length("(?:.|\\n)*,", newline: :cr) == 11
      assert risky_length("(?:.|\\r)*,", newline: :cr) == nil
      assert risky_length("(?:.|\\n)*,", newline: :crlf) == 11
      assert risky_length("(?:.|\\r)*,", newline: :anycrlf) == nil
      assert risky_length("(?:.|\\v)*,", newline: :any) == nil
      assert risky_length("(?:.|\\x00)*,", newline: :nul) == nil
      assert risky_length("(?m)(?:\\x00+$)*,", newline: :nul) == 16
    end

    test "takes a call for any number of ways" do
      assert risky_length("(a)(?1)b") == 20
      assert risky_length("a(?R)?b") == 9
    end

    test "takes a backreference for an item that can match anything" do
      assert risky_length("(a)(?:b|\\1)*c") == 10
      assert risky_length("(a)b*\\1b*\\1b*c") == 1_413
    end

    test "counts a repeat that walks over the text again after a choice" do
      assert risky_length("a*a(?:bc)*d") == nil
      assert risky_length("a*a*(?:bc)*d") == 1_413
      assert risky_length("a*ab*?d") == nil
      assert risky_length("a*a*b*?d") == 1_413
      assert risky_length("a*a*(?:b)*+d") == 1_413
      assert risky_length("a*a*b*+d") == nil
    end

    test "takes a conditional for one that can fail when one of its branches can" do
      assert risky_length("(a+)+(?(1)b)") == 9
      assert risky_length("(a+)+(?(1)b?)") == nil
    end

    test "counts both branches of a conditional and its assertion" do
      assert risky_length("(d)?(?(1)(a+)+b|c)") == 9
      assert risky_length("(d)?(?(1)c|(a+)+b)") == 9
      assert risky_length("(?(?=(a+)+b)a|c)") == 16
    end

    test "reads the options" do
      assert risky_length("(?:a|A)*x") == nil
      assert risky_length("(?:a|A)*x", [:caseless]) == 20
      assert risky_length("(?:.|\\n)*,") == nil
      assert risky_length("(?:.|\\n)*,", [:dotall]) == 11
      assert risky_length("a*a*b*d") == nil
      assert risky_length("a*a*b*d", [:ungreedy]) == 1_413
    end

    test "applies the option settings in the pattern" do
      assert risky_length("(?i)(?:a|A)*x") == 20
      assert risky_length("(?:(?i:a)|A)*x") == 20
      assert risky_length("(?:(?i)a|A)*x") == 20
      assert risky_length("(?i:b)(?:a|A)*x") == nil
      assert risky_length("(?:(?i)b)(?:a|A)*x") == nil
      assert risky_length("(?s)(?:.|\\n)*,") == 11
      assert risky_length("(?U)a*a*b*d") == 1_413
    end
  end
end
