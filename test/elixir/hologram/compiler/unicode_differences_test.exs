defmodule Hologram.Compiler.UnicodeDifferencesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.UnicodeDifferences

  alias Hologram.Compiler.IdentifierUnicode
  alias Hologram.Compiler.RegexUnicode
  alias Hologram.Compiler.StringUnicode
  alias Hologram.Compiler.UnicodeRuns
  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.NodeRunner

  @categories %{"Lu" => {:letter, :uppercase}}

  @comparer_path Path.expand("../../../../scripts/unicode_differences/compare.mjs", __DIR__)

  @tokenizer_path Path.expand("../../../../scripts/unicode_differences/tokenize.mjs", __DIR__)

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

  # What Elixir takes the character for when it looks for the end of a word: "c" for cased, "i" for
  # ignorable, "o" for other. Only a cased one keeps the sigma before it from ending a word, and an
  # ignorable one leaves that to the next character.
  defp case_context(code_point) do
    alone = String.downcase(<<"αΣ", code_point::utf8>>, :greek)
    before_letter = String.downcase(<<"αΣ", code_point::utf8, "α">>, :greek)

    cond do
      not String.starts_with?(alone, "ας") -> "c"
      String.starts_with?(before_letter, "ας") -> "o"
      true -> "i"
    end
  end

  # The names and the runs of each group of a regex literal.
  defp regex_groups(literal) do
    for [_match, names, runs] <- Regex.scan(~r/\{names:"([^"]*)",runs:("[^"]*")\}/, literal) do
      {String.split(names, " "), runs}
    end
  end

  # The functions below make the texts tokenize.mjs describes.

  defp code_points_text(input, input, _code_point), do: ""

  defp code_points_text(code_points, _input, code_point) do
    UnicodeRuns.relative(code_points, code_point)
  end

  defp tokenizer_result_text(input, code_point) do
    case String.Tokenizer.tokenize(input) do
      {:error, {:mixed_script, code_points, {_prefix, suffix}}} ->
        "mixed_script|#{code_points_text(code_points, input, code_point)}|#{scripts_text(suffix)}"

      {:error, {name, code_points}} ->
        "#{name}|#{code_points_text(code_points, input, code_point)}|"

      {:error, name} ->
        Atom.to_string(name)

      {kind, code_points, _rest, _length, _ascii_letters?, special} ->
        "#{kind}|#{code_points_text(code_points, input, code_point)}|#{Enum.join(special, ",")}"
    end
  end

  defp scripts_text(suffix) do
    suffix
    |> List.to_string()
    |> String.split("\n")
    |> Enum.filter(&String.starts_with?(&1, "  \\u"))
    |> List.last()
    |> String.split(" ")
    |> Enum.drop(4)
    |> Enum.join(" ")
  end

  # The runs as JSON gives them, with lists in place of tuples.
  defp tokenizer_runs(ranges) do
    ranges
    |> Stream.concat()
    |> Enum.reduce([], fn code_point, runs ->
      alone = tokenizer_result_text([code_point], code_point)
      mixed = tokenizer_result_text([?a, ?α, ?1, code_point], code_point)
      text = "#{alone} #{mixed}"

      case runs do
        [[first, last, ^text] | rest] when last == code_point - 1 ->
          [[first, code_point, text] | rest]

        _runs ->
          [[code_point, code_point, text] | runs]
      end
    end)
    |> Enum.reverse()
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
        UnicodeRuns.literal([{208, 209, "ab"}, {210, 211, ""}])

      assert identifiers_literal(answers, [{208, 211}, {220, 225}]) ==
               ~s'{classes:#{classes},names:"Latin,Han with Bopomofo",' <>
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

  # The hand port of String.Unicode has its own list of the characters that some browsers don't know.
  # The characters from U+20000 up have no case, and every supported browser knows which of them are
  # ignorable.
  @tag :tmp_dir
  test "the client's String.Unicode gives the server's result for every character", %{
    tmp_dir: tmp_dir
  } do
    code_points = Enum.concat(0..0xD7FF, 0xE000..0x1FFFF)
    script_path = Path.join(tmp_dir, "run.mjs")

    File.write!(script_path, """
    import "#{BytecodeRunner.import_url("test/javascript/support/minimal_window.mjs")}";
    import Bitstring from "#{BytecodeRunner.import_url("assets/js/bitstring.mjs")}";
    import Type from "#{BytecodeRunner.import_url("assets/js/type.mjs")}";
    import port from "#{BytecodeRunner.import_url("assets/js/elixir/string/unicode.mjs")}";

    const chars = [];

    for (let codePoint = 0; codePoint <= 0x1ffff; codePoint++) {
      if (codePoint < 0xd800 || codePoint > 0xdfff) {
        chars.push(String.fromCodePoint(codePoint));
      }
    }

    const string = Type.bitstring(chars.join(" "));

    const convert = (name, mode) =>
      Bitstring.toText(port[name](string, Type.list(), Type.atom(mode))).split(" ");

    const contexts = chars.map(
      (char) => Type.atomToString(port["case_context/1"](char.codePointAt(0)))[0],
    );

    console.log(
      JSON.stringify([
        convert("downcase/3", "default"),
        convert("downcase/3", "turkic"),
        convert("upcase/3", "default"),
        convert("upcase/3", "turkic"),
        contexts,
      ]),
    );
    """)

    {output, status} =
      NodeRunner.run([script_path], tmp_dir, "converting the case of characters", 30_000)

    assert status == 0, output

    string = Enum.map_join(code_points, " ", &<<&1::utf8>>)

    different = fn function, mode, client_items ->
      server_items =
        string
        |> function.(mode)
        |> String.split(" ")

      assert length(client_items) == length(server_items)

      for {server_item, client_item} <- Enum.zip(server_items, client_items),
          server_item != client_item,
          do: {server_item, client_item}
    end

    [downcase, turkic_downcase, upcase, turkic_upcase, contexts] = Jason.decode!(output)

    # The lists are long, so a failure shows only the different items.
    assert different.(&String.downcase/2, :default, downcase) == []
    assert different.(&String.downcase/2, :turkic, turkic_downcase) == []
    assert different.(&String.upcase/2, :default, upcase) == []
    assert different.(&String.upcase/2, :turkic, turkic_upcase) == []

    # Versions before 1.20.4 have another rule for the end of a word, without case_context/1, and
    # 1.20.4 doesn't take U+055F for ignorable.
    if Version.match?(System.version(), ">= 1.20.5") do
      different_contexts =
        for {code_point, context} <- Enum.zip(code_points, contexts),
            server_context = case_context(code_point),
            server_context != context,
            do: {code_point, server_context, context}

      assert different_contexts == []
    end
  end

  # The hand port of String.trim/1 has its own list of the whitespace characters.
  @tag :tmp_dir
  test "the client's String.trim/1 trims the characters the server trims", %{tmp_dir: tmp_dir} do
    script_path = Path.join(tmp_dir, "run.mjs")

    File.write!(script_path, """
    import "#{BytecodeRunner.import_url("test/javascript/support/minimal_window.mjs")}";
    import Bitstring from "#{BytecodeRunner.import_url("assets/js/bitstring.mjs")}";
    import Type from "#{BytecodeRunner.import_url("assets/js/type.mjs")}";
    import port from "#{BytecodeRunner.import_url("assets/js/elixir/string.mjs")}";

    const trimmed = [];

    for (let codePoint = 0; codePoint <= #{@max_code_point}; codePoint++) {
      if (codePoint < 0xd800 || codePoint > 0xdfff) {
        const string = Type.bitstring(String.fromCodePoint(codePoint));

        if (Bitstring.isEmpty(port["trim/1"](string))) {
          trimmed.push(codePoint);
        }
      }
    }

    console.log(JSON.stringify(trimmed));
    """)

    {output, status} = NodeRunner.run([script_path], tmp_dir, "trimming characters", 30_000)

    assert status == 0, output

    server_trimmed =
      [0..0xD7FF, 0xE000..@max_code_point]
      |> Stream.concat()
      |> Enum.filter(&(String.trim(<<&1::utf8>>) == ""))

    assert Jason.decode!(output) == server_trimmed
  end

  describe "literals" do
    @describetag :tmp_dir

    # The list is made with several browsers' Unicode data. Here the one of this Node is checked, and
    # CI runs this file on a Node for each of them.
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

    # The test above checks the data, this one checks the port that uses it, with the browser's NFC.
    test "make the client's tokenizer give the server's result for every character", %{
      tmp_dir: tmp_dir
    } do
      input_path = Path.join(tmp_dir, "input.mjs")
      File.write!(input_path, "export default {identifiers: #{identifiers_literal()}};\n")

      {output, status} =
        NodeRunner.run([@tokenizer_path, input_path], tmp_dir, "tokenizing", 30_000)

      assert status == 0, output

      client_runs = Jason.decode!(output)
      server_runs = tokenizer_runs([0x80..0xD7FF, 0xE000..@max_code_point])

      # There are thousands of runs, so a failure shows only the different ones.
      assert %{client: client_runs -- server_runs, server: server_runs -- client_runs} ==
               %{client: [], server: []}
    end

    # Takes several seconds, and much longer on a slow CI machine.
    @tag timeout: 180_000
    test "give the server's answer to every string question for every character", %{
      tmp_dir: tmp_dir
    } do
      answers = StringUnicode.answers()
      input_path = Path.join(tmp_dir, "input.mjs")

      File.write!(input_path, """
      export default {
        answers: {strings: #{answers_json(answers)}},
        literals: {strings: #{strings_literal(string_fields())}},
      };
      """)

      {output, status} =
        NodeRunner.run([@comparer_path, input_path], tmp_dir, "comparing the answers", 120_000)

      assert {status, output} == {0, output}

      expected = Map.new(answers, fn {question, _runs} -> {Atom.to_string(question), []} end)
      assert Jason.decode!(output) == %{"strings" => expected}
    end

    test "give the server's answer about every regex property for every character", %{
      tmp_dir: tmp_dir
    } do
      names = RegexUnicode.property_names() ++ RegexUnicode.bidi_class_names()

      regex_json =
        [{0, @max_code_point}]
        |> RegexUnicode.property_sets(names)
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
    test "compares with the versions of the list" do
      list_versions = list().unicode_versions
      versions = %{otp: {99, 0}, elixir: {99, 0, 0}, regex_newer?: true}

      assert outdated_warning(versions) == outdated_warning(versions, list_versions)
    end

    test "is nil for the running server" do
      assert outdated_warning(server_versions()) == nil
    end
  end

  describe "outdated_warning/2" do
    setup do
      [
        list_versions: %{otp: {17, 1}, elixir: {18, 1}},
        versions: %{otp: {17, 1}, elixir: {18, 1, 0}, regex_newer?: false}
      ]
    end

    test "is nil for the list's versions", context do
      assert outdated_warning(context.versions, context.list_versions) == nil
    end

    test "is nil for older versions", context do
      versions = %{context.versions | otp: {16, 9}, elixir: {17, 9, 0}}

      assert outdated_warning(versions, context.list_versions) == nil
    end

    test "is nil for a newer patch version", context do
      versions = %{context.versions | elixir: {18, 1, 1}}

      assert outdated_warning(versions, context.list_versions) == nil
    end

    test "names Erlang/OTP when only its version is newer, though not newer than Elixir's one",
         context do
      versions = %{context.versions | otp: {18, 0}}

      assert outdated_warning(versions, context.list_versions) ==
               "warning: this version of Hologram supports Unicode up to 17.1 in Erlang/OTP " <>
                 "and up to 18.1 in Elixir, but Erlang/OTP has Unicode 18.0 - update Hologram, " <>
                 "or the browser may treat some characters differently than the server"
    end

    test "names Elixir when only its version is newer, though not newer than Erlang/OTP's one",
         context do
      list_versions = %{otp: {18, 1}, elixir: {17, 1}}
      versions = %{context.versions | otp: {18, 1}, elixir: {17, 2, 0}}

      assert outdated_warning(versions, list_versions) ==
               "warning: this version of Hologram supports Unicode up to 18.1 in Erlang/OTP " <>
                 "and up to 17.1 in Elixir, but Elixir has Unicode 17.2 - update Hologram, " <>
                 "or the browser may treat some characters differently than the server"
    end

    test "names the regex engine when it has newer characters", context do
      versions = %{context.versions | regex_newer?: true}

      assert outdated_warning(versions, context.list_versions) ==
               "warning: this version of Hologram supports Unicode up to 17.1 in Erlang/OTP " <>
                 "and up to 18.1 in Elixir, but the regex engine of Erlang/OTP has characters " <>
                 "from a newer version - update Hologram, " <>
                 "or the browser may treat some characters differently than the server"
    end

    test "names every newer source", context do
      versions = %{context.versions | otp: {19, 0}, elixir: {19, 0, 0}}

      assert outdated_warning(versions, context.list_versions) =~
               "but Erlang/OTP has Unicode 19.0 and Elixir has Unicode 19.0 -"
    end
  end

  describe "parse/1" do
    test "reads the entries" do
      text = """
      # A comment.

      unicode_version.otp
        17.0

      unicode_version.elixir
        18.1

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

      assert parsed.unicode_versions == %{otp: {17, 0}, elixir: {18, 1}}
      assert parsed.unassigned == [{0x0378, 0x0379}, {0x0380, 0x0380}, {0x10FFFE, 0x10FFFF}]
      assert parsed.strings.category == [{0x0295, 0x0295}]
      assert parsed.strings.compose == [{0x105D2, 0x0307}, {0x113C2, 0x113B8}]
      assert parsed.regex == [{0x00B7, 0x00B7}, {0x0300, 0x030E}]
      assert parsed.identifiers == [{0x02BC, 0x02BC}, {0x0CE6, 0x0CEF}]
    end

    test "gives missing entries no items" do
      parsed = parse("unicode_version.otp\n  17.0\nunicode_version.elixir\n  17.0\n")

      assert parsed.unassigned == []
      assert parsed.strings.category == []
      assert parsed.strings.compose == []
      assert parsed.regex == []
      assert parsed.identifiers == []
    end

    test "reads Windows line endings" do
      parsed =
        parse(
          "unicode_version.otp\r\n  17.0\r\n\r\nunicode_version.elixir\r\n  17.0\r\n\r\n" <>
            "unassigned\r\n  0378\r\n"
        )

      assert parsed.unassigned == [{0x0378, 0x0378}]
    end
  end

  describe "regex_literal/0" do
    test "is the literal of the server's answers for the listed characters" do
      unassigned = unassigned(StringUnicode.answers())

      assert regex_literal() == regex_literal(unassigned, list().regex)
    end
  end

  describe "regex_literal/3" do
    test "has only the given properties, a script in both forms" do
      unassigned = RegexUnicode.unassigned()
      literal = regex_literal(unassigned, [{?A, ?C}], ["IDSU", "Lu", "scx=Grek"])

      assert [{["Lu"], _property_runs}, {["Grek"], _script_runs}] = regex_groups(literal)
      assert literal =~ "whole:{IDSU:"
      refute literal =~ "InCB:"
      assert literal =~ ~s'unassignedProperties:""'
    end

    test "has the properties of an unassigned character that are among the given ones" do
      literal = regex_literal(RegexUnicode.unassigned(), [], ["Cn", "Lu"])

      assert literal =~ ~s'unassignedProperties:"Cn"'
    end

    test "has an empty text for the characters of the bidi classes that aren't given" do
      literal = regex_literal(RegexUnicode.unassigned(), [], ["bidiAN"])
      [_match, bidi] = Regex.run(~r/^\{bidi:("[^"]*"),/, literal)

      [{"bidiAN", set}] =
        RegexUnicode.property_sets([{0, @max_code_point}], ["bidiAN"])

      given_runs = for {first, last} <- set, do: {first, last, "AN"}

      {other_runs, next} =
        Enum.map_reduce(set, 0, fn {first, last}, next -> {{next, first - 1, ""}, last + 1} end)

      assert bidi ==
               [{next, @max_code_point, ""} | given_runs ++ other_runs]
               |> Enum.sort()
               |> UnicodeRuns.covering_literal()
    end

    test "has every property a supported browser has in groups, and the others whole" do
      literal = regex_literal(RegexUnicode.unassigned(), [])
      [{property_names, _property_runs}, {script_names, _script_runs}] = regex_groups(literal)

      names =
        property_names ++
          Enum.map(script_names, &"sc=#{&1}") ++ Enum.map(script_names, &"scx=#{&1}")

      known_names = for {name, _set} <- RegexUnicode.property_sets([]), do: name

      assert names -- known_names == []

      assert known_names -- names ==
               ~w(Gr_Link ID_Compat_Math_Continue ID_Compat_Math_Start IDSU InCB MCM PCM)

      [{"IDSU", idsu}] = RegexUnicode.property_sets([{0, @max_code_point}], ["IDSU"])
      runs = UnicodeRuns.literal(for {first, last} <- idsu, do: {first, last, ""})

      assert literal =~ ",IDSU:#{runs},"
    end

    test "has the listed characters and the indexes of the properties of each" do
      listed = [{?A, ?C}, {?a, ?a}]
      literal = regex_literal(RegexUnicode.unassigned(), listed)

      assert literal =~ ",listed:#{UnicodeRuns.literal([{?A, ?C, ""}, {?a, ?a, ""}])},"

      [{property_names, property_runs}, {script_names, script_runs}] = regex_groups(literal)

      gaps = fn code_point ->
        {gaps, _next_index} =
          property_names
          |> Enum.with_index()
          |> Enum.filter(fn {name, _index} ->
            "\\p{#{name}}"
            |> Regex.compile!("u")
            |> Regex.match?(<<code_point>>)
          end)
          |> Enum.map_reduce(0, fn {_name, index}, next_index ->
            {index - next_index, index + 1}
          end)

        UnicodeRuns.numbers(gaps)
      end

      # The runs are over the positions of the listed characters.
      assert property_runs == UnicodeRuns.covering_literal([{0, 2, gaps.(?A)}, {3, 3, gaps.(?a)}])

      latin = Enum.find_index(script_names, &(&1 == "Latn"))
      script_gaps = UnicodeRuns.numbers([latin, length(script_names) - 1])

      assert script_runs == UnicodeRuns.covering_literal([{0, 3, script_gaps}])
    end

    test "has the bidi class of every character" do
      [_match, bidi] =
        Regex.run(~r/^\{bidi:("[^"]*"),/, regex_literal(RegexUnicode.unassigned(), []))

      sets =
        RegexUnicode.property_sets([{0, @max_code_point}], RegexUnicode.bidi_class_names())

      assert length(sets) == 23

      runs = for {"bidi" <> class, set} <- sets, {first, last} <- set, do: {first, last, class}

      assert bidi ==
               runs
               |> Enum.sort()
               |> UnicodeRuns.covering_literal()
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

  describe "string_fields/0" do
    test "has the server's answers for the listed characters" do
      assert string_fields() ==
               string_fields(StringUnicode.answers(), StringUnicode.categories(), list().strings)
    end
  end

  describe "string_fields/3" do
    test "has the answers of the listed characters only, for a question answered from the browser" do
      answers =
        answers(%{category: [{0, 9, "Lu"}, {10, 19, "Ll"}, {20, @max_code_point, "Lu"}]})

      listed = %{category: [{3, 4}, {8, 12}, {30, 30}]}

      assert string_fields(answers, @categories, listed).category ==
               UnicodeRuns.literal([
                 {3, 4, "Lu"},
                 {8, 9, "Lu"},
                 {10, 12, "Ll"},
                 {30, 30, "Lu"}
               ])
    end

    test "has every answer but the default one, for a question with its whole table" do
      answers =
        answers(%{
          ccc: [{0, 9, "0"}, {10, 19, "230"}, {20, @max_code_point, "0"}],
          is_wide_cp: [{0, 31, "true"}, {32, @max_code_point, "false"}]
        })

      fields = string_fields(answers, @categories, %{})

      assert fields.ccc == UnicodeRuns.literal([{10, 19, "230"}])
      assert fields.is_wide_cp == UnicodeRuns.literal([{0, 31, "true"}])
    end

    test "leaves out the tag that the client uses without an entry" do
      compat_tag = [{0, 9, ""}, {10, 19, "compat"}, {20, 29, "noBreak"}, {30, 39, "compat"}]

      assert string_fields(answers(%{compat_tag: compat_tag}), @categories, %{}).compat_tag ==
               UnicodeRuns.literal([{20, 29, "noBreak"}])
    end

    test "has the terms of the categories, atoms or tuples, sorted by code" do
      tuples = %{"Zs" => {:separator, :space}, "Cc" => {:other, :control}}
      atoms = %{"Zs" => :zs, "Cc" => :cc}

      assert string_fields(answers(%{}), tuples, %{}).categories ==
               ~s'"Cc other control,Zs separator space"'

      assert string_fields(answers(%{}), atoms, %{}).categories == ~s'"Cc cc,Zs zs"'
    end

    test "writes code points relative to the character" do
      answers = answers(%{uppercase: [{0, 9, [0]}, {10, @max_code_point, [-2, 5]}]})

      assert string_fields(answers, @categories, %{uppercase: [{5, 11}]}).uppercase ==
               UnicodeRuns.literal([{5, 9, "0"}, {10, 11, "-2,5"}])
    end

    test "writes an empty list of code points as an empty text" do
      answers = answers(%{canonical: [{0, @max_code_point, []}]})

      assert string_fields(answers, @categories, %{canonical: [{5, 5}]}).canonical ==
               UnicodeRuns.literal([{5, 5, ""}])
    end

    test "has no runs for a question without listed characters" do
      assert string_fields(answers(%{}), @categories, %{}).category == UnicodeRuns.literal([])
    end

    test "leaves out what the server doesn't have" do
      listed = %{lowercase: [{5, 5}], compose: [{10, 11}]}
      is_wide_cp = [{0, @max_code_point, "false"}]

      assert string_fields(%{is_wide_cp: is_wide_cp}, @categories, listed) == %{
               is_wide_cp: UnicodeRuns.literal([])
             }
    end

    test "has the listed pairs, with false for one that doesn't compose, and the Hangul flags" do
      compose = %{
        pairs: [{10, 11, 12}, {20, 21, 22}],
        hangul: %{lv: true, lvt: false}
      }

      listed = %{compose: [{10, 11}, {10, 12}, {20, 21}]}

      assert string_fields(answers(%{compose: compose}), @categories, listed).compose ==
               "{p:[10,1,2,0,2,false,10,1,2],h:[true,false]}"
    end

    test "has every unassigned character, listed or not" do
      answers =
        answers(%{
          category: [{0, 9, "Lu"}, {10, 19, "Cn"}, {20, 29, "Lu"}, {30, @max_code_point, "Cn"}]
        })

      assert string_fields(answers, @categories, %{category: [{12, 14}]}).unassigned ==
               UnicodeRuns.literal([{10, 19, ""}, {30, @max_code_point, ""}])
    end
  end

  describe "strings_literal/1" do
    test "has the fields sorted by name" do
      fields = %{unassigned: ~s'"c"', uppercase: ~s'"d"', canonical: ~s'"a"', compose: "{p:[]}"}

      assert strings_literal(fields) ==
               ~s'{canonical:"a",compose:{p:[]},unassigned:"c",uppercase:"d"}'
    end

    test "has no fields when none are given" do
      assert strings_literal(%{}) == "{}"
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

  describe "used_regex_literals/1" do
    test "has PCRE2's unassigned characters and the answers for the given properties" do
      unassigned = RegexUnicode.unassigned()

      assert used_regex_literals(["Lu"]) ==
               {unassigned_literal(unassigned), regex_literal(unassigned, list().regex, ["Lu"])}
    end
  end
end
