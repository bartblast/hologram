"use strict";

import {
  assert,
  defineInspectFixture,
  defineRuntimeGlobals,
  sinon,
} from "./support/helpers.mjs";

import App from "../../assets/js/app.mjs";
import Bitstring from "../../assets/js/bitstring.mjs";
import CallStack from "../../assets/js/erts/call_stack.mjs";
import ERTS from "../../assets/js/erts.mjs";
import ErrorCode from "../../assets/js/error_code.mjs";
import Erlang_Persistent_Term from "../../assets/js/erlang/persistent_term.mjs";
import HologramBoxedError from "../../assets/js/errors/boxed_error.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import ProcessExit from "../../assets/js/errors/process_exit.mjs";
import Scheduler from "../../assets/js/erts/scheduler.mjs";
import ScriptEvaluator from "../../assets/js/script_evaluator.mjs";
import TrustedTypes from "../../assets/js/trusted_types.mjs";
import Type from "../../assets/js/type.mjs";
import WaitingCall from "../../assets/js/erts/waiting_call.mjs";
import scriptDeps from "../../assets/js/script_deps.mjs";

defineRuntimeGlobals();

const PATH = "/hologram/runtime-errors-my_digest.js";
const SCRIPT = "my error bundle";

const WARNING =
  "Hologram: the code for error messages couldn't be loaded, so they can be less detailed than on the server";

