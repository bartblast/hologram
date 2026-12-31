"use strict";

import {
  assert,
  assertBoxedError,
  assertTermRefused,
  buildBadMapErrorMsg,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  identifierFixtures,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Map from "../../../../assets/js/elixir/inspect/map.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Inspector from "../../../../assets/js/inspector.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// The documents are also compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Map", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Map["inspect/2"];

    it("gives the document and the options with what is left of the limit", () => {
      const opts = inspectOptsFixture({limit: Type.integer(10)});
      const result = inspect(
        Type.map([[Type.atom("a"), Type.integer(1)]]),
        opts,
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "%{a: 1}",
      );

      assert.deepStrictEqual(
        Type.tupleGet(result, 1),
        inspectOptsFixture({limit: Type.integer(9)}),
      );
    });

    it("colors the delimiters, the keys and the values", () => {
      const opts = inspectOptsFixture({
        syntax_colors: Type.keywordList([
          [Type.atom("map"), Type.atom("red")],
          [Type.atom("atom"), Type.atom("green")],
          [Type.atom("number"), Type.atom("blue")],
        ]),
      });

      const result = inspect(
        Type.map([[Type.atom("a"), Type.integer(1)]]),
        opts,
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "\x1b[31m%{\x1b[0m\x1b[32ma:\x1b[0m \x1b[34m1\x1b[0m\x1b[31m}\x1b[0m",
      );
    });

    it("colors the arrow", () => {
      const opts = inspectOptsFixture({
        syntax_colors: Type.keywordList([[Type.atom("map"), Type.atom("red")]]),
      });

      const result = inspect(
        Type.map([[Type.integer(1), Type.integer(2)]]),
        opts,
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "\x1b[31m%{\x1b[0m1\x1b[31m => \x1b[0m2\x1b[31m}\x1b[0m",
      );
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [Type.map([[Type.atom("a"), Type.integer(1)]]), Type.list()];

      assertBoxedError(
        () => inspect(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Map.inspect/2", args),
      );
    });

    it("raises BadMapError for a term of another type", () => {
      for (const term of [
        Type.atom("a"),
        ...Object.values(identifierFixtures()),
      ]) {
        assertTermRefused(
          "Inspect.Map",
          inspect,
          [term, inspectOptsFixture()],
          {
            errorType: "BadMapError",
            message: buildBadMapErrorMsg(term),
            frames: [
              ["maps", "to_list", [term]],
              ["Inspect.Map", "inspect_as_map", 2],
            ],
          },
        );
      }
    });

    describe("query term", () => {
      let originalStructFromQueryTerm;

      beforeEach(() => {
        originalStructFromQueryTerm = Inspector.structFromQueryTerm;
      });

      afterEach(() => {
        Inspector.structFromQueryTerm = originalStructFromQueryTerm;
      });

      it("prints as the map of its struct", () => {
        Inspector.structFromQueryTerm = (term) =>
          Type.struct("Hologram.Query", [
            [Type.atom("entity"), Type.alias(term.entity)],
          ]);

        const opts = inspectOptsFixture({
          custom_options: Type.keywordList([
            [Type.atom("sort_maps"), Type.boolean(true)],
          ]),
        });

        const result = inspect({entity: "MyApp.Task"}, opts);

        assert.equal(
          InspectAlgebra.format(Type.tupleGet(result, 0), 80),
          "%{__struct__: Hologram.Query, entity: MyApp.Task}",
        );
      });
    });
  });
});
