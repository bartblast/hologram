import {
  assert,
  assertBoxedError,
  assertCallbackCantWaitError,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  clauseFunFixture,
  contextFixture,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Elixir_IO from "../../../assets/js/elixir/io.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import StandardDevices from "../../../assets/js/erts/standard_devices.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/io_test.exs
// Always update both together.

describe("Elixir_IO", () => {
  let consoleLogStub;

  // Calls the function with a scheduler and a stub of the compiled :io.put_chars/2, which unit tests
  // don't load, and gives it the stub.
  const withScheduler = (fun) => {
    const putChars = sinon.stub();

    Scheduler.reset();
    ERTS.scheduler = Scheduler;
    globalThis.Erlang_Io["put_chars/2"] = putChars;

    try {
      fun(putChars);
    } finally {
      delete globalThis.Erlang_Io["put_chars/2"];
      Scheduler.reset();
      ERTS.scheduler = null;
    }
  };

  const assertWarningPutToStandardError = (putChars, text) => {
    sinon.assert.calledOnceWithExactly(
      putChars,
      Type.atom("standard_error"),
      Type.list([
        Type.bitstring(`warning: ${text}`),
        Type.list(),
        Type.integer(10),
        Type.integer(10),
      ]),
    );
  };

  beforeEach(() => {
    StandardDevices.reset();
    consoleLogStub = sinon.stub(console, "log").callsFake((_msg) => undefined);
  });

  afterEach(() => {
    console.log.restore();
  });

  describe("inspect/1", () => {
    const inspect = Elixir_IO["inspect/1"];

    it("delegates to inspect/2", () => {
      const term = Type.boolean(true);
      const result = inspect(term);

      assert.deepStrictEqual(result, term);

      sinon.assert.calledOnceWithExactly(consoleLogStub, "true");
    });

    // Client-only: the compiled :io.put_chars/2 is replaced, since unit tests don't load it.
    it("goes to :io.put_chars/2 once :erlang.group_leader/2 has set another group leader", () => {
      const putChars = sinon.stub();

      globalThis.Erlang_Io["put_chars/2"] = putChars;

      try {
        Erlang["group_leader/2"](ERTS.INIT_PID, ERTS.INIT_PID);
        inspect(Type.integer(1));
      } finally {
        delete globalThis.Erlang_Io["put_chars/2"];
        StandardDevices.reset();
      }

      const line = Type.list([Type.list(), Type.bitstring("1")]);

      sinon.assert.calledOnceWithExactly(
        putChars,
        Type.atom("standard_io"),
        Type.list([line, Type.integer(10)]),
      );

      sinon.assert.notCalled(consoleLogStub);
    });
  });

  describe("inspect/2", () => {
    const inspect = Elixir_IO["inspect/2"];

    it("delegates to inspect/3", () => {
      const term = Type.map([
        [Type.atom("b"), Type.integer(2)],
        [Type.atom("a"), Type.integer(1)],
      ]);

      const opts = Type.keywordList([
        [
          Type.atom("custom_options"),
          Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
        ],
      ]);

      const result = inspect(term, opts);

      assert.deepStrictEqual(result, term);

      sinon.assert.calledOnceWithExactly(consoleLogStub, "%{a: 1, b: 2}");
    });
  });

  // Also see Interpreter.inspect() consistency tests
  describe("inspect/3", () => {
    const inspect = Elixir_IO["inspect/3"];

    it("uses Interpreter.inspect()", () => {
      const device = Type.atom("stdio");

      const term = Type.map([
        [Type.atom("b"), Type.integer(2)],
        [Type.atom("a"), Type.integer(1)],
      ]);

      const opts = Type.keywordList([
        [
          Type.atom("custom_options"),
          Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
        ],
      ]);

      const result = inspect(device, term, opts);

      assert.deepStrictEqual(result, term);

      sinon.assert.calledOnceWithExactly(consoleLogStub, "%{a: 1, b: 2}");
    });

    it("outputs inspected term to the :stderr device", () => {
      const consoleErrorStub = sinon.stub(console, "error");
      const device = Type.atom("stderr");
      const term = Type.integer(123);

      const result = inspect(device, term, Type.keywordList());
      console.error.restore();

      assert.deepStrictEqual(result, term);

      sinon.assert.calledOnceWithExactly(consoleErrorStub, "123");
    });

    describe("label", () => {
      const inspectWithLabel = (label) =>
        inspect(
          Type.atom("stdio"),
          Type.integer(1),
          Type.keywordList([[Type.atom("label"), label]]),
        );

      for (const [name, label, expected] of [
        ["string", Type.bitstring("abc"), "abc: 1"],
        ["charlist", Type.charlist("żó"), "żó: 1"],
        ["atom", Type.atom("abc"), "abc: 1"],
        ["false", Type.boolean(false), "1"],
      ]) {
        it(name, () => {
          inspectWithLabel(label);
          sinon.assert.calledOnceWithExactly(consoleLogStub, expected);
        });
      }

      it("invalid chardata", () => {
        assertBoxedError(
          () => inspectWithLabel(Type.list([Type.atom("x")])),
          "ArgumentError",
          "argument error",
        );
      });
    });

    // The compiled :io.put_chars/2, which unit tests don't load, raises for a wrong name.
    it("passes a device that isn't the browser's own to :io.put_chars/2", () => {
      const device = Type.atom("my_device");
      const putChars = sinon.stub();

      globalThis.Erlang_Io["put_chars/2"] = putChars;
      inspect(device, Type.integer(1), Type.keywordList());
      delete globalThis.Erlang_Io["put_chars/2"];

      const line = Type.list([Type.list(), Type.bitstring("1")]);
      const chardata = Type.list([line, Type.integer(10)]);

      sinon.assert.calledOnceWithExactly(putChars, device, chardata);
    });

    // Client-only: on the BEAM it would take the name from the test VM's own device.
    it("passes the name of a device that another process took over to :io.put_chars/2", () => {
      const device = Type.atom("user");
      const putChars = sinon.stub();

      Scheduler.reset();
      ERTS.scheduler = Scheduler;
      globalThis.Erlang_Io["put_chars/2"] = putChars;

      try {
        inspect(device, Type.integer(1), Type.keywordList());
        sinon.assert.notCalled(putChars);
        sinon.assert.calledOnceWithExactly(consoleLogStub, "1");

        Scheduler.unregister(device);
        inspect(device, Type.integer(2), Type.keywordList());
        sinon.assert.calledOnce(putChars);

        Scheduler.register(device, Scheduler.current());
        inspect(device, Type.integer(3), Type.keywordList());
        sinon.assert.calledTwice(putChars);

        sinon.assert.calledOnce(consoleLogStub);
      } finally {
        delete globalThis.Erlang_Io["put_chars/2"];
        Scheduler.reset();
        ERTS.scheduler = null;
      }
    });

    // Client-only: on the BEAM the group leader of a test isn't one of the devices.
    it("outputs to the group leader of the current process", () => {
      const consoleErrorStub = sinon.stub(console, "error");

      Scheduler.reset();
      ERTS.scheduler = Scheduler;

      try {
        ERTS.groupLeader = StandardDevices.standardErrorPid;
        inspect(Type.atom("stdio"), Type.integer(1), Type.keywordList());

        sinon.assert.calledOnceWithExactly(consoleErrorStub, "1");
        sinon.assert.notCalled(consoleLogStub);
      } finally {
        consoleErrorStub.restore();
        Scheduler.reset();
        ERTS.scheduler = null;
      }
    });

    // Client-only: the compiled :io.put_chars/2 is replaced, since unit tests don't load it.
    it("passes :standard_io to :io.put_chars/2 when the group leader isn't the browser's own device", () => {
      const putChars = sinon.stub();

      ERTS.groupLeader = ERTS.INIT_PID;
      globalThis.Erlang_Io["put_chars/2"] = putChars;

      try {
        inspect(Type.atom("stdio"), Type.integer(1), Type.keywordList());
      } finally {
        delete globalThis.Erlang_Io["put_chars/2"];
        StandardDevices.reset();
      }

      const line = Type.list([Type.list(), Type.bitstring("1")]);

      sinon.assert.calledOnceWithExactly(
        putChars,
        Type.atom("standard_io"),
        Type.list([line, Type.integer(10)]),
      );

      sinon.assert.notCalled(consoleLogStub);
    });

    it("outputs to a device given by its name or PID", () => {
      inspect(Type.atom("user"), Type.integer(1), Type.keywordList());
      inspect(StandardDevices.userPid, Type.integer(2), Type.keywordList());

      assert.deepStrictEqual(consoleLogStub.args, [["1"], ["2"]]);
    });

    // The attempted function clauses come from the clause heads the runtime script
    // registers at bundle load, which unit tests don't run, so this twin asserts
    // the message without them.
    it("raises FunctionClauseError if the first arg is not an atom or a pid", () => {
      const expectedMessage = buildFunctionClauseErrorMsg("IO.inspect/3", [
        Type.integer(123),
        Type.atom("abc"),
        Type.keywordList(),
      ]);

      assertBoxedError(
        () => inspect(Type.integer(123), Type.atom("abc"), Type.keywordList()),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("error frame carries args", () => {
      const device = Type.integer(123);
      const term = Type.atom("abc");
      const opts = Type.keywordList();

      let caught;

      try {
        inspect(device, term, opts);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "IO",
          function: "inspect",
          arityOrArgs: Type.list([device, term, opts]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });
  });

  describe("warn/1", () => {
    let consoleWarnStub;

    beforeEach(() => {
      consoleWarnStub = sinon
        .stub(console, "warn")
        .callsFake((_msg) => undefined);
    });

    afterEach(() => {
      console.warn.restore();
    });

    const warn = Elixir_IO["warn/1"];

    it("handles string message", () => {
      const result = warn(Type.bitstring("my warning"));

      assert.deepStrictEqual(result, Type.atom("ok"));
      sinon.assert.calledOnceWithExactly(consoleWarnStub, "my warning");
    });

    it("handles iodata message", () => {
      const message = Type.list([
        Type.bitstring("hello"),
        Type.bitstring(" "),
        Type.bitstring("world"),
      ]);

      const result = warn(message);

      assert.deepStrictEqual(result, Type.atom("ok"));
      sinon.assert.calledOnceWithExactly(consoleWarnStub, "hello world");
    });

    // Client-only: on the BEAM it would take the name from the test VM's own device.
    it("goes to :io.put_chars/2 once another process has the name standard_error", () => {
      withScheduler((putChars) => {
        Scheduler.unregister(Type.atom("standard_error"));
        Scheduler.register(Type.atom("standard_error"), Scheduler.current());

        const result = warn(Type.bitstring("my warning"));

        assert.deepStrictEqual(result, Type.atom("ok"));
        assertWarningPutToStandardError(putChars, "my warning");
        sinon.assert.notCalled(consoleWarnStub);
      });
    });
  });

  describe("warn/2", () => {
    let consoleWarnStub;

    beforeEach(() => {
      consoleWarnStub = sinon
        .stub(console, "warn")
        .callsFake((_msg) => undefined);
    });

    afterEach(() => {
      console.warn.restore();
    });

    const warn = Elixir_IO["warn/2"];

    it("handles string message", () => {
      const result = warn(Type.bitstring("my warning"), Type.list());

      assert.deepStrictEqual(result, Type.atom("ok"));
      sinon.assert.calledOnceWithExactly(consoleWarnStub, "my warning");
    });

    it("handles iodata message", () => {
      const message = Type.list([
        Type.bitstring("hello"),
        Type.bitstring(" "),
        Type.bitstring("world"),
      ]);

      const result = warn(message, Type.list());

      assert.deepStrictEqual(result, Type.atom("ok"));
      sinon.assert.calledOnceWithExactly(consoleWarnStub, "hello world");
    });

    it("handles a message with code points over 255", () => {
      warn(Type.charlist("żó"), Type.list());

      sinon.assert.calledOnceWithExactly(consoleWarnStub, "żó");
    });

    it("raises ArgumentError for invalid UTF-8", () => {
      assertBoxedError(
        () => warn(Bitstring.fromBytes([255]), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    // Client-only: on the BEAM these would take the name from the test VM's own device.
    describe("the name standard_error", () => {
      const standardError = Type.atom("standard_error");
      const user = Type.atom("user");

      it("held by the browser's own device", () => {
        withScheduler((putChars) => {
          warn(Type.bitstring("my warning"), Type.list());

          sinon.assert.calledOnceWithExactly(consoleWarnStub, "my warning");
          sinon.assert.notCalled(putChars);
        });
      });

      it("held by another process", () => {
        withScheduler((putChars) => {
          Scheduler.unregister(standardError);
          Scheduler.register(standardError, Scheduler.current());

          const result = warn(Type.charlist("żó"), Type.list());

          assert.deepStrictEqual(result, Type.atom("ok"));
          assertWarningPutToStandardError(putChars, "żó");
          sinon.assert.notCalled(consoleWarnStub);
        });
      });

      // The compiled :io.put_chars/2 raises for a name nobody has.
      it("held by nobody", () => {
        withScheduler((putChars) => {
          Scheduler.unregister(standardError);
          warn(Type.bitstring("my warning"), Type.list());

          assertWarningPutToStandardError(putChars, "my warning");
          sinon.assert.notCalled(consoleWarnStub);
        });
      });

      it("held by the browser's user device", () => {
        withScheduler((putChars) => {
          const userDevice = Scheduler.lookupName(user);

          Scheduler.unregister(user);
          Scheduler.unregister(standardError);
          Scheduler.register(standardError, userDevice);
          warn(Type.bitstring("my warning"), Type.list());

          sinon.assert.calledOnceWithExactly(
            consoleLogStub,
            "warning: my warning\n",
          );

          sinon.assert.notCalled(consoleWarnStub);
          sinon.assert.notCalled(putChars);
        });
      });

      it("held by the browser's own device again", () => {
        withScheduler((putChars) => {
          const device = Scheduler.lookupName(standardError);

          Scheduler.unregister(standardError);
          Scheduler.register(standardError, device);
          warn(Type.bitstring("my warning"), Type.list());

          sinon.assert.calledOnceWithExactly(consoleWarnStub, "my warning");
          sinon.assert.notCalled(putChars);
        });
      });
    });
  });

  describe("warn_once/3", () => {
    let consoleWarnStub;

    beforeEach(() => {
      consoleWarnStub = sinon
        .stub(console, "warn")
        .callsFake((_msg) => undefined);
    });

    afterEach(() => {
      console.warn.restore();
    });

    const warn_once = Elixir_IO["warn_once/3"];

    it("evaluates message function and warns", () => {
      const messageFun = clauseFunFixture(
        0,
        [
          {
            params: () => [],
            guards: [],
            body: () => Type.bitstring("my warning"),
          },
        ],
        contextFixture(),
      );

      const result = warn_once(
        Type.atom("my_key"),
        messageFun,
        Type.integer(0),
      );

      assert.deepStrictEqual(result, Type.atom("ok"));
      sinon.assert.calledOnceWithExactly(consoleWarnStub, "my warning");
    });

    // Client-only: on the BEAM it would take the name from the test VM's own device.
    it("goes to :io.put_chars/2 once another process has the name standard_error", () => {
      const messageFun = clauseFunFixture(
        0,
        [
          {
            params: () => [],
            guards: [],
            body: () => Type.bitstring("my warning"),
          },
        ],
        contextFixture(),
      );

      withScheduler((putChars) => {
        Scheduler.unregister(Type.atom("standard_error"));
        Scheduler.register(Type.atom("standard_error"), Scheduler.current());

        const result = warn_once(
          Type.atom("my_key"),
          messageFun,
          Type.integer(0),
        );

        assert.deepStrictEqual(result, Type.atom("ok"));
        assertWarningPutToStandardError(putChars, "my warning");
        sinon.assert.notCalled(consoleWarnStub);
      });
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the message function waits", () => {
      const messageFun = clauseFunFixture(
        0,
        [
          {
            params: () => [],
            guards: [],
            body: async () => Type.bitstring("my warning"),
          },
        ],
        contextFixture(),
      );

      assertCallbackCantWaitError(
        () => warn_once(Type.atom("my_key"), messageFun, Type.integer(0)),
        "IO.warn_once/3",
      );
    });
  });
});
