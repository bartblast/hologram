"use strict";

// Answers one question: would the browser's HTML parser (standards mode, scripting on) put a node
// somewhere other than as the last child of its parent? Templates must be markup the browser keeps
// as written, or the page the browser builds differs from the tree Hologram renders and patches.
//
// The ancestors are innermost first, each an object with its normalized tag name (tag), its
// namespace ("html", "svg" or "math"), the context its children sit in (context, see
// childrenContext()) and the scopes putScopes() works out for its children (scopes). A partial
// stack is fine: the rules fire on what they find in it. An empty one means the parent is unknown.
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
  static #DEFAULT_SCOPE_BOUNDARIES = [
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
  ];

  static #BUTTON_SCOPE_BOUNDARIES = [
    "html:button",
    ...Nesting.#DEFAULT_SCOPE_BOUNDARIES,
  ];

  // The HTML elements that bound table scope.
  static #TABLE_SCOPE_BOUNDARY_TAGS = new Set(["html", "table", "template"]);

  // See: https://html.spec.whatwg.org/multipage/parsing.html#special
  static #SPECIAL_ELEMENTS = [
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
  ];

  // The parser looks for an open list item up to a special element other than these.
  static #LIST_ITEM_SCOPE_BOUNDARIES = Nesting.#SPECIAL_ELEMENTS.filter(
    (key) => key !== "html:address" && key !== "html:div" && key !== "html:p",
  );

  // The elements that put a marker on the list of active formatting elements, which an <a> start tag
  // doesn't look past for an open <a>.
  static #FORMATTING_MARKER_BOUNDARIES = [
    "html:applet",
    "html:caption",
    "html:marquee",
    "html:object",
    "html:template",
    "html:td",
    "html:th",
  ];

  // Which scopes each element bounds, looked up once per element by putScopes(): the default scope,
  // button scope, the list item scope and the formatting markers. Keyed by namespace, then tag name.
  static #SCOPE_BOUNDARY_KINDS = Nesting.#buildScopeBoundaryKinds();

  // The elements the parser's "generate implied end tags" step pops.
  static #IMPLIED_END_TAGS = new Set([
    "dd",
    "dt",
    "li",
    "optgroup",
    "option",
    "p",
    "rb",
    "rp",
    "rt",
    "rtc",
  ]);

  static #NO_SCOPE_BOUNDARY_KIND = [false, false, false, false];

  static #NO_SCOPES = {
    a: null,
    button: null,
    ddDt: null,
    li: null,
    p: null,
    select: null,
    noscript: false,
  };

  static #TABLE_CELL_TAGS = new Set(["caption", "td", "th"]);

  static #TABLE_TAGS = new Set(["table"]);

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
    if (ancestors.length === 0) {
      return tagName === "plaintext" ? Nesting.#plaintextError() : null;
    }

    // With scripting on the browser reads a <noscript>'s content as text up to the first
    // </noscript, so a noscript inside one, in any namespace, ends the outer one early and what
    // follows it is parsed as elements. Nothing else below a <noscript> is checked: the browser
    // reads its content as text.
    if (ancestors[0].scopes.noscript) {
      return tagName === "noscript"
        ? Nesting.#error(
            Nesting.#outermostNoscriptIndex(ancestors),
            "ends the outer <noscript> at the inner one's end tag",
          )
        : null;
    }

    return Nesting.#checkInContext(
      tagName,
      attrs,
      ancestors,
      ancestors[0].context,
    );
  }

  // Checks whether the browser's HTML parser keeps an HTML comment as the last child of the innermost
  // ancestor. Inside an element it reads as text, it reads the comment as text too.
  static checkComment(ancestors) {
    if (ancestors.length === 0 || ancestors[0].scopes.noscript) {
      return null;
    }

    return Nesting.#isTextOnlyHtmlParent(ancestors[0], ancestors)
      ? Nesting.#error(0, "reads it as text")
      : null;
  }

  // Checks the code of an HTML script or style element, given the elements the element sits in. The
  // code is printed raw, and with scripting on the browser reads a <noscript>'s content as text up to
  // the first </noscript, so code holding one ends a noscript around it early.
  static checkCode(code, ancestors) {
    if (ancestors.length === 0 || !ancestors[0].scopes.noscript) {
      return null;
    }

    return /<\/noscript[\t\n\f\r />]/i.test(code)
      ? Nesting.#error(
          Nesting.#outermostNoscriptIndex(ancestors),
          "ends the <noscript> there",
        )
      : null;
  }

  // Checks whether the browser's HTML parser keeps the given text as the last child of the innermost
  // ancestor.
  static checkText(text, ancestors) {
    if (ancestors.length === 0) {
      return null;
    }

    const parent = ancestors[0];

    if (
      parent.scopes.noscript ||
      parent.namespace !== "html" ||
      Nesting.#WHITESPACE_REGEX.test(text)
    ) {
      return null;
    }

    return Nesting.#checkTextInParent(parent.tag, ancestors);
  }

  // Whether the start tag of an element with the given tag name and attributes ends SVG or MathML
  // content around it, so that the browser's HTML parser puts the element in HTML. An attribute
  // value is null when it isn't literal, and then doesn't count, since a nil or false value leaves
  // the attribute out.
  //
  // WARNING: must match Hologram.Template.Nesting.foreign_breakout?/2.
  static isForeignBreakout(tagName, attrs) {
    if (tagName === "font") {
      return attrs.some(
        ([name, value]) =>
          value !== null && Nesting.#FONT_BREAKOUT_ATTRS.has(name),
      );
    }

    return Nesting.#FOREIGN_BREAKOUT_TAGS.has(tagName);
  }

  // Adds to an element with its normalized tag name, namespace and children context the scopes its
  // children find from where they sit, given the ancestors the element itself sits in, and returns
  // it. Only the innermost ancestor is read, so building the ancestors one element at a time costs
  // the same at any depth.
  //
  // The scopes hold the index in the children's ancestors of the nearest HTML a, button, dd or dt,
  // li, p and select each rule looks for in its scope (null when it finds none), and whether an HTML
  // noscript is among them, so a check doesn't walk the ancestors.
  static putScopes(element, ancestors) {
    const parentScopes =
      ancestors.length === 0 ? Nesting.#NO_SCOPES : ancestors[0].scopes;

    const tagName = element.tag;
    const isHtml = element.namespace === "html";

    const [isDefaultBoundary, isButtonBoundary, isListItemBoundary, isMarker] =
      Nesting.#SCOPE_BOUNDARY_KINDS[element.namespace].get(tagName) ??
      Nesting.#NO_SCOPE_BOUNDARY_KIND;

    element.scopes = {
      a: Nesting.#scopeIndex(
        isHtml && tagName === "a",
        isMarker,
        parentScopes.a,
      ),
      button: Nesting.#scopeIndex(
        isHtml && tagName === "button",
        isDefaultBoundary,
        parentScopes.button,
      ),
      ddDt: Nesting.#scopeIndex(
        isHtml && (tagName === "dd" || tagName === "dt"),
        isListItemBoundary,
        parentScopes.ddDt,
      ),
      li: Nesting.#scopeIndex(
        isHtml && tagName === "li",
        isListItemBoundary,
        parentScopes.li,
      ),
      p: Nesting.#scopeIndex(
        isHtml && tagName === "p",
        isButtonBoundary,
        parentScopes.p,
      ),
      select: Nesting.#scopeIndex(
        isHtml && tagName === "select",
        isDefaultBoundary,
        parentScopes.select,
      ),
      noscript: (isHtml && tagName === "noscript") || parentScopes.noscript,
    };

    return element;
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

  static #buildScopeBoundaryKinds() {
    const kinds = {html: new Map(), math: new Map(), svg: new Map()};

    const keys = new Set([
      ...Nesting.#BUTTON_SCOPE_BOUNDARIES,
      ...Nesting.#LIST_ITEM_SCOPE_BOUNDARIES,
      ...Nesting.#FORMATTING_MARKER_BOUNDARIES,
    ]);

    for (const key of keys) {
      const [namespace, tagName] = key.split(":");

      kinds[namespace].set(tagName, [
        Nesting.#DEFAULT_SCOPE_BOUNDARIES.includes(key),
        Nesting.#BUTTON_SCOPE_BOUNDARIES.includes(key),
        Nesting.#LIST_ITEM_SCOPE_BOUNDARIES.includes(key),
        Nesting.#FORMATTING_MARKER_BOUNDARIES.includes(key),
      ]);
    }

    return kinds;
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
    const scopes = ancestors[0].scopes;

    if (tagName === "li") {
      return Nesting.#closedAncestorError(scopes.li, ancestors);
    }

    if (tagName === "dd" || tagName === "dt") {
      return Nesting.#closedAncestorError(scopes.ddDt, ancestors);
    }

    if (tagName === "button") {
      return Nesting.#closedAncestorError(scopes.button, ancestors);
    }

    if (tagName === "a") {
      return Nesting.#closedAncestorError(scopes.a, ancestors);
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

    return Nesting.#closedAncestorError(ancestors[0].scopes.p, ancestors);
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

    // A frameset keeps only frames, framesets and noframes. The parser drops any other start tag in
    // it.
    if (parentTag === "frameset") {
      return tagName === "frame" ||
        tagName === "frameset" ||
        tagName === "noframes"
        ? null
        : Nesting.#droppedStartTagError(tagName);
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
      if (Nesting.isForeignBreakout(tagName, attrs)) {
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
    if (Nesting.#isTextOnlyHtmlParent(parent, ancestors)) {
      return Nesting.#error(0, "reads it as text");
    }

    if (tagName === "plaintext") {
      return Nesting.#plaintextError();
    }

    // Rule 3b.
    if (tagName === "image" && Nesting.#isHtmlContextKnown(ancestors)) {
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

    // The parser puts head content into the <head> while the <body> hasn't started yet and into
    // the <body> after it, and the ancestors don't tell which. A <noscript> after the <head> goes
    // into the <body>, which is where a layout usually has it.
    if (Nesting.#HEAD_CHILDREN.has(tagName) && tagName !== "noscript") {
      return Nesting.#error(0, "moves it into the <head> or the <body>");
    }

    if (tagName === "frame" || tagName === "html") {
      return Nesting.#droppedStartTagError(tagName);
    }

    return Nesting.#error(0, "moves it into the <body>");
  }

  // What the parser does with a start tag it reads in a table, outside the tags the table mode keeps.
  // The tags a table section or row doesn't keep get the same treatment.
  static #checkInTable(tagName, ancestors) {
    const tableIndex = Nesting.#findInTableScope(
      ancestors,
      Nesting.#TABLE_TAGS,
    );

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

    if (ancestors.some((ancestor) => Nesting.#isHtml(ancestor, "template"))) {
      return Nesting.#droppedStartTagError(tagName);
    }

    // Named at the outer form, like outside a table, so trusted HTML's check sees it's a template's
    // element the parser acts on.
    const formIndex = ancestors.findIndex((ancestor) =>
      Nesting.#isHtml(ancestor, "form"),
    );

    if (formIndex !== -1) {
      return Nesting.#error(formIndex, "drops the inner <form> start tag");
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

    // Rule 4: <select> content isn't modelled, since customizable select differs across browsers,
    // except what every browser's parser does in it, see #checkInSelect(). Past a scope boundary,
    // like a <template>, the parser no longer sees the <select>.
    if (parent.scopes.select !== null) {
      return Nesting.#checkInSelect(tagName, parent, ancestors);
    }

    if (parent.namespace === "html") {
      return Nesting.#checkInHtmlParent(tagName, attrs, parent.tag, ancestors);
    }

    return Nesting.#checkAnywhere(tagName, ancestors);
  }

  // A <select> or <input> start tag ends the <select> in scope. An <option>, <optgroup> or <hr> one
  // pops the run of elements with implied end tags it's in (a browser without customizable select
  // drops the others, like a <p>, so they never stop it), and the error names the outermost
  // <option> or <optgroup> in it. An <option> one leaves an <optgroup> open.
  static #checkInSelect(tagName, parent, ancestors) {
    if (tagName === "select") {
      return Nesting.#error(
        parent.scopes.select,
        "ends the <select> at it and drops the inner one",
      );
    }

    if (tagName === "input") {
      return Nesting.#error(
        parent.scopes.select,
        "closes the <select> before it",
      );
    }

    // A table structure tag ends the <select> and gets the treatment it gets anywhere else, since a
    // browser with customizable select reads it in the table cell the <select> sits in, and one
    // without closes the <select> first.
    if (Nesting.#TABLE_STRUCTURE_TAGS.has(tagName)) {
      return Nesting.#checkAnywhere(tagName, ancestors);
    }

    if (tagName !== "option" && tagName !== "optgroup" && tagName !== "hr") {
      return null;
    }

    const isOption = tagName === "option";
    let closedIndex = null;

    for (let index = 0; index < ancestors.length; index++) {
      const ancestor = ancestors[index];

      if (
        ancestor.namespace !== "html" ||
        !Nesting.#IMPLIED_END_TAGS.has(ancestor.tag) ||
        (isOption && ancestor.tag === "optgroup")
      ) {
        break;
      }

      if (
        ancestor.tag === "option" ||
        (!isOption && ancestor.tag === "optgroup")
      ) {
        closedIndex = index;
      }
    }

    return closedIndex === null
      ? null
      : Nesting.#error(
          closedIndex,
          `closes the <${ancestors[closedIndex].tag}> before it`,
        );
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
        Nesting.#findInTableScope(ancestors, Nesting.#TABLE_TAGS) ?? 0;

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

    if (parentTag === "frameset") {
      return Nesting.#error(0, "drops the text");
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

  // The index of the nearest HTML ancestor with one of the given tag names, unless a table scope
  // boundary other than one of them comes first.
  static #findInTableScope(ancestors, tagNames) {
    for (let index = 0; index < ancestors.length; index++) {
      const ancestor = ancestors[index];

      if (ancestor.namespace !== "html") {
        continue;
      }

      if (tagNames.has(ancestor.tag)) {
        return index;
      }

      if (Nesting.#TABLE_SCOPE_BOUNDARY_TAGS.has(ancestor.tag)) {
        return null;
      }
    }

    return null;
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

  // A type value is read in any case, as the browser reads it. An input whose type isn't literal
  // counts as hidden, since its type isn't known yet.
  static #isHiddenInput(tagName, attrs) {
    if (tagName !== "input") {
      return false;
    }

    const typeAttr = attrs.find(([name, _value]) => name === "type");

    if (!typeAttr) {
      return false;
    }

    return typeAttr[1] === null || typeAttr[1].toLowerCase() === "hidden";
  }

  static #isHtml(ancestor, tagName) {
    return ancestor.namespace === "html" && ancestor.tag === tagName;
  }

  // Whether the parent is an HTML element the browser reads the content of as text. A <title> is
  // one only in HTML, see #isHtmlContextKnown().
  static #isTextOnlyHtmlParent(parent, ancestors) {
    return (
      parent.namespace === "html" &&
      Nesting.#TEXT_ONLY_PARENTS.has(parent.tag) &&
      (parent.tag !== "title" || Nesting.#isHtmlContextKnown(ancestors))
    );
  }

  // Whether the stack shows the element sits in HTML: it reaches the <html>, the <head> or the
  // <body>, or an SVG or MathML element whose HTML integration point the element is in. A template
  // for a part of an SVG image can't see the <svg> another template puts it in, so its root looks
  // like HTML.
  static #isHtmlContextKnown(ancestors) {
    return ancestors.some(
      (ancestor) =>
        Nesting.#isHtml(ancestor, "html") ||
        Nesting.#isHtml(ancestor, "head") ||
        Nesting.#isHtml(ancestor, "body") ||
        ancestor.namespace !== "html",
    );
  }

  // The index of the outermost HTML noscript, the one the browser reads as text: the last of the
  // ancestors with the noscript scope, which holds from that noscript inwards.
  static #outermostNoscriptIndex(ancestors) {
    const index = ancestors.findIndex((ancestor) => !ancestor.scopes.noscript);

    return (index === -1 ? ancestors.length : index) - 1;
  }

  static #plaintextError() {
    return Nesting.#error(
      null,
      "never closes it, so the rest of the page turns into text",
    );
  }

  // The index of the nearest element a rule looks for in a scope, given the one for the element's
  // parent: the element itself when it's one, none when it bounds the scope, and otherwise the
  // parent's one, a step further away.
  static #scopeIndex(isTarget, isBoundary, parentIndex) {
    if (isTarget) {
      return 0;
    }

    if (isBoundary || parentIndex === null) {
      return null;
    }

    return parentIndex + 1;
  }
}
