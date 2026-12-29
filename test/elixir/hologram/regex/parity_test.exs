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
  # that is too big, a group name with a non-ASCII letter in a condition, and a callout. Each kind
  # waits for its own fix in the client's engine.
  @known_differences [
    {"(*LIMIT_MATCH=4294967296)a", []},
    {"(?<é>a)(?(é)b)", ["unicode"]},
    {"a(?C1)b", []}
  ]

  setup_all do
    tmp_dir = Path.join([Reflection.tmp_dir(), "tests", "regex", "parity"])
    FileUtils.recreate_dir(tmp_dir)

    names_path = Path.join(tmp_dir, "property_names.mjs")
    File.write!(names_path, "export default #{RegexUnicode.names_literal()};\n")

    unicode_data_path = Path.join(tmp_dir, "unicode_data.mjs")

    unicode_data =
      "{unassigned: #{UnicodeLiterals.unassigned()}, regex: #{UnicodeLiterals.regex()}}"

    File.write!(unicode_data_path, "export default #{unicode_data};\n")

    {output, status} =
      NodeRunner.run(
        [@script_path, @patterns_path, names_path, unicode_data_path],
        Path.dirname(@script_path),
        "parsing the patterns",
        60_000
      )

    assert status == 0, output

    # An entry is [source, options] or [source, options, subjects], see parse.mjs
    {patterns, subjects} =
      @patterns_path
      |> File.read!()
      |> Jason.decode!()
      |> Enum.map(fn [source, options | rest] ->
        {{source, options}, List.first(rest, [])}
      end)
      |> Enum.unzip()

    client_results =
      output
      |> String.split("\n", trim: true)
      |> Enum.map(&Jason.decode!/1)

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

    [matches: matches, results: results]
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

  # :re leaves out the unset groups after the last set one
  defp drop_trailing_unset_groups(spans) when is_list(spans) do
    spans
    |> Enum.reverse()
    |> Enum.drop_while(&(&1 == [-1, 0]))
    |> Enum.reverse()
  end

  defp drop_trailing_unset_groups(no_spans), do: no_spans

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
end
