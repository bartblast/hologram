/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

// Field kinds: a node or null, a list of nodes, a boolean written 0 or 1,
// a value written as is, or an array of enumerated strings written as
// their index in it.
const NODE = "node";
const LIST = "list";
const BOOL = "bool";
const VALUE = "value";

const QUANTIFIER_MODES = ["greedy", "lazy", "possessive"];

const ANCHOR_KINDS = [
  "lineStart",
  "lineEnd",
  "subjectStart",
  "subjectEnd",
  "subjectEndBeforeFinalNewline",
  "wordBoundary",
  "nonWordBoundary",
  "matchStart",
];

const LOOKAROUND_DIRECTIONS = ["ahead", "behind"];

const VERBS = ["accept", "commit", "fail", "mark", "prune", "skip", "then"];

// A node's tag is its index here. Nodes have a type, conditions a kind.
const NODE_SPECS = [
  ["type", "concatenation", [["items", LIST]]],
  ["type", "alternation", [["branches", LIST]]],
  [
    "type",
    "quantifier",
    [
      ["min", VALUE],
      ["max", VALUE],
      ["mode", QUANTIFIER_MODES],
      ["item", NODE],
    ],
  ],
  [
    "type",
    "class",
    [
      ["negated", BOOL],
      ["items", LIST],
    ],
  ],
  [
    "type",
    "range",
    [
      ["from", VALUE],
      ["to", VALUE],
    ],
  ],
  [
    "type",
    "shorthand",
    [
      ["letter", VALUE],
      ["negated", BOOL],
    ],
  ],
  [
    "type",
    "posixClass",
    [
      ["name", VALUE],
      ["negated", BOOL],
    ],
  ],
  [
    "type",
    "unicodeProperty",
    [
      ["name", VALUE],
      ["negated", BOOL],
    ],
  ],
  ["type", "anchor", [["kind", ANCHOR_KINDS]]],
  ["type", "dot", []],
  ["type", "notNewline", []],
  ["type", "newlineSequence", []],
  ["type", "graphemeCluster", []],
  ["type", "singleByte", []],
  ["type", "matchStartReset", []],
  ["type", "nonCapturingGroup", [["content", NODE]]],
  ["type", "branchResetGroup", [["content", NODE]]],
  [
    "type",
    "scriptRun",
    [
      ["atomic", BOOL],
      ["content", NODE],
    ],
  ],
  [
    "type",
    "optionGroup",
    [
      ["reset", BOOL],
      ["set", VALUE],
      ["unset", VALUE],
      ["content", NODE],
    ],
  ],
  [
    "type",
    "optionSetting",
    [
      ["reset", BOOL],
      ["set", VALUE],
      ["unset", VALUE],
    ],
  ],
  [
    "type",
    "lookaround",
    [
      ["direction", LOOKAROUND_DIRECTIONS],
      ["negated", BOOL],
      ["atomic", BOOL],
      ["content", NODE],
    ],
  ],
  [
    "type",
    "backreference",
    [
      ["number", VALUE],
      ["name", VALUE],
    ],
  ],
  [
    "type",
    "subroutine",
    [
      ["number", VALUE],
      ["name", VALUE],
    ],
  ],
  [
    "type",
    "conditional",
    [
      ["condition", NODE],
      ["yes", NODE],
      ["no", NODE],
    ],
  ],
  [
    "type",
    "verb",
    [
      ["verb", VERBS],
      ["name", VALUE],
    ],
  ],
  [
    "type",
    "startOption",
    [
      ["name", VALUE],
      ["value", VALUE],
    ],
  ],
  [
    "type",
    "group",
    [
      ["number", VALUE],
      ["name", VALUE],
      ["content", NODE],
    ],
  ],
  ["type", "atomicGroup", [["content", NODE]]],
  ["kind", "assertion", [["assertion", NODE]]],
  [
    "kind",
    "group",
    [
      ["number", VALUE],
      ["name", VALUE],
    ],
  ],
  ["kind", "define", []],
  [
    "kind",
    "recursion",
    [
      ["number", VALUE],
      ["name", VALUE],
    ],
  ],
  [
    "kind",
    "version",
    [
      ["gte", BOOL],
      ["major", VALUE],
      ["minor", VALUE],
    ],
  ],
];

const TAGS = {type: {}, kind: {}};

NODE_SPECS.forEach(([key, name], tag) => (TAGS[key][name] = tag));

// Writes parsed regexes (RegexParser's AST) as compact JSON text and reads
// them back. A node is [tag, ...fields] with trailing nulls dropped, and
// literals are strings that merge with their neighbours. Hologram.Regex.AstFormat
// writes the same text from the Elixir parser's AST, byte for byte.
export default class RegexAstFormat {
  static decode(text) {
    return RegexAstFormat.#decodeNode(JSON.parse(text));
  }

  static encode(ast) {
    return JSON.stringify(RegexAstFormat.#encodeNode(ast));
  }

  static #decodeFields(encoded) {
    const [keyName, typeName, fields] = NODE_SPECS[encoded[0]];
    const node = {[keyName]: typeName};

    fields.forEach(([fieldName, fieldKind], index) => {
      const value = index + 1 < encoded.length ? encoded[index + 1] : null;
      node[fieldName] = RegexAstFormat.#decodeValue(value, fieldKind);
    });

    return node;
  }

  static #decodeList(encoded) {
    return encoded.flatMap((item) =>
      typeof item === "string"
        ? RegexAstFormat.#literals(item)
        : [RegexAstFormat.#decodeFields(item)],
    );
  }

  // Decodes a + place: a string of one code point is a literal, any other
  // string a concatenation of literals.
  static #decodeNode(encoded) {
    if (encoded === null) return null;

    if (typeof encoded !== "string") {
      return RegexAstFormat.#decodeFields(encoded);
    }

    const literals = RegexAstFormat.#literals(encoded);

    return literals.length === 1
      ? literals[0]
      : {type: "concatenation", items: literals};
  }

  static #decodeValue(value, fieldKind) {
    if (value === null) return null;

    switch (fieldKind) {
      case NODE:
        return RegexAstFormat.#decodeNode(value);

      case LIST:
        return RegexAstFormat.#decodeList(value);

      case BOOL:
        return value === 1;

      case VALUE:
        return value;

      default:
        return fieldKind[value];
    }
  }

  static #encodeFields(node) {
    const tag =
      node.type !== undefined ? TAGS.type[node.type] : TAGS.kind[node.kind];

    const encoded = [tag];

    for (const [fieldName, fieldKind] of NODE_SPECS[tag][2]) {
      encoded.push(RegexAstFormat.#encodeValue(node[fieldName], fieldKind));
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
        encoded.push(RegexAstFormat.#encodeFields(node));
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

    return RegexAstFormat.#encodeFields(node);
  }

  static #encodeValue(value, fieldKind) {
    if (value === null) return null;

    switch (fieldKind) {
      case NODE:
        return RegexAstFormat.#encodeNode(value);

      case LIST:
        return RegexAstFormat.#encodeList(value);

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

  static #literals(string) {
    return Array.from(string, (char) => ({
      type: "literal",
      codePoint: char.codePointAt(0),
    }));
  }
}
