defmodule HologramFeatureTests.NonUtf8BinaryTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.NonUtf8BinaryPage

  # The first click re-renders the page on the client, whose inspect of the binary caches that its
  # text isn't valid UTF-8, so the action after it runs on that binary.
  defp render_on_client(session) do
    session
    |> visit(NonUtf8BinaryPage)
    |> click(button("Render"))
    |> assert_text(css("#renders"), "1")
  end

  feature ":binary.copy/2", %{session: session} do
    session
    |> render_on_client()
    |> click(button("Copy"))
    |> assert_text(css("#result"), "[255, 254, 255, 254]")
  end

  feature "<> operator", %{session: session} do
    session
    |> render_on_client()
    |> click(button("Concat"))
    |> assert_text(css("#result"), "[255, 254, 97]")
  end

  feature "String.downcase/1", %{session: session} do
    session
    |> render_on_client()
    |> click(button("Downcase"))
    |> assert_text(css("#result"), "[255, 254]")
  end

  feature "String.upcase/1", %{session: session} do
    session
    |> render_on_client()
    |> click(button("Upcase"))
    |> assert_text(css("#result"), "[255, 254]")
  end

  feature "String.trim/1", %{session: session} do
    session
    |> render_on_client()
    |> click(button("Trim"))
    |> assert_text(css("#result"), "[255, 254]")
  end

  feature "String.contains?/2", %{session: session} do
    session
    |> render_on_client()
    |> click(button("Contains"))
    |> assert_text(css("#result"), "false")
  end

  feature "String.replace/3", %{session: session} do
    session
    |> render_on_client()
    |> click(button("Replace"))
    |> assert_text(css("#result"), "[255, 254]")
  end

  feature ":string.titlecase/1", %{session: session} do
    session
    |> render_on_client()
    |> click(button("Titlecase"))
    |> assert_text(css("#result"), "[~c\"Ff\", <<255, 254>>]")
  end
end
