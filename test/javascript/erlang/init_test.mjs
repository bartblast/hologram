"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Init from "../../../assets/js/erlang/init.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/init_test.exs
// Always update both together.

describe("Erlang_Init", () => {
  describe("get_argument/1", () => {
    const get_argument = Erlang_Init["get_argument/1"];

    it(":home flag", () => {
      const result = get_argument(Type.atom("home"));

      const expected = Type.tuple([
        Type.atom("ok"),
        Type.list([Type.list([Type.charlist("/")])]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it(":progname flag", () => {
      const result = get_argument(Type.atom("progname"));

      const expected = Type.tuple([
        Type.atom("ok"),
        Type.list([Type.list([Type.charlist("hologram")])]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it(":root flag", () => {
      const result = get_argument(Type.atom("root"));

      const expected = Type.tuple([
        Type.atom("ok"),
        Type.list([Type.list([Type.charlist("/")])]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    // Client-only: the BEAM that runs the tests isn't started with these flags.
    it(":nocookie and :no_epmd flags, given at the start", () => {
      const expected = Type.tuple([Type.atom("ok"), Type.list([Type.list()])]);

      for (const flag of ["nocookie", "no_epmd"]) {
        assert.deepStrictEqual(get_argument(Type.atom(flag)), expected);
      }
    });

    it("unknown flag", () => {
      const result = get_argument(Type.atom("my_nonexistent_flag"));
      const expected = Type.atom("error");

      assert.deepStrictEqual(result, expected);
    });

    it("argument is nil", () => {
      const result = get_argument(Type.atom("nil"));
      const expected = Type.atom("error");

      assert.deepStrictEqual(result, expected);
    });

    it("argument is not an atom", () => {
      const result = get_argument(Type.integer(1));
      const expected = Type.atom("error");

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("get_arguments/0", () => {
    it("returns the flags get_argument/1 answers", () => {
      const result = Erlang_Init["get_arguments/0"]();

      const expected = Type.list([
        Type.tuple([Type.atom("root"), Type.list([Type.charlist("/")])]),
        Type.tuple([
          Type.atom("progname"),
          Type.list([Type.charlist("hologram")]),
        ]),
        Type.tuple([Type.atom("home"), Type.list([Type.charlist("/")])]),
        Type.tuple([Type.atom("nocookie"), Type.list()]),
        Type.tuple([Type.atom("no_epmd"), Type.list()]),
      ]);

      assert.deepStrictEqual(result, expected);
    });
  });
});
