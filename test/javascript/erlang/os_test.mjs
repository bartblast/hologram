"use strict";

import {
  assert,
  assertBoxedError,
  buildArgumentErrorMsg,
  buildMultiArgumentErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Os from "../../../assets/js/erlang/os.mjs";
import OsEnv from "../../../assets/js/erts/os_env.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/os_test.exs
// Always update both together.

describe("Erlang_Os", () => {
  beforeEach(() => {
    OsEnv.clear();
  });

  const envFrame = (functionName, args) => ({
    module: "os",
    function: functionName,
    arityOrArgs: Type.list(args),
    file: null,
    line: null,
    errorInfo: Type.map([
      [Type.atom("module"), Type.atom("erl_kernel_errors")],
    ]),
  });

  const catchError = (fun) => {
    try {
      fun();
    } catch (e) {
      return e;
    }

    return null;
  };

  describe("env/0", () => {
    const env = Erlang_Os["env/0"];
    const putenv = Erlang_Os["putenv/2"];

    // Client-only, with no Elixir consistency twin - the BEAM's environment is never empty.
    it("returns an empty list when no variable is set", () => {
      assert.deepStrictEqual(env(), Type.list());
    });

    it("lists the variables that were put", () => {
      putenv(Type.charlist("B"), Type.charlist("2"));
      putenv(Type.charlist("A"), Type.charlist("1"));

      assert.deepStrictEqual(
        env(),
        Type.list([
          Type.tuple([Type.charlist("A"), Type.charlist("1")]),
          Type.tuple([Type.charlist("B"), Type.charlist("2")]),
        ]),
      );
    });
  });

  describe("getenv/1", () => {
    const getenv = Erlang_Os["getenv/1"];
    const putenv = Erlang_Os["putenv/2"];

    it("returns false when the variable is missing", () => {
      assert.deepStrictEqual(
        getenv(Type.charlist("MISSING")),
        Type.boolean(false),
      );
    });

    it("returns the value of a variable that was put", () => {
      putenv(
        Type.charlist("NAME"),
        Type.list([Type.integer(322), Type.charlist("b")]),
      );

      assert.deepStrictEqual(
        getenv(Type.charlist("NAME")),
        Type.list([Type.integer(322), Type.integer(98)]),
      );
    });

    it("accepts a deep list name", () => {
      putenv(Type.charlist("PATH"), Type.charlist("x"));

      const name = Type.list([
        Type.charlist("PA"),
        Type.list([Type.charlist("TH")]),
      ]);

      assert.deepStrictEqual(getenv(name), Type.charlist("x"));
    });

    it("raises ArgumentError when the name is invalid", () => {
      assertBoxedError(
        () => getenv(Type.atom("a")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("error frame carries args and error_info", () => {
      const name = Type.atom("a");
      const error = catchError(() => getenv(name));

      assert.deepStrictEqual(error.stacktrace, [envFrame("getenv", [name])]);
    });
  });

  describe("getpid/0", () => {
    const getpid = Erlang_Os["getpid/0"];

    it("returns the OS pid as a charlist of digits", () => {
      assert.deepStrictEqual(getpid(), Type.charlist("0"));
    });
  });

  describe("perf_counter/0", () => {
    const perfCounter = Erlang_Os["perf_counter/0"];

    it("returns the performance counter in nanoseconds", () => {
      const before = Type.integerToBigInt(Erlang["monotonic_time/0"]());
      const result = perfCounter();
      const after = Type.integerToBigInt(Erlang["monotonic_time/0"]());

      assert.isTrue(Type.isInteger(result));
      assert.isAtLeast(Type.integerToBigInt(result), before);
      assert.isAtMost(Type.integerToBigInt(result), after);
    });
  });

  describe("putenv/2", () => {
    const getenv = Erlang_Os["getenv/1"];
    const putenv = Erlang_Os["putenv/2"];

    it("returns true", () => {
      assert.deepStrictEqual(
        putenv(Type.charlist("NAME"), Type.charlist("value")),
        Type.boolean(true),
      );
    });

    it("accepts an empty value", () => {
      putenv(Type.charlist("NAME"), Type.list());

      assert.deepStrictEqual(getenv(Type.charlist("NAME")), Type.list());
    });

    it("accepts a value with =", () => {
      putenv(Type.charlist("NAME"), Type.charlist("a=b"));

      assert.deepStrictEqual(
        getenv(Type.charlist("NAME")),
        Type.charlist("a=b"),
      );
    });

    it("accepts an empty name", () => {
      putenv(Type.list(), Type.charlist("e"));

      assert.deepStrictEqual(getenv(Type.list()), Type.charlist("e"));
    });

    it("raises ArgumentError when the name is invalid", () => {
      assertBoxedError(
        () => putenv(Type.charlist("A=B"), Type.charlist("value")),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          '"=" characters is not allowed in environment variable names',
        ),
      );
    });

    it("raises ArgumentError when the value is invalid", () => {
      assertBoxedError(
        () => putenv(Type.charlist("NAME"), Type.atom("a")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a list"),
      );
    });

    it("raises ArgumentError when both the name and the value are invalid", () => {
      assertBoxedError(
        () => putenv(Type.atom("a"), Type.list([Type.integer(0)])),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a list"],
          [
            2,
            '"\\0" characters is not allowed in environment variable names or values',
          ],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      const name = Type.atom("a");
      const value = Type.atom("b");
      const error = catchError(() => putenv(name, value));

      assert.deepStrictEqual(error.stacktrace, [
        envFrame("putenv", [name, value]),
      ]);
    });
  });

  describe("set_signal/2", () => {
    const setSignal = Erlang_Os["set_signal/2"];

    // Client-only, with no Elixir consistency twin - the BEAM on macOS and Linux handles signals
    // and returns :ok, while the client answers like a BEAM without signals.
    it("raises ArgumentError for a valid signal", () => {
      assertBoxedError(
        () => setSignal(Type.atom("sigterm"), Type.atom("ignore")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid signal name"),
      );
    });

    it("raises ArgumentError when the signal is an unknown atom", () => {
      assertBoxedError(
        () => setSignal(Type.atom("bad"), Type.atom("ignore")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid signal name"),
      );
    });

    it("raises ArgumentError when the signal is not an atom", () => {
      assertBoxedError(
        () => setSignal(Type.integer(1), Type.atom("ignore")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("raises ArgumentError when the option is invalid", () => {
      assertBoxedError(
        () => setSignal(Type.atom("sigterm"), Type.atom("bad")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid signal handling option"),
      );
    });

    it("raises ArgumentError when both the signal and the option are invalid", () => {
      assertBoxedError(
        () => setSignal(Type.integer(1), Type.integer(2)),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an atom"],
          [2, "invalid signal handling option"],
        ]),
      );
    });

    it("error frame carries badopt cause when the option is invalid", () => {
      const signal = Type.atom("sigterm");
      const option = Type.atom("bad");
      const error = catchError(() => setSignal(signal, option));

      assert.deepStrictEqual(error.stacktrace, [
        {
          module: "os",
          function: "set_signal",
          arityOrArgs: Type.list([signal, option]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_kernel_errors")],
            [Type.atom("cause"), Type.atom("badopt")],
          ]),
        },
      ]);
    });
  });

  describe("system_time/0", () => {
    const systemTime = Erlang_Os["system_time/0"];

    it("returns current system time in native time unit (nanoseconds)", () => {
      const beforeNs = BigInt(Date.now()) * 1_000_000n;
      const result = systemTime();
      const afterNs = BigInt(Date.now()) * 1_000_000n;

      assert.isTrue(Type.isInteger(result));
      assert.isAtLeast(Type.integerToBigInt(result), beforeNs);
      assert.isAtMost(Type.integerToBigInt(result), afterNs);
    });
  });

  describe("system_time/1", () => {
    const systemTime = Erlang_Os["system_time/1"];

    it("with valid atom unit", () => {
      const result = systemTime(Type.atom("second"));

      assert.isTrue(Type.isInteger(result));
    });

    it("with valid integer unit", () => {
      const result = systemTime(Type.integer(1000));

      assert.isTrue(Type.isInteger(result));
    });

    it("applies time unit conversion", () => {
      const micro = Type.integerToBigInt(systemTime(Type.atom("microsecond")));
      const nano = Type.integerToBigInt(systemTime(Type.atom("nanosecond")));

      // Allow small timing drift between calls
      assert.isTrue(nano >= micro * 999n);
      assert.isTrue(nano <= micro * 1001n + 1000n);
    });

    it("raises ArgumentError when argument is not atom or integer", () => {
      assertBoxedError(
        () => systemTime(Type.float(1.0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("raises ArgumentError when atom argument is not a valid time unit", () => {
      assertBoxedError(
        () => systemTime(Type.atom("invalid")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("raises ArgumentError when integer argument is 0", () => {
      assertBoxedError(
        () => systemTime(Type.integer(0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("raises ArgumentError when integer argument is negative", () => {
      assertBoxedError(
        () => systemTime(Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("error frame carries args and error_info", () => {
      const unit = Type.atom("invalid");

      let caught;

      try {
        systemTime(unit);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "os",
          function: "system_time",
          arityOrArgs: Type.list([unit]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_kernel_errors")],
          ]),
        },
      ]);
    });
  });

  describe("timestamp/0", () => {
    const timestamp = Erlang_Os["timestamp/0"];

    it("returns the OS system time as {MegaSecs, Secs, MicroSecs}", () => {
      const before = Type.integerToBigInt(
        Erlang_Os["system_time/1"](Type.atom("microsecond")),
      );

      const result = timestamp();

      const after = Type.integerToBigInt(
        Erlang_Os["system_time/1"](Type.atom("microsecond")),
      );

      const [megaSecs, secs, microSecs] = Type.tupleToArray(result).map(
        (part) => Type.integerToBigInt(part),
      );

      assert.isAtLeast(secs, 0n);
      assert.isBelow(secs, 1_000_000n);
      assert.isAtLeast(microSecs, 0n);
      assert.isBelow(microSecs, 1_000_000n);

      const micro =
        megaSecs * 1_000_000_000_000n + secs * 1_000_000n + microSecs;

      assert.isAtLeast(micro, before);
      assert.isAtMost(micro, after);
    });
  });

  describe("type/0", () => {
    const type = Erlang_Os["type/0"];

    it("returns OS family and OS name", () => {
      const result = type();

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("unix"), Type.atom("web")]),
      );
    });
  });

  describe("unsetenv/1", () => {
    const getenv = Erlang_Os["getenv/1"];
    const putenv = Erlang_Os["putenv/2"];
    const unsetenv = Erlang_Os["unsetenv/1"];

    it("removes the variable", () => {
      putenv(Type.charlist("NAME"), Type.charlist("value"));

      assert.deepStrictEqual(
        unsetenv(Type.charlist("NAME")),
        Type.boolean(true),
      );
      assert.deepStrictEqual(
        getenv(Type.charlist("NAME")),
        Type.boolean(false),
      );
    });

    it("returns true when the variable is missing", () => {
      assert.deepStrictEqual(
        unsetenv(Type.charlist("MISSING")),
        Type.boolean(true),
      );
    });

    it("raises ArgumentError when the name is invalid", () => {
      assertBoxedError(
        () => unsetenv(Type.list([Type.integer(65), Type.integer(0)])),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          '"\\0" characters is not allowed in environment variable names or values',
        ),
      );
    });

    it("error frame carries args and error_info", () => {
      const name = Type.atom("a");
      const error = catchError(() => unsetenv(name));

      assert.deepStrictEqual(error.stacktrace, [envFrame("unsetenv", [name])]);
    });
  });
});