describe("ErrorCode", () => {
  // Global module proxies, which the tests define themselves.
  const PROXY_NAMES = [
    "Elixir_CaseClauseError",
    "Elixir_ErlangError",
    "Elixir_Exception",
    "Elixir_MyException",
    "Elixir_MyModule",
    "Erlang_My_Module",
  ];

  let nonce, originalDocument, originalManifest, proxies, requests, response;
  let scripts, warn;

  // Stands for the error bundle's definitions.
  let defineFunctions;

  const answerWith = (status, responseText) => {
    response = {status, responseText};
  };

  const failedLoad = () => {
    answerWith(500, "");
    ErrorCode.define();
  };

  const cantCall = (functionStr) =>
    `${functionStr} can't be called, because the code for error messages couldn't be loaded`;

  beforeEach(() => {
    proxies = new Map(PROXY_NAMES.map((name) => [name, globalThis[name]]));
    PROXY_NAMES.forEach((name) => delete globalThis[name]);

    nonce = App.cspNonce;
    originalDocument = globalThis.document;
    originalManifest = globalThis.Hologram.assetManifest;

    globalThis.Hologram.assetManifest = {"hologram/runtime-errors.js": PATH};

    ErrorCode.isPreloading = false;
    ErrorCode.isRequested = false;
    ErrorCode.status = null;

    defineFunctions = sinon.stub();
    requests = [];
    answerWith(200, SCRIPT);

    globalThis.XMLHttpRequest = class {
      open(...args) {
        requests.push(args);
      }

      send() {
        if (response === null) throw new Error("network error");

        Object.assign(this, response);
      }
    };

    // Runs the bundle's script, and fails on any other text, as a browser does on an HTML page.
    sinon.stub(ScriptEvaluator, "run").callsFake((code) => {
      if (code !== SCRIPT) throw new SyntaxError("Unexpected token '<'");

      globalThis.Hologram.pendingErrorCode = defineFunctions;
    });

    scripts = [];

    globalThis.document = {
      createElement: (tagName) => ({remove: sinon.spy(), tagName}),
      head: {appendChild: (script) => scripts.push(script)},
    };

    warn = sinon.stub(console, "warn");
  });

  afterEach(() => {
    sinon.restore();

    delete globalThis.XMLHttpRequest;
    delete globalThis.Hologram.pendingErrorCode;

    globalThis.document = originalDocument;
    App.cspNonce = nonce;

    if (originalManifest === undefined) {
      delete globalThis.Hologram.assetManifest;
    } else {
      globalThis.Hologram.assetManifest = originalManifest;
    }

    ErrorCode.isPreloading = false;
    ErrorCode.isRequested = false;
    ErrorCode.status = null;

    for (const [name, proxy] of proxies) {
      if (proxy === undefined) {
        delete globalThis[name];
      } else {
        globalThis[name] = proxy;
      }
    }
  });

  describe("define()", () => {
    it("runs the definitions that are there, with the runtime's classes, and clears the slot", () => {
      globalThis.Hologram.pendingErrorCode = defineFunctions;

      assert.isTrue(ErrorCode.define());

      sinon.assert.calledOnceWithExactly(defineFunctions, scriptDeps());

      // The scheduler tells a WaitingCall by its class, so the bundle needs the same one.
      assert.strictEqual(
        defineFunctions.firstCall.args[0].WaitingCall,
        WaitingCall,
      );
      assert.notProperty(globalThis.Hologram, "pendingErrorCode");
      assert.equal(ErrorCode.status, "defined");
      assert.isEmpty(requests);
    });

    it("loads the script with a blocking request when it isn't there", () => {
      assert.isTrue(ErrorCode.define());

      assert.deepStrictEqual(requests, [["GET", PATH, false]]);
      sinon.assert.calledOnce(defineFunctions);
      sinon.assert.notCalled(warn);
    });

    describe("in a web worker, which has no document", () => {
      let importScripts, originalImportScripts;

      beforeEach(() => {
        originalImportScripts = globalThis.importScripts;

        importScripts = sinon.stub().callsFake(() => {
          globalThis.Hologram.pendingErrorCode = defineFunctions;
        });

        globalThis.importScripts = importScripts;
        delete globalThis.document;
      });

      afterEach(() => {
        if (originalImportScripts === undefined) {
          delete globalThis.importScripts;
        } else {
          globalThis.importScripts = originalImportScripts;
        }
      });

      it("imports the script", () => {
        sinon
          .stub(TrustedTypes, "scriptUrl")
          .callsFake((url) => `trusted:${url}`);

        assert.isTrue(ErrorCode.define());

        sinon.assert.calledOnceWithExactly(importScripts, `trusted:${PATH}`);
        sinon.assert.calledOnce(defineFunctions);
        assert.isEmpty(requests);
      });

      it("warns and tells that the functions aren't defined after a failed import", () => {
        importScripts.throws(new Error("network error"));

        assert.isFalse(ErrorCode.define());

        assert.equal(ErrorCode.status, "failed");
        sinon.assert.calledOnceWithExactly(warn, WARNING);
      });
    });

    it("does nothing once the functions are defined", () => {
      ErrorCode.define();

      assert.isTrue(ErrorCode.define());

      assert.equal(requests.length, 1);
      sinon.assert.calledOnce(defineFunctions);
    });

    const failures = {
      "a failed request": () => {
        response = null;
      },
      "an error status": () => answerWith(404, SCRIPT),
      "an HTML answer with status 200": () => answerWith(200, "<html></html>"),
      "a script the document refuses to run": () =>
        ScriptEvaluator.run.callsFake(() => {}),
      "a manifest without the script": () => {
        globalThis.Hologram.assetManifest = {};
      },
      "no manifest": () => {
        delete globalThis.Hologram.assetManifest;
      },
    };

    for (const [name, fail] of Object.entries(failures)) {
      it(`warns and tells that the functions aren't defined after ${name}`, () => {
        fail();

        assert.isFalse(ErrorCode.define());

        assert.equal(ErrorCode.status, "failed");
        sinon.assert.calledOnceWithExactly(warn, WARNING);
        sinon.assert.notCalled(defineFunctions);
      });
    }

    it("sends no second request and gives no second warning after a failure", () => {
      failedLoad();

      assert.isFalse(ErrorCode.define());

      assert.equal(requests.length, 1);
      sinon.assert.calledOnce(warn);
    });

    it("sends the request once the path is known, after an error raised before that", () => {
      const {assetManifest} = globalThis.Hologram;

      delete globalThis.Hologram.assetManifest;
      ErrorCode.define();
      ErrorCode.define();

      sinon.assert.calledOnce(warn);
      assert.isEmpty(requests);

      globalThis.Hologram.assetManifest = assetManifest;

      assert.isTrue(ErrorCode.define());
      assert.equal(requests.length, 1);
    });

    const overflows = {
      "a RangeError": new RangeError("my overflow"),
      "Firefox's InternalError": Object.assign(new Error("my overflow"), {
        name: "InternalError",
      }),
    };

    for (const [name, overflow] of Object.entries(overflows)) {
      it(`loads the script again after the load overflowed the stack with ${name}`, () => {
        ScriptEvaluator.run.onFirstCall().throws(overflow);

        assert.throws(() => ErrorCode.define(), "my overflow");
        assert.isNull(ErrorCode.status);
        sinon.assert.notCalled(warn);

        assert.isTrue(ErrorCode.define());
        assert.equal(requests.length, 2);
      });
    }

    it("uses a script that arrives after a failure", () => {
      failedLoad();
      globalThis.Hologram.pendingErrorCode = defineFunctions;

      assert.isTrue(ErrorCode.define());

      assert.equal(ErrorCode.status, "defined");
      sinon.assert.calledOnce(defineFunctions);
    });

    it("runs the definitions again after they overflowed the stack", () => {
      defineFunctions.onFirstCall().throws(new RangeError("my overflow"));

      assert.throws(() => ErrorCode.define(), RangeError, "my overflow");
      assert.isTrue(ErrorCode.define());

      assert.equal(requests.length, 1);
      sinon.assert.calledTwice(defineFunctions);
    });
  });

  describe("defineStubs()", () => {
    it("exports the functions", () => {
      ErrorCode.defineStubs({
        "Elixir.MyModule": ["my_fun/1", "my_fun@async/1"],
        my_module: ["my_fun/2"],
      });

      const {Elixir_MyModule, Erlang_My_Module} = globalThis;

      assert.deepStrictEqual(
        Elixir_MyModule.__exModule__,
        Type.alias("MyModule"),
      );

      // A name that ends in @async is an ordinary one.
      assert.deepStrictEqual(
        [...Elixir_MyModule.__exports__],
        ["my_fun/1", "my_fun@async/1"],
      );

      assert.deepStrictEqual(
        Erlang_My_Module.__exModule__,
        Type.atom("my_module"),
      );
      assert.deepStrictEqual([...Erlang_My_Module.__exports__], ["my_fun/2"]);
    });

    it("loads nothing by itself", () => {
      ErrorCode.defineStubs({my_module: ["my_fun/1"]});

      assert.isEmpty(requests);
      assert.isNull(ErrorCode.status);
    });

    it("keeps the other functions of the module", () => {
      const fun = Interpreter.defineErlangFunction(
        "my_module",
        "my_other_fun",
        0,
        () => Type.nil(),
      );

      ErrorCode.defineStubs({my_module: ["my_fun/1"]});

      assert.strictEqual(globalThis.Erlang_My_Module["my_other_fun/0"], fun);
    });

    it("takes a function name with a slash", () => {
      ErrorCode.defineStubs({my_module: ["//2"]});

      defineFunctions.callsFake(() =>
        Interpreter.defineErlangFunction("my_module", "/", 2, (a, b) => [a, b]),
      );

      assert.deepStrictEqual(globalThis.Erlang_My_Module["//2"](1, 2), [1, 2]);
    });
  });

  describe("a stub", () => {
    it("defines the functions and calls the one that replaced it", () => {
      ErrorCode.defineStubs({my_module: ["my_fun/2"]});
      const stub = globalThis.Erlang_My_Module["my_fun/2"];

      defineFunctions.callsFake(() =>
        Interpreter.defineErlangFunction("my_module", "my_fun", 2, (a, b) => [
          b,
          a,
        ]),
      );

      assert.deepStrictEqual(stub(1, 2), [2, 1]);
      assert.notStrictEqual(globalThis.Erlang_My_Module["my_fun/2"], stub);

      // Code that took the stub before still gets the function.
      assert.deepStrictEqual(stub(3, 4), [4, 3]);
      sinon.assert.calledOnce(defineFunctions);
    });

    it("raises when the script doesn't define its function", () => {
      ErrorCode.defineStubs({my_module: ["my_fun/1"]});

      assert.throws(
        () => globalThis.Erlang_My_Module["my_fun/1"](1),
        HologramRuntimeError,
        cantCall("my_module.my_fun/1"),
      );
    });

    describe("without the script", () => {
      const message = (stubbedModule, struct) =>
        Bitstring.toText(globalThis[stubbedModule]["message/1"](struct));

      const struct = Type.errorStruct("MyException", "my field");

      beforeEach(() => {
        failedLoad();

        ErrorCode.defineStubs({
          "Elixir.CaseClauseError": ["message/1"],
          "Elixir.Exception": ["blame/3", "message/1", "normalize/3"],
          "Elixir.MyModule": ["message/1", "my_fun/1"],
        });
      });

      it("gives the raw form of an error for Exception.normalize/3", () => {
        const reason = Type.atom("badarg");
        const stacktrace = Type.list();

        const normalize = globalThis.Elixir_Exception["normalize/3"];

        assert.deepStrictEqual(
          normalize(Type.atom("error"), reason, stacktrace),
          HologramBoxedError.rawStruct(reason, stacktrace),
        );

        assert.strictEqual(
          normalize(Type.atom("exit"), reason, stacktrace),
          reason,
        );
      });

      it("gives what normalize/3 gives, with the stacktrace, for Exception.blame/3", () => {
        const reason = Type.atom("badarg");
        const stacktrace = Type.list([Type.atom("my_frame")]);

        const blame = globalThis.Elixir_Exception["blame/3"];

        assert.deepStrictEqual(
          blame(Type.atom("error"), reason, stacktrace),
          Type.tuple([
            HologramBoxedError.rawStruct(reason, stacktrace),
            stacktrace,
          ]),
        );

        assert.deepStrictEqual(
          blame(Type.atom("exit"), reason, stacktrace),
          Type.tuple([reason, stacktrace]),
        );
      });

      it("gives the raw message for message/1 of an exception's module", () => {
        assert.equal(message("Elixir_MyModule", struct), "my field");
      });

      it("gives the message of the exception's own message/1 for Exception.message/1", () => {
        Interpreter.defineErlangFunction(
          "Elixir.MyException",
          "message",
          1,
          () => Type.bitstring("my own message"),
        );

        assert.equal(message("Elixir_Exception", struct), "my own message");
      });

      const defineMessage = (fun) =>
        Interpreter.defineErlangFunction(
          "Elixir.MyException",
          "message",
          1,
          fun,
        );

      const throwing = (buildError) => () => {
        throw buildError();
      };

      const absent = {
        "isn't on the page": () => {},
        "is a stub": () =>
          ErrorCode.defineStubs({"Elixir.MyException": ["message/1"]}),
      };

      for (const [name, define] of Object.entries(absent)) {
        it(`gives the raw message for Exception.message/1 when the exception's own message/1 ${name}`, () => {
          define();

          assert.equal(message("Elixir_Exception", struct), "my field");
        });
      }

      // What the exception's own message/1 fails with, and the text that names it.
      const messageFailures = {
        "raises an exception": [
          throwing(
            () =>
              new HologramBoxedError(Type.errorStruct("MyRaised", "my raised")),
          ),
          "** (MyRaised) my raised",
        ],
        "raises a raw reason": [
          throwing(() => new HologramBoxedError(Type.atom("badarg"))),
          "** (error) :badarg",
        ],
        "raises a raw reason with an exception of its own": [
          throwing(
            () =>
              new HologramBoxedError(
                Type.tuple([Type.atom("badkey"), Type.atom("id"), Type.map()]),
              ),
          ),
          "** (error) {:badkey, :id, %{}}",
        ],
        "faults with a JS error": [
          throwing(() => new TypeError("my fault")),
          "my fault",
        ],
        "throws undefined": [throwing(() => undefined), "undefined"],
        "returns no string": [
          () => Type.atom("abc"),
          "message/1 returned :abc, not a string",
        ],
        "returns a struct": [
          () => Type.struct("MyApp.Other", [[Type.atom("a"), Type.integer(1)]]),
          "message/1 returned %{__struct__: MyApp.Other, a: 1}, not a string",
        ],
      };

      // What leaves the exception's own message/1 and the stubs, and the text that names it in a report.
      const letOut = {
        exits: [
          () => new HologramBoxedError(Type.atom("my_exit"), Type.atom("exit")),
          "** (exit) :my_exit",
        ],
        throws: [
          () => new HologramBoxedError(Type.integer(42), Type.atom("throw")),
          "** (throw) 42",
        ],
      };

      const thrownBy = (fun) => {
        try {
          fun();
        } catch (error) {
          return error;
        }

        return assert.fail("nothing was thrown");
      };

      for (const [name, [buildError]] of Object.entries(letOut)) {
        it(`lets the error out of Exception.message/1 when the exception's own message/1 ${name}`, () => {
          const error = buildError();
          defineMessage(throwing(() => error));

          assert.strictEqual(
            thrownBy(() => message("Elixir_Exception", struct)),
            error,
          );
        });
      }

      describe("called with a value whose Inspect implementation fails", () => {
        const faulty = Type.struct("MyApp.Faulty", [
          [Type.atom("a"), Type.integer(1)],
        ]);

        const faultyText = "%{__struct__: MyApp.Faulty, a: 1}";
        const reason = Type.tuple([Type.atom("badarg"), faulty]);

        const caseClause = Type.struct("CaseClauseError", [
          [Type.atom("__exception__"), Type.boolean(true)],
          [Type.atom("term"), faulty],
        ]);

        const messageField = (exception) =>
          Bitstring.toText(Type.mapGet(exception, Type.atom("message")));

        const normalizeArgs = [Type.atom("error"), reason, Type.list()];

        const badargText = (text) => `argument error: ${text}`;

        const caseClauseText = (text) =>
          `%{__struct__: CaseClauseError, __exception__: true, term: ${text}}`;

        // Each call of a stub gives the text that has the value, which valueText() builds from the
        // value's own text.
        const calls = {
          "Exception.blame/3": {
            call: () =>
              messageField(
                Type.tupleGet(
                  globalThis.Elixir_Exception["blame/3"](...normalizeArgs),
                  0,
                ),
              ),
            valueText: badargText,
          },
          "Exception.message/1": {
            call: () => message("Elixir_Exception", caseClause),
            valueText: caseClauseText,
          },
          "Exception.normalize/3": {
            call: () =>
              messageField(
                globalThis.Elixir_Exception["normalize/3"](...normalizeArgs),
              ),
            valueText: badargText,
          },
          "message/1 of the exception's module": {
            call: () => message("Elixir_CaseClauseError", caseClause),
            valueText: caseClauseText,
          },
        };

        let buildFault, undefineInspectFixture;

        beforeEach(() => {
          undefineInspectFixture = defineInspectFixture({
            implementations: {
              "MyApp.Faulty": () => {
                throw buildFault();
              },
            },
            structFields: {"MyApp.Faulty": ["a"]},
          });
        });

        afterEach(() => undefineInspectFixture());

        for (const [name, {call, valueText}] of Object.entries(calls)) {
          for (const [failure, [buildError]] of Object.entries(letOut)) {
            it(`${name} lets the error out when it ${failure}`, () => {
              const error = buildError();
              buildFault = () => error;

              assert.strictEqual(thrownBy(call), error);
            });
          }

          it(`${name} names a JS error`, () => {
            buildFault = () => new TypeError("my fault");

            assert.equal(
              call(),
              `${valueText(faultyText)} (message derivation failed: my fault)`,
            );
          });

          // The Inspect.Error is built without the code for error messages.
          it(`${name} gives the text of an Inspect.Error for a raised error`, () => {
            buildFault = () =>
              new HologramBoxedError(
                Type.errorStruct("MyException", "my raised"),
              );

            const text = call();

            assert.equal(text, valueText(Interpreter.inspect(faulty)));
            assert.include(text, "#Inspect.Error<");
            assert.include(text, "got MyException with message:");
            assert.include(text, "my raised");
            assert.notInclude(text, "message derivation failed");
          });
        }

        for (const [failure, [buildError, faultText]] of Object.entries(
          letOut,
        )) {
          it(`the struct of an error, as rescue reads it, lets the error out when it ${failure}`, () => {
            const thrown = buildError();
            buildFault = () => thrown;

            const error = HologramBoxedError.underived(reason);

            assert.strictEqual(
              thrownBy(() => error.struct),
              thrown,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(error.value, reason);

            assert.equal(
              error.message,
              `\n\n** (ArgumentError) argument error: ${faultyText} (message derivation failed: ${faultText})\nJavaScript stacktrace:`,
            );
          });
        }

        it("Exception.message/1 lets a throw of the implementation out when the exception's own message/1 fails too", () => {
          const error = letOut.throws[0]();
          buildFault = () => error;
          defineMessage(throwing(() => new TypeError("my own fault")));

          const exception = Type.struct("MyException", [
            [Type.atom("__exception__"), Type.boolean(true)],
            [Type.atom("term"), faulty],
          ]);

          assert.strictEqual(
            thrownBy(() => message("Elixir_Exception", exception)),
            error,
          );
        });

        it("names only the first failure in a report when each one is different", () => {
          let count = 0;

          buildFault = () =>
            new HologramBoxedError(Type.integer(++count), Type.atom("throw"));

          assert.equal(
            new HologramBoxedError(reason).message,
            `\n\n** (ArgumentError) argument error: ${faultyText} (message derivation failed: ** (throw) 1)\nJavaScript stacktrace:`,
          );
        });
      });

      for (const [name, [fun, faultText]] of Object.entries(messageFailures)) {
        it(`names the failure for Exception.message/1 when the exception's own message/1 ${name}`, () => {
          defineMessage(fun);

          assert.equal(
            message("Elixir_Exception", struct),
            `my field (message derivation failed: ${faultText})`,
          );
        });
      }

      describe("the report of an error", () => {
        const report = (value) => new HologramBoxedError(value).message;

        const reportOf = (type, text) =>
          `\n\n** (${type}) ${text}\nJavaScript stacktrace:`;

        beforeEach(() => CallStack.reset());

        // The load failed once, before the report.
        afterEach(() => {
          sinon.assert.calledOnceWithExactly(warn, WARNING);
          assert.equal(requests.length, 1);
        });

        it("has the message of the exception's own message/1", () => {
          defineMessage(() => Type.bitstring("my own message"));

          assert.equal(
            report(struct),
            reportOf("MyException", "my own message"),
          );
        });

        it("has the raw message of a reason that isn't an exception", () => {
          assert.equal(
            report(Type.atom("badarg")),
            reportOf("ArgumentError", "argument error"),
          );
        });

        for (const [name, [fun, faultText]] of [
          ...Object.entries(messageFailures),
          ...Object.entries(letOut).map(([name, [buildError, faultText]]) => [
            name,
            [throwing(buildError), faultText],
          ]),
        ]) {
          it(`names the failure when the exception's own message/1 ${name}`, () => {
            defineMessage(fun);

            assert.equal(
              report(struct),
              reportOf(
                "MyException",
                `my field (message derivation failed: ${faultText})`,
              ),
            );
          });
        }

        it("names the failure of the exception's own message/1 also when the type can't be worked out", () => {
          defineMessage(throwing(() => new TypeError("my fault")));

          sinon
            .stub(Interpreter, "getErrorType")
            .throws(new TypeError("my type fault"));

          assert.equal(
            report(struct),
            reportOf(
              "MyException",
              "my field (message derivation failed: my fault) (message derivation failed: my type fault)",
            ),
          );
        });

        it("names the failure when the exception's own message/1 overflows the stack", () => {
          const overflow = (term) => [overflow(term)];

          defineMessage(overflow);

          assert.equal(
            report(struct),
            reportOf(
              "MyException",
              "my field (message derivation failed: Maximum call stack size exceeded)",
            ),
          );
        });

        describe("whose value can't be inspected", () => {
          const faulty = Type.struct("MyApp.Faulty", [
            [Type.atom("a"), Type.integer(1)],
          ]);

          const faultyText = "%{__struct__: MyApp.Faulty, a: 1}";

          // The value is inspected by the stub of normalize/3 for the first reason, and by the one of
          // message/1 for the second.
          const reasons = [
            ["badarg", "ArgumentError", `argument error: ${faultyText}`],
            [
              "case_clause",
              "CaseClauseError",
              `%{__struct__: CaseClauseError, __exception__: true, term: ${faultyText}}`,
            ],
          ];

          const faults = {
            "a throw": [
              () => new HologramBoxedError(faulty, Type.atom("throw")),
              `** (throw) ${faultyText}`,
            ],
            "an exit": [
              () =>
                new HologramBoxedError(Type.atom("my_exit"), Type.atom("exit")),
              "** (exit) :my_exit",
            ],
            "a JS error": [() => new TypeError("my fault"), "my fault"],
          };

          let buildFault, undefineInspectFixture;

          beforeEach(() => {
            undefineInspectFixture = defineInspectFixture({
              implementations: {
                "MyApp.Faulty": () => {
                  throw buildFault();
                },
              },
              structFields: {"MyApp.Faulty": ["a"]},
            });
          });

          afterEach(() => undefineInspectFixture());

          for (const [tag, type, text] of reasons) {
            const reason = Type.tuple([Type.atom(tag), faulty]);

            for (const [name, [build, faultText]] of Object.entries(faults)) {
              it(`names ${name} for a ${tag}`, () => {
                buildFault = build;

                assert.equal(
                  report(reason),
                  reportOf(
                    type,
                    `${text} (message derivation failed: ${faultText})`,
                  ),
                );
              });
            }
          }

          describe("in the exception's own message/1", () => {
            const caseClause = Type.struct("CaseClauseError", [
              [Type.atom("__exception__"), Type.boolean(true)],
              [Type.atom("term"), faulty],
            ]);

            const caseClauseText = `%{__struct__: CaseClauseError, __exception__: true, term: ${faultyText}}`;

            // Has no message field, so its text is the inspected struct.
            const faultyException = Type.struct("MyException", [
              [Type.atom("__exception__"), Type.boolean(true)],
              [Type.atom("term"), faulty],
            ]);

            const faultyExceptionText = `%{__struct__: MyException, __exception__: true, term: ${faultyText}}`;

            beforeEach(() => {
              buildFault = () => new TypeError("my fault");
            });

            it("names the failure of message/1 when inspecting fails too", () => {
              defineMessage(throwing(() => new TypeError("my own fault")));

              const text = `${faultyExceptionText} (message derivation failed: my own fault)`;

              assert.equal(message("Elixir_Exception", faultyException), text);

              assert.equal(
                report(faultyException),
                reportOf("MyException", text),
              );
            });

            it("names the failure of inspecting for a call of Exception.message/1", () => {
              assert.equal(
                message("Elixir_Exception", caseClause),
                `${caseClauseText} (message derivation failed: my fault)`,
              );
            });

            it("names a failure in a nested Exception.message/1 where its result is used", () => {
              defineMessage(() =>
                Type.bitstring(
                  `got <${message("Elixir_Exception", caseClause)}>`,
                ),
              );

              assert.equal(
                report(struct),
                reportOf(
                  "MyException",
                  `got <${caseClauseText} (message derivation failed: my fault)>`,
                ),
              );
            });

            it("names no failure in a nested Exception.message/1 whose result is dropped", () => {
              defineMessage(() => {
                message("Elixir_Exception", caseClause);

                return Type.bitstring("my own message");
              });

              assert.equal(
                report(struct),
                reportOf("MyException", "my own message"),
              );
            });

            for (const [name, buildError] of [
              ["a JS error", () => new TypeError("my fault")],
              ["a throw", letOut.throws[0]],
            ]) {
              it(`names no failure of Exception.normalize/3 that message/1 ignores, for ${name}`, () => {
                buildFault = buildError;

                defineMessage(() => {
                  try {
                    globalThis.Elixir_Exception["normalize/3"](
                      Type.atom("error"),
                      Type.tuple([Type.atom("badarg"), faulty]),
                      Type.list(),
                    );
                  } catch {
                    // Only a throw gets here.
                  }

                  return Type.bitstring("my own message");
                });

                assert.equal(
                  report(struct),
                  reportOf("MyException", "my own message"),
                );
              });
            }

            it("names a failure once when Exception.normalize/3 and message/1 both run into it", () => {
              defineMessage(() => {
                globalThis.Elixir_Exception["normalize/3"](
                  Type.atom("error"),
                  Type.tuple([Type.atom("badarg"), faulty]),
                  Type.list(),
                );

                return Type.bitstring(Interpreter.inspect(faulty));
              });

              assert.equal(
                report(struct),
                reportOf(
                  "MyException",
                  "my field (message derivation failed: my fault)",
                ),
              );
            });
          });

          describe("because of an exit signal, in an error that ends its process", () => {
            const calls = {
              "blame/3": () => [
                Type.atom("error"),
                Type.tuple([Type.atom("badarg"), faulty]),
                Type.list(),
              ],
              "message/1": () => [
                Type.struct("CaseClauseError", [
                  [Type.atom("__exception__"), Type.boolean(true)],
                  [Type.atom("term"), faulty],
                ]),
              ],
              "normalize/3": () => [
                Type.atom("error"),
                Type.tuple([Type.atom("badarg"), faulty]),
                Type.list(),
              ],
            };

            for (const [functionArity, buildArgs] of Object.entries(calls)) {
              it(`names the exit, and stops the code that called ${functionArity}`, () => {
                const processExit = new ProcessExit(Type.atom("my_reason"));
                const afterExit = sinon.spy();

                buildFault = () => processExit;

                defineMessage(() => {
                  globalThis.Elixir_Exception[functionArity](...buildArgs());
                  afterExit();

                  return Type.bitstring("my own message");
                });

                const error = HologramBoxedError.underived(struct);

                assert.strictEqual(
                  HologramBoxedError.settleEnding(error, false),
                  error,
                );

                assert.equal(
                  error.message,
                  reportOf(
                    "MyException",
                    "my field (message derivation failed: ** (exit) :my_reason)",
                  ),
                );

                sinon.assert.notCalled(afterExit);
              });
            }
          });

          it("names the failure without the value with a custom default inspect_fun", () => {
            const key = Type.tuple([
              Type.alias("Inspect.Opts"),
              Type.atom("inspect_fun"),
            ]);

            const inspectFun = Type.compiledFunction(
              Type.atom("my_module"),
              "-my_fun/0-fun-0-",
              2,
              0,
              12345,
              [],
              (term, opts) =>
                globalThis.Elixir_Inspect["inspect/2"](term, opts),
            );

            buildFault = () => new TypeError("my fault");
            defineMessage(() => faulty);
            Erlang_Persistent_Term["put/2"](key, inspectFun);

            try {
              assert.equal(
                report(Type.tuple([Type.atom("case_clause"), faulty])),
                reportOf(
                  "CaseClauseError",
                  "a value that can't be inspected (message derivation failed: my fault)",
                ),
              );

              assert.equal(
                report(struct),
                reportOf(
                  "MyException",
                  "my field (message derivation failed: message/1 returned a value that can't be inspected, not a string)",
                ),
              );
            } finally {
              Erlang_Persistent_Term["erase/1"](key);
            }
          });
        });
      });

      it("lets an exit signal in the exception's own message/1 end the process", () => {
        const processExit = new ProcessExit(Type.atom("my_reason"));

        Interpreter.defineErlangFunction(
          "Elixir.MyException",
          "message",
          1,
          () => {
            throw processExit;
          },
        );

        let thrown = null;

        try {
          globalThis.Elixir_Exception["message/1"](struct);
        } catch (error) {
          thrown = error;
        }

        assert.strictEqual(thrown, processExit);
      });

      it("calls the page's copy of an Erlang function", () => {
        ErrorCode.defineStubs({my_module: ["my_fun/1"]});
        const stub = globalThis.Erlang_My_Module["my_fun/1"];

        Interpreter.defineErlangFunction("my_module", "my_fun", 1, (term) => [
          term,
        ]);

        assert.deepStrictEqual(stub(1), [1]);
      });

      it("raises for message/1 of a term that isn't an exception", () => {
        assert.throws(
          () => globalThis.Elixir_MyModule["message/1"](Type.integer(1)),
          HologramRuntimeError,
          cantCall("MyModule.message/1"),
        );
      });

      it("raises for any other function", () => {
        assert.throws(
          () => globalThis.Elixir_MyModule["my_fun/1"](struct),
          HologramRuntimeError,
          cantCall("MyModule.my_fun/1"),
        );
      });
    });

    it("passes canWait on from the scheduler's block of ErlangError.normalize/2", async () => {
      ErrorCode.defineStubs({"Elixir.ErlangError": ["normalize/2"]});

      const port = sinon.fake(
        () =>
          new WaitingCall(
            (scheduler) =>
              scheduler.awaitPromise(
                Promise.resolve(1),
                scheduler.state.stack.pop(),
              ),
            (result) => Type.tuple([result]),
          ),
      );

      defineFunctions.callsFake(() => {
        globalThis.Elixir_ErlangError["normalize/2"] = port;
      });

      const args = [Type.atom("my_reason"), Type.list()];

      const result = await Scheduler.start(
        {
          entry: () => {
            args.forEach((arg, index) => (Scheduler.state.x[index] = arg));
            return Scheduler.normalizeError;
          },
        },
        [],
      );

      assert.deepStrictEqual(result, Type.tuple([Type.integer(1)]));
      sinon.assert.calledOnceWithExactly(port, ...args, true);
      sinon.assert.calledOnce(defineFunctions);
    });

    describe("called from pausable code", () => {
      const nextBlock = () => null;
      let originalScheduler, state;

      beforeEach(() => {
        originalScheduler = ERTS.scheduler;
        state = {stack: ["below", nextBlock], x: [1, 2, 3]};
        ERTS.scheduler = {state};

        ErrorCode.defineStubs({my_module: ["my_fun/2"]});
      });

      afterEach(() => {
        ERTS.scheduler = originalScheduler;
      });

      const enter = () => globalThis.Erlang_My_Module["my_fun/2"].entry();

      it("goes on to the entry block of a pausable function, with its args in place", () => {
        const entry = () => null;

        defineFunctions.callsFake(() => {
          state.x.fill(0);

          Interpreter.definePausableFunction("my_module", "my_fun", 2, entry);
        });

        assert.strictEqual(enter(), entry);
        assert.deepStrictEqual(state.x.slice(0, 2), [1, 2]);
        assert.deepStrictEqual(state.stack, ["below", nextBlock]);
      });

      it("returns the result of a plain function to the calling block", () => {
        defineFunctions.callsFake(() =>
          Interpreter.defineErlangFunction("my_module", "my_fun", 2, (a, b) => [
            a,
            b,
          ]),
        );

        assert.strictEqual(enter(), nextBlock);
        assert.deepStrictEqual(state.x[0], [1, 2]);
        assert.deepStrictEqual(state.stack, ["below"]);
      });

      it("returns the answer it gives without the script to the calling block", () => {
        failedLoad();
        ErrorCode.defineStubs({"Elixir.Exception": ["message/1"]});
        state.x[0] = Type.errorStruct("MyException", "my field");

        assert.strictEqual(
          globalThis.Elixir_Exception["message/1"].entry(),
          nextBlock,
        );

        assert.equal(Bitstring.toText(state.x[0]), "my field");
      });
    });
  });

  describe("preload()", () => {
    it("fetches the script at low priority", () => {
      App.cspNonce = "my_nonce";
      ErrorCode.preload();

      assert.equal(scripts.length, 1);

      const [{onerror: _onerror, onload: _onload, remove: _remove, ...attrs}] =
        scripts;

      assert.deepStrictEqual(attrs, {
        async: true,
        fetchPriority: "low",
        nonce: "my_nonce",
        src: PATH,
        tagName: "script",
      });

      assert.isTrue(ErrorCode.isPreloading);
      assert.isEmpty(requests);
    });

    it("takes the script's element out of the page once the fetch has started", () => {
      const appendChild = sinon.spy(document.head, "appendChild");
      ErrorCode.preload();

      const [{remove}] = scripts;
      sinon.assert.calledOnce(remove);
      sinon.assert.callOrder(appendChild, remove);
    });

    it("sets no nonce when the document has none", () => {
      App.cspNonce = null;
      ErrorCode.preload();

      assert.notProperty(scripts[0], "nonce");
    });

    it("sets the URL through the Trusted Types policy", () => {
      sinon
        .stub(TrustedTypes, "scriptUrl")
        .callsFake((url) => `trusted ${url}`);
      ErrorCode.preload();

      assert.equal(scripts[0].src, `trusted ${PATH}`);
    });

    const needless = {
      "the functions are defined": () => ErrorCode.define(),
      "the script is on its way": () => {
        ErrorCode.isPreloading = true;
      },
      "the script is there": () => {
        globalThis.Hologram.pendingErrorCode = defineFunctions;
      },
      "the manifest has no script": () => {
        globalThis.Hologram.assetManifest = {};
      },
    };

    for (const [name, prepare] of Object.entries(needless)) {
      it(`does nothing when ${name}`, () => {
        prepare();
        ErrorCode.preload();

        assert.isEmpty(scripts);
      });
    }

    it("is silent about a failure, and can fetch again after it", () => {
      ErrorCode.preload();
      scripts[0].onerror();

      assert.isFalse(ErrorCode.isPreloading);
      assert.isNull(ErrorCode.status);
      sinon.assert.notCalled(warn);

      ErrorCode.preload();
      assert.equal(scripts.length, 2);
    });

    // With Trusted Types enforced and the runtime's policy refused, setting a script's URL throws.
    it("is silent when the document refuses the script's URL, and can fetch again after it", () => {
      const createElement = sinon.stub(document, "createElement").returns({
        set src(_url) {
          throw new TypeError("This document requires 'TrustedScriptURL'");
        },
      });

      ErrorCode.preload();

      assert.isEmpty(scripts);
      assert.isFalse(ErrorCode.isPreloading);
      assert.isNull(ErrorCode.status);
      sinon.assert.notCalled(warn);

      createElement.restore();
      ErrorCode.preload();

      assert.equal(scripts.length, 1);
    });

    it("leaves the loaded script for the first error", () => {
      ErrorCode.preload();
      globalThis.Hologram.pendingErrorCode = defineFunctions;
      scripts[0].onload();

      assert.isFalse(ErrorCode.isPreloading);
      sinon.assert.notCalled(defineFunctions);

      ErrorCode.define();
      sinon.assert.calledOnce(defineFunctions);
      assert.isEmpty(requests);
    });

    it("clears the slot that a script slower than the blocking request filled again", () => {
      ErrorCode.preload();
      ErrorCode.define();

      globalThis.Hologram.pendingErrorCode = defineFunctions;
      scripts[0].onload();

      assert.notProperty(globalThis.Hologram, "pendingErrorCode");
    });
  });
});
