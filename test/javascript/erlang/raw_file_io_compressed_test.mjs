"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Raw_File_Io_Compressed from "../../../assets/js/erlang/raw_file_io_compressed.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Client-only: these tests have no Elixir consistency tests, since the port only raises that it's not ported.
describe("Erlang_Raw_File_Io_Compressed", () => {
  describe("open_layer/3", () => {
    it("raises a not yet ported error", () => {
      let thrown = null;

      try {
        Erlang_Raw_File_Io_Compressed["open_layer/3"](
          Type.charlist("a.txt"),
          Type.list([Type.atom("read")]),
          Type.list([Type.atom("compressed")]),
        );
      } catch (error) {
        thrown = error;
      }

      assert.isTrue(HologramInterpreterError.isUnported(thrown));

      assert.include(
        thrown.message,
        "Function :file.open/2 is not yet ported for the :compressed, :compressed_one and {:zstd, opts} modes.",
      );
    });
  });
});
