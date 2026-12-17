"use strict";

import ERTS from "../erts.mjs";
import Erlang from "./erlang.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Os = {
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
  // Answers like a BEAM without signals (as on Windows): every signal is refused.
  // TODO: return :ok for the signals the BEAM accepts on Unix, once :erl_signal_server runs on the
  // client (#2523).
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

    Interpreter.raiseBifError("badarg", "os", "set_signal", [signal, option]);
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

    return Erlang["convert_time_unit/3"](nativeTime, Type.atom("native"), unit);
  },
  // End system_time/1
  // Deps: [:erlang._is_valid_time_unit/1, :erlang.convert_time_unit/3, :os.system_time/0]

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

  // Start type/0
  // Hardcoded {:unix, :web} - unlike Erlang, Hologram runtime is sandboxed from the underlying OS.
  // Web conventions are closest to :unix (paths, etc.); :web identifies browser/webview runtime.
  "type/0": () => {
    return Type.tuple([Type.atom("unix"), Type.atom("web")]);
  },
  // End type/0
  // Deps: []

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
