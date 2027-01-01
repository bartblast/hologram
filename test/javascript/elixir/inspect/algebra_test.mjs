"use strict";

import {
  assert,
  assertBoxedError,
  assertTermRefused,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  inspectOptsFixture,
  withQueryTermFixture,
} from "../../support/helpers.mjs";

import * as Elixir_Inspect_Algebra from "../../../../assets/js/elixir/inspect/algebra.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/inspect/algebra_test.exs
// Always update both together.
//
// The layout itself is tested in test/javascript/inspect_algebra_test.mjs, and against Elixir in
// test/elixir/hologram/compiler/bytecode/differential/inspect_algebra_test.exs.

describe("Elixir_Inspect_Algebra", () => {
  describe("color_doc/3", () => {
    const colorDoc = Elixir_Inspect_Algebra["color_doc/3"];
    const key = Type.atom("atom");

    it("returns the document as it is without colors", () => {
      const doc = Type.bitstring("a");

      assert.strictEqual(colorDoc(doc, key, inspectOptsFixture()), doc);
    });

    it("colors the document with the color of the key", () => {
      const doc = Type.bitstring("a");

      const opts = inspectOptsFixture({
        syntax_colors: Type.keywordList([[key, Type.atom("red")]]),
      });

      assert.deepStrictEqual(
        colorDoc(doc, key, opts),
        InspectAlgebra.colorDoc(
          doc,
          key,
          Type.keywordList([[key, Type.atom("red")]]),
        ),
      );

      assert.deepStrictEqual(
        InspectAlgebra.format(colorDoc(doc, key, opts), Type.integer(80)),
        "\x1b[31ma\x1b[0m",
      );
    });

    it("raises FunctionClauseError for a term that isn't a document", () => {
      const args = [Type.integer(1), key, inspectOptsFixture()];

      assertBoxedError(
        () => colorDoc(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Algebra.color_doc/3", args),
      );
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [Type.bitstring("a"), key, Type.list()];

      assertBoxedError(
        () => colorDoc(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Algebra.color_doc/3", args),
      );
    });

    it("raises FunctionClauseError for an %Inspect.Opts{} without syntax_colors", () => {
      const args = [Type.bitstring("a"), key, Type.struct("Inspect.Opts", [])];

      assertBoxedError(
        () => colorDoc(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Algebra.color_doc/3", args),
      );
    });

    // Client-only: the server has no query terms, only their structs.
    it("refuses query terms with their structs in the error", () => {
      withQueryTermFixture(({struct, term}) => {
        for (const [args, boxedArgs] of [
          [
            [term, key, inspectOptsFixture()],
            [struct, key, inspectOptsFixture()],
          ],
          [
            [Type.bitstring("a"), key, term],
            [Type.bitstring("a"), key, struct],
          ],
        ]) {
          assertTermRefused("Inspect.Algebra", colorDoc, args, {
            functionName: "color_doc",
            errorType: "FunctionClauseError",
            message: buildFunctionClauseErrorMsg(
              "Inspect.Algebra.color_doc/3",
              boxedArgs,
            ),
            frames: [
              ["Inspect.Algebra", "color_doc", boxedArgs],
              ["my_module", "my_fun", 1],
            ],
          });
        }
      });
    });
  });

  describe("format/2", () => {
    const format = Elixir_Inspect_Algebra["format/2"];
    const {concat, glue, group} = InspectAlgebra;
    const text = Type.bitstring;

    it("gives one binary without a collapse", () => {
      const doc = group(glue(text("a"), " ", text("b")));

      assert.deepStrictEqual(format(doc, Type.integer(80)), text("a b"));
      assert.deepStrictEqual(format(doc, Type.integer(1)), text("a\nb"));
      assert.deepStrictEqual(format(doc, Type.atom("infinity")), text("a b"));
    });

    it("gives a list with a collapse", () => {
      const collapse = Type.tuple([Type.atom("doc_collapse"), Type.integer(1)]);
      const line = Type.atom("doc_line");
      const doc = concat(collapse, concat(line, concat(line, text("a"))));

      assert.deepStrictEqual(
        format(doc, Type.integer(80)),
        Type.list([text(""), text("\n"), text(""), text("a")]),
      );
    });

    it("raises FunctionClauseError for a width that isn't one", () => {
      const args = [text("a"), Type.integer(-1)];

      assertBoxedError(
        () => format(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Algebra.format/2", args),
      );
    });
  });

  describe("to_doc/2", () => {
    const toDoc = Elixir_Inspect_Algebra["to_doc/2"];

    it("gives the document of the term", () => {
      const opts = inspectOptsFixture({base: Type.atom("hex")});

      assert.deepStrictEqual(
        toDoc(Type.integer(255), opts),
        Type.bitstring("0xFF"),
      );
    });
  });

  describe("to_doc_with_opts/2", () => {
    const toDocWithOpts = Elixir_Inspect_Algebra["to_doc_with_opts/2"];

    it("gives the given options back when nothing counts against the limit", () => {
      const opts = inspectOptsFixture();
      const result = toDocWithOpts(Type.integer(1), opts);

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.bitstring("1"));
      assert.strictEqual(Type.tupleGet(result, 1), opts);
    });

    it("gives the options with what is left of the limit", () => {
      const opts = inspectOptsFixture({limit: Type.integer(10)});
      const term = Type.list([Type.integer(1), Type.integer(2)]);

      assert.deepStrictEqual(
        Type.tupleGet(toDocWithOpts(term, opts), 1),
        inspectOptsFixture({limit: Type.integer(8)}),
      );

      // The options given stay as they were
      assert.deepStrictEqual(
        opts,
        inspectOptsFixture({limit: Type.integer(10)}),
      );
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [Type.integer(1), Type.list()];

      assertBoxedError(
        () => toDocWithOpts(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Algebra.to_doc_with_opts/2", args),
      );
    });

    // Client-only: the server has no query terms, only their structs.
    it("refuses query terms with their structs in the error", () => {
      withQueryTermFixture(({struct, term}) => {
        for (const [args, boxedArgs] of [
          [
            [term, Type.list()],
            [struct, Type.list()],
          ],
          [
            [Type.integer(1), term],
            [Type.integer(1), struct],
          ],
        ]) {
          assertTermRefused("Inspect.Algebra", toDocWithOpts, args, {
            functionName: "to_doc_with_opts",
            errorType: "FunctionClauseError",
            message: buildFunctionClauseErrorMsg(
              "Inspect.Algebra.to_doc_with_opts/2",
              boxedArgs,
            ),
            frames: [
              ["Inspect.Algebra", "to_doc_with_opts", boxedArgs],
              ["my_module", "my_fun", 1],
            ],
          });
        }
      });
    });
  });
});
