"use strict";

import {assert} from "./support/helpers.mjs";

import Nesting from "../../assets/js/nesting.mjs";

// Builds the ancestors of a node from the elements above it, written outermost first, each a tag
// name or a [tag name, attributes] pair, the way the browser's parser places them from <html> down
// when the first one sits in HTML content.
function ancestors(elements) {
  return elements.reduce((acc, item) => {
    const [tag, attrs] = Array.isArray(item) ? item : [item, []];
    const context = acc.length === 0 ? "html" : acc[0].context;
    const namespace = Nesting.elementNamespace(tag, context);

    const element = {
      tag,
      namespace,
      context: Nesting.childrenContext(tag, attrs, namespace),
    };

    return [Nesting.putScopes(element, acc), ...acc];
  }, []);
}

function error(index, explanation) {
  return {index, explanation};
}

const plaintextError = error(
  null,
  "never closes it, so the rest of the page turns into text",
);

describe("Nesting", () => {
  describe("checkElement(), unknown parent", () => {
    it("an element is accepted", () => {
      assert.isNull(Nesting.checkElement("tr", [], []));
    });

    it("plaintext is refused", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("plaintext", [], []),
        plaintextError,
      );
    });

    it("image is accepted", () => {
      assert.isNull(Nesting.checkElement("image", [], []));
    });
  });

  describe("checkElement(), foreign content", () => {
    it("an element that ends foreign content inside svg", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], ancestors(["body", "svg", "g"])),
        error(1, "ends the <svg> before it"),
      );
    });

    it("an element that ends foreign content inside math", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("p", [], ancestors(["math", "mrow"])),
        error(1, "ends the <math> before it"),
      );
    });

    it("an element that ends foreign content, with no svg or math ancestor in the stack", () => {
      const stack = [
        Nesting.putScopes({tag: "g", namespace: "svg", context: "svg"}, []),
      ];

      assert.deepStrictEqual(
        Nesting.checkElement("div", [], stack),
        error(0, "ends the <g> before it"),
      );
    });

    it("an element that ends foreign content inside svg inside annotation-xml", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "div",
          [],
          ancestors(["math", "annotation-xml", "svg", "g"]),
        ),
        error(3, "ends the <math> before it"),
      );
    });

    it("an element that ends foreign content inside svg inside foreignObject", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "div",
          [],
          ancestors(["svg", "foreignObject", "svg", "g"]),
        ),
        error(1, "ends the <svg> before it"),
      );
    });

    it("an SVG element inside svg", () => {
      assert.isNull(
        Nesting.checkElement("circle", [], ancestors(["svg", "g"])),
      );
    });

    it("an element inside foreignObject", () => {
      assert.isNull(
        Nesting.checkElement("div", [], ancestors(["svg", "foreignObject"])),
      );
    });

    it("an element inside desc", () => {
      assert.isNull(
        Nesting.checkElement("div", [], ancestors(["svg", "desc"])),
      );
    });

    it("font with a color attribute inside svg", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("font", [["color", "red"]], ancestors(["svg"])),
        error(0, "ends the <svg> before it"),
      );
    });

    it("font with a size attribute that isn't literal inside svg", () => {
      assert.isNull(
        Nesting.checkElement("font", [["size", null]], ancestors(["svg"])),
      );
    });

    it("font without a color, face or size attribute inside svg", () => {
      assert.isNull(
        Nesting.checkElement("font", [["class", "a"]], ancestors(["svg"])),
      );
    });

    it("an element inside a MathML text integration point", () => {
      assert.isNull(Nesting.checkElement("b", [], ancestors(["math", "mi"])));
    });

    it("mglyph inside a MathML text integration point", () => {
      assert.isNull(
        Nesting.checkElement("mglyph", [], ancestors(["math", "mi"])),
      );
    });

    it("table structure tag inside a MathML text integration point", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("tr", [], ancestors(["math", "mi"])),
        error(0, "drops the <tr> start tag outside a table"),
      );
    });

    it("an element inside annotation-xml with an HTML encoding", () => {
      const stack = ancestors([
        "math",
        ["annotation-xml", [["encoding", "text/html"]]],
      ]);

      assert.isNull(Nesting.checkElement("div", [], stack));
    });

    it("an element inside annotation-xml without an HTML encoding", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], ancestors(["math", "annotation-xml"])),
        error(1, "ends the <math> before it"),
      );
    });
  });

  describe("checkElement(), template parent", () => {
    it("an element directly inside template isn't checked", () => {
      assert.isNull(
        Nesting.checkElement("tr", [], ancestors(["body", "template"])),
      );
    });

    it("plaintext directly inside template", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("plaintext", [], ancestors(["body", "template"])),
        plaintextError,
      );
    });

    it("image directly inside template", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("image", [], ancestors(["body", "template"])),
        error(0, "renames it to <img>, use <img>"),
      );
    });

    it("an element deeper inside template is checked", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("tr", [], ancestors(["body", "template", "div"])),
        error(0, "drops the <tr> start tag outside a table"),
      );
    });
  });

  describe("checkElement(), text-only elements", () => {
    it("an element inside textarea, title, iframe, noembed, noframes or xmp", () => {
      for (const parent of [
        "textarea",
        "title",
        "iframe",
        "noembed",
        "noframes",
        "xmp",
      ]) {
        assert.deepStrictEqual(
          Nesting.checkElement("b", [], ancestors(["body", parent])),
          error(0, "reads it as text"),
        );
      }
    });

    it("an element inside an SVG title", () => {
      assert.isNull(
        Nesting.checkElement("tspan", [], ancestors(["svg", "title"])),
      );
    });

    it("plaintext", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("plaintext", [], ancestors(["body", "div"])),
        plaintextError,
      );
    });

    it("image", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("image", [], ancestors(["body", "div"])),
        error(0, "renames it to <img>, use <img>"),
      );
    });

    it("image in a stack that doesn't reach html or body", () => {
      assert.isNull(Nesting.checkElement("image", [], ancestors(["g"])));
    });

    it("image inside svg", () => {
      assert.isNull(Nesting.checkElement("image", [], ancestors(["svg"])));
    });

    it("image in HTML that an SVG foreignObject in the stack starts", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "image",
          [],
          ancestors(["svg", "foreignObject", "div"]),
        ),
        error(0, "renames it to <img>, use <img>"),
      );
    });

    it("an element inside a title in a stack that doesn't reach html or body", () => {
      assert.isNull(
        Nesting.checkElement("span", [], ancestors(["g", "title"])),
      );
    });

    it("an element inside a title in a stack that reaches only head", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("span", [], ancestors(["head", "title"])),
        error(0, "reads it as text"),
      );
    });

    it("an element inside a title in HTML that an SVG foreignObject in the stack starts", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "span",
          [],
          ancestors(["svg", "foreignObject", "div", "title"]),
        ),
        error(0, "reads it as text"),
      );
    });

    it("nothing below noscript is checked", () => {
      assert.isNull(
        Nesting.checkElement("tr", [], ancestors(["body", "noscript", "div"])),
      );

      assert.isNull(
        Nesting.checkElement("plaintext", [], ancestors(["body", "noscript"])),
      );
    });

    it("noscript below noscript", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "noscript",
          [],
          ancestors(["body", "noscript", "div"]),
        ),
        error(1, "ends the outer <noscript> at the inner one's end tag"),
      );
    });

    it("noscript in SVG below noscript", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "noscript",
          [],
          ancestors(["body", "noscript", "svg"]),
        ),
        error(1, "ends the outer <noscript> at the inner one's end tag"),
      );
    });

    it("noscript below a noscript in SVG", () => {
      assert.isNull(
        Nesting.checkElement(
          "noscript",
          [],
          ancestors(["body", "svg", "noscript"]),
        ),
      );
    });
  });

  describe("checkElement(), select", () => {
    it("an element inside select isn't checked", () => {
      assert.isNull(
        Nesting.checkElement("div", [], ancestors(["body", "select"])),
      );
    });

    it("an element deeper inside select isn't checked", () => {
      assert.isNull(
        Nesting.checkElement(
          "table",
          [],
          ancestors(["body", "select", "option", "div"]),
        ),
      );
    });

    it("a table structure tag inside select in a table cell", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "tr",
          [],
          ancestors(["table", "tbody", "tr", "td", "select", "option"]),
        ),
        error(2, "closes the <td> before it"),
      );
    });

    it("a table structure tag inside select outside a table", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("tr", [], ancestors(["body", "select", "option"])),
        error(0, "drops the <tr> start tag outside a table"),
      );
    });

    it("select inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("select", [], ancestors(["body", "select"])),
        {
          index: 0,
          explanation: "ends the <select> at it and drops the inner one",
        },
      );
    });

    it("select deeper inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "select",
          [],
          ancestors(["body", "select", "option", "span"]),
        ),
        {
          index: 2,
          explanation: "ends the <select> at it and drops the inner one",
        },
      );
    });

    it("select inside a template inside select", () => {
      assert.isNull(
        Nesting.checkElement(
          "select",
          [],
          ancestors(["body", "select", "template", "div"]),
        ),
      );
    });

    it("input inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("input", [], ancestors(["body", "select"])),
        {index: 0, explanation: "closes the <select> before it"},
      );
    });

    it("input deeper inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "input",
          [],
          ancestors(["body", "select", "option", "span"]),
        ),
        {index: 2, explanation: "closes the <select> before it"},
      );
    });

    it("input inside a template inside select", () => {
      assert.isNull(
        Nesting.checkElement(
          "input",
          [],
          ancestors(["body", "select", "template", "div"]),
        ),
      );
    });

    it("option inside option inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "option",
          [],
          ancestors(["body", "select", "option"]),
        ),
        {index: 0, explanation: "closes the <option> before it"},
      );
    });

    it("optgroup inside option inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "optgroup",
          [],
          ancestors(["body", "select", "option"]),
        ),
        {index: 0, explanation: "closes the <option> before it"},
      );
    });

    it("hr inside option inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("hr", [], ancestors(["body", "select", "option"])),
        {index: 0, explanation: "closes the <option> before it"},
      );
    });

    it("optgroup inside optgroup inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "optgroup",
          [],
          ancestors(["body", "select", "optgroup"]),
        ),
        {index: 0, explanation: "closes the <optgroup> before it"},
      );
    });

    it("hr inside optgroup inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "hr",
          [],
          ancestors(["body", "select", "optgroup"]),
        ),
        {index: 0, explanation: "closes the <optgroup> before it"},
      );
    });

    it("option inside optgroup inside select", () => {
      assert.isNull(
        Nesting.checkElement(
          "option",
          [],
          ancestors(["body", "select", "optgroup"]),
        ),
      );
    });

    it("optgroup inside option inside a template inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "optgroup",
          [],
          ancestors(["body", "select", "template", "option"]),
        ),
        {index: 0, explanation: "closes the <option> before it"},
      );
    });

    it("an element inside a template inside select is checked", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "div",
          [],
          ancestors(["body", "select", "template", "p"]),
        ),
        {index: 0, explanation: "closes the <p> before it"},
      );
    });

    it("hr inside option inside optgroup inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "hr",
          [],
          ancestors(["body", "select", "optgroup", "option"]),
        ),
        {index: 1, explanation: "closes the <optgroup> before it"},
      );
    });

    it("optgroup inside option inside optgroup inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "optgroup",
          [],
          ancestors(["body", "select", "optgroup", "option"]),
        ),
        {index: 1, explanation: "closes the <optgroup> before it"},
      );
    });

    it("an SVG element inside select", () => {
      assert.isNull(
        Nesting.checkElement(
          "circle",
          [],
          ancestors(["body", "select", "svg"]),
        ),
      );
    });

    it("option inside p inside option inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "option",
          [],
          ancestors(["body", "select", "option", "p"]),
        ),
        {index: 1, explanation: "closes the <option> before it"},
      );
    });

    it("hr inside p inside option inside optgroup inside select", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "hr",
          [],
          ancestors(["body", "select", "optgroup", "option", "p"]),
        ),
        {index: 2, explanation: "closes the <optgroup> before it"},
      );
    });

    it("option inside p inside optgroup inside select", () => {
      assert.isNull(
        Nesting.checkElement(
          "option",
          [],
          ancestors(["body", "select", "optgroup", "p"]),
        ),
      );
    });

    it("option deeper inside option inside select", () => {
      assert.isNull(
        Nesting.checkElement(
          "option",
          [],
          ancestors(["body", "select", "option", "span"]),
        ),
      );
    });
  });

  describe("checkElement(), html parent", () => {
    it("head", () => {
      assert.isNull(Nesting.checkElement("head", [], ancestors(["html"])));
    });

    it("an element that belongs in head", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("meta", [], ancestors(["html"])),
        error(0, "moves it into the <head> or the <body>"),
      );
    });

    it("noscript", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("noscript", [], ancestors(["html"])),
        error(0, "moves it into the <body>"),
      );
    });

    it("frame", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("frame", [], ancestors(["html"])),
        error(0, "drops the <frame> start tag"),
      );
    });

    it("another element", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], ancestors(["html"])),
        error(0, "moves it into the <body>"),
      );
    });
  });

  describe("checkElement(), frameset parent", () => {
    it("frame, frameset or noframes", () => {
      for (const tagName of ["frame", "frameset", "noframes"]) {
        assert.isNull(
          Nesting.checkElement(tagName, [], ancestors(["html", "frameset"])),
        );
      }
    });

    it("another element", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], ancestors(["html", "frameset"])),
        error(0, "drops the <div> start tag"),
      );
    });
  });

  describe("checkElement(), head parent", () => {
    it("an element that belongs in head", () => {
      assert.isNull(
        Nesting.checkElement("meta", [], ancestors(["html", "head"])),
      );
    });

    it("body", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("body", [], ancestors(["html", "head"])),
        error(0, "closes the <head> before it"),
      );
    });

    it("head", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("head", [], ancestors(["html", "head"])),
        error(0, "drops the <head> start tag"),
      );
    });

    it("another element", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], ancestors(["html", "head"])),
        error(0, "moves it into the <body>"),
      );
    });
  });

  describe("checkElement(), table parent", () => {
    const table = ancestors(["body", "table"]);

    it("tbody", () => {
      assert.isNull(Nesting.checkElement("tbody", [], table));
    });

    it("hidden input", () => {
      assert.isNull(Nesting.checkElement("input", [["type", "hidden"]], table));
    });

    it("hidden input whose type value is written in another case", () => {
      assert.isNull(Nesting.checkElement("input", [["type", "Hidden"]], table));
    });

    it("input with a type that isn't literal", () => {
      assert.isNull(Nesting.checkElement("input", [["type", null]], table));
    });

    it("input with another type", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("input", [["type", "text"]], table),
        error(0, "moves it out of the <table>"),
      );
    });

    it("col", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("col", [], table),
        error(0, "wraps it in a <colgroup>"),
      );
    });

    it("tr, td and th", () => {
      for (const tag of ["tr", "td", "th"]) {
        assert.deepStrictEqual(
          Nesting.checkElement(tag, [], table),
          error(0, "wraps it in a <tbody>"),
        );
      }
    });

    it("table", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("table", [], table),
        error(0, "closes the <table> before it"),
      );
    });

    it("form", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("form", [], table),
        error(
          0,
          "closes the <form> right away and moves its content out of the <table>",
        ),
      );
    });

    it("form, inside another form", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("form", [], ancestors(["form", "table"])),
        error(1, "drops the inner <form> start tag"),
      );
    });

    it("another element", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], table),
        error(0, "moves it out of the <table>"),
      );
    });
  });

  describe("checkElement(), table section parent", () => {
    it("tr", () => {
      for (const section of ["tbody", "thead", "tfoot"]) {
        assert.isNull(
          Nesting.checkElement("tr", [], ancestors(["table", section])),
        );
      }
    });

    it("hidden input", () => {
      assert.isNull(
        Nesting.checkElement(
          "input",
          [["type", "hidden"]],
          ancestors(["table", "tbody"]),
        ),
      );
    });

    it("td and th", () => {
      for (const tag of ["td", "th"]) {
        assert.deepStrictEqual(
          Nesting.checkElement(tag, [], ancestors(["table", "tbody"])),
          error(0, "wraps it in a <tr>"),
        );
      }
    });

    it("another table section", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("tbody", [], ancestors(["table", "thead"])),
        error(0, "closes the <thead> before it"),
      );
    });

    it("another element", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], ancestors(["body", "table", "tbody"])),
        error(1, "moves it out of the <table>"),
      );
    });

    it("another element, with no table in the stack", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], ancestors(["tbody"])),
        error(0, "moves it out of the <tbody>"),
      );
    });
  });

  describe("checkElement(), tr parent", () => {
    const row = ancestors(["table", "tbody", "tr"]);
    const rowInTemplate = ancestors(["body", "template", "tr"]);

    const rowInTemplateInTable = ancestors([
      "table",
      "tbody",
      "tr",
      "td",
      "template",
      "tr",
    ]);

    it("td", () => {
      assert.isNull(Nesting.checkElement("td", [], row));
    });

    it("another table structure tag", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("tr", [], row),
        error(0, "closes the <tr> before it"),
      );
    });

    it("another element", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], row),
        error(2, "moves it out of the <table>"),
      );
    });

    it("another element, inside template with no table in the stack", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], rowInTemplate),
        error(0, "moves it out of the <tr>"),
      );
    });

    it("another element, inside template inside a table", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], rowInTemplateInTable),
        error(0, "moves it out of the <tr>"),
      );
    });

    it("table", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("table", [], row),
        error(2, "closes the <table> before it"),
      );
    });

    it("table, inside template with no table in the stack", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("table", [], rowInTemplate),
        error(0, "drops the <table> start tag"),
      );
    });

    it("table, inside template inside a table", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("table", [], rowInTemplateInTable),
        error(0, "drops the <table> start tag"),
      );
    });

    it("form, inside template", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("form", [], rowInTemplate),
        error(0, "drops the <form> start tag"),
      );
    });
  });

  describe("checkElement(), colgroup parent", () => {
    it("col", () => {
      assert.isNull(
        Nesting.checkElement("col", [], ancestors(["table", "colgroup"])),
      );
    });

    it("another element", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], ancestors(["table", "colgroup"])),
        error(0, "closes the <colgroup> before it"),
      );
    });
  });

  describe("checkElement(), option parent", () => {
    it("option", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("option", [], ancestors(["datalist", "option"])),
        error(0, "closes the <option> before it"),
      );
    });

    it("another element", () => {
      assert.isNull(
        Nesting.checkElement("b", [], ancestors(["datalist", "option"])),
      );
    });
  });

  describe("checkElement(), heading parent", () => {
    it("heading", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("h2", [], ancestors(["body", "h1"])),
        error(0, "closes the <h1> before it"),
      );
    });

    it("another element", () => {
      assert.isNull(
        Nesting.checkElement("span", [], ancestors(["body", "h1"])),
      );
    });
  });

  describe("checkElement(), table structure tags elsewhere", () => {
    it("outside a table", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("tr", [], ancestors(["body", "div"])),
        error(0, "drops the <tr> start tag outside a table"),
      );
    });

    it("inside a table cell", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "td",
          [],
          ancestors(["table", "tbody", "tr", "td", "div"]),
        ),
        error(1, "closes the <td> before it"),
      );
    });

    it("inside a caption", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("tr", [], ancestors(["table", "caption"])),
        error(0, "closes the <caption> before it"),
      );
    });

    it("inside a table nested in a cell", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "td",
          [],
          ancestors(["td", "table", "caption", "div"]),
        ),
        error(1, "closes the <caption> before it"),
      );
    });

    it("a cell beyond a table scope boundary", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("td", [], ancestors(["td", "template", "div"])),
        error(0, "drops the <td> start tag outside a table"),
      );
    });

    it("an element inside a table cell", () => {
      assert.isNull(
        Nesting.checkElement(
          "div",
          [],
          ancestors(["table", "tbody", "tr", "td"]),
        ),
      );
    });
  });

  describe("checkElement(), document structure tags elsewhere", () => {
    it("body", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("body", [], ancestors(["html", "body", "div"])),
        error(0, "drops the <body> start tag"),
      );
    });

    it("head", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("head", [], ancestors(["html", "body"])),
        error(0, "drops the <head> start tag"),
      );
    });
  });

  describe("checkElement(), elements that close a paragraph", () => {
    it("directly inside a paragraph", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("div", [], ancestors(["body", "p"])),
        error(0, "closes the <p> before it"),
      );
    });

    it("inside an element inside a paragraph", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("ul", [], ancestors(["body", "p", "span"])),
        error(1, "closes the <p> before it"),
      );
    });

    it("paragraph inside a paragraph", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("p", [], ancestors(["body", "p"])),
        error(0, "closes the <p> before it"),
      );
    });

    it("table inside a paragraph", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("table", [], ancestors(["body", "p"])),
        error(0, "closes the <p> before it"),
      );
    });

    it("inside a button inside a paragraph", () => {
      assert.isNull(
        Nesting.checkElement("div", [], ancestors(["body", "p", "button"])),
      );
    });

    it("inside a table cell inside a paragraph", () => {
      assert.isNull(
        Nesting.checkElement(
          "div",
          [],
          ancestors(["body", "p", "table", "tbody", "tr", "td"]),
        ),
      );
    });

    it("inside foreignObject inside a paragraph", () => {
      assert.isNull(
        Nesting.checkElement(
          "div",
          [],
          ancestors(["body", "p", "svg", "foreignObject"]),
        ),
      );
    });

    it("inside mi inside a paragraph", () => {
      assert.isNull(
        Nesting.checkElement("div", [], ancestors(["body", "p", "math", "mi"])),
      );
    });

    it("an inline element inside a paragraph", () => {
      assert.isNull(Nesting.checkElement("span", [], ancestors(["body", "p"])));
    });
  });

  describe("checkElement(), list items", () => {
    it("li inside li", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("li", [], ancestors(["body", "ul", "li"])),
        error(0, "closes the <li> before it"),
      );
    });

    it("li inside a div inside li", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("li", [], ancestors(["body", "ul", "li", "div"])),
        error(1, "closes the <li> before it"),
      );
    });

    it("li inside a paragraph inside li", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("li", [], ancestors(["body", "ul", "li", "p"])),
        error(1, "closes the <li> before it"),
      );
    });

    it("li inside a list inside li", () => {
      assert.isNull(
        Nesting.checkElement("li", [], ancestors(["body", "ul", "li", "ul"])),
      );
    });

    it("li inside a section inside li", () => {
      assert.isNull(
        Nesting.checkElement(
          "li",
          [],
          ancestors(["body", "ul", "li", "section"]),
        ),
      );
    });

    it("li inside a span inside li", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("li", [], ancestors(["body", "ul", "li", "span"])),
        error(1, "closes the <li> before it"),
      );
    });

    it("li inside a paragraph", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("li", [], ancestors(["body", "ul", "p"])),
        error(0, "closes the <p> before it"),
      );
    });

    it("dd inside dt", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("dd", [], ancestors(["body", "dl", "dt"])),
        error(0, "closes the <dt> before it"),
      );
    });

    it("dt inside a div inside dd", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("dt", [], ancestors(["body", "dl", "dd", "div"])),
        error(1, "closes the <dd> before it"),
      );
    });

    it("dd inside a list inside dt", () => {
      assert.isNull(
        Nesting.checkElement("dd", [], ancestors(["body", "dl", "dt", "dl"])),
      );
    });

    it("dd inside li", () => {
      assert.isNull(
        Nesting.checkElement("dd", [], ancestors(["body", "ul", "li"])),
      );
    });
  });

  describe("checkElement(), buttons", () => {
    it("button inside button", () => {
      assert.deepStrictEqual(
        Nesting.checkElement(
          "button",
          [],
          ancestors(["body", "button", "span"]),
        ),
        error(1, "closes the <button> before it"),
      );
    });

    it("button inside a table cell inside button", () => {
      assert.isNull(
        Nesting.checkElement(
          "button",
          [],
          ancestors(["body", "button", "table", "tbody", "tr", "td"]),
        ),
      );
    });

    it("button outside button", () => {
      assert.isNull(
        Nesting.checkElement("button", [], ancestors(["body", "div"])),
      );
    });
  });

  describe("checkElement(), links", () => {
    it("a inside a", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("a", [], ancestors(["body", "a", "span"])),
        error(1, "closes the <a> before it"),
      );
    });

    it("a inside a table cell inside a", () => {
      assert.isNull(
        Nesting.checkElement(
          "a",
          [],
          ancestors(["body", "a", "table", "tbody", "tr", "td"]),
        ),
      );
    });

    it("a inside an object inside a", () => {
      assert.isNull(
        Nesting.checkElement("a", [], ancestors(["body", "a", "object"])),
      );
    });

    it("a inside a div inside a", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("a", [], ancestors(["body", "a", "div"])),
        error(1, "closes the <a> before it"),
      );
    });

    it("a outside a", () => {
      assert.isNull(Nesting.checkElement("a", [], ancestors(["body", "div"])));
    });
  });

  describe("checkElement(), forms", () => {
    it("form inside form", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("form", [], ancestors(["body", "form", "div"])),
        error(1, "drops the inner <form> start tag"),
      );
    });

    it("form inside template inside form", () => {
      assert.isNull(
        Nesting.checkElement(
          "form",
          [],
          ancestors(["body", "form", "template", "div"]),
        ),
      );
    });

    it("form inside a paragraph", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("form", [], ancestors(["body", "p"])),
        error(0, "closes the <p> before it"),
      );
    });

    it("form inside a paragraph inside form", () => {
      assert.deepStrictEqual(
        Nesting.checkElement("form", [], ancestors(["body", "form", "p"])),
        error(1, "drops the inner <form> start tag"),
      );
    });

    it("form outside form", () => {
      assert.isNull(
        Nesting.checkElement("form", [], ancestors(["body", "div"])),
      );
    });
  });

  describe("checkComment()", () => {
    it("unknown parent", () => {
      assert.isNull(Nesting.checkComment([]));
    });

    it("inside an element the browser reads as text", () => {
      for (const parent of [
        "iframe",
        "noembed",
        "noframes",
        "textarea",
        "xmp",
      ]) {
        assert.deepStrictEqual(
          Nesting.checkComment(ancestors(["body", parent])),
          error(0, "reads it as text"),
        );
      }
    });

    it("inside an HTML title", () => {
      assert.deepStrictEqual(
        Nesting.checkComment(ancestors(["html", "head", "title"])),
        error(0, "reads it as text"),
      );
    });

    it("inside a title the stack doesn't show is in HTML", () => {
      assert.isNull(Nesting.checkComment(ancestors(["title"])));
    });

    it("inside an element the browser keeps comments in", () => {
      assert.isNull(Nesting.checkComment(ancestors(["body", "table"])));
    });

    it("inside noscript", () => {
      assert.isNull(
        Nesting.checkComment(ancestors(["body", "noscript", "textarea"])),
      );
    });
  });

  describe("checkCode()", () => {
    it("an end tag of noscript below noscript", () => {
      for (const code of [
        "a = '</noscript>'",
        "</NoScript ",
        "</noscript/",
        "</noscript\n",
      ]) {
        assert.deepStrictEqual(
          Nesting.checkCode(code, ancestors(["body", "noscript", "div"])),
          error(1, "ends the <noscript> there"),
        );
      }
    });

    it("noscript not followed by a character that ends a tag name", () => {
      assert.isNull(
        Nesting.checkCode("</noscripts>", ancestors(["body", "noscript"])),
      );

      assert.isNull(
        Nesting.checkCode("a = '</noscript", ancestors(["body", "noscript"])),
      );
    });

    it("an end tag of noscript outside noscript", () => {
      assert.isNull(
        Nesting.checkCode("</noscript>", ancestors(["body", "div"])),
      );
    });

    it("unknown parent", () => {
      assert.isNull(Nesting.checkCode("</noscript>", []));
    });
  });

  describe("checkText()", () => {
    it("unknown parent", () => {
      assert.isNull(Nesting.checkText("abc", []));
    });

    it("inside a table", () => {
      assert.deepStrictEqual(
        Nesting.checkText("abc", ancestors(["body", "table"])),
        error(0, "moves the text out of the <table>"),
      );
    });

    it("inside a table section or row", () => {
      for (const parent of ["tbody", "thead", "tfoot", "tr"]) {
        assert.deepStrictEqual(
          Nesting.checkText("abc", ancestors(["table", parent])),
          error(0, "moves the text out of the <table>"),
        );
      }
    });

    it("inside a row, inside template with no table in the stack", () => {
      assert.deepStrictEqual(
        Nesting.checkText("abc", ancestors(["body", "template", "tr"])),
        error(0, "moves the text out of the <tr>"),
      );
    });

    it("whitespace-only text inside a table", () => {
      assert.isNull(
        Nesting.checkText(" \t\n\r\f", ancestors(["body", "table"])),
      );
    });

    it("text with leading whitespace inside a table", () => {
      assert.deepStrictEqual(
        Nesting.checkText("\n  abc", ancestors(["body", "table"])),
        error(0, "moves the text out of the <table>"),
      );
    });

    it("inside colgroup", () => {
      assert.deepStrictEqual(
        Nesting.checkText("abc", ancestors(["table", "colgroup"])),
        error(0, "closes the <colgroup> before it"),
      );
    });

    it("inside head", () => {
      assert.deepStrictEqual(
        Nesting.checkText("abc", ancestors(["html", "head"])),
        error(0, "moves the text into the <body>"),
      );
    });

    it("inside html", () => {
      assert.deepStrictEqual(
        Nesting.checkText("abc", ancestors(["html"])),
        error(0, "moves the text into the <body>"),
      );
    });

    it("whitespace-only text inside html", () => {
      assert.isNull(Nesting.checkText("\n  ", ancestors(["html"])));
    });

    it("inside frameset", () => {
      assert.deepStrictEqual(
        Nesting.checkText("abc", ancestors(["html", "frameset"])),
        error(0, "drops the text"),
      );
    });

    it("whitespace-only text inside frameset", () => {
      assert.isNull(Nesting.checkText("\n  ", ancestors(["html", "frameset"])));
    });

    it("inside a text-only element", () => {
      assert.isNull(Nesting.checkText("abc", ancestors(["body", "textarea"])));
    });

    it("inside a table below noscript", () => {
      assert.isNull(
        Nesting.checkText("abc", ancestors(["body", "noscript", "table"])),
      );
    });

    it("inside an SVG element", () => {
      assert.isNull(Nesting.checkText("abc", ancestors(["svg", "g"])));
    });

    it("inside a paragraph", () => {
      assert.isNull(Nesting.checkText("abc", ancestors(["body", "p"])));
    });
  });

  describe("childrenContext()", () => {
    it("HTML element", () => {
      assert.equal(Nesting.childrenContext("div", [], "html"), "html");
    });

    it("SVG HTML integration point", () => {
      for (const tag of ["desc", "foreignObject", "title"]) {
        assert.equal(Nesting.childrenContext(tag, [], "svg"), "html");
      }
    });

    it("another SVG element", () => {
      assert.equal(Nesting.childrenContext("g", [], "svg"), "svg");
    });

    it("MathML text integration point", () => {
      for (const tag of ["mi", "mn", "mo", "ms", "mtext"]) {
        assert.equal(Nesting.childrenContext(tag, [], "math"), "mathml_text");
      }
    });

    it("annotation-xml with an HTML encoding", () => {
      for (const encoding of ["text/html", "Application/XHTML+XML"]) {
        assert.equal(
          Nesting.childrenContext(
            "annotation-xml",
            [["ENCODING", encoding]],
            "math",
          ),
          "html",
        );
      }
    });

    it("annotation-xml with another encoding", () => {
      assert.equal(
        Nesting.childrenContext(
          "annotation-xml",
          [["encoding", "image/svg+xml"]],
          "math",
        ),
        "annotation_xml",
      );
    });

    it("annotation-xml without an encoding", () => {
      assert.equal(
        Nesting.childrenContext("annotation-xml", [], "math"),
        "annotation_xml",
      );
    });

    it("annotation-xml with an encoding that isn't literal before a literal one", () => {
      assert.equal(
        Nesting.childrenContext(
          "annotation-xml",
          [
            ["encoding", null],
            ["encoding", "text/html"],
          ],
          "math",
        ),
        "html",
      );
    });

    it("annotation-xml with two encodings", () => {
      assert.equal(
        Nesting.childrenContext(
          "annotation-xml",
          [
            ["Encoding", "x"],
            ["encoding", "text/html"],
          ],
          "math",
        ),
        "annotation_xml",
      );
    });

    it("annotation-xml with an empty encoding before an HTML one", () => {
      assert.equal(
        Nesting.childrenContext(
          "annotation-xml",
          [
            ["encoding", ""],
            ["encoding", "text/html"],
          ],
          "math",
        ),
        "annotation_xml",
      );
    });

    it("another MathML element", () => {
      assert.equal(Nesting.childrenContext("mrow", [], "math"), "math");
    });
  });

  describe("putScopes()", () => {
    it("no ancestors", () => {
      assert.deepStrictEqual(
        Nesting.putScopes({tag: "div", namespace: "html", context: "html"}, [])
          .scopes,
        {
          a: null,
          button: null,
          ddDt: null,
          li: null,
          p: null,
          select: null,
          noscript: false,
        },
      );
    });

    it("the element is one a rule looks for", () => {
      assert.equal(ancestors(["body", "p"])[0].scopes.p, 0);
    });

    it("the element a rule looks for is further up", () => {
      assert.equal(ancestors(["body", "p", "span", "b"])[0].scopes.p, 2);
    });

    it("an element that bounds the scope", () => {
      assert.isNull(ancestors(["p", "table", "tbody", "tr", "td"])[0].scopes.p);
    });

    it("an element that bounds another scope", () => {
      assert.equal(ancestors(["ul", "li", "div"])[0].scopes.li, 1);
    });

    it("an element in another namespace with a tag name a rule looks for", () => {
      assert.isNull(ancestors(["svg", "p"])[0].scopes.p);
    });

    it("noscript is carried down", () => {
      assert.isTrue(ancestors(["noscript", "div", "span"])[0].scopes.noscript);
    });

    it("the select a rule looks for is further up", () => {
      assert.equal(ancestors(["select", "option", "span"])[0].scopes.select, 2);
    });

    it("a template bounds the select scope", () => {
      assert.isNull(ancestors(["select", "template", "div"])[0].scopes.select);
    });
  });

  describe("elementNamespace()", () => {
    it("svg in HTML, MathML text and annotation-xml content", () => {
      for (const context of ["html", "mathml_text", "annotation_xml"]) {
        assert.equal(Nesting.elementNamespace("svg", context), "svg");
      }
    });

    it("math in HTML and MathML text content", () => {
      for (const context of ["html", "mathml_text"]) {
        assert.equal(Nesting.elementNamespace("math", context), "math");
      }
    });

    it("mglyph and malignmark in MathML text content", () => {
      for (const tag of ["mglyph", "malignmark"]) {
        assert.equal(Nesting.elementNamespace(tag, "mathml_text"), "math");
      }
    });

    it("another element in HTML and MathML text content", () => {
      for (const context of ["html", "mathml_text"]) {
        assert.equal(Nesting.elementNamespace("div", context), "html");
      }
    });

    it("svg in MathML content", () => {
      assert.equal(Nesting.elementNamespace("svg", "math"), "math");
    });

    it("math in SVG content", () => {
      assert.equal(Nesting.elementNamespace("math", "svg"), "svg");
    });

    it("an element in SVG content", () => {
      assert.equal(Nesting.elementNamespace("p", "svg"), "svg");
    });

    it("an element in MathML and annotation-xml content", () => {
      for (const context of ["math", "annotation_xml"]) {
        assert.equal(Nesting.elementNamespace("mrow", context), "math");
      }
    });
  });
});
