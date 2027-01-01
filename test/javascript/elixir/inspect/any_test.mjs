"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineInspectFixture,
  defineRuntimeGlobals,
  inspectOptsFixture,
  nativeRecordFixture,
  raiseWithFrames,
  sinon,
  withQueryTermFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Any from "../../../../assets/js/elixir/inspect/any.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Client-only: it checks the document the hand port builds. The documents are compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.
describe("Elixir_Inspect_Any", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Any["inspect/2"];
    let undefineInspectFixture;

    before(() => {
      undefineInspectFixture = defineInspectFixture({
        structFields: {
          "Aaa.Bbb": ["__exception__", "c", "a"],
          "Hologram.Query": ["entity", "cardinality"],
        },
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

    it("prints a query term as its struct", () => {
      const result = withQueryTermFixture(({term}) =>
        inspect(term, inspectOptsFixture()),
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "%Hologram.Query{entity: MyApp.Task, cardinality: :set}",
      );
    });

    // The compiled inspect_as_struct/4 refuses the options, not Inspect.Any.
    it("passes on wrong options with the struct of a query term", () => {
      const opts = Type.list();
      const result = Type.atom("my_result");

      const stub = sinon
        .stub(globalThis.Elixir_Inspect_Map, "inspect_as_struct/4")
        .returns(result);

      try {
        withQueryTermFixture(({struct, term}) => {
          assert.strictEqual(inspect(term, opts), result);
          sinon.assert.calledOnce(stub);

          const [passedStruct, name, , passedOpts] = stub.firstCall.args;

          assert.strictEqual(passedStruct, struct);
          assert.deepStrictEqual(name, Type.bitstring("Hologram.Query"));
          assert.strictEqual(passedOpts, opts);
        });
      } finally {
        stub.restore();
      }
    });

    it("raises FunctionClauseError for an object that isn't a query term", () => {
      withQueryTermFixture(({struct, term}) => {
        const object = {entity: 1};

        for (const [opts, boxedOpts] of [
          [inspectOptsFixture(), inspectOptsFixture()],
          [term, struct],
        ]) {
          const error = raiseWithFrames(() => inspect(object, opts));
          const [{module, function: name, arityOrArgs}] = error.stacktrace;

          assert.deepStrictEqual(
            [module, name, arityOrArgs],
            ["Inspect.Any", "inspect", Type.list([object, boxedOpts])],
          );
        }
      });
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
