"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Algebra from "../../../../assets/js/elixir/inspect/algebra.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// The layout itself is tested in test/javascript/inspect_algebra_test.mjs, and against Elixir in
// test/elixir/hologram/compiler/bytecode/differential/inspect_algebra_test.exs.

describe("Elixir_Inspect_Algebra", () => {
  describe("format/2", () => {
    const format = Elixir_Inspect_Algebra["format/2"];
    const {concat, glue, group} = InspectAlgebra;
    const text = Type.bitstring;

    it("gives one binary without a collapse", () => {
      const doc = group(glue(text("a"), " ", text("b")));

      assert.deepStrictEqual(format(doc, Type.integer(80)), text("a b"));
      assert.deepStrictEqual(format(doc, Type.integer(1)), text("a\nb"));
      assert.deepStrictEqual(format(doc, Type.atom("infinity")), text("a b"));
    });

    it("gives a list with a collapse", () => {
      const collapse = Type.tuple([Type.atom("doc_collapse"), Type.integer(1)]);
      const line = Type.atom("doc_line");
      const doc = concat(collapse, concat(line, concat(line, text("a"))));

      assert.deepStrictEqual(
        format(doc, Type.integer(80)),
        Type.list([text(""), text("\n"), text(""), text("a")]),
      );
    });

    it("raises FunctionClauseError for a width that isn't one", () => {
      const args = [text("a"), Type.integer(-1)];

      assertBoxedError(
        () => format(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Algebra.format/2", args),
      );
    });
  });
});
