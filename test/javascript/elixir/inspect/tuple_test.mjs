"use strict";

import {
  assert,
  assertTermRefused,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  identifierFixtures,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import * as Elixir_Inspect_Tuple from "../../../../assets/js/elixir/inspect/tuple.mjs";
import Erlang_Maps from "../../../../assets/js/erlang/maps.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/inspect/tuple_test.exs
// Always update both together.
//
// More documents are compared with Elixir's in test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Tuple", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Tuple["inspect/2"];

    it("gives the document and the options with what is left of the limit", () => {
      const opts = inspectOptsFixture({limit: Type.integer(10)});
      const result = inspect(
        Type.tuple([Type.integer(1), Type.integer(2)]),
        opts,
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "{1, 2}",
      );

      assert.deepStrictEqual(
        Type.tupleGet(result, 1),
        inspectOptsFixture({limit: Type.integer(8)}),
      );
    });

    it("colors the delimiters and the items", () => {
      const opts = inspectOptsFixture({
        syntax_colors: Type.keywordList([
          [Type.atom("tuple"), Type.atom("red")],
          [Type.atom("number"), Type.atom("blue")],
        ]),
      });

      const result = inspect(
        Type.tuple([Type.integer(1), Type.integer(2)]),
        opts,
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "\x1b[31m{\x1b[0m\x1b[34m1\x1b[0m\x1b[31m,\x1b[0m \x1b[34m2\x1b[0m\x1b[31m}\x1b[0m",
      );
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [Type.bitstring("{"), Type.atom("tuple"), Type.list()];

      assertTermRefused(
        "Inspect.Tuple",
        inspect,
        [Type.tuple([Type.integer(1), Type.integer(2)]), Type.list()],
        {
          errorType: "FunctionClauseError",
          message: buildFunctionClauseErrorMsg(
            "Inspect.Algebra.color_doc/3",
            args,
          ),
          frames: [
            ["Inspect.Algebra", "color_doc", args],
            ["Inspect.Tuple", "inspect", 2],
          ],
        },
      );
    });

    it("raises FunctionClauseError for an %Inspect.Opts{} without a limit", () => {
      const opts = Erlang_Maps["remove/2"](
        Type.atom("limit"),
        inspectOptsFixture(),
      );

      const args = [
        Interpreter.buildFunctionCapture(
          Type.alias("Inspect.Algebra"),
          Type.atom("to_doc_with_opts"),
          2,
        ),
        Type.integer(1),
        opts,
      ];

      assertTermRefused(
        "Inspect.Tuple",
        inspect,
        [Type.tuple([Type.integer(1)]), opts],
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
    });

    it("raises ArgumentError for a term of another type", () => {
      for (const term of [
        Type.atom("a"),
        ...Object.values(identifierFixtures()),
      ]) {
        assertTermRefused(
          "Inspect.Tuple",
          inspect,
          [term, inspectOptsFixture()],
          {
            errorType: "ArgumentError",
            message: buildArgumentErrorMsg(1, "not a tuple"),
            frames: [
              ["erlang", "tuple_to_list", [term]],
              ["Inspect.Tuple", "inspect", 2],
            ],
          },
        );
      }
    });
  });
});
