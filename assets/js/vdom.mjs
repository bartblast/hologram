"use strict";

import App from "./app.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import TrustedTypes from "./trusted_types.mjs";

import {
  attributesModule,
  eventListenersModule,
  h,
  htmlDomApi,
  init,
  vnode as rawVnode,
} from "./vendor/snabbdom/build/index.js";

// The selector of the vnode trusted HTML renders to. The leading space keeps it from ever being a
// tag name a template or a dynamic tag produces, and from starting with the letters the document
// patch tells the head and the body apart by.
export const TRUSTED_HTML_SEL = " trusted-html";

// The text of the comments a trusted HTML range is put between.
//
// WARNING: must match Hologram.Template.HTMLNormalizer.range_start_marker/0 and range_end_marker/0.
export const TRUSTED_HTML_RANGE_START = "hologram-html";
export const TRUSTED_HTML_RANGE_END = "/hologram-html";

// Where the docs explain where trusted HTML can go, for the errors and warnings about it.
const TRUSTED_HTML_DOCS_URL = "https://hologram.page/docs/template-syntax";

// The elements removed from trusted HTML, as the server removes them: a script runs when the
// browser parses a page but never through innerHTML, a plaintext turns the rest of a page into
// text, and a noscript's content is markup to the server's parser and text to the browser's.
//
// WARNING: must match @dropped_elements in Hologram.Template.HTMLNormalizer.
const TRUSTED_HTML_DROPPED_ELEMENTS = "noscript, plaintext, script";

// The namespace URIs of the namespaces Hologram.Template.Nesting names.
const NAMESPACE_URIS = {
  html: "http://www.w3.org/1999/xhtml",
  math: "http://www.w3.org/1998/Math/MathML",
  svg: "http://www.w3.org/2000/svg",
};

// The elements other tools share with Hologram, whose attributes the boot mirror reads only for the
// names the render has (see Vdom.#mirroredAttrs).
const SHARED_ELEMENT_NAMES = new Set(["body", "head", "html"]);

// How many parses of trusted HTML Vdom.trustedHtmlParseCache keeps.
const TRUSTED_HTML_PARSE_CACHE_SIZE = 32;

// A trusted HTML vnode stands for a range of nodes rather than one: its elm is the comment the
// range starts with, which knows the comment it ends with, and the content sits between the two.
// The diff makes every change to the DOM through this API, so moving, inserting and removing the
// start comment do the same to the whole range, and the next sibling of a range is the node after
// its end. Snabbdom's own fragments can't stand in for this: a DocumentFragment is empty once it
// has been inserted, so moving one moves nothing.
const isTrustedHtmlRangeStart = (node) => node?.hologramRangeEnd !== undefined;

// The node after the given one in a range, which the range's end must follow.
const nextTrustedHtmlRangeNode = (node) => {
  if (node.nextSibling === null) {
    throw new HologramRuntimeError(
      "a trusted HTML range lost the comment it ends with, so something outside Hologram changed the page",
    );
  }

  return node.nextSibling;
};

const trustedHtmlRangeNodes = (start) => {
  const nodes = [start];
  let node = start;

  while (node !== start.hologramRangeEnd) {
    node = nextTrustedHtmlRangeNode(node);
    nodes.push(node);
  }

  return nodes;
};

const createTrustedHtmlRange = () => {
  const start = document.createComment(TRUSTED_HTML_RANGE_START);
  const end = document.createComment(TRUSTED_HTML_RANGE_END);

  start.hologramRangeEnd = end;
  document.createDocumentFragment().append(start, end);

  return start;
};

const domApi = {
  ...htmlDomApi,

  appendChild: (parentNode, child) => {
    if (isTrustedHtmlRangeStart(child)) {
      parentNode.append(...trustedHtmlRangeNodes(child));
    } else {
      htmlDomApi.appendChild(parentNode, child);
    }
  },

  createElement: (tagName, options) =>
    tagName === TRUSTED_HTML_SEL
      ? createTrustedHtmlRange()
      : htmlDomApi.createElement(tagName, options),

  createElementNS: (namespaceURI, qualifiedName, options) =>
    qualifiedName === TRUSTED_HTML_SEL
      ? createTrustedHtmlRange()
      : htmlDomApi.createElementNS(namespaceURI, qualifiedName, options),

  insertBefore: (parentNode, newNode, referenceNode) => {
    if (isTrustedHtmlRangeStart(newNode)) {
      for (const node of trustedHtmlRangeNodes(newNode)) {
        parentNode.insertBefore(node, referenceNode);
      }
    } else {
      htmlDomApi.insertBefore(parentNode, newNode, referenceNode);
    }
  },

  nextSibling: (node) =>
    isTrustedHtmlRangeStart(node)
      ? node.hologramRangeEnd.nextSibling
      : htmlDomApi.nextSibling(node),

  removeChild: (node, child) => {
    if (isTrustedHtmlRangeStart(child)) {
      for (const rangeNode of trustedHtmlRangeNodes(child)) {
        node.removeChild(rangeNode);
      }
    } else {
      htmlDomApi.removeChild(node, child);
    }
  },
};

const removeTrustedHtmlRangeContent = (start) => {
  const end = start.hologramRangeEnd;

  while (start.nextSibling !== end) {
    nextTrustedHtmlRangeNode(start).remove();
  }
};

// The document trusted HTML is parsed in. It has no browsing context, so its parser runs with
// scripting off, as the server's does - a noscript's content is markup rather than text - no
// custom element constructor runs for the context element, and nothing in the content loads or
// fires until it's inserted into the page.
let trustedHtmlParsingDocument = null;

// Puts the nodes of the vnode's trusted HTML between its range comments, parsed in the context of
// the element the range sits in.
const fillTrustedHtmlRange = (vnode) => {
  const start = vnode.elm;
  const end = start.hologramRangeEnd;

  end.before(
    ...Vdom.parseTrustedHtml(vnode.data.hologramHtml.html, start.parentNode),
  );
};

// Rewrites a range whose HTML changed. A range is filled on creation by its vnode's insert hook,
// which runs once the range is in the DOM, since parsing it needs the parent the range sits in.
const trustedHtmlModule = {
  update: (oldVnode, vnode) => {
    const html = vnode.data.hologramHtml?.html;

    if (html === undefined || html === oldVnode.data.hologramHtml?.html) {
      return;
    }

    removeTrustedHtmlRangeContent(vnode.elm);
    fillTrustedHtmlRange(vnode);
  },
};

