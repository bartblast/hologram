defmodule Hologram.Compiler.UnicodeDifferencesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.UnicodeDifferences

  alias Hologram.Compiler.IdentifierUnicode
  alias Hologram.Compiler.RegexUnicode
  alias Hologram.Compiler.StringUnicode
  alias Hologram.Compiler.UnicodeRuns
  alias Hologram.Test.NodeRunner

  @comparer_path Path.expand("../../../../scripts/unicode_differences/compare.mjs", __DIR__)

  @max_code_point 0x10FFFF

  @no_hangul %{lv: false, lvt: false}

  # Answers with every character assigned and nothing composing, changed by the given ones.
  defp answers(changes) do
    Map.merge(
      %{
        category: [{0, @max_code_point, "Lu"}],
        compose: %{pairs: [], hangul: @no_hangul}
      },
      changes
    )
  end

  defp answers_json(answers) do
    runs = fn runs -> Enum.map(runs, &Tuple.to_list/1) end

    answers
    |> Map.new(fn
      {:compose, compose} -> {:compose, %{compose | pairs: runs.(compose.pairs)}}
      {question, question_runs} -> {question, runs.(question_runs)}
    end)
    |> Jason.encode!()
  end

  describe "identifiers_literal/0" do
    test "is the literal of the server's answers for the listed characters" do
      assert identifiers_literal() ==
               identifiers_literal(IdentifierUnicode.answers(), list().identifiers)
    end
  end

  describe "identifiers_literal/2" do
    test "has every class, and the scripts of the listed characters only" do
      answers = %{
        runs: [
          {200, 209, :start, ["Latin", "Han with Bopomofo"]},
          {210, 219, :atom, nil},
          {230, 239, :continue, ["Latin"]}
        ],
        normalizations: [{181, 956}, {182, 957}],
        names: ["Latin", "Han with Bopomofo"]
      }

      classes =
        UnicodeRuns.literal([{200, 209, "start"}, {210, 219, "atom"}, {230, 239, "continue"}])

      scripts =
        UnicodeRuns.literal([{208, 209, "Latin,Han with Bopomofo"}, {210, 211, ""}])

      assert identifiers_literal(answers, [{208, 211}, {220, 225}]) ==
               ~s'{classes:#{classes},names:["Latin","Han with Bopomofo"],' <>
                 "normalizations:[[181,956],[182,957]],scripts:#{scripts}}"
    end
  end

  describe "list/0" do
    test "has sorted ranges that don't touch" do
      %{unassigned: unassigned, strings: strings, regex: regex, identifiers: identifiers} = list()

      question_ranges =
        strings
        |> Map.delete(:compose)
        |> Map.values()

      for ranges <- [unassigned, regex, identifiers | question_ranges] do
        assert ranges != []

        Enum.reduce(ranges, -2, fn {first, last}, previous_last ->
          assert first > previous_last + 1
          assert last >= first
          last
        end)
      end
    end

    test "lists no character as unassigned that the server has" do
      server_unassigned =
        for {first, last} <- unassigned(StringUnicode.answers()),
            code_point <- first..last,
            into: MapSet.new(),
            do: code_point

      for {first, last} <- list().unassigned, code_point <- first..last do
        assert MapSet.member?(server_unassigned, code_point)
      end
    end
  end

  describe "literals" do
    @describetag :tmp_dir

    # The list is made with several browsers' Unicode data. Here the one of this Node is checked.
    # Node's timeout is below ExUnit's own one, so that a Node that hangs gets killed.
    test "give the server's answer to every identifier question for every character", %{
      tmp_dir: tmp_dir
    } do
      %{runs: runs, normalizations: normalizations} = IdentifierUnicode.answers()

      identifiers_json =
        Jason.encode!(%{
          runs: Enum.map(runs, &Tuple.to_list/1),
          normalizations: Enum.map(normalizations, &Tuple.to_list/1)
        })

      input_path = Path.join(tmp_dir, "input.mjs")

      File.write!(input_path, """
      export default {
        answers: {identifiers: #{identifiers_json}},
        literals: {identifiers: #{identifiers_literal()}},
      };
      """)

      {output, status} =
        NodeRunner.run([@comparer_path, input_path], tmp_dir, "comparing the answers", 30_000)

      assert {status, output} == {0, output}

      assert Jason.decode!(output) == %{
               "identifiers" => %{"classes" => [], "normalizations" => [], "scripts" => []}
             }
    end

    test "give the server's answer to every string question for every character", %{
      tmp_dir: tmp_dir
    } do
      answers = StringUnicode.answers()
      input_path = Path.join(tmp_dir, "input.mjs")

      File.write!(input_path, """
      export default {
        answers: {strings: #{answers_json(answers)}},
        literals: {unassigned: #{unassigned_literal()}, strings: #{strings_literal()}},
      };
      """)

      {output, status} =
        NodeRunner.run([@comparer_path, input_path], tmp_dir, "comparing the answers", 30_000)

      assert {status, output} == {0, output}

      expected = Map.new(answers, fn {question, _runs} -> {Atom.to_string(question), []} end)
      assert Jason.decode!(output) == %{"strings" => expected}
    end

    test "give the server's answer about every regex property for every character", %{
      tmp_dir: tmp_dir
    } do
      regex_json =
        [{0, @max_code_point}]
        |> RegexUnicode.property_sets()
        |> Map.new(fn {name, set} -> {name, Enum.map(set, &Tuple.to_list/1)} end)
        |> Jason.encode!()

      input_path = Path.join(tmp_dir, "input.mjs")

      File.write!(input_path, """
      export default {
        answers: {regex: #{regex_json}},
        literals: {regex: #{regex_literal()}, unassigned: #{unassigned_literal()}},
      };
      """)

      {output, status} =
        NodeRunner.run([@comparer_path, input_path], tmp_dir, "comparing the answers", 30_000)

      assert {status, output} == {0, output}
      assert Jason.decode!(output) == %{"regex" => %{}}
    end
  end

  describe "outdated_warning/1" do
    setup do
      {major, minor} = list().unicode_version

      versions = %{
        otp: {major, minor},
        elixir: {major, minor, 0},
        regex_newer?: false
      }

      [list_version: "#{major}.#{minor}", major: major, minor: minor, versions: versions]
    end

    test "is nil for the list's version", %{versions: versions} do
      assert outdated_warning(versions) == nil
    end

    test "is nil for older versions", %{major: major, versions: versions} do
      assert outdated_warning(%{versions | otp: {major - 1, 9}, elixir: {major - 1, 9, 0}}) == nil
    end

    test "is nil for a newer patch version", %{major: major, minor: minor, versions: versions} do
      assert outdated_warning(%{versions | elixir: {major, minor, 1}}) == nil
    end

    test "names Erlang/OTP when its version is newer", context do
      %{list_version: list_version, major: major, versions: versions} = context

      assert outdated_warning(%{versions | otp: {major + 1, 0}}) ==
               "warning: this version of Hologram supports Unicode up to #{list_version}, " <>
                 "but Erlang/OTP has Unicode #{major + 1}.0 - update Hologram, " <>
                 "or the browser may treat some characters differently than the server"
    end

    test "names Elixir when its version is newer", context do
      %{list_version: list_version, major: major, minor: minor, versions: versions} = context

      assert outdated_warning(%{versions | elixir: {major, minor + 1, 0}}) ==
               "warning: this version of Hologram supports Unicode up to #{list_version}, " <>
                 "but Elixir has Unicode #{major}.#{minor + 1} - update Hologram, " <>
                 "or the browser may treat some characters differently than the server"
    end

    test "names the regex engine when it has newer characters", context do
      %{list_version: list_version, versions: versions} = context

      assert outdated_warning(%{versions | regex_newer?: true}) ==
               "warning: this version of Hologram supports Unicode up to #{list_version}, " <>
                 "but the regex engine of Erlang/OTP has characters from a newer version " <>
                 "- update Hologram, " <>
                 "or the browser may treat some characters differently than the server"
    end

    test "names every newer source", %{major: major, versions: versions} do
      warning = outdated_warning(%{versions | otp: {major + 1, 0}, elixir: {major + 1, 0, 0}})

      assert warning =~
               "but Erlang/OTP has Unicode #{major + 1}.0 and Elixir has Unicode #{major + 1}.0 -"
    end

    test "is nil for the running server" do
      assert outdated_warning(server_versions()) == nil
    end
  end

  describe "parse/1" do
    test "reads the entries" do
      text = """
      # A comment.

      unicode_version
        17.0

      unassigned
        0378-0379 0380
        10FFFE-10FFFF

      strings.category
        0295

      strings.compose
        105D2+0307 113C2+113B8

      regex
        00B7 0300-030E

      identifiers
        02BC 0CE6-0CEF
      """

      parsed = parse(text)

      assert parsed.unicode_version == {17, 0}
      assert parsed.unassigned == [{0x0378, 0x0379}, {0x0380, 0x0380}, {0x10FFFE, 0x10FFFF}]
      assert parsed.strings.category == [{0x0295, 0x0295}]
      assert parsed.strings.compose == [{0x105D2, 0x0307}, {0x113C2, 0x113B8}]
      assert parsed.regex == [{0x00B7, 0x00B7}, {0x0300, 0x030E}]
      assert parsed.identifiers == [{0x02BC, 0x02BC}, {0x0CE6, 0x0CEF}]
    end

    test "gives missing entries no items" do
      parsed = parse("unicode_version\n  17.0\n")

      assert parsed.unassigned == []
      assert parsed.strings.category == []
      assert parsed.strings.compose == []
      assert parsed.regex == []
      assert parsed.identifiers == []
    end

    test "reads Windows line endings" do
      assert parse("unicode_version\r\n  17.0\r\n\r\nunassigned\r\n  0378\r\n").unassigned ==
               [{0x0378, 0x0378}]
    end
  end

  describe "regex_literal/0" do
    test "is the literal of the server's answers for the listed characters" do
      unassigned = unassigned(StringUnicode.answers())

      assert regex_literal() == regex_literal(unassigned, list().regex)
    end
  end

  describe "regex_literal/2" do
    test "has every property a supported browser has in names, and the others whole" do
      literal = regex_literal(RegexUnicode.unassigned(), [])

      [_match, names_text] = Regex.run(~r/^\{names:"([^"]*)",/, literal)
      names = String.split(names_text, " ")

      known_names = for {name, _set} <- RegexUnicode.property_sets([]), do: name

      assert known_names -- names ==
               ~w(Gr_Link ID_Compat_Math_Continue ID_Compat_Math_Start IDSU InCB MCM PCM)

      [{"IDSU", idsu}] = RegexUnicode.property_sets([{0, @max_code_point}], ["IDSU"])
      runs = UnicodeRuns.literal(for {first, last} <- idsu, do: {first, last, ""})

      assert literal =~ ",IDSU:#{runs},"
    end

    test "has the indexes of the properties of each listed character" do
      listed = [{?A, ?C}, {?a, ?a}]
      literal = regex_literal(RegexUnicode.unassigned(), listed)

      [_match, names_text] = Regex.run(~r/^\{names:"([^"]*)",/, literal)
      names = String.split(names_text, " ")

      indexes = fn code_point ->
        names
        |> Enum.with_index()
        |> Enum.filter(fn {name, _index} ->
          "\\p{#{name}}"
          |> Regex.compile!("u")
          |> Regex.match?(<<code_point>>)
        end)
        |> Enum.map_join(",", fn {_name, index} -> index end)
      end

      runs = UnicodeRuns.literal([{?A, ?C, indexes.(?A)}, {?a, ?a, indexes.(?a)}])

      assert literal =~ ",runs:#{runs},"
    end

    test "has the properties of an unassigned character that isn't listed" do
      unassigned = RegexUnicode.unassigned()
      properties = ~s'unassignedProperties:"Any C Cn sc=Zzzz scx=Zzzz"'

      assert regex_literal(unassigned, []) =~ properties

      # U+2065 is the first unassigned character that isn't listed, and it's also Default_Ignorable.
      assert regex_literal(unassigned, [{0, 0x2064}]) =~
               ~s'unassignedProperties:"Any C Cn sc=Zzzz scx=Zzzz DI"'
    end

    test "has the unassigned characters missing from the unassigned literal" do
      [{first, last} | rest] = RegexUnicode.unassigned()

      assert regex_literal(rest, []) =~
               ",unassigned:#{UnicodeRuns.literal([{first, last, ""}])}}"
    end

    test "has no unassigned characters of its own when the unassigned literal has them all" do
      refute regex_literal(RegexUnicode.unassigned(), []) =~ ",unassigned:"
    end
  end

  describe "server_versions/0" do
    test "has the versions of the running server" do
      assert server_versions() == %{
               otp: :unicode_util.spec_version(),
               elixir: String.Unicode.version(),
               regex_newer?: false
             }
    end
  end

  describe "server_versions/1" do
    test "tells that the regex engine has a character that's unassigned in the list" do
      # U+0378 and U+0379 are unassigned in PCRE2, U+037A isn't.
      refute server_versions([{0x0378, 0x0379}]).regex_newer?
      assert server_versions([{0x0378, 0x037A}]).regex_newer?
    end

    test "checks the characters up to plane 3 only" do
      # U+E0001 is assigned.
      refute server_versions([{0x3FFFF, 0xE0001}]).regex_newer?
      refute server_versions([{0xE0001, 0xE0001}]).regex_newer?
    end
  end

  describe "strings_literal/0" do
    test "is the literal of the server's answers for the listed characters" do
      answers = StringUnicode.answers()

      assert strings_literal() ==
               strings_literal(answers, unassigned(answers), list().strings)
    end
  end

  describe "strings_literal/3" do
    test "has the answers of the listed characters only, for a question browsers answer" do
      answers =
        answers(%{is_control: [{0, 9, "true"}, {10, 19, "false"}, {20, @max_code_point, "true"}]})

      listed = %{is_control: [{3, 4}, {8, 12}, {30, 30}]}

      runs =
        UnicodeRuns.literal([
          {3, 4, "true"},
          {8, 9, "true"},
          {10, 12, "false"},
          {30, 30, "true"}
        ])

      assert strings_literal(answers, [], listed) =~ ",is_control:#{runs}}"
    end

    test "has every answer but the default one, for a question no browser answers" do
      answers = answers(%{ccc: [{0, 9, "0"}, {10, 19, "230"}, {20, @max_code_point, "0"}]})
      runs = UnicodeRuns.literal([{10, 19, "230"}])

      assert strings_literal(answers, [], %{}) =~ ",ccc:#{runs}"
    end

    test "writes code points relative to the character" do
      answers = answers(%{uppercase: [{0, 9, [0]}, {10, @max_code_point, [-2, 5]}]})

      runs = UnicodeRuns.literal([{5, 9, "@0"}, {10, 11, "@-2,@5"}])

      assert strings_literal(answers, [], %{uppercase: [{5, 11}]}) =~ ",uppercase:#{runs}}"
    end

    test "writes an empty list of code points as an empty text" do
      answers = answers(%{canonical: [{0, @max_code_point, []}]})
      runs = UnicodeRuns.literal([{5, 5, ""}])

      assert strings_literal(answers, [], %{canonical: [{5, 5}]}) =~ ",canonical:#{runs},"
    end

    test "leaves out a question the server doesn't have" do
      refute strings_literal(answers(%{}), [], %{is_spacing_mark: [{5, 5}]}) =~ "is_spacing_mark"
    end

    test "has the listed pairs, with false for one that doesn't compose, and the Hangul flags" do
      compose = %{
        pairs: [{10, 11, 12}, {20, 21, 22}],
        hangul: %{lv: true, lvt: false}
      }

      literal =
        strings_literal(answers(%{compose: compose}), [], %{compose: [{10, 11}, {10, 12}]})

      assert String.starts_with?(literal, "{compose:{p:[10,11,12,10,12,false],h:[true,false]},")
    end

    test "has the unassigned characters missing from the unassigned literal" do
      answers =
        answers(%{
          category: [{0, 9, "Lu"}, {10, 19, "Cn"}, {20, 29, "Lu"}, {30, @max_code_point, "Cn"}]
        })

      runs = UnicodeRuns.literal([{10, 11, ""}, {15, 19, ""}, {101, @max_code_point, ""}])

      assert strings_literal(answers, [{12, 14}, {30, 100}], %{}) =~ ",unassigned:#{runs}}"
    end

    test "has no unassigned characters of its own when the unassigned literal has them all" do
      answers = answers(%{category: [{0, 9, "Lu"}, {10, @max_code_point, "Cn"}]})

      refute strings_literal(answers, [{10, @max_code_point}], %{}) =~ "unassigned"
    end
  end

  describe "unassigned/1" do
    test "has the characters unassigned both in the given answers and in PCRE2" do
      # U+0378 and U+0379 are unassigned in PCRE2, U+0377 and U+037A aren't.
      answers = answers(%{category: [{0, 0x0376, "Lu"}, {0x0377, 0x0378, "Cn"}]})

      assert unassigned(answers) == [{0x0378, 0x0378}]
    end
  end

  describe "unassigned_literal/0" do
    test "is the literal of the server's unassigned characters" do
      assert unassigned_literal() == unassigned_literal(unassigned(StringUnicode.answers()))
    end
  end

  describe "unassigned_literal/1" do
    test "has the ranges as runs" do
      assert unassigned_literal([{10, 19}, {30, 30}]) ==
               UnicodeRuns.literal([{10, 19, ""}, {30, 30, ""}])
    end
  end
end
