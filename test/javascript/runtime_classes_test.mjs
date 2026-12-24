"use strict";

import {readFileSync} from "node:fs";

import {assert} from "./support/helpers.mjs";

import {Linter} from "../../assets/node_modules/eslint/lib/api.js";

// Returns the lines of the given source where a static member reads "this" or "super".
function boundLines(source) {
  const selector =
    ":matches(MethodDefinition, PropertyDefinition)[static=true] :matches(ThisExpression, Super)";

  const config = {
    languageOptions: {ecmaVersion: "latest", sourceType: "module"},
    linterOptions: {noInlineConfig: true},
    rules: {"no-restricted-syntax": ["error", selector]},
  };

  const messages = new Linter().verify(source, config);

  const parsingError = messages.find((message) => message.fatal);

  if (parsingError) {
    throw new Error(parsingError.message);
  }

  // The others are about the source's own ESLint comments.
  return messages
    .filter((message) => message.ruleId === "no-restricted-syntax")
    .map((message) => message.line);
}

// A bundle takes the static methods compiled code calls off their classes and calls them on their
// own (see Hologram.Compiler.Bytecode.SharedNames), so "this" would be undefined in them.
describe("runtime classes called by compiled code", () => {
  for (const file of [
    "bitstring",
    "errors/boxed_error",
    "interpreter",
    "type",
  ]) {
    it(`${file}.mjs has no static method that uses "this"`, () => {
      const url = new URL(`../../assets/js/${file}.mjs`, import.meta.url);

      assert.deepStrictEqual(boundLines(readFileSync(url, "utf8")), []);
    });
  }

  it('finds a static method that uses "this" or "super"', () => {
    const source = `
      class A {
        static a() { return A.b(); }
        static b() { return [1].map((x) => this.c(x)); }
        static async #c() { return super.c(); }
        static d = () => this.a();
        e() { return this.f; }
      }
    `;

    assert.deepStrictEqual(boundLines(source), [4, 5, 6]);
  });
});
