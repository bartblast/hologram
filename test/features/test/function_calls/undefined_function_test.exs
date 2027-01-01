defmodule HologramFeatureTests.FunctionCalls.UndefinedFunctionTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.FunctionCalls.UndefinedFunctionPage
  alias HologramFeatureTests.ModuleFixture1
  alias HologramFeatureTests.NonexistentModule

  defp assert_result(session, button_text, expected) do
    session
    |> visit(UndefinedFunctionPage)
    |> click(button(button_text))
    |> assert_text(css("#result"), inspect(expected))
  end

  describe "module with an undefined function handler" do
    feature "direct call", %{session: session} do
      assert_result(session, "Direct call", {:handled, :missing, [1]})
    end

    feature "apply/3", %{session: session} do
      assert_result(session, "Call through apply", {:handled, :missing, [1, 2]})
    end

    feature "capture", %{session: session} do
      assert_result(session, "Capture", [{:handled, :missing, [1]}, {:handled, :missing, [2]}])
    end

    feature "private function called from another module", %{session: session} do
      assert_result(session, "Private function", {:handled, :private_fun, [1]})
    end

    feature "private function called from its own module", %{session: session} do
      assert_result(session, "Local call of a private one", {:private, 1})
    end

    feature "handler that waits for a message", %{session: session} do
      assert_result(session, "Waiting handler", {:handled_after_wait, [1]})
    end
  end

  feature "module without a handler", %{session: session} do
    message = "function #{inspect(ModuleFixture1)}.missing/1 is undefined or private"

    assert_result(session, "No handler", {{1, 2}, message})
  end

  describe "process with an error handler" do
    feature "missing function", %{session: session} do
      expected = {:handled, ModuleFixture1, :missing, [1]}

      assert_result(session, "Process, missing function", expected)
    end

    feature "missing module", %{session: session} do
      expected = {:handled, NonexistentModule, :missing, [1]}

      assert_result(session, "Process, missing module", expected)
    end

    feature "handler that waits for a message", %{session: session} do
      expected = {:handled_after_wait, ModuleFixture1, [1]}

      assert_result(session, "Process, handler that waits", expected)
    end

    feature "handler that waits for a message, missing module", %{session: session} do
      expected = {:handled_after_wait, NonexistentModule, [1]}

      assert_result(session, "Process, waiting for a missing one", expected)
    end
  end
end
