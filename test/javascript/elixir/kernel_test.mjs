import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineInspectFixture,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import * as Elixir_Kernel from "../../../assets/js/elixir/kernel.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/kernel_test.exs
// Always update both together.

describe("Elixir_Kernel", () => {
  describe("inspect/1", () => {
    const inspect = Elixir_Kernel["inspect/1"];

    it("delegates to inspect/2", () => {
      const result = inspect(Type.boolean(true));
      assert.deepStrictEqual(result, Type.bitstring("true"));
    });
  });

  // Also see the consistency tests in test/javascript/ex_js_consistency/interpreter/inspect_test.mjs
  describe("inspect/2", () => {
    const inspect = Elixir_Kernel["inspect/2"];

    it("follows the options", () => {
      const term = Type.map([
        [Type.atom("b"), Type.integer(2)],
        [Type.atom("a"), Type.integer(1)],
      ]);

      const opts = Type.keywordList([
        [
          Type.atom("custom_options"),
          Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
        ],
      ]);

      const result = inspect(term, opts);
      const expected = Type.bitstring("%{a: 1, b: 2}");

      assert.deepStrictEqual(result, expected);
    });

    it("colors the text", () => {
      const opts = Type.keywordList([
        [
          Type.atom("syntax_colors"),
          Type.keywordList([
            [Type.atom("number"), Type.atom("blue")],
            [Type.atom("tuple"), Type.atom("red")],
          ]),
        ],
      ]);

      const result = inspect(
        Type.tuple([Type.atom("a"), Type.integer(1)]),
        opts,
      );

      const expected = Type.bitstring(
        "\x1b[31m{\x1b[0m:a\x1b[31m,\x1b[0m \x1b[34m1\x1b[0m\x1b[31m}\x1b[0m",
      );

      assert.deepStrictEqual(result, expected);
    });

    it("prints a struct with its implementation", () => {
      const undefineInspectFixture = defineInspectFixture();

      try {
        const opts = Type.keywordList([[Type.atom("base"), Type.atom("hex")]]);
        const result = inspect(Type.range(10, 20, 1), opts);

        assert.deepStrictEqual(result, Type.bitstring("0xA..0x14"));
      } finally {
        undefineInspectFixture();
      }
    });

    it("raises FunctionClauseError if the options aren't a list", () => {
      assertBoxedError(
        () => inspect(Type.integer(1), Type.atom("abc")),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Kernel.inspect/2", [
          Type.integer(1),
          Type.atom("abc"),
        ]),
      );
    });
  });
});
