defmodule HologramFeatureTests.CodeEvaluationTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CodeEvaluationPage

  defp evaluate(session, code) do
    session
    |> fill_in(css("#code"), with: code)
    |> click(button("Run"))
  end

  feature "code gives its value", %{session: session} do
    session
    |> visit(CodeEvaluationPage)
    |> evaluate(~s([1, 2.5, :a, "b"]))
    |> assert_text(css("#result"), ~s({[1, 2.5, :a, "b"], [n: 5]}))
  end

  feature "code reads the given binding and adds to it", %{session: session} do
    session
    |> visit(CodeEvaluationPage)
    |> evaluate("m = n * 2; m + 1")
    |> assert_text(css("#result"), "{11, [n: 5, m: 10]}")
  end

  feature "code uses the macros of Kernel", %{session: session} do
    session
    |> visit(CodeEvaluationPage)
    |> evaluate("if 1 in [1, 2], do: :yes")
    |> assert_text(css("#result"), "{:yes, [n: 5]}")
  end

  feature "a compile error is printed and raised", %{session: session} do
    session
    |> visit(CodeEvaluationPage)
    |> record_console("error")
    |> evaluate("x + 1")
    |> assert_text(
      css("#result"),
      ~s|{CompileError, "nofile: cannot compile file (errors have been logged)"}|
    )
    |> await_script_result("return globalThis.__printed;", [
      [~s(error: undefined variable "x"\n└─ nofile:1\n)]
    ])
  end

  feature "a call to a module that doesn't exist names the function", %{session: session} do
    session
    |> visit(CodeEvaluationPage)
    |> evaluate("Foo.bar()")
    |> assert_text(
      css("#result"),
      ~s|{UndefinedFunctionError, "function Foo.bar/0 is undefined (module Foo is not available)|
    )
  end
end
