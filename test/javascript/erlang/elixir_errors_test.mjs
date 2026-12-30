"use strict";

import {
  assert,
  assertBoxedStrictEqual,
  defineRuntimeGlobals,
  raiseWithFrames,
} from "../support/helpers.mjs";

import CallStack from "../../../assets/js/erts/call_stack.mjs";
import Erlang_Elixir_Errors from "../../../assets/js/erlang/elixir_errors.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Erlang_Elixir_Errors", () => {
  // A local function of :elixir_errors, so it has no Elixir consistency test.
  it("get_file_line/2", () => {
    const result = Erlang_Elixir_Errors["get_file_line/2"](
      Type.bitstring("my_file.ex"),
      Type.integer(3),
    );

    assertBoxedStrictEqual(result, Type.nil());
  });

  // A local function of :elixir_errors, so it has no Elixir consistency test.
  describe("raise/3", () => {
    const kind = Type.atom("aaa_bbb");
    const message = Type.bitstring("my message");

    const opts = Type.keywordList([
      [Type.atom("file"), Type.bitstring("my_file.ex")],
      [Type.atom("line"), Type.integer(3)],
    ]);

    let exceptionArg;
    let raise;

    beforeEach(() => {
      // The port wrapped the way a bundle registers it, so it pushes a frame of its own while frame
      // tracking is on.
      raise = Interpreter.defineErlangFunction(
        "elixir_errors",
        "raise",
        3,
        Erlang_Elixir_Errors["raise/3"],
        false,
      );

      Interpreter.defineErlangFunction("aaa_bbb", "exception", 1, (arg) => {
        exceptionArg = arg;
        return Type.errorStruct("MyError", "my error message");
      });

      CallStack.reset();
    });

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
      CallStack.reset();
    });

    function assertMyError(error) {
      assert.instanceOf(error, HologramBoxedError);
      assertBoxedStrictEqual(error.kind, Type.atom("error"));

      assertBoxedStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        error.value,
        Type.errorStruct("MyError", "my error message"),
      );
    }

    it("raises the exception built from the message and the opts", () => {
      let error;

      try {
        raise(kind, message, opts);
      } catch (e) {
        error = e;
      }

      assertMyError(error);

      assertBoxedStrictEqual(
        exceptionArg,
        Type.keywordList([
          [Type.atom("description"), message],
          [Type.atom("file"), Type.bitstring("my_file.ex")],
          [Type.atom("line"), Type.integer(3)],
        ]),
      );

      // Client stacktraces are off.
      assert.deepStrictEqual(error.stacktrace, []);
    });

    it("starts the trace at the caller with client stacktraces on", () => {
      const callerFrame = {
        module: "elixir_errors",
        moduleIsAtom: true,
        function: "compile_error",
        arityOrArgs: 3,
        file: null,
        line: null,
        errorInfo: null,
        hidden: false,
        site: 0,
      };

      const error = raiseWithFrames(() => {
        CallStack.push(callerFrame);
        raise(kind, message, opts);
      });

      assertMyError(error);
      assert.deepStrictEqual(error.stacktrace, [callerFrame]);
      assert.include(error.message, "elixir_errors.compile_error/3");
      assert.notInclude(error.message, "elixir_errors.raise/3");
    });
  });
});
