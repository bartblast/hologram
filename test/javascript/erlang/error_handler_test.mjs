"use strict";

import {
  assert,
  assertBoxedError,
  buildBadArityErrorMsg,
  buildBadFunctionErrorMsg,
  buildCantWaitErrorMsg,
  buildUndefinedFunctionErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Error_Handler from "../../../assets/js/erlang/error_handler.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/error_handler_test.exs
// Always update both together.

describe("Erlang_Error_Handler", () => {
  const module = Type.atom("aaa_bbb");
  const missingModule = Type.atom("aaa_missing");
  const integer = Type.integer(1);
  const args = Type.list([integer]);

  const handled = (name, handledArgs) =>
    Type.tuple([Type.atom("handled"), Type.atom(name), handledArgs]);

  function defineFunction(name, arity, fun) {
    Interpreter.defineErlangFunction("aaa_bbb", name, arity, fun);
  }

  // Gives the module a $handle_undefined_function/2 that returns what it's called with. The exports are the
  // ones the module has on the server besides the handler.
  function defineHandler(exports = []) {
    defineFunction("$handle_undefined_function", 2, (name, handlerArgs) =>
      Type.tuple([Type.atom("handled"), name, handlerArgs]),
    );

    Interpreter.defineUndefinedFunctionHandler("aaa_bbb", [
      "$handle_undefined_function/2",
      ...exports,
    ]);
  }

  // Asserts that the callable raises undef with the entry on top of the stacktrace.
  function assertUndef(callable, entry) {
    let error;

    try {
      callable();
    } catch (thrown) {
      error = thrown;
    }

    assert.instanceOf(error, HologramBoxedError);
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    assert.deepStrictEqual(error.value, Type.atom("undef"));

    assert.deepStrictEqual(
      Type.listToArray(Interpreter.boxStacktrace(error))[0],
      Type.tuple([...entry, Type.list()]),
    );
  }

  beforeEach(() => {
    defineFunction("my_fun", 1, (term) =>
      Type.tuple([Type.atom("called"), term]),
    );
  });

  afterEach(() => {
    delete globalThis.Erlang_Aaa_Bbb;
    delete globalThis.Erlang_Aaa_Handler;
  });

  describe("raise_undef_exception/3", () => {
    const raise_undef_exception =
      Erlang_Error_Handler["raise_undef_exception/3"];

    it("raises undef with the given call on top of the stacktrace", () => {
      const name = Type.atom("my_fun");

      assertUndef(
        () => raise_undef_exception(module, name, args),
        [module, name, args],
      );
    });

    it("raises undef with args that aren't a list", () => {
      const name = Type.atom("my_fun");
      const badArgs = Type.atom("a");

      assertUndef(
        () => raise_undef_exception(module, name, badArgs),
        [module, name, badArgs],
      );
    });

    it("returns badarg if the module isn't an atom", () => {
      assert.deepStrictEqual(
        raise_undef_exception(integer, Type.atom("my_fun"), args),
        Type.atom("badarg"),
      );
    });

    it("returns badarg if the function name isn't an atom", () => {
      assert.deepStrictEqual(
        raise_undef_exception(module, integer, args),
        Type.atom("badarg"),
      );
    });
  });

  describe("undefined_function/3", () => {
    const undefined_function = Erlang_Error_Handler["undefined_function/3"];

    it("calls an exported function", () => {
      defineHandler(["my_fun/1"]);

      assert.deepStrictEqual(
        undefined_function(module, Type.atom("my_fun"), args),
        Type.tuple([Type.atom("called"), integer]),
      );
    });

    it("calls the module's handler for a function the module doesn't have", () => {
      defineHandler(["my_fun/1"]);

      assert.deepStrictEqual(
        undefined_function(module, Type.atom("missing"), args),
        handled("missing", args),
      );
    });

    it("calls the module's handler for another arity", () => {
      defineHandler(["my_fun/1"]);

      assert.deepStrictEqual(
        undefined_function(module, Type.atom("my_fun"), Type.list()),
        handled("my_fun", Type.list()),
      );
    });

    it("raises undef if the module has no handler", () => {
      const name = Type.atom("missing");

      assertUndef(
        () => undefined_function(module, name, args),
        [module, name, args],
      );

      assertBoxedError(
        () => undefined_function(module, name, args),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(module, "missing", 1),
      );
    });

    it("raises undef if the module doesn't exist", () => {
      const name = Type.atom("my_fun");

      assertUndef(
        () => undefined_function(missingModule, name, args),
        [missingModule, name, args],
      );
    });

    it("raises undef if the module doesn't exist and the args aren't a list", () => {
      const name = Type.atom("my_fun");
      const badArgs = Type.atom("a");

      assertUndef(
        () => undefined_function(missingModule, name, badArgs),
        [missingModule, name, badArgs],
      );
    });

    it("raises FunctionClauseError if the module isn't an atom", () => {
      assertBoxedError(
        () => undefined_function(integer, Type.atom("my_fun"), args),
        "FunctionClauseError",
        /^no function clause matching in :code\.ensure_loaded\/1/,
      );
    });

    it("raises ArgumentError if the function name isn't an atom", () => {
      assertBoxedError(
        () => undefined_function(module, integer, args),
        "ArgumentError",
        /2nd argument: not an atom/,
      );
    });

    it("raises ArgumentError if the args aren't a proper list", () => {
      const badArgs = Type.improperList([integer, integer]);

      assertBoxedError(
        () => undefined_function(module, Type.atom("my_fun"), badArgs),
        "ArgumentError",
        /1st argument: not a list/,
      );
    });

    // The cases below are only on the client, so they have no consistency tests.
    describe("client-only", () => {
      it("raises undef for a function that exists only on the server, without calling the handler", () => {
        const name = Type.atom("on_server");
        defineHandler(["my_fun/1", "on_server/1"]);

        assertUndef(
          () => undefined_function(module, name, args),
          [module, name, args],
        );
      });

      it("raises undef for module_info/0 of a module whose info isn't on the page", () => {
        const name = Type.atom("module_info");

        assertUndef(
          () => undefined_function(module, name, Type.list()),
          [module, name, Type.list()],
        );
      });

      it("doesn't ask the process's own error handler", () => {
        const name = Type.atom("missing");

        Interpreter.defineErlangFunction(
          "aaa_handler",
          "undefined_function",
          3,
          () => Type.atom("asked"),
        );

        ERTS.scheduler = Scheduler;

        Scheduler.current().flags = new Map([
          ["error_handler", Type.atom("aaa_handler")],
        ]);

        try {
          assertUndef(
            () => undefined_function(module, name, args),
            [module, name, args],
          );
        } finally {
          Scheduler.reset();
          ERTS.scheduler = null;
        }
      });

      it("raises if the function awaits a task", () => {
        defineFunction("my_fun", 1, () => Promise.resolve(integer));

        assertBoxedError(
          () => undefined_function(module, Type.atom("my_fun"), args),
          "Hologram.MisuseError",
          buildCantWaitErrorMsg(
            ":aaa_bbb.my_fun/1",
            "it was called from code that can't wait for it",
          ),
        );
      });
    });
  });

  describe("undefined_lambda/3", () => {
    const undefined_lambda = Erlang_Error_Handler["undefined_lambda/3"];

    const buildFun = (lambda) =>
      Type.compiledFunction(
        module,
        "-my_fun/0-fun-0-",
        1,
        0,
        12345,
        [],
        lambda,
      );

    it("calls the fun", () => {
      const fun = buildFun((term) => Type.tuple([Type.atom("fun"), term]));

      assert.deepStrictEqual(
        undefined_lambda(module, fun, args),
        Type.tuple([Type.atom("fun"), integer]),
      );
    });

    it("calls a captured function", () => {
      const fun = Interpreter.buildFunctionCapture(
        module,
        Type.atom("my_fun"),
        1,
      );

      assert.deepStrictEqual(
        undefined_lambda(module, fun, args),
        Type.tuple([Type.atom("called"), integer]),
      );
    });

    it("raises undef if the module doesn't exist", () => {
      const fun = buildFun((term) => term);

      assertUndef(
        () => undefined_lambda(missingModule, fun, args),
        [fun, args],
      );
    });

    it("returns badarg if the module doesn't exist and the term isn't a fun", () => {
      assert.deepStrictEqual(
        undefined_lambda(missingModule, integer, args),
        Type.atom("badarg"),
      );
    });

    it("raises BadArityError if the number of args is wrong", () => {
      const fun = buildFun((term) => term);

      assertBoxedError(
        () => undefined_lambda(module, fun, Type.list()),
        "BadArityError",
        buildBadArityErrorMsg(fun, []),
      );
    });

    it("raises BadFunctionError if the term isn't a fun", () => {
      assertBoxedError(
        () => undefined_lambda(module, integer, args),
        "BadFunctionError",
        buildBadFunctionErrorMsg(integer),
      );
    });

    it("raises ArgumentError if the args aren't a proper list", () => {
      const fun = buildFun((term) => term);

      assertBoxedError(
        () =>
          undefined_lambda(module, fun, Type.improperList([integer, integer])),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises FunctionClauseError if the module isn't an atom", () => {
      const fun = buildFun((term) => term);

      assertBoxedError(
        () => undefined_lambda(integer, fun, args),
        "FunctionClauseError",
        /^no function clause matching in :code\.ensure_loaded\/1/,
      );
    });

    // Only on the client, so it has no consistency test.
    it("raises undef if the fun's code isn't on the page", () => {
      const fun = buildFun(Interpreter.PENDING_LAMBDA);

      assertUndef(() => undefined_lambda(module, fun, args), [fun, args]);
    });
  });
});
