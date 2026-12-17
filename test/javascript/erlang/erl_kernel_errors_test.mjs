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

const badoptErrorInfo = Type.keywordList([
  [
    Type.atom("error_info"),
    Type.map([
      [Type.atom("module"), Type.atom("erl_kernel_errors")],
      [Type.atom("cause"), Type.atom("badopt")],
    ]),
  ],
]);

function osStacktrace(functionName, argsOrArity, frameErrorInfo = errorInfo) {
  return Type.list([
    Type.tuple([
      Type.atom("os"),
      Type.atom(functionName),
      argsOrArity,
      frameErrorInfo,
    ]),
  ]);
}

function formatOsError(functionName, args, frameErrorInfo = errorInfo) {
  return Erlang_Erl_Kernel_Errors["format_error/2"](
    Type.atom("badarg"),
    osStacktrace(functionName, Type.list(args), frameErrorInfo),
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

    it("os getenv: not a list", () => {
      const result = formatOsError("getenv", [Type.atom("a")]);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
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

    it("os getenv: zero in list", () => {
      const result = formatOsError("getenv", [
        Type.list([Type.integer(65), Type.integer(0)]),
      ]);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              '"\\0" characters is not allowed in environment variable names or values',
            ),
          ],
        ]),
      );
    });

    it("os getenv: equals sign in name", () => {
      const result = formatOsError("getenv", [Type.charlist("A=B")]);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              '"=" characters is not allowed in environment variable names',
            ),
          ],
        ]),
      );
    });

    it("os getenv: valid name", () => {
      const result = formatOsError("getenv", [Type.charlist("PATH")]);

      assert.deepStrictEqual(result, Type.map());
    });

    it("os putenv: invalid name", () => {
      const result = formatOsError("putenv", [
        Type.atom("a"),
        Type.charlist("b"),
      ]);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("os putenv: invalid value", () => {
      const result = formatOsError("putenv", [
        Type.charlist("A"),
        Type.atom("b"),
      ]);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a list")]]),
      );
    });

    it("os putenv: invalid name and value", () => {
      const result = formatOsError("putenv", [
        Type.atom("a"),
        Type.list([Type.integer(0)]),
      ]);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list")],
          [
            Type.integer(2),
            Type.bitstring(
              '"\\0" characters is not allowed in environment variable names or values',
            ),
          ],
        ]),
      );
    });

    it("os set_signal: signal not an atom", () => {
      const result = formatOsError("set_signal", [
        Type.integer(1),
        Type.atom("ignore"),
      ]);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("os set_signal: invalid signal name", () => {
      const result = formatOsError("set_signal", [
        Type.atom("bad"),
        Type.atom("ignore"),
      ]);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid signal name")]]),
      );
    });

    it("os set_signal: invalid option", () => {
      const result = formatOsError(
        "set_signal",
        [Type.atom("sigusr1"), Type.atom("bad")],
        badoptErrorInfo,
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("invalid signal handling option")],
        ]),
      );
    });

    it("os set_signal: signal not an atom and invalid option", () => {
      const result = formatOsError(
        "set_signal",
        [Type.integer(1), Type.integer(2)],
        badoptErrorInfo,
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("invalid signal handling option")],
        ]),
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

    it("os unsetenv: invalid name", () => {
      const result = formatOsError("unsetenv", [Type.atom("a")]);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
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
