/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {ERTS} from "./regex_deps.mjs";

// Writes parsed regexes as the compact JSON text RegexAstFormat reads.
// Hologram.Regex.AstFormat writes the same text from the Elixir parser's AST,
// byte for byte. The node table comes from the engine, which bundles it for
// the decoder.
export default class RegexAstEncoder {
  // Node tags by type name and condition tags by kind name, built on first use
  static #tags = null;

  static encode(ast) {
    return JSON.stringify(RegexAstEncoder.#encodeNode(ast));
  }

  static #encodeFields(node) {
    const tag = RegexAstEncoder.#tag(node);
    const fields = ERTS.regex.astFormat.NODE_SPECS[tag][2];
    const encoded = [tag];

    for (const [fieldName, fieldKind] of fields) {
      encoded.push(RegexAstEncoder.#encodeValue(node[fieldName], fieldKind));
    }

    while (encoded.length > 1 && encoded[encoded.length - 1] === null) {
      encoded.pop();
    }

    return encoded;
  }

  // Encodes a list, merging neighbouring literals into one string.
  static #encodeList(nodes) {
    const encoded = [];

    for (const node of nodes) {
      if (node.type === "literal") {
        const char = String.fromCodePoint(node.codePoint);
        const last = encoded.length - 1;

        if (typeof encoded[last] === "string") {
          encoded[last] += char;
        } else {
          encoded.push(char);
        }
      } else {
        encoded.push(RegexAstEncoder.#encodeFields(node));
      }
    }

    return encoded;
  }

  // Encodes a + place: a literal as its one-code-point string, and a
  // concatenation of only literals, other than one of exactly one literal,
  // as their string.
  static #encodeNode(node) {
    if (node === null) return null;

    if (node.type === "literal") return String.fromCodePoint(node.codePoint);

    if (
      node.type === "concatenation" &&
      node.items.length !== 1 &&
      node.items.every((item) => item.type === "literal")
    ) {
      return node.items
        .map((item) => String.fromCodePoint(item.codePoint))
        .join("");
    }

    return RegexAstEncoder.#encodeFields(node);
  }

  static #encodeValue(value, fieldKind) {
    if (value === null) return null;

    const {BOOL, LIST, NODE, VALUE} = ERTS.regex.astFormat.FIELD_KINDS;

    switch (fieldKind) {
      case NODE:
        return RegexAstEncoder.#encodeNode(value);

      case LIST:
        return RegexAstEncoder.#encodeList(value);

      case BOOL:
        return value ? 1 : 0;

      case VALUE:
        return value;

      default: {
        const index = fieldKind.indexOf(value);

        if (index === -1) {
          throw new Error(`unknown regex AST value: ${value}`);
        }

        return index;
      }
    }
  }

  static #tag(node) {
    if (RegexAstEncoder.#tags === null) {
      const tags = {type: {}, kind: {}};

      ERTS.regex.astFormat.NODE_SPECS.forEach(
        ([key, name], tag) => (tags[key][name] = tag),
      );

      RegexAstEncoder.#tags = tags;
    }

    const tags = RegexAstEncoder.#tags;

    return node.type !== undefined
      ? tags.type[node.type]
      : tags.kind[node.kind];
  }
}
