defmodule HologramFeatureTests.Events.ChangeTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.Events.Change.Page1
  alias HologramFeatureTests.Events.Change.Page2
  alias HologramFeatureTests.Events.Change.Page3
  alias HologramFeatureTests.Events.Change.Page4

  feature "text input", %{session: session} do
    session
    |> visit(Page1)
    |> fill_in(css("#text_input_elem"), with: "abc text")
    |> assert_text(css("#result"), ~r/\{:text_input, %\{event: %\{value: "abc text"\}\}\}/)
    |> fill_in(css("#text_input_elem"), with: "xyz text")
    |> click(button("Blur"))
    |> assert_text(css("#result"), ~r/\{:text_input, %\{event: %\{value: "xyz text"\}\}\}/)
  end

  feature "email input", %{session: session} do
    session
    |> visit(Page1)
    |> fill_in(css("#email_input_elem"), with: "abc email")
    |> assert_text(css("#result"), ~r/\{:email_input, %\{event: %\{value: "abc email"\}\}\}/)
    |> fill_in(css("#email_input_elem"), with: "xyz email")
    |> click(button("Blur"))
    |> assert_text(css("#result"), ~r/\{:email_input, %\{event: %\{value: "xyz email"\}\}\}/)
  end

  feature "textarea", %{session: session} do
    session
    |> visit(Page1)
    |> fill_in(css("#textarea_elem"), with: "abc textarea")
    |> assert_text(css("#result"), ~r/\{:textarea, %\{event: %\{value: "abc textarea"\}\}\}/)
    |> fill_in(css("#textarea_elem"), with: "xyz textarea")
    |> click(button("Blur"))
    |> assert_text(css("#result"), ~r/\{:textarea, %\{event: %\{value: "xyz textarea"\}\}\}/)
  end

  feature "checkbox, checked to unchecked", %{session: session} do
    session
    |> visit(Page1)
    # Uncheck it since it starts checked
    |> click(css("#checkbox_elem"))
    |> assert_text(css("#result"), ~r/\{:checkbox, %\{event: %\{value: false\}\}\}/)
  end

  feature "checkbox, unchecked to checked", %{session: session} do
    session
    |> visit(Page1)
    # Uncheck it first since it starts checked
    |> click(css("#checkbox_elem"))
    # Then check it again
    |> click(css("#checkbox_elem"))
    |> assert_text(css("#result"), ~r/\{:checkbox, %\{event: %\{value: true\}\}\}/)
  end

  feature "radio button, unselected to selected", %{session: session} do
    session
    |> visit(Page1)
    # The first radio button starts unselected
    |> click(css("#radio_elem_1"))
    |> assert_text(css("#result"), ~r/\{:radio, %\{event: %\{value: "option_1"\}\}\}/)
    # The action stores the event value in state, so the radio stays selected after the re-render
    |> assert_has(css("#radio_elem_1:checked"))
  end

  feature "radio button, changing selection within group", %{session: session} do
    session
    |> visit(Page1)
    # The first radio button starts unselected, so click it first
    |> click(css("#radio_elem_1"))
    |> click(css("#radio_elem_2"))
    |> assert_text(css("#result"), ~r/\{:radio, %\{event: %\{value: "option_2"\}\}\}/)
    # The action stores the event value in state, so the radio stays selected after the re-render
    |> assert_has(css("#radio_elem_2:checked"))
  end

  feature "single select, changing selection", %{session: session} do
    session
    |> visit(Page1)
    # Start with option_2 selected
    # Change selection to option_3 (this automatically deselects option_2)
    |> click(css("#single_select_elem"))
    |> click(css("#single_select_elem option[value='option_3']"))
    |> assert_text(css("#result"), ~r/\{:single_select, %\{event: %\{value: "option_3"\}\}\}/)
  end

  feature "multiple select, adding option", %{session: session} do
    session
    |> visit(Page1)
    # Start with option_2 and option_3 selected
    # Use JavaScript to programmatically select option_1 to add it to the selection
    |> execute_script("""
      const select = document.querySelector("#multiple_select_elem");
      const option1 = select.querySelector("option[value='option_1']");
      option1.selected = true;
      // Programmatic DOM changes don't automatically fire events
      // We need to manually dispatch the change event to trigger Hologram's event handler
      select.dispatchEvent(new Event('change', {bubbles: true}));
    """)
    |> assert_text(
      css("#result"),
      ~r/\{:multiple_select, %\{event: %\{value: \["option_1", "option_2", "option_3"\]\}\}\}/
    )
  end

  feature "multiple select, removing option", %{session: session} do
    session
    |> visit(Page1)
    # Start with option_2 and option_3 selected
    # Use JavaScript to programmatically deselect option_2
    |> execute_script("""
      const select = document.querySelector("#multiple_select_elem");
      const option2 = select.querySelector("option[value='option_2']");
      option2.selected = false;
      // Programmatic DOM changes don't automatically fire events
      // We need to manually dispatch the change event to trigger Hologram's event handler
      select.dispatchEvent(new Event('change', {bubbles: true}));
    """)
    |> assert_text(
      css("#result"),
      ~r/\{:multiple_select, %\{event: %\{value: \["option_3"\]\}\}\}/
    )
  end

  feature "form level change event", %{session: session} do
    session
    |> visit(Page2)
    |> fill_in(css("form input[name='non_empty_text']"), with: "my_text")
    |> click(button("Blur"))
    |> assert_text(
      css("#result"),
      ~s'{:form, %{event: %{"checked_checkbox" => true, "empty_email" => "", "empty_text" => "", "empty_textarea" => "", "non_empty_email" => "my_email", "non_empty_text" => "my_text", "non_empty_textarea" => "my_textarea", "radio_group" => "option_2", "single_select" => "option_3"}}}'
    )
  end

  feature "form level change event on a form whose fields hide its properties", %{
    session: session
  } do
    session
    |> visit(Page3)
    |> fill_in(css("form input[name='localName']"), with: "my_text")
    |> click(button("Blur"))
    |> assert_text(
      css("#result"),
      ~s'{:form, %{event: %{"elements" => true, "localName" => "my_text", "tagName" => ""}}}'
    )
  end

  # Chrome on Windows can send two input events for one emoji picked from the emoji picker,
  # the first one with only half of the emoji's surrogate pair in the input.
  feature "text input that gets an emoji in two halves", %{session: session} do
    session
    |> visit(Page4)
    |> assert_text(css("#byte_size"), "0")
    |> execute_script("""
      const input = document.querySelector("#text_input_elem");
      input.value = "\\uD83D";
      input.dispatchEvent(new Event("input", {bubbles: true}));
    """)
    |> assert_text(css("#byte_size"), "3")
    |> execute_script("""
      const input = document.querySelector("#text_input_elem");
      input.value += "\\uDE00";
      input.dispatchEvent(new Event("input", {bubbles: true}));
    """)
    |> assert_text(css("#byte_size"), "4")
    |> assert_input_value("#text_input_elem", "😀")
  end
end
