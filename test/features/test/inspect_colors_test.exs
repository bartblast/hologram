defmodule HologramFeatureTests.InspectColorsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.InspectColorsPage
  alias HologramFeatureTests.InspectFixtures.PlainStruct

  describe "inspect/2" do
    feature "colors a nested term", %{session: session} do
      term = [{:a, 1.5, nil}, %{"b" => true}, [c: ~c"d"], <<1, 171>>]

      expected_text =
        inspect(term,
          syntax_colors: [
            atom: :cyan,
            binary: :light_blue,
            boolean: :magenta,
            charlist: :light_green,
            list: :white,
            map: [:bright, :blue],
            nil: "\e[38;5;208m",
            number: :yellow,
            string: :green,
            tuple: :red
          ]
        )

      assert expected_text =~ "\e[1m\e[34m%{\e[0m"
      assert expected_text =~ "\e[38;5;208mnil\e[0m"

      session
      |> visit(InspectColorsPage)
      |> click(button("Nested term"))
      |> await_result(expected_text)
    end

    feature "colors a struct", %{session: session} do
      struct = %PlainStruct{size: 1, label: "abc", held_on: ~D[2026-03-01]}

      expected_text =
        inspect(struct, syntax_colors: [atom: :cyan, map: :blue, number: :yellow, string: :green])

      assert expected_text =~ "\e[33m1\e[0m"

      session
      |> visit(InspectColorsPage)
      |> click(button("Struct"))
      |> await_result(expected_text)
    end

    feature "colors a regex", %{session: session} do
      expected_text = inspect(~r/a+/i, syntax_colors: [regex: :red])

      assert expected_text == "\e[31m~r/a+/i\e[0m"

      session
      |> visit(InspectColorsPage)
      |> click(button("Regex"))
      |> await_result(expected_text)
    end

    feature "ends each color with the custom reset", %{session: session} do
      expected_text =
        inspect([1, :a], syntax_colors: [number: :yellow, reset: [:reset, :faint]])

      assert expected_text == "[\e[33m1\e[0m\e[2m, :a]"

      session
      |> visit(InspectColorsPage)
      |> click(button("Custom reset"))
      |> await_result(expected_text)
    end

    feature "uses the colors an inspect_fun puts in the options", %{session: session} do
      expected_text =
        inspect([1, {2, :a}, 3], inspect_fun: &InspectColorsPage.color_tuples/2)

      assert expected_text =~ "\e[33m2\e[0m"

      session
      |> visit(InspectColorsPage)
      |> click(button("Custom function"))
      |> await_result(expected_text)
    end

    feature "raises for an unknown color", %{session: session} do
      error =
        assert_raise ArgumentError, fn ->
          inspect(1, syntax_colors: [number: :my_color])
        end

      expected_text = Exception.message(error)

      assert expected_text == "invalid ANSI sequence specification: :my_color"

      session
      |> visit(InspectColorsPage)
      |> click(button("Unknown color"))
      |> await_result(expected_text)
    end
  end

  describe "IO.inspect/2" do
    feature "prints the colors as console styles", %{session: session} do
      session
      |> visit(InspectColorsPage)
      |> record_console("log")
      |> click(button("Print to console"))
      |> await_script_result("return globalThis.__printed;", [
        ["{%c:a%c, %c1.5%c}", "color: #1191b0", "", "color: #a87b00", ""]
      ])
    end
  end

  # Reads the raw text, since the browser driver trims the text it gives.
  defp await_result(session, expected_text) do
    await_script_result(
      session,
      "return document.querySelector('#result').textContent;",
      expected_text
    )
  end
end
