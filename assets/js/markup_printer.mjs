// Based on print_node/3, print_attributes/1 and print_attribute/1 in Hologram.Template.Renderer

"use strict";

// WARNING: must match HtmlEntities.encode/1, which the server escapes with.
const HTML_ESCAPES = {
  "&": "&amp;",
  "<": "&lt;",
  ">": "&gt;",
  '"': "&quot;",
  "'": "&#39;",
};

const HTML_ESCAPABLE_CHARS = /[&<>"']/g;

// The elements whose text is printed as it is, since the HTML parser decodes no entities in it.
//
// WARNING: must match @raw_text_elems in Hologram.Template.Renderer.
const RAW_TEXT_ELEMENTS = new Set(["script", "style"]);

// WARNING: must match @void_elems in Hologram.Template.Renderer.
const VOID_ELEMENTS = new Set([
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
]);

// Prints the content of a public comment, the only markup the client prints. The nodes are the
// ones the renderer makes inside a comment:
//
// * text - a string, or the text vnode Snabbdom's h() makes of a string child
// * an element - a vnode with its attributes in data.markupAttrs, a list of [name, value] in the
//   order they are printed, the value being true for a bare name. The attributes the server leaves
//   out - framework ones, and a nonce on link, script and style - are not in it
// * a nested comment - a vnode with the "!" selector, whose text is its content already printed
// * a doctype - a vnode with the "!DOCTYPE" selector, whose text is the doctype's content
//
// WARNING: must print what print_node/3 in Hologram.Template.Renderer prints for the same nodes.
export default class MarkupPrinter {
  // The parent tag name is the tag the nodes sit in, or null when there is none. It decides whether
  // text is escaped. A comment's own parent counts for the text directly in the comment.
  static print(nodes, parentTagName) {
    return nodes.map((node) => $.#printNode(node, parentTagName)).join("");
  }

  static #escape(text) {
    return text.replace(HTML_ESCAPABLE_CHARS, (char) => HTML_ESCAPES[char]);
  }

  // Based on print_attribute/1
  static #printAttribute([name, value]) {
    return value === true || value === ""
      ? name
      : `${name}="${$.#escape(value)}"`;
  }

  // Based on print_attributes/1
  static #printAttributes(attributes) {
    return attributes
      .map((attribute) => ` ${$.#printAttribute(attribute)}`)
      .join("");
  }

  // Based on print_node/3 (element case)
  static #printElement({sel: tagName, data, children}) {
    const attributesHtml = $.#printAttributes(data.markupAttrs);

    if (VOID_ELEMENTS.has(tagName)) {
      return `<${tagName}${attributesHtml} />`;
    }

    const childrenHtml = $.print(children, tagName);

    return `<${tagName}${attributesHtml}>${childrenHtml}</${tagName}>`;
  }

  // Based on print_node/3
  static #printNode(node, parentTagName) {
    if (typeof node === "string") {
      return $.#printText(node, parentTagName);
    }

    switch (node.sel) {
      case undefined:
        return $.#printText(node.text, parentTagName);

      case "!":
        return `<!--${node.text}-->`;

      case "!DOCTYPE":
        return `<!DOCTYPE ${node.text}>`;

      default:
        return $.#printElement(node);
    }
  }

  // Based on print_node/3 (text case)
  static #printText(text, parentTagName) {
    return RAW_TEXT_ELEMENTS.has(parentTagName) ? text : $.#escape(text);
  }
}

const $ = MarkupPrinter;
