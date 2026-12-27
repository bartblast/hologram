defmodule HologramFeatureTests.StringPatternsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.StringPatternsPage

  describe "String.replace/3" do
    feature "list pattern", %{session: session} do
      session
      |> visit(StringPatternsPage)
      |> click(button("Replace list"))
      |> assert_text(css("#result"), ~s/"a+b++c"/)
    end

    feature "empty pattern", %{session: session} do
      session
      |> visit(StringPatternsPage)
      |> click(button("Replace empty"))
      |> assert_text(css("#result"), ~s/"+a+-+b+é+-+c+"/)
    end

    feature "regex pattern", %{session: session} do
      session
      |> visit(StringPatternsPage)
      |> click(button("Replace regex"))
      |> assert_text(css("#result"), ~s/"a+[b]é+[c]"/)
    end

    feature "compiled pattern", %{session: session} do
      session
      |> visit(StringPatternsPage)
      |> click(button("Replace compiled"))
      |> assert_text(css("#result"), ~s/"a+b++c"/)
    end

    feature "function replacement", %{session: session} do
      session
      |> visit(StringPatternsPage)
      |> click(button("Replace with function"))
      |> assert_text(css("#result"), ~s/"a+-+b+é++-+c"/)
    end

    feature "function replacement that awaits a task", %{session: session} do
      session
      |> visit(StringPatternsPage)
      |> click(button("Replace with waiting function"))
      |> assert_text(css("#result"), ~s/"a11b1211c"/)
    end

    feature "invalid replacement", %{session: session} do
      expected_msg =
        build_function_clause_error_msg(
          "String.replace/4",
          ["a-bé-c", ["-", "é"], :invalid, []],
          [
            "def replace(subject, pattern, replacement, options) when is_binary(subject) and (-is_binary(replacement)- or -is_function(replacement, 1)-) and is_list(options)"
          ]
        )

      assert_client_error session, FunctionClauseError, expected_msg, fn ->
        session
        |> visit(StringPatternsPage)
        |> click(button("Replace with invalid"))
      end
    end
  end

  feature "String.contains?/2 with a compiled pattern", %{session: session} do
    session
    |> visit(StringPatternsPage)
    |> click(button("Contains compiled"))
    |> assert_text(css("#result"), "{true, false}")
  end
end
