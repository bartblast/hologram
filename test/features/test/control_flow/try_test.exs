defmodule HologramFeatureTests.ControlFlow.TryTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Commons.KernelUtils
  alias HologramFeatureTests.ControlFlow.TryPage

  describe "rescue clauses" do
    feature "without a module", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Rescue without a module"))
      |> assert_text(css("#result"), ":rescued_any")
    end

    feature "with a single module", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Rescue with a single module"))
      |> assert_text(css("#result"), ~s/{:rescued_single, "my message"}/)
    end

    feature "with multiple modules", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Rescue with multiple modules"))
      |> assert_text(css("#result"), ~s/{:rescued_multiple, "my message"}/)
    end

    feature "unmatched module re-raises", %{session: session} do
      assert_client_error session,
                          RuntimeError,
                          "my message",
                          fn ->
                            session
                            |> visit(TryPage)
                            |> click(button("Rescue unmatched module"))
                          end
    end

    feature "bare reason is normalized into an exception struct", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Rescue bare reason"))
      |> assert_text(css("#result"), ~s/{:rescued_normalized, "argument error"}/)
    end

    feature "bare reason normalized with the stacktrace", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Rescue reason with stacktrace"))
      |> assert_text(css("#result"), ~S(* 1st argument: not an atom\n"))
    end

    feature "bare reason normalized without the stacktrace", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Rescue reason without stacktrace"))
      |> assert_text(css("#result"), ~s("Erlang error: :enoent"))
    end

    feature "reraise re-raises the rescued exception", %{session: session} do
      assert_client_error session,
                          ArgumentError,
                          "my message",
                          fn ->
                            session
                            |> visit(TryPage)
                            |> click(button("Rescue reraise"))
                          end
    end
  end

  describe "catch clauses" do
    feature "throw kind", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch throw"))
      |> assert_text(css("#result"), ~s/{:caught_throw, "my value"}/)
    end

    feature "exit kind", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch exit"))
      |> assert_text(css("#result"), ~s/{:caught_exit, "my reason"}/)
    end

    feature "error kind", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch error"))
      |> assert_text(css("#result"), ~s/{:caught_error, "my message"}/)
    end

    feature "unmatched kind re-raises", %{session: session} do
      assert_client_error session,
                          RuntimeError,
                          "my message",
                          fn ->
                            session
                            |> visit(TryPage)
                            |> click(button("Catch unmatched kind"))
                          end
    end

    feature "matches a struct pattern value", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch struct throw"))
      |> assert_text(css("#result"), "{:caught, 1}")
    end

    feature "raw undef reason", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch undef"))
      |> assert_text(css("#result"), ":caught_undef")
    end

    feature "raw badfun reason", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch badfun"))
      |> assert_text(css("#result"), "{:caught_badfun, :not_a_fun}")
    end

    feature "raw badarity reason", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch badarity"))
      |> assert_text(css("#result"), "{:caught_badarity, [1, 2]}")
    end

    feature "raw badmap reason", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch badmap"))
      |> assert_text(css("#result"), "{:caught_badmap, :not_a_map}")
    end

    feature "raw function_clause reason from a ported function", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch function_clause"))
      |> assert_text(css("#result"), ":caught_function_clause")
    end

    feature "raw function_clause reason from an Elixir function", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch Elixir function_clause"))
      |> assert_text(css("#result"), ":caught_elixir_function_clause")
    end

    feature "raw function_clause reason from an anonymous function", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch anonymous function_clause"))
      |> assert_text(css("#result"), ":caught_anonymous_function_clause")
    end

    feature "moves on to the next clause when a guard raises", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Catch raising guard"))
      |> assert_text(css("#result"), ":second")
    end

    feature "re-raises the original when a guard raises and no other clause matches", %{
      session: session
    } do
      session
      |> visit(TryPage)
      |> click(button("Catch unmatched after raising guard"))
      |> assert_text(css("#result"), "{:rethrown, []}")
    end
  end

  describe "function clause errors" do
    feature "rescue gets the normalized struct", %{session: session} do
      expected =
        ~s/{FunctionClauseError, :lists, :sort, 1, "no function clause matching in :lists.sort\/1"}/

      session
      |> visit(TryPage)
      |> click(button("Rescue function_clause"))
      |> assert_text(css("#result"), expected)
    end

    feature "blame lists the args", %{session: session} do
      # The page renders the message's runs of spaces as one.
      expected =
        {:blamed, build_function_clause_error_msg(":lists.sort/1", [:not_a_list])}
        |> inspect()
        |> String.replace(~r/ +/, " ")

      session
      |> visit(TryPage)
      |> click(button("Blame function_clause"))
      |> assert_text(css("#result"), expected)
    end

    feature "uncaught one from a ported function lists the args and attempted clauses", %{
      session: session
    } do
      assert_client_error session,
                          FunctionClauseError,
                          build_function_clause_error_msg(
                            "String.trim/1",
                            [:not_a_string],
                            ["def trim(string) when -is_binary(string)-"]
                          ),
                          fn ->
                            session
                            |> visit(TryPage)
                            |> click(button("Raise function_clause"))
                          end
    end
  end

  describe "__STACKTRACE__" do
    # The line `raise "boom"` sits on in app/pages/control_flow/try_page.ex.
    @raise_line 525

    # The line `raise "bang"` sits on in app/pages/control_flow/try_page.ex -
    # the raise site reraise has to preserve, not the clause re-raising it.
    @reraise_line 409

    feature "holds the frame the error was raised in", %{session: session} do
      expected =
        "{:stacktrace, [{#{inspect(TryPage)}, :action, 3, " <>
          ~s([file: ~c"app/pages/control_flow/try_page.ex", ) <>
          "line: #{@raise_line}, error_info: %{module: Exception}]}]}"

      session
      |> visit(TryPage)
      |> click(button("Stacktrace"))
      |> assert_text(css("#result"), expected)
    end

    feature "reraise preserves the frame of the original raise site", %{session: session} do
      expected =
        "{:reraise_stacktrace, [{#{inspect(TryPage)}, :action, 3, " <>
          ~s([file: ~c"app/pages/control_flow/try_page.ex", ) <>
          "line: #{@reraise_line}, error_info: %{module: Exception}]}]}"

      session
      |> visit(TryPage)
      |> click(button("Reraise stacktrace"))
      |> assert_text(css("#result"), expected)
    end
  end

  feature "an Erlang error raised again keeps its message", %{session: session} do
    expected = TryPage.caught_reason_message()

    assert expected =~ "you attempted to apply a function named :foo on %{a: 1}"

    session
    |> visit(TryPage)
    |> click(button("Raise caught reason"))
    |> assert_text(css("#result"), KernelUtils.inspect(expected))
  end

  describe "else clauses" do
    feature "matches the do result", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Else with a match"))
      |> assert_text(css("#result"), ":else_two")
    end

    feature "moves on to the next clause when a guard raises", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Else with a raising guard"))
      |> assert_text(css("#result"), ":second")
    end

    feature "raises TryClauseError when no clause matches", %{session: session} do
      assert_client_error session,
                          TryClauseError,
                          "no try clause matching:\n\n    :no_match\n",
                          fn ->
                            session
                            |> visit(TryPage)
                            |> click(button("Else without a match"))
                          end
    end

    feature "matches a struct pattern", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Else with a struct pattern"))
      |> assert_text(css("#result"), "{:else_matched, 2}")
    end
  end

  describe "after block" do
    feature "keeps the do result", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("After keeps result"))
      |> assert_text(css("#result"), ":body_result")
    end

    feature "runs on the success path", %{session: session} do
      assert_client_error session,
                          RuntimeError,
                          "after ran",
                          fn ->
                            session
                            |> visit(TryPage)
                            |> click(button("After runs on success"))
                          end
    end

    feature "runs on the failure path", %{session: session} do
      assert_client_error session,
                          RuntimeError,
                          "after ran",
                          fn ->
                            session
                            |> visit(TryPage)
                            |> click(button("After runs on failure"))
                          end
    end
  end

  describe "variable scoping" do
    feature "do block bindings do not leak", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Do block vars do not leak"))
      |> assert_text(css("#result"), "{1, 2}")
    end

    feature "clause bindings do not leak", %{session: session} do
      session
      |> visit(TryPage)
      |> click(button("Clause vars do not leak"))
      |> assert_text(css("#result"), "{1, 2}")
    end
  end
end
