"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Ram_File from "../../../assets/js/erlang/ram_file.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Client-only: these tests have no Elixir consistency tests, since the port only raises that it's not ported.
describe("Erlang_Ram_File", () => {
  describe("open/2", () => {
    it("raises a not yet ported error", () => {
      let thrown = null;

      try {
        Erlang_Ram_File["open/2"](
          Type.bitstring("abc"),
          Type.list([Type.atom("ram")]),
        );
      } catch (error) {
        thrown = error;
      }

      assert.isTrue(HologramInterpreterError.isUnported(thrown));

      assert.include(
        thrown.message,
        "Function :file.open/2 is not yet ported for the :ram mode.",
      );
    });
  });
});
