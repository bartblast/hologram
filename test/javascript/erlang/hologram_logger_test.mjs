"use strict";

import {
  assert,
  assertBoxedFalse,
  assertBoxedTrue,
  assertConsoleErrorReported,
  defineInspectFixture,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Hologram_Logger from "../../../assets/js/erlang/hologram_logger.mjs";
import Erlang_Persistent_Term from "../../../assets/js/erlang/persistent_term.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atom = Type.atom;
const bin = Type.bitstring;
const int = Type.integer;
const tuple = Type.tuple;

function keyedMap(entries) {
  return Type.map(
    Object.entries(entries).map(([key, value]) => [atom(key), value]),
  );
}

const frame = tuple([
  atom("my_module"),
  atom("my_fun"),
  int(2),
  Type.keywordList([
    [atom("file"), Type.charlist("my_file.erl")],
    [atom("line"), int(12)],
  ]),
]);

function terminateReport(entries = {}) {
  return keyedMap({
    label: tuple([atom("gen_server"), atom("terminate")]),
    name: atom("my_server"),
    last_message: atom("my_message"),
    state: int(123),
    log: Type.list(),
    reason: tuple([atom("badarith"), Type.list([frame])]),
    client_info: atom("undefined"),
    process_label: atom("undefined"),
    ...entries,
  });
}

// Client-only: the server has no :hologram_logger, so these tests have no Elixir consistency tests. The
// module's compiled functions are tested in
// test/elixir/hologram/compiler/bytecode/hologram_logger_test.exs.

describe("Erlang_Hologram_Logger", () => {
  describe("can_spawn/0", () => {
    const canSpawn = Erlang_Hologram_Logger["can_spawn/0"];

    let originalScheduler;

    beforeEach(() => {
      originalScheduler = ERTS.scheduler;
    });

    afterEach(() => {
      ERTS.scheduler = originalScheduler;
    });

    it("returns true with the scheduler", () => {
      ERTS.scheduler = Scheduler;

      assertBoxedTrue(canSpawn());
    });

    it("returns false without the scheduler", () => {
      ERTS.scheduler = null;

      assertBoxedFalse(canSpawn());
    });
  });

  describe("can_wait/0", () => {
    const canWait = Erlang_Hologram_Logger["can_wait/0"];

    let originalScheduler;

    beforeEach(() => {
      originalScheduler = ERTS.scheduler;
    });

    afterEach(() => {
      ERTS.scheduler = originalScheduler;
    });

    for (const expected of [true, false]) {
      it(`returns what the scheduler says: ${expected}`, () => {
        ERTS.scheduler = {canWait: () => expected};

        assert.deepStrictEqual(canWait(), Type.boolean(expected));
      });
    }

    it("returns false without the scheduler", () => {
      ERTS.scheduler = null;

      assertBoxedFalse(canWait());
    });
  });

  describe("format_terminate/3", () => {
    const formatParts = (
      report,
      primaryLevel = "debug",
      inspectOpts = Type.keywordList(),
    ) => {
      const [text, crashReason] = Type.tupleToArray(
        Erlang_Hologram_Logger["format_terminate/3"](
          report,
          atom(primaryLevel),
          inspectOpts,
        ),
      );

      return {crashReason, printed: Bitstring.toText(text)};
    };

    const format = (...args) => formatParts(...args).printed;

    it("inspects with the given options only the values the server uses them for", () => {
      const list = Type.list([int(1), int(2), int(3)]);

      const report = terminateReport({
        last_message: list,
        name: tuple([atom("my_name"), list]),
        process_label: list,
        reason: atom("my_reason"),
        state: list,
      });

      const opts = Type.keywordList([[atom("limit"), int(2)]]);

      assert.equal(
        format(report, "debug", opts),
        "GenServer {:my_name, [1, 2, 3]} terminating\n** (stop) :my_reason\n" +
          "Process Label: [1, 2, ...]\nLast message: [1, 2, ...]\nState: [1, 2, ...]",
      );
    });

    it("inspects a report with values that OTP never puts in it", () => {
      const report = terminateReport({
        client_info: tuple([int(1), tuple([atom("my_client")])]),
      });

      const text = format(report);

      assert.isTrue(text.startsWith("%{"));
      assert.include(text, "client_info: {1, {:my_client}}");

      assert.deepStrictEqual(
        formatParts(report).crashReason,
        tuple([
          Type.errorStruct(
            "ArithmeticError",
            "bad argument in arithmetic expression",
          ),
          Type.list([frame]),
        ]),
      );
    });

    // The Elixir tests of the module compare the crash reasons with the ones Logger's translator gives.
    describe("crash reason", () => {
      const crashReason = (reason) =>
        formatParts(terminateReport({reason})).crashReason;

      const undefStruct = (reason) =>
        Type.struct("UndefinedFunctionError", [
          [atom("__exception__"), Type.boolean(true)],
          [atom("arity"), int(0)],
          [atom("function"), atom("__changeset__")],
          [atom("message"), Type.nil()],
          [atom("module"), atom("my_module")],
          [atom("reason"), reason],
        ]);

      const missingFrame = tuple([
        atom("my_module"),
        atom("__changeset__"),
        Type.list(),
        Type.list(),
      ]);

      it("undefined function, without the hint that the text has", () => {
        const reason = tuple([atom("undef"), Type.list([missingFrame])]);
        const parts = formatParts(terminateReport({reason}));

        assert.include(parts.printed, "A reflection function (__changeset__/0");

        assert.deepStrictEqual(
          parts.crashReason,
          tuple([undefStruct(Type.nil()), Type.list([missingFrame])]),
        );
      });

      it("undefined function with what is missing", () => {
        const missing = atom("function not exported");

        assert.deepStrictEqual(
          crashReason(tuple([missing, Type.list([missingFrame])])),
          tuple([undefStruct(missing), Type.list([missingFrame])]),
        );
      });

      it("undefined function with what is missing, in a frame of a fun", () => {
        const fun = Type.functionCapture("MyModule", "my_fun", 1, [], {});

        const reason = tuple([
          atom("module could not be loaded"),
          Type.list([tuple([fun, int(1), Type.list()])]),
        ]);

        assert.deepStrictEqual(crashReason(reason), reason);
      });

      it("crash with stacktraces off", () => {
        assert.deepStrictEqual(
          crashReason(tuple([atom("badarith"), Type.list()])),
          tuple([
            Type.errorStruct(
              "ArithmeticError",
              "bad argument in arithmetic expression",
            ),
            Type.list(),
          ]),
        );
      });

      // It can't be told from a crash with stacktraces off.
      it("stop reason that is a tuple with an empty list", () => {
        const reason = tuple([atom("my_reason"), Type.list()]);

        assert.deepStrictEqual(crashReason(reason), reason);
      });

      it("tuple with an empty list, with stacktraces on", () => {
        const reason = tuple([atom("badarith"), Type.list()]);

        globalThis.Hologram.config.stacktraces = true;

        try {
          const parts = formatParts(terminateReport({reason}));

          assert.include(
            parts.printed,
            "terminating\n** (stop) {:badarith, []}\nLast message",
          );

          assert.deepStrictEqual(
            parts.crashReason,
            tuple([reason, Type.list()]),
          );
        } finally {
          globalThis.Hologram.config.stacktraces = false;
        }
      });

      it("error whose exception can't be built", () => {
        const normalize = sinon
          .stub(globalThis.Elixir_Exception, "normalize/3")
          .throws(new Error("my fault"));

        try {
          const term = tuple([atom("badmap"), int(1)]);

          assert.deepStrictEqual(
            crashReason(tuple([term, Type.list([frame])])),
            tuple([
              Type.struct("BadMapError", [
                [atom("__exception__"), Type.boolean(true)],
                [atom("term"), int(1)],
              ]),
              Type.list([frame]),
            ]),
          );
        } finally {
          normalize.restore();
        }
      });
    });

    it("inspects a report with values that OTP never puts in it with the given options", () => {
      const report = terminateReport({
        client_info: tuple([int(1), tuple([atom("my_client")])]),
      });

      const fun = Type.compiledFunction(
        atom("my_module"),
        "-my_fun/0-fun-0-",
        2,
        0,
        12345,
        [],
        () => Type.bitstring("hidden"),
      );

      const opts = Type.keywordList([[atom("inspect_fun"), fun]]);

      assert.equal(format(report, "debug", opts), "hidden");
    });

    describe("text", () => {
      const banner =
        "** (ArithmeticError) bad argument in arithmetic expression";

      const frameLine = "    my_file.erl:12: :my_module.my_fun/2";

      it("crash", () => {
        assert.equal(
          format(terminateReport()),
          `GenServer :my_server terminating\n${banner}\n${frameLine}\n` +
            "Last message: :my_message\nState: 123",
        );
      });

      it("exit with a stacktrace", () => {
        const reason = tuple([atom("my_reason"), Type.list([frame])]);

        assert.equal(
          format(terminateReport({reason})),
          `GenServer :my_server terminating\n** (stop) :my_reason\n${frameLine}\n` +
            "Last message: :my_message\nState: 123",
        );
      });

      it("stop reason", () => {
        assert.equal(
          format(terminateReport({reason: atom("my_reason")})),
          "GenServer :my_server terminating\n** (stop) :my_reason\n" +
            "Last message: :my_message\nState: 123",
        );
      });

      it("crash whose top frame has args", () => {
        const argsFrame = tuple([
          atom("erlang"),
          atom("+"),
          Type.list([atom("a"), int(1)]),
          Type.list(),
        ]);

        const reason = tuple([atom("badarith"), Type.list([argsFrame])]);

        assert.include(
          format(terminateReport({reason})),
          `terminating\n${banner}\n    `,
        );
      });

      it("exit with a struct that isn't an exception", () => {
        const struct = Type.struct("MyStruct", [[atom("a"), int(1)]]);
        const reason = tuple([struct, Type.list([frame])]);

        assert.include(
          format(terminateReport({reason})),
          `terminating\n** (stop) ${Interpreter.inspect(struct)}\n`,
        );
      });

      it("exit with a plain map shaped like an exception", () => {
        const map = keyedMap({__exception__: Type.boolean(true)});
        const reason = tuple([map, Type.list([frame])]);

        assert.include(
          format(terminateReport({reason})),
          "terminating\n** (stop) %{__exception__: true}\n",
        );
      });

      // The server prints the invalid bytes as they are.
      it("crash whose message isn't valid UTF-8", () => {
        const struct = Type.struct("ArgumentError", [
          [atom("__exception__"), Type.boolean(true)],
          [atom("message"), Bitstring.fromBytes([97, 255])],
        ]);

        const reason = tuple([struct, Type.list([frame])]);

        assert.include(
          format(terminateReport({reason})),
          `terminating\n** (ArgumentError) a\uFFFD\n${frameLine}\n`,
        );
      });

      it("bad return value", () => {
        const value = tuple([atom("bad_return_value"), atom("oops")]);
        const reason = tuple([value, Type.list([frame])]);

        assert.include(
          format(terminateReport({reason})),
          "terminating\n** (stop) bad return value: :oops\n",
        );
      });

      it("stop reason that is a tuple with a list of tuples", () => {
        const list = Type.list([
          tuple([atom("a"), atom("b"), atom("c"), Type.list()]),
        ]);

        const reason = tuple([atom("my_reason"), list]);

        assert.include(
          format(terminateReport({reason})),
          "\n** (stop) {:my_reason, [{:a, :b, :c, []}]}\n",
        );
      });

      it("stop reason that is a tuple with a list of other terms", () => {
        const reason = tuple([atom("badarith"), Type.list([int(1)])]);

        assert.include(
          format(terminateReport({reason})),
          "\n** (stop) {:badarith, [1]}\n",
        );
      });

      // The server's stacktraces are never off.
      it("crash with stacktraces off", () => {
        const reason = tuple([atom("badarith"), Type.list()]);

        assert.include(
          format(terminateReport({reason})),
          `terminating\n${banner}\nLast message`,
        );
      });

      // For the same reason. An error the runtime raises itself has such a frame then.
      it("crash with a frame that has no module and function", () => {
        const nameless = tuple([Type.nil(), Type.nil(), int(0), Type.list()]);

        const reason = tuple([atom("badarith"), Type.list([nameless])]);

        assert.include(
          format(terminateReport({reason})),
          `terminating\n${banner}\nLast message`,
        );
      });

      // For the same reason. A stop reason that really is a tuple with an empty list reads
      // the same.
      it("exit with stacktraces off", () => {
        const value = tuple([atom("bad_return_value"), atom("oops")]);
        const reason = tuple([value, Type.list()]);

        assert.include(
          format(terminateReport({reason})),
          "terminating\n** (stop) bad return value: :oops\nLast message",
        );
      });

      it("process label", () => {
        assert.include(
          format(terminateReport({process_label: atom("my_label")})),
          `${frameLine}\nProcess Label: :my_label\nLast message: `,
        );
      });

      it("live client", () => {
        const client_info = tuple([
          Type.pid("client", [0, 11, 0], "client"),
          tuple([atom("my_client"), Type.list([frame])]),
        ]);

        assert.isTrue(
          format(terminateReport({client_info})).endsWith(
            "\nLast message (from :my_client): :my_message\nState: 123\n" +
              `Client :my_client is alive\n\n${frameLine}`,
          ),
        );
      });

      it("dead client", () => {
        const pid = Type.pid("client", [0, 11, 0], "client");
        const pidText = Interpreter.inspect(pid);

        assert.isTrue(
          format(
            terminateReport({client_info: tuple([pid, atom("dead")])}),
          ).endsWith(
            `\nLast message (from ${pidText}): :my_message\nState: 123\n` +
              `Client ${pidText} is dead`,
          ),
        );
      });

      // The server's stacktraces are never off.
      it("crash of a gen_event handler with stacktraces off", () => {
        const report = keyedMap({
          label: tuple([atom("gen_event"), atom("terminate")]),
          handler: atom("my_handler"),
          name: atom("my_manager"),
          last_message: atom("my_message"),
          state: int(123),
          reason: tuple([atom("EXIT"), tuple([atom("badarith"), Type.list()])]),
          process_label: atom("undefined"),
        });

        assert.equal(
          format(report),
          ":gen_event handler :my_handler installed in :my_manager terminating\n" +
            `${banner}\nLast message: :my_message\nState: 123`,
        );
      });

      // A client has other PIDs than the server.
      it("crash of a task, with its starter as a PID", () => {
        const starter = Type.pid("client", [0, 11, 0], "client");

        const report = keyedMap({
          label: tuple([Type.alias("Task.Supervisor"), atom("terminating")]),
          report: keyedMap({
            name: atom("my_task"),
            starter,
            function: atom("my_fun"),
            args: Type.list([int(1)]),
            reason: tuple([atom("badarith"), Type.list()]),
            process_label: atom("undefined"),
          }),
        });

        assert.equal(
          format(report),
          `Task :my_task started from ${Interpreter.inspect(starter)} terminating\n${banner}\n` +
            "Function: :my_fun\n    Args: [1]",
        );
      });

      it("dead client of a gen_statem", () => {
        const pid = Type.pid("client", [0, 11, 0], "client");

        const report = keyedMap({
          label: tuple([atom("gen_statem"), atom("terminate")]),
          name: atom("my_statem"),
          queue: Type.list(),
          postponed: Type.list(),
          callback_mode: atom("state_functions"),
          state_enter: Type.boolean(true),
          state: int(123),
          reason: tuple([atom("error"), atom("badarith"), Type.list([frame])]),
          client_info: tuple([pid, atom("dead")]),
          process_label: atom("undefined"),
        });

        assert.equal(
          format(report),
          `:gen_statem :my_statem terminating\n${banner}\n${frameLine}\n` +
            "Queue: []\nPostponed: []\nState: 123\n" +
            "Callback mode: :state_functions, state_enter: true\n" +
            `Client ${Interpreter.inspect(pid)} is dead`,
        );
      });

      for (const level of ["all", "info", "warning"]) {
        it(`live client, at the ${level} level`, () => {
          const client_info = tuple([
            Type.pid("client", [0, 11, 0], "client"),
            tuple([atom("my_client"), Type.list([frame])]),
          ]);

          assert.equal(
            format(terminateReport({client_info}), level),
            `GenServer :my_server terminating\n${banner}\n${frameLine}\n` +
              "Last message (from :my_client): :my_message",
          );
        });
      }

      it("dead client, at another level than debug", () => {
        const pid = Type.pid("client", [0, 11, 0], "client");
        const client_info = tuple([pid, atom("dead")]);

        assert.equal(
          format(terminateReport({client_info}), "warning"),
          `GenServer :my_server terminating\n${banner}\n${frameLine}\n` +
            `Last message (from ${Interpreter.inspect(pid)}): :my_message`,
        );
      });
    });

    // On the server the formatter of Elixir's Logger crashes on such a value, and Erlang prints the raw
    // message with the failure of the formatter.
    describe("value that can't be inspected", () => {
      const value = Type.struct("MyApp.Faulty", [[atom("a"), int(1)]]);

      const valueText = "%{__struct__: MyApp.Faulty, a: 1}";
      const faultText = "(message derivation failed: ** (throw) :my_failure)";
      const faultyText = `${valueText} ${faultText}`;

      const frameLine = "    my_file.erl:12: :my_module.my_fun/2";
      const banner = `** (ArithmeticError) bad argument in arithmetic expression\n${frameLine}`;

      let fail, undefineInspectFixture;

      const failWith = (kind) => () => {
        throw new HologramBoxedError(atom("my_failure"), atom(kind));
      };

      beforeEach(() => {
        fail = failWith("throw");

        undefineInspectFixture = defineInspectFixture({
          implementations: {"MyApp.Faulty": () => fail()},
          structFields: {"MyApp.Faulty": ["a"]},
        });
      });

      afterEach(() => {
        undefineInspectFixture();
        delete globalThis.Elixir_MyApp_FaultyError;
      });

      const terminateText = (reasonText, stateText = "123") =>
        `GenServer :my_server terminating\n${reasonText}\n` +
        `Last message: :my_message\nState: ${stateText}`;

      const exception = (fields = []) =>
        Type.struct("MyApp.FaultyError", [
          [atom("__exception__"), Type.boolean(true)],
          ...fields,
        ]);

      describe("in each part of the report", () => {
        it("state", () => {
          assert.equal(
            format(terminateReport({state: value})),
            terminateText(banner, faultyText),
          );
        });

        it("state with the value inside", () => {
          const state = keyedMap({b: Type.list([value])});

          assert.equal(
            format(terminateReport({state})),
            terminateText(banner, `%{b: [${valueText}]} ${faultText}`),
          );
        });

        it("last message", () => {
          assert.equal(
            format(terminateReport({last_message: value})),
            `GenServer :my_server terminating\n${banner}\n` +
              `Last message: ${faultyText}\nState: 123`,
          );
        });

        it("name, process label and client name", () => {
          const client_info = tuple([
            Type.pid("client", [0, 11, 0], "client"),
            tuple([value, Type.list()]),
          ]);

          assert.equal(
            format(
              terminateReport({name: value, process_label: value, client_info}),
            ),
            `GenServer ${faultyText} terminating\n${banner}\n` +
              `Process Label: ${faultyText}\n` +
              `Last message (from ${faultyText}): :my_message\nState: 123\n` +
              `Client ${faultyText} is alive`,
          );
        });

        it("every value", () => {
          assert.equal(
            format(
              terminateReport({
                last_message: value,
                reason: value,
                state: value,
              }),
            ),
            `GenServer :my_server terminating\n** (stop) ${faultyText}\n` +
              `Last message: ${faultyText}\nState: ${faultyText}`,
          );
        });

        const nocatch = tuple([atom("nocatch"), value]);
        const badReturn = tuple([atom("bad_return_value"), value]);

        for (const [name, reason, reasonText] of [
          ["the value", value, `** (stop) ${faultyText}`],
          [
            "a throw",
            nocatch,
            `** (stop) {:nocatch, ${valueText}} ${faultText}`,
          ],
          [
            "a bad return value",
            badReturn,
            `** (stop) {:bad_return_value, ${valueText}} ${faultText}`,
          ],
          [
            "a reason whose normalizing fails",
            tuple([atom("badarg"), value]),
            `** (ArgumentError) argument error: ${faultyText}`,
          ],
          [
            "a reason whose message fails",
            tuple([atom("case_clause"), value]),
            `** (CaseClauseError) %{__struct__: CaseClauseError, __exception__: true, term: ${valueText}} ${faultText}`,
          ],
        ]) {
          it(`reason that is ${name}, with a stacktrace`, () => {
            assert.equal(
              format(
                terminateReport({reason: tuple([reason, Type.list([frame])])}),
              ),
              terminateText(`${reasonText}\n${frameLine}`),
            );
          });

          // The server's stacktraces are never off.
          it(`reason that is ${name}, with stacktraces off`, () => {
            assert.equal(
              format(terminateReport({reason: tuple([reason, Type.list()])})),
              terminateText(reasonText),
            );
          });
        }

        it("reason that is a throw without a stacktrace", () => {
          assert.equal(
            format(terminateReport({reason: nocatch})),
            terminateText(`** (stop) {:nocatch, ${valueText}} ${faultText}`),
          );
        });

        it("reason whose message/1 fails", () => {
          globalThis.Elixir_MyApp_FaultyError = {"message/1": () => fail()};

          const reason = tuple([
            exception([[atom("a"), int(1)]]),
            Type.list([frame]),
          ]);

          assert.equal(
            format(terminateReport({reason})),
            terminateText(
              `** (MyApp.FaultyError) %{__struct__: MyApp.FaultyError, __exception__: true, a: 1} ${faultText}\n${frameLine}`,
            ),
          );
        });

        it("reason whose message/1 and blame/2 fail", () => {
          const blame = sinon.spy(failWith("exit"));
          const message = sinon.spy(() => fail());

          globalThis.Elixir_MyApp_FaultyError = {
            "blame/2": blame,
            "message/1": message,
          };

          const reason = tuple([exception(), Type.list([frame])]);

          assert.equal(
            format(terminateReport({reason})),
            terminateText(
              `** (MyApp.FaultyError) %{__struct__: MyApp.FaultyError, __exception__: true} ${faultText}\n${frameLine}`,
            ),
          );

          sinon.assert.notCalled(blame);
          sinon.assert.calledOnce(message);
        });

        it("reason whose message/1 fails, while the text of another error is worked out", () => {
          const reason = tuple([exception(), Type.list([frame])]);

          globalThis.Elixir_MyApp_FaultyError = {"message/1": () => fail()};

          let innerText = null;

          globalThis.Elixir_MyApp_LoggingError = {
            "message/1": () => {
              innerText = format(terminateReport({reason}));
              return bin("my message");
            },
          };

          try {
            const error = new HologramBoxedError(
              Type.struct("MyApp.LoggingError", [
                [atom("__exception__"), Type.boolean(true)],
              ]),
            );

            assert.include(error.message, "(MyApp.LoggingError) my message");
          } finally {
            delete globalThis.Elixir_MyApp_LoggingError;
          }

          assert.equal(
            innerText,
            terminateText(
              `** (MyApp.FaultyError) %{__struct__: MyApp.FaultyError, __exception__: true} ${faultText}\n${frameLine}`,
            ),
          );
        });

        it("reason whose text from format_exit/1 isn't valid UTF-8", () => {
          const formatExit = sinon
            .stub(globalThis.Elixir_Exception, "format_exit/1")
            .returns(Bitstring.fromBytes([97, 255]));

          try {
            assert.equal(
              format(terminateReport({reason: atom("my_reason")})),
              terminateText("** (stop) a\uFFFD"),
            );
          } finally {
            formatExit.restore();
          }
        });

        it("client whose stacktrace can't be formatted", () => {
          const client_info = tuple([
            Type.pid("client", [0, 11, 0], "client"),
            tuple([atom("my_client"), Type.list([frame])]),
          ]);

          const formatStacktrace = sinon
            .stub(globalThis.Elixir_Exception, "format_stacktrace/1")
            .callsFake(() => fail());

          try {
            assert.equal(
              format(terminateReport({client_info, reason: atom("my_reason")})),
              "GenServer :my_server terminating\n** (stop) :my_reason\n" +
                "Last message (from :my_client): :my_message\nState: 123\n" +
                "Client :my_client is alive",
            );
          } finally {
            formatStacktrace.restore();
          }
        });

        it("reason whose text only format_exit/1 can't give", () => {
          const formatExit = sinon
            .stub(globalThis.Elixir_Exception, "format_exit/1")
            .callsFake(() => fail());

          try {
            assert.equal(
              format(terminateReport({reason: atom("my_reason")})),
              terminateText(`** (stop) :my_reason ${faultText}`),
            );
          } finally {
            formatExit.restore();
          }
        });

        it("reason with a stacktrace that can't be formatted", () => {
          const formatStacktrace = sinon
            .stub(globalThis.Elixir_Exception, "format_stacktrace/1")
            .callsFake(() => fail());

          try {
            assert.equal(
              format(terminateReport()),
              terminateText(
                "** (ArithmeticError) bad argument in arithmetic expression",
              ),
            );
          } finally {
            formatStacktrace.restore();
          }
        });
      });

      it("names an exit from the printing", () => {
        fail = failWith("exit");

        assert.equal(
          format(terminateReport({reason: value, state: value})),
          terminateText(
            `** (stop) ${valueText} (message derivation failed: ** (exit) :my_failure)`,
            `${valueText} (message derivation failed: ** (exit) :my_failure)`,
          ),
        );
      });

      it("names a JS error from the printing", () => {
        fail = () => {
          throw new Error("my fault");
        };

        assert.equal(
          format(terminateReport({reason: value, state: value})),
          terminateText(
            `** (stop) ${valueText} (message derivation failed: my fault)`,
            `${valueText} (message derivation failed: my fault)`,
          ),
        );
      });

      it("doesn't show the value with a custom default inspect_fun that fails", () => {
        const key = tuple([Type.alias("Inspect.Opts"), atom("inspect_fun")]);

        const fun = Type.compiledFunction(
          atom("my_module"),
          "-my_fun/0-fun-0-",
          2,
          0,
          12345,
          [],
          (term, opts) => globalThis.Elixir_Inspect["inspect/2"](term, opts),
        );

        Erlang_Persistent_Term["put/2"](key, fun);

        try {
          const text =
            "a value that can't be inspected (message derivation failed: ** (throw) a value that can't be inspected)";

          const reason = tuple([value, Type.list([frame])]);

          assert.equal(
            format(terminateReport({reason, state: value})),
            terminateText(`** (stop) ${text}\n${frameLine}`, text),
          );
        } finally {
          Erlang_Persistent_Term["erase/1"](key);
        }
      });

      for (const kind of ["throw", "exit"]) {
        it(`doesn't show the message of an exception the custom default inspect_fun ends with by ${kind}`, () => {
          fail = () => {
            throw new HologramBoxedError(
              Type.errorStruct("MyRaisedType", "my secret"),
              atom(kind),
            );
          };

          const key = tuple([Type.alias("Inspect.Opts"), atom("inspect_fun")]);

          const fun = Type.compiledFunction(
            atom("my_module"),
            "-my_fun/0-fun-0-",
            2,
            0,
            12345,
            [],
            (term, opts) => globalThis.Elixir_Inspect["inspect/2"](term, opts),
          );

          Erlang_Persistent_Term["put/2"](key, fun);

          try {
            const text = `a value that can't be inspected (message derivation failed: ** (${kind}) a value that can't be inspected)`;

            const reason = tuple([value, Type.list([frame])]);

            assert.equal(
              format(terminateReport({reason, state: value})),
              terminateText(`** (stop) ${text}\n${frameLine}`, text),
            );
          } finally {
            Erlang_Persistent_Term["erase/1"](key);
          }
        });
      }

      const faultyFrame = tuple([
        atom("my_module"),
        atom("my_fun"),
        Type.list([value]),
        Type.list(),
      ]);

      for (const [name, entries] of [
        ["the state", {state: value}],
        [
          "an arg in the stacktrace",
          {reason: tuple([atom("badarith"), Type.list([faultyFrame])])},
        ],
        [
          "an arg in the stacktrace of the client",
          {
            client_info: tuple([
              Type.pid("client", [0, 11, 0], "client"),
              tuple([atom("my_client"), Type.list([faultyFrame])]),
            ]),
          },
        ],
        ["a stop reason", {reason: value}],
        [
          "a reason that is normalized",
          {reason: tuple([tuple([atom("badarg"), value]), Type.list([frame])])},
        ],
      ]) {
        it(`lets an exit signal that ends the process while ${name} is printed through`, () => {
          const processExit = new ProcessExit(atom("my_reason"));

          fail = () => {
            throw processExit;
          };

          let caught = null;

          try {
            format(terminateReport(entries));
          } catch (error) {
            caught = error;
          }

          assert.strictEqual(caught, processExit);
          assert.isFalse(HologramBoxedError.deferring);
        });
      }
    });

    describe("deferring", () => {
      const value = Type.struct("MyApp.Faulty", [[atom("a"), int(1)]]);

      let inspectFaulty, undefineInspectFixture;

      beforeEach(() => {
        undefineInspectFixture = defineInspectFixture({
          implementations: {"MyApp.Faulty": () => inspectFaulty()},
          structFields: {"MyApp.Faulty": ["a"]},
        });
      });

      afterEach(() => {
        undefineInspectFixture();
        HologramBoxedError.deferring = false;
      });

      for (const previous of [false, true]) {
        it(`is on only while the text is worked out, when it was ${previous}`, () => {
          let during = null;

          inspectFaulty = () => {
            during = HologramBoxedError.deferring;
            throw new Error("my fault");
          };

          HologramBoxedError.deferring = previous;
          const text = format(terminateReport({state: value}));

          assert.include(text, "message derivation failed: my fault");
          assert.isTrue(during);
          assert.equal(HologramBoxedError.deferring, previous);
        });
      }

      it("is off after an exit signal that ends the process, which gets through", () => {
        const processExit = new ProcessExit(atom("my_reason"));

        inspectFaulty = () => {
          throw processExit;
        };

        let caught = null;

        try {
          format(terminateReport({state: value}));
        } catch (error) {
          caught = error;
        }

        assert.strictEqual(caught, processExit);
        assert.isFalse(HologramBoxedError.deferring);
      });
    });
  });

  describe("print/2", () => {
    const print = Erlang_Hologram_Logger["print/2"];

    let stubs;

    beforeEach(() => {
      stubs = {
        debug: sinon.stub(console, "debug"),
        error: sinon.stub(console, "error"),
        info: sinon.stub(console, "info"),
        warn: sinon.stub(console, "warn"),
      };
    });

    afterEach(() => {
      Object.values(stubs).forEach((stub) => stub.restore());
    });

    const methodsByLevel = {
      emergency: "error",
      alert: "error",
      critical: "error",
      error: "error",
      warning: "warn",
      notice: "info",
      info: "info",
      debug: "debug",
    };

    for (const [level, method] of Object.entries(methodsByLevel)) {
      it(`prints ${level} with console.${method}`, () => {
        assert.deepStrictEqual(print(atom(level), bin("zażółć")), atom("ok"));

        sinon.assert.calledOnceWithExactly(stubs[method], "zażółć");

        for (const [otherMethod, stub] of Object.entries(stubs)) {
          if (otherMethod !== method) {
            sinon.assert.notCalled(stub);
          }
        }
      });
    }

    it("builds the report of an error raised in a replaced console", () => {
      assertConsoleErrorReported(stubs.error, () =>
        print(atom("error"), bin("x")),
      );
    });

    it("returns ok when the console raises", () => {
      stubs.error.throws(new Error("my error"));

      assert.deepStrictEqual(print(atom("error"), bin("x")), atom("ok"));
    });

    it("lets an exit signal that ends the process through", () => {
      const processExit = new ProcessExit(atom("my_reason"));
      stubs.error.throws(processExit);

      let caught = null;

      try {
        print(atom("error"), bin("x"));
      } catch (error) {
        caught = error;
      }

      assert.strictEqual(caught, processExit);
    });
  });
});
