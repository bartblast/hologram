"use strict";

import {
  assert,
  assertConsoleErrorReported,
  defineInspectFixture,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Hologram_Logger from "../../../assets/js/erlang/hologram_logger.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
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
  describe("format_gen_server_terminate/1", () => {
    const format = (report) =>
      Bitstring.toText(
        Erlang_Hologram_Logger["format_gen_server_terminate/1"](report),
      );

    it("gives the text of the report", () => {
      assert.equal(
        format(terminateReport()),
        "GenServer :my_server terminating\n" +
          "** (ArithmeticError) bad argument in arithmetic expression\n" +
          "    my_file.erl:12: :my_module.my_fun/2\n" +
          "Last message: :my_message\nState: 123",
      );
    });

    it("inspects a report with values that gen_server never puts in it", () => {
      const report = terminateReport({
        client_info: tuple([int(1), tuple([atom("my_client")])]),
      });

      const text = format(report);

      assert.isTrue(text.startsWith("%{"));
      assert.include(text, "client_info: {1, {:my_client}}");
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
