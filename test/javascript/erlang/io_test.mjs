"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Io from "../../../assets/js/erlang/io.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/io_test.exs
// Always update both together.

describe("Erlang_Io", () => {
  describe("printable_range/0", () => {
    it("returns latin1", () => {
      const result = Erlang_Io["printable_range/0"]();

      assert.deepStrictEqual(result, Type.atom("latin1"));
    });
  });
});
