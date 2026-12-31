"use strict";

import {
  assert,
  defineRuntimeGlobals,
  raiseWithFrames,
} from "../support/helpers.mjs";

import CallStack from "../../../assets/js/erts/call_stack.mjs";
import Erlang_Compile from "../../../assets/js/erlang/compile.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Erlang_Compile", () => {
  beforeEach(() => CallStack.reset());

  describe("noenv_forms/2", () => {
    // The port wrapped the way a bundle registers it, so it pushes a frame of its own.
    const noenv_forms = Interpreter.defineErlangFunction(
      "compile",
      "noenv_forms",
      2,
      Erlang_Compile["noenv_forms/2"],
      false,
    );

    // Client-only, with no Elixir consistency twin: the server has the compiler.
    it("raises undef, with the call on top of the stacktrace once", () => {
      const forms = Type.list([
        Type.tuple([Type.atom("eof"), Type.integer(0)]),
      ]);

      const options = Type.list([Type.atom("return")]);
      const error = raiseWithFrames(() => noenv_forms(forms, options));

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, Type.atom("undef"));

      assert.deepStrictEqual(
        Interpreter.boxStacktrace(error),
        Type.list([
          Type.tuple([
            Type.atom("compile"),
            Type.atom("noenv_forms"),
            Type.list([forms, options]),
            Type.list(),
          ]),
        ]),
      );
    });
  });
});
