defmodule HologramFeatureTests.FixedOptionsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.FixedOptions.AwaitedFormatPage
  alias HologramFeatureTests.FixedOptions.CapitalizePage
  alias HologramFeatureTests.FixedOptions.FixedFormatPage
  alias HologramFeatureTests.FixedOptions.FixedPrettyFormatPage
  alias HologramFeatureTests.FixedOptions.StateCapitalizeModePage
  alias HologramFeatureTests.FixedOptions.StateFormatPage

  # A page gets the code that only some option values or format strings need when its own code can
  # need it. Each case has a page of its own, so that no other call brings that code into its bundle.
  #
  # Every page of this app preloads a chunk that has the pretty printer too, so a page whose bundle
  # lacks it by mistake still prints right. The tests that read the bundles are what catch that.

  # Too long for one line, so the pretty printer has to break it.
  @long_term {:numbers, Enum.to_list(1..40)}

  defp format(format, args) do
    format
    |> :io_lib.format(args)
    |> IO.iodata_to_binary()
  end

  # The stacktrace locations in the pretty printer's own code. The module's name alone says nothing,
  # since the code that calls it names it too.
  defp has_pretty_printer?(page_module) do
    page_module
    |> read_page_bundle()
    |> String.contains?(~s/"io_lib_pretty.erl"/)
  end

  # The definition of String.Unicode.downcase_greek/3 as built from the module's BEAM file. The code
  # that calls the function names it as "downcase_greek/3".
  defp has_greek_casing?(page_module) do
    page_module
    |> read_page_bundle()
    |> String.contains?(~s/"downcase_greek",3,(/)
  end

  describe ":io_lib.format/2" do
    feature "formats with a fixed format that needs no pretty printer", %{session: session} do
      expected =
        format("~s, ~w, ~w and ~w", ["text", :atom, :"quoted atom", {1.5, [:nested]}])

      session
      |> visit(FixedFormatPage)
      |> click(button("Format"))
      |> assert_text(css("#result"), expected)
    end

    feature "pretty prints with a fixed format", %{session: session} do
      session
      |> visit(FixedPrettyFormatPage)
      |> click(button("Format"))
      |> assert_text(css("#result"), format("~p", [@long_term]))
    end

    feature "pretty prints with a format from the state", %{session: session} do
      session
      |> visit(StateFormatPage)
      |> click(button("Format"))
      |> assert_text(css("#result"), format("~p", [@long_term]))
    end

    feature "pretty prints in an action that awaits a task", %{session: session} do
      session
      |> visit(AwaitedFormatPage)
      |> click(button("Format"))
      |> assert_text(css("#result"), format("~p", [@long_term]))
    end
  end

  describe "String.capitalize/1" do
    feature "capitalizes with the default mode", %{session: session} do
      session
      |> visit(CapitalizePage)
      |> click(button("Capitalize"))
      |> assert_text(css("#result"), String.capitalize("ΣΟΦΙΑ"))
    end
  end

  describe "String.capitalize/2" do
    feature "capitalizes with the :greek mode from the state", %{session: session} do
      expected = String.capitalize("ΟΔΥΣΣΕΥΣ", :greek)

      session
      |> visit(StateCapitalizeModePage)
      |> click(button("Capitalize"))
      |> assert_text(css("#result"), expected)
    end
  end

  test "only the pages that can need the pretty printer have it" do
    refute has_pretty_printer?(FixedFormatPage)

    assert has_pretty_printer?(AwaitedFormatPage)
    assert has_pretty_printer?(FixedPrettyFormatPage)
    assert has_pretty_printer?(StateFormatPage)
  end

  test "only the page that can need the Greek casing code has it" do
    refute has_greek_casing?(CapitalizePage)
    assert has_greek_casing?(StateCapitalizeModePage)
  end
end
