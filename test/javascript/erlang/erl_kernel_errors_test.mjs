"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Erl_Kernel_Errors from "../../../assets/js/erlang/erl_kernel_errors.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const errorInfo = Type.keywordList([
  [
    Type.atom("error_info"),
    Type.map([[Type.atom("module"), Type.atom("erl_kernel_errors")]]),
  ],
]);

function osStacktrace(functionName, argsOrArity) {
  return Type.list([
    Type.tuple([
      Type.atom("os"),
      Type.atom(functionName),
      argsOrArity,
      errorInfo,
    ]),
  ]);
}

function formatOsError(functionName, args) {
  return Erlang_Erl_Kernel_Errors["format_error/2"](
    Type.atom("badarg"),
    osStacktrace(functionName, Type.list(args)),
  );
}

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/erl_kernel_errors_test.exs
// Always update both together.

describe("Erlang_Erl_Kernel_Errors", () => {
  describe("format_error/2", () => {
    const format_error = Erlang_Erl_Kernel_Errors["format_error/2"];

    it("returns an empty map when the module has no formatter", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("some_module"),
          Type.atom("f"),
          Type.list([Type.integer(1)]),
          errorInfo,
        ]),
      ]);

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("returns an empty map for a function without a formatter clause", () => {
      const stacktrace = osStacktrace("type", Type.list());

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("returns an empty map when the module is not an atom", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.tuple([Type.atom("os")]),
          Type.atom("system_time"),
          Type.list([Type.atom("bad")]),
          errorInfo,
        ]),
      ]);

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("returns an empty map when the function is not an atom", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("os"),
          Type.integer(1),
          Type.list([Type.atom("bad")]),
          errorInfo,
        ]),
      ]);

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("returns an empty map when the frame carries an arity", () => {
      const stacktrace = osStacktrace("system_time", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("os getenv: not a proper list", () => {
      const name = Type.improperList([Type.integer(65), Type.integer(66)]);

      const result = formatOsError("getenv", [name]);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a proper list")]]),
      );
    });

    it("os getenv: not a list of characters", () => {
      const result = formatOsError("getenv", [Type.list([Type.atom("a")])]);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list of characters")],
        ]),
      );
    });

    it("os getenv: invalid characters", () => {
      const result = formatOsError("getenv", [
        Type.list([Type.integer(0xd800)]),
      ]);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid characters")]]),
      );
    });

    it("os getenv: valid name", () => {
      const result = formatOsError("getenv", [Type.charlist("PATH")]);

      assert.deepStrictEqual(result, Type.map());
    });

    it("os perf_counter: invalid time unit", () => {
      const result = formatOsError("perf_counter", [Type.atom("bad")]);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid time unit")]]),
      );
    });

    it("os system_time: invalid time unit", () => {
      const stacktrace = osStacktrace(
        "system_time",
        Type.list([Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid time unit")]]),
      );
    });

    it("raises FunctionClauseError when the stacktrace is empty", () => {
      const stacktrace = Type.list();

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_kernel_errors.format_error/2", [
          Type.atom("badarg"),
          stacktrace,
        ]),
      );
    });

    it("raises FunctionClauseError when the top frame is not a 4-tuple", () => {
      const stacktrace = Type.list([Type.tuple([Type.atom("os")])]);

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_kernel_errors.format_error/2", [
          Type.atom("badarg"),
          stacktrace,
        ]),
      );
    });

    it("error frame carries args", () => {
      const stacktrace = Type.list();

      let caught;

      try {
        format_error(Type.atom("badarg"), stacktrace);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erl_kernel_errors",
          function: "format_error",
          arityOrArgs: Type.list([Type.atom("badarg"), stacktrace]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });
  });
});
