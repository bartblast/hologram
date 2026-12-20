#!/usr/bin/env elixir

# Script to update lib/hologram/compiler/unicode_differences.txt: it compares the Unicode data of
# each given browser and Node with the running OTP and Elixir, for every character, and adds the
# characters answered differently to the list. With --fresh it starts the list over.
#
# Usage, once per supported OTP version, and once per Elixir version whose String.Tokenizer gives
# other answers, with a Node for each Unicode version browsers have (CI checks the list on the same
# ones, see the lib_tests job in .github/workflows/ci.yml):
#
#   mix run --no-start scripts/unicode_differences/update_list.exs [--fresh] <browser or node> ...
#
# A browser is chrome, firefox or safari, and it needs its WebDriver server, see
# compare_browser.mjs. Any other argument is the path of a Node.
#
# The order of the runs and of the arguments doesn't change the result.

defmodule UnicodeDifferencesUpdate do
  alias Hologram.Compiler.IdentifierUnicode
  alias Hologram.Compiler.RegexUnicode
  alias Hologram.Compiler.StringUnicode
  alias Hologram.Compiler.UnicodeDifferences

  @browser_comparer_path Path.join(__DIR__, "compare_browser.mjs")

  @browsers ["chrome", "firefox", "safari"]

  @comparer_path Path.join(__DIR__, "compare.mjs")

  @list_path Path.expand("../../lib/hologram/compiler/unicode_differences.txt", __DIR__)

  @max_line_length 100

  def run(args) do
    {opts, clients} = OptionParser.parse!(args, strict: [fresh: :boolean])

    if clients == [], do: raise("no browser or Node given")

    for client <- clients do
      {command, _args} = comparer_command(client, "")
      if !System.find_executable(command), do: raise("#{command} isn't an executable")
    end

    answers = StringUnicode.answers()
    unassigned = UnicodeDifferences.unassigned(answers)

    differences =
      answers
      |> input(unassigned)
      |> compare(clients)

    server_list = %{
      unicode_versions: %{otp: :unicode_util.spec_version(), elixir: elixir_unicode_version()},
      unassigned: unassigned,
      strings: Enum.reduce(differences, %{}, &merge_strings(&1.strings, &2)),
      regex: Enum.reduce(differences, [], &union(&1.regex, &2)),
      identifiers: Enum.reduce(differences, [], &union(&1.identifiers, &2))
    }

    list =
      if opts[:fresh],
        do: server_list,
        else: merge(UnicodeDifferences.list(), server_list)

    text = render(list)

    # Also fails when a question whose whole table is in the literal has differences, which the
    # parser doesn't read: then the client class is wrong.
    if render(UnicodeDifferences.parse(text)) != text, do: raise("the list doesn't parse back")

    File.write!(@list_path, text)

    IO.puts("Compared with #{length(clients)} browsers and Nodes, the list is in #{@list_path}")
  end

  defp compare(input, clients) do
    suffix =
      8
      |> :crypto.strong_rand_bytes()
      |> Base.encode16(case: :lower)

    dir = Path.join(System.tmp_dir!(), "hologram_unicode_#{suffix}")
    input_path = Path.join(dir, "input.mjs")

    # Node runs the file written here, so nobody else may write to the directory. The file is opened as
    # a new one, in case somebody made it before the directory became private.
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)

    try do
      File.write!(input_path, input, [:exclusive])

      # A failure raises only after all of them have ended, so that no browser is left running.
      clients
      |> Enum.map(&Task.async(fn -> run_client(&1, input_path) end))
      |> Task.await_many(:infinity)
      |> Enum.map(&differences/1)
    after
      File.rm_rf!(dir)
    end
  end

  defp comparer_command(browser, input_path) when browser in @browsers,
    do: {"node", ["--no-warnings", @browser_comparer_path, browser, input_path]}

  defp comparer_command(node_path, input_path),
    do: {node_path, ["--no-warnings", @comparer_path, input_path]}

  defp differences({client, _output, status}) when status != 0,
    do: raise("#{client} failed with status #{status}, see its error above")

  defp differences({_client, output, 0}) do
    differences = Jason.decode!(output)

    # The client has the whole tables of these, so a difference means that the client class is wrong.
    %{"classes" => [], "normalizations" => [], "scripts" => script_ranges} =
      differences["identifiers"]

    regex_ranges =
      differences["regex"]
      |> Enum.flat_map(fn {_property, ranges} -> Enum.map(ranges, &List.to_tuple/1) end)
      |> union([])

    strings =
      Map.new(differences["strings"], fn {question, items} ->
        {String.to_existing_atom(question), Enum.map(items, &List.to_tuple/1)}
      end)

    %{
      identifiers: Enum.map(script_ranges, &List.to_tuple/1),
      regex: regex_ranges,
      strings: strings
    }
  end

  defp elixir_unicode_version do
    {major, minor, _patch} = String.Unicode.version()
    {major, minor}
  end

  defp hex(code_point) do
    code_point
    |> Integer.to_string(16)
    |> String.pad_leading(4, "0")
  end

  defp input(answers, unassigned) do
    runs = fn runs -> Enum.map(runs, &Tuple.to_list/1) end

    identifiers = IdentifierUnicode.answers()
    string_fields = UnicodeDifferences.string_fields(answers, StringUnicode.categories(), %{})

    identifiers_json =
      Jason.encode!(%{
        runs: runs.(identifiers.runs),
        normalizations: runs.(identifiers.normalizations)
      })

    strings_json =
      answers
      |> Map.new(fn
        {:compose, compose} -> {:compose, %{compose | pairs: runs.(compose.pairs)}}
        {question, question_runs} -> {question, runs.(question_runs)}
      end)
      |> Jason.encode!()

    regex_json =
      [{0, 0x10FFFF}]
      |> RegexUnicode.property_sets()
      |> Map.new(fn {property, ranges} -> {property, runs.(ranges)} end)
      |> Jason.encode!()

    """
    export default {
      answers: {
        identifiers: #{identifiers_json},
        regex: #{regex_json},
        strings: #{strings_json},
      },
      literals: {
        identifiers: #{UnicodeDifferences.identifiers_literal(identifiers, [])},
        regex: #{UnicodeDifferences.regex_literal(unassigned, [])},
        unassigned: #{UnicodeDifferences.unassigned_literal(unassigned)},
        strings: #{UnicodeDifferences.strings_literal(string_fields)},
      },
    };
    """
  end

  defp intersection(ranges1, ranges2) do
    for {first1, last1} <- ranges1,
        {first2, last2} <- ranges2,
        first1 <= last2 and first2 <= last1,
        do: {max(first1, first2), min(last1, last2)}
  end

  defp merge(list1, list2) do
    %{
      unicode_versions: %{
        otp: max(list1.unicode_versions.otp, list2.unicode_versions.otp),
        elixir: max(list1.unicode_versions.elixir, list2.unicode_versions.elixir)
      },
      unassigned: intersection(list1.unassigned, list2.unassigned),
      strings: merge_strings(list1.strings, list2.strings),
      regex: union(list1.regex, list2.regex),
      identifiers: union(list1.identifiers, list2.identifiers)
    }
  end

  defp merge_strings(strings1, strings2) do
    Map.merge(strings1, strings2, fn
      :compose, pairs1, pairs2 ->
        Enum.sort(Enum.uniq(pairs1 ++ pairs2))

      _question, ranges1, ranges2 ->
        union(ranges1, ranges2)
    end)
  end

  defp render(list) do
    strings =
      for {question, [_item | _rest] = items} <- Enum.sort(list.strings) do
        render_item = if question == :compose, do: &render_pair/1, else: &render_range/1

        render_entry("strings.#{question}", Enum.map(items, render_item))
      end

    other_parts =
      for {name, [_range | _rest] = ranges} <- [
            {"regex", list.regex},
            {"identifiers", list.identifiers}
          ],
          do: render_entry(name, Enum.map(ranges, &render_range/1))

    Enum.join(
      [
        """
        # The characters browsers and servers answer differently about, which the client gets the
        # server's answers for. Written by scripts/unicode_differences/update_list.exs, don't edit.
        """,
        render_entry("unicode_version.otp", [render_version(list.unicode_versions.otp)]),
        render_entry("unicode_version.elixir", [render_version(list.unicode_versions.elixir)]),
        render_entry("unassigned", Enum.map(list.unassigned, &render_range/1))
        | strings ++ other_parts
      ],
      "\n"
    )
  end

  defp render_entry(name, items) do
    lines =
      Enum.chunk_while(
        items,
        " ",
        fn item, line ->
          if String.length(line) + String.length(item) + 1 > @max_line_length,
            do: {:cont, line, "  " <> item},
            else: {:cont, line <> " " <> item}
        end,
        &{:cont, &1, nil}
      )

    "#{name}\n#{Enum.join(lines, "\n")}\n"
  end

  defp render_pair({first, second}), do: "#{hex(first)}+#{hex(second)}"

  defp render_range({code_point, code_point}), do: hex(code_point)

  defp render_range({first, last}), do: "#{hex(first)}-#{hex(last)}"

  defp render_version({major, minor}), do: "#{major}.#{minor}"

  defp run_client(client, input_path) do
    {command, args} = comparer_command(client, input_path)

    # The errors go to the terminal, since only stdout is in the output.
    {output, status} = System.cmd(command, args)

    {client, output, status}
  end

  defp union(ranges1, ranges2) do
    (ranges1 ++ ranges2)
    |> Enum.sort()
    |> Enum.reduce([], fn
      {first, last}, [{merged_first, merged_last} | rest] when first <= merged_last + 1 ->
        [{merged_first, max(merged_last, last)} | rest]

      range, merged_ranges ->
        [range | merged_ranges]
    end)
    |> Enum.reverse()
  end
end

UnicodeDifferencesUpdate.run(System.argv())
