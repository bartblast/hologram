import {
  assert,
  assertBoxedError,
  assertCallbackCantWaitError,
  assertRaisedReason,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  clauseFunFixture,
  contextFixture,
  defineInspectFixture,
  defineRuntimeGlobals,
  sinon,
  waitingFunFixture,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import * as Elixir_IO from "../../../assets/js/elixir/io.mjs";
import Erlang_Erts_Internal from "../../../assets/js/erlang/erts_internal.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import StandardDevices from "../../../assets/js/erts/standard_devices.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";
import WaitingCall from "../../../assets/js/erts/waiting_call.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/io_test.exs
// Always update both together.

describe("Elixir_IO", () => {
  let collected, consoleLogStub;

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

  const assertWarningPutToStandardError = (putChars, text, entries = []) => {
    sinon.assert.calledOnceWithExactly(
      putChars,
      Type.atom("standard_error"),
      Type.list([
        Type.bitstring(`warning: ${text}`),
        Type.list(
          entries.map((entry) =>
            Type.list([Type.bitstring("\n  "), Type.bitstring(entry)]),
          ),
        ),
        Type.integer(10),
        Type.integer(10),
      ]),
    );
  };

  // Checks that the WaitingCall calls String.Chars.to_string/1 with the term.
  const assertToStringCall = (waitingCall, term) => {
    assert.instanceOf(waitingCall, WaitingCall);

    const entered = {};
    const scheduler = {apply: sinon.stub().returns(entered)};

    assert.strictEqual(waitingCall.enter(scheduler), entered);

    sinon.assert.calledOnceWithExactly(
      scheduler.apply,
      Type.alias("String.Chars"),
      Type.atom("to_string"),
      Type.list([term]),
    );
  };

  const diagnosticsKey = Type.atom("elixir_code_diagnostics");

  // Does what the compiled Code.with_diagnostics/2, which unit tests don't load, does around the
  // function, and gives the diagnostics as they are in the process dictionary, newest first.
  const collectDiagnostics = (fun, log = Type.boolean(false)) => {
    ERTS.processDictionary.put(diagnosticsKey, Type.tuple([Type.list(), log]));

    try {
      fun();
    } finally {
      const collector = ERTS.processDictionary.delete(diagnosticsKey);
      assert.deepStrictEqual(Type.tupleGet(collector, 1), log);
      collected = Type.tupleGet(collector, 0);
    }

    return collected;
  };

  const buildDiagnostic = (message, position, file, stacktrace) =>
    Type.map([
      [Type.atom("severity"), Type.atom("warning")],
      [Type.atom("source"), file],
      [Type.atom("file"), file],
      [Type.atom("position"), position],
      [Type.atom("message"), message],
      [Type.atom("stacktrace"), stacktrace],
      [Type.atom("span"), Type.nil()],
    ]);

  // Compares the terms, not the objects, since bitstrings cache their text and bytes.
  const assertDiagnostics = (diagnostics, expected) =>
    assert.isTrue(
      Interpreter.isStrictlyEqual(diagnostics, Type.list(expected)),
      Interpreter.inspect(diagnostics),
    );

  // The boxed entry of a frame that pushFrame() pushed.
  const boxedFrameEntry = (functionName, line) =>
    Type.tuple([
      Type.alias("MyModule"),
      Type.atom(functionName),
      Type.integer(1),
      Type.keywordList([
        [Type.atom("file"), Type.charlist("lib/my_module.ex")],
        [Type.atom("line"), Type.integer(line)],
      ]),
    ]);

  const pushFrame = (functionName, line, hidden = false) =>
    ERTS.callStack.push({
      module: "MyModule",
      moduleIsAtom: false,
      function: functionName,
      arityOrArgs: 1,
      file: "lib/my_module.ex",
      line,
      errorInfo: null,
      hidden,
      site: 0,
    });

  const frameEntry = (functionName, line) =>
    `lib/my_module.ex:${line}: MyModule.${functionName}/1`;

  beforeEach(() => {
    collected = null;
    ERTS.etsTables.reset();
    StandardDevices.reset();
    consoleLogStub = sinon.stub(console, "log").callsFake((_msg) => undefined);
  });

  afterEach(() => {
    ERTS.etsTables.reset();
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
    it("goes to :io.put_chars/2 once :erts_internal.group_leader/2 has set another group leader", () => {
      const putChars = sinon.stub();

      globalThis.Erlang_Io["put_chars/2"] = putChars;

      try {
        Erlang_Erts_Internal["group_leader/2"](ERTS.INIT_PID, ERTS.INIT_PID);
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

  // Also see the consistency tests in test/javascript/ex_js_consistency/interpreter/inspect_test.mjs
  describe("inspect/3", () => {
    const inspect = Elixir_IO["inspect/3"];

    it("outputs inspected term to the :stdio device", () => {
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

    it("colors the text", () => {
      inspect(
        Type.atom("stdio"),
        Type.list([Type.integer(1), Type.integer(2)]),
        Type.keywordList([
          [
            Type.atom("syntax_colors"),
            Type.keywordList([
              [Type.atom("list"), Type.atom("red")],
              [Type.atom("number"), Type.atom("blue")],
            ]),
          ],
        ]),
      );

      sinon.assert.calledOnceWithExactly(
        consoleLogStub,
        "%c[%c1%c,%c %c2%c]",
        "color: #cd3131",
        "color: #2472c8",
        "color: #cd3131",
        "",
        "color: #2472c8",
        "color: #cd3131",
      );
    });

    it("prints a struct with its implementation", () => {
      const undefineInspectFixture = defineInspectFixture();

      try {
        inspect(
          Type.atom("stdio"),
          Type.range(10, 20, 1),
          Type.keywordList([[Type.atom("base"), Type.atom("hex")]]),
        );
      } finally {
        undefineInspectFixture();
      }

      sinon.assert.calledOnceWithExactly(consoleLogStub, "0xA..0x14");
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

    describe("options that aren't a keyword list", () => {
      const labelKey = Type.atom("label");
      const bad = Type.atom("bad");
      const triple = Type.tuple([labelKey, Type.integer(1), Type.integer(2)]);

      const assertInspectError = (opts, type, message) => {
        assertBoxedError(
          () => inspect(Type.atom("stdio"), Type.integer(1), opts),
          type,
          message,
        );

        sinon.assert.notCalled(consoleLogStub);
      };

      // A tuple has no String.Chars implementation, so turning it into text would raise another error.
      for (const [name, label] of [
        ["string", Type.bitstring("abc")],
        ["nil", Type.nil()],
        ["without a String.Chars implementation", Type.tuple()],
      ]) {
        it(`label: ${name}`, () => {
          const pair = Type.tuple([labelKey, label]);

          for (const [opts, rest] of [
            [Type.list([pair, bad]), Type.list([bad])],
            [Type.list([bad, pair]), Type.list([bad, pair])],
            [Type.list([pair, triple]), Type.list([triple])],
            [Type.improperList([pair, bad]), bad],
          ]) {
            assertInspectError(
              opts,
              "FunctionClauseError",
              buildFunctionClauseErrorMsg("Keyword.delete_key/2", [
                rest,
                labelKey,
              ]),
            );
          }
        });
      }

      it("label that isn't in a pair", () => {
        for (const [tuple, text] of [
          [triple, "{:label, 1, 2}"],
          [Type.tuple([labelKey]), "{:label}"],
        ]) {
          assertInspectError(
            Type.list([tuple, bad]),
            "CaseClauseError",
            `no case clause matching:\n\n    ${text}\n`,
          );
        }
      });

      it("no label", () => {
        assertInspectError(
          Type.list([bad]),
          "FunctionClauseError",
          "no function clause matching in anonymous fn/2 in Kernel.struct/2",
        );
      });
    });

    describe("width", () => {
      const inspectWith = (term, opts) =>
        inspect(
          Type.atom("stdio"),
          term,
          Type.keywordList(
            Object.entries(opts).map(([key, value]) => [Type.atom(key), value]),
          ),
        );

      const text36 = "a".repeat(36);
      const text37 = "a".repeat(37);

      const term80 = Type.list([
        Type.bitstring(text36),
        Type.bitstring(text36),
      ]);
      const term81 = Type.list([
        Type.bitstring(text37),
        Type.bitstring(text36),
      ]);

      const integers = Type.list([1, 2, 3].map((n) => Type.integer(n)));

      it("defaults to 80", () => {
        inspectWith(term80, {});
        inspectWith(term81, {});

        assert.deepStrictEqual(consoleLogStub.args, [
          [`["${text36}", "${text36}"]`],
          [`["${text37}",\n "${text36}"]`],
        ]);
      });

      it("given", () => {
        inspectWith(integers, {width: Type.integer(9)});
        inspectWith(integers, {width: Type.integer(8)});

        assert.deepStrictEqual(consoleLogStub.args, [
          ["[1, 2, 3]"],
          ["[1, 2,\n 3]"],
        ]);
      });

      it(":infinity", () => {
        inspectWith(term81, {width: Type.atom("infinity")});

        sinon.assert.calledOnceWithExactly(
          consoleLogStub,
          `["${text37}", "${text36}"]`,
        );
      });

      it("is followed whatever pretty is", () => {
        for (const pretty of [
          Type.boolean(true),
          Type.boolean(false),
          Type.atom("abc"),
        ]) {
          inspectWith(integers, {pretty, width: Type.integer(8)});
        }

        assert.deepStrictEqual(
          consoleLogStub.args,
          Array(3).fill(["[1, 2,\n 3]"]),
        );
      });

      it("doesn't count the label", () => {
        const label = Type.bitstring("abc");

        inspectWith(integers, {label, width: Type.integer(9)});
        inspectWith(integers, {label, width: Type.integer(8)});

        assert.deepStrictEqual(consoleLogStub.args, [
          ["abc: [1, 2, 3]"],
          ["abc: [1, 2,\n 3]"],
        ]);
      });

      it("raises FunctionClauseError if it's invalid", () => {
        // Inspect.Algebra.group/1 of the document of 1
        const doc = Type.tuple([
          Type.atom("doc_group"),
          Type.bitstring("1"),
          Type.atom("normal"),
        ]);

        const width = Type.atom("abc");

        assertBoxedError(
          () => inspectWith(Type.integer(1), {width}),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("Inspect.Algebra.format/2", [doc, width]),
        );

        sinon.assert.notCalled(consoleLogStub);
      });
    });

    // The compiled :io.put_chars/2 raises for a wrong name, and is a stand-in here.
    it("raises ArgumentError for a name no device has", () => {
      const device = Type.atom("my_device");
      const message = buildArgumentErrorMsg(1, "the device does not exist");

      const putChars = sinon
        .stub()
        .callsFake(() => Interpreter.raiseArgumentError(message));

      globalThis.Erlang_Io["put_chars/2"] = putChars;

      try {
        assertBoxedError(
          () => inspect(device, Type.integer(1), Type.keywordList()),
          "ArgumentError",
          message,
        );
      } finally {
        delete globalThis.Erlang_Io["put_chars/2"];
      }

      const line = Type.list([Type.list(), Type.bitstring("1")]);
      const chardata = Type.list([line, Type.integer(10)]);

      sinon.assert.calledOnceWithExactly(putChars, device, chardata);
    });

    // Client-only: the server always has :io.put_chars/2.
    it("raises UndefinedFunctionError when the bundle doesn't have :io.put_chars/2", () => {
      const device = Type.atom("my_device");

      const message =
        "function :io.put_chars/2 is undefined (module :io is not available)";

      const ioModule = globalThis.Erlang_Io;
      delete globalThis.Erlang_Io;

      try {
        assertBoxedError(
          () => inspect(device, Type.integer(1), Type.keywordList()),
          "UndefinedFunctionError",
          message,
        );

        const waitingCall = inspect(
          device,
          Type.integer(1),
          Type.keywordList(),
          true,
        );

        assertBoxedError(
          () => waitingCall.enter(Scheduler),
          "UndefinedFunctionError",
          message,
        );
      } finally {
        globalThis.Erlang_Io = ioModule;
      }
    });

    // Client-only: only the scheduler's entry blocks give canWait.
    it("returns a WaitingCall for a device that isn't the browser's own when it can wait", () => {
      const device = Type.atom("my_device");
      const term = Type.integer(1);
      const waitingCall = inspect(device, term, Type.keywordList(), true);

      assert.instanceOf(waitingCall, WaitingCall);

      const entered = {};
      const scheduler = {apply: sinon.stub().returns(entered)};

      assert.strictEqual(waitingCall.enter(scheduler), entered);

      const line = Type.list([Type.list(), Type.bitstring("1")]);

      sinon.assert.calledOnceWithExactly(
        scheduler.apply,
        Type.atom("io"),
        Type.atom("put_chars"),
        Type.list([device, Type.list([line, Type.integer(10)])]),
      );

      assert.strictEqual(waitingCall.finish(Type.atom("ok")), term);
    });

    // Client-only: only the scheduler's entry blocks give canWait.
    it("returns a WaitingCall for a label that isn't chardata when it can wait", () => {
      const term = Type.integer(1);
      const label = Type.map([
        [Type.atom("__struct__"), Type.alias("MyStruct")],
      ]);
      const opts = Type.keywordList([[Type.atom("label"), label]]);
      const waitingCall = inspect(Type.atom("stdio"), term, opts, true);

      assertToStringCall(waitingCall, label);
      sinon.assert.notCalled(consoleLogStub);

      assert.strictEqual(waitingCall.finish(Type.bitstring("my label")), term);
      sinon.assert.calledOnceWithExactly(consoleLogStub, "my label: 1");
    });

    // Client-only: only the scheduler's entry blocks give canWait.
    it("returns the term for a label that is chardata when it can wait", () => {
      const term = Type.integer(1);

      for (const label of [
        Type.bitstring("my label"),
        Type.charlist("my label"),
      ]) {
        const opts = Type.keywordList([[Type.atom("label"), label]]);

        assert.strictEqual(inspect(Type.atom("stdio"), term, opts, true), term);
      }

      sinon.assert.calledTwice(consoleLogStub);
      sinon.assert.alwaysCalledWithExactly(consoleLogStub, "my label: 1");
    });

    // Client-only: only the scheduler's entry blocks give canWait.
    it("returns the term for one of the browser's own devices when it can wait", () => {
      const term = Type.integer(1);

      assert.strictEqual(
        inspect(Type.atom("stdio"), term, Type.keywordList(), true),
        term,
      );

      sinon.assert.calledOnceWithExactly(consoleLogStub, "1");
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

    describe("current stacktrace", () => {
      const message = Type.bitstring("my warning");

      // Goes through the module proxy, so that the port has a frame of its own, as in a bundle.
      const warnThroughProxy = () => globalThis.Elixir_IO["warn/1"](message);

      const assertWarning = (entries) => {
        assert.deepStrictEqual(warnThroughProxy(), Type.atom("ok"));

        sinon.assert.calledOnceWithExactly(
          consoleWarnStub,
          ["my warning", ...entries].join("\n  "),
        );
      };

      beforeEach(() => {
        Interpreter.defineManuallyPortedFunction(
          "IO",
          "warn/1",
          "public",
          warn,
        );

        ERTS.callStack.reset();
        globalThis.Hologram.config.stacktraces = true;
      });

      afterEach(() => {
        globalThis.Hologram.config.stacktraces = false;
        ERTS.callStack.reset();
        delete globalThis.Elixir_IO["warn/1"];
      });

      it("callers, innermost first", () => {
        pushFrame("outer", 3);
        pushFrame("inner", 7);

        assertWarning([frameEntry("inner", 7), frameEntry("outer", 3)]);
      });

      // Client-only: ExUnit raises the limit of the test VM.
      it("at most 6 entries", () => {
        for (let i = 1; i <= 8; ++i) {
          pushFrame(`fun_${i}`, i);
        }

        assertWarning([8, 7, 6, 5, 4, 3].map((i) => frameEntry(`fun_${i}`, i)));
      });

      it("caller that made a tail call", () => {
        pushFrame("outer", 3);
        pushFrame("tail_caller", 5, true);
        pushFrame("inner", 7);

        assertWarning([frameEntry("inner", 7), frameEntry("outer", 3)]);
      });

      it("recursive calls", () => {
        pushFrame("outer", 3);
        pushFrame("recursive", 5);
        pushFrame("recursive", 5);
        pushFrame("recursive", 5);
        pushFrame("recursive", 7);

        assertWarning([
          frameEntry("recursive", 7),
          frameEntry("recursive", 5),
          frameEntry("outer", 3),
        ]);
      });

      // Client-only: on the BEAM it would take the name from the test VM's own device.
      it("name standard_error held by another process", () => {
        withScheduler((putChars) => {
          Scheduler.unregister(Type.atom("standard_error"));
          Scheduler.register(Type.atom("standard_error"), Scheduler.current());

          pushFrame("outer", 3);
          pushFrame("inner", 7);
          warnThroughProxy();

          assertWarningPutToStandardError(putChars, "my warning", [
            frameEntry("inner", 7),
            frameEntry("outer", 3),
          ]);

          sinon.assert.notCalled(consoleWarnStub);
        });
      });

      it("collected by Code.with_diagnostics/2", () => {
        pushFrame("outer", 3);
        pushFrame("inner", 7);

        assertDiagnostics(collectDiagnostics(warnThroughProxy), [
          buildDiagnostic(
            Type.bitstring("my warning"),
            Type.integer(0),
            Type.nil(),
            Type.list([
              boxedFrameEntry("inner", 7),
              boxedFrameEntry("outer", 3),
            ]),
          ),
        ]);

        sinon.assert.notCalled(consoleWarnStub);
      });

      // Client-only: the server always has a stacktrace.
      it("client stacktraces off", () => {
        globalThis.Hologram.config.stacktraces = false;

        assertWarning([]);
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

    // Client-only: only the scheduler's entry blocks give canWait.
    it("returns a WaitingCall for a message that isn't chardata when it can wait", () => {
      const message = Type.map([
        [Type.atom("__struct__"), Type.alias("MyStruct")],
      ]);

      const location = Type.keywordList([
        [Type.atom("file"), Type.bitstring("lib/my_module.ex")],
        [Type.atom("line"), Type.integer(7)],
      ]);

      for (const stacktraceInfo of [Type.list(), location]) {
        const waitingCall = warn(message, stacktraceInfo, true);

        assertToStringCall(waitingCall, message);
        sinon.assert.notCalled(consoleWarnStub);

        assert.deepStrictEqual(
          waitingCall.finish(Type.bitstring("my warning")),
          Type.atom("ok"),
        );

        sinon.assert.calledOnceWithMatch(consoleWarnStub, /^my warning/);
        consoleWarnStub.resetHistory();
      }
    });

    // Client-only: only the scheduler's entry blocks give canWait.
    it("makes the text of the message before the stacktrace of the location when it can wait", () => {
      const invalidFunction = Type.atom("abc");

      const location = Type.keywordList([
        [Type.atom("file"), Type.bitstring("lib/my_module.ex")],
        [Type.atom("module"), Type.alias("MyModule")],
        [Type.atom("function"), invalidFunction],
      ]);

      const waitingCall = warn(Type.atom("my_warning"), location, true);

      assertToStringCall(waitingCall, Type.atom("my_warning"));

      assertBoxedError(
        () => waitingCall.finish(Type.bitstring("my_warning")),
        "MatchError",
        "no match of right hand side value:\n\n    :abc\n",
      );
    });

    // Client-only: only the scheduler's entry blocks give canWait.
    it("returns :ok for a message that is chardata when it can wait", () => {
      for (const message of [
        Type.bitstring("my warning"),
        Type.charlist("my warning"),
      ]) {
        assert.deepStrictEqual(
          warn(message, Type.list(), true),
          Type.atom("ok"),
        );
      }

      sinon.assert.calledTwice(consoleWarnStub);
      sinon.assert.alwaysCalledWithExactly(consoleWarnStub, "my warning");
    });

    describe("with a location or a stacktrace", () => {
      const {atom, bitstring, charlist, integer, list, tuple} = Type;

      const message = bitstring("my warning");
      const module = Type.alias("MyModule");
      const file = bitstring("lib/my_module.ex");
      const funArity = tuple([atom("my_fun"), integer(2)]);
      const abc = atom("abc");

      const invalidMessage = list([Bitstring.fromBytes([255])]);

      const keyword = (data) =>
        Type.keywordList(
          Object.entries(data).map(([key, value]) => [atom(key), value]),
        );

      const env = (data) =>
        Type.struct("Macro.Env", [
          ...Object.entries({
            module: Type.nil(),
            function: Type.nil(),
            file,
            line: integer(7),
            ...data,
          }).map(([key, value]) => [atom(key), value]),
        ]);

      const frame = tuple([
        module,
        atom("my_fun"),
        integer(1),
        keyword({file: charlist("lib/my_module.ex"), line: integer(11)}),
      ]);

      const assertWarning = (stacktraceInfo, expected) => {
        consoleWarnStub.resetHistory();

        assert.deepStrictEqual(warn(message, stacktraceInfo), atom("ok"));
        sinon.assert.calledOnceWithExactly(consoleWarnStub, expected);
      };

      const assertNoClause = (args, funName, clauseArgs) => {
        assertBoxedError(
          () => warn(...args),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(funName, clauseArgs),
        );
      };

      afterEach(() => {
        ERTS.appVersions = new Map();
        ERTS.moduleMetadata = {};
      });

      // Unit tests run with client stacktraces off, where the bundle has no apps of modules, so no
      // entry has one. On the server MyModule has none either.
      it("stacktrace", () => {
        const fun = Type.functionCapture("String", "length", 1, {});

        const stacktrace = list([
          frame,
          tuple([module, atom("my_fun"), list([integer(1), abc]), list()]),
          tuple([fun, integer(1), list()]),
        ]);

        assertWarning(
          stacktrace,
          "my warning\n" +
            "  lib/my_module.ex:11: MyModule.my_fun/1\n" +
            "  MyModule.my_fun(1, :abc)\n" +
            "  &String.length/1/1",
        );
      });

      // The app and its version differ from the Elixir twin, where the module has to be a real one.
      it("stacktrace with a module of an app", () => {
        ERTS.moduleMetadata = {MyModule: {app: "my_app", file: null}};
        ERTS.appVersions = new Map([["my_app", Type.charlist("1.2.3")]]);

        assertWarning(
          list([frame]),
          "my warning\n  (my_app 1.2.3) lib/my_module.ex:11: MyModule.my_fun/1",
        );
      });

      it("keyword list", () => {
        const line = integer(7);

        for (const [data, expected] of [
          [
            {file, line, column: integer(3), module, function: funArity},
            "lib/my_module.ex:7: MyModule.my_fun/2",
          ],
          [{file, line, module}, "lib/my_module.ex:7: MyModule (module)"],
          [{file, line, function: funArity}, "lib/my_module.ex:7: (file)"],
          [{file}, "lib/my_module.ex: (file)"],
        ]) {
          assertWarning(keyword(data), `my warning\n└─ ${expected}`);
        }
      });

      it("keyword list without a file", () => {
        assertWarning(keyword({line: integer(7), module}), "my warning");
        assertWarning(keyword({file: Type.nil(), module}), "my warning");
      });

      // The protocol turns a list into text on the server, and is a stand-in here.
      it("keyword list with a charlist file", () => {
        const charlistFile = charlist("lib/żó.ex");

        const toString = sinon
          .stub(globalThis.Elixir_String_Chars, "to_string/1")
          .callThrough()
          .withArgs(charlistFile)
          .returns(bitstring("lib/żó.ex"));

        try {
          assertWarning(
            keyword({file: charlistFile, line: integer(7)}),
            "my warning\n└─ lib/żó.ex:7: (file)",
          );

          sinon.assert.calledOnce(toString);
        } finally {
          globalThis.Elixir_String_Chars["to_string/1"].restore();
        }
      });

      it("keyword list with a relative file that isn't in its shortest form", () => {
        for (const [path, expected] of [
          ["./lib//a.ex", "lib/a.ex"],
          ["lib/../a.ex", "a.ex"],
          ["../../lib/a.ex", "../../lib/a.ex"],
          ["lib/../../a.ex", "../a.ex"],
          ["lib/..", "."],
          ["", "."],
        ]) {
          assertWarning(
            keyword({file: bitstring(path), line: integer(7)}),
            `my warning\n└─ ${expected}:7: (file)`,
          );
        }
      });

      // The Elixir twin builds its paths from the working directory of the test VM.
      it("keyword list with an absolute file", () => {
        const assertFile = (path, expected) =>
          assertWarning(
            keyword({file: bitstring(path), line: integer(7)}),
            `my warning\n└─ ${expected}:7: (file)`,
          );

        // A file of the OS, like the one in __ENV__
        assertFile("/my_app/lib/a.ex", "/my_app/lib/a.ex");
        assertFile("/$hologram/files/a.ex", "a.ex");

        try {
          ERTS.workingDirectory = "/my_app";
          assertFile("/my_app/lib/a.ex", "lib/a.ex");
          assertFile("/my_app/../my_app//lib/./a.ex", "lib/a.ex");
          assertFile("/my_app", ".");
          assertFile("/my_app_2/a.ex", "/my_app_2/a.ex");
          assertFile("/other/../../a.ex", "/a.ex");

          ERTS.workingDirectory = "/";
          assertFile("/my_app/lib/a.ex", "my_app/lib/a.ex");
          assertFile("/", ".");
        } finally {
          ERTS.workingDirectory = "/$hologram/files";
        }
      });

      it("keyword list with a file whose invalid UTF-8 is gone in the shortest form", () => {
        const assertFile = (bytes, expected) =>
          assertWarning(
            keyword({file: Bitstring.fromBytes(bytes), line: integer(7)}),
            `my warning\n└─ ${expected}:7: (file)`,
          );

        // "a\xFF/../ż"
        assertFile([97, 255, 47, 46, 46, 47, 197, 188], "ż");

        try {
          ERTS.workingDirectory = "/ż";

          // "/ż/\xFF/../a"
          assertFile([47, 197, 188, 47, 255, 47, 46, 46, 47, 97], "a");
        } finally {
          ERTS.workingDirectory = "/$hologram/files";
        }
      });

      it("Macro.Env", () => {
        for (const [data, expected] of [
          [{module, function: funArity}, "MyModule.my_fun/2"],
          [{module}, "MyModule (module)"],
          [{}, "(file)"],
        ]) {
          assertWarning(
            env(data),
            `my warning\n└─ lib/my_module.ex:7: ${expected}`,
          );
        }
      });

      it("multi-line message", () => {
        const multiLine = bitstring("line 1\nline 2");

        warn(multiLine, list([frame]));
        warn(multiLine, keyword({file, line: integer(7)}));

        assert.deepStrictEqual(consoleWarnStub.args, [
          ["line 1\nline 2\n  lib/my_module.ex:11: MyModule.my_fun/1"],
          ["line 1\nline 2\n└─ lib/my_module.ex:7: (file)"],
        ]);
      });

      // Client-only: on the BEAM it would take the name from the test VM's own device.
      it("name standard_error held by another process", () => {
        withScheduler((putChars) => {
          Scheduler.unregister(atom("standard_error"));
          Scheduler.register(atom("standard_error"), Scheduler.current());

          warn(message, list([frame, frame]));

          assertWarningPutToStandardError(putChars, "my warning", [
            "lib/my_module.ex:11: MyModule.my_fun/1",
            "lib/my_module.ex:11: MyModule.my_fun/1",
          ]);

          putChars.resetHistory();
          warn(message, keyword({file, line: integer(7)}));

          assertWarningPutToStandardError(
            putChars,
            "my warning\n└─ lib/my_module.ex:7: (file)",
          );

          sinon.assert.notCalled(consoleWarnStub);
        });
      });

      it("raises FunctionClauseError for another term", () => {
        for (const term of [
          abc,
          list([abc]),
          list([tuple([module, integer(1), list()])]),
          Type.map(),
        ]) {
          assertNoClause([message, term], "IO.warn/2", [message, term]);
        }
      });

      it("raises FunctionClauseError for a file that isn't chardata", () => {
        const args = [message, keyword({file: abc})];
        assertNoClause(args, "IO.chardata_to_string/1", [abc]);

        const envArgs = [message, env({file: integer(1)})];
        assertNoClause(envArgs, "IO.chardata_to_string/1", [integer(1)]);
      });

      it("raises MatchError for a function that isn't a pair", () => {
        assertBoxedError(
          () => warn(message, keyword({file, module, function: abc})),
          "MatchError",
          "no match of right hand side value:\n\n    :abc\n",
        );
      });

      it("raises the raw badmatch reason for a function that isn't a pair", () => {
        assertRaisedReason(
          () => warn(message, keyword({file, module, function: abc})),
          tuple([atom("badmatch"), abc]),
        );
      });

      it("raises for a keyword list entry that isn't a pair", () => {
        const entry = tuple([atom("file"), file, abc]);

        assertBoxedError(
          () => warn(message, list([tuple([atom("line"), abc]), entry])),
          "CaseClauseError",
          'no case clause matching:\n\n    {:file, "lib/my_module.ex", :abc}\n',
        );
      });

      it("raises the raw case_clause reason for a keyword list entry that isn't a pair", () => {
        const entry = tuple([atom("file"), file, abc]);

        assertRaisedReason(
          () => warn(message, list([tuple([atom("line"), abc]), entry])),
          tuple([atom("case_clause"), entry]),
        );
      });

      it("raises for a malformed stacktrace entry", () => {
        const args = [message, list([frame, abc])];
        assertNoClause(args, "Exception.format_stacktrace_entry/1", [abc]);

        const noLocation = tuple([module, atom("my_fun"), integer(1), abc]);

        assertNoClause(
          [message, list([noLocation])],
          "Exception.format_location/1",
          [abc],
        );
      });

      it("raises for an improper stacktrace", () => {
        assertBoxedError(
          () => warn(message, Type.improperList([frame, abc])),
          "ErlangError",
          "Erlang error: {:bad_generator, :abc}",
        );
      });

      it("raises ArgumentError for invalid UTF-8 in the message with a file", () => {
        assertBoxedError(
          () => warn(invalidMessage, keyword({file})),
          "ArgumentError",
          "argument error",
        );
      });

      // The compiled String.to_charlist/1 raises, and is a stand-in here.
      it("raises UnicodeConversionError for a file with invalid UTF-8", () => {
        const toCharlist = sinon
          .stub()
          .callsFake(() =>
            Interpreter.raiseError("UnicodeConversionError", "invalid file"),
          );

        const originalString = globalThis.Elixir_String;
        globalThis.Elixir_String = {"to_charlist/1": toCharlist};

        const assertGiven = (fileBytes, relativePathBytes) => {
          const relativePath = Bitstring.fromBytes(relativePathBytes);

          // The port has already looked for the text of its own path, which the term remembers.
          Bitstring.toText(relativePath);

          toCharlist.resetHistory();

          assertBoxedError(
            () => warn(list(), keyword({file: Bitstring.fromBytes(fileBytes)})),
            "UnicodeConversionError",
            "invalid file",
          );

          sinon.assert.calledOnceWithExactly(toCharlist, relativePath);
        };

        try {
          assertGiven([255], [255]);
          assertGiven([97, 255], [97, 255]);

          // The first byte of a character of two bytes
          assertGiven([97, 0xc5], [97, 0xc5]);

          // "a//\xFF//b/./c", which is made relative first
          assertGiven(
            [97, 47, 47, 255, 47, 47, 98, 47, 46, 47, 99],
            [97, 47, 255, 47, 98, 47, 99],
          );
        } finally {
          globalThis.Elixir_String = originalString;
        }
      });

      it("raises for the message that has no text first", () => {
        const toString = sinon
          .stub(globalThis.Elixir_String_Chars, "to_string/1")
          .callsFake(() => Interpreter.raiseArgumentError("no text"));

        try {
          assertBoxedError(
            () => warn(tuple([abc]), keyword({file: abc})),
            "ArgumentError",
            "no text",
          );
        } finally {
          toString.restore();
        }
      });

      it("raises for the function before the file", () => {
        assertBoxedError(
          () => warn(message, keyword({file: abc, module, function: abc})),
          "MatchError",
          "no match of right hand side value:\n\n    :abc\n",
        );
      });

      it("raises for the file before an invalid message", () => {
        const args = [invalidMessage, keyword({file: abc})];
        assertNoClause(args, "IO.chardata_to_string/1", [abc]);
      });

      it("raises for an invalid message before a malformed entry", () => {
        const callable = () => warn(invalidMessage, list([frame, abc]));

        assertBoxedError(
          callable,
          "ArgumentError",
          buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
        );

        const reason = tuple([
          atom("error"),
          bitstring(""),
          Bitstring.fromBytes([255]),
        ]);

        const chardata = list([bitstring("warning:"), charlist(" "), reason]);

        try {
          callable();
        } catch (error) {
          // Bitstrings cache their text and bytes, so the terms are compared, not the objects.
          assert.isTrue(
            Interpreter.isStrictlyEqual(
              error.stacktrace[0].arityOrArgs,
              list([chardata]),
            ),
          );
        }
      });

      it("raises for a function name that isn't an atom before an invalid message", () => {
        const badFunction = tuple([message, integer(2)]);

        assertNoClause(
          [invalidMessage, keyword({file, module, function: badFunction})],
          "Exception.format_mfa/3",
          [module, message, integer(2)],
        );
      });
    });

    describe("inside Code.with_diagnostics/2", () => {
      const {atom, bitstring, charlist, integer, list, tuple} = Type;

      const message = bitstring("my warning");
      const module = Type.alias("MyModule");
      const file = bitstring("lib/my_module.ex");
      const line = integer(7);
      const column = integer(3);
      const funArity = tuple([atom("my_fun"), integer(2)]);
      const invalidMessage = list([Bitstring.fromBytes([255])]);
      const log = Type.boolean(true);

      const keyword = (data) =>
        Type.keywordList(
          Object.entries(data).map(([key, value]) => [atom(key), value]),
        );

      const locationStacktrace = (mfa, entryLine) =>
        list([
          tuple([
            ...mfa,
            keyword({file: charlist("lib/my_module.ex"), line: entryLine}),
          ]),
        ]);

      const fileMfa = [atom("elixir_compiler"), atom("__FILE__"), integer(1)];

      const assertCollected = (stacktraceInfo, ...expected) => {
        const diagnostics = collectDiagnostics(() =>
          assert.deepStrictEqual(warn(message, stacktraceInfo), atom("ok")),
        );

        assertDiagnostics(diagnostics, [buildDiagnostic(message, ...expected)]);
        sinon.assert.notCalled(consoleWarnStub);
      };

      it("collects a warning with a stacktrace", () => {
        const stacktrace = list([
          boxedFrameEntry("my_fun", 11),
          boxedFrameEntry("other_fun", 12),
        ]);

        assertCollected(stacktrace, integer(0), Type.nil(), stacktrace);
        assertCollected(list(), integer(0), Type.nil(), list());
      });

      it("keeps a malformed stacktrace as it is", () => {
        const stacktrace = Type.improperList([
          boxedFrameEntry("my_fun", 11),
          atom("abc"),
          atom("abc"),
        ]);

        assertCollected(stacktrace, integer(0), Type.nil(), stacktrace);
      });

      it("collects a warning with a keyword list", () => {
        const mfa = [module, atom("my_fun"), integer(2)];

        assertCollected(
          keyword({file, line, column, module, function: funArity}),
          tuple([line, column]),
          file,
          locationStacktrace(mfa, line),
        );

        assertCollected(
          keyword({file, line}),
          line,
          file,
          locationStacktrace(fileMfa, line),
        );

        assertCollected(
          keyword({file, column}),
          Type.nil(),
          file,
          locationStacktrace(fileMfa, Type.nil()),
        );

        assertCollected(keyword({line}), integer(0), Type.nil(), list());
      });

      // The protocol turns a list into text on the server, and is a stand-in here.
      it("keeps a charlist file as it is", () => {
        const charlistFile = charlist("lib/my_module.ex");

        const toString = sinon
          .stub(globalThis.Elixir_String_Chars, "to_string/1")
          .callThrough()
          .withArgs(charlistFile)
          .returns(file);

        try {
          assertCollected(
            keyword({file: charlistFile, line}),
            line,
            charlistFile,
            locationStacktrace(fileMfa, line),
          );

          sinon.assert.calledOnce(toString);
        } finally {
          globalThis.Elixir_String_Chars["to_string/1"].restore();
        }
      });

      it("collects a warning with a Macro.Env", () => {
        const env = Type.struct("Macro.Env", [
          [atom("module"), module],
          [atom("function"), Type.nil()],
          [atom("file"), file],
          [atom("line"), line],
        ]);

        assertCollected(
          env,
          line,
          file,
          locationStacktrace([module, atom("__MODULE__"), integer(0)], line),
        );
      });

      it("keeps several warnings, newest first", () => {
        const diagnostics = collectDiagnostics(() => {
          warn(bitstring("warning 1"), list());
          warn(list([bitstring("warning"), bitstring(" 2")]), list());
        });

        assertDiagnostics(
          diagnostics,
          ["warning 2", "warning 1"].map((text) =>
            buildDiagnostic(bitstring(text), integer(0), Type.nil(), list()),
          ),
        );
      });

      it("prints the warning too when log is true", () => {
        const diagnostics = collectDiagnostics(() => {
          assert.deepStrictEqual(
            warn(message, keyword({file, line, column})),
            atom("ok"),
          );
        }, log);

        assertDiagnostics(diagnostics, [
          buildDiagnostic(
            message,
            tuple([line, column]),
            file,
            locationStacktrace(fileMfa, line),
          ),
        ]);

        sinon.assert.calledOnceWithExactly(
          consoleWarnStub,
          "my warning\n└─ lib/my_module.ex:7: (file)",
        );
      });

      it("keeps the error of an invalid message", () => {
        const diagnostics = collectDiagnostics(() =>
          warn(invalidMessage, list()),
        );

        const error = tuple([
          atom("error"),
          bitstring(""),
          Bitstring.fromBytes([255]),
        ]);

        assertDiagnostics(diagnostics, [
          buildDiagnostic(error, integer(0), Type.nil(), list()),
        ]);
      });

      it("raises for an invalid message and doesn't collect it when log is true", () => {
        assertBoxedError(
          () => collectDiagnostics(() => warn(invalidMessage, list()), log),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
        );

        assertDiagnostics(collected, []);
      });

      it("raises CaseClauseError when log is not a boolean", () => {
        assertBoxedError(
          () => collectDiagnostics(() => warn(message, list()), Type.nil()),
          "CaseClauseError",
          "no case clause matching:\n\n    {[], nil}\n",
        );

        sinon.assert.notCalled(consoleWarnStub);
      });

      it("raises the raw case_clause reason when log is not a boolean", () => {
        assertRaisedReason(
          () => collectDiagnostics(() => warn(message, list()), Type.nil()),
          tuple([atom("case_clause"), tuple([list(), Type.nil()])]),
        );
      });

      it("prints again afterwards", () => {
        collectDiagnostics(() => warn(message, list()));
        sinon.assert.notCalled(consoleWarnStub);

        warn(message, list());
        sinon.assert.calledOnceWithExactly(consoleWarnStub, "my warning");
      });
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
    const atom = Type.atom;
    const integer = Type.integer;
    const key = atom("my_key");
    const message = Type.bitstring("my warning");
    const warnOnce = Elixir_IO["warn_once/3"];

    let consoleWarnStub, messageBody, messageFun;

    // Goes through the module proxy, so that the port has a frame of its own, as in a bundle.
    const warnOnceThroughProxy = (warningKey, levels) =>
      globalThis.Elixir_IO["warn_once/3"](warningKey, messageFun, levels);

    // Calls the port from the function with the given name.
    const warnOnceFrom = (functionName, warningKey = key, line = 7) => {
      pushFrame(functionName, line);

      try {
        return warnOnceThroughProxy(warningKey, integer(2));
      } finally {
        ERTS.callStack.pop();
      }
    };

    const assertWarning = (levels, entries) => {
      ERTS.etsTables.reset();
      consoleWarnStub.resetHistory();

      assert.deepStrictEqual(
        warnOnceThroughProxy(key, integer(levels)),
        atom("ok"),
      );

      sinon.assert.calledOnceWithExactly(
        consoleWarnStub,
        ["my warning", ...entries].join("\n  "),
      );
    };

    beforeEach(() => {
      consoleWarnStub = sinon
        .stub(console, "warn")
        .callsFake((_msg) => undefined);

      messageBody = sinon.stub().returns(message);

      messageFun = clauseFunFixture(
        0,
        [{params: () => [], guards: [], body: messageBody}],
        contextFixture(),
      );

      Interpreter.defineManuallyPortedFunction(
        "IO",
        "warn_once/3",
        "public",
        warnOnce,
      );

      ERTS.callStack.reset();
      globalThis.Hologram.config.stacktraces = true;
    });

    afterEach(() => {
      globalThis.Hologram.config.stacktraces = false;
      ERTS.callStack.reset();
      delete globalThis.Elixir_IO["warn_once/3"];
      console.warn.restore();
    });

    it("prints once per key", () => {
      assert.deepStrictEqual(warnOnceFrom("my_fun"), atom("ok"));

      sinon.assert.calledOnceWithExactly(
        consoleWarnStub,
        `my warning\n  ${frameEntry("my_fun", 7)}`,
      );

      // Another line of the same function doesn't count as another caller.
      assert.deepStrictEqual(warnOnceFrom("my_fun", key, 9), atom("ok"));
      sinon.assert.calledOnce(consoleWarnStub);

      warnOnceFrom("my_fun", atom("other_key"));
      sinon.assert.calledTwice(consoleWarnStub);
    });

    it("prints the same key again for another calling function", () => {
      warnOnceFrom("my_fun");
      warnOnceFrom("other_fun");
      warnOnceFrom("my_fun");

      assert.deepStrictEqual(consoleWarnStub.args, [
        [`my warning\n  ${frameEntry("my_fun", 7)}`],
        [`my warning\n  ${frameEntry("other_fun", 7)}`],
      ]);
    });

    it("calls the message function only when it prints", () => {
      warnOnceFrom("my_fun");
      warnOnceFrom("my_fun");

      sinon.assert.calledOnce(messageBody);
    });

    it("keeps the count in elixir_config", () => {
      const counterKey = Type.tuple([
        atom("warn"),
        key,
        Type.alias("MyModule"),
        atom("my_fun"),
        integer(1),
      ]);

      const table = ERTS.etsTables.find(atom("elixir_config"), "read");

      for (const count of [0, 1, 1]) {
        warnOnceFrom("my_fun");

        assert.deepStrictEqual(table.lookup(counterKey), [
          Type.tuple([counterKey, integer(count)]),
        ]);
      }
    });

    it("collected by Code.with_diagnostics/2, once per key", () => {
      const diagnostics = collectDiagnostics(() => {
        warnOnceFrom("my_fun");
        warnOnceFrom("my_fun");
      });

      assertDiagnostics(diagnostics, [
        buildDiagnostic(
          message,
          integer(0),
          Type.nil(),
          Type.list([boxedFrameEntry("my_fun", 7)]),
        ),
      ]);

      sinon.assert.notCalled(consoleWarnStub);
    });

    // On the server the entries of Process.info/2 and IO.warn_once/3 have an app, a file and a line,
    // which hand-ported functions don't have on the client.
    it("drops the given number of stacktrace levels", () => {
      pushFrame("outer", 3);
      pushFrame("inner", 7);

      const entries = [
        "Process.info/2",
        "IO.warn_once/3",
        frameEntry("inner", 7),
        frameEntry("outer", 3),
      ];

      assertWarning(0, entries);
      assertWarning(1, entries.slice(1));
      assertWarning(2, entries.slice(2));
      assertWarning(3, entries.slice(3));
    });

    it("drops levels from the end for a negative number", () => {
      pushFrame("outer", 3);
      pushFrame("inner", 7);

      assertWarning(-1, [
        "Process.info/2",
        "IO.warn_once/3",
        frameEntry("inner", 7),
      ]);
    });

    it("prints each time when no levels are left", () => {
      pushFrame("my_fun", 7);

      for (const levels of [100, -100, 100]) {
        warnOnceThroughProxy(key, integer(levels));
      }

      assert.deepStrictEqual(consoleWarnStub.args, [
        ["my warning"],
        ["my warning"],
        ["my warning"],
      ]);
    });

    it("raises FunctionClauseError if the number of levels is not an integer", () => {
      const trace = Type.list(
        [
          ["Process", "info", 2],
          ["IO", "warn_once", 3],
        ].map(([module, name, arity]) =>
          Type.tuple([
            Type.alias(module),
            atom(name),
            integer(arity),
            Type.list(),
          ]),
        ),
      );

      assertBoxedError(
        () => warnOnceThroughProxy(key, atom("abc")),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Enum.drop/2", [trace, atom("abc")]),
      );

      sinon.assert.notCalled(messageBody);
    });

    // Client-only: on the BEAM it would delete the table of the test VM, which Elixir needs.
    it("raises ArgumentError when the app deleted elixir_config", () => {
      ERTS.etsTables.delete(
        ERTS.etsTables.find(atom("elixir_config"), "write"),
      );

      const callable = () => warnOnceFrom("my_fun");

      assertBoxedError(
        callable,
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );

      try {
        callable();
      } catch (error) {
        assert.deepStrictEqual(
          error.stacktrace.map((frame) => [frame.module, frame.function]),
          [
            ["ets", "update_counter"],
            ["IO", "warn_once"],
            ["MyModule", "my_fun"],
          ],
        );
      }

      sinon.assert.notCalled(messageBody);
      sinon.assert.notCalled(consoleWarnStub);
    });

    // Client-only: the server always has a stacktrace.
    it("prints once per key with client stacktraces off", () => {
      globalThis.Hologram.config.stacktraces = false;

      for (const levels of [0, 2, 100]) {
        assert.deepStrictEqual(
          warnOnceThroughProxy(key, integer(levels)),
          atom("ok"),
        );
      }

      sinon.assert.calledOnceWithExactly(consoleWarnStub, "my warning");
      sinon.assert.calledOnce(messageBody);

      warnOnceThroughProxy(atom("other_key"), integer(2));
      sinon.assert.calledTwice(consoleWarnStub);
    });

    // Client-only: on the BEAM it would take the name from the test VM's own device.
    it("goes to :io.put_chars/2 once another process has the name standard_error", () => {
      withScheduler((putChars) => {
        Scheduler.unregister(atom("standard_error"));
        Scheduler.register(atom("standard_error"), Scheduler.current());

        assert.deepStrictEqual(warnOnceFrom("my_fun"), atom("ok"));
        warnOnceFrom("my_fun");

        assertWarningPutToStandardError(putChars, "my warning", [
          frameEntry("my_fun", 7),
        ]);

        sinon.assert.notCalled(consoleWarnStub);
      });
    });

    // Client-only: nothing on the server waits.
    it("raises when the message function waits", () => {
      assertCallbackCantWaitError(
        () => warnOnce(key, waitingFunFixture([]), integer(0)),
        "IO.warn_once/3",
      );
    });
  });
});
