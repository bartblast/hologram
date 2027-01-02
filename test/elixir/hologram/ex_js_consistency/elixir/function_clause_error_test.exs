defmodule Hologram.ExJsConsistency.Elixir.FunctionClauseErrorTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/function_clause_error_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  alias Hologram.Test.Fixtures.ExJsConsistency.Elixir.FunctionClauseError.Module1

  @moduletag :consistency

  @args [1, 2]

  @caller_frame {MyCaller, :my_caller, 0, []}

  @location [line: 3]

  defp assert_unchanged(stacktrace) do
    struct = build_struct()

    assert FunctionClauseError.blame(struct, stacktrace) == {struct, stacktrace}
  end

  defp blamed_node(match?, source) do
    %{match?: match?, node: Code.string_to_quoted!(source)}
  end

  defp build_struct(data \\ []) do
    struct!(%FunctionClauseError{module: MyModule, function: :my_fun, arity: 2}, data)
  end

  # Nests the operands the way the parser does, the first two deepest.
  defp chain(operator, operands) do
    Enum.reduce(operands, fn operand, acc -> {operator, [], [acc, operand]} end)
  end

  defp frame(module, function, arity_or_args) do
    {module, function, arity_or_args, @location}
  end

  defp message(struct), do: FunctionClauseError.message(struct)

  defp message_with_clauses(clauses, kind \\ :def) do
    message(build_struct(args: [:abc, 123], kind: kind, clauses: clauses))
  end

  # The clauses with each node's AST rendered, as the client has no ASTs.
  defp render_clauses(clauses) do
    for {params, guards} <- clauses do
      {Enum.map(params, &render_node/1), Enum.map(guards, &render_node/1)}
    end
  end

  defp render_node(%{match?: match?, node: node}), do: {match?, Macro.to_string(node)}

  describe "blame/2" do
    test "takes the args from a raising frame of the struct's function, giving the trace the arity" do
      stacktrace = [frame(MyModule, :my_fun, @args), @caller_frame]

      assert FunctionClauseError.blame(build_struct(), stacktrace) ==
               {build_struct(args: @args), [frame(MyModule, :my_fun, 2), @caller_frame]}
    end

    test "sets the clauses and the kind when the function's clauses are known" do
      struct = build_struct(module: Module1)

      {blamed_struct, _stacktrace} =
        FunctionClauseError.blame(struct, [frame(Module1, :my_fun, @args)])

      assert %{blamed_struct | clauses: nil} == %{struct | args: @args, kind: :def}

      assert render_clauses(blamed_struct.clauses) == [{[{true, "1"}, {true, "y"}], []}]
    end

    test "gives a private function's clauses the defp kind" do
      struct = build_struct(module: Module1, function: :my_private_fun)

      {blamed_struct, _stacktrace} =
        FunctionClauseError.blame(struct, [frame(Module1, :my_private_fun, @args)])

      assert blamed_struct.kind == :defp
    end

    test "leaves the pair unchanged when the raising frame is another module's" do
      assert_unchanged([frame(MyOtherModule, :my_fun, @args)])
    end

    test "leaves the pair unchanged when the raising frame is another function's" do
      assert_unchanged([frame(MyModule, :my_other_fun, @args)])
    end

    test "leaves the pair unchanged when the args don't match the arity" do
      assert_unchanged([frame(MyModule, :my_fun, [1])])
    end

    test "leaves the pair unchanged when the raising frame carries the bare arity" do
      assert_unchanged([frame(MyModule, :my_fun, 2)])
    end

    test "leaves the pair unchanged when the stacktrace is empty" do
      assert_unchanged([])
    end

    test "raises FunctionClauseError for a term that isn't a map with the struct's keys" do
      term = wrap_term(%{module: MyModule})

      error =
        try do
          FunctionClauseError.blame(term, [])
        rescue
          error in FunctionClauseError ->
            {blamed_error, _stacktrace} = Exception.blame(:error, error, __STACKTRACE__)
            blamed_error
        end

      # Without the attempted clauses, which the client doesn't have for a ported function.
      assert message(%{error | clauses: nil}) ==
               build_function_clause_error_msg("FunctionClauseError.blame/2", [term, []])
    end
  end

  describe "call with no matching clause" do
    test "args don't match the pattern" do
      expected_msg =
        build_function_clause_error_msg("#{inspect(Module1)}.my_public_fun/2", [1, 3], [
          "def my_public_fun(x, -2-)"
        ])

      arg = wrap_term(3)

      assert_error FunctionClauseError, expected_msg, fn -> Module1.my_public_fun(1, arg) end
    end

    test "guard raises" do
      expected_msg =
        build_function_clause_error_msg("#{inspect(Module1)}.my_guarded_fun/1", [[]], [
          "def my_guarded_fun(x) when -hd(x) === 1-"
        ])

      arg = wrap_term([])

      assert_error FunctionClauseError, expected_msg, fn -> Module1.my_guarded_fun(arg) end
    end

    test "anonymous function" do
      expected_msg =
        build_function_clause_error_msg("anonymous fn/1 in #{inspect(Module1)}.build_fun/0", [9])

      fun = wrap_term(Module1.build_fun())

      assert_error FunctionClauseError, expected_msg, fn -> fun.(9) end
    end
  end

  describe "message/1" do
    test "names no function when the struct has none" do
      assert message(%FunctionClauseError{}) == "no function clause matches"
    end

    test "names the function when the args are not known" do
      assert message(build_struct()) == "no function clause matching in MyModule.my_fun/2"
    end

    test "quotes a function name that doesn't read as an identifier" do
      assert message(build_struct(function: :"my fun")) ==
               ~s'no function clause matching in MyModule."my fun"/2'
    end

    test "lists the arguments given to the failed call" do
      assert message(build_struct(args: [:abc, 123])) ==
               "no function clause matching in MyModule.my_fun/2\n\nThe following arguments were given to MyModule.my_fun/2:\n\n    # 1\n    :abc\n\n    # 2\n    123\n"
    end

    test "keeps an argument holding a newline on one line" do
      assert message(build_struct(args: ["a\nb", 123])) ==
               ~s'no function clause matching in MyModule.my_fun/2\n\nThe following arguments were given to MyModule.my_fun/2:\n\n    # 1\n    "a\\nb"\n\n    # 2\n    123\n'
    end

    test "renders the attempted clauses, marking what didn't match" do
      clauses = [
        {[blamed_node(false, ":ok"), blamed_node(true, "y")], []},
        {[blamed_node(true, "x"), blamed_node(true, "y")], [blamed_node(false, "is_integer(x)")]}
      ]

      assert message_with_clauses(clauses) ==
               "no function clause matching in MyModule.my_fun/2\n\nThe following arguments were given to MyModule.my_fun/2:\n\n    # 1\n    :abc\n\n    # 2\n    123\n\nAttempted function clauses (showing 2 out of 2):\n\n    def my_fun(-:ok-, y)\n    def my_fun(x, y) when -is_integer(x)-\n"
    end

    test "renders a private function's clauses as defp" do
      clauses = [{[blamed_node(true, "x"), blamed_node(true, "y")], []}]

      text = message_with_clauses(clauses, :defp)

      assert String.ends_with?(text, "    defp my_fun(x, y)\n")
    end

    test "renders each guard of a multi-guard clause" do
      guards = [blamed_node(false, "is_integer(x)"), blamed_node(true, "is_atom(x)")]
      clauses = [{[blamed_node(true, "x"), blamed_node(true, "y")], guards}]

      text = message_with_clauses(clauses)

      assert String.ends_with?(
               text,
               "    def my_fun(x, y) when -is_integer(x)- when is_atom(x)\n"
             )
    end

    test "keeps a chain of ands nested in a chain of ors unparenthesized" do
      guard =
        chain(:or, [
          blamed_node(false, "x == :infinity"),
          chain(:and, [
            blamed_node(true, "is_integer(x)"),
            blamed_node(false, "x >= 0"),
            blamed_node(true, "x < 9")
          ]),
          blamed_node(false, "is_nil(x)")
        ])

      clauses = [{[blamed_node(true, "x"), blamed_node(true, "y")], [guard]}]

      text = message_with_clauses(clauses)

      assert String.ends_with?(
               text,
               "    def my_fun(x, y) when -x == :infinity- or is_integer(x) and -x >= 0- and x < 9 or -is_nil(x)-\n"
             )
    end

    test "parenthesizes a chain of ors nested in a chain of ands" do
      guard =
        chain(:and, [
          chain(:or, [
            blamed_node(true, "is_integer(x)"),
            blamed_node(false, "is_atom(x)"),
            blamed_node(false, "is_nil(x)")
          ]),
          blamed_node(false, "x >= 0"),
          blamed_node(true, "x < 9")
        ])

      clauses = [{[blamed_node(true, "x"), blamed_node(true, "y")], [guard]}]

      text = message_with_clauses(clauses)

      assert String.ends_with?(
               text,
               "    def my_fun(x, y) when (is_integer(x) or -is_atom(x)- or -is_nil(x)-) and -x >= 0- and x < 9\n"
             )
    end

    test "renders a chain of 5,000 operands" do
      sources = Enum.map(0..4_999, &"x === #{&1}")
      guard = chain(:or, Enum.map(sources, &blamed_node(false, &1)))
      clauses = [{[blamed_node(true, "x"), blamed_node(true, "y")], [guard]}]

      expected_guard = Enum.map_join(sources, " or ", &"-#{&1}-")

      text = message_with_clauses(clauses)

      assert String.ends_with?(text, "    def my_fun(x, y) when #{expected_guard}\n")
    end

    test "renders the operands of a chain side by side" do
      guard =
        chain(:or, [
          blamed_node(false, "x === 1"),
          blamed_node(true, "x === 2"),
          blamed_node(false, "x === 3")
        ])

      clauses = [{[blamed_node(true, "x"), blamed_node(true, "y")], [guard]}]

      text = message_with_clauses(clauses)

      assert String.ends_with?(
               text,
               "    def my_fun(x, y) when -x === 1- or x === 2 or -x === 3-\n"
             )
    end

    test "counts out a single clause beyond the limit" do
      clause = {[blamed_node(true, "x"), blamed_node(true, "y")], []}

      text =
        clause
        |> List.duplicate(11)
        |> message_with_clauses()

      assert text =~ "Attempted function clauses (showing 10 out of 11):"
      assert String.ends_with?(text, "    ...\n    (1 clause not shown)\n")
    end

    test "counts out multiple clauses beyond the limit" do
      clause = {[blamed_node(true, "x"), blamed_node(true, "y")], []}

      text =
        clause
        |> List.duplicate(12)
        |> message_with_clauses()

      assert text =~ "Attempted function clauses (showing 10 out of 12):"
      assert String.ends_with?(text, "    ...\n    (2 clauses not shown)\n")
    end
  end
end
