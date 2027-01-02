"use strict";

import {
  assert,
  assertTermRefused,
  buildBadMapErrorMsg,
  buildFunctionClauseErrorMsg,
  buildKeyErrorMsg,
  defineRuntimeGlobals,
  identifierFixtures,
  inspectOptsFixture,
  withQueryTermFixture,
} from "../../support/helpers.mjs";

import * as Elixir_Inspect_Map from "../../../../assets/js/elixir/inspect/map.mjs";
import Erlang_Maps from "../../../../assets/js/erlang/maps.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/inspect/map_test.exs
// Always update both together.
//
// More documents are compared with Elixir's in test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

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

    it("raises BadMapError for options that aren't a map", () => {
      for (const term of [Type.map(), Type.atom("a")]) {
        for (const opts of [Type.nil(), Type.list()]) {
          assertTermRefused("Inspect.Map", inspect, [term, opts], {
            errorType: "BadMapError",
            message: buildBadMapErrorMsg(opts),
            frames: [
              ["Inspect.Map", "inspect_as_map", 2],
              ["my_module", "my_fun", 1],
            ],
          });
        }
      }
    });

    it("raises KeyError for a map without the custom options", () => {
      const opts = Type.map();

      assertTermRefused("Inspect.Map", inspect, [Type.map(), opts], {
        errorType: "KeyError",
        message: buildKeyErrorMsg(Type.atom("custom_options"), opts),
        frames: [
          ["Inspect.Map", "inspect_as_map", 2],
          ["my_module", "my_fun", 1],
        ],
      });
    });

    it("raises FunctionClauseError for options that are another map with the custom options", () => {
      const opts = Type.map([[Type.atom("custom_options"), Type.list()]]);

      for (const [key, text, caller] of [
        [Type.atom("a"), "%{", ["Inspect.Map", "map_container_doc", 4]],
        [Type.integer(1), " => ", ["Inspect.Map", "inspect_as_map", 2]],
      ]) {
        const term = Type.map([[key, Type.integer(1)]]);
        const args = [Type.bitstring(text), Type.atom("map"), opts];

        assertTermRefused("Inspect.Map", inspect, [term, opts], {
          errorType: "FunctionClauseError",
          message: buildFunctionClauseErrorMsg(
            "Inspect.Algebra.color_doc/3",
            args,
          ),
          frames: [["Inspect.Algebra", "color_doc", args], caller],
        });
      }
    });

    it("raises FunctionClauseError for an %Inspect.Opts{} without a limit", () => {
      const opts = Erlang_Maps["remove/2"](
        Type.atom("limit"),
        inspectOptsFixture(),
      );

      for (const [key, itemFun] of [
        [
          Type.atom("a"),
          Interpreter.buildFunctionCapture(
            Type.alias("Inspect.List"),
            Type.atom("keyword"),
            2,
          ),
        ],
        [
          Type.integer(2),
          Type.compiledFunction(
            Type.alias("Inspect.Map"),
            "-inspect_as_map/2-fun-0-",
            2,
            0,
            0,
            [Type.bitstring(" => ")],
            Interpreter.PENDING_LAMBDA,
          ),
        ],
      ]) {
        const args = [itemFun, Type.tuple([key, Type.integer(1)]), opts];

        assertTermRefused(
          "Inspect.Map",
          inspect,
          [Type.map([[key, Type.integer(1)]]), opts],
          {
            errorType: "FunctionClauseError",
            message: buildFunctionClauseErrorMsg(
              "Inspect.Algebra.call_container_fun/3",
              args,
            ),
            frames: [
              ["Inspect.Algebra", "call_container_fun", args],
              ["Inspect.Algebra", "container_each", 5],
            ],
          },
        );
      }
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

    // Client-only: the server has no query terms, only their structs.
    it("prints a query term as the map of its struct", () => {
      const opts = inspectOptsFixture({
        custom_options: Type.keywordList([
          [Type.atom("sort_maps"), Type.boolean(true)],
        ]),
      });

      const result = withQueryTermFixture(({term}) => inspect(term, opts));

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "%{__struct__: Hologram.Query, cardinality: :set, entity: MyApp.Task}",
      );
    });
  });
});
