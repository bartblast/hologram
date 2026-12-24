defmodule HologramFeatureTests.RenderingTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.Components.Rendering.NestingComponent
  alias HologramFeatureTests.Components.Rendering.PropValidationComponent
  alias HologramFeatureTests.Components.Rendering.UndefinedVarComponent
  alias HologramFeatureTests.Rendering.DefaultInitPage
  alias HologramFeatureTests.Rendering.LeadingLineBreakLinkPage
  alias HologramFeatureTests.Rendering.LeadingLineBreakPage
  alias HologramFeatureTests.Rendering.NestingPage
  alias HologramFeatureTests.Rendering.NoscriptLinkPage
  alias HologramFeatureTests.Rendering.NoscriptPage
  alias HologramFeatureTests.Rendering.Page1
  alias HologramFeatureTests.Rendering.Page2
  alias HologramFeatureTests.Rendering.Page3
  alias HologramFeatureTests.Rendering.Page4
  alias HologramFeatureTests.Rendering.PropsOnStructPage
  alias HologramFeatureTests.Rendering.PropValidationPage
  alias HologramFeatureTests.Rendering.StateDefaultsPage
  alias HologramFeatureTests.Rendering.UndefinedVarPage

  # The text of each element on LeadingLineBreakPage: the line break written right after the start tag
  # isn't in it, and the one a value starts with is.
  @leading_line_break_texts %{
    "dynamic_tag_text" => "text",
    "dynamic_tag_value" => "\nvalue",
    "listing_text" => "text",
    "listing_value" => "\nvalue",
    "pre_changing_value" => "\ninitial",
    "pre_crlf_value" => "\nvalue",
    "pre_text" => "text",
    "pre_value" => "\nvalue",
    "textarea_text" => "text",
    "textarea_value" => "\nvalue"
  }

  # With JavaScript on, the browser parses a noscript's content as one text node, so nothing in it
  # loads. Returns what the page holds: the noscript's child node types and text, how many img
  # elements sit inside any noscript, and whether the pixel was requested.
  @noscript_script """
  const noscript = document.querySelector("noscript");

  return {
    childTypes: Array.from(noscript.childNodes, (node) => node.nodeName),
    text: noscript.textContent,
    imgCount: document.querySelectorAll("noscript img").length,
    pixelRequested: performance
      .getEntriesByType("resource")
      .some((entry) => entry.name.includes("/hologram-test-noscript-pixel.gif"))
  };
  """

  @noscript_state %{
    "childTypes" => ["#text"],
    "text" => ~s(<img src="/hologram-test-noscript-pixel.gif" />),
    "imgCount" => 0,
    "pixelRequested" => false
  }

  # The client keeps a value's "\r\n", which the HTML parser turns into "\n", so it's read as "\n".
  @rendered_texts_script """
  return Object.fromEntries(
    Array.from(document.querySelectorAll("#elements > *"), (element) => [
      element.id,
      element.textContent.replaceAll("\\r\\n", "\\n")
    ])
  );
  """

  describe "line break at the start of a pre, textarea or listing" do
    feature "is parsed from the server's HTML as the template means it", %{session: session} do
      session
      |> visit(LeadingLineBreakPage)
      |> assert_script_result("return window.parsedTexts;", @leading_line_break_texts)
    end

    feature "stays the same once the page mounts", %{session: session} do
      session
      |> visit(LeadingLineBreakPage)
      |> await_page_mount(LeadingLineBreakPage)
      |> assert_script_result(@rendered_texts_script, @leading_line_break_texts)
    end

    feature "stays the same after an action", %{session: session} do
      expected_texts = %{@leading_line_break_texts | "pre_changing_value" => "\nchanged"}

      session
      |> visit(LeadingLineBreakPage)
      |> await_page_mount(LeadingLineBreakPage)
      |> click(button("Change"))
      |> assert_text(css("#count"), "1")
      |> assert_script_result(@rendered_texts_script, expected_texts)
    end

    feature "is the same after a navigation", %{session: session} do
      session
      |> visit(LeadingLineBreakLinkPage)
      |> click(link("Leading line break page link"))
      |> assert_page(LeadingLineBreakPage)
      |> await_page_mount(LeadingLineBreakPage)
      |> assert_script_result(@rendered_texts_script, @leading_line_break_texts)
    end
  end

  describe "noscript content" do
    feature "stays text on a full page load", %{session: session} do
      session
      |> visit(NoscriptPage)
      |> execute_script(@noscript_script, [], fn state -> assert state == @noscript_state end)
    end

    feature "stays text after a navigation", %{session: session} do
      session
      |> visit(NoscriptLinkPage)
      |> click(link("Noscript page link"))
      |> assert_page(NoscriptPage)
      |> execute_script(@noscript_script, [], fn state -> assert state == @noscript_state end)
    end
  end

  feature "root element without attributes", %{session: session} do
    session
    |> visit(Page1)
    |> assert_has(css("html"))
  end

  feature "root element with single attribute", %{session: session} do
    session
    |> visit(Page2)
    |> assert_has(css("html[attr_1='value_1']"))
  end

  feature "root element with multiple attributes", %{session: session} do
    session
    |> visit(Page3)
    |> assert_has(css("html[attr_1='value_1']"))
    |> assert_has(css("html[attr_2='value_2']"))
  end

  # The length is what pins the fix. The text is repaired by the client's own render on boot, so it
  # reads correctly either way, but the length was measured on the server and shipped, so it still
  # says what the server saw. Escaped, "a & b < c" would reach the component as "a &amp; b &lt; c"
  # and the count would be 16.
  feature "component prop written as text is the string the template wrote", %{session: session} do
    session
    |> visit(Page4)
    |> assert_text(css("#text"), "a & b < c")
    |> assert_text(css("#length"), "9")
  end

  describe "props on the component struct" do
    # The prop is changed after mount and then read in an action. A component that copied the prop
    # into state during init would answer 0 here forever, which is the trap this closes.
    feature "action reads the prop the latest render passed", %{session: session} do
      session
      |> visit(PropsOnStructPage, n: 1)
      |> click(button("Increment"))
      |> click(button("Increment"))
      |> assert_text(css("#component_1_prop_count"), "2")
      |> click(css("#component_1_read_prop"))
      |> assert_text(css("#component_1_result"), "2")
    end

    feature "action reads the prop on the first render", %{session: session} do
      session
      |> visit(PropsOnStructPage, n: 1)
      |> click(css("#component_1_read_prop"))
      |> assert_text(css("#component_1_result"), "0")
    end

    # Component 2 is not in the tree when the page loads, so it goes down the client's init/2 path
    # rather than being initialized on the server.
    feature "action reads the prop of a component added after load", %{session: session} do
      session
      |> visit(PropsOnStructPage, n: 1)
      |> click(button("Increment"))
      |> click(button("Increment"))
      |> click(button("Show component 2"))
      |> assert_text(css("#component_2_prop_count"), "2")
      |> click(css("#component_2_read_prop"))
      |> assert_text(css("#component_2_result"), "2")
    end

    feature "page action reads a URL param", %{session: session} do
      session
      |> visit(PropsOnStructPage, n: 7)
      |> click(button("Read param"))
      |> assert_text(css("#page_result"), "7")
    end
  end

  describe "default initialization" do
    # Component 1 is initialized on the server and component 2 on the client, and the component
    # defines neither init/3 nor init/2, so both go through the defaults.
    feature "component without init callbacks renders on the server and on the client", %{
      session: session
    } do
      session
      |> visit(DefaultInitPage)
      |> assert_text(css("#component_1"), "first")
      |> click(button("Show component 2"))
      |> assert_text(css("#component_2"), "second")
    end
  end

  describe "declared state defaults" do
    feature "seed a page's state on the server", %{session: session} do
      session
      |> visit(StateDefaultsPage)
      |> assert_text(css("#page_greeting"), "page default")
    end

    feature "seed a layout's state on the server", %{session: session} do
      session
      |> visit(StateDefaultsPage)
      |> assert_text(css("#layout_greeting"), "layout default")
    end

    feature "seed the state of a component initialized on the server", %{session: session} do
      session
      |> visit(StateDefaultsPage)
      |> assert_text(css("#component_1"), "server component default")
    end

    # Component 2 isn't in the tree when the page loads, so the client renderer seeds its state.
    feature "seed the state of a component initialized on the client", %{session: session} do
      session
      |> visit(StateDefaultsPage)
      |> click(button("Show component 2"))
      |> assert_text(css("#component_2"), "client component default")
    end
  end

  describe "prop validation" do
    # The component is reached through a spread, so the compiler can't judge the usage and the
    # client renderer is what enforces the contract.
    feature "renders when every prop honours its declaration", %{session: session} do
      session
      |> visit(PropValidationPage)
      |> click(button("Render valid"))
      |> assert_text(css("#prop_validation_result"), "my_label / small")
    end

    feature "raises when a required prop is missing", %{session: session} do
      expected_msg =
        ~s/component "#{inspect(PropValidationComponent)}" is missing required prop "label", / <>
          ~s/rendered from "#{inspect(PropValidationPage)}"/

      assert_client_error session, Hologram.PropError, expected_msg, fn ->
        session
        |> visit(PropValidationPage)
        |> click(button("Render without required prop"))
      end
    end

    feature "raises when a prop value is outside its :values list", %{session: session} do
      expected_msg =
        ~s/prop "size" of component "#{inspect(PropValidationComponent)}" must be one of / <>
          ~s/[:small, :large], got: :huge, rendered from "#{inspect(PropValidationPage)}"/

      assert_client_error session, Hologram.PropError, expected_msg, fn ->
        session
        |> visit(PropValidationPage)
        |> click(button("Render with invalid value"))
      end
    end
  end

  feature "raises when a template uses a var it doesn't have", %{session: session} do
    expected_msg =
      ~s/undefined var @missing in the template of "#{inspect(UndefinedVarComponent)}", / <>
        "available vars: @label"

    assert_client_error session, Hologram.MisuseError, expected_msg, fn ->
      session
      |> visit(UndefinedVarPage)
      |> click(button("Show"))
    end
  end

  feature "raises when a component renders an element the browser would move out of its parent",
          %{session: session} do
    expected_msg =
      ~s/<div> rendered by #{inspect(NestingComponent)} can't be inside the <p> / <>
        ~s/rendered by #{inspect(NestingPage)}, since the browser's HTML parser / <>
        "closes the <p> before it"

    assert_client_error session, Hologram.MisuseError, expected_msg, fn ->
      session
      |> visit(NestingPage)
      |> click(button("Show"))
    end
  end
end