// The elements HTML gives a nonce attribute to.
const NONCED_ELEMENTS = new Set(["link", "script", "style"]);

// An element the diff creates carries the document's Content Security Policy nonce before it is
// inserted, so the policy lets it load or run. The nonce is set through the property and not as an
// attribute: when an element is connected to a document whose policy came in a header, browsers
// hide its nonce, the content attribute becomes the empty string while the property keeps the
// value, so that CSS attribute selectors cannot read it, and an attribute set from here would undo
// that hiding.
const cspNonceModule = {
  create: (_emptyVnode, vnode) => {
    if (App.cspNonce !== null && NONCED_ELEMENTS.has(vnode.elm.localName)) {
      vnode.elm.nonce = App.cspNonce;
    }
  },
};

// A script element the diff creates gets its URL and code from data.hologramScript, assigned
// through the runtime's Trusted Types policy before it is inserted, which is when it runs. Neither
// travels as an attribute or a child: the diff sets those as plain strings, which a document
// enforcing Trusted Types refuses at a script. A script vnode is keyed by what it runs, so one
// that changes is a new element, and nothing is ever assigned to a script that already ran.
const scriptModule = {
  create: (_emptyVnode, vnode) => {
    const script = vnode.data.hologramScript;

    if (script === undefined) {
      return;
    }

    if (script.src !== null) {
      vnode.elm.src = TrustedTypes.scriptUrl(script.src);
    }

    // textContent rather than text, which an SVG script element does not have.
    if (script.code !== null) {
      vnode.elm.textContent = TrustedTypes.script(script.code);
    }
  },
};

const patchModules = [
  attributesModule,
  cspNonceModule,
  eventListenersModule,
  scriptModule,
  trustedHtmlModule,
];

const patch = init(patchModules, domApi);

// The keys a duplicate-key warning was logged for, so that each is logged once per page load.
const warnedDuplicateKeys = new Set();

export default class Vdom {
  // The DOM API the diff runs with: snabbdom's own, with trusted HTML ranges handled as units.
  static domApi = domApi;

  // The modules the diff runs with: attributes, the nonce on created elements, event listeners, a
  // created script's URL and code, and a trusted HTML range's content.
  static patchModules = patchModules;

  // The latest parses of trusted HTML, least recently used first, so that HTML a render checks and
  // then puts in the page is parsed once. The keys are made by #trustedHtmlParseKey().
  static trustedHtmlParseCache = new Map();

  // Parses the given trusted HTML the way innerHTML parses it on the given parent, with what the
  // server removes removed, and returns its nodes.
  //
  // The context is a fresh element of the parent's name and namespace in a document of its own (see
  // trustedHtmlParsingDocument). Of the parent's attributes only annotation-xml's encoding changes
  // how its content is parsed.
  //
  // WARNING: must match what Hologram.Template.HTMLNormalizer drops, or a range the server printed
  // wouldn't be the range the client builds from the same HTML.
  static parseTrustedHtml(html, parent) {
    return $.#cloneNodes($.#parsedTrustedHtmlForParent(html, parent));
  }

  // Returns the nodes parseTrustedHtml() returns for the given trusted HTML on the given parent,
  // without copying them: they're shared with the cache and must not be changed or put in a
  // document.
  static #parsedTrustedHtmlForParent(html, parent) {
    if (parent?.nodeType !== Node.ELEMENT_NODE) {
      return $.#parsedTrustedHtml(html, NAMESPACE_URIS.html, "div", false);
    }

    // An element the client created keeps the case an attribute's name is written in, while the
    // parser ignores it and takes the first of two attributes with one name.
    const encoding =
      parent.localName === "annotation-xml"
        ? Array.from(parent.attributes).find(
            (attribute) => attribute.name.toLowerCase() === "encoding",
          )
        : undefined;

    const htmlEncoding =
      encoding !== undefined &&
      ["application/xhtml+xml", "text/html"].includes(
        encoding.value.toLowerCase(),
      );

