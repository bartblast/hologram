"use strict";

import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Erl_Kernel_Errors = {
  // Mirrors OTP's private expand_error/1, returning boxed chardata. Only the
  // fragments that ERTS.osEnv.checkChars() gives have an entry here. The others
  // are the texts themselves, for the size of the runtime, and pass through
  // unchanged, like OTP's expand_error(Other) -> Other fallback.
  // Start _expand_error/1
  "_expand_error/1": (fragment) => {
    const texts = {
      eq_in_list: '"=" characters is not allowed in environment variable names',
      invalid_characters: "invalid characters",
      not_charlist: "not a list of characters",
      not_list: "not a list",
      not_proper_list: "not a proper list",
      zero_in_list:
        '"\\0" characters is not allowed in environment variable names or values',
    };

    return Type.bitstring(texts[fragment] ?? fragment);
  },
  // End _expand_error/1
  // Deps: []

  // Mirrors OTP's private format_error_map/3, which the three OTP error
  // modules define identically - the client keeps the one implementation in
  // the ERTS facade and passes this module's expand_error/1 to it.
  // Start _format_error_map/3
  "_format_error_map/3": (fragments, argumentNumber, map) =>
    ERTS.formatErrorMap(
      fragments,
      argumentNumber,
      map,
      Erlang_Erl_Kernel_Errors["_expand_error/1"],
    ),
  // End _format_error_map/3
  // Deps: [:erl_kernel_errors._expand_error/1]

  // Mirrors OTP's private format_os_error/3. Functions without a clause
  // fall through to the empty fragment list, like OTP's catch-all clause, so
  // their reasons derive the plain "argument error" text.
  // Start _format_os_error/3
  "_format_os_error/3": (fun, argsOrArity, cause) => {
    const args = Type.isList(argsOrArity)
      ? Type.listToArray(argsOrArity)
      : null;
    const funName = Type.isAtom(fun) ? Type.atomToString(fun) : null;

    const mustBeAtom = (term, fragmentIfAtom) =>
      Type.isAtom(term) ? fragmentIfAtom : "not an atom";

    // Mirrors OTP's must_be_env_var_name/1 and must_be_env_var_value/1 - an
    // accepted argument gives OTP's [], which leaves its position unnamed.
    const mustBeEnvChars = (term, isName) =>
      ERTS.osEnv.checkChars(term, isName).error ?? "";

    // Mirrors OTP's maybe_posix_message/1, with the text of only the POSIX error the client gives.
    const openPortMessage = (reason) =>
      reason === "enoent"
        ? "no such file or directory (enoent)"
        : `open_port failed with reason: ${reason}`;

    if (funName === "cmd") {
      if (
        Type.isTuple(cause) &&
        Type.tupleSize(cause) === 2 &&
        Interpreter.isStrictlyEqual(
          Type.tupleGet(cause, 0),
          Type.atom("open_port"),
        )
      ) {
        const reason = Type.tupleGet(cause, 1);

        // OTP's formatter crashes on a reason that isn't an atom, which Elixir turns into the plain
        // "argument error" text.
        return Type.isAtom(reason)
          ? [{general: openPortMessage(Type.atomToString(reason))}]
          : [];
      }

      if (args?.length === 1) {
        return ["not_charlist"];
      }

      if (args?.length === 2) {
        return Type.isAtom(cause) && Type.atomToString(cause) === "badopt"
          ? ["", "not a map"]
          : ["not_charlist"];
      }
    }

    if (
      (funName === "getenv" && args?.length >= 1) ||
      (funName === "unsetenv" && args?.length === 1)
    ) {
      return [mustBeEnvChars(args[0], true)];
    }

    if (
      (funName === "perf_counter" || funName === "system_time") &&
      args?.length === 1
    ) {
      return ["invalid time unit"];
    }

    if (funName === "putenv" && args?.length === 2) {
      return [mustBeEnvChars(args[0], true), mustBeEnvChars(args[1], false)];
    }

    if (funName === "set_signal" && args?.length === 2) {
      if (Type.isAtom(cause) && Type.atomToString(cause) === "badopt") {
        return [mustBeAtom(args[0], ""), "invalid signal handling option"];
      }

      return [mustBeAtom(args[0], "invalid signal name")];
    }

    return [];
  },
  // End _format_os_error/3
  // Deps: []

  // Start format_error/2
  "format_error/2": (reason, stacktrace) => {
    const frame = ERTS.callStack.unboxTopFrame(stacktrace);

    if (frame === null) {
      Interpreter.raiseFunctionClauseError(
        "erl_kernel_errors",
        "format_error",
        2,
        [reason, stacktrace],
      );
    }

    // Mirrors OTP's cause lookup: the frame's error_info map may carry a
    // cause entry that refines the formatter's diagnosis, defaulting to
    // :none.
    const cause =
      (frame.errorInfo && Type.mapGet(frame.errorInfo, Type.atom("cause"))) ??
      Type.atom("none");

    const moduleName = Type.isAtom(frame.module)
      ? Type.atomToString(frame.module)
      : null;

    let fragments = [];

    // The functions of the other kernel modules aren't named here, for the size of the runtime (see
    // ERTS.argErrors).
    if (moduleName === "os") {
      fragments = Erlang_Erl_Kernel_Errors["_format_os_error/3"](
        frame.function,
        frame.arityOrArgs,
        cause,
      );
    } else {
      fragments =
        ERTS.argErrors.get(moduleName)?.(frame.function, frame.arityOrArgs) ??
        [];
    }

    return Erlang_Erl_Kernel_Errors["_format_error_map/3"](
      fragments,
      1,
      Type.map(),
    );
  },
  // End format_error/2
  // Deps: [:erl_kernel_errors._format_error_map/3, :erl_kernel_errors._format_os_error/3]
};

export default Erlang_Erl_Kernel_Errors;
