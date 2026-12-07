"use strict";

// Answers one question: would the browser's HTML parser (standards mode, scripting on) put a node
// somewhere other than as the last child of its parent? Templates must be markup the browser keeps
// as written, or the page the browser builds differs from the tree Hologram renders and patches.
//
// The ancestors are innermost first, each an object with its normalized tag name (tag), its
// namespace ("html", "svg" or "math") and the context its children sit in (context, see
// childrenContext()). A partial stack is fine: the rules fire on what they find in it. An empty one
// means the parent is unknown.
//
// A check returns null when the node stays where it's written, or an error object with the index in
// the ancestors of the element the rule is about (null when the message names no ancestor) and a
// clause completing "..., since the browser's HTML parser ...".
//
// WARNING: must match Hologram.Template.Nesting rule for rule, since the build check, the server
// render check and the client render check must agree.
//
// See: https://html.spec.whatwg.org/multipage/parsing.html#tree-construction
export default class Nesting {
  // The elements whose start tag ends foreign content, with font when it has a color, face or size
  // attribute.
  //
  // See: https://html.spec.whatwg.org/multipage/parsing.html#parsing-main-inforeign
  static #FOREIGN_BREAKOUT_TAGS = new Set([
    "b",
    "big",
    "blockquote",
    "body",
    "br",
    "center",
    "code",
    "dd",
    "div",
    "dl",
    "dt",
    "em",
    "embed",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "head",
    "hr",
    "i",
    "img",
    "li",
    "listing",
    "menu",
    "meta",
    "nobr",
    "ol",
    "p",
    "pre",
    "ruby",
    "s",
    "small",
    "span",
    "strong",
    "strike",
    "sub",
    "sup",
    "table",
    "tt",
    "u",
    "ul",
    "var",
  ]);

  static #FONT_BREAKOUT_ATTRS = new Set(["color", "face", "size"]);

  // The elements whose content the parser reads as text, so tags in it don't become elements.
  static #TEXT_ONLY_PARENTS = new Set([
    "iframe",
    "noembed",
    "noframes",
    "textarea",
    "title",
    "xmp",
  ]);

  static #HEAD_CHILDREN = new Set([
    "base",
    "basefont",
    "bgsound",
    "link",
    "meta",
    "noframes",
    "noscript",
    "script",
    "style",
    "template",
    "title",
  ]);

  static #HTML_CHILDREN = new Set(["body", "frameset", "head"]);

  static #TABLE_CHILDREN = new Set([
    "caption",
    "colgroup",
    "script",
    "style",
    "tbody",
    "template",
    "tfoot",
    "thead",
  ]);

  static #TABLE_SECTION_TAGS = new Set(["tbody", "tfoot", "thead"]);

  static #TABLE_SECTION_CHILDREN = new Set([
    "script",
    "style",
    "template",
    "tr",
  ]);

  static #TABLE_ROW_CHILDREN = new Set([
    "script",
    "style",
    "td",
    "template",
    "th",
  ]);

  // caption, col, colgroup, tbody, thead, tfoot, tr, td and th.
  static #TABLE_STRUCTURE_TAGS = new Set([
    "caption",
    "col",
    "colgroup",
    "tbody",
    "td",
    "tfoot",
    "th",
    "thead",
    "tr",
  ]);

  static #TABLE_CELL_TAGS = new Set(["caption", "td", "th"]);

  static #HEADING_TAGS = new Set(["h1", "h2", "h3", "h4", "h5", "h6"]);

  static #DOCUMENT_STRUCTURE_TAGS = new Set([
    "body",
    "frame",
    "frameset",
    "head",
    "html",
  ]);

  // The elements whose start tag closes a <p> in button scope.
  static #P_CLOSER_TAGS = new Set([
    "address",
    "article",
    "aside",
    "blockquote",
    "center",
    "dd",
    "details",
    "dialog",
    "dir",
    "div",
    "dl",
    "dt",
    "fieldset",
    "figcaption",
    "figure",
    "footer",
    "form",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "header",
    "hgroup",
    "hr",
    "li",
    "listing",
    "main",
    "menu",
    "nav",
    "ol",
    "p",
    "plaintext",
    "pre",
    "search",
    "section",
    "summary",
    "table",
    "ul",
    "xmp",
  ]);

  // Scope boundaries, as "namespace:tag" keys.
  //
  // See: https://html.spec.whatwg.org/multipage/parsing.html#has-an-element-in-the-specific-scope
  static #DEFAULT_SCOPE_BOUNDARIES = new Set([
    "html:applet",
    "html:caption",
    "html:html",
    "html:marquee",
    "html:object",
    "html:select",
    "html:table",
    "html:td",
    "html:template",
    "html:th",
    "math:annotation-xml",
    "math:mi",
    "math:mn",
    "math:mo",
    "math:ms",
    "math:mtext",
    "svg:desc",
    "svg:foreignObject",
    "svg:title",
  ]);

  static #BUTTON_SCOPE_BOUNDARIES = new Set([
    "html:button",
    ...Nesting.#DEFAULT_SCOPE_BOUNDARIES,
  ]);

  static #TABLE_SCOPE_BOUNDARIES = new Set([
    "html:html",
    "html:table",
    "html:template",
  ]);

  // See: https://html.spec.whatwg.org/multipage/parsing.html#special
  static #SPECIAL_ELEMENTS = new Set([
    "html:address",
    "html:applet",
    "html:area",
    "html:article",
    "html:aside",
    "html:base",
    "html:basefont",
    "html:bgsound",
    "html:blockquote",
    "html:body",
    "html:br",
    "html:button",
    "html:caption",
    "html:center",
    "html:col",
    "html:colgroup",
    "html:dd",
    "html:details",
    "html:dir",
    "html:div",
    "html:dl",
    "html:dt",
    "html:embed",
    "html:fieldset",
    "html:figcaption",
    "html:figure",
    "html:footer",
    "html:form",
    "html:frame",
    "html:frameset",
    "html:h1",
    "html:h2",
    "html:h3",
    "html:h4",
    "html:h5",
    "html:h6",
    "html:head",
    "html:header",
    "html:hgroup",
    "html:hr",
    "html:html",
    "html:iframe",
    "html:img",
    "html:input",
    "html:keygen",
    "html:li",
    "html:link",
    "html:listing",
    "html:main",
    "html:marquee",
    "html:menu",
    "html:meta",
    "html:nav",
    "html:noembed",
    "html:noframes",
    "html:noscript",
    "html:object",
    "html:ol",
    "html:p",
    "html:param",
    "html:plaintext",
    "html:pre",
    "html:script",
    "html:search",
    "html:section",
    "html:select",
    "html:source",
    "html:style",
    "html:summary",
    "html:table",
    "html:tbody",
    "html:td",
    "html:template",
    "html:textarea",
    "html:tfoot",
    "html:th",
    "html:thead",
    "html:title",
    "html:tr",
    "html:track",
    "html:ul",
    "html:wbr",
    "html:xmp",
    "math:annotation-xml",
    "math:mi",
    "math:mn",
    "math:mo",
    "math:ms",
    "math:mtext",
    "svg:desc",
    "svg:foreignObject",
    "svg:title",
  ]);

  // The parser looks for an open list item up to a special element other than these.
  static #LIST_ITEM_SCOPE_BOUNDARIES = new Set(
    [...Nesting.#SPECIAL_ELEMENTS].filter(
      (key) => key !== "html:address" && key !== "html:div" && key !== "html:p",
    ),
  );

  // The elements that put a marker on the list of active formatting elements, which an <a> start tag
  // doesn't look past for an open <a>.
  static #FORMATTING_MARKER_BOUNDARIES = new Set([
    "html:applet",
    "html:caption",
    "html:marquee",
    "html:object",
    "html:template",
    "html:td",
    "html:th",
  ]);

  // The SVG elements whose content the parser reads as HTML.
  //
  // See: https://html.spec.whatwg.org/multipage/parsing.html#html-integration-point
  static #SVG_HTML_INTEGRATION_POINTS = new Set([
    "desc",
    "foreignObject",
    "title",
  ]);

  // See: https://html.spec.whatwg.org/multipage/parsing.html#mathml-text-integration-point
  static #MATHML_TEXT_INTEGRATION_POINTS = new Set([
    "mi",
    "mn",
    "mo",
    "ms",
    "mtext",
  ]);

  // HTML whitespace: tab, line feed, form feed, carriage return and space.
  static #WHITESPACE_REGEX = /^[\t\n\f\r ]*$/;

  // Checks whether the browser's HTML parser keeps an element with the given normalized tag name and
  // attributes as the last child of the innermost ancestor. The attributes are [name, value] pairs,
  // the value null when it isn't literal.
  static checkElement(tagName, attrs, ancestors) {
    if (Nesting.#hasNoscriptAncestor(ancestors)) {
      return null;
    }

    if (ancestors.length === 0) {
      return tagName === "plaintext" ? Nesting.#plaintextError() : null;
    }

    return Nesting.#checkInContext(
      tagName,
      attrs,
      ancestors,
      ancestors[0].context,
    );
  }

  // Checks whether the browser's HTML parser keeps the given text as the last child of the innermost
  // ancestor.
  static checkText(text, ancestors) {
    if (ancestors.length === 0) {
      return null;
    }

    const parent = ancestors[0];

    if (
      Nesting.#WHITESPACE_REGEX.test(text) ||
      Nesting.#hasNoscriptAncestor(ancestors) ||
      parent.namespace !== "html"
    ) {
      return null;
    }

    return Nesting.#checkTextInParent(parent.tag, ancestors);
  }

  // Returns the context the content of an element with the given normalized tag name, attributes
  // and namespace sits in:
  //
  //   "html"           - HTML content, where <svg> and <math> open foreign content
  //   "svg"            - SVG content
  //   "math"           - MathML content
  //   "annotation_xml" - MathML content of an annotation-xml element without an HTML encoding,
  //                      where <svg> opens SVG content
  //   "mathml_text"    - content of a MathML text integration point (mi, mo, ...), read as HTML
  //                      except for <mglyph> and <malignmark>, which stay MathML
  //
  // The attributes are [name, value] pairs.
  //
  // WARNING: must match Hologram.Template.HTMLNormalizer.children_context/3.
  static childrenContext(tagName, attrs, namespace) {
    if (namespace === "html") {
      return "html";
    }

    if (namespace === "svg") {
      return Nesting.#SVG_HTML_INTEGRATION_POINTS.has(tagName) ? "html" : "svg";
    }

    if (Nesting.#MATHML_TEXT_INTEGRATION_POINTS.has(tagName)) {
      return "mathml_text";
    }

    if (tagName === "annotation-xml") {
      // The parser reads attribute names without regard to case, and takes the first of two with
      // one name.
      const encodingAttr = attrs.find(
        ([name, value]) => name.toLowerCase() === "encoding" && value !== null,
      );

      const encoding = encodingAttr ? encodingAttr[1].toLowerCase() : "";

      return encoding === "text/html" || encoding === "application/xhtml+xml"
        ? "html"
        : "annotation_xml";
    }

    return "math";
  }

  // Returns the namespace an element with the given normalized tag name is in when it sits in the
  // given context (see childrenContext()).
  //
  // WARNING: must match Hologram.Template.HTMLNormalizer.element_namespace/2.
  static elementNamespace(tagName, context) {
    if (
      tagName === "svg" &&
      (context === "annotation_xml" ||
        context === "html" ||
        context === "mathml_text")
    ) {
      return "svg";
    }

    if (
      tagName === "math" &&
      (context === "html" || context === "mathml_text")
    ) {
      return "math";
    }

    if (
      context === "mathml_text" &&
      (tagName === "malignmark" || tagName === "mglyph")
    ) {
      return "math";
    }

    if (context === "html" || context === "mathml_text") {
      return "html";
    }

    return context === "svg" ? "svg" : "math";
  }

  // Rule 5: table structure and document structure tags anywhere else, then rules 6 to 9.
  static #checkAnywhere(tagName, ancestors) {
    if (Nesting.#TABLE_STRUCTURE_TAGS.has(tagName)) {
      const index = Nesting.#findInTableScope(
        ancestors,
        Nesting.#TABLE_CELL_TAGS,
      );

      if (index === null) {
        return Nesting.#error(
          0,
          `drops the <${tagName}> start tag outside a table`,
        );
      }

      return Nesting.#error(
        index,
        `closes the <${ancestors[index].tag}> before it`,
      );
    }

    if (Nesting.#DOCUMENT_STRUCTURE_TAGS.has(tagName)) {
      return Nesting.#droppedStartTagError(tagName);
    }

    return (
      Nesting.#checkClosedByTag(tagName, ancestors) ??
      Nesting.#checkClosedP(tagName, ancestors)
    );
  }

  // Rules 7 to 9: start tags that close an open element of their own kind. The parser handles these
  // before closing a <p>, so they're checked first.
  static #checkClosedByTag(tagName, ancestors) {
    if (tagName === "li") {
      return Nesting.#closedAncestorError(
        Nesting.#findInScope(
          ancestors,
          new Set(["li"]),
          Nesting.#LIST_ITEM_SCOPE_BOUNDARIES,
        ),
        ancestors,
      );
    }

    if (tagName === "dd" || tagName === "dt") {
      return Nesting.#closedAncestorError(
        Nesting.#findInScope(
          ancestors,
          new Set(["dd", "dt"]),
          Nesting.#LIST_ITEM_SCOPE_BOUNDARIES,
        ),
        ancestors,
      );
    }

    if (tagName === "button") {
      return Nesting.#closedAncestorError(
        Nesting.#findInScope(
          ancestors,
          new Set(["button"]),
          Nesting.#DEFAULT_SCOPE_BOUNDARIES,
        ),
        ancestors,
      );
    }

    if (tagName === "a") {
      return Nesting.#closedAncestorError(
        Nesting.#findInScope(
          ancestors,
          new Set(["a"]),
          Nesting.#FORMATTING_MARKER_BOUNDARIES,
        ),
        ancestors,
      );
    }

    if (tagName === "form") {
      const index = ancestors.findIndex((ancestor) =>
        Nesting.#isHtml(ancestor, "form"),
      );

      if (
        index !== -1 &&
        !ancestors.some((ancestor) => Nesting.#isHtml(ancestor, "template"))
      ) {
        return Nesting.#error(index, "drops the inner <form> start tag");
      }
    }

    return null;
  }

  // Rule 6: start tags that close a <p>.
  static #checkClosedP(tagName, ancestors) {
    if (!Nesting.#P_CLOSER_TAGS.has(tagName)) {
      return null;
    }

    return Nesting.#closedAncestorError(
      Nesting.#findInScope(
        ancestors,
        new Set(["p"]),
        Nesting.#BUTTON_SCOPE_BOUNDARIES,
      ),
      ancestors,
    );
  }

  // Rule 4: parent-only rules.
  static #checkInHtmlParent(tagName, attrs, parentTag, ancestors) {
    if (parentTag === "html") {
      return Nesting.#checkInHtml(tagName);
    }

    if (parentTag === "head") {
      return Nesting.#checkInHead(tagName);
    }

    if (parentTag === "table") {
      return Nesting.#checkInTableParent(tagName, attrs, ancestors);
    }

    if (Nesting.#TABLE_SECTION_TAGS.has(parentTag)) {
      return Nesting.#checkInTableSection(tagName, attrs, parentTag, ancestors);
    }

    if (parentTag === "tr") {
      return Nesting.#checkInTableRow(tagName, attrs, ancestors);
    }

    if (parentTag === "colgroup") {
      return tagName === "col" || tagName === "template"
        ? null
        : Nesting.#error(0, "closes the <colgroup> before it");
    }

    if (
      parentTag === "option" &&
      (tagName === "optgroup" || tagName === "option")
    ) {
      return Nesting.#error(0, "closes the <option> before it");
    }

    if (
      Nesting.#HEADING_TAGS.has(tagName) &&
      Nesting.#HEADING_TAGS.has(parentTag)
    ) {
      return Nesting.#error(0, `closes the <${parentTag}> before it`);
    }

    return Nesting.#checkAnywhere(tagName, ancestors);
  }

  static #checkInContext(tagName, attrs, ancestors, context) {
    // Rule 1: foreign content.
    if (
      context === "annotation_xml" ||
      context === "math" ||
      context === "svg"
    ) {
      if (Nesting.#isForeignBreakout(tagName.toLowerCase(), attrs)) {
        const index = Nesting.#foreignRootIndex(ancestors);

        return Nesting.#error(
          index,
          `ends the <${ancestors[index].tag}> before it`,
        );
      }

      return null;
    }

    if (
      context === "mathml_text" &&
      (tagName === "malignmark" || tagName === "mglyph")
    ) {
      return null;
    }

    const parent = ancestors[0];

    // Rule 3: text-only elements. plaintext and image are checked before the template rule, since
    // the parser reads them inside template content the same way as anywhere else in HTML.
    if (
      parent.namespace === "html" &&
      Nesting.#TEXT_ONLY_PARENTS.has(parent.tag)
    ) {
      return Nesting.#error(0, "reads it as text");
    }

    if (tagName === "plaintext") {
      return Nesting.#plaintextError();
    }

    // Rule 3b.
    if (tagName === "image" && Nesting.#isInHtmlDocument(ancestors)) {
      return Nesting.#error(0, "renames it to <img>, use <img>");
    }

    return Nesting.#checkStructure(tagName, attrs, ancestors);
  }

  static #checkInHead(tagName) {
    if (Nesting.#HEAD_CHILDREN.has(tagName)) {
      return null;
    }

    if (tagName === "body" || tagName === "frameset") {
      return Nesting.#error(0, "closes the <head> before it");
    }

    if (tagName === "frame" || tagName === "head" || tagName === "html") {
      return Nesting.#droppedStartTagError(tagName);
    }

    return Nesting.#error(0, "moves it into the <body>");
  }

  static #checkInHtml(tagName) {
    if (Nesting.#HTML_CHILDREN.has(tagName)) {
      return null;
    }

    // The parser puts head content into the <head> only before the <head> exists, while a
    // <noscript> after it goes into the <body>, which is where a layout usually has it.
    if (Nesting.#HEAD_CHILDREN.has(tagName) && tagName !== "noscript") {
      return Nesting.#error(0, "moves it into the <head>");
    }

    if (tagName === "frame" || tagName === "html") {
      return Nesting.#droppedStartTagError(tagName);
    }

    return Nesting.#error(0, "moves it into the <body>");
  }

  // What the parser does with a start tag it reads in a table, outside the tags the table mode keeps.
  // The tags a table section or row doesn't keep get the same treatment.
  static #checkInTable(tagName, ancestors) {
    const tableIndex = Nesting.#findInTableScope(ancestors, new Set(["table"]));

    if (tagName === "table") {
      return tableIndex === null
        ? Nesting.#droppedStartTagError("table")
        : Nesting.#error(tableIndex, "closes the <table> before it");
    }

    const index = tableIndex ?? 0;
    const tableTag = ancestors[index].tag;

    if (tagName !== "form") {
      return Nesting.#error(index, `moves it out of the <${tableTag}>`);
    }

    if (
      ancestors.some(
        (ancestor) =>
          Nesting.#isHtml(ancestor, "form") ||
          Nesting.#isHtml(ancestor, "template"),
      )
    ) {
      return Nesting.#droppedStartTagError(tagName);
    }

    return Nesting.#error(
      index,
      `closes the <form> right away and moves its content out of the <${tableTag}>`,
    );
  }

  static #checkInTableParent(tagName, attrs, ancestors) {
    if (
      Nesting.#TABLE_CHILDREN.has(tagName) ||
      Nesting.#isHiddenInput(tagName, attrs)
    ) {
      return null;
    }

    if (tagName === "col") {
      return Nesting.#error(0, "wraps it in a <colgroup>");
    }

    if (tagName === "td" || tagName === "th" || tagName === "tr") {
      return Nesting.#error(0, "wraps it in a <tbody>");
    }

    return Nesting.#checkInTable(tagName, ancestors);
  }

  static #checkInTableRow(tagName, attrs, ancestors) {
    if (
      Nesting.#TABLE_ROW_CHILDREN.has(tagName) ||
      Nesting.#isHiddenInput(tagName, attrs)
    ) {
      return null;
    }

    if (Nesting.#TABLE_STRUCTURE_TAGS.has(tagName)) {
      return Nesting.#error(0, "closes the <tr> before it");
    }

    return Nesting.#checkInTable(tagName, ancestors);
  }

  static #checkInTableSection(tagName, attrs, sectionTag, ancestors) {
    if (
      Nesting.#TABLE_SECTION_CHILDREN.has(tagName) ||
      Nesting.#isHiddenInput(tagName, attrs)
    ) {
      return null;
    }

    if (tagName === "td" || tagName === "th") {
      return Nesting.#error(0, "wraps it in a <tr>");
    }

    if (
      tagName === "caption" ||
      tagName === "col" ||
      tagName === "colgroup" ||
      Nesting.#TABLE_SECTION_TAGS.has(tagName)
    ) {
      return Nesting.#error(0, `closes the <${sectionTag}> before it`);
    }

    return Nesting.#checkInTable(tagName, ancestors);
  }

  static #checkStructure(tagName, attrs, ancestors) {
    const parent = ancestors[0];

    // Rule 2: template content is parsed in a mode its first element picks, which isn't modelled.
    if (Nesting.#isHtml(parent, "template")) {
      return null;
    }

    // Rule 4: <select> content isn't modelled, since customizable select differs across browsers.
    if (ancestors.some((ancestor) => Nesting.#isHtml(ancestor, "select"))) {
      return null;
    }

    if (parent.namespace === "html") {
      return Nesting.#checkInHtmlParent(tagName, attrs, parent.tag, ancestors);
    }

    return Nesting.#checkAnywhere(tagName, ancestors);
  }

  // The text points at its parent, since it can't be directly inside it, while the explanation names
  // the table the text is moved out of.
  static #checkTextInParent(parentTag, ancestors) {
    if (
      parentTag === "table" ||
      parentTag === "tr" ||
      Nesting.#TABLE_SECTION_TAGS.has(parentTag)
    ) {
      const index =
        Nesting.#findInTableScope(ancestors, new Set(["table"])) ?? 0;

      return Nesting.#error(
        0,
        `moves the text out of the <${ancestors[index].tag}>`,
      );
    }

    if (parentTag === "colgroup") {
      return Nesting.#error(0, "closes the <colgroup> before it");
    }

    if (parentTag === "head" || parentTag === "html") {
      return Nesting.#error(0, "moves the text into the <body>");
    }

    return null;
  }

  static #closedAncestorError(index, ancestors) {
    if (index === null) {
      return null;
    }

    return Nesting.#error(
      index,
      `closes the <${ancestors[index].tag}> before it`,
    );
  }

  static #droppedStartTagError(tagName) {
    return Nesting.#error(0, `drops the <${tagName}> start tag`);
  }

  static #error(index, explanation) {
    return {index, explanation};
  }

  // The index of the nearest HTML ancestor with one of the given tag names, unless one of the given
  // boundaries other than one of them comes first.
  static #findInScope(ancestors, tagNames, boundaries) {
    for (let index = 0; index < ancestors.length; index++) {
      const ancestor = ancestors[index];

      if (ancestor.namespace === "html" && tagNames.has(ancestor.tag)) {
        return index;
      }

      if (boundaries.has(`${ancestor.namespace}:${ancestor.tag}`)) {
        return null;
      }
    }

    return null;
  }

  static #findInTableScope(ancestors, tagNames) {
    return Nesting.#findInScope(
      ancestors,
      tagNames,
      Nesting.#TABLE_SCOPE_BOUNDARIES,
    );
  }

  // The parser pops foreign elements until it reaches an HTML element or an integration point, so
  // this is the outermost ancestor of the unbroken run of foreign content around the node - an <svg>
  // or a <math>, or the outermost one the stack has when it doesn't reach that far.
  static #foreignRootIndex(ancestors) {
    let runLength = 0;

    while (
      runLength < ancestors.length &&
      ancestors[runLength].namespace !== "html" &&
      (ancestors[runLength].context === "annotation_xml" ||
        ancestors[runLength].context === "math" ||
        ancestors[runLength].context === "svg")
    ) {
      runLength++;
    }

    return Math.max(runLength - 1, 0);
  }

  // Nothing below a <noscript> is checked: with scripting on the browser reads its content as text.
  static #hasNoscriptAncestor(ancestors) {
    return ancestors.some((ancestor) => Nesting.#isHtml(ancestor, "noscript"));
  }

  static #isForeignBreakout(tagName, attrs) {
    if (tagName === "font") {
      return attrs.some(([name, _value]) =>
        Nesting.#FONT_BREAKOUT_ATTRS.has(name.toLowerCase()),
      );
    }

    return Nesting.#FOREIGN_BREAKOUT_TAGS.has(tagName);
  }

  // The parser reads attribute names without regard to case, and takes the first of two with one
  // name. An input whose type isn't literal counts as hidden, since its type isn't known yet.
  static #isHiddenInput(tagName, attrs) {
    if (tagName !== "input") {
      return false;
    }

    const typeAttr = attrs.find(
      ([name, _value]) => name.toLowerCase() === "type",
    );

    if (!typeAttr) {
      return false;
    }

    return typeAttr[1] === null || typeAttr[1].toLowerCase() === "hidden";
  }

  static #isHtml(ancestor, tagName) {
    return ancestor.namespace === "html" && ancestor.tag === tagName;
  }

  // Whether the stack shows the element sits in an HTML document. A template for a part of an SVG
  // image can't see the <svg> another template puts it in, so its root looks like HTML.
  static #isInHtmlDocument(ancestors) {
    return ancestors.some(
      (ancestor) =>
        Nesting.#isHtml(ancestor, "html") || Nesting.#isHtml(ancestor, "body"),
    );
  }

  static #plaintextError() {
    return Nesting.#error(
      null,
      "never closes it, so the rest of the page turns into text",
    );
  }
}
