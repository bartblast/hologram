"use strict";

import {
  assert,
  assertConsoleErrorReported,
  boxedErrorMessage,
  buildCantWaitHereErrorMsg,
  clauseFunFixture,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Logger from "../../../assets/js/erlang/logger.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atom = Type.atom;
const bin = Type.bitstring;
const int = Type.integer;
const tuple = Type.tuple;

const emptyMap = Type.map();

function buildFun(arity, callback) {
  return clauseFunFixture(
    arity,
    [
      {
        params: (_context) =>
          Array.from({length: arity}, (_item, index) =>
            Type.variablePattern(`arg_${index}`),
          ),
        guards: [],
        body: (context) =>
          callback(
            ...Array.from(
              {length: arity},
              (_item, index) => context.vars[`arg_${index}`],
            ),
          ),
      },
    ],
    Interpreter.buildContext({module: atom("my_module")}),
  );
}

function keyedMap(entries) {
  return Type.map(
    Object.entries(entries).map(([key, value]) => [atom(key), value]),
  );
}

function domainMeta(...names) {
  return keyedMap({domain: Type.list(names.map((name) => atom(name)))});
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

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/logger_test.exs
// Always update both together.

describe("Erlang_Logger", () => {
  const log_allowed = Erlang_Logger["log_allowed/4"];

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
    delete globalThis.Erlang_Io_Lib;
  });

  // Logs the message at the error level and returns the printed text without the level, or null when
  // nothing was printed.
  const logError = (message, metadata = emptyMap, location = emptyMap) => {
    const result = log_allowed(location, atom("error"), message, metadata);

    assert.deepStrictEqual(result, atom("ok"));

    if (stubs.error.notCalled) {
      return null;
    }

    sinon.assert.calledOnce(stubs.error);
    assert.lengthOf(stubs.error.firstCall.args, 1);

    const text = stubs.error.firstCall.args[0];
    assert.isTrue(text.startsWith("[error] "));

    return text.slice("[error] ".length);
  };

  // The unit tests have no compiled io_lib. The real one is tested in
  // test/elixir/hologram/compiler/bytecode/otp_servers_test.exs.
  const stubIoLib = () => {
    const format = sinon.spy((_format, _args) =>
      Type.list([Type.charlist("my "), bin("text")]),
    );

    globalThis.Erlang_Io_Lib = {"format/2": format};

    return format;
  };

  describe("log_allowed/4", () => {
    describe("level", () => {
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
          const result = log_allowed(
            emptyMap,
            atom(level),
            bin("my message"),
            emptyMap,
          );

          assert.deepStrictEqual(result, atom("ok"));

          sinon.assert.calledOnceWithExactly(
            stubs[method],
            `[${level}] my message`,
          );

          for (const [otherMethod, stub] of Object.entries(stubs)) {
            if (otherMethod !== method) {
              sinon.assert.notCalled(stub);
            }
          }
        });
      }
    });

    describe("string", () => {
      it("binary", () => {
        assert.equal(logError(bin("zażółć")), "zażółć");
      });

      it("charlist", () => {
        assert.equal(logError(Type.charlist("zażółć")), "zażółć");
      });

      it("chardata", () => {
        const message = Type.list([
          bin("abc"),
          int(32),
          Type.list([Type.charlist("xyz")]),
        ]);

        assert.equal(logError(message), "abc xyz");
      });

      it("empty list", () => {
        assert.equal(logError(Type.list()), "");
      });

      it("inspects invalid chardata", () => {
        const message = Type.list([bin("abc"), atom("xyz")]);

        assert.equal(logError(message), '["abc", :xyz]');
      });
    });

    describe("format and args", () => {
      it("goes through io_lib:format/2", () => {
        const format = stubIoLib();
        const formatText = Type.charlist("~p");
        const args = Type.list([int(1)]);

        assert.equal(logError(tuple([formatText, args])), "my text");
        sinon.assert.calledOnceWithExactly(format, formatText, args);
      });

      it("inspects the message when formatting raises", () => {
        globalThis.Erlang_Io_Lib = {
          "format/2": () => Interpreter.raiseArgumentError("my error"),
        };

        const message = tuple([bin("~p"), Type.list()]);

        assert.equal(logError(message), '{"~p", []}');
      });
    });

    describe("fun and arg", () => {
      it("prints the string the fun returns for the arg", () => {
        const fun = buildFun(1, (arg) => arg);

        assert.equal(logError(tuple([fun, bin("my arg")])), "my arg");
      });

      it("prints the format and args the fun returns", () => {
        stubIoLib();

        const fun = buildFun(1, (_arg) => tuple([bin("~p"), Type.list()]));

        assert.equal(logError(tuple([fun, int(1)])), "my text");
      });

      it("prints the report the fun returns", () => {
        const fun = buildFun(1, (arg) => keyedMap({a: arg}));

        assert.equal(logError(tuple([fun, int(1)])), "[a: 1]");
      });

      it("uses the metadata the fun returns", () => {
        const fun = buildFun(1, (arg) =>
          tuple([arg, domainMeta("otp", "sasl")]),
        );

        assert.isNull(logError(tuple([fun, bin("my arg")])));
      });

      it("prints the message of a fun that returns metadata", () => {
        const fun = buildFun(1, (arg) => tuple([arg, keyedMap({a: int(1)})]));

        assert.equal(logError(tuple([fun, bin("my arg")])), "my arg");
      });

      it("prints nothing when the fun returns ignore", () => {
        const fun = buildFun(1, (_arg) => atom("ignore"));

        assert.isNull(logError(tuple([fun, int(1)])));
      });

      it("inspects the message when the fun raises", () => {
        const fun = buildFun(1, (_arg) =>
          Interpreter.raiseArgumentError("my error"),
        );

        const message = tuple([fun, int(1)]);

        assert.equal(logError(message), Interpreter.inspect(message));
      });
    });

    describe("report", () => {
      it("map without a report callback", () => {
        assert.equal(logError(keyedMap({a: int(1)})), "[a: 1]");
      });

      it("keyword list without a report callback", () => {
        const report = Type.keywordList([[atom("a"), int(1)]]);

        assert.equal(logError(report), "[a: 1]");
      });

      it("report callback with arity 1", () => {
        const format = stubIoLib();
        const report = keyedMap({a: int(1)});
        const args = Type.list([report]);
        const fun = buildFun(1, (arg) => tuple([bin("~p"), Type.list([arg])]));

        assert.equal(logError(report, keyedMap({report_cb: fun})), "my text");
        sinon.assert.calledOnceWithExactly(format, bin("~p"), args);
      });

      it("report callback with arity 2", () => {
        const fun = buildFun(2, (report, config) =>
          bin(Interpreter.inspect(tuple([report, config]))),
        );

        assert.equal(
          logError(keyedMap({a: int(1)}), keyedMap({report_cb: fun})),
          "{%{a: 1}, %{chars_limit: :unlimited, depth: :unlimited, single_line: false}}",
        );
      });

      it("inspects the report when the report callback raises", () => {
        const fun = buildFun(1, (_report) =>
          Interpreter.raiseArgumentError("my error"),
        );

        assert.equal(
          logError(keyedMap({a: int(1)}), keyedMap({report_cb: fun})),
          "%{a: 1}",
        );
      });
    });

    // Client-only: on the server any code can wait. The logger drops the error, so the callback keeps it.
    describe("callback that waits", () => {
      let message;

      const waitingFun = (arity) =>
        buildFun(arity, () => {
          try {
            return Interpreter.raiseCantWaitHereError("wait");
          } catch (error) {
            message = boxedErrorMessage(error);
            return bin("my text");
          }
        });

      const expectedMessage =
        "(Hologram.MisuseError) " +
        buildCantWaitHereErrorMsg("wait", "a callback passed to the logger");

      beforeEach(() => {
        message = null;
      });

      it("names the logger in the error for the fun of a message", () => {
        logError(tuple([waitingFun(1), int(1)]));

        assert.equal(message, expectedMessage);
      });

      for (const arity of [1, 2]) {
        it(`names the logger in the error for a report callback with arity ${arity}`, () => {
          logError(
            keyedMap({a: int(1)}),
            keyedMap({report_cb: waitingFun(arity)}),
          );

          assert.equal(message, expectedMessage);
        });
      }
    });

    describe("reports that are left out", () => {
      it("OTP's supervisor and crash reports", () => {
        assert.isNull(logError(bin("x"), domainMeta("otp", "sasl")));
      });

      it("domain given in the metadata of the process", () => {
        const key = atom("$logger_metadata$");
        ERTS.processDictionary.put(key, domainMeta("otp", "sasl"));

        try {
          assert.isNull(logError(bin("x")));
        } finally {
          ERTS.processDictionary.delete(key);
        }
      });

      it("domain a message fun puts in the metadata of the process", () => {
        const key = atom("$logger_metadata$");

        const fun = buildFun(1, (arg) => {
          ERTS.processDictionary.put(key, domainMeta("otp", "sasl"));
          return arg;
        });

        try {
          assert.isNull(logError(tuple([fun, bin("x")])));
        } finally {
          ERTS.processDictionary.delete(key);
        }
      });

      it("domain a message fun that raises puts in the metadata of the process", () => {
        const key = atom("$logger_metadata$");

        const fun = buildFun(1, (_arg) => {
          ERTS.processDictionary.put(key, domainMeta("otp", "sasl"));
          Interpreter.raiseArgumentError("my error");
        });

        try {
          assert.isNull(logError(tuple([fun, bin("x")])));
        } finally {
          ERTS.processDictionary.delete(key);
        }
      });

      it("message with a fun that raises", () => {
        const fun = buildFun(1, (_arg) =>
          Interpreter.raiseArgumentError("my error"),
        );

        assert.isNull(
          logError(tuple([fun, int(1)]), domainMeta("otp", "sasl")),
        );
      });

      it("report with a callback that raises, by the domain the fun returns", () => {
        const buildMessage = (domainMetadata) => {
          const callback = buildFun(1, (_report) =>
            Interpreter.raiseArgumentError("my error"),
          );

          const metadata = Type.mapMerge(
            domainMetadata,
            keyedMap({report_cb: callback}),
          );

          const fun = buildFun(1, (_arg) =>
            tuple([keyedMap({a: int(1)}), metadata]),
          );

          return tuple([fun, int(1)]);
        };

        const saslMetadata = domainMeta("otp", "sasl");
        const elixirMessage = buildMessage(domainMeta("elixir"));

        assert.isNull(logError(buildMessage(saslMetadata)));

        assert.equal(
          logError(elixirMessage, saslMetadata),
          Interpreter.inspect(elixirMessage),
        );
      });

      it("supervisor reports of error_logger", () => {
        assert.isNull(logError(bin("x"), domainMeta("supervisor_report")));
      });

      it("domain given in the location", () => {
        assert.isNull(logError(bin("x"), emptyMap, domainMeta("otp", "sasl")));
      });

      it("keeps the other reports of OTP", () => {
        assert.equal(logError(bin("x"), domainMeta("otp")), "x");
      });

      it("keeps a message with another domain", () => {
        assert.equal(logError(bin("x"), domainMeta("elixir")), "x");
      });
    });

    describe("gen_server terminate report", () => {
      const banner =
        "** (ArithmeticError) bad argument in arithmetic expression";

      const frameLine = "    my_file.erl:12: :my_module.my_fun/2";

      it("crash", () => {
        assert.equal(
          logError(terminateReport()),
          `GenServer :my_server terminating\n${banner}\n${frameLine}\n` +
            "Last message: :my_message\nState: 123",
        );
      });

      it("ignores the report callback", () => {
        const fun = buildFun(1, (_report) => tuple([bin("x"), Type.list()]));

        assert.include(
          logError(terminateReport(), keyedMap({report_cb: fun})),
          "GenServer :my_server terminating",
        );
      });

      it("exit with a stacktrace", () => {
        const reason = tuple([atom("my_reason"), Type.list([frame])]);

        assert.equal(
          logError(terminateReport({reason})),
          `GenServer :my_server terminating\n** (stop) :my_reason\n${frameLine}\n` +
            "Last message: :my_message\nState: 123",
        );
      });

      it("stop reason", () => {
        assert.equal(
          logError(terminateReport({reason: atom("my_reason")})),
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
          logError(terminateReport({reason})),
          `terminating\n${banner}\n    `,
        );
      });

      it("exit with a struct that isn't an exception", () => {
        const struct = Type.struct("MyStruct", [[atom("a"), int(1)]]);
        const reason = tuple([struct, Type.list([frame])]);

        assert.include(
          logError(terminateReport({reason})),
          `terminating\n** (stop) ${Interpreter.inspect(struct)}\n`,
        );
      });

      it("exit with a plain map shaped like an exception", () => {
        const map = keyedMap({__exception__: Type.boolean(true)});
        const reason = tuple([map, Type.list([frame])]);

        assert.include(
          logError(terminateReport({reason})),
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
          logError(terminateReport({reason})),
          `terminating\n** (ArgumentError) a\uFFFD\n${frameLine}\n`,
        );
      });

      it("bad return value", () => {
        const value = tuple([atom("bad_return_value"), atom("oops")]);
        const reason = tuple([value, Type.list([frame])]);

        assert.include(
          logError(terminateReport({reason})),
          "terminating\n** (stop) bad return value: :oops\n",
        );
      });

      it("stop reason that is a tuple with a list of tuples", () => {
        const list = Type.list([
          tuple([atom("a"), atom("b"), atom("c"), Type.list()]),
        ]);

        const reason = tuple([atom("my_reason"), list]);

        assert.include(
          logError(terminateReport({reason})),
          "\n** (stop) {:my_reason, [{:a, :b, :c, []}]}\n",
        );
      });

      it("stop reason that is a tuple with a list of other terms", () => {
        const reason = tuple([atom("badarith"), Type.list([int(1)])]);

        assert.include(
          logError(terminateReport({reason})),
          "\n** (stop) {:badarith, [1]}\n",
        );
      });

      // Client-only: the server's stacktraces are never off.
      it("crash with stacktraces off", () => {
        const reason = tuple([atom("badarith"), Type.list()]);

        assert.include(
          logError(terminateReport({reason})),
          `terminating\n${banner}\nLast message`,
        );
      });

      // Client-only, for the same reason. A stop reason that really is a tuple with an empty list reads
      // the same.
      it("exit with stacktraces off", () => {
        const value = tuple([atom("bad_return_value"), atom("oops")]);
        const reason = tuple([value, Type.list()]);

        assert.include(
          logError(terminateReport({reason})),
          "terminating\n** (stop) bad return value: :oops\nLast message",
        );
      });

      it("process label", () => {
        assert.include(
          logError(terminateReport({process_label: atom("my_label")})),
          `${frameLine}\nProcess Label: :my_label\nLast message: `,
        );
      });

      it("live client", () => {
        const client_info = tuple([
          Type.pid("client", [0, 11, 0], "client"),
          tuple([atom("my_client"), Type.list([frame])]),
        ]);

        assert.isTrue(
          logError(terminateReport({client_info})).endsWith(
            "\nLast message (from :my_client): :my_message\nState: 123\n" +
              `Client :my_client is alive\n\n${frameLine}`,
          ),
        );
      });

      it("dead client", () => {
        const pid = Type.pid("client", [0, 11, 0], "client");
        const pidText = Interpreter.inspect(pid);

        assert.isTrue(
          logError(
            terminateReport({client_info: tuple([pid, atom("dead")])}),
          ).endsWith(
            `\nLast message (from ${pidText}): :my_message\nState: 123\n` +
              `Client ${pidText} is dead`,
          ),
        );
      });
    });

    // Client-only: the server has no console, and an exit signal ends the process at once there.
    describe("errors", () => {
      it("lets an exit signal that ends the process through", () => {
        const processExit = new ProcessExit(atom("my_reason"));

        const fun = buildFun(1, (_arg) => {
          throw processExit;
        });

        let caught = null;

        try {
          log_allowed(emptyMap, atom("error"), tuple([fun, int(1)]), emptyMap);
        } catch (error) {
          caught = error;
        }

        assert.strictEqual(caught, processExit);
        sinon.assert.notCalled(stubs.error);
      });

      it("builds the report of an error raised in a replaced console", () => {
        assertConsoleErrorReported(stubs.error, () =>
          log_allowed(emptyMap, atom("error"), bin("x"), emptyMap),
        );
      });

      it("returns ok when the console raises", () => {
        stubs.error.throws(new Error("my error"));

        assert.deepStrictEqual(
          log_allowed(emptyMap, atom("error"), bin("x"), emptyMap),
          atom("ok"),
        );
      });
    });
  });
});
