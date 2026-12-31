"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Erl_Kernel_Errors from "../../../assets/js/erlang/erl_kernel_errors.mjs";
import ERTS from "../../../assets/js/erts.mjs";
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

function formatCmdError(argsOrArity, cause) {
  const cmdErrorInfo = Type.map([
    [Type.atom("module"), Type.atom("erl_kernel_errors")],
    [Type.atom("cause"), cause],
  ]);

  return Erlang_Erl_Kernel_Errors["format_error/2"](
    Type.atom("badarg"),
    Type.list([
      Type.tuple([
        Type.atom("os"),
        Type.atom("cmd"),
        argsOrArity,
        Type.keywordList([[Type.atom("error_info"), cmdErrorInfo]]),
      ]),
    ]),
  );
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

    // Client-only test: on the server the formatter names the functions of each module itself.
    it("uses what a module registered about its functions", () => {
      const args = Type.list([Type.integer(1)]);

      const stacktrace = Type.list([
        Type.tuple([Type.atom("some_module"), Type.atom("f"), args, errorInfo]),
      ]);

      ERTS.argErrors.set("some_module", (fun, argsOrArity) => {
        assert.deepStrictEqual(fun, Type.atom("f"));
        assert.deepStrictEqual(argsOrArity, args);

        return ["my text"];
      });

      try {
        assert.deepStrictEqual(
          format_error(Type.atom("badarg"), stacktrace),
          Type.map([[Type.integer(1), Type.bitstring("my text")]]),
        );
      } finally {
        ERTS.argErrors.delete("some_module");
      }
    });

    it("os cmd: the shell is missing", () => {
      const cause = Type.tuple([Type.atom("open_port"), Type.atom("enoent")]);

      const expected = Type.map([
        [
          Type.atom("general"),
          Type.bitstring("no such file or directory (enoent)"),
        ],
      ]);

      const command = Type.charlist("ls");

      assert.deepStrictEqual(
        formatCmdError(Type.list([command]), cause),
        expected,
      );

      assert.deepStrictEqual(
        formatCmdError(Type.list([command, Type.map()]), cause),
        expected,
      );

      assert.deepStrictEqual(formatCmdError(Type.integer(1), cause), expected);
    });

    it("os cmd: the shell fails to start for a reason that isn't a POSIX error", () => {
      const result = formatCmdError(
        Type.list([Type.charlist("ls")]),
        Type.tuple([Type.atom("open_port"), Type.atom("badarg")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.atom("general"),
            Type.bitstring("open_port failed with reason: badarg"),
          ],
        ]),
      );
    });

    // Client-only, with no Elixir consistency twin - OTP's formatter crashes here.
    it("os cmd: the shell fails to start for a reason that isn't an atom", () => {
      const result = formatCmdError(
        Type.list([Type.charlist("ls")]),
        Type.tuple([Type.atom("open_port"), Type.integer(1)]),
      );

      assert.deepStrictEqual(result, Type.map());
    });

    it("os cmd: not a list of characters", () => {
      const expected = Type.map([
        [Type.integer(1), Type.bitstring("not a list of characters")],
      ]);

      assert.deepStrictEqual(formatOsError("cmd", [Type.integer(5)]), expected);

      assert.deepStrictEqual(
        formatOsError("cmd", [Type.integer(5), Type.map()]),
        expected,
      );
    });

    it("os cmd: not a map", () => {
      const result = formatCmdError(
        Type.list([Type.charlist("ls"), Type.list()]),
        Type.atom("badopt"),
      );

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a map")]]),
      );
    });

    it("os cmd: arity without a clause", () => {
      assert.deepStrictEqual(formatOsError("cmd", []), Type.map());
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
