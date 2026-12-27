"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Beam_Lib from "../../../assets/js/erlang/beam_lib.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/beam_lib_test.exs
// Always update both together.

describe("Erlang_Beam_Lib", () => {
  describe("crypto_key_fun_from_file/0", () => {
    const crypto_key_fun_from_file =
      Erlang_Beam_Lib["crypto_key_fun_from_file/0"];

    it("returns error when there's no .erlang.crypt file", () => {
      assert.deepStrictEqual(crypto_key_fun_from_file(), Type.atom("error"));
    });
  });
});
