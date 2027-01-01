"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Code from "../../../assets/js/erlang/code.mjs";
import Erlang_Erl_Kernel_Errors from "../../../assets/js/erlang/erl_kernel_errors.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import CodeTable from "../../../assets/js/erts/code_table.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/code_test.exs
// Always update both together.

describe("Erlang_Code", () => {
  describe("all_available/0", () => {
    const codeTable = ERTS.codeTable;

    // The client has no files, so it gives the empty one, while the server gives the path.
    const testAnswer = () => {
      it("gives the loaded modules, sorted by name", () => {
        const items = Type.listToArray(Erlang_Code["all_available/0"]()).map(
          (item) => Type.tupleToArray(item),
        );

        const names = items.map(([name]) => name);
        const find = (name) =>
          items.find(([itemName]) =>
            Interpreter.isStrictlyEqual(itemName, Type.charlist(name)),
          );

        assert.deepStrictEqual(find("erlang"), [
          Type.charlist("erlang"),
          Type.atom("preloaded"),
          Type.boolean(true),
        ]);

        assert.deepStrictEqual(find("lists"), [
          Type.charlist("lists"),
          Type.list(),
          Type.boolean(true),
        ]);

        assert.deepStrictEqual(
          names,
          [...names].sort(Interpreter.compareTerms),
        );
      });
    };

    beforeEach(() => {
      CodeTable.preLoadedNames = ["erlang"];
    });

    afterEach(() => {
      CodeTable.preLoadedNames = [];
    });

    testAnswer();

    // Client-only: the server always has a code table.
    describe("on a page without the code table", () => {
      beforeEach(() => {
        CodeTable.preLoadedNames = [];
        ERTS.codeTable = undefined;
      });

      afterEach(() => {
        ERTS.codeTable = codeTable;
      });

      testAnswer();
    });
  });

  // Client-only: the server's answer depends on how its BEAM was built.
  it("coverage_support/0", () => {
    assertBoxedFalse(Erlang_Code["coverage_support/0"]());
  });

  describe("ensure_loaded/1", () => {
    const ensure_loaded = Erlang_Code["ensure_loaded/1"];

    it("loaded module", () => {
      const module = Type.alias("String.Chars");
      const result = ensure_loaded(module);
      const expected = Type.tuple([Type.atom("module"), module]);

      assert.deepStrictEqual(result, expected);
    });

    it("not loaded, non-existing module", () => {
      const module = Type.alias("MyModule");
      const result = ensure_loaded(module);
      const expected = Type.tuple([Type.atom("error"), Type.atom("nofile")]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the argument is not an atom", () => {
      assertBoxedError(
        () => ensure_loaded(Type.integer(1)),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":code.ensure_loaded/1", [Type.integer(1)]),
      );
    });

    it("error frame carries args", () => {
      const module = Type.integer(1);

      let caught;

      try {
        ensure_loaded(module);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "code",
          function: "ensure_loaded",
          arityOrArgs: Type.list([module]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });
  });

  describe("ensure_modules_loaded/1", () => {
    const ensure_modules_loaded = Erlang_Code["ensure_modules_loaded/1"];

    const ok = Type.atom("ok");
    const module1 = Type.alias("MyModule1");
    const module2 = Type.alias("MyModule2");
    const module3 = Type.alias("MyModule3");

    function assertFunctionClauseError(arg) {
      assertBoxedError(
        () => ensure_modules_loaded(arg),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":code.ensure_modules_loaded/1", [arg]),
      );
    }

    it("empty list", () => {
      assert.deepStrictEqual(ensure_modules_loaded(Type.list()), ok);
    });

    it("loaded modules", () => {
      const modules = Type.list([
        Type.alias("String.Chars"),
        Type.atom("lists"),
      ]);

      assert.deepStrictEqual(ensure_modules_loaded(modules), ok);
    });

    it("gives each non-existing module once", () => {
      const result = ensure_modules_loaded(
        Type.list([module2, Type.atom("lists"), module1, module3, module1]),
      );

      const nofile = Type.atom("nofile");

      // The order is the client's own, OTP doesn't promise one.
      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([
          Type.tuple([module3, nofile]),
          Type.tuple([module2, nofile]),
          Type.tuple([module1, nofile]),
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the argument is not a list", () => {
      assertFunctionClauseError(Type.atom("lists"));
    });

    it("raises FunctionClauseError if the argument is an improper list", () => {
      assertFunctionClauseError(
        Type.improperList([Type.atom("lists"), Type.atom("maps")]),
      );
    });

    it("raises FunctionClauseError if an item is not an atom", () => {
      assertFunctionClauseError(Type.list([module1, Type.integer(1)]));
    });
  });

  // Client-only: they raise only on a BEAM built without support for coverage.
  describe("functions that need support for coverage", () => {
    const lists = Type.atom("lists");

    const calls = [
      ["get_coverage/2", [Type.atom("line"), lists]],
      ["get_coverage_mode/1", [lists]],
      ["reset_coverage/1", [lists]],
      ["set_coverage_mode/1", [Type.atom("line")]],
    ];

    for (const [name, args] of calls) {
      it(`${name} raises ArgumentError`, () => {
        assertBoxedError(
          () => Erlang_Code[name](...args),
          "ArgumentError",
          buildArgumentErrorMsg(
            1,
            "this runtime system does not support coverage",
          ),
        );
      });
    }
  });

  it("get_coverage_mode/0", () => {
    assert.deepStrictEqual(
      Erlang_Code["get_coverage_mode/0"](),
      Type.atom("none"),
    );
  });

  describe("get_debug_info/1", () => {
    const get_debug_info = Erlang_Code["get_debug_info/1"];

    it("loaded module", () => {
      assert.deepStrictEqual(
        get_debug_info(Type.atom("lists")),
        Type.atom("none"),
      );
    });

    it("raises ArgumentError if the module is not loaded", () => {
      assertBoxedError(
        () => get_debug_info(Type.alias("MyModule")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "the atom does not refer to a loaded module"),
      );
    });

    it("raises ArgumentError if the argument is not an atom", () => {
      assertBoxedError(
        () => get_debug_info(Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    describe("the error's text for a stacktrace built by hand", () => {
      const errorInfo = Type.keywordList([
        [
          Type.atom("error_info"),
          Type.map([[Type.atom("module"), Type.atom("erl_kernel_errors")]]),
        ],
      ]);

      const formatError = (args) => {
        // The function registers its texts when it raises.
        assert.throw(() => get_debug_info(Type.integer(1)));

        const frame = [Type.atom("code"), Type.atom("get_debug_info"), args];

        return Erlang_Erl_Kernel_Errors["format_error/2"](
          Type.atom("badarg"),
          Type.list([Type.tuple([...frame, errorInfo])]),
        );
      };

      it("loaded module", () => {
        assert.deepStrictEqual(
          formatError(Type.list([Type.atom("lists")])),
          Type.map([
            [
              Type.integer(1),
              Type.bitstring(
                "this runtime system does not support the native debug API",
              ),
            ],
          ]),
        );
      });

      it("improper list of args", () => {
        assert.deepStrictEqual(
          formatError(Type.improperList([Type.atom("lists"), Type.atom("x")])),
          Type.map(),
        );
      });
    });
  });

  describe("which/1", () => {
    const which = Erlang_Code["which/1"];

    const testAnswers = () => {
      // The client has no files, so it gives the empty one, while the server gives the path.
      it("loaded module", () => {
        assert.deepStrictEqual(which(Type.alias("String.Chars")), Type.list());
      });

      it("preloaded module", () => {
        assert.deepStrictEqual(
          which(Type.atom("erlang")),
          Type.atom("preloaded"),
        );
      });

      it("not loaded, non-existing module", () => {
        assert.deepStrictEqual(
          which(Type.alias("MyModule")),
          Type.atom("non_existing"),
        );
      });

      it("raises FunctionClauseError if the argument is not an atom", () => {
        assertBoxedError(
          () => which(Type.integer(1)),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":code.which/1", [Type.integer(1)]),
        );
      });
    };

    beforeEach(() => {
      CodeTable.preLoadedNames = ["erlang"];
    });

    afterEach(() => {
      CodeTable.reset();
      CodeTable.preLoadedNames = [];
    });

    testAnswers();

    it("module loaded with a file", () => {
      const file = Type.charlist("/my_dir/lists.beam");
      CodeTable.files.set("lists", file);
      const instance = CodeTable.takeModule("lists");
      const result = which(Type.atom("lists"));
      CodeTable.putModule("lists", instance);

      assert.deepStrictEqual(result, file);
    });

    // Client-only: the server always has a code table.
    describe("on a page without the code table", () => {
      const codeTable = ERTS.codeTable;

      beforeEach(() => {
        CodeTable.preLoadedNames = [];
        ERTS.codeTable = undefined;
      });

      afterEach(() => {
        ERTS.codeTable = codeTable;
      });

      testAnswers();
    });
  });
});
