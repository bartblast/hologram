defmodule HologramFeatureTests.OtpTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.OtpPage

  feature "Agent", %{session: session} do
    session
    |> visit(OtpPage)
    |> click(button("Use agent"))
    |> assert_text(css("#result"), "{[1], :ok, [2, 1], :ok, false}")
  end

  feature "GenServer", %{session: session} do
    session
    |> visit(OtpPage)
    |> click(button("Use GenServer"))
    |> assert_text(css("#result"), "{1, :ok, 3, :ok, false}")
  end

  feature "GenServer with a global name", %{session: session} do
    session
    |> visit(OtpPage)
    |> click(button("Use global name"))
    |> assert_text(css("#result"), "{:ok, 3, true, :ok, :undefined}")
  end

  feature "global lock", %{session: session} do
    session
    |> visit(OtpPage)
    |> click(button("Use global lock"))
    |> assert_text(css("#result"), "{:aborted, true}")
  end

  feature "global name server", %{session: session} do
    session
    |> visit(OtpPage)
    |> click(button("Use name server"))
    |> assert_text(css("#result"), "{:ok, [], []}")
  end

  feature "Supervisor restarts a killed child", %{session: session} do
    session
    |> visit(OtpPage)
    |> click(button("Use supervisor"))
    |> assert_text(css("#result"), "{3, 1, false, :ok, false}")
  end
end
