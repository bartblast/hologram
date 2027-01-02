"use strict";

import {
  assert,
  assertBoxedError,
  assertTermRefused,
  buildFunctionClauseErrorMsg,
  buildKeyErrorMsg,
  defineRuntimeGlobals,
  inspectOptsFixture,
} from "../../../support/helpers.mjs";

import * as Elixir_Inspect_Hologram_Query from "../../../../../assets/js/elixir/inspect/hologram/query.mjs";
import Erlang_Maps from "../../../../../assets/js/erlang/maps.mjs";
import InspectAlgebra from "../../../../../assets/js/inspect_algebra.mjs";
import Interpreter from "../../../../../assets/js/interpreter.mjs";
import Type from "../../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/inspect/hologram/query_test.exs
// Always update both together.
//
// More documents are compared with Elixir's in test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Hologram_Query", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Hologram_Query["inspect/2"];

    const query = Type.struct("Hologram.Query", [
      [Type.atom("cardinality"), Type.atom("set")],
      [Type.atom("entity"), Type.alias("MyApp.Task")],
      [Type.atom("filter"), Type.list()],
      [Type.atom("include"), Type.map()],
      [Type.atom("skip"), Type.nil()],
      [Type.atom("sort"), Type.list()],
      [Type.atom("source"), Type.nil()],
      [Type.atom("take"), Type.integer(255)],
      [Type.atom("trust"), Type.boolean(false)],
    ]);

    it("gives only the document", () => {
      const opts = inspectOptsFixture({base: Type.atom("hex")});

      assert.equal(
        InspectAlgebra.format(inspect(query, opts), 80),
        "%Hologram.Query{entity: MyApp.Task, take: 0xFF}",
      );
    });

    it("colors only the values", () => {
      const opts = inspectOptsFixture({
        syntax_colors: Type.keywordList([
          [Type.atom("map"), Type.atom("red")],
          [Type.atom("atom"), Type.atom("green")],
          [Type.atom("number"), Type.atom("blue")],
        ]),
      });

      const result = inspect(query, opts);

      assert.equal(
        InspectAlgebra.format(result, 80),
        "%Hologram.Query{entity: \x1b[32mMyApp.Task\x1b[0m, take: \x1b[34m255\x1b[0m}",
      );
    });

    it("raises FunctionClauseError for options without a limit", () => {
      for (const opts of [
        Type.list(),
        Erlang_Maps["remove/2"](Type.atom("limit"), inspectOptsFixture()),
      ]) {
        const args = [
          Type.compiledFunction(
            Type.alias("Inspect.Hologram.Query"),
            "field_doc",
            2,
            1,
            0,
            [],
            Interpreter.PENDING_LAMBDA,
          ),
          Type.tuple([Type.atom("entity"), Type.alias("MyApp.Task")]),
          opts,
        ];

        assertTermRefused("Inspect.Hologram.Query", inspect, [query, opts], {
          errorType: "FunctionClauseError",
          message: buildFunctionClauseErrorMsg(
            "Inspect.Algebra.call_container_fun/3",
            args,
          ),
          frames: [
            ["Inspect.Algebra", "call_container_fun", args],
            ["Inspect.Algebra", "container_each", 5],
          ],
        });
      }
    });

    it("raises FunctionClauseError for options that are another map with a limit", () => {
      const limitOpts = (limit) =>
        Type.map([[Type.atom("limit"), Type.integer(limit)]]);

      const args = [Type.alias("MyApp.Task"), limitOpts(0)];

      assertBoxedError(
        () => inspect(query, limitOpts(1)),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Algebra.to_doc_with_opts/2", args),
      );
    });

    it("raises KeyError for a query without one of its fields", () => {
      const partialQuery = Erlang_Maps["remove/2"](Type.atom("trust"), query);

      assertBoxedError(
        () => inspect(partialQuery, inspectOptsFixture()),
        "KeyError",
        buildKeyErrorMsg(Type.atom("trust"), partialQuery),
      );
    });
  });
});
