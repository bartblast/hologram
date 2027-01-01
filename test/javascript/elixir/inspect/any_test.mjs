"use strict";

import {
  assert,
  assertBoxedError,
  defineInspectFixture,
  defineRuntimeGlobals,
  inspectOptsFixture,
  nativeRecordFixture,
  raiseWithFrames,
  sinon,
  withQueryTermFixture,
} from "../../support/helpers.mjs";

import Bitstring from "../../../../assets/js/bitstring.mjs";
import Elixir_Inspect_Any from "../../../../assets/js/elixir/inspect/any.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Inspector from "../../../../assets/js/inspector.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Client-only: it checks the document the hand port builds. The documents are compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.
describe("Elixir_Inspect_Any", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Any["inspect/2"];
    let undefineInspectFixture;

    // Goes deeper than a walk over a term does by recursion
    const nest = (term) => {
      for (let i = 0; i < 5000; ++i) term = Type.tuple([term]);
      return term;
    };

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

      assert.equal(
        Bitstring.toText(inspect(term, inspectOptsFixture())),
        Interpreter.inspect(term),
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

    it("prints a query term in another term as its struct in Erlang syntax", () => {
      const result = withQueryTermFixture(({term}) =>
        inspect(Type.list([term]), inspectOptsFixture()),
      );

      assert.equal(
        Bitstring.toText(result),
        "[#{'__struct__' => 'Elixir.Hologram.Query',cardinality => set,\n   entity => 'Elixir.MyApp.Task'}]",
      );
    });

    it("prints a deeply nested query term as its struct in Erlang syntax", () => {
      withQueryTermFixture(({struct, term}) => {
        assert.deepEqual(
          inspect(nest(term), inspectOptsFixture()),
          inspect(nest(struct), inspectOptsFixture()),
        );
      });
    });

    it("prints a nested query term whose struct is deeply nested in Erlang syntax", () => {
      withQueryTermFixture(({struct, term}) => {
        const deepStruct = Type.mapPut(
          struct,
          Type.atom("entity"),
          nest(Type.atom("a")),
        );

        // withQueryTermFixture() restores it
        Inspector.structFromQueryTerm = (value) =>
          value === term ? deepStruct : null;

        assert.deepEqual(
          inspect(Type.list([term]), inspectOptsFixture()),
          inspect(Type.list([deepStruct]), inspectOptsFixture()),
        );
      });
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

    it("prints a term that isn't a struct in Erlang syntax, whatever the options are", () => {
      for (const [term, expected] of [
        [Type.integer(1), "1"],
        [
          Type.map([[Type.atom("__struct__"), Type.integer(1)]]),
          "#{'__struct__' => 1}",
        ],
        [Type.bitstring("é"), '<<"é">>'],
      ]) {
        for (const opts of [inspectOptsFixture(), Type.list()]) {
          assert.equal(Bitstring.toText(inspect(term, opts)), expected);
        }
      }
    });

    it("gives the bytes of a term whose text isn't valid UTF-8", () => {
      assert.deepEqual(
        Array.from(
          Bitstring.toBytes(inspect(Type.atom("é"), inspectOptsFixture())),
        ),
        [233],
      );
    });
  });
});
