"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Elixir_Erl_Pass from "../../../assets/js/erlang/elixir_erl_pass.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Erlang_Elixir_Erl_Pass", () => {
  describe("no_parens_remote/2", () => {
    const no_parens_remote = Erlang_Elixir_Erl_Pass["no_parens_remote/2"];
    const key = Type.atom("my_fun");

    it("calls the function of a module", () => {
      Interpreter.defineErlangFunction(
        "Elixir.NoParensRemoteFixture",
        "my_fun",
        0,
        () => Type.integer(123),
      );

      assert.deepStrictEqual(
        no_parens_remote(Type.alias("NoParensRemoteFixture"), key),
        Type.tuple([Type.atom("ok"), Type.integer(123)]),
      );
    });

    it("map without the key", () => {
      const map = Type.map([[Type.atom("a"), Type.integer(1)]]);

      assert.deepStrictEqual(
        no_parens_remote(map, key),
        Type.tuple([
          Type.atom("error"),
          Type.tuple([Type.atom("badkey"), key, map]),
        ]),
      );
    });

    it("nil, booleans and other terms", () => {
      for (const term of [
        Type.nil(),
        Type.boolean(true),
        Type.boolean(false),
        Type.integer(1),
      ]) {
        assert.deepStrictEqual(
          no_parens_remote(term, key),
          Type.tuple([
            Type.atom("error"),
            Type.tuple([Type.atom("badmap"), term]),
          ]),
        );
      }
    });
  });

  it("parens_map_field/2 returns the value", () => {
    assert.deepStrictEqual(
      Erlang_Elixir_Erl_Pass["parens_map_field/2"](
        Type.atom("a"),
        Type.integer(1),
      ),
      Type.integer(1),
    );
  });
});
