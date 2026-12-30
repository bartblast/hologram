"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_List from "../../../../assets/js/elixir/inspect/list.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// The documents are also compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_List", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_List["inspect/2"];

    it("gives the document and the options with what is left of the limit", () => {
      const opts = inspectOptsFixture({limit: Type.integer(10)});
      const result = inspect(
        Type.list([Type.integer(1), Type.integer(2)]),
        opts,
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "[1, 2]",
      );

      assert.deepStrictEqual(
        Type.tupleGet(result, 1),
        inspectOptsFixture({limit: Type.integer(8)}),
      );
    });

    it("colors the text", () => {
      for (const [term, key, text] of [
        [Type.list(), "list", "[]"],
        [Type.charlist("abc"), "charlist", '~c"abc"'],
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
      const args = [Type.list([Type.integer(1), Type.integer(2)]), Type.list()];

      assertBoxedError(
        () => inspect(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.List.inspect/2", args),
      );
    });
  });
});
