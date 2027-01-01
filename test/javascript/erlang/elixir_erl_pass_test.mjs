"use strict";

import {
  assert,
  assertBoxedError,
  assertCallbackCantWaitError,
  buildUndefinedFunctionErrorMsg,
  defineRuntimeGlobals,
  waitingFunFixture,
} from "../support/helpers.mjs";

import Erlang_Elixir_Erl_Pass from "../../../assets/js/erlang/elixir_erl_pass.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/elixir_erl_pass_test.exs
// Always update both together.

describe("Erlang_Elixir_Erl_Pass", () => {
  describe("no_parens_remote/2", () => {
    const no_parens_remote = Erlang_Elixir_Erl_Pass["no_parens_remote/2"];
    const key = Type.atom("my_fun");

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
    });

    it("calls the function of a module", () => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun", 0, () =>
        Type.integer(123),
      );

      assert.deepStrictEqual(
        no_parens_remote(Type.atom("aaa_bbb"), key),
        Type.tuple([Type.atom("ok"), Type.integer(123)]),
      );
    });

    it("raises UndefinedFunctionError if the module doesn't have the function", () => {
      Interpreter.defineErlangFunction("aaa_bbb", "other_fun", 0, () =>
        Type.integer(123),
      );

      assertBoxedError(
        () => no_parens_remote(Type.atom("aaa_bbb"), key),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(Type.atom("aaa_bbb"), "my_fun", 0),
      );
    });

    it("map", () => {
      const map = Type.map([[Type.atom("a"), Type.integer(1)]]);

      assert.deepStrictEqual(
        no_parens_remote(map, key),
        Type.tuple([
          Type.atom("error"),
          Type.tuple([Type.atom("badkey"), key, map]),
        ]),
      );
    });

    for (const [name, term] of [
      ["nil", Type.nil()],
      ["true", Type.boolean(true)],
      ["false", Type.boolean(false)],
      ["term that is neither an atom nor a map", Type.integer(1)],
    ]) {
      it(name, () => {
        assert.deepStrictEqual(
          no_parens_remote(term, key),
          Type.tuple([
            Type.atom("error"),
            Type.tuple([Type.atom("badmap"), term]),
          ]),
        );
      });
    }

    // Client-only: the server's processes wait without JavaScript promises.
    describe("client-only behaviour", () => {
      it("raises Hologram.MisuseError if the function waits", () => {
        Interpreter.defineErlangFunction(
          "aaa_bbb",
          "my_fun",
          0,
          waitingFunFixture([]).lambda,
        );

        assertCallbackCantWaitError(() =>
          no_parens_remote(Type.atom("aaa_bbb"), key),
        );
      });
    });
  });

  it("parens_map_field/2", () => {
    assert.deepStrictEqual(
      Erlang_Elixir_Erl_Pass["parens_map_field/2"](
        Type.atom("a"),
        Type.integer(1),
      ),
      Type.integer(1),
    );
  });
});
