defmodule HologramFeatureTests.ExternalTermFormatTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ExternalTermFormatPage

  feature "the server decodes a term of mixed types the browser encoded", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Encode mixed term"))
    |> assert_text(css("#result"), "true")
  end

  feature "the browser encodes a large map with :deterministic to the server's bytes", %{
    session: session
  } do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Encode large map"))
    |> assert_text(css("#result"), "true")
  end

  feature "the server decodes a term the browser compressed", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Encode compressed"))
    |> assert_text(css("#result"), "{true, true}")
  end

  feature "the browser decodes a term the server compressed", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Decode compressed"))
    |> assert_text(css("#result"), "{true, true}")
  end

  feature "the browser calls a capture it decoded", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Call decoded capture"))
    |> assert_text(css("#result"), "{2, 42}")
  end

  feature "the server reads a capture the browser decoded", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Send decoded capture"))
    |> assert_text(css("#result"), "true")
  end

  feature "the browser calls a fun it decoded from the server's bytes", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Call decoded fun"))
    |> assert_text(css("#result"), "{11, true, true}")
  end

  feature "the server calls a fun the browser encoded", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Send encoded fun"))
    |> assert_text(css("#result"), "{11, true}")
  end

  feature "a decoded fun whose code isn't in the bundle raises UndefinedFunctionError", %{
    session: session
  } do
    fun = :hologram_feature_tests_unbundled_funs.multiplier(2)
    {:uniq, uniq} = :erlang.fun_info(fun, :uniq)

    expected =
      ~s({"#Function<0.#{uniq}/1 in :hologram_feature_tests_unbundled_funs>", UndefinedFunctionError})

    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Call unbundled fun"))
    |> assert_text(css("#result"), expected)
  end

  feature "a decoded fun of another module version raises BadFunctionError", %{session: session} do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Call other version fun"))
    |> assert_text(css("#result"), "BadFunctionError")
  end

  feature "a fun made in a module with hidden server-only defaults has the server's new_uniq", %{
    session: session
  } do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Check voucher fun new_uniq"))
    |> assert_text(css("#result"), "true")
  end

  feature "the browser calls a decoded fun of a module with hidden server-only defaults", %{
    session: session
  } do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Call voucher fun"))
    |> assert_text(css("#result"), ~s({"alpha", true}))
  end

  # The browser's version of the fun's code differs, since a hidden default picks another branch.
  feature "a decoded fun whose code differs in the browser raises UndefinedFunctionError", %{
    session: session
  } do
    assert :hologram_feature_tests_voucher_builder.brancher(:x, :y).(1) == {:x, :y, 1}

    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Call brancher fun"))
    |> assert_text(css("#result"), "{{:y, 2, 1}, UndefinedFunctionError}")
  end

  feature "references that differ only by a zero ID word are one term in the browser", %{
    session: session
  } do
    session
    |> visit(ExternalTermFormatPage)
    |> click(button("Compare references"))
    |> assert_text(css("#result"), "{true, true, 1, true}")
  end
end
