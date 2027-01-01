defmodule HologramFeatureTests.CompiledElixirTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Commons.KernelUtils
  alias HologramFeatureTests.CompiledElixirPage

  feature "String.upcase/2 gives the server's results in each mode", %{session: session} do
    expected = KernelUtils.inspect(CompiledElixirPage.upcase_modes_result())

    session
    |> visit(CompiledElixirPage)
    |> click(button("Run upcase modes"))
    |> assert_text(css("#result"), expected)
  end

  feature "String.downcase/2 gives the server's results in each mode", %{session: session} do
    expected = KernelUtils.inspect(CompiledElixirPage.downcase_modes_result())

    session
    |> visit(CompiledElixirPage)
    |> click(button("Run downcase modes"))
    |> assert_text(css("#result"), expected)
  end

  feature "String.downcase/1 gives the server's result for a capital sigma at the end of a word",
          %{session: session} do
    expected = KernelUtils.inspect(CompiledElixirPage.downcase_result())

    session
    |> visit(CompiledElixirPage)
    |> click(button("Run downcase/1"))
    |> assert_text(css("#result"), expected)
  end

  feature "String.trim/1 gives the server's results for U+FEFF and U+0085", %{session: session} do
    expected = KernelUtils.inspect(CompiledElixirPage.trim_result())

    session
    |> visit(CompiledElixirPage)
    |> click(button("Run trim/1"))
    |> assert_text(css("#result"), expected)
  end

  feature "a binary comprehension of the standard library", %{session: session} do
    session
    |> visit(CompiledElixirPage)
    |> click(button("Run URI encode"))
    |> assert_text(css("#result"), ~s/"a%20%C3%A9\/%C5%BC"/)
  end

  feature "URI.parse/1 gives the server's results, with the default port of the scheme", %{
    session: session
  } do
    expected = KernelUtils.inspect(CompiledElixirPage.uri_parse_result())

    session
    |> visit(CompiledElixirPage)
    |> click(button("Run URI parse"))
    |> assert_text(css("#result"), expected)
  end

  feature "comprehensions that build a binary and a bitstring", %{session: session} do
    expected = KernelUtils.inspect(CompiledElixirPage.binary_comprehensions_result())

    session
    |> visit(CompiledElixirPage)
    |> click(button("Run binary comprehensions"))
    |> assert_text(css("#result"), expected)
  end

  feature "list functions give the server's results on 50,000 items in an action that waits", %{
    session: session
  } do
    expected = KernelUtils.inspect(CompiledElixirPage.long_lists_result())

    session
    |> visit(CompiledElixirPage)
    |> click(button("Run list functions after waiting"))
    |> assert_text(css("#result"), expected)
  end

  feature "functions named the same but for an @async ending", %{session: session} do
    session
    |> visit(CompiledElixirPage)
    |> click(button("Run functions named alike"))
    |> assert_text(
      css("#result"),
      "{{:echo, 1}, {:echo_async, 2}, {:echo, 3}, {:echo_async, 4}}"
    )
  end

  feature "Macro.inspect_atom/3 with an escape function that awaits a task", %{session: session} do
    session
    |> visit(CompiledElixirPage)
    |> click(button("Run awaiting escape"))
    |> assert_text(css("#result"), KernelUtils.inspect(~s/:"escaped a b"/))
  end

  feature "message of an error whose formatter awaits a task", %{session: session} do
    session
    |> visit(CompiledElixirPage)
    |> click(button("Run awaiting formatter"))
    |> assert_text(css("#result"), ~s("errors were found at the given arguments: not a number"))
  end

  feature "evaluated code that waits for a message", %{session: session} do
    session
    |> visit(CompiledElixirPage)
    |> click(button("Run waiting evaluated code"))
    |> assert_text(css("#result"), "{43, [n: 1]}")
  end

  describe "dot without parentheses" do
    feature "reads a map's field", %{session: session} do
      session
      |> visit(CompiledElixirPage)
      |> click(button("Read field"))
      |> assert_text(css("#result"), "{:read, 7}")
    end

    feature "raises KeyError for a missing key", %{session: session} do
      assert_client_error session, KeyError, build_key_error_msg(:message, %{a: 1}), fn ->
        session
        |> visit(CompiledElixirPage)
        |> click(button("Read missing field"))
      end
    end

    feature "waits for a module's function that awaits a task", %{session: session} do
      session
      |> visit(CompiledElixirPage)
      |> click(button("Read awaiting function"))
      |> assert_text(css("#result"), "{:read, 42}")
    end
  end
end
