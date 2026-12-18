defmodule HologramFeatureTests.CompiledErlangTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Commons.KernelUtils
  alias HologramFeatureTests.CompiledErlangPage

  feature "an Erlang module of the app runs in the browser", %{session: session} do
    session
    |> visit(CompiledErlangPage)
    |> click(button("Run app module"))
    |> assert_text(css("#result"), "{18, [3, 6, 9]}")
  end

  feature "an OTP module without a hand-written port runs in the browser", %{session: session} do
    session
    |> visit(CompiledErlangPage)
    |> click(button("Run OTP module"))
    |> assert_text(css("#result"), "[1, 2, 3]")
  end

  feature "Unicode functions compiled from bytecode give the server's results", %{
    session: session
  } do
    expected = KernelUtils.inspect(CompiledErlangPage.unicode_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run Unicode"))
    |> assert_text(css("#result"), expected)
  end
end
