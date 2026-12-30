defmodule Hologram.Regex.ParityTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Commons.FileUtils
  alias Hologram.Compiler.RegexUnicode
  alias Hologram.Compiler.UnicodeLiterals
  alias Hologram.Reflection
  alias Hologram.Regex.AstFormat
  alias Hologram.Regex.Parser
  alias Hologram.Test.NodeRunner

  @patterns_path Path.expand("../../support/regex_patterns.json", __DIR__)

  @script_path Path.expand("../../../../scripts/regex_parity/parse.mjs", __DIR__)

  # The client's parser follows PCRE2 10.48, so other versions are only checked where nothing
  # depends on the version.
  @pcre2_10_48? String.starts_with?(:re.version(), "10.48 ")

  # Patterns the server and the client's engine disagree on accepting, on PCRE2 10.48: a match limit
  # that is too big and a callout. Each kind waits for its own fix in the client's engine.
  @known_differences [
    {"(*LIMIT_MATCH=4294967296)a", []},
    {"a(?C1)b", []}
  ]

  @stack_check_message "parentheses are too deeply nested (stack check)"

  setup_all do
    tmp_dir = Path.join([Reflection.tmp_dir(), "tests", "regex", "parity"])
    FileUtils.recreate_dir(tmp_dir)

    names_path = Path.join(tmp_dir, "property_names.mjs")
    File.write!(names_path, "export default #{RegexUnicode.names_literal()};\n")

    unicode_data_path = Path.join(tmp_dir, "unicode_data.mjs")

    unicode_data =
      "{unassigned: #{UnicodeLiterals.unassigned()}, regex: #{UnicodeLiterals.regex()}}"

    File.write!(unicode_data_path, "export default #{unicode_data};\n")

    data_paths = [names_path, unicode_data_path]
    output = run_client(@patterns_path, data_paths)

    # An entry is [source, options] or [source, options, subjects], see parse.mjs
    {patterns, subjects} =
      @patterns_path
      |> File.read!()
      |> Jason.decode!()
      |> Enum.map(fn [source, options | rest] ->
        {{source, options}, List.first(rest, [])}
      end)
      |> Enum.unzip()

    client_results = decode_client_results(output)

    assert length(client_results) == length(patterns), output

    # The zip below would drop the subjects that have no result
    for {pattern, subjects, %{"ast" => _ast} = client_result} <-
          Enum.zip([patterns, subjects, client_results]) do
      assert %{"matches" => client_matches} = client_result
      assert length(client_matches) == length(subjects), inspect(pattern)
    end

    results =
      Enum.zip_with(patterns, client_results, fn pattern, client_result ->
        {pattern, server_result(pattern), client_result}
      end)

    matches =
      for {pattern, subjects, %{"matches" => client_matches}} <-
            Enum.zip([patterns, subjects, client_results]),
          {subject, client_match} <- Enum.zip(subjects, client_matches),
          do: {pattern, subject, client_match}

    [data_paths: data_paths, matches: matches, results: results]
  end

  defp binary(source, options) do
    if "unicode" in options do
      source
    else
      for <<code_point::utf8 <- source>>, into: <<>>, do: <<code_point>>
    end
  end

  defp compile_options(options) do
    Enum.map(options, fn
      "newline:" <> type -> {:newline, String.to_existing_atom(type)}
      option -> String.to_existing_atom(option)
    end)
  end

  defp decode_client_results(output) do
    output
    |> String.split("\n", trim: true)
    |> Enum.map(&Jason.decode!/1)
  end

  # How deep the server's stack check lets groups nest depends on the system, and it's lower on
  # Windows. The client has no such check, so it only has to reject the pattern too.
  defp deep_results_agree?({:error, [@stack_check_message, 0]}, client_result, _pattern) do
    match?(%{"error" => _error}, client_result)
  end

  defp deep_results_agree?(server_result, client_result, pattern) do
    client_result == expected_client_result(server_result, pattern)
  end

  # Deeply nested patterns, and ones with too many groups, by name. The ones that compile stay
  # below the depth that the client's passes after the parser take and the server's own stack limit.
  defp deep_patterns do
    accepted = [
      {"capturing groups", nest("(", 800, "a")},
      {"capturing groups in alternations", nest("(b|", 700, "a")},
      {"lookaheads", nest("(?=", 600, "a")},
      {"lookbehinds", nest("(?<=", 600, "a")},
      {"atomic groups", nest("(?>", 600, "a")},
      {"conditionals", "()" <> nest("(?(1)", 600, "a")},
      {"DEFINE conditionals", nest("(?(DEFINE)", 600, "a")},
      {"non-capturing groups", nest("(?:", 375, "a")},
      {"option groups", nest("(?i:", 375, "a")},
      {"branch reset groups", nest("(?|", 375, "a")},
      {"option settings", nest("((?i)", 375, "a")},
      {"blocks in capturing groups", nest("(", 400, nest("(?:", 375, "a"))}
    ]

    deep = nest("(", 1_180, "a")
    most_groups = String.duplicate("()", 65_535)

    rejected = [
      {"too many non-capturing groups", nest("(?:", 376, "a")},
      {"too many option groups", nest("(?i:", 376, "a")},
      {"too many branch reset groups", nest("(?|", 376, "a")},
      {"too many atomic script runs", nest("(*asr:", 376, "a")},
      {"too many assertion conditions", nest("(?(?=", 376, "a")},
      {"too many alpha assertion conditions", nest("(?(*pla:", 376, "a")},
      {"too many option settings", nest("((?i)", 376, "a")},
      {"an option setting past the last block", nest("(?:", 375, "(?i)a")},
      {"too deep capturing groups", nest("(", 10_001, "a")},
      {"too deep unclosed groups", String.duplicate("(?>", 10_001) <> "a"},
      {"too deep groups at the end", String.duplicate("(", 10_001)},
      {"too complicated capturing groups", deep},
      {"too complicated conditionals", "()" <> nest("(?(1)", 983, "a")},
      {"too complicated DEFINE conditionals", nest("(?(DEFINE)", 1_474, "a")},
      {"too complicated mix", nest("(", 1_000, nest("(?>", 299, "a"))},
      {"a missing group before", "(?5000)" <> deep},
      {"a missing group after", deep <> "(?5000)"},
      {"an unlimited lookbehind after", deep <> "(?<=a*)"},
      {"a missing parenthesis after", deep <> "("},
      {"too many branches before", "()(?(1)a|b|c)" <> deep},
      {"too many capturing groups", most_groups <> "()"},
      {"too many capturing groups with a named one", most_groups <> "(?<n>a)"},
      {"an unclosed group after the most groups", most_groups <> "("}
    ]

    {accepted, rejected}
  end

  # :re leaves out the unset groups after the last set one
  defp drop_trailing_unset_groups(spans) when is_list(spans) do
    spans
    |> Enum.reverse()
    |> Enum.drop_while(&(&1 == [-1, 0]))
    |> Enum.reverse()
  end

  defp drop_trailing_unset_groups(no_spans), do: no_spans

  defp expected_client_result(:ok, pattern), do: %{"ast" => parser_text(pattern)}

  defp expected_client_result({:error, error}, _pattern), do: %{"error" => error}

  defp nest(opener, count, content) do
    String.duplicate(opener, count) <> content <> String.duplicate(")", count)
  end

  defp parser_text({source, options}) do
    result =
      source
      |> binary(options)
      |> Parser.parse(compile_options(options))

    case result do
      {:ok, ast} -> AstFormat.encode(ast)
      :error -> :error
    end
  end

  defp run_client(patterns_path, data_paths) do
    {output, status} =
      NodeRunner.run(
        [@script_path, patterns_path | data_paths],
        Path.dirname(@script_path),
        "parsing the patterns",
        60_000
      )

    assert status == 0, output

    output
  end

  defp server_compile({source, options}) do
    source
    |> binary(options)
    |> :re.compile(compile_options(options))
  end

  # The match in the form parse.mjs prints. A pattern the server rejects has no match to compare.
  defp server_match({_source, options} = pattern, subject) do
    with {:ok, compiled} <- server_compile(pattern) do
      result =
        subject
        |> binary(options)
        |> :re.run(compiled)

      case result do
        {:match, spans} -> Enum.map(spans, &Tuple.to_list/1)
        :nomatch -> nil
      end
    end
  end

  defp server_result(pattern) do
    case server_compile(pattern) do
      {:ok, _compiled} -> :ok
      {:error, {message, position}} -> {:error, [List.to_string(message), position]}
    end
  end

  test "the client's engine compiles every pattern without crashing", %{results: results} do
    crashes =
      for {pattern, _server_result, %{"crash" => message}} <- results, do: {pattern, message}

    assert crashes == []
  end

  test "the Elixir parser builds the client's tree for each pattern both engines accept", %{
    results: results
  } do
    differences =
      for {pattern, :ok, %{"ast" => client_text}} <- results,
          parser_text = parser_text(pattern),
          parser_text != client_text,
          do: {pattern, parser_text, client_text}

    assert differences == []
  end

  unless @pcre2_10_48?, do: @tag(skip: "the client's parser follows PCRE2 10.48")

  test "the client's engine accepts exactly the patterns the server accepts", %{results: results} do
    differences =
      for {pattern, server_result, client_result} <- results,
          not Map.has_key?(client_result, "crash"),
          server_result == :ok != Map.has_key?(client_result, "ast"),
          do: pattern

    assert %{
             new: differences -- @known_differences,
             no_longer_different: @known_differences -- differences
           } == %{new: [], no_longer_different: []}
  end

  unless @pcre2_10_48?, do: @tag(skip: "the client's error texts follow PCRE2 10.48")

  test "the client's engine rejects a pattern with the server's error", %{results: results} do
    differences =
      for {pattern, {:error, server_error}, %{"error" => client_error}} <- results,
          client_error != server_error,
          do: {pattern, server_error, client_error}

    assert differences == []
  end

  unless @pcre2_10_48?, do: @tag(skip: "the client's engine matches like PCRE2 10.48")

  test "the client's engine matches each subject like the server", %{matches: matches} do
    differences =
      for {pattern, subject, client_match} <- matches,
          server_match <- [server_match(pattern, subject)],
          drop_trailing_unset_groups(client_match) != drop_trailing_unset_groups(server_match),
          do: {pattern, subject, server_match, client_match}

    assert differences == []
  end

  unless @pcre2_10_48?, do: @tag(skip: "the client's nesting limits follow PCRE2 10.48")
  @tag :tmp_dir

  test "the server, the Elixir parser and the client agree on deep or too many groups", %{
    data_paths: data_paths,
    tmp_dir: tmp_dir
  } do
    {accepted, rejected} = deep_patterns()
    patterns = accepted ++ rejected

    patterns_path = Path.join(tmp_dir, "deep_patterns.json")
    entries = Enum.map(patterns, fn {_name, source} -> [source, []] end)
    File.write!(patterns_path, Jason.encode!(entries))

    client_results =
      patterns_path
      |> run_client(data_paths)
      |> decode_client_results()

    assert length(client_results) == length(patterns)

    # The patterns and trees are too long to print, so only the names are reported
    differences =
      for {{name, source}, client_result} <- Enum.zip(patterns, client_results),
          pattern = {source, []},
          client_result = Map.delete(client_result, "matches"),
          not deep_results_agree?(server_result(pattern), client_result, pattern),
          do: name

    assert differences == []

    rejected_by_server =
      for {name, source} <- patterns, server_result({source, []}) != :ok, do: name

    assert rejected_by_server == Enum.map(rejected, fn {name, _source} -> name end)
  end
end
