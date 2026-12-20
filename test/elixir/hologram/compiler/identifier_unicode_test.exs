defmodule Hologram.Compiler.IdentifierUnicodeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.IdentifierUnicode

  setup_all do
    [answers: answers()]
  end

  # The class and the scripts of the character, or nil when it's in no run.
  defp answer(%{runs: runs}, code_point) do
    Enum.find_value(runs, fn {first, last, class, scripts} ->
      if code_point in first..last, do: {class, scripts}
    end)
  end

  # The result for a character after the mixed prefix, whose error names the given scripts.
  defp mixed_script(code_point, scripts) do
    suffix = "\n\n  \\u0061 a {Latin}\n  \\u00E9 #{<<code_point::utf8>>} {#{scripts}}\n\nMore.\n"

    {:error, {:mixed_script, [?a, ?α, ?1, code_point], {~c"", String.to_charlist(suffix)}}}
  end

  # A tokenizer that gives String.Tokenizer's result, but the given ones for the given characters,
  # and takes no other character.
  defp tokenizer(results) do
    fn characters ->
      code_point = List.last(characters)

      cond do
        Map.has_key?(results, characters) -> results[characters]
        Map.has_key?(results, [code_point]) -> String.Tokenizer.tokenize(characters)
        Map.has_key?(results, [?a, ?α, ?1, code_point]) -> String.Tokenizer.tokenize(characters)
        true -> {:error, {:unexpected_token, characters}}
      end
    end
  end

  describe "answers/0" do
    test "gives the answers of String.Tokenizer", %{answers: answers} do
      assert answers == answers(&String.Tokenizer.tokenize/1)
    end

    test "has sorted runs that differ from the ones they touch", %{answers: %{runs: runs}} do
      Enum.reduce(runs, {0, 0, nil, nil}, fn {first, last, class, scripts} = run,
                                             {_first, previous_last, previous_class,
                                              previous_scripts} ->
        assert first > previous_last
        assert last >= first

        if first == previous_last + 1 do
          refute {class, scripts} == {previous_class, previous_scripts}
        end

        run
      end)
    end

    # The client builds the server's scripts bitmap from the places of the names (see scriptMask() in
    # assets/js/erts/unicode/identifier_unicode.mjs). The server shows it in the arguments of the error
    # for an improper list. The underscore goes with every script, so the bitmap is the character's own.
    test "has the names in the order of the server's script bits", %{answers: answers} do
      for {first, _last, _class, scripts} <- answers.runs do
        mask =
          try do
            String.Tokenizer.tokenize([?_, first | 0])
          rescue
            FunctionClauseError ->
              [{String.Tokenizer, :continue, args, _location} | _rest] = __STACKTRACE__
              Enum.at(args, 4)
          end

        expected_mask =
          (scripts || answers.names)
          |> Enum.map(fn name -> Enum.find_index(answers.names, &(&1 == name)) end)
          |> Enum.sum_by(&Integer.pow(2, &1))

        assert {first, mask} == {first, expected_mask}
      end
    end

    test "gives a character that starts an identifier", %{answers: answers} do
      assert answer(answers, 0x00E9) == {:start, ["Latin"]}
      assert answer(answers, 0x088F) == {:start, ["Arabic"]}
    end

    test "gives a character that starts an atom only", %{answers: answers} do
      assert answer(answers, 0x03A9) == {:atom, ["Greek"]}
    end

    test "gives a character that can't start an identifier", %{answers: answers} do
      assert {:continue, ["Latin", "Cherokee" | _rest]} = answer(answers, 0x0301)
    end

    test "gives the writing systems that mix several scripts", %{answers: answers} do
      assert answer(answers, 0x4E00) ==
               {:start, ["Han", "Han with Bopomofo", "Japanese", "Korean"]}
    end

    test "gives nil for the scripts of a character that goes with every script", context do
      assert answer(context.answers, 0x03BC) == {:start, nil}
    end

    test "gives the scripts of a character above U+FFFF", %{answers: answers} do
      assert answer(answers, 0x11301) == {:continue, ["Grantha", "Tamil"]}
    end

    test "leaves out characters an identifier can't have", %{answers: answers} do
      assert answer(answers, 0x0378) == nil
      assert answer(answers, 0x2126) == nil
      assert answer(answers, 0x1F600) == nil
    end

    test "leaves out the characters below U+0080", %{answers: %{runs: runs}} do
      assert [{first, _last, _class, _scripts} | _rest] = runs
      assert first >= 0x80
    end

    test "has the micro sign as a normalization only", %{answers: answers} do
      assert answers.normalizations == [{0x00B5, 0x03BC}]
      assert answer(answers, 0x00B5) == nil
    end

    test "has the name of every script, Latin first", %{answers: %{names: names, runs: runs}} do
      run_names =
        runs
        |> Enum.flat_map(fn {_first, _last, _class, scripts} -> scripts || [] end)
        |> Enum.uniq()

      assert ["Latin", "Arabic", "Armenian" | _rest] = names
      assert Enum.sort(names) == Enum.sort(run_names)
    end
  end

  describe "answers/1" do
    test "joins neighbours with the same class and scripts" do
      tokenize =
        tokenizer(%{
          [0x00E9] => {:identifier, [0x00E9], [], 1, false, []},
          [0x00EA] => {:identifier, [0x00EA], [], 1, false, []},
          [0x00EB] => {:atom, [0x00EB], [], 1, false, []},
          [0x00ED] => {:atom, [0x00ED], [], 1, false, []}
        })

      assert answers(tokenize) == %{
               runs: [
                 {0x00E9, 0x00EA, :start, ["Latin"]},
                 {0x00EB, 0x00EB, :atom, ["Latin"]},
                 {0x00ED, 0x00ED, :atom, ["Latin"]}
               ],
               normalizations: [],
               names: ["Latin"]
             }
    end

    test "raises for an unexpected result after the prefix" do
      tokenize = tokenizer(%{[?a, ?α, ?1, 0x00E9] => {:error, :other}})

      assert_error ArgumentError,
                   "unexpected String.Tokenizer result for the character 233: {:error, :other}",
                   fn -> answers(tokenize) end
    end

    test "raises for an unexpected result of the character on its own" do
      tokenize = tokenizer(%{[0x00E9] => {:alias, [0x00E9], [], 1, false, []}})

      assert_error ArgumentError,
                   "unexpected String.Tokenizer result for the character 233: " <>
                     "{:alias, [233], [], 1, false, []}",
                   fn -> answers(tokenize) end
    end

    test "raises for an error text without the character's line" do
      result = {:error, {:mixed_script, [?a, ?α, ?1, 0x00E9], {~c"", ~c"other"}}}
      tokenize = tokenizer(%{[?a, ?α, ?1, 0x00E9] => result})

      assert_error ArgumentError,
                   ~s'unexpected String.Tokenizer result for the character 233: ~c"other"',
                   fn -> answers(tokenize) end
    end

    test "raises for scripts in another order" do
      tokenize =
        tokenizer(%{[?a, ?α, ?1, 0x00E9] => mixed_script(0x00E9, "Greek,Latin")})

      assert_error ArgumentError,
                   "unexpected String.Tokenizer result for the character 233: " <>
                     ~s'["Greek", "Latin"]',
                   fn -> answers(tokenize) end
    end
  end
end
