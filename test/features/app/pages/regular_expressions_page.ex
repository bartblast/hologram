defmodule HologramFeatureTests.RegularExpressionsPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Kernel, except: [inspect: 1]

  route "/regular-expressions"

  layout HologramFeatureTests.Components.DefaultLayout

  state :initial_regex, :any
  state :result, :any
  state :server_pcre2_release, :string

  def init(_params, component, _server) do
    component
    |> put_state(:initial_regex, ~r/i+j/)
    |> put_state(:result, nil)
    |> put_state(:server_pcre2_release, server_pcre2_release())
  end

  def template do
    ~HOLO"""
    <p>
      <button id="backtracking verbs" $click="backtracking verbs"> backtracking verbs </button>
      <button id="character classes" $click="character classes"> character classes </button>
      <button id="client run options" $click="client run options"> client run options </button>
      <button id="client-sent regex" $click="client-sent regex"> client-sent regex </button>
      <button id="conditions and group names" $click="conditions and group names"> conditions and group names </button>
      <button id="dynamic compilation" $click="dynamic compilation"> dynamic compilation </button>
      <button id="empty matches inside a character" $click="empty matches inside a character"> empty matches inside a character </button>
      <button id="escapes and group references" $click="escapes and group references"> escapes and group references </button>
      <button id="extended character classes" $click="extended character classes"> extended character classes </button>
      <button id="import of another version" $click="import of another version"> import of another version </button>
      <button id="initial state regex" $click="initial state regex"> initial state regex </button>
      <button id="inline case changes" $click="inline case changes"> inline case changes </button>
      <button id="long texts" $click="long texts"> long texts </button>
      <button id="lookbehind with an offset" $click="lookbehind with an offset"> lookbehind with an offset </button>
      <button id="match limit" $click="match limit"> match limit </button>
      <button id="match operator" $click="match operator"> match operator </button>
      <button id="named captures" $click="named captures"> named captures </button>
      <button id="nested groups far over limit" $click="nested groups far over limit"> nested groups far over limit </button>
      <button id="nested groups just over limit" $click="nested groups just over limit"> nested groups just over limit </button>
      <button id="option scope and quantifier mode" $click="option scope and quantifier mode"> option scope and quantifier mode </button>
      <button id="pcre2 version" $click="pcre2 version"> pcre2 version </button>
      <button id="regex match?" $click="regex match?"> regex match? </button>
      <button id="regex replace" $click="regex replace"> regex replace </button>
      <button id="regex run" $click="regex run"> regex run </button>
      <button id="regex scan" $click="regex scan"> regex scan </button>
      <button id="regex split" $click="regex split"> regex split </button>
      <button id="repeated groups and lookarounds" $click="repeated groups and lookarounds"> repeated groups and lookarounds </button>
      <button id="server-sent regex" $click={command: :"server-sent regex"}> server-sent regex </button>
      <button id="unicode property escape" $click="unicode property escape"> unicode property escape </button>
      <button id="unicode property in a fixed regex" $click="unicode property in a fixed regex"> unicode property in a fixed regex </button>
      <button id="unicode property in a regex from a string" $click="unicode property in a regex from a string"> unicode property in a regex from a string </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # The page's compiler parses the literals, the client parses the patterns made at runtime. A
  # literal with a limit that's too large would fail the build.
  def action(:"backtracking verbs", _params, component) do
    runtime_skip_without_mark =
      "(*:x)a(*SKIP:x)(*SKIP:y)b|ac"
      |> wrap_term()
      |> Regex.compile!()

    runtime_commit_in_assertion =
      "(?!(?=a(*COMMIT)b)|a)ac"
      |> wrap_term()
      |> Regex.compile!()

    runtime_then_after_group =
      "(?:a|ab)(*THEN)c|ab"
      |> wrap_term()
      |> Regex.compile!()

    runtime_notempty =
      "(*NOTEMPTY)a*?"
      |> wrap_term()
      |> Regex.compile!()

    runtime_skipped_start =
      "(*COMMIT)a"
      |> wrap_term()
      |> Regex.compile!()

    runtime_skipped_start_inside_line =
      ".*?(*THEN)b"
      |> wrap_term()
      |> Regex.compile!()

    too_large_limit = wrap_term("(*LIMIT_MATCH=4294967296)a")

    result = [
      Regex.run(~r/(*:x)a(*SKIP:x)(*SKIP:y)b|ac/, "ac"),
      Regex.run(runtime_skip_without_mark, "ac"),
      Regex.run(~r/(?!(?=a(*COMMIT)b)|a)ac/, "ac"),
      Regex.run(runtime_commit_in_assertion, "ac"),
      Regex.run(~r/(?:a|ab)(*THEN)c|ab/, "abc"),
      Regex.run(runtime_then_after_group, "abc"),
      Regex.run(~r/(*NOTEMPTY)a*?/, "a"),
      Regex.run(runtime_notempty, "a"),
      Regex.run(~r/(*COMMIT)a/, "ba"),
      Regex.run(runtime_skipped_start, "ba"),
      Regex.run(~r/.*?(*THEN)b/, "ab"),
      Regex.run(runtime_skipped_start_inside_line, "ab"),
      Regex.compile(too_large_limit)
    ]

    put_state(component, :result, result)
  end

  # The page's compiler parses the literals, the client parses the patterns made at runtime.
  def action(:"character classes", _params, component) do
    runtime_class_start =
      "[\\E^a]"
      |> wrap_term()
      |> Regex.compile!()

    runtime_range =
      "(?xx)[a -c]"
      |> wrap_term()
      |> Regex.compile!()

    runtime_word_start =
      "[[:<:]]b"
      |> wrap_term()
      |> Regex.compile!()

    result = [
      Regex.run(~r/[\E^a]/, "ab"),
      Regex.run(runtime_class_start, "ab"),
      Regex.run(~r/(?xx)[a -c]/, "b"),
      Regex.run(runtime_range, "b"),
      Regex.run(~r/[[:<:]]b/, "ab b", return: :index),
      Regex.run(runtime_word_start, "ab b", return: :index)
    ]

    put_state(component, :result, result)
  end

  def action(:"client run options", _params, component) do
    capture_type_subject = wrap_term("ab")
    split_character_subject = wrap_term([<<195>>, <<169>>])
    newline_verb_pattern = wrap_term("(*CR)a")
    match_limit_subject = wrap_term("eb")
    character_bytes_subject = wrap_term([0xC3, 0xA9])
    {:ok, compiled_utf_verb_pattern} = :re.compile("(*UTF)^.$")

    changed_newline_result =
      try do
        :re.run("ab", newline_verb_pattern, [:global, {:newline, :crlf}])
      rescue
        error in ArgumentError -> error.message
      end

    result = [
      :re.run(capture_type_subject, "a", [:global, {:capture, :all, :list}, {:capture, :all}]),
      :re.run(split_character_subject, "é", [:unicode]),
      changed_newline_result,
      :re.run(match_limit_subject, "a", [:report_errors, {:match_limit, 0}]),
      :re.run(character_bytes_subject, "(*UTF)^.$", [{:capture, :all, :binary}]),
      :re.run(character_bytes_subject, compiled_utf_verb_pattern, [{:capture, :all, :binary}])
    ]

    put_state(component, :result, result)
  end

  def action(:"client-sent regex", _params, component) do
    regex = Regex.compile!("g+h")
    put_command(component, :"client-sent regex echo", regex: regex)
  end

  def action(:"client-sent regex result", params, component) do
    put_state(component, :result, params.result)
  end

  # The page's compiler parses the literal, the client parses the pattern made at runtime.
  def action(:"conditions and group names", _params, component) do
    runtime_group_condition = wrap_term("(?<R>a)(?(R)x|y)")

    result = [
      :re.run("ax", runtime_group_condition),
      Regex.run(~r/(?(?!(a))b|a)/, "ab", return: :index)
    ]

    put_state(component, :result, result)
  end

  def action(:"dynamic compilation", _params, component) do
    regex = Regex.compile!(wrap_term("b") <> "+")
    put_state(component, :result, Regex.run(regex, "abbc"))
  end

  # The page's compiler parses the literals, the client parses the patterns made at runtime.
  def action(:"empty matches inside a character", _params, component) do
    runtime_repeated_letter =
      "(*UTF)x*"
      |> wrap_term()
      |> Regex.compile!()

    runtime_lookahead =
      "(*UTF)(?=\\W)"
      |> wrap_term()
      |> Regex.compile!()

    result = [
      Regex.split(~r/(*UTF)x*/, "éa"),
      Regex.split(runtime_repeated_letter, "éa"),
      Regex.scan(~r/(*UTF)(?=\W)/, "é", return: :index),
      Regex.scan(runtime_lookahead, "é", return: :index)
    ]

    put_state(component, :result, result)
  end

  # The page's compiler parses the literals, the client parses the patterns made at runtime.
  def action(:"escapes and group references", _params, component) do
    digit_escape_subject = wrap_term(<<8, "abcdefghij">>)

    runtime_digit_escape = wrap_term("\\10(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)")
    runtime_braced_escape = wrap_term("\\x{ 4E}")
    runtime_relative_reference = wrap_term("(a)(b)\\g-1")
    runtime_repeated_non_newline = wrap_term("\\N{2}")

    result = [
      :re.run(digit_escape_subject, runtime_digit_escape, [{:capture, :first}]),
      Regex.run(~r/\10(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)/, digit_escape_subject,
        capture: :first,
        return: :index
      ),
      :re.run("N", runtime_braced_escape),
      :re.run("abb", runtime_relative_reference),
      :re.run("ab", runtime_repeated_non_newline),
      Regex.scan(~r/\C/u, "éa"),
      Regex.scan(~r/a\K/, "aaaa", return: :index),
      Regex.replace(~r/^/m, "a\nb\n", "> ")
    ]

    put_state(component, :result, result)
  end

  # The page's compiler parses the literal, the client parses the pattern made at runtime.
  def action(:"extended character classes", _params, component) do
    literal_regex = ~r/(?[ [a-z] - [m] ])/

    runtime_regex =
      "(?[ [a-z] - [m] ])"
      |> wrap_term()
      |> Regex.compile!()

    result = [
      Regex.run(literal_regex, "a"),
      Regex.run(literal_regex, "m"),
      Regex.run(runtime_regex, "a"),
      Regex.run(runtime_regex, "m")
    ]

    put_state(component, :result, result)
  end

  # The code has another version than the client reads, so the client compiles the source.
  def action(:"import of another version", _params, component) do
    {:ok, exported} =
      "exported"
      |> wrap_term()
      |> :re.compile([:export])

    {:re_exported_pattern, <<"re-PCRE2", _checksum::32, header_version::binary>>, _source, opts,
     <<code_start::binary-size(6), version_byte, code_rest::binary>>} = exported

    code = <<code_start::binary, version_byte + 1, code_rest::binary>>
    header = <<"re-PCRE2", :erlang.crc32(code)::32, header_version::binary>>
    regex = :re.import({:re_exported_pattern, header, "fallback", opts, code})

    result = [
      :re.run("fallback", regex),
      :re.run("exported", regex)
    ]

    put_state(component, :result, result)
  end

  def action(:"initial state regex", _params, component) do
    put_state(component, :result, Regex.run(component.state.initial_regex, "xiijy"))
  end

  def action(:"inline case changes", _params, component) do
    result = [
      Regex.run(~r/(?i:foo|bar)/, "FOO"),
      Regex.run(~r/(?i)\.(jpg|png)$/, "a.JPG"),
      Regex.run(~r/x(?i)(1|[a-c])/, "xB"),
      Regex.run(~r/(?i)[[:upper:]]|x/, "a")
    ]

    put_state(component, :result, result)
  end

  def action(:"long texts", _params, component) do
    brackets_regex = ~r/(\((?:[^()]|(?1))*\))/

    result = [
      Regex.run(~r/(?:\w|-)+/u, String.duplicate("a", 1_000), return: :index),
      Regex.run(~r/(a|c)*b/u, String.duplicate("a", 1_000) <> "b", return: :index),
      Regex.run(~r/^(\w+\s?)+$/u, String.duplicate("ab ", 1_000), return: :index),
      Regex.run(brackets_regex, "(" <> String.duplicate("a", 1_000) <> ")", return: :index),
      Regex.run(brackets_regex, String.duplicate("(", 1_000) <> String.duplicate(")", 1_000),
        return: :index
      )
    ]

    put_state(component, :result, result)
  end

  # The page's compiler parses the literals, the client parses the pattern made at runtime.
  def action(:"lookbehind with an offset", _params, component) do
    nested_lookbehind_subject = wrap_term("abcd")
    word_boundary_subject = wrap_term("acd")
    invalid_start_subject = wrap_term(<<255, ?b>>)

    runtime_nested_lookbehind =
      "(?<=(?<=ab)c)d"
      |> wrap_term()
      |> Regex.compile!([:unicode])

    result = [
      Regex.run(~r/(?<=(?<=ab)c)d/u, nested_lookbehind_subject, offset: 3, return: :index),
      Regex.run(runtime_nested_lookbehind, nested_lookbehind_subject, offset: 3, return: :index),
      Regex.run(~r/(?<=\bc)d/u, word_boundary_subject, offset: 2, return: :index),
      Regex.run(~r/b/u, invalid_start_subject, offset: 1, return: :index)
    ]

    put_state(component, :result, result)
  end

  # The page's compiler parses the literal, the client parses the pattern made at runtime.
  def action(:"match limit", _params, component) do
    subject = wrap_term(String.duplicate("a", 25) <> "b")

    runtime_regex =
      "(a+)+$"
      |> wrap_term()
      |> Regex.compile!()

    result = [
      match_or_limit_error(~r/(a+)+$/, subject),
      match_or_limit_error(runtime_regex, subject),
      :re.run(subject, "(a+)+$", [:report_errors])
    ]

    put_state(component, :result, result)
  end

  def action(:"match operator", _params, component) do
    put_state(component, :result, wrap_term("aaa bbb") =~ ~r/b+/)
  end

  def action(:"named captures", _params, component) do
    put_state(component, :result, Regex.named_captures(~r/(?<number>\d+)/, "no 42"))
  end

  def action(:"nested groups far over limit", _params, component) do
    put_state(component, :result, compile_nested_groups(2_000))
  end

  def action(:"nested groups just over limit", _params, component) do
    put_state(component, :result, compile_nested_groups(376))
  end

  # The page's compiler parses the literals, the client parses the patterns made at runtime.
  def action(:"option scope and quantifier mode", _params, component) do
    runtime_option_scope =
      "(*pla:(?x))a b"
      |> wrap_term()
      |> Regex.compile!()

    runtime_quantifier_mode =
      "a+\\E?"
      |> wrap_term()
      |> Regex.compile!()

    result = [
      Regex.run(~r/(*pla:(?x))a b/, "a b"),
      Regex.run(runtime_option_scope, "a b"),
      Regex.run(~r/a+\E?/, "aa"),
      Regex.run(runtime_quantifier_mode, "aa")
    ]

    put_state(component, :result, result)
  end

  def action(:"pcre2 version", _params, component) do
    regex = Regex.compile!("(?(VERSION>=#{component.state.server_pcre2_release})a|b)")
    put_state(component, :result, {:re.version(), Regex.run(regex, "a")})
  end

  def action(:"regex match?", _params, component) do
    put_state(component, :result, Regex.match?(~r/xyz/, "abc"))
  end

  def action(:"regex replace", _params, component) do
    put_state(component, :result, Regex.replace(~r/b+/, "abbc", "X"))
  end

  def action(:"regex run", _params, component) do
    put_state(component, :result, Regex.run(~r/a(b+)/, "xabbc"))
  end

  def action(:"regex scan", _params, component) do
    put_state(component, :result, Regex.scan(~r/[13]/, "123"))
  end

  def action(:"regex split", _params, component) do
    put_state(component, :result, Regex.split(~r/,/, "1,2,3"))
  end

  # The u modifier also sets ucp, which keeps a pattern from running as a JS RegExp, so
  # the lookbehind is compiled with the unicode option alone.
  def action(:"repeated groups and lookarounds", _params, component) do
    unicode_lookbehind =
      "(?<!ia)?"
      |> wrap_term()
      |> Regex.compile!([:unicode])

    result = [
      Regex.run(~r/^(?:(\d+)|(\w+)|\s)*$/, "12 ab", return: :index),
      Regex.run(~r/(|a)*/, "a", return: :index),
      Regex.run(~r/(?>a|b)*/, "ab", return: :index),
      Regex.run(~r/(?<=(?>a))b/, "ab", return: :index),
      Regex.run(~r/(?=(a))?a/, "a", return: :index),
      Regex.run(unicode_lookbehind, "a", return: :index)
    ]

    put_state(component, :result, result)
  end

  def action(:"server-sent regex result", params, component) do
    put_state(component, :result, Regex.run(params.regex, "xeefy"))
  end

  def action(:"unicode property escape", _params, component) do
    regex = Regex.compile!("\\p{L}+", [:unicode])
    put_state(component, :result, Regex.run(regex, "1zażółć2"))
  end

  # No browser knows bidi classes.
  def action(:"unicode property in a fixed regex", _params, component) do
    put_state(component, :result, Regex.run(~r/\p{bc=EN}+/u, "ab12cd"))
  end

  # No browser knows bidi classes, or a script by its name in lowercase.
  def action(:"unicode property in a regex from a string", _params, component) do
    regex =
      "\\p{greek}+\\p{bc=EN}"
      |> wrap_term()
      |> Regex.compile!([:unicode])

    put_state(component, :result, Regex.run(regex, "abαβ1"))
  end

  def command(:"client-sent regex echo", params, server) do
    result = Regex.run(params.regex, "xggghy")
    put_action(server, :"client-sent regex result", result: result)
  end

  def command(:"server-sent regex", _params, server) do
    put_action(server, :"server-sent regex result", regex: ~r/e+f/)
  end

  defp compile_nested_groups(count) do
    opening = String.duplicate("(?:", count)
    closing = String.duplicate(")", count)

    Regex.compile(opening <> "a" <> closing)
  end

  defp match_or_limit_error(regex, subject) do
    Regex.match?(regex, subject)
  rescue
    SystemLimitError -> :limit_error
  end

  # The major and minor version, like "10.48" for "10.48 2026-08-31".
  defp server_pcre2_release do
    [release, _date] = String.split(:re.version(), " ")
    release
  end
end
