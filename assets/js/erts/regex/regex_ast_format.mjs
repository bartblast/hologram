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

const CLASS_OPERATORS = ["and", "or", "subtract", "xor", "not"];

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
      ["lengths", VALUE],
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
  [
    "type",
    "classOperation",
    [
      ["operator", CLASS_OPERATORS],
      ["operands", LIST],
    ],
  ],
];

// Reads parsed regexes (RegexParser's AST) from the compact JSON that
// RegexAstEncoder writes. A node is [tag, ...fields] with trailing nulls
// dropped, and literals are strings that merge with their neighbours.
// Hologram.Regex.AstFormat writes the same text from the Elixir parser's AST,
// byte for byte.
export default class RegexAstFormat {
  static FIELD_KINDS = {BOOL, LIST, NODE, VALUE};
  static NODE_SPECS = NODE_SPECS;

  // The version of the text, written into the client's form of an exported
  // regex, so that a client with another version compiles the source instead
  // of reading the text. Four printable digits.
  //
  // Raise it whenever text written before the change would be read wrong or
  // not at all after it, or the other way round. A new node or enum value
  // counts. A page without the regex compiler can't import a regex of another
  // version, so whoever raises it decides again whether the engine should keep
  // a reader for the old one.
  //
  // WARNING: must equal Hologram.Regex.AstFormat.version/0.
  static VERSION = "0001";

  // Takes the value the JSON text parses to, since a regex can arrive as part
  // of a bigger JSON text. Throws when the value is not a parsed regex. Field
  // values written as is aren't checked.
  static decode(encoded) {
    return RegexAstFormat.#decodeNode(encoded);
  }

  static #decodeFields(encoded) {
    const [keyName, typeName, fields] = NODE_SPECS[encoded[0]];
    const node = {[keyName]: typeName};

    fields.forEach(([fieldName, fieldKind], index) => {
      const value = index + 1 < encoded.length ? encoded[index + 1] : null;

      // The only node that can be missing is a conditional's no branch
      if (value === null && fieldKind !== VALUE && fieldName !== "no") {
        throw new Error(`no ${fieldName} in regex AST node: ${typeName}`);
      }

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
        if (fieldKind[value] === undefined) {
          throw new Error(`unknown regex AST value: ${value}`);
        }

        return fieldKind[value];
    }
  }

  static #literals(string) {
    return Array.from(string, (char) => ({
      type: "literal",
      codePoint: char.codePointAt(0),
    }));
  }
}
