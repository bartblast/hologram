defmodule Hologram.Template.NestingTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Template.Nesting

  alias Hologram.Template.HTMLNormalizer

  # Builds the ancestors of a node from the elements above it, written outermost first, each a tag
  # name or a {tag name, attributes} tuple, the way the browser's parser places them from <html>
  # down when the first one sits in HTML content.
  defp ancestors(elements) do
    Enum.reduce(elements, [], fn element, acc ->
      {tag_name, attrs} = if is_tuple(element), do: element, else: {element, []}
      context = if acc == [], do: :html, else: hd(acc).context
      namespace = HTMLNormalizer.element_namespace(tag_name, context)

      element = %{
        tag: tag_name,
        namespace: namespace,
        context: HTMLNormalizer.children_context(tag_name, attrs, namespace)
      }

      [put_scopes(element, acc) | acc]
    end)
  end

  describe "foreign_breakout?/2" do
    test "tag whose start tag ends foreign content" do
      assert foreign_breakout?("div", [])
    end

    test "tag whose start tag doesn't end foreign content" do
      refute foreign_breakout?("a", [])
    end

    test "font with a literal color, face or size" do
      assert foreign_breakout?("font", [{"color", "red"}])
      refute foreign_breakout?("font", [{"color", nil}])
      refute foreign_breakout?("font", [{"title", "a"}])
    end
  end

  describe "check_element/3, unknown parent" do
    test "an element is accepted" do
      assert check_element("tr", [], []) == :ok
    end

    test "plaintext is refused" do
      assert check_element("plaintext", [], []) ==
               {:error, nil, "never closes it, so the rest of the page turns into text"}
    end

    test "image is accepted" do
      assert check_element("image", [], []) == :ok
    end
  end

  describe "check_element/3, foreign content" do
    test "an element that ends foreign content inside svg" do
      assert check_element("div", [], ancestors(~w(body svg g))) ==
               {:error, 1, "ends the <svg> before it"}
    end

    test "an element that ends foreign content inside math" do
      assert check_element("p", [], ancestors(~w(math mrow))) ==
               {:error, 1, "ends the <math> before it"}
    end

    test "an element that ends foreign content, with no svg or math ancestor in the stack" do
      stack = [put_scopes(%{tag: "g", namespace: :svg, context: :svg}, [])]

      assert check_element("div", [], stack) == {:error, 0, "ends the <g> before it"}
    end

    test "an element that ends foreign content inside svg inside annotation-xml" do
      assert check_element("div", [], ancestors(~w(math annotation-xml svg g))) ==
               {:error, 3, "ends the <math> before it"}
    end

    test "an element that ends foreign content inside svg inside foreignObject" do
      assert check_element("div", [], ancestors(~w(svg foreignObject svg g))) ==
               {:error, 1, "ends the <svg> before it"}
    end

    test "an SVG element inside svg" do
      assert check_element("circle", [], ancestors(~w(svg g))) == :ok
    end

    test "an element inside foreignObject" do
      assert check_element("div", [], ancestors(~w(svg foreignObject))) == :ok
    end

    test "an element inside desc" do
      assert check_element("div", [], ancestors(~w(svg desc))) == :ok
    end

    test "font with a color attribute inside svg" do
      assert check_element("font", [{"color", "red"}], ancestors(~w(svg))) ==
               {:error, 0, "ends the <svg> before it"}
    end

    test "font with a size attribute that isn't literal inside svg" do
      assert check_element("font", [{"size", nil}], ancestors(~w(svg))) == :ok
    end

    test "font without a color, face or size attribute inside svg" do
      assert check_element("font", [{"class", "a"}], ancestors(~w(svg))) == :ok
    end

    test "an element inside a MathML text integration point" do
      assert check_element("b", [], ancestors(~w(math mi))) == :ok
    end

    test "mglyph inside a MathML text integration point" do
      assert check_element("mglyph", [], ancestors(~w(math mi))) == :ok
    end

    test "table structure tag inside a MathML text integration point" do
      assert check_element("tr", [], ancestors(~w(math mi))) ==
               {:error, 0, "drops the <tr> start tag outside a table"}
    end

    test "an element inside annotation-xml with an HTML encoding" do
      stack = ancestors(["math", {"annotation-xml", [{"encoding", "text/html"}]}])

      assert check_element("div", [], stack) == :ok
    end

    test "an element inside annotation-xml without an HTML encoding" do
      assert check_element("div", [], ancestors(~w(math annotation-xml))) ==
               {:error, 1, "ends the <math> before it"}
    end
  end

  describe "check_element/3, template parent" do
    test "an element directly inside template isn't checked" do
      assert check_element("tr", [], ancestors(~w(body template))) == :ok
    end

    test "plaintext directly inside template" do
      assert check_element("plaintext", [], ancestors(~w(body template))) ==
               {:error, nil, "never closes it, so the rest of the page turns into text"}
    end

    test "image directly inside template" do
      assert check_element("image", [], ancestors(~w(body template))) ==
               {:error, 0, "renames it to <img>, use <img>"}
    end

    test "an element deeper inside template is checked" do
      assert check_element("tr", [], ancestors(~w(body template div))) ==
               {:error, 0, "drops the <tr> start tag outside a table"}
    end
  end

  describe "check_element/3, text-only elements" do
    test "an element inside textarea, title, iframe, noembed, noframes or xmp" do
      for parent <- ~w(textarea title iframe noembed noframes xmp) do
        assert check_element("b", [], ancestors(["body", parent])) ==
                 {:error, 0, "reads it as text"}
      end
    end

    test "an element inside an SVG title" do
      assert check_element("tspan", [], ancestors(~w(svg title))) == :ok
    end

    test "plaintext" do
      assert check_element("plaintext", [], ancestors(~w(body div))) ==
               {:error, nil, "never closes it, so the rest of the page turns into text"}
    end

    test "image" do
      assert check_element("image", [], ancestors(~w(body div))) ==
               {:error, 0, "renames it to <img>, use <img>"}
    end

    test "image in a stack that doesn't reach html or body" do
      assert check_element("image", [], ancestors(~w(g))) == :ok
    end

    test "image inside svg" do
      assert check_element("image", [], ancestors(~w(svg))) == :ok
    end

    test "image in HTML that an SVG foreignObject in the stack starts" do
      assert check_element("image", [], ancestors(~w(svg foreignObject div))) ==
               {:error, 0, "renames it to <img>, use <img>"}
    end

    test "an element inside a title in a stack that doesn't reach html or body" do
      assert check_element("span", [], ancestors(~w(g title))) == :ok
    end

    test "an element inside a title in a stack that reaches only head" do
      assert check_element("span", [], ancestors(~w(head title))) ==
               {:error, 0, "reads it as text"}
    end

    test "an element inside a title in HTML that an SVG foreignObject in the stack starts" do
      assert check_element("span", [], ancestors(~w(svg foreignObject div title))) ==
               {:error, 0, "reads it as text"}
    end

    test "nothing below noscript is checked" do
      assert check_element("tr", [], ancestors(~w(body noscript div))) == :ok
      assert check_element("plaintext", [], ancestors(~w(body noscript))) == :ok
    end

    test "noscript below noscript" do
      assert check_element("noscript", [], ancestors(~w(body noscript div))) ==
               {:error, 1, "ends the outer <noscript> at the inner one's end tag"}
    end

    test "noscript in SVG below noscript" do
      assert check_element("noscript", [], ancestors(~w(body noscript svg))) ==
               {:error, 1, "ends the outer <noscript> at the inner one's end tag"}
    end

    test "noscript below a noscript in SVG" do
      assert check_element("noscript", [], ancestors(~w(body svg noscript))) == :ok
    end
  end

  describe "check_element/3, select" do
    test "an element inside select isn't checked" do
      assert check_element("div", [], ancestors(~w(body select))) == :ok
    end

    test "an element deeper inside select isn't checked" do
      assert check_element("table", [], ancestors(~w(body select option div))) == :ok
    end

    test "a table structure tag inside select in a table cell" do
      assert check_element(
               "tr",
               [],
               ancestors(~w(table tbody tr td select option))
             ) == {:error, 2, "closes the <td> before it"}
    end

    test "a table structure tag inside select outside a table" do
      assert check_element("tr", [], ancestors(~w(body select option))) ==
               {:error, 0, "drops the <tr> start tag outside a table"}
    end

    test "select inside select" do
      assert check_element("select", [], ancestors(~w(body select))) ==
               {:error, 0, "ends the <select> at it and drops the inner one"}
    end

    test "select deeper inside select" do
      assert check_element("select", [], ancestors(~w(body select option span))) ==
               {:error, 2, "ends the <select> at it and drops the inner one"}
    end

    test "select inside a template inside select" do
      assert check_element("select", [], ancestors(~w(body select template div))) == :ok
    end

    test "input inside select" do
      assert check_element("input", [], ancestors(~w(body select))) ==
               {:error, 0, "closes the <select> before it"}
    end

    test "input deeper inside select" do
      assert check_element("input", [], ancestors(~w(body select option span))) ==
               {:error, 2, "closes the <select> before it"}
    end

    test "input inside a template inside select" do
      assert check_element("input", [], ancestors(~w(body select template div))) == :ok
    end

    test "option inside option inside select" do
      assert check_element("option", [], ancestors(~w(body select option))) ==
               {:error, 0, "closes the <option> before it"}
    end

    test "optgroup inside option inside select" do
      assert check_element("optgroup", [], ancestors(~w(body select option))) ==
               {:error, 0, "closes the <option> before it"}
    end

    test "hr inside option inside select" do
      assert check_element("hr", [], ancestors(~w(body select option))) ==
               {:error, 0, "closes the <option> before it"}
    end

    test "optgroup inside optgroup inside select" do
      assert check_element("optgroup", [], ancestors(~w(body select optgroup))) ==
               {:error, 0, "closes the <optgroup> before it"}
    end

    test "hr inside optgroup inside select" do
      assert check_element("hr", [], ancestors(~w(body select optgroup))) ==
               {:error, 0, "closes the <optgroup> before it"}
    end

    test "option inside optgroup inside select" do
      assert check_element("option", [], ancestors(~w(body select optgroup))) == :ok
    end

    test "optgroup inside option inside a template inside select" do
      assert check_element("optgroup", [], ancestors(~w(body select template option))) ==
               {:error, 0, "closes the <option> before it"}
    end

    test "an element inside a template inside select is checked" do
      assert check_element("div", [], ancestors(~w(body select template p))) ==
               {:error, 0, "closes the <p> before it"}
    end

    test "hr inside option inside optgroup inside select" do
      assert check_element("hr", [], ancestors(~w(body select optgroup option))) ==
               {:error, 1, "closes the <optgroup> before it"}
    end

    test "optgroup inside option inside optgroup inside select" do
      assert check_element("optgroup", [], ancestors(~w(body select optgroup option))) ==
               {:error, 1, "closes the <optgroup> before it"}
    end

    test "an SVG element inside select" do
      assert check_element("circle", [], ancestors(~w(body select svg))) == :ok
    end

    test "option inside p inside option inside select" do
      assert check_element("option", [], ancestors(~w(body select option p))) ==
               {:error, 1, "closes the <option> before it"}
    end

    test "hr inside p inside option inside optgroup inside select" do
      assert check_element("hr", [], ancestors(~w(body select optgroup option p))) ==
               {:error, 2, "closes the <optgroup> before it"}
    end

    test "option inside p inside optgroup inside select" do
      assert check_element("option", [], ancestors(~w(body select optgroup p))) == :ok
    end

    test "option deeper inside option inside select" do
      assert check_element("option", [], ancestors(~w(body select option span))) == :ok
    end
  end

  describe "check_element/3, html parent" do
    test "head" do
      assert check_element("head", [], ancestors(~w(html))) == :ok
    end

    test "an element that belongs in head" do
      assert check_element("meta", [], ancestors(~w(html))) ==
               {:error, 0, "moves it into the <head> or the <body>"}
    end

    test "noscript" do
      assert check_element("noscript", [], ancestors(~w(html))) ==
               {:error, 0, "moves it into the <body>"}
    end

    test "frame" do
      assert check_element("frame", [], ancestors(~w(html))) ==
               {:error, 0, "drops the <frame> start tag"}
    end

    test "another element" do
      assert check_element("div", [], ancestors(~w(html))) ==
               {:error, 0, "moves it into the <body>"}
    end
  end

  describe "check_element/3, frameset parent" do
    test "frame, frameset or noframes" do
      for tag_name <- ~w(frame frameset noframes) do
        assert check_element(tag_name, [], ancestors(~w(html frameset))) == :ok
      end
    end

    test "another element" do
      assert check_element("div", [], ancestors(~w(html frameset))) ==
               {:error, 0, "drops the <div> start tag"}
    end
  end

  describe "check_element/3, head parent" do
    test "an element that belongs in head" do
      assert check_element("meta", [], ancestors(~w(html head))) == :ok
    end

    test "body" do
      assert check_element("body", [], ancestors(~w(html head))) ==
               {:error, 0, "closes the <head> before it"}
    end

    test "head" do
      assert check_element("head", [], ancestors(~w(html head))) ==
               {:error, 0, "drops the <head> start tag"}
    end

    test "another element" do
      assert check_element("div", [], ancestors(~w(html head))) ==
               {:error, 0, "moves it into the <body>"}
    end
  end

  describe "check_element/3, table parent" do
    test "tbody" do
      assert check_element("tbody", [], ancestors(~w(body table))) == :ok
    end

    test "hidden input" do
      assert check_element("input", [{"type", "hidden"}], ancestors(~w(body table))) == :ok
    end

    test "hidden input whose type value is written in another case" do
      assert check_element("input", [{"type", "Hidden"}], ancestors(~w(body table))) == :ok
    end

    test "input with a type that isn't literal" do
      assert check_element("input", [{"type", nil}], ancestors(~w(body table))) == :ok
    end

    test "input with another type" do
      assert check_element("input", [{"type", "text"}], ancestors(~w(body table))) ==
               {:error, 0, "moves it out of the <table>"}
    end

    test "col" do
      assert check_element("col", [], ancestors(~w(body table))) ==
               {:error, 0, "wraps it in a <colgroup>"}
    end

    test "tr, td and th" do
      for tag_name <- ~w(tr td th) do
        assert check_element(tag_name, [], ancestors(~w(body table))) ==
                 {:error, 0, "wraps it in a <tbody>"}
      end
    end

    test "table" do
      assert check_element("table", [], ancestors(~w(body table))) ==
               {:error, 0, "closes the <table> before it"}
    end

    test "form" do
      assert check_element("form", [], ancestors(~w(body table))) ==
               {:error, 0,
                "closes the <form> right away and moves its content out of the <table>"}
    end

    test "form, inside another form" do
      assert check_element("form", [], ancestors(~w(form table))) ==
               {:error, 1, "drops the inner <form> start tag"}
    end

    test "another element" do
      assert check_element("div", [], ancestors(~w(body table))) ==
               {:error, 0, "moves it out of the <table>"}
    end
  end

  describe "check_element/3, table section parent" do
    test "tr" do
      for section <- ~w(tbody thead tfoot) do
        assert check_element("tr", [], ancestors(["table", section])) == :ok
      end
    end

    test "hidden input" do
      assert check_element("input", [{"type", "hidden"}], ancestors(~w(table tbody))) == :ok
    end

    test "td and th" do
      for tag_name <- ~w(td th) do
        assert check_element(tag_name, [], ancestors(~w(table tbody))) ==
                 {:error, 0, "wraps it in a <tr>"}
      end
    end

    test "another table section" do
      assert check_element("tbody", [], ancestors(~w(table thead))) ==
               {:error, 0, "closes the <thead> before it"}
    end

    test "another element" do
      assert check_element("div", [], ancestors(~w(body table tbody))) ==
               {:error, 1, "moves it out of the <table>"}
    end

    test "another element, with no table in the stack" do
      assert check_element("div", [], ancestors(~w(tbody))) ==
               {:error, 0, "moves it out of the <tbody>"}
    end
  end

  describe "check_element/3, tr parent" do
    test "td" do
      assert check_element("td", [], ancestors(~w(table tbody tr))) == :ok
    end

    test "another table structure tag" do
      assert check_element("tr", [], ancestors(~w(table tbody tr))) ==
               {:error, 0, "closes the <tr> before it"}
    end

    test "another element" do
      assert check_element("div", [], ancestors(~w(table tbody tr))) ==
               {:error, 2, "moves it out of the <table>"}
    end

    test "another element, inside template with no table in the stack" do
      assert check_element("div", [], ancestors(~w(body template tr))) ==
               {:error, 0, "moves it out of the <tr>"}
    end

    test "another element, inside template inside a table" do
      assert check_element("div", [], ancestors(~w(table tbody tr td template tr))) ==
               {:error, 0, "moves it out of the <tr>"}
    end

    test "table" do
      assert check_element("table", [], ancestors(~w(table tbody tr))) ==
               {:error, 2, "closes the <table> before it"}
    end

    test "table, inside template with no table in the stack" do
      assert check_element("table", [], ancestors(~w(body template tr))) ==
               {:error, 0, "drops the <table> start tag"}
    end

    test "table, inside template inside a table" do
      assert check_element("table", [], ancestors(~w(table tbody tr td template tr))) ==
               {:error, 0, "drops the <table> start tag"}
    end

    test "form, inside template" do
      assert check_element("form", [], ancestors(~w(body template tr))) ==
               {:error, 0, "drops the <form> start tag"}
    end
  end

  describe "check_element/3, colgroup parent" do
    test "col" do
      assert check_element("col", [], ancestors(~w(table colgroup))) == :ok
    end

    test "another element" do
      assert check_element("div", [], ancestors(~w(table colgroup))) ==
               {:error, 0, "closes the <colgroup> before it"}
    end
  end

  describe "check_element/3, option parent" do
    test "option" do
      assert check_element("option", [], ancestors(~w(datalist option))) ==
               {:error, 0, "closes the <option> before it"}
    end

    test "another element" do
      assert check_element("b", [], ancestors(~w(datalist option))) == :ok
    end
  end

  describe "check_element/3, heading parent" do
    test "heading" do
      assert check_element("h2", [], ancestors(~w(body h1))) ==
               {:error, 0, "closes the <h1> before it"}
    end

    test "another element" do
      assert check_element("span", [], ancestors(~w(body h1))) == :ok
    end
  end

  describe "check_element/3, table structure tags elsewhere" do
    test "outside a table" do
      assert check_element("tr", [], ancestors(~w(body div))) ==
               {:error, 0, "drops the <tr> start tag outside a table"}
    end

    test "inside a table cell" do
      assert check_element("td", [], ancestors(~w(table tbody tr td div))) ==
               {:error, 1, "closes the <td> before it"}
    end

    test "inside a caption" do
      assert check_element("tr", [], ancestors(~w(table caption))) ==
               {:error, 0, "closes the <caption> before it"}
    end

    test "inside a table nested in a cell" do
      assert check_element("td", [], ancestors(~w(td table caption div))) ==
               {:error, 1, "closes the <caption> before it"}
    end

    test "a cell beyond a table scope boundary" do
      assert check_element("td", [], ancestors(~w(td template div))) ==
               {:error, 0, "drops the <td> start tag outside a table"}
    end

    test "an element inside a table cell" do
      assert check_element("div", [], ancestors(~w(table tbody tr td))) == :ok
    end
  end

  describe "check_element/3, document structure tags elsewhere" do
    test "body" do
      assert check_element("body", [], ancestors(~w(html body div))) ==
               {:error, 0, "drops the <body> start tag"}
    end

    test "head" do
      assert check_element("head", [], ancestors(~w(html body))) ==
               {:error, 0, "drops the <head> start tag"}
    end
  end

  describe "check_element/3, elements that close a paragraph" do
    test "directly inside a paragraph" do
      assert check_element("div", [], ancestors(~w(body p))) ==
               {:error, 0, "closes the <p> before it"}
    end

    test "inside an element inside a paragraph" do
      assert check_element("ul", [], ancestors(~w(body p span))) ==
               {:error, 1, "closes the <p> before it"}
    end

    test "paragraph inside a paragraph" do
      assert check_element("p", [], ancestors(~w(body p))) ==
               {:error, 0, "closes the <p> before it"}
    end

    test "table inside a paragraph" do
      assert check_element("table", [], ancestors(~w(body p))) ==
               {:error, 0, "closes the <p> before it"}
    end

    test "inside a button inside a paragraph" do
      assert check_element("div", [], ancestors(~w(body p button))) == :ok
    end

    test "inside a table cell inside a paragraph" do
      assert check_element("div", [], ancestors(~w(body p table tbody tr td))) == :ok
    end

    test "inside foreignObject inside a paragraph" do
      assert check_element("div", [], ancestors(~w(body p svg foreignObject))) == :ok
    end

    test "inside mi inside a paragraph" do
      assert check_element("div", [], ancestors(~w(body p math mi))) == :ok
    end

    test "an inline element inside a paragraph" do
      assert check_element("span", [], ancestors(~w(body p))) == :ok
    end
  end

  describe "check_element/3, list items" do
    test "li inside li" do
      assert check_element("li", [], ancestors(~w(body ul li))) ==
               {:error, 0, "closes the <li> before it"}
    end

    test "li inside a div inside li" do
      assert check_element("li", [], ancestors(~w(body ul li div))) ==
               {:error, 1, "closes the <li> before it"}
    end

    test "li inside a paragraph inside li" do
      assert check_element("li", [], ancestors(~w(body ul li p))) ==
               {:error, 1, "closes the <li> before it"}
    end

    test "li inside a list inside li" do
      assert check_element("li", [], ancestors(~w(body ul li ul))) == :ok
    end

    test "li inside a section inside li" do
      assert check_element("li", [], ancestors(~w(body ul li section))) == :ok
    end

    test "li inside a span inside li" do
      assert check_element("li", [], ancestors(~w(body ul li span))) ==
               {:error, 1, "closes the <li> before it"}
    end

    test "li inside a paragraph" do
      assert check_element("li", [], ancestors(~w(body ul p))) ==
               {:error, 0, "closes the <p> before it"}
    end

    test "dd inside dt" do
      assert check_element("dd", [], ancestors(~w(body dl dt))) ==
               {:error, 0, "closes the <dt> before it"}
    end

    test "dt inside a div inside dd" do
      assert check_element("dt", [], ancestors(~w(body dl dd div))) ==
               {:error, 1, "closes the <dd> before it"}
    end

    test "dd inside a list inside dt" do
      assert check_element("dd", [], ancestors(~w(body dl dt dl))) == :ok
    end

    test "dd inside li" do
      assert check_element("dd", [], ancestors(~w(body ul li))) == :ok
    end
  end

  describe "check_element/3, buttons" do
    test "button inside button" do
      assert check_element("button", [], ancestors(~w(body button span))) ==
               {:error, 1, "closes the <button> before it"}
    end

    test "button inside a table cell inside button" do
      assert check_element("button", [], ancestors(~w(body button table tbody tr td))) == :ok
    end

    test "button outside button" do
      assert check_element("button", [], ancestors(~w(body div))) == :ok
    end
  end

  describe "check_element/3, links" do
    test "a inside a" do
      assert check_element("a", [], ancestors(~w(body a span))) ==
               {:error, 1, "closes the <a> before it"}
    end

    test "a inside a table cell inside a" do
      assert check_element("a", [], ancestors(~w(body a table tbody tr td))) == :ok
    end

    test "a inside an object inside a" do
      assert check_element("a", [], ancestors(~w(body a object))) == :ok
    end

    test "a inside a div inside a" do
      assert check_element("a", [], ancestors(~w(body a div))) ==
               {:error, 1, "closes the <a> before it"}
    end

    test "a outside a" do
      assert check_element("a", [], ancestors(~w(body div))) == :ok
    end
  end

  describe "check_element/3, forms" do
    test "form inside form" do
      assert check_element("form", [], ancestors(~w(body form div))) ==
               {:error, 1, "drops the inner <form> start tag"}
    end

    test "form inside template inside form" do
      assert check_element("form", [], ancestors(~w(body form template div))) == :ok
    end

    test "form inside a paragraph" do
      assert check_element("form", [], ancestors(~w(body p))) ==
               {:error, 0, "closes the <p> before it"}
    end

    test "form inside a paragraph inside form" do
      assert check_element("form", [], ancestors(~w(body form p))) ==
               {:error, 1, "drops the inner <form> start tag"}
    end

    test "form outside form" do
      assert check_element("form", [], ancestors(~w(body div))) == :ok
    end
  end

  describe "check_comment/1" do
    test "unknown parent" do
      assert check_comment([]) == :ok
    end

    test "inside an element the browser reads as text" do
      for parent <- ~w(iframe noembed noframes textarea xmp) do
        assert check_comment(ancestors(["body", parent])) == {:error, 0, "reads it as text"}
      end
    end

    test "inside an HTML title" do
      assert check_comment(ancestors(~w(html head title))) == {:error, 0, "reads it as text"}
    end

    test "inside a title the stack doesn't show is in HTML" do
      assert check_comment(ancestors(~w(title))) == :ok
    end

    test "inside an element the browser keeps comments in" do
      assert check_comment(ancestors(~w(body table))) == :ok
    end

    test "inside noscript" do
      assert check_comment(ancestors(~w(body noscript textarea))) == :ok
    end
  end

  describe "check_code/2" do
    test "an end tag of noscript below noscript" do
      for code <- ["a = '</noscript>'", "</NoScript ", "</noscript/", "</noscript\n"] do
        assert check_code(code, ancestors(~w(body noscript div))) ==
                 {:error, 1, "ends the <noscript> there"}
      end
    end

    test "noscript not followed by a character that ends a tag name" do
      assert check_code("</noscripts>", ancestors(~w(body noscript))) == :ok
      assert check_code("a = '</noscript", ancestors(~w(body noscript))) == :ok
    end

    test "an end tag of noscript outside noscript" do
      assert check_code("</noscript>", ancestors(~w(body div))) == :ok
    end

    test "unknown parent" do
      assert check_code("</noscript>", []) == :ok
    end
  end

  describe "check_text/2" do
    test "unknown parent" do
      assert check_text("abc", []) == :ok
    end

    test "inside a table" do
      assert check_text("abc", ancestors(~w(body table))) ==
               {:error, 0, "moves the text out of the <table>"}
    end

    test "inside a table section or row" do
      for parent <- ~w(tbody thead tfoot tr) do
        assert check_text("abc", ancestors(["table", parent])) ==
                 {:error, 0, "moves the text out of the <table>"}
      end
    end

    test "inside a row, inside template with no table in the stack" do
      assert check_text("abc", ancestors(~w(body template tr))) ==
               {:error, 0, "moves the text out of the <tr>"}
    end

    test "whitespace-only text inside a table" do
      assert check_text(" \t\n\r\f", ancestors(~w(body table))) == :ok
    end

    test "text with leading whitespace inside a table" do
      assert check_text("\n  abc", ancestors(~w(body table))) ==
               {:error, 0, "moves the text out of the <table>"}
    end

    test "inside colgroup" do
      assert check_text("abc", ancestors(~w(table colgroup))) ==
               {:error, 0, "closes the <colgroup> before it"}
    end

    test "inside head" do
      assert check_text("abc", ancestors(~w(html head))) ==
               {:error, 0, "moves the text into the <body>"}
    end

    test "inside html" do
      assert check_text("abc", ancestors(~w(html))) ==
               {:error, 0, "moves the text into the <body>"}
    end

    test "whitespace-only text inside html" do
      assert check_text("\n  ", ancestors(~w(html))) == :ok
    end

    test "inside frameset" do
      assert check_text("abc", ancestors(~w(html frameset))) == {:error, 0, "drops the text"}
    end

    test "whitespace-only text inside frameset" do
      assert check_text("\n  ", ancestors(~w(html frameset))) == :ok
    end

    test "inside a text-only element" do
      assert check_text("abc", ancestors(~w(body textarea))) == :ok
    end

    test "inside a table below noscript" do
      assert check_text("abc", ancestors(~w(body noscript table))) == :ok
    end

    test "inside an SVG element" do
      assert check_text("abc", ancestors(~w(svg g))) == :ok
    end

    test "inside a paragraph" do
      assert check_text("abc", ancestors(~w(body p))) == :ok
    end
  end

  describe "put_scopes/2" do
    test "no ancestors" do
      assert put_scopes(%{tag: "div", namespace: :html, context: :html}, []).scopes == %{
               a: nil,
               button: nil,
               dd_dt: nil,
               li: nil,
               p: nil,
               select: nil,
               noscript?: false
             }
    end

    test "the element is one a rule looks for" do
      [p | _ancestors] = ancestors(~w(body p))

      assert p.scopes.p == 0
    end

    test "the element a rule looks for is further up" do
      [span | _ancestors] = ancestors(~w(body p span b))

      assert span.scopes.p == 2
    end

    test "an element that bounds the scope" do
      [cell | _ancestors] = ancestors(~w(p table tbody tr td))

      assert cell.scopes.p == nil
    end

    test "an element that bounds another scope" do
      [li | _ancestors] = ancestors(~w(ul li div))

      assert li.scopes.li == 1
    end

    test "an element in another namespace with a tag name a rule looks for" do
      [svg_p | _ancestors] = ancestors(~w(svg p))

      assert svg_p.scopes.p == nil
    end

    test "noscript is carried down" do
      [element | _ancestors] = ancestors(~w(noscript div span))

      assert element.scopes.noscript?
    end

    test "the select a rule looks for is further up" do
      [span | _ancestors] = ancestors(~w(select option span))

      assert span.scopes.select == 2
    end

    test "a template bounds the select scope" do
      [div | _ancestors] = ancestors(~w(select template div))

      assert div.scopes.select == nil
    end
  end
end
