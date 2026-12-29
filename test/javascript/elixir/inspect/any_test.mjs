"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineInspectFixture,
  defineRuntimeGlobals,
  inspectOptsFixture,
  nativeRecordFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Any from "../../../../assets/js/elixir/inspect/any.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// The documents are also compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Any", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Any["inspect/2"];
    let undefineInspectFixture;

    before(() => {
      undefineInspectFixture = defineInspectFixture({
        structFields: {"Aaa.Bbb": ["__exception__", "c", "a"]},
      });
    });

    after(() => {
      undefineInspectFixture();
    });

    it("gives the document and the options with what is left of the limit", () => {
      const term = Type.struct("Aaa.Bbb", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("c"), Type.integer(2)],
      ]);

      const result = inspect(
        term,
        inspectOptsFixture({limit: Type.integer(10)}),
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "%Aaa.Bbb{c: 2, a: 1}",
      );

      assert.isTrue(
        Interpreter.isStrictlyEqual(
          Type.mapGet(Type.tupleGet(result, 1), Type.atom("limit")),
          Type.integer(8),
        ),
      );
    });

    it("gives only the document of a native record", () => {
      const term = nativeRecordFixture();

      assert.deepStrictEqual(
        inspect(term, inspectOptsFixture()),
        Type.bitstring(Interpreter.inspect(term)),
      );
    });

    it("raises UndefinedFunctionError for a type whose field names the client doesn't have", () => {
      assertBoxedError(
        () => inspect(Type.struct("Aaa.Ccc", []), inspectOptsFixture()),
        "UndefinedFunctionError",
        "function Aaa.Ccc.__info__/1 is undefined (module Aaa.Ccc is not available)",
      );
    });

    it("raises FunctionClauseError for a term that isn't a struct", () => {
      for (const term of [
        Type.integer(1),
        Type.map([[Type.atom("__struct__"), Type.integer(1)]]),
      ]) {
        const args = [term, inspectOptsFixture()];

        assertBoxedError(
          () => inspect(...args),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("Inspect.Any.inspect/2", args),
        );
      }
    });
  });
});
