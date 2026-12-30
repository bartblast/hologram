/* eslint-disable hologram/no-term-field-access -- Snabbdom vnodes, DOM nodes and attributes, and iterator results, not terms */
"use strict";

import App from "./app.mjs";
import Dom from "./dom.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import TrustedTypes from "./trusted_types.mjs";

// Imported file by file, since build/index.js brings in modules/style.js, which reads window when it
// loads, and a web worker has none.
import {h} from "./vendor/snabbdom/build/h.js";
import {htmlDomApi} from "./vendor/snabbdom/build/htmldomapi.js";
import {init} from "./vendor/snabbdom/build/init.js";
import {vnode as rawVnode} from "./vendor/snabbdom/build/vnode.js";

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

// The namespace URIs of the attributes set with a namespace.
const XLINK_NAMESPACE_URI = "http://www.w3.org/1999/xlink";
const XML_NAMESPACE_URI = "http://www.w3.org/XML/1998/namespace";
const XMLNS_NAMESPACE_URI = "http://www.w3.org/2000/xmlns/";

// How many parses of trusted HTML Vdom.trustedHtmlParseCache keeps.
const TRUSTED_HTML_PARSE_CACHE_SIZE = 32;

// A trusted HTML vnode stands for a range of nodes rather than one: its elm is the comment the
// range starts with, which knows the comment it ends with, and the content sits between the two.
// The diff makes every change to the DOM through this API, so moving, inserting and removing the
// start comment do the same to the whole range, and the next sibling of a range is the node after
// its end. Snabbdom's own fragments can't stand in for this: a DocumentFragment is empty once it
// has been inserted, so moving one moves nothing.
//
// Only a comment counts, since a form with a field named hologramRangeEnd has the property too.
const isTrustedHtmlRangeStart = (node) =>
  node?.hologramRangeEnd !== undefined &&
  Dom.wrap(node).nodeType === Node.COMMENT_NODE;

