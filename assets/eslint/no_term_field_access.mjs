"use strict";

// Reports direct access to term fields outside the modules that own the term storage (type.mjs and
// bitstring.mjs), and terms built as object literals, so that code goes through the Type and
// Bitstring functions and keeps working when the storage changes.
//
// The rule is syntactic: it can't tell whether the receiver is a term. Mark a read of something
// that isn't a term, like event.data or an AST node.type, with an eslint-disable comment.

// Fields whose names are specific to the term storage. Fun, PID, port and reference fields
// (node, segments, arity, ...) are too generic to report as field accesses.
const BANNED_FIELDS = new Set([
  "bitOffset",
  "bytes",
  "cellHead",
  "cellTail",
  "data",
  "fieldValues",
  "hex",
  "isProper",
  "itemCount",
  "leftoverBitCount",
  "recordDefinition",
  "text",
  "type",
  "value",
]);

// The term types, as in TERM_TYPES in type.mjs.
const TERM_TYPES = new Set([
  "anonymous_function",
  "atom",
  "bitstring",
  "float",
  "integer",
  "list",
  "map",
  "native_record",
  "pid",
  "port",
  "reference",
  "tuple",
]);

// The fields a term constructor in type.mjs or bitstring.mjs sets besides type, without the fun's
// name, which is too generic and never the only one a fun has. An object literal with a term type
// and one of these is a term built by hand; a term type alone isn't, since segment modifiers and
// model attribute definitions also carry a type.
const TERM_FIELDS = new Set([
  ...BANNED_FIELDS,
  "arity",
  "capturedFunction",
  "capturedModule",
  "clauses",
  "context",
  "creation",
  "idWords",
  "node",
  "origin",
  "segments",
  "uniq",
]);

TERM_FIELDS.delete("type");

function keyName(node) {
  if (!node.computed && node.key.type === "Identifier") {
    return node.key.name;
  }

  if (node.key.type === "Literal" && typeof node.key.value === "string") {
    return node.key.value;
  }

  return null;
}

function memberName(node) {
  if (!node.computed && node.property.type === "Identifier") {
    return node.property.name;
  }

  if (
    node.computed &&
    node.property.type === "Literal" &&
    typeof node.property.value === "string"
  ) {
    return node.property.value;
  }

  return null;
}

function isTermLiteral(node) {
  let hasTermType = false;
  let hasTermField = false;

  for (const property of node.properties) {
    if (property.type !== "Property") {
      continue;
    }

    const name = keyName(property);

    if (
      name === "type" &&
      property.value.type === "Literal" &&
      TERM_TYPES.has(property.value.value)
    ) {
      hasTermType = true;
    } else if (TERM_FIELDS.has(name)) {
      hasTermField = true;
    }
  }

  return hasTermType && hasTermField;
}

// Whether the node is the name Type or Bitstring bound to the accessor module: an import, or no
// binding in the file at all (a global).
function isAccessorModule(node, context) {
  if (
    node.type !== "Identifier" ||
    (node.name !== "Type" && node.name !== "Bitstring")
  ) {
    return false;
  }

  for (
    let scope = context.sourceCode.getScope(node);
    scope;
    scope = scope.upper
  ) {
    const variable = scope.set.get(node.name);

    if (variable && variable.defs.length > 0) {
      return variable.defs.every((def) => def.type === "ImportBinding");
    }
  }

  return true;
}

export default {
  meta: {
    type: "problem",
    docs: {
      description:
        "Disallow direct access to term fields outside type.mjs and bitstring.mjs",
    },
    messages: {
      field:
        'Term field "{{name}}" accessed directly. Use the Type or Bitstring accessors, or mark a read of something that isn\'t a term with an eslint-disable comment.',
      literal:
        "Term built as an object literal. Build it with the Type or Bitstring functions.",
    },
    schema: [],
  },

  create(context) {
    return {
      MemberExpression(node) {
        if (
          node.object.type === "ThisExpression" ||
          node.object.type === "Super"
        ) {
          return;
        }

        // Type and Bitstring are the accessor modules, not terms, so a call like
        // Bitstring.leftoverBitCount(b) is the accessor, not a field read. A local binding with
        // the same name, like a parameter called Type, shadows the module and gets no pass.
        if (isAccessorModule(node.object, context)) {
          return;
        }

        const name = memberName(node);

        if (BANNED_FIELDS.has(name)) {
          context.report({
            node: node.property,
            messageId: "field",
            data: {name},
          });
        }
      },

      ObjectExpression(node) {
        if (isTermLiteral(node)) {
          context.report({node, messageId: "literal"});
        }
      },

      "ObjectPattern > Property"(node) {
        const name = keyName(node);

        if (BANNED_FIELDS.has(name)) {
          context.report({node: node.key, messageId: "field", data: {name}});
        }
      },
    };
  },
};
