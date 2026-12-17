"use strict";

import {RuleTester} from "../../../assets/node_modules/eslint/lib/api.js";

import rule from "../../../assets/eslint/no_term_field_access.mjs";

const ruleTester = new RuleTester({
  languageOptions: {ecmaVersion: "latest", sourceType: "module"},
});

function fieldError(name) {
  return {messageId: "field", data: {name}};
}

const literalError = {messageId: "literal"};

ruleTester.run("no-term-field-access", rule, {
  valid: [
    // Fun, PID, port and reference fields
    "x.node",
    "x.segments",
    "x.origin",
    "x.arity",
    "x.clauses",
    "x.context",
    "const {node} = pid",

    // A class's own fields
    "class A { m() { return this.value; } }",
    "class A { m() { this.data = 1; } }",
    "class A extends B { m() { return super.type; } }",
    "class A { #data; m(x) { return x.#data; } }",

    // Keys that aren't a string literal
    "x[key]",
    "x[`data`]",

    "Type.listToArray(list)",
    "Type.nativeRecordValues(record)",

    // Calls to the accessor modules
    "Bitstring.leftoverBitCount(b)",
    'import Bitstring from "./bitstring.mjs"; Bitstring.leftoverBitCount(b)',
    'import Type from "./type.mjs"; function f() { return Type.typeOf(x); }',
    "Type.typeOf(x)",
    '"data" in x',

    // Object literals that aren't terms
    "({data: 1, value: 2})",
    '({type: "match_placeholder"})',
    '({type: "map"})',
    'Type.bitstringSegment(x, {type: "integer", size})',
    '({kind: "scalar", type: "float"})',
    "({type: `map`, data})",
  ],

  invalid: [
    {code: "list.data", errors: [fieldError("data")]},
    {code: "x.value", errors: [fieldError("value")]},
    {code: "x.isProper", errors: [fieldError("isProper")]},
    {code: "x.type", errors: [fieldError("type")]},
    {code: "x.bytes", errors: [fieldError("bytes")]},
    {code: "x.text", errors: [fieldError("text")]},
    {code: "x.leftoverBitCount", errors: [fieldError("leftoverBitCount")]},
    {code: "x.bitOffset", errors: [fieldError("bitOffset")]},
    {code: "x.hex", errors: [fieldError("hex")]},
    {code: "x.recordDefinition", errors: [fieldError("recordDefinition")]},
    {code: "x.fieldValues", errors: [fieldError("fieldValues")]},
    {code: "x.cellHead", errors: [fieldError("cellHead")]},
    {code: "x.cellTail", errors: [fieldError("cellTail")]},
    {code: "x.itemCount", errors: [fieldError("itemCount")]},
    {
      code: "const {recordDefinition, fieldValues} = record",
      errors: [fieldError("recordDefinition"), fieldError("fieldValues")],
    },
    {code: "list?.data", errors: [fieldError("data")]},
    {code: 'tuple["data"]', errors: [fieldError("data")]},
    {code: "term.data = x", errors: [fieldError("data")]},
    {code: "term.value++", errors: [fieldError("value")]},
    {code: "delete x.data", errors: [fieldError("data")]},
    {code: 'x?.["data"]', errors: [fieldError("data")]},
    {code: "({data} = x)", errors: [fieldError("data")]},
    {
      code: "const {bytes, leftoverBitCount} = term",
      errors: [fieldError("bytes"), fieldError("leftoverBitCount")],
    },
    {code: "({value}) => value", errors: [fieldError("value")]},
    {code: "for (const {data} of xs) {}", errors: [fieldError("data")]},
    {code: 'const {"data": d} = x', errors: [fieldError("data")]},
    {code: 'const {["data"]: d} = x', errors: [fieldError("data")]},
    {code: "tuple.data[1]", errors: [fieldError("data")]},
    {code: "b.leftoverBitCount", errors: [fieldError("leftoverBitCount")]},
    {code: "Type.list().data", errors: [fieldError("data")]},
    {
      code: "function read(Type) { return Type.data; }",
      errors: [fieldError("data")],
    },
    {
      code: "const Bitstring = term; Bitstring.leftoverBitCount",
      errors: [fieldError("leftoverBitCount")],
    },
    {
      code: 'import Type from "./type.mjs"; function f() { const Type = x; return Type.value; }',
      errors: [fieldError("value")],
    },

    {code: '({type: "map", data})', errors: [literalError]},
    {code: '({"type": "map", data})', errors: [literalError]},
    {code: '({["type"]: "map", data})', errors: [literalError]},
    {code: '({type: "atom", value: "x"})', errors: [literalError]},
    {code: '({type: "pid", node, segments, origin})', errors: [literalError]},
    {
      code: '({type: "native_record", recordDefinition, fieldValues})',
      errors: [literalError],
    },
    {code: '({type: "list", cellHead, cellTail})', errors: [literalError]},
  ],
});
