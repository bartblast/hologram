defmodule Hologram.Regex.AutoPossessifierTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Regex.AutoPossessifier

  alias Hologram.Regex.Parser

  defp assert_modes(cases) do
    for {source, modes, opts} <- Enum.map(cases, &with_opts/1) do
      assert {source, modes_of(source, opts)} == {source, modes}
    end
  end

  # Returns the modes of the pattern's quantifiers in pattern order, an outer one before the ones
  # inside it. The verb keeps the parser from running the check.
  defp modes_of(source, opts) do
    settings =
      Map.new([newline: :lf, ucp: false, unicode: true], fn {name, default} ->
        {name, :proplists.get_value(name, opts, default)}
      end)

    {:ok, ast} =
      Parser.parse("(*NO_AUTO_POSSESS)#{source}", if(settings.unicode, do: [:unicode], else: []))

    ast
    |> run(opts, settings)
    |> quantifier_modes()
  end

  defp parse(source) do
    {:ok, ast} = Parser.parse(source, [:unicode])

    ast
  end

  defp quantifier_modes({:quantifier, _min, _max, mode, item}) do
    [mode | quantifier_modes(item)]
  end

  defp quantifier_modes(node) when is_tuple(node) do
    node
    |> Tuple.to_list()
    |> quantifier_modes()
  end

  defp quantifier_modes(nodes) when is_list(nodes), do: Enum.flat_map(nodes, &quantifier_modes/1)

  defp quantifier_modes(_value), do: []

  defp with_opts({source, modes}), do: {source, modes, []}

  defp with_opts(test_case), do: test_case

  describe "run/3" do
    test "leaves a repeat alone when giving characters back never finds another match" do
      assert_modes([
        {"a*b", ["greedy"]},
        {"\\S*\\s", ["greedy"]},
        {"\\V*\\v", ["greedy"]},
        {"\\H*\\h", ["greedy"]},
        {".*\\n", ["greedy"]},
        {"\\R*\\d", ["greedy"]},
        {"\\p{L}*\\p{N}", ["greedy"]},
        {"\\S*$", ["greedy"]},
        {"\\S*", ["greedy"]},
        {"[^\\n]*\\n", ["greedy"]},
        {"\\S*\\s", ["greedy"], [unicode: false]},
        {"\\Ca*b", ["greedy"], [unicode: false]}
      ])
    end

    test "changes a repeat of an item that PCRE2 wrongly takes for disjoint from the next one" do
      assert_modes([
        {".*\\R", ["possessive"], [unicode: true]},
        {".*\\R", ["possessive"], [unicode: false]},
        {"\\N*\\R", ["possessive"], [unicode: true]},
        {"\\N*\\R", ["possessive"], [unicode: false]},
        {"\\R*.", ["possessive"], [unicode: true]},
        {"\\R*.", ["possessive"], [unicode: false]},
        {"\\R*\\N", ["possessive"], [unicode: true]},
        {"\\R*\\N", ["possessive"], [unicode: false]},
        {"\\R*\\s", ["possessive"], [unicode: true]},
        {"\\R*\\s", ["possessive"], [unicode: false]},
        {"\\S*\\R", ["possessive"], [unicode: true]},
        {"\\S*\\R", ["possessive"], [unicode: false]},
        {"\\S*\\v", ["possessive"], [unicode: true]},
        {"\\S*\\v", ["possessive"], [unicode: false]},
        {"\\S*\\h", ["possessive"], [unicode: true]},
        {"\\S*\\h", ["possessive"], [unicode: false]},
        {"\\v*\\S", ["possessive"], [unicode: true]},
        {"\\v*\\S", ["possessive"], [unicode: false]},
        {"\\h*\\S", ["possessive"], [unicode: true]},
        {"\\h*\\S", ["possessive"], [unicode: false]},
        {".*\\R", ["greedy"], [:dotall]},
        {"\\R*a?\\s", ["possessive", "greedy"]},
        {"\\R*(?:a|\\s)", ["possessive"]},
        {"(?:\\R*\\s){2}", ["greedy", "possessive"]}
      ])
    end

    test "changes a repeat before a $ that the newline option lets match a character of it" do
      assert_modes([
        {"\\S*$", ["possessive"], [newline: :any]},
        {"\\S*\\Z", ["possessive"], [newline: :nul]},
        {"\\S*$", ["possessive"], [newline: :nul]},
        {"\\S*$", ["greedy"], [newline: :anycrlf]},
        {"\\S*\\z", ["greedy"], [newline: :any]},
        {"\\x00*$", ["possessive"], [newline: :nul]},
        {"\\x00*$", ["greedy"], [newline: :any]},
        {"a*$", ["greedy"], [newline: :nul]},
        {"(*sr:\\x00*)$", ["possessive"], [newline: :nul]},
        {"(*sr:\\S*)$", ["greedy"], [newline: :nul]}
      ])
    end

    test "changes a repeat of a property that PCRE2 wrongly takes for disjoint from the next one" do
      assert_modes([
        {"\\w*\\p{Mn}", ["possessive"], [:ucp]},
        {"\\x{301}*\\w", ["possessive"], [:ucp]},
        {"\\s*\\p{Cf}", ["possessive"], [:ucp]},
        {"\\P{L}*\\P{N}", ["possessive"]},
        {"\\p{Beng}*\\p{Deva}", ["possessive"]},
        {"\\w*\\z", ["greedy"], [:ucp]}
      ])
    end

    test "changes a repeat before an optional negated class that lists only characters past U+00FF" do
      assert_modes([
        {"[ab]*[^\\x{100}\\x{200}]?+c", ["possessive", "possessive"]},
        {"[^\\x{100}\\x{200}]*[ab]?+\\x{100}", ["possessive", "possessive"]},
        {"[ab]*[^\\x{100}\\x{200}]c", ["greedy"]},
        {"[ab]*[\\x{100}\\x{200}]?c", ["greedy", "greedy"]}
      ])
    end

    test "changes a repeat before an atomic group that PCRE2 forgets it entered" do
      assert_modes([
        {"a*(?>b?|c)a", ["possessive", "greedy"]},
        {"a*(?:b?|c)?+a", ["possessive", "possessive", "greedy"]},
        {"a*(?:b?|c){1,2}+a", ["possessive", "possessive", "greedy"]},
        {"\\w*(?>-?|$)\\w", ["possessive", "greedy"]},
        {"a*(?>b)?+a", ["possessive", "possessive"]},
        {"a*(?>(?:b?|c)|d)a", ["possessive", "greedy"]},
        {"a*(?>c|b?)a", ["greedy", "greedy"]},
        {"a*(?>b|c)d", ["greedy"]},
        {"a*?(?>b?|c)a", ["lazy", "greedy"]},
        {"(?>a*|c)a", ["greedy"]}
      ])
    end

    test "changes a repeat that a subroutine call can go on from" do
      assert_modes([
        {"c(?R)a|a*", ["possessive"]},
        {"a*b(?R)?", ["possessive", "greedy"]},
        {"a*b(?R)?", ["possessive", "greedy"], [unicode: false]},
        {"(a*)b(?1)", ["greedy"]}
      ])
    end

    test "compares characters by their case variants outside Unicode mode" do
      assert_modes([
        {"a*A(?R)?", ["greedy", "greedy"], [:caseless, unicode: false]},
        {"\\xe9*\\xc9(?R)?", ["possessive", "greedy"], [:caseless, unicode: false]},
        {"\\xe9*\\xc9(?R)?", ["greedy", "greedy"], [:caseless, :ucp, unicode: false]},
        {"[xX]*\\p{N}(?R)?", ["possessive", "greedy"], [:ucp, unicode: false]},
        {"[kK]*\\p{N}(?R)?", ["greedy", "greedy"], [:ucp, unicode: false]},
        {"[kK]*\\p{N}(?R)?", ["greedy", "greedy"], [unicode: false]},
        {"[\\xe9a]*\\xc9(?R)?", ["possessive", "greedy"], [:caseless, unicode: false]},
        {"[^\\xe9]*\\xe9(?R)?", ["possessive", "greedy"], [unicode: false]},
        {"[\\x00-\\xff]*\\d(?R)?", ["greedy", "greedy"], [unicode: false]}
      ])
    end

    test "compares a repeat with the item after it" do
      assert_modes([
        {"\\Ca*b", ["possessive"]},
        {"\\Ca*a", ["greedy"]},
        {"a*b\\C", ["possessive"]}
      ])
    end

    test "changes a repeat at the end only when it's greedy" do
      assert_modes([
        {"\\Ca*", ["possessive"]},
        {"\\Ca*?", ["lazy"]},
        {"\\Ca*?b", ["possessive"]},
        {"\\Ca*", ["greedy"], [:ungreedy]},
        {"\\C(?U)a*", ["greedy"]},
        {"\\C(?U)a*?", ["possessive"]}
      ])
    end

    test "changes every kind of repeat but one with a fixed count" do
      assert_modes([
        {"\\Ca+b", ["possessive"]},
        {"\\Ca?b", ["possessive"]},
        {"\\Ca{1,3}b", ["possessive"]},
        {"\\Ca{2}b", ["greedy"]}
      ])
    end

    test "looks through optional items" do
      assert_modes([
        {"\\Ca*b*c", ["possessive", "possessive"]},
        {"\\Ca*b*a", ["greedy", "possessive"]},
        {"\\Ca*b{0}a", ["greedy", "greedy"]}
      ])
    end

    test "checks each branch of a group that follows" do
      assert_modes([
        {"\\Ca*(?:b|c)", ["possessive"]},
        {"\\Ca*(b|a)", ["greedy"]},
        {"\\Ca*(?:a|b)", ["greedy"]},
        {"\\Ca*(?>b)", ["possessive"]},
        {"\\Ca*(?:b)?c", ["possessive", "greedy"]},
        {"\\Ca*(?:b)?a", ["greedy", "greedy"]}
      ])
    end

    test "goes on after the end of a group" do
      assert_modes([
        {"\\C(a*)b", ["possessive"]},
        {"\\C(a*|c)a", ["greedy"]},
        {"\\C(?>a*)a", ["possessive"]},
        {"\\C(?=a*)a", ["possessive"]},
        {"\\C(?:a*)+b", ["greedy", "greedy"]},
        {"\\C(a*)b(?1)", ["greedy"]}
      ])
    end

    test "stops at an item that can match without taking a character" do
      assert_modes([
        {"\\Ca*(?=b)", ["greedy"]},
        {"\\Ca*\\bb", ["greedy"]},
        {"()\\Ca*\\1", ["greedy"]},
        {"\\Ca*(?(?=b)b)", ["greedy"]},
        {"\\Ca*\\C", ["greedy"]},
        {"\\Ca*(*sr:b)", ["greedy"]}
      ])
    end

    test "stops at a loop that can go round without taking a character" do
      assert_modes([
        {"\\Ca*(?:b|c)+", ["possessive", "greedy"]},
        {"\\Ca*(?:b|\\z)+", ["greedy", "greedy"]},
        {"\\Ca*(?:b|c?)+d", ["greedy", "greedy", "greedy"]},
        {"\\Ca*(?:b|c(*ACCEPT))+", ["possessive", "greedy"]},
        {"\\Ca*(?:b|(*ACCEPT)c)+", ["greedy", "greedy"]},
        {"\\Ca*(?:b|(?(?=c)c))+", ["greedy", "greedy"]},
        {"\\Ca*(?>b|\\z)+", ["possessive", "greedy"]},
        {"\\Ca*(?:b|\\z){2,}", ["possessive", "greedy"]},
        {"\\Ca*(?>|b){2,}", ["possessive", "greedy"]}
      ])
    end

    test "changes repeats in the assertion of a conditional" do
      assert_modes([
        {"(?(?=\\Ca*b)a*b|b)", ["possessive", "possessive"]},
        {"(?(?!a*b)\\C)", ["possessive"]}
      ])
    end

    test "changes a repeat in a repeated group when it holds for each round" do
      assert_modes([
        {"\\C(?:a*b){2}", ["greedy", "possessive"]},
        {"\\C(?:a*){2}b", ["greedy", "greedy"]}
      ])
    end

    test "applies option settings up to the end of their group" do
      assert_modes([
        {"\\Ca*A", ["possessive"]},
        {"\\Ca*A", ["greedy"], [:caseless]},
        {"(?i)\\Ca*A", ["greedy"]},
        {"\\C(?i:b)a*A", ["possessive"]},
        {"\\C\\n*.", ["greedy"]},
        {"\\C\\R*.", ["possessive"]},
        {"\\C\\R*.", ["greedy"], [:dotall]},
        {"\\C\\d*$", ["possessive"]},
        {"\\C\\h*$", ["greedy"], [:multiline]}
      ])
    end

    test "compares shorthands" do
      assert_modes([
        {"\\C\\d*\\D", ["possessive"]},
        {"\\C\\d*\\w", ["greedy"]},
        {"\\C\\W*é", ["greedy"]},
        {"\\C\\W*é", ["possessive"], [:ucp]},
        {"\\C\\S*\\s", ["possessive"], [:ucp]}
      ])
    end

    test "keeps ASCII shorthands and POSIX classes from ucp" do
      assert_modes([
        {"(?aW)\\C\\W*é", ["greedy"], [:ucp]},
        {"(?aD)\\C\\W*é", ["possessive"], [:ucp]},
        {"(?a)\\C\\W*é", ["greedy"], [:ucp]},
        {"(?a-aW)\\C\\W*é", ["possessive"], [:ucp]},
        {"(?aP)\\C[[:^alpha:]]*é", ["greedy"], [:ucp]},
        {"(?aT)\\C[[:^digit:]]*٣", ["greedy"], [:ucp]},
        {"(?aT)\\C[[:^alpha:]]*é", ["possessive"], [:ucp]}
      ])
    end

    test "compares classes" do
      assert_modes([
        {"\\C[aA-A]*\\h", ["possessive"]},
        {"\\C[é-éÉ]*\\p{So}", ["possessive"]},
        {"\\C[^é]*é", ["possessive"]},
        {"\\C[^é]*[éa]", ["greedy"]},
        {"\\C[ab]*[cd]", ["possessive"]},
        {"\\C[ab]*[bc]", ["greedy"]},
        {"\\C[ab]*\\d", ["possessive"]},
        {"\\C[^ā]*[ab]", ["greedy"]},
        {"\\C[[:^alpha:]]*é", ["greedy"]},
        {"\\C[[:^alpha:]]*é", ["possessive"], [:ucp]}
      ])
    end

    # PCRE2 has no low characters listed for [^ā], and an optional item passes
    # with that
    test "takes a negated class of high characters for an empty one when it's optional" do
      assert_modes([
        {"\\C[ab]*[^āĂ]", ["greedy"]},
        {"\\C[ab]*[^āĂ]*c", ["possessive", "greedy"]}
      ])
    end

    test "compares Unicode properties" do
      assert_modes([
        {"\\C\\p{sc=Greek}*\\p{Latin}", ["possessive"]},
        {"\\C\\P{scx:Latin}*\\p{Latn}", ["possessive"]},
        {"\\C\\p{L}*\\p{N}", ["possessive"]},
        {"\\C\\p{L}*\\p{Lu}", ["greedy"]},
        {"\\C\\P{L}*\\p{Lu}", ["possessive"]},
        {"\\C\\p{Lu}*\\p{Ll}", ["possessive"]},
        {"\\C\\p{Lu}*\\p{Ll}", ["greedy"], [:caseless]},
        {"\\C\\p{Xan}*\\p{P}", ["possessive"]},
        {"\\C\\p{Xwd}*\\p{P}", ["greedy"]},
        {"\\C\\p{Greek}*\\p{Latin}", ["possessive"]},
        {"\\C\\p{Greek}*\\p{Grek}", ["greedy"]},
        {"\\C\\p{sc=Greek}*\\P{scx=Grek}", ["possessive"]},
        {"\\C\\p{Common}*\\P{Zyyy}", ["possessive"]},
        {"\\C\\p{L&}*\\P{LC}", ["possessive"]},
        {"\\C\\p{bc=AL}*\\p{bc=L}", ["greedy"]},
        {"\\C\\p{Any}*a", ["greedy"]},
        {"\\C\\p{L}*1", ["possessive"]}
      ])
    end

    test "stops after 1000 comparisons" do
      modes = modes_of("\\C" <> String.duplicate("a*b", 1001), [])

      assert Enum.at(modes, 998) == "possessive"
      assert Enum.at(modes, 999) == "greedy"
    end

    test "counts the comparisons in every round of a repeated group" do
      for {group, last_mode} <- [
            # One comparison a round.
            {"(?:a*b){998}", "possessive"},
            {"(?:a*b){999}", "greedy"},
            {"(?:a*b){998,}", "possessive"},
            {"(?:a*b){999,}", "greedy"},
            {"(?:a*b){998,}+", "possessive"},
            {"(?:a*b){999,}+", "greedy"},
            {"(?:a*b){500,998}", "possessive"},
            {"(?:a*b){500,999}", "greedy"},
            # Up to four in each optional round, which can be the last one.
            {"(?:a*b*){0,250}", "possessive"},
            {"(?:a*b*){0,251}", "greedy"},
            # A lookaround without a max goes one round past the min.
            {"(?=a*b){998}", "possessive"},
            {"(?=a*b){999}", "greedy"},
            {"(?=a*b){997,}", "possessive"},
            {"(?=a*b){998,}", "greedy"},
            # PCRE2 ignores the repeat of a group that never matches.
            {"(?(DEFINE)a*b){999}", "possessive"},
            {"(?(VERSION>=99)a*b){999}", "possessive"},
            {"(?(VERSION>=10)a*b){999}", "greedy"},
            # PCRE2 checks a class with a fixed count too, unless it's possessive.
            {"(?:[ab]{2}c){998}", "possessive"},
            {"(?:[ab]{2}c){999}", "greedy"},
            {"(?:[ab]{2}+c){999}", "possessive"},
            # PCRE2 writes \d{1,3}+ as (?>\d\d{0,2}) and checks the second repeat.
            {"(?:\\d{1,3}+c){998}", "possessive"},
            {"(?:\\d{1,3}+c){999}", "greedy"},
            {"(?:a{1,3}+c){999}", "possessive"},
            {"(?:[ab]{1,3}+c){999}", "possessive"},
            # The same goes for a caseless character with more than two case forms.
            {"(?i:k{1,3}+c){998}", "possessive"},
            {"(?i:k{1,3}+c){999}", "greedy"},
            {"(?i:[^s]{1,3}+c){999}", "greedy"},
            {"(?i:a{1,3}+c){999}", "possessive"},
            # PCRE2 checks what follows an optional call.
            {"(?:a*(?1)?b){499}", "possessive"},
            {"(?:a*(?1)?b){500}", "greedy"},
            {"(?:a*(?1)b){998}", "possessive"},
            # PCRE2 doesn't look into a loop that can end at an (*ACCEPT).
            {"(?:a*(?:b|(*ACCEPT)c)+d){998}", "possessive"},
            {"(?:a*(?:b|(*ACCEPT)c)+d){999}", "greedy"}
          ] do
        modes = modes_of("x#{group}c|\\C[^é]*é|(y)", [])

        assert {group, List.last(modes)} == {group, last_mode}
      end
    end

    test "compares a class with a high case variant outside Unicode mode" do
      opts = [:caseless, ucp: true, unicode: false]

      assert_modes([
        {"c(?R)k|k*[[:^ascii:]]?", ["greedy", "possessive"], opts},
        {"c(?R)k|k*[^\\p{L}]?", ["possessive", "possessive"], opts},
        {"c(?R)k|k*[\\p{N}[:^ascii:]]?", ["possessive", "possessive"], opts}
      ])
    end

    test "checks a repeated extended class against a character" do
      operation = {:class_operation, "or", [parse("[a]"), parse("[b]")]}

      for {next, mode} <- [{"c", "possessive"}, {"b", "greedy"}] do
        repeat = {:quantifier, 0, 5, "greedy", operation}
        ast = {:concatenation, [parse("\\C"), repeat, parse(next)]}

        assert {:concatenation, [_any, {:quantifier, 0, 5, ^mode, ^operation}, _next]} =
                 run(ast, [], %{newline: :lf, ucp: false, unicode: true})
      end
    end
  end
end
