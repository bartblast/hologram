defmodule Hologram.Regex.ParityTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Regex.AstFormat
  alias Hologram.Regex.Parser
  alias Hologram.Test.NodeRunner

  @patterns_path Path.expand("../../support/regex_patterns.json", __DIR__)

  @script_path Path.expand("../../../../scripts/regex_parity/parse.mjs", __DIR__)

  # The client's parser follows PCRE2 10.48, so other versions are only checked where nothing
  # depends on the version.
  @pcre2_10_48? String.starts_with?(:re.version(), "10.48 ")

  # Patterns the server and the client's engine disagree on accepting, on PCRE2 10.48. A follow-up
  # issue fixes the client's parser.
  @known_differences [
    {"(*LIMIT_MATCH=4294967296)a", []},
    {"(?<é>a)(?(é)b)", ["unicode"]},
    {"a(?C1)b", []}
  ]

  setup_all do
    {output, status} =
      NodeRunner.run(
        [@script_path, @patterns_path],
        Path.dirname(@script_path),
        "parsing the patterns",
        60_000
      )

    assert status == 0, output

    patterns =
      @patterns_path
      |> File.read!()
      |> Jason.decode!()
      |> Enum.map(&List.to_tuple/1)

    client_results =
      output
      |> String.split("\n", trim: true)
      |> Enum.map(&Jason.decode!/1)

    assert length(client_results) == length(patterns), output

    results =
      Enum.zip_with(patterns, client_results, fn pattern, client_result ->
        {pattern, server_result(pattern), client_result}
      end)

    [results: results]
  end

  defp binary(source, options) do
    if "unicode" in options do
      source
    else
      for <<code_point::utf8 <- source>>, into: <<>>, do: <<code_point>>
    end
  end

  defp compile_options(options), do: Enum.map(options, &String.to_existing_atom/1)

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

  defp server_result({source, options}) do
    result =
      source
      |> binary(options)
      |> :re.compile(compile_options(options))

    case result do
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
end