// The node after the given one in a range, which the range's end must follow.
const nextTrustedHtmlRangeNode = (node) => {
  const nextSibling = Dom.wrap(node).nextSibling;

  if (nextSibling === null) {
    throw new HologramRuntimeError(
      "a trusted HTML range lost the comment it ends with, so something outside Hologram changed the page",
    );
  }

  return nextSibling;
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

// Snabbdom's own functions read a node's properties directly, which a form's fields can hide, so
// each one that takes a node is replaced (see Dom.wrap). They also handle document fragments, which
// the diff never works with. Snabbdom passes a vnode to isElement and isDocumentFragment too.
const domApi = {
  ...htmlDomApi,

  appendChild: (parentNode, child) => {
    const parent = Dom.wrap(parentNode);

    if (isTrustedHtmlRangeStart(child)) {
      parent.append(...trustedHtmlRangeNodes(child));
    } else {
      parent.appendChild(child);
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

  getTextContent: (node) => Dom.wrap(node).textContent,

  insertBefore: (parentNode, newNode, referenceNode) => {
    const parent = Dom.wrap(parentNode);

    if (isTrustedHtmlRangeStart(newNode)) {
      for (const node of trustedHtmlRangeNodes(newNode)) {
        parent.insertBefore(node, referenceNode);
      }
    } else {
      parent.insertBefore(newNode, referenceNode);
    }
  },

  isComment: (node) => Dom.wrap(node).nodeType === Node.COMMENT_NODE,

  isDocumentFragment: (node) =>
    Dom.wrap(node).nodeType === Node.DOCUMENT_FRAGMENT_NODE,

  isElement: (node) => Dom.wrap(node).nodeType === Node.ELEMENT_NODE,

  isText: (node) => Dom.wrap(node).nodeType === Node.TEXT_NODE,

  nextSibling: (node) =>
    isTrustedHtmlRangeStart(node)
      ? node.hologramRangeEnd.nextSibling
      : Dom.wrap(node).nextSibling,

  parentNode: (node) => Dom.wrap(node).parentNode,

  removeChild: (parentNode, child) => {
    const parent = Dom.wrap(parentNode);

    if (isTrustedHtmlRangeStart(child)) {
      for (const rangeNode of trustedHtmlRangeNodes(child)) {
        parent.removeChild(rangeNode);
      }
    } else {
      parent.removeChild(child);
    }
  },

  setTextContent: (node, text) => {
    Dom.wrap(node).textContent = text;
  },

  tagName: (element) => Dom.wrap(element).tagName,
};

const removeTrustedHtmlRangeContent = (start) => {
  const end = start.hologramRangeEnd;

  while (start.nextSibling !== end) {
    Dom.wrap(nextTrustedHtmlRangeNode(start)).remove();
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

// The namespace URI an attribute is set with, or null for one set without a namespace. A name is told
// apart by its first letters and the place of its colon, as snabbdom does it.
const attrNamespaceURI = (name) => {
  if (name[0] !== "x") {
    return null;
  }

  if (name[3] === ":") {
    return XML_NAMESPACE_URI;
  }

  if (name[5] === ":") {
    return name[1] === "m" ? XMLNS_NAMESPACE_URI : XLINK_NAMESPACE_URI;
  }

  return null;
};

const updateAttrs = (oldVnode, vnode) => {
  const oldAttrs = oldVnode.data.attrs ?? {};
  const attrs = vnode.data.attrs ?? {};

  if (oldAttrs === attrs) {
    return;
  }

  const element = Dom.wrap(vnode.elm);

  for (const name in attrs) {
    const value = attrs[name];

    if (value === oldAttrs[name]) {
      continue;
    }

    if (value === true) {
      element.setAttribute(name, "");
    } else if (value === false) {
      element.removeAttribute(name);
    } else {
      const namespaceURI = attrNamespaceURI(name);

      if (namespaceURI === null) {
        element.setAttribute(name, value);
      } else {
        element.setAttributeNS(namespaceURI, name, value);
      }
    }
  }

  for (const name in oldAttrs) {
    if (!(name in attrs)) {
      element.removeAttribute(name);
    }
  }
};

// Does what snabbdom's own attributes module does, which calls the element's methods directly, so a
// form's fields can hide them (see Dom.wrap).
const attributesModule = {
  create: updateAttrs,
  update: updateAttrs,
};

const invokeEventHandler = (handler, vnode, event) => {
  if (typeof handler === "function") {
    handler.call(vnode, event, vnode);
  } else if (typeof handler === "object") {
    for (const nestedHandler of handler) {
      invokeEventHandler(nestedHandler, vnode, event);
    }
  }
};

// An element has one listener for all its events, which runs the handlers of the vnode it holds. The
// diff hands it the next vnode, so a handler that changes needs no change to the DOM.
const createEventListener = () => {
  const listener = (event) => {
    const handler = listener.vnode.data.on?.[event.type];

    if (handler) {
      invokeEventHandler(handler, listener.vnode, event);
    }
  };

  return listener;
};

// Snabbdom calls the destroy hook with the old vnode only.
const updateEventListeners = (oldVnode, vnode) => {
  const oldOn = oldVnode.data.on;
  const on = vnode?.data.on;

  if (oldOn === on) {
    return;
  }

  if (oldOn && oldVnode.listener) {
    const oldElement = Dom.wrap(oldVnode.elm);

    for (const name in oldOn) {
      if (!on?.[name]) {
        oldElement.removeEventListener(name, oldVnode.listener, false);
      }
    }
  }

  if (on) {
    const element = Dom.wrap(vnode.elm);
    const listener = oldVnode.listener ?? createEventListener();

    vnode.listener = listener;
    listener.vnode = vnode;

    for (const name in on) {
      if (!oldOn?.[name]) {
        element.addEventListener(name, listener, false);
      }
    }
  }
};

// Does what snabbdom's own event listeners module does, which calls the element's methods directly,
// so a form's fields can hide them (see Dom.wrap).
const eventListenersModule = {
  create: updateEventListeners,
  destroy: updateEventListeners,
  update: updateEventListeners,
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
    if (
      App.cspNonce !== null &&
      NONCED_ELEMENTS.has(Dom.wrap(vnode.elm).localName)
    ) {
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
  // The DOM API the diff runs with: snabbdom's own, with trusted HTML ranges handled as units and
  // forms read past their fields.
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
  static #parsedTrustedHtmlForParent(html, parentNode) {
    const parent = Dom.wrap(parentNode);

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
  static #dropFromTrustedHtml(rootNode) {
    const root = Dom.wrap(rootNode);

    for (const element of root.querySelectorAll(
      TRUSTED_HTML_DROPPED_ELEMENTS,
    )) {
      element.remove();
    }

    const walker = document.createTreeWalker(rootNode, NodeFilter.SHOW_COMMENT);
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
    return nodes.map((node) => Dom.wrap(node).cloneNode(true));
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

    return Array.from(Dom.wrap(root).childNodes);
  }

  // An element's attributes in the vdom convention: a valueless attribute reads as true.
  static #domNodeAttrs(domNode) {
    const attrs = {};

    for (const attr of Dom.wrap(domNode).attributes) {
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
  static #isHtmlTemplate(domNode) {
    const element = Dom.wrap(domNode);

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
  // Claims, when given, are the indexes of the DOM nodes the rendered elements and trusted HTML
  // ranges claimed (see #claimChildNodes): those then take only their own claim.
  static #mirrorChildren(renderedChildren, domNodes, cursor, claims = null) {
    const mirroredChildren = [];

    for (const renderedChild of renderedChildren) {
      // The render is not always a prefix-by-prefix match for the page: something other than
      // Hologram may have changed it before the first render. So an element takes the first DOM
      // node it can correspond to rather than only the one at the cursor, and the nodes passed
      // over are mirrored as they are, for the patch to match or remove.
      const isClaimant =
        claims !== null &&
        ($.#isElementVnode(renderedChild) ||
          renderedChild.sel === TRUSTED_HTML_SEL);

      const domIndex = isClaimant
        ? $.#claimedIndex(renderedChild, cursor, claims)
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
    const wrappedNode = Dom.wrap(domNode);

    // Text is adopted whatever it says: the patch rewrites text in place, which keeps the node,
    // so differing content is not a reason to rebuild.
    if (renderedVnode.sel === undefined) {
      return rawVnode(
        undefined,
        undefined,
        undefined,
        wrappedNode.textContent,
        domNode,
      );
    }

    if (renderedVnode.sel === "!") {
      const data = renderedVnode.key ? {key: renderedVnode.key} : {};

      return rawVnode("!", data, undefined, wrappedNode.textContent, domNode);
    }

    // Attributes are read from the DOM, not copied from the rendered side, so the patch sees what
    // is really there: stale attributes are removed, missing ones added.
    const data = {attrs: $.#mirroredAttrs(renderedVnode, domNode)};

    if (renderedVnode.key) {
      data.key = renderedVnode.key;
    }

    if (wrappedNode.localName === "script") {
      return $.#scriptVnodeOfDomNode(renderedVnode.sel, data, domNode);
    }

    const renderedChildren = renderedVnode.children ?? [];

    const {claims, domNodes} =
      wrappedNode.localName === "head" || wrappedNode.localName === "body"
        ? $.#claimChildNodes(renderedChildren, domNode)
        : {claims: null, domNodes: wrappedNode.childNodes};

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

  // Whether the page's nodes between a range's start and end comments are what the rendered range's
  // HTML parses to.
  static #isTrustedHtmlRangeContent(
    renderedVnode,
    domNodes,
    startIndex,
    endIndex,
  ) {
    const content = Array.from(domNodes).slice(startIndex + 1, endIndex);

    // The nodes are only compared, so the cached ones are read without copying them.
    const parsedNodes = $.#parsedTrustedHtmlForParent(
      renderedVnode.data.hologramHtml.html,
      domNodes[startIndex].parentNode,
    );

    return (
      parsedNodes.length === content.length &&
      parsedNodes.every((node, index) =>
        Dom.wrap(node).isEqualNode(content[index]),
      )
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
    const {html, module} = renderedVnode.data.hologramHtml;

    // An empty range for HTML that isn't empty is the browser's parser moving all of it out, as it
    // moves what a table can't hold before the table. Nothing else empties a range: an extension
    // or a translation changes content, but doesn't take all of it away.
    if (
      endIndex === startIndex + 1 &&
      $.#parsedTrustedHtmlForParent(html, start.parentNode).length > 0
    ) {
      throw $.#trustedHtmlMovedError(module);
    }

    if (
      !$.#isTrustedHtmlRangeContent(
        renderedVnode,
        domNodes,
        startIndex,
        endIndex,
      )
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

    if (!SHARED_ELEMENT_NAMES.has(Dom.wrap(domNode).localName)) {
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
    const wrappedNode = Dom.wrap(domNode);

    // A range is found by the comment it starts with. Content can't carry one, since both sides
    // remove comments with a range marker's text from it, so the comment is always a range's start,
    // and an element-like look ahead for it is safe - though not always this range's start, when
    // something outside Hologram removed the comment this one starts with.
    if (renderedVnode.sel === TRUSTED_HTML_SEL) {
      return (
        wrappedNode.nodeType === Node.COMMENT_NODE &&
        wrappedNode.data === TRUSTED_HTML_RANGE_START
      );
    }

    if (renderedVnode.sel === undefined) {
      return (
        !Array.isArray(renderedVnode.children) &&
        wrappedNode.nodeType === Node.TEXT_NODE
      );
    }

    // A rendered comment never has a range marker's text, which both sides escape in a template's
    // comments, so a comment with it is a range's and not one to take.
    if (renderedVnode.sel === "!") {
      return (
        wrappedNode.nodeType === Node.COMMENT_NODE &&
        wrappedNode.data !== TRUSTED_HTML_RANGE_START &&
        wrappedNode.data !== TRUSTED_HTML_RANGE_END
      );
    }

    if (
      wrappedNode.nodeType !== Node.ELEMENT_NODE ||
      wrappedNode.tagName.toLowerCase() !== renderedVnode.sel.toLowerCase()
    ) {
      return false;
    }

    if (!$.#isResourceKey(renderedVnode.key)) {
      return true;
    }

    const domAttrs = $.#domNodeAttrs(domNode);

    return (
      $.#resourceKey(domNode, domAttrs) ===
        $.#renderedResourceKey(renderedVnode) &&
      $.#isRelKept(renderedVnode.data.attrs?.rel, domAttrs.rel)
    );
  }

  // Tells Hologram's direct children of <head> or <body> from the ones other tools put there, by
  // pairing the rendered children with the DOM's in order.
  //
  // Trusted HTML ranges are paired first (see #rangePairs), and each pair splits both lists into
  // segments, which are paired on their own, so no claim crosses a paired range (see
  // #segmentClaims). An element inside a range is never claimed, so a rendered element can't take
  // a range's content.
  //
  // Returns the claims, a map from a rendered element or trusted HTML range to the index of the DOM
  // node it claimed among the DOM nodes, which for a range is its start comment, and the DOM nodes
  // the mirror runs on: every text node and comment, since nothing tells another tool's apart from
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

    const renderedRanges = renderedChildren.filter(
      (renderedChild) => renderedChild.sel === TRUSTED_HTML_SEL,
    );

    const rangePairs = $.#rangePairs(renderedRanges, rangeSpans, domChildren);
    const spanOfRange = new Map(rangePairs);
    const segments = [{renderedElements: [], domElements: []}];

    for (const renderedChild of renderedChildren) {
      if (spanOfRange.has(renderedChild)) {
        segments.push({renderedElements: [], domElements: []});
      } else if ($.#isElementVnode(renderedChild)) {
        segments.at(-1).renderedElements.push(renderedChild);
      }
    }

    // A range left unpaired on either side ends no segment: its content is never claimed, and the
    // elements on both sides of it pair together.
    const pairedSpans = rangePairs.map(([, span]) => span);
    let segmentIndex = 0;

    for (let index = 0; index < domChildren.length; index += 1) {
      while (
        segmentIndex < pairedSpans.length &&
        pairedSpans[segmentIndex].endIndex < index
      ) {
        segmentIndex += 1;
      }

      const node = domChildren[index];

      if (
        Dom.wrap(node).nodeType === Node.ELEMENT_NODE &&
        !inRangeIndexes.has(index)
      ) {
        segments[segmentIndex].domElements.push(node);
      }
    }

    const claimants = new Map();

    for (const [renderedRange, {startIndex}] of rangePairs) {
      claimants.set(domChildren[startIndex], renderedRange);
    }

    for (const {renderedElements, domElements} of segments) {
      for (const [renderedVnode, domElement] of $.#segmentClaims(
        renderedElements,
        domElements,
      )) {
        claimants.set(domElement, renderedVnode);
      }
    }

    const domNodes = domChildren.filter(
      (node, index) =>
        Dom.wrap(node).nodeType !== Node.ELEMENT_NODE ||
        claimants.has(node) ||
        inRangeIndexes.has(index),
    );

    const claims = new Map();

    domNodes.forEach((node, index) => {
      if (claimants.has(node)) {
        claims.set(claimants.get(node), index);
      }
    });

    return {claims, domNodes};
  }

  // Pairs the rendered trusted HTML ranges with the ranges the page holds, in order.
  //
  // When both hold as many, the k-th rendered range takes the page's k-th, whatever its content
  // holds, since the browser's parser or an extension may have changed it (see
  // #mirrorTrustedHtmlRange). When another tool removed or added one, which is unknown, so a
  // rendered range takes only a range whose content is what its HTML parses to, and the pairs are
  // the most such matches in order, the earliest ones when several are as many. A range left
  // unpaired is created by the patch, or removed by it.
  //
  // Returns [rendered range, page range span] pairs.
  static #rangePairs(renderedRanges, rangeSpans, domChildren) {
    if (renderedRanges.length === rangeSpans.length) {
      return renderedRanges.map((renderedRange, index) => [
        renderedRange,
        rangeSpans[index],
      ]);
    }

    // A range the browser's parser split or emptied is never what its HTML parses to, so it would
    // pair with no rendered range and no longer raise as it does when mirrored (see
    // #mirrorTrustedHtmlRange). Which rendered range it is is unknown, so the error names none.
    // An empty range is the parser's only when no rendered range's HTML parses to nothing.
    for (const {startIndex, endIndex} of rangeSpans) {
      if (
        endIndex === startIndex ||
        (endIndex === startIndex + 1 &&
          !renderedRanges.some(
            (renderedRange) =>
              $.#parsedTrustedHtmlForParent(
                renderedRange.data.hologramHtml.html,
                domChildren[startIndex].parentNode,
              ).length === 0,
          ))
      ) {
        throw $.#trustedHtmlMovedError(null);
      }
    }

    const rows = renderedRanges.length;
    const cols = rangeSpans.length;

    const isMatch = renderedRanges.map((renderedRange) =>
      rangeSpans.map(({startIndex, endIndex}) =>
        $.#isTrustedHtmlRangeContent(
          renderedRange,
          domChildren,
          startIndex,
          endIndex,
        ),
      ),
    );

    // most[row][col] is the most matches among the rendered ranges from row on and the page's from
    // col on.
    const most = Array.from({length: rows + 1}, () =>
      new Array(cols + 1).fill(0),
    );

    for (let row = rows - 1; row >= 0; row -= 1) {
      for (let col = cols - 1; col >= 0; col -= 1) {
        most[row][col] = isMatch[row][col]
          ? most[row + 1][col + 1] + 1
          : Math.max(most[row + 1][col], most[row][col + 1]);
      }
    }

    const pairs = [];
    let row = 0;
    let col = 0;

    while (row < rows && col < cols) {
      if (isMatch[row][col] && most[row][col] === most[row + 1][col + 1] + 1) {
        pairs.push([renderedRanges[row], rangeSpans[col]]);
        row += 1;
        col += 1;
      } else if (most[row + 1][col] >= most[row][col + 1]) {
        row += 1;
      } else {
        col += 1;
      }
    }

    return pairs;
  }

  // The index of the DOM node the rendered element or range claimed, or -1 when it claimed none or the
  // cursor is already past it.
  static #claimedIndex(renderedVnode, cursor, claims) {
    const index = claims.get(renderedVnode) ?? -1;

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

  // Whether the DOM element is the element the rendered one would print, which is what makes it
  // Hologram's directly inside <head> or <body> (see #claimChildNodes): it can stand for it, and
  // they have no differences (see #pairScore), a link or script loading the same thing included.
  // Both are given as their pair infos.
  static #matchesExactly(renderedInfo, domInfo) {
    return $.#pairScore(renderedInfo, domInfo)?.differences === 0;
  }

  // Whether a link's rel on the page can have come from the rel a rendered link loading the same file
  // gives it: not when the rendered link is a stylesheet and the one on the page isn't, like a
  // preload link another tool adds for the stylesheet's file. A link can turn into a stylesheet
  // before the first render, like a preload that switches itself on once it loads, but a
  // stylesheet doesn't turn into anything else.
  static #isRelKept(renderedRel, domRel) {
    return !$.#isStylesheetRel(renderedRel) || $.#isStylesheetRel(domRel);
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
  // Among pairings that score the same, the first rendered element takes the earliest DOM element
  // it can, then the second does, and so on.
  // Takes both as their pair infos and returns [vnode, domElement] pairs.
  //
  // So a tag of Hologram's whose attributes changed before the first render - by a browser
  // extension, or a <details> the user toggled - is still told apart from another tool's tag of
  // the same type next to it, and the patch fixes it in place rather than adding a second copy.
  // An exact match is never given up to pair one more tag. When no exact match is at stake, a tag
  // of Hologram's missing from the page can take another tool's tag of the same type in its place,
  // since nothing tells that apart from a tag of Hologram's whose attributes all changed.
  //
  // The best pairing is searched for within a band of diagonals around the ones the two lists line
  // up along (see #pairInBand), first a narrow one, then twice as wide each time, until no pairing
  // outside the band can score as well. One that pairs a rendered element with a DOM element more
  // than margin places off the band's middle skips enough of the shorter list to have at most
  // min(N, M) - margin - 1 pairs, so it loses when the band's best has more exact pairs than that,
  // or as many as any pairing can have (see #exactPairCeiling) and more pairs than that. The
  // result is then the one a search of every pairing gives, ties included, at a cost of about
  // (N + M) times the number of elements that are off, rather than N times M.
  static #pairElements(renderedInfos, domInfos) {
    const renderedCount = renderedInfos.length;
    const domCount = domInfos.length;

    if (renderedCount === 0 || domCount === 0) {
      return [];
    }

    const exactPairCeiling = $.#exactPairCeiling(renderedInfos, domInfos);
    const shorterCount = Math.min(renderedCount, domCount);

    for (let margin = 1; ; margin *= 2) {
      const lowDiagonal = Math.min(0, domCount - renderedCount) - margin;
      const highDiagonal = Math.max(0, domCount - renderedCount) + margin;

      const {exactPairs, pairs, scorePairs} = $.#pairInBand(
        renderedInfos,
        domInfos,
        lowDiagonal,
        highDiagonal,
      );

      const outsideMaxPairs = shorterCount - margin - 1;

      if (
        (lowDiagonal <= -renderedCount && highDiagonal >= domCount) ||
        exactPairs > outsideMaxPairs ||
        (exactPairs >= exactPairCeiling && scorePairs > outsideMaxPairs)
      ) {
        return pairs;
      }
    }
  }

  // The best pairing of the rendered elements with the DOM elements, as #pairElements ranks them,
  // among the pairings whose pairs all lie between two diagonals: those of a rendered element i and
  // a DOM element j with lowDiagonal <= j - i <= highDiagonal. Returns the pairing's
  // [vnode, domElement] pairs, and its exact pairs and pairs as scorePairs.
  //
  // best(i, j) is the best pairing of the rendered elements from i on with the DOM elements from j
  // on, and is kept for two rows of i at a time, in typed arrays indexed by the cell's place in the
  // band. Each cell keeps the step its best pairing starts with, which is all the walk that reads
  // the pairing back needs: pair i with j, skip DOM element j, or skip rendered element i. Among
  // pairings that score the same, rendered element i takes the earliest DOM element it can, then
  // i + 1 does, and so on, so of steps that score the same, pairing wins, then skipping DOM element
  // j when the best pairing that goes on from there pairs rendered element i, else skipping
  // rendered element i, which leaves DOM element j to the rendered elements after it. A cell out of
  // the lists has a score of -1 exact pairs, below any pairing's.
  static #pairInBand(renderedInfos, domInfos, lowDiagonal, highDiagonal) {
    const renderedCount = renderedInfos.length;
    const domCount = domInfos.length;
    const width = highDiagonal - lowDiagonal + 1;

    const newRow = () => ({
      differences: new Int32Array(width),
      exactPairs: new Int32Array(width),
      pairs: new Int32Array(width),
      shared: new Int32Array(width),
    });

    const steps = new Uint8Array(renderedCount * width);
    // Whether the best pairing of row i's cell pairs rendered element i.
    const pairsRendered = new Uint8Array(width);
    let nextRow = newRow();
    let row = newRow();

    const compare = (left, leftIndex, right, rightIndex) =>
      left.exactPairs[leftIndex] - right.exactPairs[rightIndex] ||
      left.pairs[leftIndex] - right.pairs[rightIndex] ||
      right.differences[rightIndex] - left.differences[leftIndex] ||
      left.shared[leftIndex] - right.shared[rightIndex];

    const setCell = (target, index, source, sourceIndex) => {
      target.differences[index] = source.differences[sourceIndex];
      target.exactPairs[index] = source.exactPairs[sourceIndex];
      target.pairs[index] = source.pairs[sourceIndex];
      target.shared[index] = source.shared[sourceIndex];
    };

    const setEdge = (target, index, isInside) => {
      target.differences[index] = 0;
      target.exactPairs[index] = isInside ? 0 : -1;
      target.pairs[index] = 0;
      target.shared[index] = 0;
    };

    // The pairing that pairs i with j, then goes on with the best one from i + 1 and j + 1, kept in
    // a scratch cell of its own.
    const paired = newRow();

    for (let offset = 0; offset < width; offset += 1) {
      const domIndex = renderedCount + lowDiagonal + offset;

      setEdge(nextRow, offset, domIndex >= 0 && domIndex <= domCount);
    }

    for (let i = renderedCount - 1; i >= 0; i -= 1) {
      for (let offset = width - 1; offset >= 0; offset -= 1) {
        const j = i + lowDiagonal + offset;

        if (j < 0 || j >= domCount) {
          setEdge(row, offset, j === domCount);
          pairsRendered[offset] = 0;
          continue;
        }

        // Skipping DOM element j stays in row i, one place up the band, and skipping rendered
        // element i goes to row i + 1, one place down it. Off the band is out of reach.
        let skippedRow = null;
        let skippedIndex = 0;
        let skippedStep = 0;

        if (offset + 1 < width) {
          skippedRow = row;
          skippedIndex = offset + 1;
          skippedStep = 1;
        }

        let order = 0;

        if (
          offset > 0 &&
          (skippedRow === null ||
            (order = compare(nextRow, offset - 1, skippedRow, skippedIndex)) >
              0 ||
            (order === 0 && pairsRendered[skippedIndex] === 0))
        ) {
          skippedRow = nextRow;
          skippedIndex = offset - 1;
          skippedStep = 2;
        }

        const score = $.#pairScore(renderedInfos[i], domInfos[j]);

        if (score !== null) {
          paired.differences[0] =
            nextRow.differences[offset] + score.differences;
          paired.exactPairs[0] =
            nextRow.exactPairs[offset] + (score.exact ? 1 : 0);
          paired.pairs[0] = nextRow.pairs[offset] + 1;
          paired.shared[0] = nextRow.shared[offset] + score.shared;

          if (compare(paired, 0, skippedRow, skippedIndex) >= 0) {
            setCell(row, offset, paired, 0);
            steps[i * width + offset] = 0;
            pairsRendered[offset] = 1;
            continue;
          }
        }

        setCell(row, offset, skippedRow, skippedIndex);
        steps[i * width + offset] = skippedStep;
        pairsRendered[offset] =
          skippedStep === 1 ? pairsRendered[skippedIndex] : 0;
      }

      [nextRow, row] = [row, nextRow];
    }

    const pairs = [];
    let i = 0;
    let j = 0;

    while (i < renderedCount && j < domCount) {
      const step = steps[i * width + j - i - lowDiagonal];

      if (step === 0) {
        pairs.push([renderedInfos[i].vnode, domInfos[j].node]);
        i += 1;
        j += 1;
      } else if (step === 1) {
        j += 1;
      } else {
        i += 1;
      }
    }

    return {
      exactPairs: nextRow.exactPairs[-lowDiagonal],
      pairs,
      scorePairs: nextRow.pairs[-lowDiagonal],
    };
  }

  // The most exact pairs any pairing of the rendered elements with the DOM elements can have. An
  // exact pair's two elements have the same key here, which leaves out the attributes an exact
  // match can skip and the text and URL a script is compared by, so elements with the same key
  // need not match exactly, and the count is at most this. A <style> is keyed by its text alone,
  // which is what makes it an exact pair (see #pairScore). A DOM element with a resource key has a
  // second key, for the rendered link or script it can stand for by that alone.
  static #exactPairCeiling(renderedInfos, domInfos) {
    const domKeyCounts = new Map();

    for (const domInfo of domInfos) {
      for (const key of domInfo.exactPairKeys) {
        domKeyCounts.set(key, (domKeyCounts.get(key) ?? 0) + 1);
      }
    }

    const renderedKeyCounts = new Map();

    for (const {exactPairKey} of renderedInfos) {
      renderedKeyCounts.set(
        exactPairKey,
        (renderedKeyCounts.get(exactPairKey) ?? 0) + 1,
      );
    }

    let ceiling = 0;

    for (const [key, count] of renderedKeyCounts) {
      ceiling += Math.min(count, domKeyCounts.get(key) ?? 0);
    }

    return ceiling;
  }

  // The key #exactPairCeiling counts an element's possible exact pairs by: its tag name and its
  // comparable attributes other than those an exact match can skip, in name order.
  static #exactPairAttrsKey(namespace, tagName, comparableAttrs) {
    const attrs = Array.from(comparableAttrs).filter(
      ([name]) => name !== "checked" && name !== "src" && name !== "value",
    );

    attrs.sort(([left], [right]) => (left < right ? -1 : left > right ? 1 : 0));

    return JSON.stringify(["attrs", namespace, tagName, attrs]);
  }

  // The key #exactPairCeiling counts a <style>'s possible exact pairs by: its text.
  static #exactPairStyleKey(namespace, text) {
    return JSON.stringify(["style", namespace, text]);
  }

  // What pairing a DOM element compares, read once rather than for each rendered element it is
  // compared with (see #pairScore). Its comparable attributes leave out only what no element
  // compares, since the attributes an exact match skips depend on the rendered element.
  static #domPairInfo(domNode) {
    const wrappedNode = Dom.wrap(domNode);
    const attrs = $.#domNodeAttrs(domNode);
    const comparableAttrs = $.#comparableAttrs(attrs, {});
    const resourceKey = $.#resourceKey(domNode, attrs);
    const namespace = wrappedNode.namespaceURI;
    const tagName = wrappedNode.tagName.toLowerCase();

    const exactPairKeys = [
      tagName === "style"
        ? $.#exactPairStyleKey(namespace, wrappedNode.textContent)
        : $.#exactPairAttrsKey(namespace, tagName, comparableAttrs),
    ];

    if (resourceKey !== null) {
      exactPairKeys.push(
        JSON.stringify(["resource", namespace, tagName, resourceKey]),
      );
    }

    return {
      comparableAttrs,
      exactPairKeys,
      localName: wrappedNode.localName,
      namespace,
      node: domNode,
      resourceKey,
      src: attrs.src,
      tagName,
      textContent: wrappedNode.textContent,
    };
  }

  // What pairing a rendered element compares, read once (see #domPairInfo), with the names of the
  // attributes it carries outside its attributes, which the DOM element's are compared without.
  static #renderedPairInfo(renderedVnode) {
    const data = renderedVnode.data ?? {};
    const tagName = renderedVnode.sel.toLowerCase();

    // The namespace the browser's parser gives the element where the server printed it: a tag
    // lowercased reads the same for an HTML <a> and an SVG one another tool adds, so it can't tell
    // them apart. Snabbdom marks an <svg> with its namespace, and a <math> gets MathML's.
    const namespace =
      data.ns ??
      (tagName === "math" ? NAMESPACE_URIS.math : NAMESPACE_URIS.html);

    const resourceKey = $.#isResourceKey(renderedVnode.key)
      ? $.#renderedResourceKey(renderedVnode)
      : null;

    const comparableAttrs = $.#comparableAttrs(data.attrs ?? {}, renderedVnode);

    const skippedNames = new Set();

    if (data.hologramFormInputValue !== undefined) {
      skippedNames.add("value");
    }

    if (data.hologramFormInputChecked !== undefined) {
      skippedNames.add("checked");
    }

    if (data.hologramScript !== undefined) {
      skippedNames.add("src");
    }

    const styleText =
      tagName === "style"
        ? $.#withLineFeeds($.#renderedText(renderedVnode))
        : null;

    let exactPairKey;

    if (resourceKey !== null) {
      exactPairKey = JSON.stringify([
        "resource",
        namespace,
        tagName,
        resourceKey,
      ]);
    } else if (styleText !== null) {
      exactPairKey = $.#exactPairStyleKey(namespace, styleText);
    } else {
      exactPairKey = $.#exactPairAttrsKey(namespace, tagName, comparableAttrs);
    }

    return {
      comparableAttrs,
      exactPairKey,
      namespace,
      resourceKey,
      script: data.hologramScript,
      skippedNames,
      styleText,
      tagName,
      vnode: renderedVnode,
    };
  }

  // How well a rendered element and a DOM element pair, given as their pair infos, or null when the
  // rendered element can't stand for the DOM one (see #correspondsTo).
  //
  // The differences are the attribute names one side lacks or whose values differ (see
  // #comparableAttrs), plus one for a <style> whose text differs. The shared attributes are the
  // names with equal values.
  //
  // A pair is exact when it has no differences, a <style> always makes an exact pair with one of
  // the same CSS, and a link or script with a resource key always makes an exact pair with an
  // element loading the same thing (see #renderedResourceKey), unless a rendered stylesheet meets
  // a link that isn't one (see #isRelKept): it can
  // change its own attributes before the first render, like a stylesheet loaded with media="print"
  // switching itself on, and taking it for another tool's would have the patch load or run it
  // again. Its differences still count, all but the attributes only the DOM element has, which
  // another tool can add to the element, so of two elements loading the same thing, like a preload
  // link another tool adds next to a stylesheet, it takes the one whose own attributes are as it
  // would print them, however many attributes were added to it.
  static #pairScore(renderedInfo, domInfo) {
    if (
      domInfo.namespace !== renderedInfo.namespace ||
      domInfo.tagName !== renderedInfo.tagName ||
      (renderedInfo.resourceKey !== null &&
        (domInfo.resourceKey !== renderedInfo.resourceKey ||
          !$.#isRelKept(
            renderedInfo.vnode.data.attrs?.rel,
            domInfo.node.getAttribute("rel"),
          )))
    ) {
      return null;
    }

    let differences = 0;
    let shared = 0;

    for (const [name, value] of renderedInfo.comparableAttrs) {
      if (domInfo.comparableAttrs.get(name) === value) {
        shared += 1;
      } else {
        differences += 1;
      }
    }

    if (renderedInfo.resourceKey !== null) {
      // A media attribute decides when a stylesheet applies, so a link loading the same file only
      // for print, say, is another tool's rather than this one with an attribute added.
      if (
        domInfo.comparableAttrs.has("media") &&
        !renderedInfo.comparableAttrs.has("media")
      ) {
        differences += 1;
      }

      return {differences, exact: true, shared};
    }

    for (const name of domInfo.comparableAttrs.keys()) {
      if (
        !renderedInfo.skippedNames.has(name) &&
        !renderedInfo.comparableAttrs.has(name)
      ) {
        differences += 1;
      }
    }

    // A script is what it loads or runs, so one loading or running something else is another
    // script, never this one changed: pairing them would leave this one never run.
    const script = renderedInfo.script;

    if (
      script !== undefined &&
      ($.scriptSrc(domInfo.src) !== script.src ||
        domInfo.textContent !== (script.code ?? ""))
    ) {
      return null;
    }

    // A style is what its CSS says, as a link or script is what it loads: a style with the same
    // CSS is this one whatever attributes it gained, while one with other CSS is another tool's.
    if (renderedInfo.styleText !== null) {
      return renderedInfo.styleText === domInfo.textContent
        ? {differences, exact: true, shared}
        : {differences: differences + 1, exact: false, shared};
    }

    return {differences, exact: differences === 0, shared};
  }

  // The part of a trusted HTML error or warning naming the module whose template rendered it.
  static #renderedIn(module) {
    return module === null ? "" : ` rendered in ${module}`;
  }

  static #isStylesheetRel(rel) {
    return (
      typeof rel === "string" &&
      rel.toLowerCase().split(/\s+/).includes("stylesheet")
    );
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
    const tagName = Dom.wrap(domNode).localName;

    if (tagName === "link" && typeof attrs.href === "string") {
      return `__hologramLink__:${attrs.href}`;
    }

    if (tagName === "script" && typeof attrs.src === "string" && attrs.src) {
      return `__hologramScript__:${attrs.src}`;
    }

    if (tagName === "script" && domNode.textContent) {
      // Make sure the script is executed if the code changes. Line endings are read the way
      // #renderedResourceKey() reads the rendered code, since the parser turns a carriage return in
      // an HTML script into a line feed but keeps one the server encoded in an SVG script. Two
      // scripts that differ only in line endings then share the key, and pair in order.
      return `__hologramScript__:${$.#withLineFeeds(domNode.textContent)}`;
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
  // instead (see #pairElements). The elements at the start that match the DOM element at the same
  // place are kept as they are, so the pairing runs on the rest. Not those at the end: another tool
  // appends its tags there, and one of the same type as the last rendered element would be taken
  // for it, while the pairing keeps the earliest of the DOM elements that pair as well.
  static #segmentClaims(renderedElements, domElements) {
    const renderedInfos = renderedElements.map((renderedVnode) =>
      $.#renderedPairInfo(renderedVnode),
    );

    const domInfos = domElements.map((domElement) =>
      $.#domPairInfo(domElement),
    );

    const claims = [];
    let searchIndex = 0;

    for (const renderedInfo of renderedInfos) {
      let index = searchIndex;

      while (
        index < domInfos.length &&
        !$.#matchesExactly(renderedInfo, domInfos[index])
      ) {
        index += 1;
      }

      if (index === domInfos.length) {
        break;
      }

      claims.push([renderedInfo.vnode, domInfos[index].node]);
      searchIndex = index + 1;
    }

    if (claims.length === renderedInfos.length) {
      return claims;
    }

    const sameCount = Math.min(renderedInfos.length, domInfos.length);
    let leadCount = 0;

    while (
      leadCount < sameCount &&
      $.#matchesExactly(renderedInfos[leadCount], domInfos[leadCount])
    ) {
      leadCount += 1;
    }

    const leadPairs = renderedInfos
      .slice(0, leadCount)
      .map((renderedInfo, index) => [renderedInfo.vnode, domInfos[index].node]);

    const restPairs = $.#pairElements(
      renderedInfos.slice(leadCount),
      domInfos.slice(leadCount),
    );

    return [...leadPairs, ...restPairs];
  }

  // The index of the comment the range starting at the given index ends with, among the same
  // siblings. The browser's parser puts it elsewhere when the content isn't valid where it's placed
  // - a <div> inside a <p> closes the <p>, taking the rest of the range after it - and then the
  // range can't be told apart from the page around it, so this raises.
  static #trustedHtmlRangeEndIndex(renderedVnode, domNodes, startIndex) {
    for (let index = startIndex + 1; index < domNodes.length; index += 1) {
      const node = domNodes[index];

      if (Dom.wrap(node).nodeType !== Node.COMMENT_NODE) {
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
  // or never, spans only itself: it still splits the page where the render has a range, so no
  // element claims across it and mirroring reaches it and raises.
  static #trustedHtmlRangeSpans(domNodes) {
    const spans = [];
    let startIndex = null;

    for (let index = 0; index < domNodes.length; index += 1) {
      const node = domNodes[index];

      if (Dom.wrap(node).nodeType !== Node.COMMENT_NODE) {
        continue;
      }

      if (node.data === TRUSTED_HTML_RANGE_START) {
        if (startIndex !== null) {
          spans.push({startIndex, endIndex: startIndex});
        }

        startIndex = index;
      } else if (node.data === TRUSTED_HTML_RANGE_END && startIndex !== null) {
        spans.push({startIndex, endIndex: index});
        startIndex = null;
      }
    }

    if (startIndex !== null) {
      spans.push({startIndex, endIndex: startIndex});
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
    const wrappedNode = Dom.wrap(domNode);

    if (wrappedNode.nodeType === Node.TEXT_NODE) {
      return rawVnode(
        undefined,
        undefined,
        undefined,
        wrappedNode.textContent,
        domNode,
      );
    }

    if (wrappedNode.nodeType === Node.COMMENT_NODE) {
      return rawVnode("!", {}, undefined, wrappedNode.textContent, domNode);
    }

    const attrs = $.#domNodeAttrs(domNode);
    const data = {attrs: attrs};
    const key = $.#resourceKey(domNode, attrs);

    if (key) {
      data.key = key;
    }

    if (wrappedNode.localName === "script") {
      return $.#scriptVnodeOfDomNode(wrappedNode.localName, data, domNode);
    }

    const children = $.finalizeChildren(
      Array.from(wrappedNode.childNodes).map((childNode) =>
        $.#vnodeOfDomNode(childNode),
      ),
    );

    return rawVnode(wrappedNode.localName, data, children, undefined, domNode);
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
