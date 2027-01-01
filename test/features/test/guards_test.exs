defmodule HologramFeatureTests.GuardsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.GuardsPage

  describe "anonymous function" do
    feature "single guard", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Anonymous function - single guard"))
      |> assert_text(css("#result"), ":b")
    end

    feature "multiple guards", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Anonymous function - multiple guards"))
      |> assert_text(css("#result"), ":c")
    end
  end

  describe "case expression" do
    feature "single guard", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Case expression - single guard"))
      |> assert_text(css("#result"), ":b")
    end

    feature "multiple guards", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Case expression - multiple guards"))
      |> assert_text(css("#result"), ":c")
    end
  end

  describe "private function" do
    feature "single guard", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Private function - single guard"))
      |> assert_text(css("#result"), ":b")
    end

    feature "multiple guards", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Private function - multiple guards"))
      |> assert_text(css("#result"), ":c")
    end
  end

  describe "public function" do
    feature "single guard", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Public function - single guard"))
      |> assert_text(css("#result"), ":b")
    end

    feature "multiple guards", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Public function - multiple guards"))
      |> assert_text(css("#result"), ":c")
    end
  end

  # The same guards are compared with the server in the "guard bifs with fail labels" and "andalso and
  # orelse in guards" tests of test/elixir/hologram/compiler/bytecode/instructions/calls_test.exs.
  # Raising guards of with, try and comprehensions are covered in with_test.exs, try_test.exs
  # and comprehension_test.exs in test/features/test/control_flow.
  describe "guard that raises" do
    feature "anonymous function moves on to the next clause", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Raising guard - anonymous function"))
      |> assert_text(css("#result"), ":second")
    end

    feature "case expression moves on to the next clause", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Raising guard - case expression"))
      |> assert_text(css("#result"), ":second")
    end

    feature "moves on to the next clause when the guard reads a field of nil", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Raising guard - field of nil"))
      |> assert_text(css("#result"), ":second")
    end

    feature "public function moves on to the next clause", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Raising guard - function next clause"))
      |> assert_text(css("#result"), ":second")
    end

    feature "public function moves on to the next guard of the clause", %{session: session} do
      session
      |> visit(GuardsPage)
      |> click(button("Raising guard - function next guard"))
      |> assert_text(css("#result"), ":first")
    end

    feature "moves on to the next clause when the left side of and is not a boolean", %{
      session: session
    } do
      session
      |> visit(GuardsPage)
      |> click(button("Raising guard - non-boolean left side of and"))
      |> assert_text(css("#result"), ":second")
    end

    feature "moves on to the next clause when the left side of or is not a boolean", %{
      session: session
    } do
      session
      |> visit(GuardsPage)
      |> click(button("Raising guard - non-boolean left side of or"))
      |> assert_text(css("#result"), ":second")
    end
  end
end
