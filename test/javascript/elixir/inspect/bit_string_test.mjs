"use strict";

import {
  assert,
  assertBoxedError,
  assertTermRefused,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  identifierFixtures,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_BitString from "../../../../assets/js/elixir/inspect/bit_string.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Client-only: it checks the document the hand port builds. The documents are compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.
describe("Elixir_Inspect_BitString", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_BitString["inspect/2"];

    it("gives the document and the options with what is left of the limit", () => {
      const opts = inspectOptsFixture({limit: Type.integer(10)});
      const result = inspect(Type.bitstring([1, 0, 1]), opts);

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "<<5::size(3)>>",
      );

      assert.deepStrictEqual(
        Type.tupleGet(result, 1),
        inspectOptsFixture({limit: Type.integer(9)}),
      );
    });

    it("colors the text", () => {
      for (const [term, text] of [
        [Type.bitstring("abc"), '"abc"'],
        [Type.bitstring(""), '""'],
      ]) {
        const opts = inspectOptsFixture({
          syntax_colors: Type.keywordList([
            [Type.atom("string"), Type.atom("red")],
          ]),
        });

        assert.equal(
          InspectAlgebra.format(inspect(term, opts), 80),
          `\x1b[31m${text}\x1b[0m`,
        );
      }
    });

    it("colors an empty binary that isn't printed as a string", () => {
      const opts = inspectOptsFixture({
        binaries: Type.atom("as_binaries"),
        syntax_colors: Type.keywordList([
          [Type.atom("binary"), Type.atom("red")],
        ]),
      });

      assert.equal(
        InspectAlgebra.format(inspect(Type.bitstring(""), opts), 80),
        "\x1b[31m<<>>\x1b[0m",
      );
    });

    it("colors the delimiters and the numbers", () => {
      const opts = inspectOptsFixture({
        syntax_colors: Type.keywordList([
          [Type.atom("binary"), Type.atom("red")],
          [Type.atom("number"), Type.atom("blue")],
        ]),
      });

      const result = inspect(
        Type.bitstring([1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1]),
        opts,
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "\x1b[31m<<\x1b[0m\x1b[34m255\x1b[0m, \x1b[34m5\x1b[0m::size(3)\x1b[31m>>\x1b[0m",
      );
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [Type.bitstring([1, 0, 1]), Type.list()];

      assertBoxedError(
        () => inspect(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.BitString.inspect/2", args),
      );
    });

    it("raises ArgumentError for a term of another type", () => {
      for (const [limit, functionName] of [
        [0, "byte_size"],
        [200, "bit_size"],
      ]) {
        const opts = inspectOptsFixture({limit: Type.integer(limit)});

        for (const term of [
          Type.atom("a"),
          ...Object.values(identifierFixtures()),
        ]) {
          assertTermRefused("Inspect.BitString", inspect, [term, opts], {
            errorType: "ArgumentError",
            message: buildArgumentErrorMsg(1, "not a bitstring"),
            frames: [
              ["erlang", functionName, [term]],
              ["Inspect.BitString", "inspect_bitstring", 2],
            ],
          });
        }
      }
    });
  });
});
