"use strict";

import {
  assert,
  assertBoxedError,
  assertTermRefused,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  identifierFixtures,
  inspectOptsFixture,
  sinon,
} from "../../support/helpers.mjs";

import Elixir_Inspect_List from "../../../../assets/js/elixir/inspect/list.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Client-only: it checks the document the hand port builds. The documents are compared with Elixir's in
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

    it("colors the delimiters and the items", () => {
      const opts = inspectOptsFixture({
        syntax_colors: Type.keywordList([
          [Type.atom("list"), Type.atom("red")],
          [Type.atom("number"), Type.atom("blue")],
        ]),
      });

      const result = inspect(
        Type.list([Type.integer(1), Type.integer(2)]),
        opts,
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "\x1b[31m[\x1b[0m\x1b[34m1\x1b[0m\x1b[31m,\x1b[0m \x1b[34m2\x1b[0m\x1b[31m]\x1b[0m",
      );
    });

    it("colors the keys of a keyword list", () => {
      const opts = inspectOptsFixture({
        syntax_colors: Type.keywordList([
          [Type.atom("atom"), Type.atom("green")],
        ]),
      });

      const result = inspect(
        Type.keywordList([[Type.atom("a"), Type.integer(1)]]),
        opts,
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "[\x1b[32ma:\x1b[0m 1]",
      );
    });

    it("raises for the color of a key before the one of its value", () => {
      const opts = inspectOptsFixture({
        syntax_colors: Type.keywordList([
          [Type.atom("atom"), Type.atom("pink")],
          [Type.atom("number"), Type.atom("brown")],
        ]),
      });

      assertBoxedError(
        () =>
          inspect(Type.keywordList([[Type.atom("a"), Type.integer(1)]]), opts),
        "ArgumentError",
        "invalid ANSI sequence specification: :pink",
      );
    });

    it("warns about char_lists before it raises for the color of the delimiters", () => {
      const previousIO = globalThis.Elixir_IO;
      const warn = sinon.stub();
      globalThis.Elixir_IO = {"warn/1": warn};

      try {
        const opts = inspectOptsFixture({
          char_lists: Type.atom("as_lists"),
          syntax_colors: Type.keywordList([
            [Type.atom("list"), Type.atom("pink")],
          ]),
        });

        assertBoxedError(
          () => inspect(Type.charlist("abc"), opts),
          "ArgumentError",
          "invalid ANSI sequence specification: :pink",
        );

        sinon.assert.calledOnce(warn);
      } finally {
        globalThis.Elixir_IO = previousIO;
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

    it("raises FunctionClauseError for a term of another type", () => {
      for (const term of [
        Type.atom("a"),
        ...Object.values(identifierFixtures()),
      ]) {
        const args = [term, Type.integer(4096)];

        assertTermRefused(
          "Inspect.List",
          inspect,
          [term, inspectOptsFixture()],
          {
            errorType: "FunctionClauseError",
            message: buildFunctionClauseErrorMsg(
              "List.ascii_printable?/2",
              args,
            ),
            frames: [
              ["List", "ascii_printable?", args],
              ["Inspect.List", "inspect", 2],
            ],
          },
        );
      }
    });

    it("raises FunctionClauseError for a term of another type when charlists aren't inferred", () => {
      const opts = inspectOptsFixture({charlists: Type.atom("as_lists")});

      for (const term of [
        Type.atom("a"),
        ...Object.values(identifierFixtures()),
      ]) {
        const args = [
          Type.bitstring("["),
          term,
          Type.bitstring("]"),
          opts,
          Interpreter.buildFunctionCapture(
            Type.alias("Inspect.Algebra"),
            Type.atom("to_doc_with_opts"),
            2,
          ),
          Type.keywordList([[Type.atom("separator"), Type.bitstring(",")]]),
        ];

        assertTermRefused("Inspect.List", inspect, [term, opts], {
          errorType: "FunctionClauseError",
          message: buildFunctionClauseErrorMsg(
            "Inspect.Algebra.container_doc_with_opts/6",
            args,
          ),
          frames: [
            ["Inspect.Algebra", "container_doc_with_opts", args],
            ["my_module", "my_fun", 1],
          ],
        });
      }
    });
  });
});
