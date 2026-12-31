defmodule HologramFeatureTests.RegularExpressionsTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.RegularExpressionsPage

  feature "backtracking verbs", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='backtracking verbs']"))
    |> assert_text(
      css("#result"),
      inspect([
        ["ac"],
        ["ac"],
        ["ac"],
        ["ac"],
        ["ab"],
        ["ab"],
        ["a"],
        ["a"],
        ["a"],
        ["a"],
        nil,
        nil,
        {:error, {~c"(*VERB) not recognized or malformed", 23}}
      ])
    )
  end

  feature "character classes", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='character classes']"))
    |> assert_text(
      css("#result"),
      inspect([["b"], ["b"], ["b"], ["b"], [{3, 1}], [{3, 1}]])
    )
  end

  feature "client run options", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='client run options']"))
    |> assert_text(
      css("#result"),
      inspect([
        {:match, [[~c"a"]]},
        {:match, [{0, 2}]},
        "argument error",
        :nomatch,
        {:match, ["é"]},
        {:match, ["é"]}
      ])
    )
  end

  feature "client-sent regex", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='client-sent regex']"))
    |> assert_text(css("#result"), inspect(["gggh"]))
  end

  feature "conditions and group names", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='conditions and group names']"))
    |> assert_text(
      css("#result"),
      inspect([{:match, [{0, 2}, {0, 1}]}, [{0, 1}, {0, 1}]])
    )
  end

  feature "dynamic compilation", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='dynamic compilation']"))
    |> assert_text(css("#result"), inspect(["bb"]))
  end

  feature "empty matches inside a character", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='empty matches inside a character']"))
    |> assert_text(
      css("#result"),
      inspect([
        ["", <<195>>, <<169>>, "a", ""],
        ["", <<195>>, <<169>>, "a", ""],
        [[{0, 0}]],
        [[{0, 0}]]
      ])
    )
  end

  feature "escapes and group references", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='escapes and group references']"))
    |> assert_text(
      css("#result"),
      inspect([
        {:match, [{0, 11}]},
        [{0, 11}],
        {:match, [{0, 1}]},
        {:match, [{0, 3}, {0, 1}, {1, 1}]},
        {:match, [{0, 2}]},
        [[<<195>>], [<<169>>], ["a"]],
        [[{1, 0}], [{2, 0}], [{3, 0}], [{4, 0}]],
        "> a\n> b\n"
      ])
    )
  end

  feature "extended character classes", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='extended character classes']"))
    |> assert_text(css("#result"), inspect([["a"], nil, ["a"], nil]))
  end

  feature "import of another version", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='import of another version']"))
    |> assert_text(css("#result"), inspect([{:match, [{0, 8}]}, :nomatch]))
  end

  feature "initial state regex", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='initial state regex']"))
    |> assert_text(css("#result"), inspect(["iij"]))
  end

  feature "inline case changes", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='inline case changes']"))
    |> assert_text(
      css("#result"),
      inspect([["FOO"], [".JPG", "JPG"], ["xB", "B"], ["a"]])
    )
  end

  feature "long texts", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='long texts']"))
    |> assert_text(
      css("#result"),
      inspect([
        [{0, 1_000}],
        [{0, 1_001}, {999, 1}],
        [{0, 3_000}, {2_997, 3}],
        [{0, 1_002}, {0, 1_002}],
        [{0, 2_000}, {0, 2_000}]
      ])
    )
  end

  feature "lookbehind with an offset", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='lookbehind with an offset']"))
    |> assert_text(css("#result"), inspect([nil, nil, [{2, 1}], [{1, 1}]]))
  end

  feature "match limit", %{session: session} do
    # Before 1.20 Elixir takes a match that reaches the limit as no match.
    match_result =
      if Version.match?(System.version(), ">= 1.20.0"), do: :limit_error, else: false

    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='match limit']"))
    |> assert_text(
      css("#result"),
      inspect([match_result, match_result, {:error, :match_limit}])
    )
  end

  feature "match operator", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='match operator']"))
    |> assert_text(css("#result"), inspect(true))
  end

  feature "named captures", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='named captures']"))
    |> assert_text(css("#result"), inspect(%{"number" => "42"}))
  end

  feature "nested groups far over limit", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='nested groups far over limit']"))
    |> assert_text(
      css("#result"),
      inspect({:error, {~c"(?| and/or (?J: or (?x: parentheses are too deeply nested", 1127}})
    )
  end

  feature "nested groups just over limit", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='nested groups just over limit']"))
    |> assert_text(
      css("#result"),
      inspect({:error, {~c"(?| and/or (?J: or (?x: parentheses are too deeply nested", 1127}})
    )
  end

  feature "option scope and quantifier mode", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='option scope and quantifier mode']"))
    |> assert_text(css("#result"), inspect([["a b"], ["a b"], ["a"], ["a"]]))
  end

  feature "pcre2 version", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='pcre2 version']"))
    |> assert_text(css("#result"), inspect({:re.version(), ["a"]}))
  end

  feature "regex match?", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='regex match?']"))
    |> assert_text(css("#result"), inspect(false))
  end

  feature "regex replace", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='regex replace']"))
    |> assert_text(css("#result"), inspect("aXc"))
  end

  feature "regex run", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='regex run']"))
    |> assert_text(css("#result"), inspect(["abb", "bb"]))
  end

  feature "regex scan", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='regex scan']"))
    |> assert_text(css("#result"), inspect([["1"], ["3"]]))
  end

  feature "regex split", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='regex split']"))
    |> assert_text(css("#result"), inspect(["1", "2", "3"]))
  end

  feature "repeated groups and lookarounds", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='repeated groups and lookarounds']"))
    |> assert_text(
      css("#result"),
      inspect([
        [{0, 5}, {0, 2}, {3, 2}],
        [{0, 0}, {0, 0}],
        [{0, 2}],
        [{1, 1}],
        [{0, 1}, {0, 1}],
        [{0, 0}]
      ])
    )
  end

  feature "server-sent regex", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='server-sent regex']"))
    |> assert_text(css("#result"), inspect(["eef"]))
  end

  feature "unicode property escape", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='unicode property escape']"))
    |> assert_text(css("#result"), inspect(["zażółć"]))
  end

  feature "unicode property in a fixed regex", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='unicode property in a fixed regex']"))
    |> assert_text(css("#result"), inspect(["12"]))
  end

  feature "unicode property in a regex from a string", %{session: session} do
    session
    |> visit(RegularExpressionsPage)
    |> click(css("button[id='unicode property in a regex from a string']"))
    |> assert_text(css("#result"), inspect(["αβ1"]))
  end
end
