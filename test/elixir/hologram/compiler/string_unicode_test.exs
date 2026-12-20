defmodule Hologram.Compiler.StringUnicodeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.StringUnicode

  alias Hologram.Compiler.Bytecode.UnicodeTables

  @max_code_point 0x10FFFF

  setup_all do
    [answers: answers()]
  end

  defp answer(runs, code_point) do
    Enum.find_value(runs, fn {first, last, answer} ->
      if code_point in first..last, do: answer
    end)
  end

  defp code_points(runs, code_point) do
    runs
    |> answer(code_point)
    |> Enum.map(&(code_point + &1))
  end

  defp runs_table(runs), do: %{runs: runs, out_of_range: nil}

  # The tables with the given runs of unicode_table/1 and lookup_category/1.
  defp tables(unicode_runs, category_runs) do
    %{
      {:unicode_table, 1} => runs_table(unicode_runs),
      {:lookup_category, 1} => runs_table(category_runs)
    }
  end

  describe "answers/0" do
    test "gives the answers of the server's tables", %{answers: answers} do
      assert answers == answers(UnicodeTables.tables())
    end

    test "gives sorted runs that cover every code point", %{answers: answers} do
      for {question, runs} <- answers, question != :compose do
        next_first =
          Enum.reduce(runs, 0, fn {first, last, _answer}, expected_first ->
            assert {question, first} == {question, expected_first}
            assert last >= first
            last + 1
          end)

        assert {question, next_first} == {question, @max_code_point + 1}
      end
    end

    test "ccc", %{answers: %{ccc: runs}} do
      assert answer(runs, ?a) == "0"
      assert answer(runs, 0x0301) == "230"
      assert answer(runs, 0x0323) == "220"
    end

    test "canonical", %{answers: %{canonical: runs}} do
      assert code_points(runs, ?a) == []
      assert code_points(runs, 0x00E9) == [?e, 0x0301]
      assert code_points(runs, 0x1EC7) == [?e, 0x0323, 0x0302]
      assert code_points(runs, 0xAC00) == []
      assert code_points(runs, 0xFB01) == []
    end

    test "compat", %{answers: %{compat: runs}} do
      assert code_points(runs, ?a) == []
      assert code_points(runs, 0x00E9) == []
      assert code_points(runs, 0xFB01) == [?f, ?i]
    end

    test "compat_tag", %{answers: %{compat_tag: runs}} do
      assert answer(runs, ?a) == ""
      assert answer(runs, 0x00A0) == "noBreak"
      assert answer(runs, 0xFB01) == "compat"
    end

    test "category", %{answers: %{category: runs}} do
      assert answer(runs, 0x00) == "Cc"
      assert answer(runs, ?\s) == "Zs"
      assert answer(runs, ?A) == "Lu"
      assert answer(runs, ?a) == "Ll"
      assert answer(runs, 0x00E9) == "Ll"
      assert answer(runs, 0x0301) == "Mn"
      assert answer(runs, 0x4E00) == "Lo"
      assert answer(runs, 0xD800) == "Cs"
      assert answer(runs, @max_code_point) == "Cn"
    end

    test "category is the one the server gives for every character", %{answers: %{category: runs}} do
      # :unicode_util.lookup/1 gives {Category, Subcategory} on every OTP version.
      categories =
        for {first, last, code} <- runs, code_point <- first..last, uniq: true do
          {code, :unicode_util.lookup(code_point).category}
        end

      assert Enum.sort(categories) == [
               {"Cc", {:other, :control}},
               {"Cf", {:other, :format}},
               {"Cn", {:other, :not_assigned}},
               {"Co", {:other, :private}},
               {"Cs", {:other, :surrogate}},
               {"Ll", {:letter, :lowercase}},
               {"Lm", {:letter, :modifier}},
               {"Lo", {:letter, :other}},
               {"Lt", {:letter, :titlecase}},
               {"Lu", {:letter, :uppercase}},
               {"Mc", {:mark, :spacing_combining}},
               {"Me", {:mark, :enclosing}},
               {"Mn", {:mark, :non_spacing}},
               {"Nd", {:number, :decimal}},
               {"Nl", {:number, :letter}},
               {"No", {:number, :other}},
               {"Pc", {:punctuation, :connector}},
               {"Pd", {:punctuation, :dash}},
               {"Pe", {:punctuation, :close}},
               {"Pf", {:punctuation, :final}},
               {"Pi", {:punctuation, :initial}},
               {"Po", {:punctuation, :other}},
               {"Ps", {:punctuation, :open}},
               {"Sc", {:symbol, :currency}},
               {"Sk", {:symbol, :modifier}},
               {"Sm", {:symbol, :math}},
               {"So", {:symbol, :other}},
               {"Zl", {:separator, :line}},
               {"Zp", {:separator, :paragraph}},
               {"Zs", {:separator, :space}}
             ]
    end

    test "uppercase", %{answers: %{uppercase: runs}} do
      assert code_points(runs, ?a) == [?A]
      assert code_points(runs, ?A) == [?A]
      assert code_points(runs, 0x00DF) == [?S, ?S]
      assert code_points(runs, 0x01C6) == [0x01C4]
    end

    test "lowercase", %{answers: %{lowercase: runs}} do
      assert code_points(runs, ?A) == [?a]
      assert code_points(runs, ?a) == [?a]
      assert code_points(runs, 0x0130) == [?i, 0x0307]
    end

    test "titlecase", %{answers: %{titlecase: runs}} do
      assert code_points(runs, ?a) == [?A]
      assert code_points(runs, 0x00DF) == [?S, ?s]
      assert code_points(runs, 0x01C6) == [0x01C5]
    end

    test "casefold", %{answers: %{casefold: runs}} do
      assert code_points(runs, ?A) == [?a]
      assert code_points(runs, 0x00DF) == [?s, ?s]
      assert code_points(runs, 0x03C2) == [0x03C3]
    end

    test "is_control", %{answers: %{is_control: runs}} do
      assert answer(runs, 0x00AD) == "true"
      assert answer(runs, ?a) == "false"
    end

    test "is_ext_pict", %{answers: %{is_ext_pict: runs}} do
      assert answer(runs, 0x1F600) == "true"
      assert answer(runs, ?a) == "false"
    end

    test "is_extend", %{answers: %{is_extend: runs}} do
      assert answer(runs, 0x0301) == "true"
      assert answer(runs, 0x200D) == "zwj"
      assert answer(runs, ?a) == "false"
    end

    test "is_indic_consonant", %{answers: %{is_indic_consonant: runs}} do
      assert answer(runs, 0x0995) == "true"
      assert answer(runs, ?a) == "false"
    end

    test "is_spacing_mark, when the server's OTP has it", %{answers: answers} do
      has_lookup? = Map.has_key?(UnicodeTables.tables(), {:is_spacing_mark, 1})
      assert Map.has_key?(answers, :is_spacing_mark) == has_lookup?

      if has_lookup? do
        assert answer(answers.is_spacing_mark, 0x0E33) == "true"
        assert answer(answers.is_spacing_mark, ?a) == "false"
      end
    end

    test "is_wide_cp", %{answers: %{is_wide_cp: runs}} do
      assert answer(runs, 0x1F600) == "true"
      assert answer(runs, ?a) == "false"
    end

    test "compose", %{answers: %{compose: compose}} do
      # Only an OTP whose compose_pair/2 composes Hangul, which patch releases of OTP 28 and 29
      # brought, keeps a syllable whole after a prepended mark like U+0600.
      hangul? = :unicode.characters_to_nfc_list([0x0600, 0xAC00]) == [0x0600, 0xAC00]

      assert {?e, 0x0301, 0x00E9} in compose.pairs
      assert compose.hangul == %{lv: hangul?, lvt: hangul?}
      assert map_size(compose) == 2
    end
  end

  describe "answers/1" do
    test "leaves out the questions whose lookups are missing" do
      tables = %{{:is_control, 1} => runs_table([{0, true}, {32, false}])}

      assert answers(tables) == %{
               is_control: [{0, 31, "true"}, {32, @max_code_point, "false"}]
             }
    end

    test "leaves out only the category when its lookup is missing" do
      tables = %{{:unicode_table, 1} => runs_table([{0, {0, [], [], :ll}}])}

      assert answers(tables) == %{
               canonical: [{0, @max_code_point, []}],
               ccc: [{0, @max_code_point, "0"}],
               compat: [{0, @max_code_point, []}],
               compat_tag: [{0, @max_code_point, ""}]
             }
    end

    test "takes title and fold from upper and lower when the case table has only those" do
      mappings = {{:relative, -32}, {:relative, 0}}
      answers = answers(%{{:case_table, 1} => runs_table([{0, mappings}])})

      assert answers.uppercase == [{0, @max_code_point, [-32]}]
      assert answers.lowercase == [{0, @max_code_point, [0]}]
      assert answers.titlecase == [{0, @max_code_point, [-32]}]
      assert answers.casefold == [{0, @max_code_point, [0]}]
    end

    test "reads both spellings of a category" do
      unicode_runs = fn category -> [{0, {0, [], [], category}}] end

      for {tuple, atom, code} <- [
            {{:letter, :uppercase}, :lu, "Lu"},
            {{:mark, :non_spacing}, :mn, "Mn"},
            {{:other, :not_assigned}, :cn, "Cn"}
          ],
          category <- [tuple, atom] do
        expected = [{0, @max_code_point, code}]

        assert answers(tables(unicode_runs.(category), [{0, :cc}])).category == expected

        assert answers(tables(unicode_runs.(:lookup_category), [{0, category}])).category ==
                 expected
      end
    end

    test "takes a category from the lookup only where the character table leaves it to it" do
      unicode_runs = [
        {0, {0, [], [], :lookup_category}},
        {10, {0, [], [], :lu}},
        {20, {0, [], [], :lookup_category}},
        {30, {0, [], [], :ll}}
      ]

      category_runs = [{0, :cc}, {5, :zs}, {12, :po}, {15, :ll}, {25, :lu}]

      assert answers(tables(unicode_runs, category_runs)).category == [
               {0, 4, "Cc"},
               {5, 9, "Zs"},
               {10, 19, "Lu"},
               {20, 24, "Ll"},
               {25, 29, "Lu"},
               {30, @max_code_point, "Ll"}
             ]
    end

    test "raises on an unknown category" do
      assert_error ArgumentError, "unknown character category: :xx", fn ->
        answers(tables([{0, {0, [], [], :xx}}], [{0, :cc}]))
      end
    end

    test "raises when a decomposition gives a character another combining class" do
      mark_runs = fn canonical, compat ->
        [
          {0, {0, [], [], :ll}},
          {100, {0, canonical, compat, :ll}},
          {101, {230, [], [], :mn}},
          {102, {0, [], [], :ll}}
        ]
      end

      wrong = [{0, {:relative, -50}}, {220, {:relative, 1}}]

      expected_msg =
        "the decomposition of 100 gives 101 the combining class 220, but its own is 230"

      for {canonical, compat} <- [{wrong, []}, {[], {:compat, wrong}}] do
        assert_error ArgumentError, expected_msg, fn ->
          answers(tables(mark_runs.(canonical, compat), [{0, :cc}]))
        end
      end
    end
  end

  describe "categories/0" do
    test "gives the term the server uses for each category" do
      # OTP 29 spells a category as a tuple, OTP 28 as the lowercase code.
      {uppercase, not_assigned} =
        if :erlang.system_info(:otp_release) == ~c"28",
          do: {:lu, :cn},
          else: {{:letter, :uppercase}, {:other, :not_assigned}}

      categories = categories()

      assert categories == categories(UnicodeTables.tables())
      assert categories["Lu"] == uppercase
      assert categories["Cn"] == not_assigned
      assert map_size(categories) == 30
    end
  end

  describe "categories/1" do
    test "takes the terms of both tables, in both spellings" do
      unicode_runs = fn term ->
        [{0, {0, [], [], term}}, {10, {0, [], [], :lookup_category}}, {20, {0, [], [], term}}]
      end

      assert categories(tables(unicode_runs.(:lu), [{0, :cc}, {5, :lu}])) == %{
               "Cc" => :cc,
               "Lu" => :lu
             }

      uppercase = {:letter, :uppercase}

      assert categories(tables(unicode_runs.(uppercase), [{0, {:other, :control}}])) == %{
               "Cc" => {:other, :control},
               "Lu" => uppercase
             }
    end

    test "gives no terms without the tables" do
      assert categories(%{}) == %{}
    end

    test "raises when a category has two terms" do
      tables = tables([{0, {0, [], [], :lu}}], [{0, {:letter, :uppercase}}])

      assert_error ArgumentError,
                   "the category Lu has two terms: :lu and {:letter, :uppercase}",
                   fn -> categories(tables) end
    end
  end
end
