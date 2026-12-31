defmodule HologramFeatureTests.RandTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Commons.KernelUtils
  alias HologramFeatureTests.RandPage

  # Runs the given function in a process of its own, so the seed it stores doesn't stay in the test
  # process's dictionary.
  defp on_server(fun) do
    fun
    |> Task.async()
    |> Task.await()
  end

  feature "a seed and draws in one action give the server's numbers", %{session: session} do
    expected =
      (&RandPage.seed_and_draw/0)
      |> on_server()
      |> KernelUtils.inspect()

    session
    |> visit(RandPage)
    |> click(button("Seed and draw"))
    |> assert_text(css("#result"), expected)
  end

  feature "draws in later actions continue from the seed kept in the state", %{session: session} do
    {first, second} =
      on_server(fn ->
        RandPage.seed()
        {RandPage.draw(), RandPage.draw()}
      end)

    session
    |> visit(RandPage)
    |> click(button("Store seed"))
    |> assert_text(css("#result"), ":seeded")
    |> click(button("Draw next"))
    |> assert_text(css("#result"), KernelUtils.inspect(first))
    |> click(button("Draw next"))
    |> assert_text(css("#result"), KernelUtils.inspect(second))
  end

  feature "an unseeded draw is in range", %{session: session} do
    session
    |> visit(RandPage)
    |> click(button("Draw unseeded"))
    |> assert_text(css("#result"), "true")
  end

  # :rand.shuffle/1 is new in OTP 29.
  if String.to_integer(System.otp_release()) >= 29 do
    feature "an unseeded shuffle works", %{session: session} do
      session
      |> visit(RandPage)
      |> click(button("Shuffle unseeded"))
      |> assert_text(css("#result"), "true")
    end
  end
end