    return $.#parsedTrustedHtml(
      html,
      parent.namespaceURI,
      parent.localName,
      htmlEncoding,
    );
  }

  // Returns the nodes parseTrustedHtml() returns for the given trusted HTML on a parent described by
  // the given entry of a render's ancestors (see Nesting), without copying them: they're shared
  // with the cache and must not be changed or put in a document.
  static parsedTrustedHtmlForAncestor(html, ancestor) {
    return $.#parsedTrustedHtml(
      html,
      NAMESPACE_URIS[ancestor.namespace],
      ancestor.tag,
      ancestor.tag === "annotation-xml" && ancestor.context === "html",
    );
  }

  // Returns the vnode trusted HTML renders to: a range whose content is parsed from the HTML once
  // the range is in the DOM.
  static trustedHtmlVnode(html, module) {
    return h(TRUSTED_HTML_SEL, {
      hologramHtml: {html, module},
      hook: {insert: fillTrustedHtmlRange},
    });
  }

  // A script's URL as data.hologramScript carries it, from its src attribute in the vdom convention:
  // a valueless src is an empty URL, and a script without one has none.
  static scriptSrc(src) {
    if (src === undefined || src === false) {
      return null;
    }

    return src === true ? "" : src;
  }

  // Whether the element is one HTML gives a nonce attribute to.
  static isNoncedElement(tagName) {
    return NONCED_ELEMENTS.has(tagName);
  }

  // Numbers repeats of a key within one children list, in document order: the second occurrence
  // becomes "<key>:1", the third "<key>:2".
  //
  // A key names a place in a template, and one place can be rendered into the same list more than
  // once - a loop's body, or the same component placed twice. Keys have to be unique among
  // siblings, since the diff indexes them by key and a repeat makes it reach for a node it has
  // already consumed.
  //
  // Every kind of key is numbered by the same rule, since every kind can repeat: the key an
  // element carries for its place, and the href or src a resource is named by. A number another
  // sibling's key already holds is skipped, so the numbered keys stay unique too.
  //
  // Only the vnode key is renumbered, never anything in the markup, so server-rendered and
  // client-rendered pages stay byte-identical. The server never numbers: the client does it on
  // both of its render paths, its own render and the tree a navigation brings, which build the
  // same children lists, so both arrive at the same keys.
  //
  // A repeat among keys the items of one loop gave by their identity - their :id, a $key or a cid -
  // means two items claim to be the same one, so the diff falls back to their positions. That is
  // logged, once per key: the client's own render stamps such an element with the key scope of its
  // item (data.hologramKeyScope), which knows the loop it came from. A key repeated across two
  // scopes of one loop is two items. One repeated within a scope is the same component placed
  // twice in one item, and one repeated across two loops is the same loop rendered twice, the
  // repeats numbered in document order either way. A server tree carries no scopes, and the
  // client's own render of the same page follows it at once.
  static dedupeKeys(children) {
    // Nothing can repeat on its own, and a children list of one is the common case.
    if (children.length < 2) {
      return children;
    }

    const counts = new Map();
    let scopes = null;
    let takenKeys = null;

    for (const child of children) {
      if (!child?.key) {
        continue;
      }

      const key = child.key;
      const scope = child.data.hologramKeyScope;

      if (scope) {
        scopes ??= new Map();

        const firstScope = scopes.get(key);

        if (firstScope === undefined) {
          scopes.set(key, scope);
        } else if (firstScope !== scope && firstScope.loop === scope.loop) {
          $.#warnDuplicateKey(key);
        }
      }

      let count = counts.get(key) ?? 0;

      if (count > 0) {
        takenKeys ??= new Set(children.map((sibling) => sibling?.key));

        while (takenKeys.has(`${key}:${count}`)) {
          count += 1;
        }

        const dedupedKey = `${key}:${count}`;

        takenKeys.add(dedupedKey);
        child.key = dedupedKey;
        child.data.key = dedupedKey;
      }

      counts.set(key, count + 1);
    }

    return children;
  }

  // Turns a complete children list into the form the diff works on: repeated keys numbered.
  //
  // This runs on the children of one element, never on a part of them: the keys a repeat gets
  // depend on what else the list holds, so numbering a loop's body on its own would give every
  // iteration the same keys, a block occurring once in the body however many times the body is
  // rendered.
  static finalizeChildren(children) {
    return $.dedupeKeys(children);
  }

  // Builds the old side of the boot patch: the rendered vdom mirrored onto the live DOM, sel and
  // key copied from the rendered side and elm taken from the page, so the first patch adopts the
  // server-rendered nodes instead of recreating them. The patch then does the rest through its
  // ordinary machinery - attributes are re-set idempotently, event listeners attach, and the
  // rendered side's stylesheet and script keys compare equal by construction, so neither is
  // re-fetched or re-executed.
  //
  // Nodes the render has no counterpart for are mirrored as they really are, children and
  // resource keys included, so the patch aligns and repairs that region on its own terms through
  // the same create, move and remove paths every later patch runs. Repair is not implemented
  // here.
  //
  // Directly inside <head> and <body> an element is Hologram's only when a rendered element claims
  // it: one that matches it exactly, or when something changed a tag of Hologram's, the one the
  // pairing gives it (see #claimChildNodes). Other tools put their own tags there - a dev
  // toolbar's <meta> or <script>, a browser extension's <div> - so the elements nothing claims are
  // left out of the mirror, and the patch, which only touches nodes the old side holds, leaves
  // them alone. That needs the render to be of the state the document was served with: the pairing
  // is for the few tags something changed, and a render of other state would differ from the page
  // in more of them, so they could pair with other tools' tags. Other tools put attributes on
  // <html>, <head> and <body> too, so on those the mirror reads only the names the render has (see
  // #mirroredAttrs).
  static mirror(renderedVnode, domNode) {
    return $.#correspondsTo(renderedVnode, domNode)
      ? $.#mirrorNode(renderedVnode, domNode)
      : $.#vnodeOfDomNode(domNode);
  }

  // Covered in feature tests
  static patchVirtualDocument(oldVirtualDocument, newVirtualDocument) {
    const newRootVNode = {
      // Keep the same selector (tag name, id, classes)
      sel: oldVirtualDocument.sel,
      // Update only the attributes
      data: {attrs: newVirtualDocument.data.attrs || {}},
      // Keep the same children
      children: oldVirtualDocument.children,
    };

    // Patch only the root vnode attributes
    const patchedVirtualDocument = patch(oldVirtualDocument, newRootVNode);

    // Then patch head and body separately to preserve JavaScript/CSS handling

    const oldHead = oldVirtualDocument.children.find($.#isHeadVnode);

    const newHead = newVirtualDocument.children.find($.#isHeadVnode);

    const oldBody = oldVirtualDocument.children.find($.#isBodyVnode);

    const newBody = newVirtualDocument.children.find($.#isBodyVnode);

    patchedVirtualDocument.children = oldVirtualDocument.children.map(
      (child) => {
        if ($.#isHeadVnode(child)) {
          return patch(oldHead, newHead);
        } else if ($.#isBodyVnode(child)) {
          return patch(oldBody, newBody);
        } else {
          return child;
        }
      },
    );

    return patchedVirtualDocument;
  }

  // Removes from parsed trusted HTML what the server removes, inside template contents too, then
  // merges the text a removed node separated, as the server's serialized output does. A template's
  // shadowroot* attributes go too: the browser's parser would attach a shadow root to the parent
  // of one it reads on a page, which innerHTML never does.
  static #dropFromTrustedHtml(root) {
    for (const element of root.querySelectorAll(
      TRUSTED_HTML_DROPPED_ELEMENTS,
    )) {
      element.remove();
    }

    const walker = document.createTreeWalker(root, NodeFilter.SHOW_COMMENT);
    const markers = [];

    while (walker.nextNode()) {
      const data = walker.currentNode.data;

      if (
        data === TRUSTED_HTML_RANGE_START ||
        data === TRUSTED_HTML_RANGE_END
      ) {
        markers.push(walker.currentNode);
      }
    }

    for (const marker of markers) {
      marker.remove();
    }

    for (const template of root.querySelectorAll("template")) {
      if ($.#isHtmlTemplate(template)) {
        for (const name of template.getAttributeNames()) {
          if (name.startsWith("shadowroot")) {
            template.removeAttribute(name);
          }
        }

        $.#dropFromTrustedHtml(template.content);
      }
    }

    root.normalize();
  }

  static #cloneNodes(nodes) {
    return nodes.map((node) => node.cloneNode(true));
  }

  // The parsed nodes of the given trusted HTML on a parent of the given namespace and name, taken
  // from trustedHtmlParseCache when it has them. The parent's encoding counts only for an
  // annotation-xml, whose content is HTML when its encoding is an HTML one.
  static #parsedTrustedHtml(html, namespaceUri, localName, htmlEncoding) {
    const key = `${namespaceUri} ${localName} ${htmlEncoding}\n${html}`;
    const cache = $.trustedHtmlParseCache;
    let nodes = cache.get(key);

    if (nodes === undefined) {
      nodes = $.#parseTrustedHtmlUncached(
        html,
        namespaceUri,
        localName,
        htmlEncoding,
      );

      if (cache.size >= TRUSTED_HTML_PARSE_CACHE_SIZE) {
        cache.delete(cache.keys().next().value);
      }
    } else {
      cache.delete(key);
    }

    cache.set(key, nodes);

    return nodes;
  }

  static #parseTrustedHtmlUncached(
    html,
    namespaceUri,
    localName,
    htmlEncoding,
  ) {
    trustedHtmlParsingDocument ??=
      document.implementation.createHTMLDocument("");

    const context = trustedHtmlParsingDocument.createElementNS(
      namespaceUri,
      localName,
    );

    if (localName === "annotation-xml" && htmlEncoding) {
      context.setAttribute("encoding", "text/html");
    }

    context.innerHTML = TrustedTypes.html(html);

    const root = $.#isHtmlTemplate(context) ? context.content : context;
    $.#dropFromTrustedHtml(root);

    return Array.from(root.childNodes);
  }

  // An element's attributes in the vdom convention: a valueless attribute reads as true.
  static #domNodeAttrs(domNode) {
    const attrs = {};

    for (const attr of domNode.attributes) {
      // The rendered side carries no nonce attribute: the server stamps it at print time and the
      // diff sets the property on creation. Mirroring it would have the boot patch remove it, and
      // removing the attribute resets the element's nonce.
      if (attr.name === "nonce") {
        continue;
      }

      attrs[attr.name] = attr.value === "" ? true : attr.value;
    }

    return attrs;
  }

  // Whether the element is an HTML template element, whose content is a fragment of its own rather
  // than its children. An SVG or MathML element named template is an ordinary element.
  static #isHtmlTemplate(element) {
    return (
      element.localName === "template" &&
      element.namespaceURI === NAMESPACE_URIS.html
    );
  }

  // We're checking html element children,
  // so the nodes are either: head element, body element or text (whitespace) nodes
  static #isBodyVnode(vnode) {
    return vnode.sel?.[0] === "b";
  }

  // We're checking html element children,
  // so the nodes are either: head element, body element or text (whitespace) nodes
  static #isHeadVnode(vnode) {
    return vnode.sel?.[0] === "h";
  }

  // Mirrors a rendered children list against a span of DOM nodes, advancing the shared cursor as
  // nodes are consumed.
  //
  // Leftover DOM nodes are NOT consumed here: only the element owning the list knows the span is
  // exhausted, so #mirrorNode appends them after this returns.
  //
  // Claims, when given, are the DOM elements the rendered elements claimed (see
  // #claimChildNodes): an element then takes only its own claim.
  static #mirrorChildren(renderedChildren, domNodes, cursor, claims = null) {
    const mirroredChildren = [];

    for (const renderedChild of renderedChildren) {
      // The render is not always a prefix-by-prefix match for the page: something other than
      // Hologram may have changed it before the first render. So an element takes the first DOM
      // node it can correspond to rather than only the one at the cursor, and the nodes passed
      // over are mirrored as they are, for the patch to match or remove.
      const domIndex =
        claims !== null && $.#isElementVnode(renderedChild)
          ? $.#claimedIndex(renderedChild, domNodes, cursor, claims)
          : $.#correspondingIndex(renderedChild, domNodes, cursor);

      if (domIndex === -1) {
        // Nothing left this child could be: the patch creates it.
        continue;
      }

      while (cursor.index < domIndex) {
        mirroredChildren.push($.#vnodeOfDomNode(domNodes[cursor.index]));
        cursor.index += 1;
      }

      if (renderedChild.sel === TRUSTED_HTML_SEL) {
        const endIndex = $.#trustedHtmlRangeEndIndex(
          renderedChild,
          domNodes,
          domIndex,
        );

        mirroredChildren.push(
          $.#mirrorTrustedHtmlRange(
            renderedChild,
            domNodes,
            domIndex,
            endIndex,
          ),
        );

        cursor.index = endIndex + 1;
        continue;
      }

      mirroredChildren.push($.#mirrorNode(renderedChild, domNodes[domIndex]));
      cursor.index = domIndex + 1;
    }

    return mirroredChildren;
  }

  // The old-side vnode for one rendered vnode paired with the DOM node it corresponds to.
  static #mirrorNode(renderedVnode, domNode) {
    // Text is adopted whatever it says: the patch rewrites text in place, which keeps the node,
    // so differing content is not a reason to rebuild.
    if (renderedVnode.sel === undefined) {
      return rawVnode(
        undefined,
        undefined,
        undefined,
        domNode.textContent,
        domNode,
      );
    }

    if (renderedVnode.sel === "!") {
      const data = renderedVnode.key ? {key: renderedVnode.key} : {};

      return rawVnode("!", data, undefined, domNode.textContent, domNode);
    }

    // Attributes are read from the DOM, not copied from the rendered side, so the patch sees what
    // is really there: stale attributes are removed, missing ones added.
    const data = {attrs: $.#mirroredAttrs(renderedVnode, domNode)};

    if (renderedVnode.key) {
      data.key = renderedVnode.key;
    }

    if (domNode.localName === "script") {
      return $.#scriptVnodeOfDomNode(renderedVnode.sel, data, domNode);
    }

    const renderedChildren = renderedVnode.children ?? [];

    const {claims, domNodes} =
      domNode.localName === "head" || domNode.localName === "body"
        ? $.#claimChildNodes(renderedChildren, domNode)
        : {claims: null, domNodes: domNode.childNodes};

    const cursor = {index: 0};

    const mirroredChildren = $.#mirrorChildren(
      renderedChildren,
      domNodes,
      cursor,
      claims,
    );

    // DOM nodes past the rendered children - third-party insertions or divergence - are mirrored
    // as themselves, so the patch removes them. In <head> and <body> the elements no rendered
    // element claimed aren't among them, so they stay.
    while (cursor.index < domNodes.length) {
      mirroredChildren.push($.#vnodeOfDomNode(domNodes[cursor.index]));
      cursor.index += 1;
    }

    return rawVnode(
      renderedVnode.sel,
      data,
      mirroredChildren,
      undefined,
      domNode,
    );
  }

  // The old-side vnode of a server-rendered trusted HTML range, adopted with the nodes the page holds
  // between its comments, so the patch, seeing the same HTML on both sides, leaves them alone.
  //
  // A range the browser's parser emptied raises, as a split one does. Content that doesn't match
  // what the client parses from the same HTML is kept as it is, with a warning: the browser's parser may have changed it, since it isn't valid where it's placed, but
  // so may a browser extension, which Hologram leaves alone. The range is rewritten the next time
  // its HTML changes.
  static #mirrorTrustedHtmlRange(
    renderedVnode,
    domNodes,
    startIndex,
    endIndex,
  ) {
    const start = domNodes[startIndex];
    const end = domNodes[endIndex];
    const content = Array.from(domNodes).slice(startIndex + 1, endIndex);
    const {html, module} = renderedVnode.data.hologramHtml;

    // The nodes are only compared, so the cached ones are read without copying them.
    const parsedNodes = $.#parsedTrustedHtmlForParent(html, start.parentNode);

    // An empty range for HTML that isn't empty is the browser's parser moving all of it out, as it
    // moves what a table can't hold before the table. Nothing else empties a range: an extension
    // or a translation changes content, but doesn't take all of it away.
    if (content.length === 0 && parsedNodes.length > 0) {
      throw $.#trustedHtmlMovedError(module);
    }

    if (
      parsedNodes.length !== content.length ||
      parsedNodes.some((node, index) => !node.isEqualNode(content[index]))
    ) {
      console.warn(
        `Hologram: the page's nodes for trusted HTML${$.#renderedIn(module)} differ from what its HTML parses to, so they're kept as they are until the HTML changes. The browser's HTML parser may have changed them because the HTML isn't valid where it's placed, or something like a browser extension changed the page - see ${TRUSTED_HTML_DOCS_URL}`,
      );
    }

    start.hologramRangeEnd = end;

    return rawVnode(
      TRUSTED_HTML_SEL,
      {hologramHtml: renderedVnode.data.hologramHtml},
      undefined,
      undefined,
      start,
    );
  }

  // The attributes the mirror gives an adopted element, read from the DOM.
  //
  // On <html>, <head> and <body> only the names the render has are read. Other tools put their
  // own attributes there - a browser extension's data attribute on the body, a dark mode script's
  // class on the html element - and the patch only touches names the old or the new side holds,
  // so leaving them out of the mirror keeps them through the boot patch and every later one. The
  // values still come from the DOM, so the patch corrects a rendered attribute's value.
  static #mirroredAttrs(renderedVnode, domNode) {
    const domAttrs = $.#domNodeAttrs(domNode);

    if (!SHARED_ELEMENT_NAMES.has(domNode.localName)) {
      return domAttrs;
    }

    const renderedAttrs = renderedVnode.data?.attrs ?? {};
    const attrs = {};

    for (const name of Object.keys(renderedAttrs)) {
      if (Object.hasOwn(domAttrs, name)) {
        attrs[name] = domAttrs[name];
      }
    }

    return attrs;
  }

  // Whether a rendered vnode can stand for a DOM node, which is what makes adopting it safe.
  //
  // A resource key names what the element loads, and is the one thing a tag match is not enough
  // for: adopting a script element for a different src would leave the old code running, since a
  // script that has already executed does not run again when its src changes. It is compared the
  // way the DOM element reads (see #renderedResourceKey), so a repeated script or one whose code
  // holds carriage returns pairs too. The key an element carries for its place, which the DOM
  // never held, does not constrain the pairing - it is identity rather than content.
  //
  // Case is dropped on both sides. An HTML tag name has no case - the DOM reads it back uppercase
  // whatever the markup wrote - while an SVG or MathML one keeps the case the spec gives it, and
  // the parser corrects the markup's spelling to that. So the two sides can disagree on case
  // alone, and case is the only thing being ignored: no two elements differ by it.
  static #correspondsTo(renderedVnode, domNode) {
    // A range is found by the comment it starts with. Content can't carry one, since both sides
    // remove comments with a range marker's text from it, so the comment is always a range's start,
    // and an element-like look ahead for it is safe - though not always this range's start, when
    // something outside Hologram removed the comment this one starts with.
    if (renderedVnode.sel === TRUSTED_HTML_SEL) {
      return (
        domNode.nodeType === Node.COMMENT_NODE &&
        domNode.data === TRUSTED_HTML_RANGE_START
      );
    }

    if (renderedVnode.sel === undefined) {
      return (
        !Array.isArray(renderedVnode.children) &&
        domNode.nodeType === Node.TEXT_NODE
      );
    }

    if (renderedVnode.sel === "!") {
      return domNode.nodeType === Node.COMMENT_NODE;
    }

    if (
      domNode.nodeType !== Node.ELEMENT_NODE ||
      domNode.tagName.toLowerCase() !== renderedVnode.sel.toLowerCase()
    ) {
      return false;
    }

    return $.#isResourceKey(renderedVnode.key)
      ? $.#resourceKey(domNode, $.#domNodeAttrs(domNode)) ===
          $.#renderedResourceKey(renderedVnode)
      : true;
  }

  // Tells Hologram's direct children of <head> or <body> from the ones other tools put there, by
  // pairing the rendered children with the DOM's in order.
  //
  // Trusted HTML ranges split both lists into segments - the k-th rendered range takes the k-th
  // range the page holds - and each segment is paired on its own, so no claim crosses a range (see
  // #segmentClaims). An element inside a range is never claimed, so a rendered element can't take
  // a range's content.
  //
  // Returns the claims, a map from rendered element to DOM element, and the DOM nodes the mirror
  // runs on: every text node and comment, since nothing tells another tool's apart from
  // Hologram's, every claimed element, and every node inside a trusted HTML range, since a range's
  // content is HTML Hologram printed, whatever it holds.
  static #claimChildNodes(renderedChildren, domNode) {
    const domChildren = Array.from(domNode.childNodes);
    const rangeSpans = $.#trustedHtmlRangeSpans(domChildren);
    const inRangeIndexes = new Set();

    for (const {startIndex, endIndex} of rangeSpans) {
      for (let index = startIndex; index <= endIndex; index += 1) {
        inRangeIndexes.add(index);
      }
    }

    const segments = [{renderedElements: [], domElements: []}];

    for (const renderedChild of renderedChildren) {
      if (renderedChild.sel === TRUSTED_HTML_SEL) {
        // A rendered range the page holds no range for starts no segment, since it takes none of
        // the page's nodes.
        if (segments.length <= rangeSpans.length) {
          segments.push({renderedElements: [], domElements: []});
        }
      } else if ($.#isElementVnode(renderedChild)) {
        segments.at(-1).renderedElements.push(renderedChild);
      }
    }

    // A range the page holds past the rendered ones ends no segment: its content is never claimed,
    // and the elements after it go with the last segment.
    let segmentIndex = 0;

    for (let index = 0; index < domChildren.length; index += 1) {
      while (
        segmentIndex < segments.length - 1 &&
        rangeSpans[segmentIndex].endIndex < index
      ) {
        segmentIndex += 1;
      }

      const node = domChildren[index];

      if (node.nodeType === Node.ELEMENT_NODE && !inRangeIndexes.has(index)) {
        segments[segmentIndex].domElements.push(node);
      }
    }

    const claims = new Map();

    for (const {renderedElements, domElements} of segments) {
      for (const [renderedVnode, domElement] of $.#segmentClaims(
        renderedElements,
        domElements,
      )) {
        claims.set(renderedVnode, domElement);
      }
    }

    const claimedNodes = new Set(claims.values());

    const domNodes = domChildren.filter(
      (node, index) =>
        node.nodeType !== Node.ELEMENT_NODE ||
        claimedNodes.has(node) ||
        inRangeIndexes.has(index),
    );

    return {claims, domNodes};
  }

  // The index of the DOM node the rendered element claimed, or -1 when it claimed none or the
  // cursor is already past it.
  static #claimedIndex(renderedVnode, domNodes, cursor, claims) {
    const claim = claims.get(renderedVnode);
    const index = claim === undefined ? -1 : domNodes.indexOf(claim);

    return index < cursor.index ? -1 : index;
  }

  // An element's attributes as an exact match compares them, by name and value:
  //
  // - no nonce, which the browser hides and the renderer drops
  // - no value or checked on a controlled form input, which the rendered side carries outside its
  //   attributes
  // - no src on a script, which the rendered side carries in data.hologramScript
  // - a valueless attribute and an empty one alike, and false as no attribute, as the patch sets
  //   them
  // - carriage returns turned into line feeds, as the browser's parser turns them, while the
  //   server prints them as they are
  static #comparableAttrs(attrs, renderedVnode) {
    const data = renderedVnode.data ?? {};
    const comparableAttrs = new Map();

    for (const [name, value] of Object.entries(attrs)) {
      if (
        value === false ||
        name === "nonce" ||
        (name === "value" && data.hologramFormInputValue !== undefined) ||
        (name === "checked" && data.hologramFormInputChecked !== undefined) ||
        (name === "src" && data.hologramScript !== undefined)
      ) {
        continue;
      }

      comparableAttrs.set(
        name,
        value === true || value === "" ? true : $.#withLineFeeds(String(value)),
      );
    }

    return comparableAttrs;
  }

  // The index of the first DOM node from the cursor on that the rendered vnode can stand for, or
  // -1 when there is none left.
  //
  // Only an element looks past the cursor. An element names what it is, so the nodes it steps over
  // are ones the render genuinely does not have. Text and comments name nothing - any text node
  // stands for any other - so one that looked ahead would claim a node further along and orphan
  // every element in between, which the patch would then rebuild.
  //
  // The root is where that is guaranteed rather than incidental: the parser puts the whitespace
  // between </head> and <body> inside <html>, so the rendered text that precedes <head> finds its
  // counterpart only after it, and a scanning text vnode would pass over the entire head.
  static #correspondingIndex(renderedVnode, domNodes, cursor) {
    if (renderedVnode.sel === undefined || renderedVnode.sel === "!") {
      return cursor.index < domNodes.length &&
        $.#correspondsTo(renderedVnode, domNodes[cursor.index])
        ? cursor.index
        : -1;
    }

    for (let index = cursor.index; index < domNodes.length; index += 1) {
      if ($.#correspondsTo(renderedVnode, domNodes[index])) {
        return index;
      }
    }

    return -1;
  }

  // Whether the rendered vnode is an element: not text, a comment or a trusted HTML range.
  static #isElementVnode(vnode) {
    return (
      vnode.sel !== undefined &&
      vnode.sel !== "!" &&
      vnode.sel !== TRUSTED_HTML_SEL
    );
  }

  // Whether the DOM node is the element the rendered vnode would print, which is what makes it
  // Hologram's directly inside <head> or <body> (see #claimChildNodes): it can stand for it, and
  // they have no differences (see #pairScore).
  static #matchesExactly(renderedVnode, domNode) {
    return $.#pairScore(renderedVnode, domNode)?.differences === 0;
  }

  static #isResourceKey(key) {
    return (
      typeof key === "string" &&
      (key.startsWith("__hologramLink__:") ||
        key.startsWith("__hologramScript__:"))
    );
  }

  // Pairs rendered elements with DOM elements in order, with as many exact matches as it can, then
  // as many pairs, then the fewest differences, then the most shared attributes (see #pairScore).
  // Among pairings that score the same, a rendered element takes the earliest DOM element it can.
  // Returns [vnode, domElement] pairs.
  //
  // So a tag of Hologram's whose attributes changed before the first render - by a browser
  // extension, or a <details> the user toggled - is still told apart from another tool's tag of
  // the same type next to it, and the patch fixes it in place rather than adding a second copy.
  // An exact match is never given up to pair one more tag. When no exact match is at stake, a tag
  // of Hologram's missing from the page can take another tool's tag of the same type in its place,
  // since nothing tells that apart from a tag of Hologram's whose attributes all changed.
  static #pairElements(renderedElements, domElements) {
    const domCount = domElements.length;
    const empty = {exactPairs: 0, pairs: 0, differences: 0, shared: 0};

    const scores = renderedElements.map((renderedVnode) =>
      domElements.map((domElement) => $.#pairScore(renderedVnode, domElement)),
    );

    // best[i][j] is the best pairing of the rendered elements from i on with the DOM elements from
    // j on.
    const best = Array.from({length: renderedElements.length + 1}, () =>
      new Array(domCount + 1).fill(empty),
    );

    const pairedScore = (renderedIndex, domIndex) => {
      const score = scores[renderedIndex][domIndex];

      if (score === null) {
        return null;
      }

      const rest = best[renderedIndex + 1][domIndex + 1];

      return {
        exactPairs: rest.exactPairs + (score.differences === 0 ? 1 : 0),
        pairs: rest.pairs + 1,
        differences: rest.differences + score.differences,
        shared: rest.shared + score.shared,
      };
    };

    const compare = (left, right) =>
      left.exactPairs - right.exactPairs ||
      left.pairs - right.pairs ||
      right.differences - left.differences ||
      left.shared - right.shared;

    for (let i = renderedElements.length - 1; i >= 0; i -= 1) {
      for (let j = domCount - 1; j >= 0; j -= 1) {
        const skipped =
          compare(best[i][j + 1], best[i + 1][j]) >= 0
            ? best[i][j + 1]
            : best[i + 1][j];

        const paired = pairedScore(i, j);

        best[i][j] =
          paired !== null && compare(paired, skipped) >= 0 ? paired : skipped;
      }
    }

    const pairs = [];
    let i = 0;
    let j = 0;

    while (i < renderedElements.length && j < domCount) {
      const paired = pairedScore(i, j);

      if (paired !== null && compare(paired, best[i][j]) === 0) {
        pairs.push([renderedElements[i], domElements[j]]);
        i += 1;
        j += 1;
      } else if (compare(best[i][j + 1], best[i][j]) === 0) {
        j += 1;
      } else {
        i += 1;
      }
    }

    return pairs;
  }

  // How well a rendered element and a DOM element pair, or null when the rendered element can't
  // stand for the DOM one (see #correspondsTo).
  //
  // The differences are the attribute names one side lacks or whose values differ (see
  // #comparableAttrs), plus one for a <style> whose text differs and one for a script without a
  // resource key whose URL or code differs. The shared attributes are the names with equal values.
  //
  // A link or script with a resource key has no differences: it pairs by what it loads alone (see
  // #renderedResourceKey). It can change its own attributes before the first render, like a
  // stylesheet loaded with media="print" switching itself on, and taking it for another tool's
  // would have the patch load or run it again.
  static #pairScore(renderedVnode, domNode) {
    if (!$.#correspondsTo(renderedVnode, domNode)) {
      return null;
    }

    const domAttrs = $.#domNodeAttrs(domNode);

    const renderedComparableAttrs = $.#comparableAttrs(
      renderedVnode.data?.attrs ?? {},
      renderedVnode,
    );

    const domComparableAttrs = $.#comparableAttrs(domAttrs, renderedVnode);
    let differences = 0;
    let shared = 0;

    for (const [name, value] of renderedComparableAttrs) {
      if (domComparableAttrs.get(name) === value) {
        shared += 1;
      } else {
        differences += 1;
      }
    }

    for (const name of domComparableAttrs.keys()) {
      if (!renderedComparableAttrs.has(name)) {
        differences += 1;
      }
    }

    if ($.#isResourceKey(renderedVnode.key)) {
      return {differences: 0, shared};
    }

    const script = renderedVnode.data?.hologramScript;

    if (
      script !== undefined &&
      ($.scriptSrc(domAttrs.src) !== script.src ||
        domNode.textContent !== (script.code ?? ""))
    ) {
      differences += 1;
    }

    if (
      domNode.localName === "style" &&
      $.#withLineFeeds($.#renderedText(renderedVnode)) !== domNode.textContent
    ) {
      differences += 1;
    }

    return {differences, shared};
  }

  // The part of a trusted HTML error or warning naming the module whose template rendered it.
  static #renderedIn(module) {
    return module === null ? "" : ` rendered in ${module}`;
  }

  // The resource key of a rendered link or script as #resourceKey() reads it off the DOM element:
  // without the number Vdom.dedupeKeys gives a repeat of it, and with carriage returns turned into
  // line feeds, as the browser's HTML parser turns them in the URL and the code the server prints.
  static #renderedResourceKey(renderedVnode) {
    const script = renderedVnode.data.hologramScript;

    return script === undefined
      ? `__hologramLink__:${$.#withLineFeeds(renderedVnode.data.attrs.href)}`
      : `__hologramScript__:${$.#withLineFeeds(script.src || script.code)}`;
  }

  // The text of a rendered element's children, as textContent reads it off the DOM element.
  static #renderedText(renderedVnode) {
    if (renderedVnode.children === undefined) {
      return renderedVnode.text ?? "";
    }

    return renderedVnode.children
      .map((child) => {
        if (typeof child === "string") {
          return child;
        }

        return child.sel === "!" ? "" : $.#renderedText(child);
      })
      .join("");
  }

  // The key a link or script element carries by what it loads, or null for anything else. Mirrors
  // what the renderer derives for the same element, so the two sides compare equal.
  static #resourceKey(domNode, attrs) {
    const tagName = domNode.localName;

    if (tagName === "link" && typeof attrs.href === "string") {
      return `__hologramLink__:${attrs.href}`;
    }

    if (tagName === "script" && typeof attrs.src === "string" && attrs.src) {
      return `__hologramScript__:${attrs.src}`;
    }

    if (tagName === "script" && domNode.textContent) {
      // Make sure the script is executed if the code changes.
      return `__hologramScript__:${domNode.textContent}`;
    }

    return null;
  }

  // The old-side vnode of a script element in the shape the renderer gives one: its URL and code in
  // data.hologramScript, out of its attributes and children, so the patch leaves the script the
  // server sent as it is rather than removing its src and its text.
  static #scriptVnodeOfDomNode(sel, data, domNode) {
    const {src, ...otherAttrs} = data.attrs;

    data.attrs = otherAttrs;

    data.hologramScript = {
      code: domNode.textContent === "" ? null : domNode.textContent,
      src: $.scriptSrc(src),
    };

    return rawVnode(sel, data, [], undefined, domNode);
  }

  // The claims of the rendered elements between two trusted HTML ranges among the DOM elements
  // between the same two ranges, as [vnode, domElement] pairs.
  //
  // Each rendered element claims the first DOM element after the previous claim that it matches
  // exactly (see #matchesExactly). When one finds none - something changed a tag of Hologram's
  // before the first render, or the render has a tag the page doesn't - the elements are paired
  // instead (see #pairElements). The elements at either end that match the DOM element at the same
  // place from that end are kept as they are, so the pairing runs on the part that differs.
  static #segmentClaims(renderedElements, domElements) {
    const claims = [];
    let searchIndex = 0;

    for (const renderedVnode of renderedElements) {
      const index = domElements.findIndex(
        (domElement, domIndex) =>
          domIndex >= searchIndex &&
          $.#matchesExactly(renderedVnode, domElement),
      );

      if (index === -1) {
        break;
      }

      claims.push([renderedVnode, domElements[index]]);
      searchIndex = index + 1;
    }

    if (claims.length === renderedElements.length) {
      return claims;
    }

    const renderedCount = renderedElements.length;
    const domCount = domElements.length;
    const sameCount = Math.min(renderedCount, domCount);
    let leadCount = 0;
    let trailCount = 0;

    while (
      leadCount < sameCount &&
      $.#matchesExactly(renderedElements[leadCount], domElements[leadCount])
    ) {
      leadCount += 1;
    }

    while (
      trailCount < sameCount - leadCount &&
      $.#matchesExactly(
        renderedElements[renderedCount - 1 - trailCount],
        domElements[domCount - 1 - trailCount],
      )
    ) {
      trailCount += 1;
    }

    const leadPairs = renderedElements
      .slice(0, leadCount)
      .map((renderedVnode, index) => [renderedVnode, domElements[index]]);

    const middlePairs = $.#pairElements(
      renderedElements.slice(leadCount, renderedCount - trailCount),
      domElements.slice(leadCount, domCount - trailCount),
    );

    const trailPairs = renderedElements
      .slice(renderedCount - trailCount)
      .map((renderedVnode, index) => [
        renderedVnode,
        domElements[domCount - trailCount + index],
      ]);

    return [...leadPairs, ...middlePairs, ...trailPairs];
  }

  // The index of the comment the range starting at the given index ends with, among the same
  // siblings. The browser's parser puts it elsewhere when the content isn't valid where it's placed
  // - a <div> inside a <p> closes the <p>, taking the rest of the range after it - and then the
  // range can't be told apart from the page around it, so this raises.
  static #trustedHtmlRangeEndIndex(renderedVnode, domNodes, startIndex) {
    for (let index = startIndex + 1; index < domNodes.length; index += 1) {
      const node = domNodes[index];

      if (node.nodeType !== Node.COMMENT_NODE) {
        continue;
      }

      if (node.data === TRUSTED_HTML_RANGE_END) {
        return index;
      }

      // The next range starting first means this one's end is elsewhere.
      if (node.data === TRUSTED_HTML_RANGE_START) {
        break;
      }
    }

    throw $.#trustedHtmlMovedError(renderedVnode.data.hologramHtml.module);
  }

  // The spans of the trusted HTML ranges among the given sibling nodes, each from its start
  // comment to its end comment. A start comment whose end comes only after the next range starts,
  // or never, begins no span: mirroring raises on it when the render has a range there.
  static #trustedHtmlRangeSpans(domNodes) {
    const spans = [];
    let startIndex = null;

    for (let index = 0; index < domNodes.length; index += 1) {
      const node = domNodes[index];

      if (node.nodeType !== Node.COMMENT_NODE) {
        continue;
      }

      if (node.data === TRUSTED_HTML_RANGE_START) {
        startIndex = index;
      } else if (node.data === TRUSTED_HTML_RANGE_END && startIndex !== null) {
        spans.push({startIndex, endIndex: index});
        startIndex = null;
      }
    }

    return spans;
  }

  static #trustedHtmlMovedError(module) {
    return new HologramRuntimeError(
      `trusted HTML${$.#renderedIn(module)} was moved by the browser's HTML parser, because it isn't valid HTML where it's placed, like a <div> inside a <p> - see ${TRUSTED_HTML_DOCS_URL}`,
    );
  }

  // A vnode standing for a DOM node on its own terms: its own tag, attributes, children and
  // resource key, with the live node attached. Used wherever the rendered side has no counterpart,
  // so the patch decides what happens to it - matching it by tag or key and keeping it, or
  // removing it. It has to describe the node truthfully, children included: a vnode that claims
  // to be empty makes the patch append content the node already has.
  //
  // The tag is named the way its namespace spells it - localName is lowercase for HTML, whose tag
  // names have no case, and verbatim for SVG and MathML, whose do. Lowercasing everything would
  // name an element that does not exist.
  static #vnodeOfDomNode(domNode) {
    if (domNode.nodeType === Node.TEXT_NODE) {
      return rawVnode(
        undefined,
        undefined,
        undefined,
        domNode.textContent,
        domNode,
      );
    }

    if (domNode.nodeType === Node.COMMENT_NODE) {
      return rawVnode("!", {}, undefined, domNode.textContent, domNode);
    }

    const attrs = $.#domNodeAttrs(domNode);
    const data = {attrs: attrs};
    const key = $.#resourceKey(domNode, attrs);

    if (key) {
      data.key = key;
    }

    if (domNode.localName === "script") {
      return $.#scriptVnodeOfDomNode(domNode.localName, data, domNode);
    }

    const children = $.finalizeChildren(
      Array.from(domNode.childNodes).map((childNode) =>
        $.#vnodeOfDomNode(childNode),
      ),
    );

    return rawVnode(domNode.localName, data, children, undefined, domNode);
  }

  // The string with each carriage return, alone or before a line feed, turned into a line feed, as
  // the browser's HTML parser turns them.
  static #withLineFeeds(string) {
    return string.replace(/\r\n?/g, "\n");
  }

  static #warnDuplicateKey(key) {
    if (warnedDuplicateKeys.has(key)) {
      return;
    }

    warnedDuplicateKeys.add(key);

    console.warn(
      `Hologram: sibling elements share the key "${key}", so they're matched by position. Give each loop item a unique :id or $key.`,
    );
  }
}

const $ = Vdom;
