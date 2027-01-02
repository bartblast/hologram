"use strict";

import {
  assert,
  assertTermRefused,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  identifierFixtures,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import * as Elixir_Inspect_Atom from "../../../../assets/js/elixir/inspect/atom.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/inspect/atom_test.exs
// Always update both together.
//
// More documents are compared with Elixir's in test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Atom", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Atom["inspect/2"];

    it("gives the text", () => {
      assert.deepStrictEqual(
        inspect(Type.atom("a b"), inspectOptsFixture()),
        Type.bitstring(':"a b"'),
      );
    });

    it("colors the text", () => {
      for (const [term, key, text] of [
        [Type.atom("a b"), "atom", ':"a b"'],
        [Type.boolean(true), "boolean", "true"],
        [Type.boolean(false), "boolean", "false"],
        [Type.nil(), "nil", "nil"],
      ]) {
        const opts = inspectOptsFixture({
          syntax_colors: Type.keywordList([[Type.atom(key), Type.atom("red")]]),
        });

        assert.equal(
          InspectAlgebra.format(inspect(term, opts), 80),
          `\x1b[31m${text}\x1b[0m`,
        );
      }
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [Type.bitstring(':"a b"'), Type.atom("atom"), Type.list()];

      assertTermRefused(
        "Inspect.Atom",
        inspect,
        [Type.atom("a b"), Type.list()],
        {
          errorType: "FunctionClauseError",
          message: buildFunctionClauseErrorMsg(
            "Inspect.Algebra.color_doc/3",
            args,
          ),
          frames: [
            ["Inspect.Algebra", "color_doc", args],
            ["my_module", "my_fun", 1],
          ],
        },
      );
    });

    it("raises FunctionClauseError for a term of another type", () => {
      for (const term of [
        Type.integer(1),
        ...Object.values(identifierFixtures()),
      ]) {
        const args = [Type.atom("literal"), term, Type.list()];

        assertTermRefused(
          "Inspect.Atom",
          inspect,
          [term, inspectOptsFixture()],
          {
            errorType: "FunctionClauseError",
            message: buildFunctionClauseErrorMsg("Macro.inspect_atom/3", args),
            frames: [
              ["Macro", "inspect_atom", args],
              ["Inspect.Atom", "inspect", 2],
            ],
          },
        );
      }
    });
  });
});
