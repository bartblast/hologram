"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  buildKeyErrorMsg,
  defineRuntimeGlobals,
  inspectOptsFixture,
} from "../../../support/helpers.mjs";

import Elixir_Inspect_Hologram_Query from "../../../../../assets/js/elixir/inspect/hologram/query.mjs";
import Erlang_Maps from "../../../../../assets/js/erlang/maps.mjs";
import InspectAlgebra from "../../../../../assets/js/inspect_algebra.mjs";
import Type from "../../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Client-only: it checks the document the hand port builds. The documents are compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.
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

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [query, Type.list()];

      assertBoxedError(
        () => inspect(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Hologram.Query.inspect/2", args),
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
