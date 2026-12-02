"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import MarkupPrinter from "../../assets/js/markup_printer.mjs";

import {h as vnode} from "../../assets/js/vendor/snabbdom/build/index.js";

defineRuntimeGlobals();

const element = (tagName, markupAttrs, children) =>
  vnode(tagName, {markupAttrs}, children);

// The expected strings are the ones the print_dom/1 tests in
// test/elixir/hologram/template/renderer_test.exs expect from the server for the same markup.
describe("MarkupPrinter", () => {
  describe("print()", () => {
    it("no nodes", () => {
      assert.equal(MarkupPrinter.print([], null), "");
    });

    describe("text", () => {
      it("is escaped", () => {
        assert.equal(
          MarkupPrinter.print([`a & b < c > d "e" 'f' &amp;`], null),
          "a &amp; b &lt; c &gt; d &quot;e&quot; &#39;f&#39; &amp;amp;",
        );
      });

      it("is escaped when the parent is not a raw text element", () => {
        assert.equal(MarkupPrinter.print(["a & b"], "div"), "a &amp; b");
      });

      it("is escaped when the parent is a textarea or a title", () => {
        const nodes = [
          element("textarea", [], ["a & b"]),
          element("title", [], ["a & b"]),
        ];

        assert.equal(
          MarkupPrinter.print(nodes, null),
          "<textarea>a &amp; b</textarea><title>a &amp; b</title>",
        );
      });

      it("is kept as it is when the parent is a script", () => {
        assert.equal(
          MarkupPrinter.print(["a && b < 'c'"], "script"),
          "a && b < 'c'",
        );
      });

      it("is kept as it is when the parent is a style", () => {
        assert.equal(MarkupPrinter.print(["a > b & c"], "style"), "a > b & c");
      });

      it("is kept as it is inside a script element", () => {
        const node = element("script", [], ["a && b < 'c'"]);

        assert.equal(
          MarkupPrinter.print([node], null),
          "<script>a && b < 'c'</script>",
        );
      });

      it("is kept as it is inside a style element", () => {
        const node = element("style", [], ["a > b & c"]);

        assert.equal(
          MarkupPrinter.print([node], null),
          "<style>a > b & c</style>",
        );
      });

      it("is escaped after a raw text element", () => {
        const nodes = [element("style", [], ["a > b"]), "a > b"];

        assert.equal(
          MarkupPrinter.print(nodes, null),
          "<style>a > b</style>a &gt; b",
        );
      });
    });

    describe("attributes", () => {
      it("with a value, in the order given", () => {
        const node = element(
          "div",
          [
            ["id", "aaa"],
            ["class", "bbb"],
          ],
          [],
        );

        assert.equal(
          MarkupPrinter.print([node], null),
          '<div id="aaa" class="bbb"></div>',
        );
      });

      it("with a value that is escaped", () => {
        const node = element("div", [["title", `a & b < c > d "e" 'f'`]], []);

        assert.equal(
          MarkupPrinter.print([node], null),
          '<div title="a &amp; b &lt; c &gt; d &quot;e&quot; &#39;f&#39;"></div>',
        );
      });

      it("with a value that is escaped on a raw text element", () => {
        const node = element("script", [["src", "/a.js?b=1&c=2"]], []);

        assert.equal(
          MarkupPrinter.print([node], null),
          '<script src="/a.js?b=1&amp;c=2"></script>',
        );
      });

      it("bare", () => {
        const node = element("input", [["checked", true]], []);

        assert.equal(MarkupPrinter.print([node], null), "<input checked />");
      });

      it("with an empty value", () => {
        const node = element("div", [["class", ""]], []);

        assert.equal(MarkupPrinter.print([node], null), "<div class></div>");
      });
    });

    describe("elements", () => {
      it("without attributes or children", () => {
        const node = element("div", [], []);

        assert.equal(MarkupPrinter.print([node], null), "<div></div>");
      });

      it("nested", () => {
        const node = element(
          "div",
          [["class", "aaa"]],
          ["a & b", element("span", [], [element("b", [], ["c"])]), "d"],
        );

        assert.equal(
          MarkupPrinter.print([node], null),
          '<div class="aaa">a &amp; b<span><b>c</b></span>d</div>',
        );
      });

      it("void", () => {
        const tagNames = [
          "area",
          "base",
          "br",
          "col",
          "embed",
          "hr",
          "img",
          "input",
          "link",
          "meta",
          "param",
          "source",
          "track",
          "wbr",
        ];

        for (const tagName of tagNames) {
          const node = element(tagName, [], []);
          assert.equal(MarkupPrinter.print([node], null), `<${tagName} />`);
        }
      });

      it("void, with an attribute", () => {
        const node = element("img", [["src", "abc.jpg"]], []);

        assert.equal(
          MarkupPrinter.print([node], null),
          '<img src="abc.jpg" />',
        );
      });

      it("void, with children", () => {
        const node = element("br", [], ["abc"]);

        assert.equal(MarkupPrinter.print([node], null), "<br />");
      });

      it("SVG", () => {
        const node = element(
          "svg",
          [["viewBox", "0 0 1 1"]],
          [
            element("path", [["d", "M0"]], []),
            element("foreignObject", [], [element("p", [], ["x"])]),
          ],
        );

        assert.equal(
          MarkupPrinter.print([node], null),
          '<svg viewBox="0 0 1 1"><path d="M0"></path><foreignObject><p>x</p></foreignObject></svg>',
        );
      });
    });

    describe("nested comments", () => {
      it("content is not escaped again", () => {
        const content = MarkupPrinter.print(
          ["a & b", element("br", [], [])],
          "div",
        );

        const node = element("div", [], [vnode("!", content)]);

        assert.equal(
          MarkupPrinter.print([node], null),
          "<div><!--a &amp; b<br />--></div>",
        );
      });

      it("empty", () => {
        assert.equal(MarkupPrinter.print([vnode("!", "")], null), "<!---->");
      });
    });

    it("doctype", () => {
      assert.equal(
        MarkupPrinter.print([vnode("!DOCTYPE", "html"), "abc"], null),
        "<!DOCTYPE html>abc",
      );
    });
  });
});
