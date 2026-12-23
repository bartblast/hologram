"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  assertConsoleErrorReported,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import StandardDevices from "../../../assets/js/erts/standard_devices.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atom = Type.atom;
const bin = Type.bitstring;
const int = Type.integer;
const list = Type.list;
const tuple = Type.tuple;

const eof = atom("eof");
const latin1 = atom("latin1");
const ok = atom("ok");
const unicode = atom("unicode");

function error(reason) {
  return tuple([atom("error"), reason]);
}

const enotsup = error(atom("enotsup"));

// The [module, function, args] of a call that returns the term.
function callReturning(term) {
  return [
    atom("maps"),
    atom("get"),
    list([atom("k"), Type.map([[atom("k"), term]])]),
  ];
}

const failingCall = [atom("maps"), atom("get"), list([atom("k"), Type.map()])];

describe("StandardDevices", () => {
  let calls, clock;

  beforeEach(() => {
    StandardDevices.reset();

    clock = sinon.useFakeTimers({toFake: ["setTimeout", "clearTimeout"]});
    calls = [];

    sinon.stub(console, "log").callsFake((...args) => {
      calls.push(["log", ...args]);
    });

    sinon.stub(console, "error").callsFake((...args) => {
      calls.push(["error", ...args]);
    });
  });

  afterEach(() => {
    StandardDevices.reset();
    sinon.restore();
    clock.restore();
  });

  function requestStandardError(request) {
    return StandardDevices.request(StandardDevices.standardErrorPid, request);
  }

  function requestUser(request) {
    return StandardDevices.request(StandardDevices.userPid, request);
  }

  function assertUnknownToStandardError(request) {
    assertBoxedStrictEqual(
      requestStandardError(request),
      error(tuple([atom("request"), request])),
    );
  }

  function assertUnknownToUser(request) {
    assertBoxedStrictEqual(requestUser(request), error(atom("request")));
  }

  it("is available as ERTS.standardDevices", () => {
    assert.strictEqual(ERTS.standardDevices, StandardDevices);
  });

  it("gives the devices low PIDs", () => {
    assert.equal(Interpreter.inspect(StandardDevices.userPid), "#PID<0.1.0>");

    assert.equal(
      Interpreter.inspect(StandardDevices.standardErrorPid),
      "#PID<0.2.0>",
    );
  });

  describe("groupLeader", () => {
    it("is the user device by default", () => {
      assert.strictEqual(StandardDevices.groupLeader, StandardDevices.userPid);
    });

    it("can be set", () => {
      StandardDevices.groupLeader = ERTS.INIT_PID;
      assert.strictEqual(StandardDevices.groupLeader, ERTS.INIT_PID);
    });
  });

  describe("display()", () => {
    it("prints the term in Erlang syntax as a line on user", () => {
      StandardDevices.display(tuple([atom("a"), bin("b"), list([int(1)])]));

      assert.deepStrictEqual(calls, [["log", '{a,<<"b">>,[1]}']]);
    });
  });

  describe("isDevice()", () => {
    it("is true for the devices, also for a copy of their PID", () => {
      const {node, segments} = StandardDevices.userPid;
      const copy = Type.pid(node, segments.slice());

      assert.isTrue(StandardDevices.isDevice(copy));
      assert.isTrue(StandardDevices.isDevice(StandardDevices.userPid));
      assert.isTrue(StandardDevices.isDevice(StandardDevices.standardErrorPid));
    });

    it("is false for another PID", () => {
      assert.isFalse(StandardDevices.isDevice(ERTS.INIT_PID));
      assert.isFalse(StandardDevices.isDevice(Type.pid("a@b", [1, 0, 0])));
    });

    it("is false for a device PID of another page load", () => {
      const {node, segments} = StandardDevices.userPid;
      const [id, serial, creation] = segments;
      const stalePid = Type.pid(node, [id, serial, creation + 1]);

      assert.isFalse(StandardDevices.isDevice(stalePid));
    });
  });

  describe("registeredNames()", () => {
    it("gives the names lookup() finds the devices by", () => {
      const names = StandardDevices.registeredNames();

      assert.sameDeepMembers(names, [atom("user"), atom("standard_error")]);

      assert.isTrue(
        names.every((name) =>
          StandardDevices.isDevice(StandardDevices.lookup(name)),
        ),
      );
    });
  });

  describe("lookup()", () => {
    it("finds the devices by name", () => {
      assert.strictEqual(
        StandardDevices.lookup(atom("user")),
        StandardDevices.userPid,
      );

      assert.strictEqual(
        StandardDevices.lookup(atom("standard_error")),
        StandardDevices.standardErrorPid,
      );
    });

    it("gives null for another name", () => {
      assert.isNull(StandardDevices.lookup(atom("standard_io")));
    });
  });

  describe("request()", () => {
    it("throws for a PID that isn't a device", () => {
      const request = tuple([atom("put_chars"), unicode, bin("a")]);

      assert.throws(
        () => StandardDevices.request(ERTS.INIT_PID, request),
        HologramInterpreterError,
        "#PID<0.0.0> is not a standard output device",
      );
    });

    describe("put_chars", () => {
      it("prints unicode chardata", () => {
        const request = tuple([
          atom("put_chars"),
          unicode,
          list([bin("zażó"), int(322), list([int(263), int(10)])]),
        ]);

        assertBoxedStrictEqual(requestUser(request), ok);
        assertBoxedStrictEqual(requestStandardError(request), ok);

        assert.deepStrictEqual(calls, [
          ["log", "zażółć"],
          ["error", "zażółć"],
        ]);
      });

      it("prints latin1 chardata, also in the form with no encoding", () => {
        const chars = Bitstring.fromBytes(new Uint8Array([0xf3, 10]));
        const withEncoding = tuple([atom("put_chars"), latin1, chars]);
        const withoutEncoding = tuple([atom("put_chars"), chars]);

        assertBoxedStrictEqual(requestUser(withEncoding), ok);
        assertBoxedStrictEqual(requestUser(withoutEncoding), ok);
        assertBoxedStrictEqual(requestStandardError(withEncoding), ok);
        assertBoxedStrictEqual(requestStandardError(withoutEncoding), ok);

        assert.deepStrictEqual(calls, [
          ["log", "ó"],
          ["log", "ó"],
          ["error", "ó"],
          ["error", "ó"],
        ]);
      });

      it("gives an error for bad chars", () => {
        const cases = [
          [unicode, atom("x")],
          [unicode, list([atom("x")])],
          [unicode, list([int(0xd800)])],
          [unicode, Bitstring.fromBytes(new Uint8Array([255]))],
          [latin1, list([int(300)])],
        ];

        for (const [encoding, chars] of cases) {
          const request = tuple([atom("put_chars"), encoding, chars]);

          assertBoxedStrictEqual(requestUser(request), error(request));

          assertBoxedStrictEqual(
            requestStandardError(request),
            error(atom("put_chars")),
          );
        }

        clock.runAll();
        assert.deepStrictEqual(calls, []);
      });

      it("gives an error that names latin1 for bad chars in the form with no encoding", () => {
        const chars = list([int(300)]);

        assertBoxedStrictEqual(
          requestUser(tuple([atom("put_chars"), chars])),
          error(tuple([atom("put_chars"), latin1, chars])),
        );

        assertBoxedStrictEqual(
          requestStandardError(tuple([atom("put_chars"), chars])),
          error(atom("put_chars")),
        );
      });

      it("is malformed with an unknown encoding or no chars", () => {
        for (const request of [
          tuple([atom("put_chars"), atom("utf16"), bin("a")]),
          tuple([atom("put_chars"), int(1), bin("a")]),
          tuple([atom("put_chars")]),
        ]) {
          assertUnknownToUser(request);
          assertUnknownToStandardError(request);
        }
      });
    });

    describe("put_chars with a function to call", () => {
      it("prints what the function returns", () => {
        const unicodeRequest = tuple([
          atom("put_chars"),
          unicode,
          ...callReturning(bin("ł\n")),
        ]);

        const latin1Call = callReturning(list([int(0xf3), int(10)]));
        const latin1Request = tuple([atom("put_chars"), latin1, ...latin1Call]);
        const oldRequest = tuple([atom("put_chars"), ...latin1Call]);

        for (const request of [unicodeRequest, latin1Request, oldRequest]) {
          assertBoxedStrictEqual(requestUser(request), ok);
          assertBoxedStrictEqual(requestStandardError(request), ok);
        }

        assert.deepStrictEqual(calls, [
          ["log", "ł"],
          ["error", "ł"],
          ["log", "ó"],
          ["error", "ó"],
          ["log", "ó"],
          ["error", "ó"],
        ]);
      });

      it("prints what the function throws", () => {
        const request = tuple([
          atom("put_chars"),
          unicode,
          atom("erlang"),
          atom("throw"),
          list([bin("thrown\n")]),
        ]);

        assertBoxedStrictEqual(requestUser(request), ok);
        assertBoxedStrictEqual(requestStandardError(request), ok);

        assert.deepStrictEqual(calls, [
          ["log", "thrown"],
          ["error", "thrown"],
        ]);
      });

      it("gives an error when the function fails or gives bad chars", () => {
        const exitCall = [atom("erlang"), atom("exit"), list([bin("x")])];
        const badCharsCall = callReturning(atom("x"));

        for (const encoding of [latin1, unicode]) {
          for (const call of [failingCall, exitCall, badCharsCall]) {
            const request = tuple([atom("put_chars"), encoding, ...call]);

            assertBoxedStrictEqual(requestUser(request), error(call[1]));

            assertBoxedStrictEqual(
              requestStandardError(request),
              error(atom("put_chars")),
            );
          }
        }

        clock.runAll();
        assert.deepStrictEqual(calls, []);
      });

      it("gives an error that names the bad chars of a latin1 list", () => {
        const chars = list([int(300)]);
        const call = callReturning(chars);

        for (const request of [
          tuple([atom("put_chars"), latin1, ...call]),
          tuple([atom("put_chars"), ...call]),
        ]) {
          assertBoxedStrictEqual(
            requestUser(request),
            error(tuple([atom("put_chars"), latin1, chars])),
          );

          assertBoxedStrictEqual(
            requestStandardError(request),
            error(atom("put_chars")),
          );
        }
      });

      it("gives an error that names the function for a unicode list", () => {
        const call = callReturning(list([atom("x")]));
        const request = tuple([atom("put_chars"), unicode, ...call]);

        assertBoxedStrictEqual(requestUser(request), error(atom("get")));
      });

      it("passes on an error of the runtime itself", () => {
        const runtimeError = new HologramInterpreterError("my message");
        sinon.stub(Interpreter, "applySync").throws(runtimeError);

        const request = tuple([atom("put_chars"), unicode, ...failingCall]);

        assert.throws(() => requestUser(request), "my message");
      });

      it("gives an error when the function throws a misuse error struct", () => {
        const struct = Type.errorStruct("Hologram.MisuseError", "my message");

        const request = tuple([
          atom("put_chars"),
          unicode,
          atom("erlang"),
          atom("throw"),
          list([struct]),
        ]);

        assertBoxedStrictEqual(requestUser(request), error(atom("throw")));
      });

      it("passes on Hologram's own misuse error", () => {
        sinon
          .stub(Interpreter, "applySync")
          .callsFake(() => Interpreter.raiseMisuseError("my message"));

        const request = tuple([atom("put_chars"), unicode, ...failingCall]);

        assertBoxedError(
          () => requestUser(request),
          "Hologram.MisuseError",
          "my message",
        );
      });
    });

    describe("requests", () => {
      const printA = tuple([atom("put_chars"), unicode, bin("a\n")]);
      const printB = tuple([atom("put_chars"), unicode, bin("b\n")]);
      const badPrint = tuple([atom("put_chars"), unicode, atom("x")]);

      it("runs them in order and gives the last reply", () => {
        assertBoxedStrictEqual(
          requestUser(tuple([atom("requests"), list([printA, printB])])),
          ok,
        );

        assertBoxedStrictEqual(
          requestStandardError(
            tuple([atom("requests"), list([printA, printB, atom("getopts")])]),
          ),
          requestStandardError(atom("getopts")),
        );

        assert.deepStrictEqual(calls, [
          ["log", "a"],
          ["log", "b"],
          ["error", "a"],
          ["error", "b"],
        ]);
      });

      it("stops at the first error and returns it", () => {
        const request = tuple([
          atom("requests"),
          list([printA, badPrint, printB]),
        ]);

        assertBoxedStrictEqual(requestUser(request), error(badPrint));

        assertBoxedStrictEqual(
          requestStandardError(request),
          error(atom("put_chars")),
        );

        assert.deepStrictEqual(calls, [
          ["log", "a"],
          ["error", "a"],
        ]);
      });

      describe("with latin1 chars that are bad", () => {
        const chars = list([int(300)]);
        const latin1Error = error(tuple([atom("put_chars"), latin1, chars]));

        const badRequests = [
          tuple([atom("put_chars"), latin1, chars]),
          tuple([atom("put_chars"), chars]),
          tuple([atom("put_chars"), latin1, ...callReturning(chars)]),
          tuple([atom("put_chars"), ...callReturning(chars)]),
        ];

        const requestsOf = (...items) => tuple([atom("requests"), list(items)]);

        it("goes on after them on user when they aren't the last", () => {
          for (const bad of badRequests) {
            calls = [];

            assertBoxedStrictEqual(requestUser(requestsOf(bad, printB)), ok);
            assert.deepStrictEqual(calls, [["log", "b"]]);
          }
        });

        it("gives their error on user when they are the last", () => {
          for (const bad of badRequests) {
            assertBoxedStrictEqual(
              requestUser(requestsOf(printA, bad)),
              latin1Error,
            );

            assertBoxedStrictEqual(
              requestUser(requestsOf(bad, bad)),
              latin1Error,
            );
          }
        });

        it("does the same in a nested list", () => {
          const [bad] = badRequests;

          assertBoxedStrictEqual(
            requestUser(requestsOf(requestsOf(bad), printB)),
            ok,
          );

          assert.deepStrictEqual(calls, [["log", "b"]]);

          assertBoxedStrictEqual(
            requestUser(requestsOf(printA, requestsOf(printA, bad))),
            latin1Error,
          );
        });

        it("stops on user when a call fails or gives no chars", () => {
          for (const call of [failingCall, callReturning(atom("x"))]) {
            const request = tuple([atom("put_chars"), latin1, ...call]);

            assertBoxedStrictEqual(
              requestUser(requestsOf(request, printB)),
              error(atom("get")),
            );
          }

          assert.deepStrictEqual(calls, []);
        });

        it("stops at them on standard_error", () => {
          for (const bad of badRequests) {
            assertBoxedStrictEqual(
              requestStandardError(requestsOf(bad, printB)),
              error(atom("put_chars")),
            );
          }

          assert.deepStrictEqual(calls, []);
        });
      });

      it("stops at an unknown request", () => {
        const request = tuple([atom("requests"), list([atom("x"), printB])]);

        assertBoxedStrictEqual(requestUser(request), error(atom("request")));

        assertBoxedStrictEqual(
          requestStandardError(request),
          error(tuple([atom("request"), atom("x")])),
        );

        assert.deepStrictEqual(calls, []);
      });

      it("stops on user at a request that doesn't print", () => {
        for (const other of [
          atom("getopts"),
          tuple([atom("setopts"), list([])]),
          tuple([atom("get_geometry"), atom("rows")]),
          tuple([atom("get_line"), unicode, bin("> ")]),
          tuple([atom("get_chars"), unicode, bin("> "), int(3)]),
          tuple([atom("get_password"), unicode]),
        ]) {
          const inner = tuple([atom("requests"), list([other])]);

          for (const item of [other, inner]) {
            calls = [];

            assertBoxedStrictEqual(
              requestUser(
                tuple([atom("requests"), list([printA, item, printB])]),
              ),
              error(atom("request")),
            );

            clock.runAll();

            assert.deepStrictEqual(calls, [["log", "a"]]);
          }
        }
      });

      it("gives ok for no requests", () => {
        const request = tuple([atom("requests"), list([])]);

        assertBoxedStrictEqual(requestUser(request), ok);
        assertBoxedStrictEqual(requestStandardError(request), ok);
      });

      it("is malformed with anything but a proper list", () => {
        for (const requests of [
          atom("x"),
          Type.improperList([printA, atom("x")]),
        ]) {
          assertUnknownToUser(tuple([atom("requests"), requests]));
          assertUnknownToStandardError(tuple([atom("requests"), requests]));
        }

        assert.deepStrictEqual(calls, []);
      });
    });

    describe("get_geometry", () => {
      it("isn't supported", () => {
        for (const what of ["columns", "rows"]) {
          const request = tuple([atom("get_geometry"), atom(what)]);

          assertBoxedStrictEqual(requestUser(request), enotsup);
          assertBoxedStrictEqual(requestStandardError(request), enotsup);
        }
      });

      it("is unknown to standard_error with another dimension", () => {
        const request = tuple([atom("get_geometry"), atom("x")]);

        assertBoxedStrictEqual(requestUser(request), enotsup);
        assertUnknownToStandardError(request);
      });
    });

    it("getopts", () => {
      const no = Type.boolean(false);

      assertBoxedStrictEqual(
        requestUser(atom("getopts")),
        Type.keywordList([
          [atom("expand_fun"), no],
          [atom("echo"), no],
          [atom("line_history"), no],
          [atom("log"), atom("none")],
          [atom("binary"), Type.boolean(true)],
          [atom("encoding"), unicode],
          [atom("terminal"), no],
          [atom("stdout"), no],
          [atom("stderr"), no],
          [atom("stdin"), no],
        ]),
      );

      assertBoxedStrictEqual(
        requestStandardError(atom("getopts")),
        Type.keywordList([
          [atom("encoding"), unicode],
          [atom("onlcr"), no],
          [atom("log"), atom("none")],
          [atom("terminal"), no],
        ]),
      );
    });

    describe("setopts", () => {
      const yes = Type.boolean(true);
      const pair = (key, value) => tuple([atom(key), value]);

      const setOptions = (options) => tuple([atom("setopts"), options]);

      // [option, whether user takes it, whether standard_error does]
      const cases = [
        [atom("binary"), true, false],
        [atom("list"), true, false],
        [atom("echo"), true, false],
        [atom("latin1"), true, true],
        [atom("unicode"), true, true],
        [atom("utf8"), false, true],
        [atom("onlcr"), false, false],
        [pair("binary", yes), true, false],
        [pair("binary", atom("x")), false, false],
        [pair("list", yes), true, false],
        [pair("list", atom("x")), true, false],
        [pair("echo", yes), true, false],
        [pair("echo", atom("x")), false, false],
        [pair("encoding", latin1), true, true],
        [pair("encoding", unicode), true, true],
        [pair("encoding", atom("utf8")), true, true],
        [pair("encoding", atom("x")), false, false],
        [pair("log", atom("none")), true, true],
        [pair("log", atom("output")), true, true],
        [pair("log", atom("input")), true, true],
        [pair("log", atom("all")), true, true],
        [pair("log", atom("x")), false, false],
        [pair("onlcr", yes), false, true],
        [pair("onlcr", atom("x")), false, false],
        [pair("line_history", yes), false, false],
        [int(123), false, false],
        [tuple([int(1), int(2)]), false, false],
        [tuple([atom("echo"), yes, yes]), false, false],
      ];

      for (const [option, isForUser, isForStandardError] of cases) {
        it(`checks ${Interpreter.inspect(option)}`, () => {
          // The option comes after a valid one, so a check of the first one only would show.
          const request = setOptions(list([unicode, option]));

          assertBoxedStrictEqual(
            requestUser(request),
            isForUser ? ok : enotsup,
          );

          assertBoxedStrictEqual(
            requestStandardError(request),
            isForStandardError ? ok : enotsup,
          );
        });
      }

      it("takes no options", () => {
        assertBoxedStrictEqual(requestUser(setOptions(list([]))), ok);
        assertBoxedStrictEqual(requestStandardError(setOptions(list([]))), ok);
      });

      it("rejects an improper list", () => {
        const request = setOptions(Type.improperList([unicode, unicode]));

        assertBoxedStrictEqual(requestUser(request), enotsup);
        assertBoxedStrictEqual(requestStandardError(request), enotsup);
      });

      it("rejects a term that isn't a list", () => {
        const request = setOptions(unicode);

        assertBoxedStrictEqual(requestUser(request), enotsup);
        assertUnknownToStandardError(request);
      });

      it("keeps nothing", () => {
        const before = requestUser(atom("getopts"));
        requestUser(setOptions(list([pair("echo", yes), latin1])));

        assertBoxedStrictEqual(requestUser(atom("getopts")), before);
      });
    });

    it("requests for input are unknown to user when the sender isn't given by a PID", () => {
      for (const request of [
        tuple([atom("get_line"), unicode, bin("> ")]),
        tuple([atom("get_line"), bin("> ")]),
        tuple([atom("get_chars"), unicode, bin("> "), int(3)]),
        tuple([
          atom("get_until"),
          unicode,
          bin("> "),
          atom("erl_scan"),
          atom("tokens"),
          list([int(1)]),
        ]),
        tuple([atom("get_password"), unicode]),
      ]) {
        assertBoxedStrictEqual(
          StandardDevices.request(StandardDevices.userPid, request, false),
          tuple([atom("error"), atom("request")]),
        );
      }

      clock.runAll();

      assert.deepStrictEqual(calls, []);
    });

    describe("get_line, get_chars and get_until", () => {
      const buildRequests = (encoding, prompt) => [
        tuple([atom("get_line"), encoding, prompt]),
        tuple([atom("get_chars"), encoding, prompt, int(3)]),
        tuple([
          atom("get_until"),
          encoding,
          prompt,
          atom("erl_scan"),
          atom("tokens"),
          list([int(1)]),
        ]),
      ];

      it("print the prompt on user and give eof", () => {
        for (const request of buildRequests(unicode, bin("ł> "))) {
          calls = [];

          assertBoxedStrictEqual(requestUser(request), eof);
          clock.runAll();

          assert.deepStrictEqual(calls, [["log", "ł> "]]);
        }
      });

      it("print a prompt that is an atom", () => {
        const [request] = buildRequests(unicode, atom("my_prompt"));

        assertBoxedStrictEqual(requestUser(request), eof);
        clock.runAll();

        assert.deepStrictEqual(calls, [["log", "my_prompt"]]);
      });

      it("print nothing for another prompt", () => {
        for (const prompt of [int(5), list([atom("x")]), atom("")]) {
          const [request] = buildRequests(unicode, prompt);
          assertBoxedStrictEqual(requestUser(request), eof);
        }

        clock.runAll();
        assert.deepStrictEqual(calls, []);
      });

      it("are malformed with an unknown encoding or a missing argument", () => {
        for (const request of buildRequests(atom("x"), bin("> "))) {
          assertUnknownToUser(request);
        }

        assertUnknownToUser(tuple([atom("get_line"), bin("> ")]));
      });

      it("are unknown to standard_error", () => {
        for (const request of buildRequests(unicode, bin("> "))) {
          assertUnknownToStandardError(request);
        }

        clock.runAll();
        assert.deepStrictEqual(calls, []);
      });
    });

    it("get_password", () => {
      const request = tuple([atom("get_password"), unicode]);

      assertBoxedStrictEqual(requestUser(request), enotsup);
      assertUnknownToStandardError(request);
    });

    it("an unknown request", () => {
      for (const request of [
        atom("x"),
        int(1),
        tuple([]),
        tuple([int(1), int(2)]),
        tuple([atom("x"), int(1)]),
        tuple([atom("getopts")]),
        tuple([atom("put_ansi"), list([]), list([])]),
      ]) {
        assertUnknownToUser(request);
        assertUnknownToStandardError(request);
      }
    });
  });

  describe("ANSI codes", () => {
    // What the console call for the line gets.
    function print(text) {
      calls = [];
      StandardDevices.write("user", `${text}\n`);
      assert.strictEqual(calls.length, 1);

      return calls[0].slice(1);
    }

    it("keeps the style over a line end and for the next prints", () => {
      assert.deepStrictEqual(print("\x1b[31ma\nb"), [
        "%ca\nb",
        "color: #cd3131",
      ]);

      assert.deepStrictEqual(print("5%"), ["%c5%%", "color: #cd3131"]);

      calls = [];
      StandardDevices.write("standard_error", "c\n");

      assert.deepStrictEqual(calls, [["error", "%cc", "color: #cd3131"]]);
      assert.deepStrictEqual(print("\x1b[0md"), ["d"]);
      assert.deepStrictEqual(print("e"), ["e"]);
    });

    it("joins a code that is written in pieces", () => {
      StandardDevices.write("user", "\x1b[3");
      assert.deepStrictEqual(print("1ma"), ["%ca", "color: #cd3131"]);
    });

    it("prints an unfinished line with its style", () => {
      StandardDevices.write("user", "\x1b[31ma");
      clock.runAll();

      assert.deepStrictEqual(calls, [["log", "%ca", "color: #cd3131"]]);
    });

    it("prints an unfinished line only when it has text", () => {
      StandardDevices.write("user", "\x1b[31ma\n\x1b[0m");
      clock.runAll();
      assert.strictEqual(calls.length, 1);

      // The style is still changed.
      assert.deepStrictEqual(print("b"), ["b"]);
    });

    it("carries the style of a held line with no text to the other device", () => {
      StandardDevices.write("user", "\x1b[31m");
      StandardDevices.write("standard_error", "a\n");

      assert.deepStrictEqual(calls, [["error", "%ca", "color: #cd3131"]]);
    });

    it("prints a finished line that has only codes", () => {
      assert.deepStrictEqual(print("\x1b[31m"), [""]);
    });

    it("escapes percent signs only where they count", () => {
      assert.deepStrictEqual(print("5% %c\x1b[31m%%"), [
        "5%% %%c%c%%%%",
        "color: #cd3131",
      ]);

      assert.deepStrictEqual(print("\x1b[0m5% %c"), ["5% %c"]);
      assert.deepStrictEqual(print("\x1b[0m5%%"), ["%c5%%%%", ""]);
    });

    describe("without the port that styles them", () => {
      let ioModule;

      beforeEach(() => {
        ioModule = globalThis.Erlang_Io;
        globalThis.Erlang_Io = {};
      });

      afterEach(() => {
        globalThis.Erlang_Io = ioModule;
      });

      it("prints the text as it is, codes included", () => {
        assert.deepStrictEqual(print("5% \x1b[31ma\x1b[2J"), [
          "5% \x1b[31ma\x1b[2J",
        ]);

        assert.deepStrictEqual(print("b"), ["b"]);
      });

      it("prints the text as it is when no function of :io is defined", () => {
        delete globalThis.Erlang_Io;
        assert.deepStrictEqual(print("\x1b[31ma"), ["\x1b[31ma"]);
      });

      it("doesn't call a missing function of a module proxy", () => {
        delete globalThis.Erlang_Io;
        Interpreter.maybeInitModuleProxy("io", "Erlang_Io", "erlang");

        assert.deepStrictEqual(print("\x1b[31ma"), ["\x1b[31ma"]);
      });

      it("keeps two percent signs", () => {
        assert.deepStrictEqual(print("\x1b[31m5%%"), ["%c\x1b[31m5%%%%", ""]);
      });

      it("styles the text once the port is loaded", () => {
        print("\x1b[31ma");
        globalThis.Erlang_Io = ioModule;

        assert.deepStrictEqual(print("b\x1b[31mc"), ["b%cc", "color: #cd3131"]);
      });
    });
  });

  describe("reset()", () => {
    it("drops the style", () => {
      StandardDevices.write("user", "\x1b[31ma\n");
      StandardDevices.reset();
      calls = [];
      StandardDevices.write("user", "b\n");

      assert.deepStrictEqual(calls, [["log", "b"]]);
    });

    it("drops the held line, the terminal and the group leader", () => {
      StandardDevices.write("user", "a");
      StandardDevices.reset();
      clock.runAll();

      assert.deepStrictEqual(calls, []);
      assert.strictEqual(clock.countTimers(), 0);

      StandardDevices.terminal = {write: () => {}};
      StandardDevices.groupLeader = ERTS.INIT_PID;
      StandardDevices.reset();

      assert.isNull(StandardDevices.terminal);
      assert.strictEqual(StandardDevices.groupLeader, StandardDevices.userPid);
    });
  });

  describe("terminal", () => {
    let terminal;

    beforeEach(() => {
      terminal = {write: sinon.spy()};
    });

    it("gets the text as it is and at once, in place of the console", () => {
      StandardDevices.terminal = terminal;

      StandardDevices.write("user", "a\n\x1b[31mb\x1b[2J%");
      StandardDevices.write("standard_error", "c\n");
      clock.runAll();

      assert.deepStrictEqual(terminal.write.args, [
        ["a\n\x1b[31mb\x1b[2J%", "user"],
        ["c\n", "standard_error"],
      ]);

      assert.deepStrictEqual(calls, []);
    });

    it("leaves no style for the console", () => {
      StandardDevices.write("user", "\x1b[31ma\n");
      StandardDevices.terminal = terminal;
      StandardDevices.terminal = null;
      calls = [];
      StandardDevices.write("user", "b\n");

      assert.deepStrictEqual(calls, [["log", "b"]]);
    });

    it("is set after the held line is printed", () => {
      StandardDevices.write("user", "a");
      StandardDevices.terminal = terminal;

      assert.deepStrictEqual(calls, [["log", "a"]]);

      clock.runAll();
      assert.strictEqual(calls.length, 1);
      sinon.assert.notCalled(terminal.write);
    });
  });

  describe("warn()", () => {
    it("prints the text after the held line", () => {
      const warnStub = sinon.stub(console, "warn");
      StandardDevices.write("user", "a");
      StandardDevices.warn("b");
      console.warn.restore();

      assert.deepStrictEqual(calls, [["log", "a"]]);
      sinon.assert.calledOnceWithExactly(warnStub, "b");
      sinon.assert.callOrder(console.log, warnStub);
    });

    it("writes a line of standard_error to a terminal", () => {
      const write = sinon.spy();
      StandardDevices.terminal = {write};
      StandardDevices.warn("a");
      sinon.assert.calledOnceWithExactly(write, "a\n", "standard_error");
    });
  });

  describe("write()", () => {
    it("prints finished lines as one call, without the last line break", () => {
      StandardDevices.write("user", "a\nb\n");
      StandardDevices.write("standard_error", "c\n");

      assert.deepStrictEqual(calls, [
        ["log", "a\nb"],
        ["error", "c"],
      ]);

      assert.strictEqual(clock.countTimers(), 0);
    });

    // Chrome shows "%%" as "%" even when it's the only argument.
    it("prints two percent signs in a row through a format string", () => {
      StandardDevices.write("user", "5%% %c %\n");
      StandardDevices.write("user", "5% %c %\n");

      assert.deepStrictEqual(calls, [
        ["log", "%c5%%%% %%c %%", ""],
        ["log", "5% %c %"],
      ]);
    });

    it("prints an empty line", () => {
      StandardDevices.write("user", "\n");
      assert.deepStrictEqual(calls, [["log", ""]]);
    });

    it("prints nothing for an empty text", () => {
      StandardDevices.write("user", "");
      clock.runAll();

      assert.deepStrictEqual(calls, []);
    });

    it("prints an unfinished line later, once", () => {
      StandardDevices.write("user", "a\nb");
      assert.deepStrictEqual(calls, [["log", "a"]]);

      clock.runAll();

      assert.deepStrictEqual(calls, [
        ["log", "a"],
        ["log", "b"],
      ]);
    });

    it("joins the writes to one line", () => {
      StandardDevices.write("user", "a");
      StandardDevices.write("user", "b");
      StandardDevices.write("user", "c\nd");
      assert.deepStrictEqual(calls, [["log", "abc"]]);

      clock.runAll();

      assert.deepStrictEqual(calls, [
        ["log", "abc"],
        ["log", "d"],
      ]);
    });

    it("prints the line the other device holds first", () => {
      StandardDevices.write("user", "a");
      StandardDevices.write("standard_error", "b");
      StandardDevices.write("user", "c\n");

      assert.deepStrictEqual(calls, [
        ["log", "a"],
        ["error", "b"],
        ["log", "c"],
      ]);

      clock.runAll();
      assert.strictEqual(calls.length, 3);
    });
  });

  it("keeps the devices apart when the console itself writes to one", () => {
    console.log.callsFake((text) => {
      calls.push(["log", text]);

      if (text === "1") {
        StandardDevices.write("standard_error", "E");
      }
    });

    StandardDevices.write("user", "1\n2");
    clock.runAll();

    assert.deepStrictEqual(calls, [
      ["log", "1"],
      ["error", "E"],
      ["log", "2"],
    ]);
  });

  describe("reports of errors raised in a replaced console", () => {
    it("are built for console.log", () => {
      assertConsoleErrorReported(console.log, () =>
        StandardDevices.write("user", "a\n"),
      );
    });

    it("are built for console.error", () => {
      assertConsoleErrorReported(console.error, () =>
        StandardDevices.write("standard_error", "a\n"),
      );
    });

    it("are built for console.warn", () => {
      assertConsoleErrorReported(sinon.stub(console, "warn"), () =>
        StandardDevices.warn("a"),
      );
    });
  });

  describe("flush()", () => {
    it("prints the held line at once", () => {
      StandardDevices.write("standard_error", "a");
      StandardDevices.flush();
      assert.deepStrictEqual(calls, [["error", "a"]]);

      clock.runAll();
      assert.strictEqual(calls.length, 1);
    });

    it("prints nothing when no line is held", () => {
      StandardDevices.flush();
      assert.deepStrictEqual(calls, []);
    });
  });
});
