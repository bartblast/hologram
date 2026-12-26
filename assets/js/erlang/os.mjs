"use strict";

import ERTS from "../erts.mjs";
import Erlang from "./erlang.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Os = {
  // Returns the cause in the error of cmd/1,2: none (null) for a command that isn't valid, as in
  // OTP's private validate/1, otherwise the one of a failed start of the shell.
  // Start _cmd_error_cause/1
  "_cmd_error_cause/1": (command) => {
    // The walks don't recurse, as a command can nest deeper than the JS stack allows.

    // OTP removes the zeros at the end with string:trim/3, which fails on a term that isn't
    // character data, also where the walk for zeros below doesn't look.
    const isCharacterData = (list) => {
      const pending = [list];

      while (pending.length > 0) {
        const term = pending.pop();

        if (Type.isList(term)) {
          const items = Type.listToArray(term);

          if (!Type.isProperList(term) && !Type.isBinary(items.at(-1))) {
            return false;
          }

          for (const item of items) {
            pending.push(item);
          }
        } else if (!Type.isInteger(term) && !Type.isBinary(term)) {
          return false;
        }
      }

      return true;
    };

    // Only zeros can follow a zero, up to the end of the list it's in. What comes after that list
    // isn't checked.
    const hasZerosOnlyAtEnd = (list) => {
      const openLists = [{items: Type.listToArray(list), index: 0}];
      let zeroDepth = 0;

      while (openLists.length > 0) {
        const openList = openLists.at(-1);

        if (openList.index === openList.items.length) {
          if (openLists.length === zeroDepth) {
            return true;
          }

          openLists.pop();
          continue;
        }

        const item = openList.items[openList.index++];

        if (Type.isList(item)) {
          openLists.push({items: Type.listToArray(item), index: 0});
        } else if (!Type.isInteger(item) || item < 0) {
          return false;
        } else if (zeroDepth > 0) {
          if (item > 0) {
            return false;
          }
        } else if (item === 0) {
          zeroDepth = openLists.length;
        }
      }

      return true;
    };

    const chars = Type.isAtom(command)
      ? Type.charlist(Type.atomToString(command))
      : command;

    const isValid =
      Type.isList(chars) && isCharacterData(chars) && hasZerosOnlyAtEnd(chars);

    return isValid
      ? Type.tuple([Type.atom("open_port"), Type.atom("enoent")])
      : null;
  },
  // End _cmd_error_cause/1
  // Deps: []

  // The Erlang code of cmd/1,2 waits for the command's output with a receive. The client has no
  // shell to start, so it never has to wait. It gives the error of a missing program, though a Unix
  // BEAM gives a live port even when the shell is missing.
  // Start cmd/1
  "cmd/1": (command) => {
    Interpreter.raiseBifError(
      "badarg",
      "os",
      "cmd",
      [command],
      "erl_kernel_errors",
      Erlang_Os["_cmd_error_cause/1"](command),
    );
  },
  // End cmd/1
  // Deps: [:os._cmd_error_cause/1]

  // Start cmd/2
  "cmd/2": (command, options) => {
    const cause = Type.isMap(options)
      ? Erlang_Os["_cmd_error_cause/1"](command)
      : "badopt";

    Interpreter.raiseBifError(
      "badarg",
      "os",
      "cmd",
      [command, options],
      "erl_kernel_errors",
      cause,
    );
  },
  // End cmd/2
  // Deps: [:os._cmd_error_cause/1]

  // Start env/0
  // Names come in code point order. The BEAM's order follows the shape of its own tree of names,
  // which can't be matched.
  "env/0": () => {
    return Type.list(
      ERTS.osEnv
        .entries()
        .map(([name, value]) =>
          Type.tuple([Type.charlist(name), Type.charlist(value)]),
        ),
    );
  },
  // End env/0
  // Deps: []

  // Start getenv/1
  "getenv/1": (name) => {
    const nameCheck = ERTS.osEnv.checkChars(name, true);

    if (nameCheck.error) {
      Interpreter.raiseBifError("badarg", "os", "getenv", [name]);
    }

    const value = ERTS.osEnv.get(nameCheck.chars);

    return value === undefined ? Type.boolean(false) : Type.charlist(value);
  },
  // End getenv/1
  // Deps: []

  // Start getpid/0
  // A browser tab has no OS process. No OS gives pid 0 to a user process, so it can't be mistaken
  // for a real one.
  "getpid/0": () => {
    return Type.charlist("0");
  },
  // End getpid/0
  // Deps: []

  // Start perf_counter/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "perf_counter/0": () => {
    return Erlang["monotonic_time/0"]();
  },
  // End perf_counter/0
  // Deps: [:erlang.monotonic_time/0]

  // Start putenv/2
  "putenv/2": (name, value) => {
    const nameCheck = ERTS.osEnv.checkChars(name, true);
    const valueCheck = ERTS.osEnv.checkChars(value, false);

    if (nameCheck.error || valueCheck.error) {
      Interpreter.raiseBifError("badarg", "os", "putenv", [name, value]);
    }

    ERTS.osEnv.put(nameCheck.chars, valueCheck.chars);

    return Type.boolean(true);
  },
  // End putenv/2
  // Deps: []

  // Start set_signal/2
  // Answers like a BEAM on Unix, but has nothing to set, as no signal ever reaches the client.
  "set_signal/2": (signal, option) => {
    const isValidOption =
      Type.isAtom(option) &&
      ["ignore", "default", "handle"].includes(Type.atomToString(option));

    if (!isValidOption) {
      Interpreter.raiseBifError(
        "badarg",
        "os",
        "set_signal",
        [signal, option],
        "erl_kernel_errors",
        "badopt",
      );
    }

    // The signals the BEAM accepts on both Linux and macOS.
    const isSettableSignal =
      Type.isAtom(signal) &&
      [
        "sigabrt",
        "sigalrm",
        "sigchld",
        "sigcont",
        "sighup",
        "sigquit",
        "sigstop",
        "sigterm",
        "sigtstp",
        "sigusr1",
        "sigusr2",
        "sigwinch",
      ].includes(Type.atomToString(signal));

    if (!isSettableSignal) {
      Interpreter.raiseBifError("badarg", "os", "set_signal", [signal, option]);
    }

    return Type.atom("ok");
  },
  // End set_signal/2
  // Deps: []

  // Start system_time/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "system_time/0": () => {
    // Date.now() returns milliseconds since Unix epoch.
    return Type.integer(BigInt(Date.now()) * 1_000_000n);
  },
  // End system_time/0
  // Deps: []

  // Start system_time/1
  // See: docs/erlang_time_functions_porting_strategy.md
  "system_time/1": (unit) => {
    if (!Erlang["_is_valid_time_unit/1"](unit)) {
      Interpreter.raiseBifError("badarg", "os", "system_time", [unit]);
    }
    const nativeTime = Erlang_Os["system_time/0"]();

    return Erlang["_convert_native_time/2"](nativeTime, unit);
  },
  // End system_time/1
  // Deps: [:erlang._convert_native_time/2, :erlang._is_valid_time_unit/1, :os.system_time/0]

  // Start timestamp/0
  // See: docs/erlang_time_functions_porting_strategy.md
  "timestamp/0": () => {
    const micro = Type.integerToBigInt(Erlang_Os["system_time/0"]()) / 1000n;

    return Type.tuple([
      Type.integer(micro / 1_000_000_000_000n),
      Type.integer((micro / 1_000_000n) % 1_000_000n),
      Type.integer(micro % 1_000_000n),
    ]);
  },
  // End timestamp/0
  // Deps: [:os.system_time/0]

  // Start unsetenv/1
  "unsetenv/1": (name) => {
    const nameCheck = ERTS.osEnv.checkChars(name, true);

    if (nameCheck.error) {
      Interpreter.raiseBifError("badarg", "os", "unsetenv", [name]);
    }

    ERTS.osEnv.delete(nameCheck.chars);

    return Type.boolean(true);
  },
  // End unsetenv/1
  // Deps: []
};

export default Erlang_Os;
