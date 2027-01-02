"use strict";

import inspector from "node:inspector";

import {
  assert,
  boxedErrorMessage,
  clauseFunFixture,
  defineInspectFixture,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import CallStack from "../../../assets/js/erts/call_stack.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import * as Elixir_ErlangError from "../../../assets/js/elixir/erlang_error.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Maps from "../../../assets/js/erlang/maps.mjs";
import Erlang_Persistent_Term from "../../../assets/js/erlang/persistent_term.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import JsError from "../../../assets/js/errors/js_error.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import Type from "../../../assets/js/type.mjs";
import {unbox} from "../../../assets/js/elixir/hologram/js.mjs";

defineRuntimeGlobals();

const myModuleFrame = {
  module: "MyModule",
  function: "my_fun",
  arityOrArgs: 1,
  file: "lib/my_module.ex",
  line: 11,
  errorInfo: null,
};

// The names of the properties in V8's preview of the given object.
const previewedProperties = (object) => {
  const session = new inspector.Session();
  session.connect();
  globalThis.previewedObject = object;

  try {
    let names;

    // The callback runs before post() returns.
    session.post(
      "Runtime.evaluate",
      {expression: "globalThis.previewedObject", generatePreview: true},
      (_error, {result}) => {
        names = result.preview.properties.map(({name}) => name);
      },
    );

    return names;
  } finally {
    delete globalThis.previewedObject;
    session.disconnect();
  }
};

const defaultInspectFunKey = Type.tuple([
  Type.alias("Inspect.Opts"),
  Type.atom("inspect_fun"),
]);

const eraseDefaultInspectFun = () =>
  Erlang_Persistent_Term["erase/1"](defaultInspectFunKey);

const putDefaultInspectFun = (jsFun) =>
  Erlang_Persistent_Term["put/2"](
    defaultInspectFunKey,
    Type.compiledFunction(
      Type.atom("my_module"),
      "-my_fun/0-fun-0-",
      2,
      0,
      12345,
      [],
      jsFun,
    ),
  );

const thrownBy = (fun) => {
  try {
    fun();
  } catch (error) {
    return error;
  }

  return assert.fail("nothing was thrown");
};

describe("HologramBoxedError", () => {
  beforeEach(() => {
    CallStack.reset();
  });

  describe("error kind (default)", () => {
    // A test that stands a module up for derivation to find has to take it back
    // down whatever the outcome, since defineRuntimeGlobals() only fills gaps
    // and would leave a stray one standing for every test that follows.
    afterEach(() => {
      delete globalThis.Elixir_MyBlamedType;
    });

    it("defaults the kind to :error", () => {
      const struct = Type.errorStruct("MyType", "my message");
      const error = new HologramBoxedError(struct);

      assert.deepStrictEqual(error.kind, Type.atom("error"));
    });

    it("sets value and struct to the given exception struct", () => {
      const struct = Type.errorStruct("MyType", "my message");
      const error = new HologramBoxedError(struct);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, struct);
      assert.deepStrictEqual(error.struct, struct);
    });

    it("normalizes a bare reason, keeping the raw reason in value", () => {
      const reason = Type.atom("badarg");
      const error = new HologramBoxedError(reason);

      // value carries the raw reason; struct is its normalized exception form.
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, reason);
      assert.isTrue(Type.isStruct(error.struct));
    });

    it("captures a call stack snapshot at construction time", () => {
      const struct = Type.errorStruct("MyType", "my message");

      CallStack.push(myModuleFrame);
      const error = new HologramBoxedError(struct);
      CallStack.pop();

      assert.deepStrictEqual(error.stacktrace, [myModuleFrame]);
    });

    it("renders the message from the exception type and message", () => {
      const struct = Type.errorStruct("MyType", "my message");
      const error = new HologramBoxedError(struct);

      assert.equal(boxedErrorMessage(error), "(MyType) my message");
    });

    // A browser can read the message when the error is thrown, before any
    // handler of ours runs - WebKit does - so the report is carried from the
    // moment the error is built rather than written when it is reported.
    it("carries the whole report as the message a browser prints", () => {
      const struct = Type.errorStruct("MyType", "my message");

      CallStack.push(myModuleFrame);
      const error = new HologramBoxedError(struct);
      CallStack.pop();

      assert.equal(
        error.message,
        "\n\n** (MyType) my message\n" +
          "    lib/my_module.ex:11: MyModule.my_fun/1\n" +
          "\nJavaScript stacktrace:",
      );
    });

    it("carries the parts the message is composed of", () => {
      const struct = Type.errorStruct("MyType", "my message");
      const error = new HologramBoxedError(struct);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(error.type, "MyType");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(error.text, "my message");
    });

    it("renders the message from the blamed struct, which struct doesn't mirror", () => {
      globalThis.Elixir_MyBlamedType = {
        "blame/2": (_struct, stacktrace) =>
          Type.tuple([
            Type.errorStruct("MyBlamedType", "my blamed message"),
            stacktrace,
          ]),
      };

      const struct = Type.errorStruct("MyBlamedType", "my message");
      const error = new HologramBoxedError(struct);

      assert.deepStrictEqual(error.struct, struct);

      assert.deepStrictEqual(
        error.blamedStruct,
        Type.errorStruct("MyBlamedType", "my blamed message"),
      );

      assert.equal(
        boxedErrorMessage(error),
        "(MyBlamedType) my blamed message",
      );
    });

    // Extra enumerable own-properties on a thrown Error blank out the message that
    // the browser's uncaught-error reporting surfaces, so the internal carriers
    // must stay non-enumerable.
    it("has no enumerable properties", () => {
      const error = new HologramBoxedError(
        Type.errorStruct("MyType", "my message"),
      );

      const names = [];

      for (const name in error) {
        names.push(name);
      }

      assert.deepStrictEqual(names, []);
    });

    it("can throw and catch", () => {
      const struct = Type.errorStruct("MyType", "my message");

      try {
        throw new HologramBoxedError(struct);
      } catch (error) {
        assert.instanceOf(error, HologramBoxedError);
        assert.deepStrictEqual(error.struct, struct);
      }
    });
  });

  describe("stacktrace the struct derives from", () => {
    // Names in the message how many frames the derivation was given.
    const fakeDerivation = (_reason, stacktrace) =>
      Type.errorStruct("MyType", `frames: ${Type.listLength(stacktrace)}`);

    const taggedTuple = (tag, ...terms) =>
      Type.tuple([Type.atom(tag), ...terms]);

    beforeEach(() => {
      sinon.stub(Interpreter, "normalizeError").callsFake(fakeDerivation);
      sinon.stub(Interpreter, "blameError").callsFake(fakeDerivation);
    });

    afterEach(() => {
      Interpreter.normalizeError.restore();
      Interpreter.blameError.restore();
    });

    const passedReasons = [
      Type.atom("badarg"),
      Type.atom("function_clause"),
      Type.atom("system_limit"),
      Type.atom("undef"),
      taggedTuple("badarg", Type.integer(1)),
      taggedTuple("badkey", Type.atom("a")),
    ];

    const notPassedReasons = [
      Type.atom("badarith"),
      Type.atom("badkey"),
      Type.atom("enoent"),
      Type.integer(1),
      Type.tuple([]),
      Type.tuple([Type.integer(1), Type.integer(2)]),
      taggedTuple("badarg"),
      taggedTuple("badarg", Type.integer(1), Type.integer(2)),
      taggedTuple("badkey", Type.atom("a"), Type.map()),
      taggedTuple("badmap", Type.integer(1)),
      taggedTuple("undef", Type.integer(1)),
    ];

    for (const [reasons, title, frameCount] of [
      [passedReasons, "is the raising one", 1],
      [notPassedReasons, "is empty", 0],
    ]) {
      for (const reason of reasons) {
        it(`${title} for ${Interpreter.inspect(reason)}`, () => {
          const error = new HologramBoxedError(reason);
          error.stacktrace = [myModuleFrame];
          error.rederive();

          assert.deepStrictEqual(
            error.struct,
            Type.errorStruct("MyType", `frames: ${frameCount}`),
          );

          // The report of an error nobody rescues has the details for any reason.
          assert.equal(boxedErrorMessage(error), "(MyType) frames: 1");
        });
      }
    }
  });

  describe("error raised while another error derives", () => {
    let normalizeErrorStub;
    let raised;

    // Mirrors a derivation that raises - a port missing from the bundle, a formatter failing on
    // the term it is given - by raising a boxed error out of the first thing derivation calls.
    const deriveByRaising = (reason) => {
      normalizeErrorStub = sinon
        .stub(Interpreter, "normalizeError")
        .callsFake(() => {
          raised = new HologramBoxedError(reason);
          throw raised;
        });
    };

    afterEach(() => {
      normalizeErrorStub?.restore();
      normalizeErrorStub = null;
    });

    it("keeps the error the caller raised instead of exhausting the stack", () => {
      deriveByRaising(Type.errorStruct("MyRaisedType", "my raised message"));

      const struct = Type.errorStruct("MyType", "my message");
      const error = new HologramBoxedError(struct);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(error.value, struct);
      assert.strictEqual(error.struct, struct);
      assert.strictEqual(error.blamedStruct, struct);

      assert.equal(
        boxedErrorMessage(error),
        "(MyType) my message (message derivation failed: ** (MyRaisedType) my raised message)",
      );
    });

    it("leaves the raised error in the raw form it arrived in", () => {
      const reason = Type.errorStruct("MyRaisedType", "my raised message");
      deriveByRaising(reason);
      new HologramBoxedError(Type.errorStruct("MyType", "my message"));

      assert.deepStrictEqual(raised.struct, reason);
      assert.deepStrictEqual(raised.blamedStruct, reason);

      assert.equal(
        boxedErrorMessage(raised),
        "(MyRaisedType) my raised message",
      );
    });

    it("gives the exception of a bare reason raised while deriving", () => {
      deriveByRaising(Type.atom("badarg"));
      new HologramBoxedError(Type.errorStruct("MyType", "my message"));

      const struct = Type.errorStruct("ArgumentError", "argument error");

      assert.deepStrictEqual(raised.struct, struct);
      assert.deepStrictEqual(raised.blamedStruct, struct);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(raised.type, "ArgumentError");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(raised.text, "argument error");
      assert.equal(boxedErrorMessage(raised), "(ArgumentError) argument error");
    });

    // These reasons were raised as structs before, which rescue caught even while a message was
    // being derived, as Exception.message/1 does around a message/1 that raises.
    describe("raw reason rescued while deriving", () => {
      const fun = clauseFunFixture(
        1,
        [],
        Interpreter.buildContext({module: "MyModule"}),
      );

      const cases = [
        {
          name: "badarity",
          raise: () => Interpreter.raiseBadArityError(fun, []),
          struct: Type.struct("BadArityError", [
            [Type.atom("__exception__"), Type.boolean(true)],
            [Type.atom("args"), Type.list()],
            [Type.atom("function"), fun],
          ]),
        },
        {
          name: "badfun",
          raise: () => Interpreter.raiseBadFunctionError(Type.integer(1)),
          struct: Type.struct("BadFunctionError", [
            [Type.atom("__exception__"), Type.boolean(true)],
            [Type.atom("term"), Type.integer(1)],
          ]),
        },
        {
          name: "badmap",
          raise: () => {
            throw new HologramBoxedError(
              Type.tuple([Type.atom("badmap"), Type.integer(1)]),
            );
          },
          struct: Type.struct("BadMapError", [
            [Type.atom("__exception__"), Type.boolean(true)],
            [Type.atom("term"), Type.integer(1)],
          ]),
        },
        {
          name: "function_clause",
          raise: () =>
            Interpreter.raiseFunctionClauseError("sets", "filter", 2, [
              Type.atom("a"),
              Type.atom("b"),
            ]),
          struct: Type.struct("FunctionClauseError", [
            [Type.atom("__exception__"), Type.boolean(true)],
            [Type.atom("args"), Type.nil()],
            [Type.atom("arity"), Type.integer(2)],
            [Type.atom("clauses"), Type.nil()],
            [Type.atom("function"), Type.atom("filter")],
            [Type.atom("kind"), Type.nil()],
            [Type.atom("module"), Type.atom("sets")],
          ]),
        },
        {
          name: "function_clause without a raising frame",
          raise: () => {
            throw new HologramBoxedError(Type.atom("function_clause"));
          },
          struct: Type.struct("FunctionClauseError", [
            [Type.atom("__exception__"), Type.boolean(true)],
            [Type.atom("args"), Type.nil()],
            [Type.atom("arity"), Type.nil()],
            [Type.atom("clauses"), Type.nil()],
            [Type.atom("function"), Type.nil()],
            [Type.atom("kind"), Type.nil()],
            [Type.atom("module"), Type.nil()],
          ]),
        },
        {
          name: "undef",
          raise: () =>
            Interpreter.raiseUndefinedFunctionError(
              Type.alias("Aaa.Bbb"),
              "my_fun",
              [Type.integer(1), Type.integer(2)],
            ),
          struct: Type.struct("UndefinedFunctionError", [
            [Type.atom("__exception__"), Type.boolean(true)],
            [Type.atom("arity"), Type.integer(2)],
            [Type.atom("function"), Type.atom("my_fun")],
            [Type.atom("message"), Type.nil()],
            [Type.atom("module"), Type.alias("Aaa.Bbb")],
            [Type.atom("reason"), Type.nil()],
          ]),
        },
        {
          name: "undef without a raising frame",
          raise: () => {
            throw new HologramBoxedError(Type.atom("undef"));
          },
          struct: Type.struct("UndefinedFunctionError", [
            [Type.atom("__exception__"), Type.boolean(true)],
            [Type.atom("arity"), Type.nil()],
            [Type.atom("function"), Type.nil()],
            [Type.atom("message"), Type.nil()],
            [Type.atom("module"), Type.nil()],
            [Type.atom("reason"), Type.nil()],
          ]),
        },
      ];

      for (const {name, raise, struct} of cases) {
        it(name, () => {
          const outerStruct = Type.errorStruct("MyType", "my message");
          let rescued = null;

          normalizeErrorStub = sinon
            .stub(Interpreter, "normalizeError")
            .callsFake((reason) => {
              try {
                raise();
              } catch (error) {
                rescued = error.struct;
              }

              return reason;
            });

          const error = new HologramBoxedError(outerStruct);

          assert.deepStrictEqual(rescued, struct);
          assert.deepStrictEqual(error.struct, outerStruct);
          assert.equal(boxedErrorMessage(error), "(MyType) my message");
        });
      }
    });

    for (const [kind, value, text] of [
      [
        "error",
        Type.errorStruct("MyRaisedType", "my raised message"),
        "** (MyRaisedType) my raised message",
      ],
      ["error", Type.atom("badarg"), "** (error) :badarg"],
      [
        "error",
        Type.struct("MyRaisedType", [
          [Type.atom("__exception__"), Type.boolean(true)],
        ]),
        "** (error) %{__struct__: MyRaisedType, __exception__: true}",
      ],
      ["throw", Type.integer(42), "** (throw) 42"],
      ["exit", Type.integer(42), "** (exit) 42"],
    ]) {
      for (const functionName of [
        "blameError",
        "getErrorType",
        "resolveErrorMessage",
      ]) {
        it(`names ${text} raised by ${functionName}`, () => {
          const stub = sinon.stub(Interpreter, functionName).callsFake(() => {
            throw new HologramBoxedError(value, Type.atom(kind));
          });

          try {
            const struct = Type.errorStruct("MyType", "my message");
            const error = new HologramBoxedError(struct);

            assert.strictEqual(error.struct, struct);

            assert.equal(
              boxedErrorMessage(error),
              `(MyType) my message (message derivation failed: ${text})`,
            );
          } finally {
            stub.restore();
          }
        });
      }
    }

    it("keeps the type and text when rendering the message raises", () => {
      const stub = sinon.stub(Interpreter, "formatBoxedError").callsFake(() => {
        throw new HologramBoxedError(Type.atom("badarg"));
      });

      try {
        const error = new HologramBoxedError(
          Type.errorStruct("MyType", "my message"),
        );

        assert.equal(error.message, "(MyType) my message");
      } finally {
        stub.restore();
      }
    });

    it("names a failure to print the value of the failure once, not over and over", () => {
      const reason = Type.tuple([
        Type.atom("case_clause"),
        Type.atom("weird atom"),
      ]);

      // Capped, as endless calls would exhaust the memory instead of failing the test.
      const stub = sinon
        .stub(Interpreter, "inspectAtomAs")
        .callsFake((_format, text) => {
          if (stub.callCount > 100) return text;
          throw new HologramBoxedError(reason);
        });

      try {
        const error = new HologramBoxedError(reason);

        assert.equal(
          boxedErrorMessage(error),
          "(CaseClauseError) a value that can't be inspected (message derivation failed: ** (error) a value that can't be inspected)",
        );

        assert.isBelow(stub.callCount, 20);
      } finally {
        stub.restore();
      }
    });

    it("derives the next error normally once the raise has unwound", () => {
      deriveByRaising(Type.atom("badarg"));

      new HologramBoxedError(Type.errorStruct("MyType", "my message"));

      normalizeErrorStub.restore();
      normalizeErrorStub = null;

      const struct = Type.errorStruct("MyType", "my message");
      const error = new HologramBoxedError(struct);

      assert.deepStrictEqual(error.struct, struct);
      assert.equal(boxedErrorMessage(error), "(MyType) my message");
    });
  });

  describe("failure in the derivation itself", () => {
    let normalizeErrorStub;

    // Mirrors the derivation machinery faulting rather than raising the Elixir way - a helper
    // reading a shape it doesn't handle, say - which arrives as a plain JavaScript error.
    const deriveByFaulting = () => {
      normalizeErrorStub = sinon
        .stub(Interpreter, "normalizeError")
        .callsFake(() => {
          throw new TypeError("my fault");
        });
    };

    afterEach(() => {
      normalizeErrorStub?.restore();
      normalizeErrorStub = null;
    });

    it("keeps the error the caller raised", () => {
      deriveByFaulting();

      const struct = Type.errorStruct("MyType", "my message");
      const error = new HologramBoxedError(struct);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, struct);
      assert.deepStrictEqual(error.struct, struct);
    });

    it("names the fault alongside the raw form", () => {
      deriveByFaulting();

      const error = new HologramBoxedError(
        Type.errorStruct("MyType", "my message"),
      );

      assert.equal(
        boxedErrorMessage(error),
        "(MyType) my message (message derivation failed: my fault)",
      );
    });

    it("names a fault that isn't a JS error", () => {
      for (const [fault, text] of [
        ["my fault", "my fault"],
        [null, "null"],
        [undefined, "undefined"],
        [Object.create(null), "unprintable JavaScript value"],
      ]) {
        const normalizeError = Interpreter.normalizeError;

        // Not a sinon stub, which returns instead of throwing undefined
        Interpreter.normalizeError = () => {
          throw fault;
        };

        try {
          const error = new HologramBoxedError(
            Type.errorStruct("MyType", "my message"),
          );

          assert.equal(
            boxedErrorMessage(error),
            `(MyType) my message (message derivation failed: ${text})`,
          );
        } finally {
          Interpreter.normalizeError = normalizeError;
        }
      }
    });

    it("keeps the error the caller raised when a proxy whose class can't be checked is thrown", () => {
      const {proxy, revoke} = Proxy.revocable({}, {});
      revoke();

      normalizeErrorStub = sinon
        .stub(Interpreter, "normalizeError")
        .callsFake(() => {
          throw proxy;
        });

      const error = new HologramBoxedError(
        Type.errorStruct("MyType", "my message"),
      );

      assert.equal(
        boxedErrorMessage(error),
        "(MyType) my message (message derivation failed: unprintable JavaScript value)",
      );
    });

    it("carries the raw form parts, the fault among them", () => {
      deriveByFaulting();

      const error = new HologramBoxedError(
        Type.errorStruct("MyType", "my message"),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(error.type, "MyType");

      assert.equal(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        error.text,
        "my message (message derivation failed: my fault)",
      );
    });

    it("prints structs as maps when an Inspect implementation faults", () => {
      const undefineInspectFixture = defineInspectFixture({
        implementations: {
          "MyApp.Faulty": () => {
            throw new TypeError("my fault");
          },
        },
        structFields: {"MyApp.Faulty": ["a"]},
      });

      try {
        const struct = Type.struct("MyApp.Faulty", [
          [Type.atom("a"), Type.integer(1)],
        ]);

        // Normalized to a CaseClauseError with the struct as its term. Its other keys print in the same
        // order with every Elixir version, unlike the ones of a KeyError.
        const error = new HologramBoxedError(
          Type.tuple([Type.atom("case_clause"), struct]),
        );

        assert.equal(
          boxedErrorMessage(error),
          "(CaseClauseError) %{__struct__: CaseClauseError, __exception__: true, term: %{__struct__: MyApp.Faulty, a: 1}} (message derivation failed: my fault)",
        );
      } finally {
        undefineInspectFixture();
      }
    });

    it("derives the next error normally", () => {
      deriveByFaulting();

      new HologramBoxedError(Type.errorStruct("MyType", "my message"));

      normalizeErrorStub.restore();
      normalizeErrorStub = null;

      const struct = Type.errorStruct("MyType", "my message");
      const error = new HologramBoxedError(struct);

      assert.equal(boxedErrorMessage(error), "(MyType) my message");
    });
  });

  describe("exit signal that ends the process", () => {
    const processExit = new ProcessExit(Type.atom("my_reason"));

    let stub = null;

    afterEach(() => {
      stub?.restore();
      stub = null;
    });

    function assertCarriedOut() {
      let thrown;

      try {
        new HologramBoxedError(Type.atom("my_error"));
      } catch (error) {
        thrown = error;
      }

      assert.strictEqual(thrown, processExit);
    }

    it("is carried out when sent while an error derives", () => {
      stub = sinon.stub(Interpreter, "blameError").throws(processExit);

      assertCarriedOut();
    });

    it("is carried out when sent while the message is rendered", () => {
      stub = sinon.stub(Interpreter, "formatBoxedError").throws(processExit);

      assertCarriedOut();
    });

    describe("settleEnding()", () => {
      const struct = Type.errorStruct("MyType", "my message");
      const fault = "(message derivation failed: ** (exit) :my_reason)";

      for (const functionName of [
        "blameError",
        "getErrorType",
        "normalizeError",
        "resolveErrorMessage",
      ]) {
        it(`names the exit when it's sent in ${functionName}`, () => {
          stub = sinon.stub(Interpreter, functionName).throws(processExit);
          const error = HologramBoxedError.underived(struct);

          assert.strictEqual(
            HologramBoxedError.settleEnding(error, false),
            error,
          );

          assert.isTrue(Object.hasOwn(error, "message"));
          assert.strictEqual(error.struct, struct);
          assert.equal(
            boxedErrorMessage(error),
            `(MyType) my message ${fault}`,
          );
        });
      }

      it("gives the type and text when the exit is sent while the message is rendered", () => {
        stub = sinon.stub(Interpreter, "formatBoxedError").throws(processExit);
        const error = HologramBoxedError.underived(struct);
        HologramBoxedError.settleEnding(error, false);

        assert.equal(error.message, "(MyType) my message");
      });

      it("names the exit when it's sent while the value is inspected", () => {
        const undefineInspectFixture = defineInspectFixture({
          implementations: {
            "MyApp.Exiting": () => {
              throw processExit;
            },
          },
          structFields: {"MyApp.Exiting": ["a"]},
        });

        try {
          const value = Type.struct("MyApp.Exiting", [
            [Type.atom("a"), Type.integer(1)],
          ]);

          const text = "%{__struct__: MyApp.Exiting, a: 1}";

          for (const kind of ["throw", "exit"]) {
            const error = HologramBoxedError.underived(value, Type.atom(kind));
            HologramBoxedError.settleEnding(error, false);

            assert.equal(
              boxedErrorMessage(error),
              `(${kind}) ${text} ${fault}`,
            );
          }

          // The raw struct of this reason has the value's text too.
          stub = sinon.stub(Interpreter, "normalizeError").throws(processExit);

          const error = HologramBoxedError.underived(
            Type.tuple([Type.atom("badarg"), value]),
          );

          HologramBoxedError.settleEnding(error, false);

          assert.equal(
            boxedErrorMessage(error),
            `(ArgumentError) argument error: ${text} ${fault}`,
          );
        } finally {
          undefineInspectFixture();
        }
      });

      it("counts for later reads when the flag was on", () => {
        stub = sinon.stub(Interpreter, "blameError").throws(processExit);
        const error = HologramBoxedError.underived(struct);

        try {
          HologramBoxedError.settleEnding(error, true);
          assert.isFalse(Object.hasOwn(error, "message"));
        } finally {
          HologramBoxedError.deferring = false;
        }

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(error.text, `my message ${fault}`);
      });

      it("returns any other thrown value as it is", () => {
        for (const value of [new TypeError("my fault"), processExit, null]) {
          assert.strictEqual(
            HologramBoxedError.settleEnding(value, false),
            value,
          );
        }
      });
    });

    it("leaves the next error deriving normally", () => {
      stub = sinon.stub(Interpreter, "blameError").throws(processExit);
      assertCarriedOut();
      stub.restore();

      const error = new HologramBoxedError(
        Type.errorStruct("MyType", "my message"),
      );

      assert.equal(boxedErrorMessage(error), "(MyType) my message");
    });
  });

  describe("fault after the struct is worked out", () => {
    afterEach(() => sinon.restore());

    for (const functionName of ["blameError", "resolveErrorMessage"]) {
      it(`keeps the details of the struct when ${functionName} faults`, () => {
        sinon.stub(Interpreter, functionName).throws(new TypeError("my fault"));

        let caught;

        try {
          Erlang["atom_to_binary/2"](Type.integer(1), Type.atom("utf8"));
        } catch (error) {
          caught = error;
        }

        const text =
          "errors were found at the given arguments:\n\n  * 1st argument: not an atom\n";

        assert.deepStrictEqual(
          caught.struct,
          Type.errorStruct("ArgumentError", text),
        );

        assert.strictEqual(caught.blamedStruct, caught.struct);

        assert.equal(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          caught.text,
          `${text} (message derivation failed: my fault)`,
        );
      });
    }
  });

  describe("message that isn't valid UTF-8", () => {
    const invalid = Bitstring.fromBytes([97, 255]);

    const structs = {
      "message field": Type.struct("MyType", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("message"), invalid],
      ]),
      "result of message/1": Type.struct("MyDerivedError", [
        [Type.atom("__exception__"), Type.boolean(true)],
      ]),
    };

    beforeEach(() => {
      CallStack.reset();
      globalThis.Elixir_MyDerivedError = {"message/1": () => invalid};
    });

    afterEach(() => {
      sinon.restore();
      delete globalThis.Elixir_MyDerivedError;
    });

    for (const [name, struct] of Object.entries(structs)) {
      it(`has U+FFFD for the invalid bytes of the ${name}`, () => {
        const error = new HologramBoxedError(struct);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(error.text, "a\uFFFD");
      });

      it(`keeps the text of the ${name} when only the type fails`, () => {
        sinon
          .stub(Interpreter, "getErrorType")
          .throws(new TypeError("my fault"));

        const error = new HologramBoxedError(struct);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(error.value, struct);

        assert.equal(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          error.text,
          "a\uFFFD (message derivation failed: my fault)",
        );
      });
    }
  });

  describe("rawMessage()", () => {
    it("gives the message field", () => {
      const struct = Type.errorStruct("MyType", "my message");

      assert.equal(HologramBoxedError.rawMessage(struct), "my message");
    });

    it("gives U+FFFD for the invalid bytes of the message field", () => {
      const struct = Type.struct("MyType", [
        [Type.atom("message"), Bitstring.fromBytes([97, 255])],
      ]);

      assert.equal(HologramBoxedError.rawMessage(struct), "a\uFFFD");
    });

    for (const [name, fields] of [
      ["isn't a binary", [[Type.atom("message"), Type.nil()]]],
      ["isn't there", [[Type.atom("term"), Type.integer(1)]]],
    ]) {
      it(`inspects the struct when the message field ${name}`, () => {
        const struct = Type.struct("MyType", fields);

        assert.equal(
          HologramBoxedError.rawMessage(struct),
          Interpreter.inspect(struct),
        );
      });
    }

    describe("custom default inspect_fun", () => {
      const struct = Type.struct("MyType", [
        [Type.atom("term"), Type.integer(1)],
      ]);

      afterEach(eraseDefaultInspectFun);

      it("prints with the function", () => {
        putDefaultInspectFun(() => Bitstring.fromText("hidden"));

        assert.equal(
          HologramBoxedError.rawMessage(struct),
          "%{__struct__: hidden, term: hidden}",
        );
      });

      it("doesn't show the struct when the function raises", () => {
        putDefaultInspectFun(() => {
          throw new HologramBoxedError(Type.atom("my_error"));
        });

        assert.equal(
          HologramBoxedError.rawMessage(struct),
          "a value that can't be inspected (message derivation failed: ** (error) a value that can't be inspected)",
        );
      });
    });
  });

  // The reasons whose struct depends on the raising frame are covered in "raw reason rescued while
  // deriving" too.
  describe("rawStruct()", () => {
    const one = Type.integer(1);
    const two = Type.integer(2);
    const nil = Type.nil();

    const exception = (aliasStr, fields = {}) =>
      Type.struct(aliasStr, [
        [Type.atom("__exception__"), Type.boolean(true)],
        ...Object.entries(fields).map(([name, value]) => [
          Type.atom(name),
          value,
        ]),
      ]);

    const tagged = (tag, ...terms) => Type.tuple([Type.atom(tag), ...terms]);

    const erlangError = (reason) =>
      exception("ErlangError", {original: reason, reason: nil});

    const frame = Type.tuple([
      Type.alias("MyModule"),
      Type.atom("my_fun"),
      Type.list([one, two]),
      Type.list(),
    ]);

    // Each is what ErlangError.normalize/2 gives for the reason too.
    const cases = [
      [
        Type.atom("badarg"),
        Type.errorStruct("ArgumentError", "argument error"),
      ],
      [
        Type.atom("badarith"),
        Type.errorStruct(
          "ArithmeticError",
          "bad argument in arithmetic expression",
        ),
      ],
      [Type.atom("cond_clause"), exception("CondClauseError")],
      [
        Type.atom("function_clause"),
        exception("FunctionClauseError", {
          args: nil,
          arity: two,
          clauses: nil,
          function: Type.atom("my_fun"),
          kind: nil,
          module: Type.alias("MyModule"),
        }),
      ],
      [
        Type.atom("system_limit"),
        Type.errorStruct("SystemLimitError", "a system limit has been reached"),
      ],
      [
        Type.atom("undef"),
        exception("UndefinedFunctionError", {
          arity: two,
          function: Type.atom("my_fun"),
          message: nil,
          module: Type.alias("MyModule"),
          reason: nil,
        }),
      ],
      [
        tagged("badarg", one),
        Type.errorStruct("ArgumentError", "argument error: 1"),
      ],
      [
        tagged("badarity", Type.tuple([one, Type.list([two])])),
        exception("BadArityError", {args: Type.list([two]), function: one}),
      ],
      [
        tagged("badbool", Type.atom("and"), one),
        exception("BadBooleanError", {operator: Type.atom("and"), term: one}),
      ],
      [tagged("badfun", one), exception("BadFunctionError", {term: one})],
      [
        tagged("badkey", one),
        exception("KeyError", {key: one, message: nil, term: nil}),
      ],
      [
        tagged("badkey", one, Type.map()),
        exception("KeyError", {key: one, message: nil, term: Type.map()}),
      ],
      [tagged("badmap", one), exception("BadMapError", {term: one})],
      [tagged("badmatch", one), exception("MatchError", {term: one})],
      [tagged("case_clause", one), exception("CaseClauseError", {term: one})],
      [tagged("else_clause", one), exception("WithClauseError", {term: one})],
      [tagged("try_clause", one), exception("TryClauseError", {term: one})],

      // Reasons without an exception of their own
      ...[
        Type.atom("my_reason"),
        Type.atom("constructor"),
        one,
        Type.tuple([]),
        Type.tuple([one, two]),
        tagged("badarity", one),
        tagged("badmatch"),
        tagged("badmatch", one, two),
        tagged("badbool", one),
        tagged("constructor", one),
        Type.struct("MyStruct", []),
      ].map((reason) => [reason, erlangError(reason)]),
    ];

    for (const [reason, expected] of cases) {
      it(Interpreter.inspect(reason), () => {
        const stacktrace = Type.list([frame]);
        const result = HologramBoxedError.rawStruct(reason, stacktrace);

        assert.deepStrictEqual(result, expected);

        assert.isTrue(
          Interpreter.isStrictlyEqual(
            result,
            Elixir_ErlangError["normalize/2"](reason, stacktrace),
          ),
        );
      });
    }

    describe("{:badstruct, struct, term}", () => {
      const reason = tagged("badstruct", Type.alias("MyStruct"), one);

      afterEach(() => {
        delete globalThis.Elixir_BadStructError;
      });

      it("with an Elixir that has BadStructError", () => {
        globalThis.Elixir_BadStructError = {};

        const result = HologramBoxedError.rawStruct(reason, Type.list());

        assert.deepStrictEqual(
          result,
          exception("BadStructError", {
            struct: Type.alias("MyStruct"),
            term: one,
          }),
        );

        assert.isTrue(
          Interpreter.isStrictlyEqual(
            result,
            Elixir_ErlangError["normalize/2"](reason, Type.list()),
          ),
        );
      });

      it("with an Elixir that doesn't have it", () => {
        assert.deepStrictEqual(
          HologramBoxedError.rawStruct(reason, Type.list()),
          erlangError(reason),
        );
      });
    });

    it("leaves out the message about a key read from a term that isn't a map", () => {
      const result = HologramBoxedError.rawStruct(
        tagged("badkey", one, two),
        Type.list(),
      );

      assert.deepStrictEqual(
        result,
        exception("KeyError", {key: one, message: nil, term: two}),
      );
    });

    it("takes the map a key is missing from out of the raising frame", () => {
      const map = Type.map([[two, one]]);

      const buildFrame = (module, functionName, args) =>
        Type.tuple([
          module,
          Type.atom(functionName),
          Type.list(args),
          Type.list(),
        ]);

      const frames = [
        buildFrame(Type.atom("erlang"), "map_get", [one, map]),
        buildFrame(Type.atom("maps"), "get", [one, map]),
        buildFrame(Type.atom("maps"), "update", [one, two, map]),
        buildFrame(Type.alias("Map"), "update!", [map, one, two]),
        buildFrame(Type.alias("Map"), "get_and_update!", [map, one, two]),
      ];

      for (const mapFrame of frames) {
        assert.deepStrictEqual(
          HologramBoxedError.rawStruct(
            tagged("badkey", one),
            Type.list([mapFrame]),
          ),
          exception("KeyError", {key: one, message: nil, term: map}),
        );
      }
    });

    it("gives back an exception struct", () => {
      const struct = Type.errorStruct("MyType", "my message");

      assert.strictEqual(
        HologramBoxedError.rawStruct(struct, Type.list()),
        struct,
      );
    });

    describe("a struct whose __exception__ isn't true", () => {
      const struct = Type.struct("MyError", [
        [Type.atom("__exception__"), Type.boolean(false)],
      ]);

      afterEach(() => {
        delete globalThis.Elixir_BadStructError;
      });

      it("is wrapped with an Elixir that has BadStructError", () => {
        globalThis.Elixir_BadStructError = {};

        assert.deepStrictEqual(
          HologramBoxedError.rawStruct(struct, Type.list()),
          erlangError(struct),
        );
      });

      it("is given back with an Elixir that doesn't have it", () => {
        assert.strictEqual(
          HologramBoxedError.rawStruct(struct, Type.list()),
          struct,
        );
      });
    });
  });

  describe("rawParts()", () => {
    const failure = {error: new Error("my fault")};
    const faultText = "(message derivation failed: my fault)";

    it("names the failure after the message that the struct has", () => {
      assert.deepStrictEqual(
        HologramBoxedError.rawParts(
          Type.atom("badarith"),
          Type.list(),
          failure,
        ),
        {
          struct: Type.errorStruct(
            "ArithmeticError",
            "bad argument in arithmetic expression",
          ),
          text: `bad argument in arithmetic expression ${faultText}`,
          type: "ArithmeticError",
        },
      );
    });

    it("gives the inspected struct when it has no message", () => {
      const reason = Type.tuple([Type.atom("badmap"), Type.integer(1)]);

      const struct = Type.struct("BadMapError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("term"), Type.integer(1)],
      ]);

      assert.deepStrictEqual(
        HologramBoxedError.rawParts(reason, Type.list(), failure),
        {
          struct,
          text: `${Interpreter.inspect(struct)} ${faultText}`,
          type: "BadMapError",
        },
      );
    });

    describe("with a value that can't be inspected", () => {
      const value = Type.struct("MyType", [
        [Type.atom("term"), Type.integer(1)],
      ]);

      const reason = Type.tuple([Type.atom("badarg"), value]);

      let fault, undefineInspectFixture;

      beforeEach(() => {
        undefineInspectFixture = defineInspectFixture({
          implementations: {
            MyType: () => {
              throw fault;
            },
          },
          structFields: {MyType: ["term"]},
        });
      });

      afterEach(() => undefineInspectFixture());

      it("names only the given failure, once", () => {
        fault = new Error("my other fault");

        assert.deepStrictEqual(
          HologramBoxedError.rawParts(reason, Type.list(), failure),
          {
            struct: Type.errorStruct(
              "ArgumentError",
              `argument error: %{__struct__: MyType, term: 1} ${faultText}`,
            ),
            text: `argument error: %{__struct__: MyType, term: 1} ${faultText}`,
            type: "ArgumentError",
          },
        );
      });

      it("lets a ProcessExit through", () => {
        fault = new ProcessExit(Type.atom("my_reason"));

        assert.strictEqual(
          thrownBy(() =>
            HologramBoxedError.rawParts(reason, Type.list(), failure),
          ),
          fault,
        );
      });
    });
  });

  describe("safeInspect()", () => {
    const struct = Type.struct("MyType", [
      [Type.atom("term"), Type.integer(1)],
    ]);

    const structText = "%{__struct__: MyType, term: 1}";

    let impl, undefineInspectFixture;

    beforeEach(() => {
      undefineInspectFixture = defineInspectFixture({
        implementations: {MyType: () => impl()},
        structFields: {MyType: ["term"]},
      });
    });

    afterEach(() => undefineInspectFixture());

    it("gives the inspected value", () => {
      impl = () => Bitstring.fromText("#MyType<1>");

      assert.equal(HologramBoxedError.safeInspect(struct), "#MyType<1>");
    });

    for (const kind of ["throw", "exit"]) {
      it(`gives structs as maps and names the failure for the ${kind} kind`, () => {
        impl = () => {
          throw new HologramBoxedError(struct, Type.atom(kind));
        };

        assert.equal(
          HologramBoxedError.safeInspect(struct),
          `${structText} (message derivation failed: ** (${kind}) ${structText})`,
        );
      });
    }

    it("inspects with the given options", () => {
      const value = Type.list([Type.integer(1), Type.integer(2)]);
      const opts = Type.keywordList([[Type.atom("limit"), Type.integer(1)]]);

      assert.equal(
        HologramBoxedError.safeInspect(value, null, opts),
        "[1, ...]",
      );
    });

    it("keeps the given options when it gives structs as maps", () => {
      impl = () => {
        throw new Error("my fault");
      };

      const value = Type.tuple([Type.charlist("ab"), struct]);

      const opts = Type.keywordList([
        [Type.atom("charlists"), Type.atom("as_lists")],
      ]);

      assert.equal(
        HologramBoxedError.safeInspect(value, null, opts),
        `{[97, 98], ${structText}} (message derivation failed: my fault)`,
      );
    });

    it("doesn't show the value when an inspect_fun in the options fails", () => {
      const inspectFun = Type.compiledFunction(
        Type.atom("my_module"),
        "-my_fun/0-fun-0-",
        2,
        0,
        12345,
        [],
        () => {
          throw new Error("my fault");
        },
      );

      const text = HologramBoxedError.safeInspect(
        Type.atom("my_secret"),
        null,
        Type.keywordList([[Type.atom("inspect_fun"), inspectFun]]),
      );

      assert.notInclude(text, "my_secret");
      assert.include(text, "(message derivation failed: my fault)");
    });

    it("doesn't show the value when the options can't be used", () => {
      const text = HologramBoxedError.safeInspect(
        Type.atom("my_secret"),
        null,
        Type.atom("nil"),
      );

      assert.notInclude(text, "my_secret");
      assert.include(text, "message derivation failed");
    });

    it("names a given failure after the inspected value", () => {
      assert.equal(
        HologramBoxedError.safeInspect(Type.integer(1), {
          error: new Error("my fault"),
        }),
        "1 (message derivation failed: my fault)",
      );
    });

    it("names only the given failure when inspecting fails too", () => {
      impl = () => {
        throw new Error("my other fault");
      };

      assert.equal(
        HologramBoxedError.safeInspect(struct, {error: new Error("my fault")}),
        `${structText} (message derivation failed: my fault)`,
      );
    });

    it("lets a ProcessExit through", () => {
      const processExit = new ProcessExit(Type.atom("my_reason"));

      impl = () => {
        throw processExit;
      };

      assert.strictEqual(
        thrownBy(() => HologramBoxedError.safeInspect(struct)),
        processExit,
      );
    });
  });

  describe("underived()", () => {
    afterEach(() => {
      delete globalThis.Elixir_MyCountedType;
    });

    for (const kind of ["error", "throw", "exit"]) {
      it(`leaves the report of the ${kind} kind to rederive()`, () => {
        const value = Type.errorStruct("MyType", "my message");
        const normalizeError = sinon.spy(Interpreter, "normalizeError");
        const inspect = sinon.spy(Interpreter, "inspect");

        try {
          CallStack.push(myModuleFrame);
          const error = HologramBoxedError.underived(value, Type.atom(kind));
          CallStack.pop();

          assert.instanceOf(error, HologramBoxedError);
          assert.deepStrictEqual(error.kind, Type.atom(kind));
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(error.value, value);
          assert.deepStrictEqual(error.stacktrace, [myModuleFrame]);

          sinon.assert.notCalled(normalizeError);
          sinon.assert.notCalled(inspect);
          assert.isFalse(Object.hasOwn(error, "message"));

          error.rederive();
          assert.isTrue(Object.hasOwn(error, "message"));
        } finally {
          normalizeError.restore();
          inspect.restore();
        }
      });
    }

    it("equals a constructed error once both derive with the same stacktrace", () => {
      const reason = Type.atom("undef");

      const [underived, constructed] = [
        HologramBoxedError.underived(reason),
        new HologramBoxedError(reason),
      ].map((error) => {
        error.stacktrace = [myModuleFrame];
        error.rederive();

        return Object.fromEntries(
          [
            "blamedStruct",
            "kind",
            "message",
            "stacktrace",
            "struct",
            "text",
            "type",
            "value",
          ].map((name) => [name, error[name]]),
        );
      });

      assert.isTrue(Type.isStruct(underived.struct));
      assert.deepStrictEqual(underived, constructed);
    });

    for (const kind of ["throw", "exit"]) {
      it(`carries the type, text and message of the ${kind} kind`, () => {
        const error = HologramBoxedError.underived(
          Type.integer(42),
          Type.atom(kind),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(error.type, kind);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(error.text, "42");
        assert.equal(boxedErrorMessage(error), `(${kind}) 42`);
      });
    }

    it("lets a raise run the exception's message/1 once", () => {
      const message = sinon.stub().returns(Type.bitstring("my message"));
      globalThis.Elixir_MyCountedType = {"message/1": message};

      const struct = Type.struct("MyCountedType", [
        [Type.atom("__exception__"), Type.boolean(true)],
      ]);

      let caught;

      try {
        Erlang["error/1"](struct);
      } catch (error) {
        caught = error;
      }

      assert.equal(boxedErrorMessage(caught), "(MyCountedType) my message");
      sinon.assert.calledOnce(message);
    });
  });

  describe("throw kind", () => {
    it("sets kind and value", () => {
      const value = Type.integer(42);
      const error = new HologramBoxedError(value, Type.atom("throw"));

      assert.deepStrictEqual(error.kind, Type.atom("throw"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, value);
    });

    it("captures a call stack snapshot at construction time", () => {
      CallStack.push(myModuleFrame);
      const error = new HologramBoxedError(
        Type.integer(42),
        Type.atom("throw"),
      );
      CallStack.pop();

      assert.deepStrictEqual(error.stacktrace, [myModuleFrame]);
    });

    it("renders the message from the inspected value", () => {
      const value = Type.integer(42);
      const error = new HologramBoxedError(value, Type.atom("throw"));

      assert.equal(boxedErrorMessage(error), "(throw) 42");
    });

    it("rederive renders the message with the stacktrace it now carries", () => {
      const error = new HologramBoxedError(
        Type.integer(42),
        Type.atom("throw"),
      );

      error.stacktrace = [myModuleFrame];
      error.rederive();

      assert.equal(
        error.message,
        "\n\n** (throw) 42\n" +
          "    lib/my_module.ex:11: MyModule.my_fun/1\n" +
          "\nJavaScript stacktrace:",
      );
    });

    it("rederive doesn't inspect the value again", () => {
      const error = new HologramBoxedError(
        Type.integer(42),
        Type.atom("throw"),
      );

      const inspectSpy = sinon.spy(Interpreter, "inspect");

      try {
        error.rederive();
        assert.isFalse(inspectSpy.calledWith(Type.integer(42)));
      } finally {
        inspectSpy.restore();
      }
    });

    it("names the JS error that inspecting the value throws", () => {
      const inspectStub = sinon.stub(Interpreter, "inspect");
      inspectStub.onFirstCall().throws(new RangeError("my fault"));
      inspectStub.returns("42");

      try {
        const error = new HologramBoxedError(
          Type.integer(42),
          Type.atom("throw"),
        );

        assert.equal(
          boxedErrorMessage(error),
          "(throw) 42 (message derivation failed: my fault)",
        );
      } finally {
        inspectStub.restore();
      }
    });

    it("names the boxed error that inspecting the value throws", () => {
      const inspectStub = sinon.stub(Interpreter, "inspect");

      inspectStub
        .onFirstCall()
        .throws(HologramBoxedError.underived(Type.atom("badarg")));

      inspectStub.returns("42");

      try {
        const error = new HologramBoxedError(
          Type.integer(42),
          Type.atom("throw"),
        );

        assert.equal(
          boxedErrorMessage(error),
          "(throw) 42 (message derivation failed: ** (error) 42)",
        );
      } finally {
        inspectStub.restore();
      }
    });

    it("carries out an exit signal that inspecting the value throws", () => {
      const fault = new ProcessExit(Type.atom("my_reason"));
      const inspectStub = sinon.stub(Interpreter, "inspect");
      inspectStub.onFirstCall().throws(fault);
      inspectStub.returns("42");

      try {
        assert.strictEqual(
          thrownBy(
            () => new HologramBoxedError(Type.integer(42), Type.atom("throw")),
          ),
          fault,
        );
      } finally {
        inspectStub.restore();
      }
    });

    describe("Inspect implementation that throws a JS error", () => {
      const fault = new TypeError("my fault");

      const struct = Type.struct("MyApp.Faulty", [
        [Type.atom("a"), Type.integer(1)],
      ]);

      let undefineInspectFixture;

      beforeEach(() => {
        undefineInspectFixture = defineInspectFixture({
          implementations: {
            "MyApp.Faulty": () => {
              throw fault;
            },
          },
          structFields: {"MyApp.Faulty": ["a"]},
        });
      });

      afterEach(() => undefineInspectFixture());

      for (const kind of ["throw", "exit"]) {
        it(`prints structs as maps for the ${kind} kind`, () => {
          const error = new HologramBoxedError(
            Type.list([struct]),
            Type.atom(kind),
          );

          assert.equal(
            boxedErrorMessage(error),
            `(${kind}) [%{__struct__: MyApp.Faulty, a: 1}] (message derivation failed: my fault)`,
          );
        });
      }

      for (const kind of ["error", "throw", "exit"]) {
        it(`doesn't show the value with a custom default inspect_fun for the ${kind} kind`, () => {
          putDefaultInspectFun((term, opts) =>
            globalThis.Elixir_Inspect["inspect/2"](term, opts),
          );

          try {
            const value =
              kind === "error"
                ? Type.tuple([Type.atom("case_clause"), struct])
                : struct;

            const error = new HologramBoxedError(value, Type.atom(kind));
            const type = kind === "error" ? "CaseClauseError" : kind;

            assert.equal(
              boxedErrorMessage(error),
              `(${type}) a value that can't be inspected (message derivation failed: my fault)`,
            );
          } finally {
            eraseDefaultInspectFun();
          }
        });
      }
    });

    it("carries the kind and the inspected value as the message parts", () => {
      const error = new HologramBoxedError(
        Type.integer(42),
        Type.atom("throw"),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(error.type, "throw");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(error.text, "42");
    });
  });

  describe("exit kind", () => {
    it("sets kind and value", () => {
      const value = Type.integer(42);
      const error = new HologramBoxedError(value, Type.atom("exit"));

      assert.deepStrictEqual(error.kind, Type.atom("exit"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, value);
    });

    it("renders the message from the inspected value", () => {
      const value = Type.integer(42);
      const error = new HologramBoxedError(value, Type.atom("exit"));

      assert.equal(boxedErrorMessage(error), "(exit) 42");
    });
  });

  describe("Inspect implementation that throws its own struct", () => {
    const struct = Type.struct("MyApp.Faulty", [
      [Type.atom("a"), Type.integer(1)],
    ]);

    const structText = "%{__struct__: MyApp.Faulty, a: 1}";
    const uninspectable = "a value that can't be inspected";

    const caseClause = Type.tuple([Type.atom("case_clause"), struct]);

    let implSpy;
    let undefineInspectFixture;

    beforeEach(() => {
      implSpy = sinon.spy(() => {
        throw new HologramBoxedError(struct, Type.atom("throw"));
      });

      undefineInspectFixture = defineInspectFixture({
        implementations: {"MyApp.Faulty": implSpy},
        structFields: {"MyApp.Faulty": ["a"]},
      });
    });

    afterEach(() => {
      eraseDefaultInspectFun();
      undefineInspectFixture();
    });

    for (const kind of ["throw", "exit"]) {
      describe(`that ends with an exception by ${kind}`, () => {
        const exception = Type.errorStruct("MyRaisedType", "my secret");

        beforeEach(() => {
          undefineInspectFixture();

          undefineInspectFixture = defineInspectFixture({
            implementations: {
              "MyApp.Faulty": () => {
                throw new HologramBoxedError(exception, Type.atom(kind));
              },
            },
            structFields: {"MyApp.Faulty": ["a"]},
          });
        });

        it("names the kind and the exception as a map", () => {
          const error = new HologramBoxedError(struct, Type.atom("throw"));

          assert.equal(
            boxedErrorMessage(error),
            `(throw) ${structText} (message derivation failed: ** (${kind}) %{__struct__: MyRaisedType, __exception__: true, message: "my secret"})`,
          );
        });

        it("doesn't show the exception's message with a custom default inspect_fun", () => {
          putDefaultInspectFun((term, opts) =>
            globalThis.Elixir_Inspect["inspect/2"](term, opts),
          );

          const error = new HologramBoxedError(struct, Type.atom("throw"));

          assert.equal(
            boxedErrorMessage(error),
            `(throw) ${uninspectable} (message derivation failed: ** (${kind}) ${uninspectable})`,
          );
        });
      });
    }

    for (const [kind, value, type, text] of [
      [
        "error",
        caseClause,
        "CaseClauseError",
        `%{__struct__: CaseClauseError, __exception__: true, term: ${structText}}`,
      ],
      ["throw", struct, "throw", structText],
      ["exit", struct, "exit", structText],
    ]) {
      it(`is named without running it over and over for the ${kind} kind`, () => {
        const error = new HologramBoxedError(value, Type.atom(kind));

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(error.value, value);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(error.type, type);

        assert.equal(
          boxedErrorMessage(error),
          `(${type}) ${text} (message derivation failed: ** (throw) ${structText})`,
        );

        assert.isAtMost(implSpy.callCount, 2);
      });

      it(`shows neither value with a custom default inspect_fun for the ${kind} kind`, () => {
        putDefaultInspectFun((term, opts) =>
          globalThis.Elixir_Inspect["inspect/2"](term, opts),
        );

        const error = new HologramBoxedError(value, Type.atom(kind));

        assert.equal(
          boxedErrorMessage(error),
          `(${type}) ${uninspectable} (message derivation failed: ** (throw) ${uninspectable})`,
        );
      });

      it(`keeps the type with a custom default inspect_fun that raises for every term for the ${kind} kind`, () => {
        putDefaultInspectFun(() => {
          throw new HologramBoxedError(Type.atom("my_error"));
        });

        const error = new HologramBoxedError(value, Type.atom(kind));

        assert.equal(
          boxedErrorMessage(error),
          `(${type}) ${uninspectable} (message derivation failed: ** (error) ${uninspectable})`,
        );
      });

      it(`gives a fixed text for a value that can't be printed as a map either for the ${kind} kind`, () => {
        const inspect = Interpreter.inspect;

        const stub = sinon
          .stub(Interpreter, "inspect")
          .callsFake((term, opts) => {
            if (opts !== undefined) throw new TypeError("my fault");
            return inspect(term);
          });

        try {
          const error = new HologramBoxedError(value, Type.atom(kind));

          assert.equal(
            boxedErrorMessage(error),
            `(${type}) ${uninspectable} (message derivation failed: ** (throw) ${uninspectable})`,
          );
        } finally {
          stub.restore();
        }
      });
    }

    it("is named when it's the term of a badarg raised while another error derives", () => {
      let error;

      const stub = sinon.stub(Interpreter, "blameError").callsFake(() => {
        error = new HologramBoxedError(
          Type.tuple([Type.atom("badarg"), struct]),
        );
        throw error;
      });

      try {
        new HologramBoxedError(Type.atom("badarith"));
      } finally {
        stub.restore();
      }

      assert.equal(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        error.text,
        `argument error: ${structText} (message derivation failed: ** (throw) ${structText})`,
      );
    });

    it("is thrown by rawStruct() and rawMessage(), which have no error to keep", () => {
      const exception = Type.struct("MyType", [[Type.atom("term"), struct]]);

      for (const fun of [
        () =>
          HologramBoxedError.rawStruct(
            Type.tuple([Type.atom("badarg"), struct]),
            Type.list(),
          ),
        () => HologramBoxedError.rawMessage(exception),
      ]) {
        const thrown = thrownBy(fun);

        assert.isTrue(HologramBoxedError.is(thrown));
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(thrown.value, struct);
      }
    });

    it("is named once, in the message field of the raw struct too", () => {
      const stub = sinon
        .stub(Interpreter, "normalizeError")
        .callsFake((reason) => Interpreter.inspect(reason));

      try {
        const error = new HologramBoxedError(
          Type.tuple([Type.atom("badarg"), struct]),
        );

        const text = `argument error: ${structText} (message derivation failed: ** (throw) ${structText})`;

        assert.equal(boxedErrorMessage(error), `(ArgumentError) ${text}`);

        assert.deepStrictEqual(
          error.struct,
          Type.errorStruct("ArgumentError", text),
        );
      } finally {
        stub.restore();
      }
    });

    it("is named once when its text has a lone surrogate", () => {
      implSpy = () => {
        throw new TypeError("my \ud83d fault");
      };

      undefineInspectFixture();

      undefineInspectFixture = defineInspectFixture({
        implementations: {"MyApp.Faulty": implSpy},
        structFields: {"MyApp.Faulty": ["a"]},
      });

      const stub = sinon
        .stub(Interpreter, "normalizeError")
        .callsFake((reason) => Interpreter.inspect(reason));

      try {
        const error = new HologramBoxedError(
          Type.tuple([Type.atom("badarg"), struct]),
        );

        assert.equal(
          boxedErrorMessage(error),
          `(ArgumentError) argument error: ${structText} (message derivation failed: my \uFFFD fault)`,
        );
      } finally {
        stub.restore();
      }
    });

    it("is thrown when the struct is read and normalizing inspects the value", () => {
      const stub = sinon
        .stub(Interpreter, "normalizeError")
        .callsFake((reason) => Interpreter.inspect(reason));

      try {
        const error = HologramBoxedError.underived(caseClause);
        const thrown = thrownBy(() => error.struct);

        assert.isTrue(HologramBoxedError.is(thrown));
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(thrown.value, struct);
        assert.isTrue(Object.hasOwn(thrown, "message"));

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.include(error.text, "(message derivation failed: ** (throw) ");
      } finally {
        stub.restore();
      }
    });

    it("doesn't replace an error that leaves withReport() or withoutDeferring()", () => {
      for (const functionName of ["withReport", "withoutDeferring"]) {
        for (const [kind, value] of [
          ["error", caseClause],
          ["throw", struct],
          ["exit", struct],
        ]) {
          const error = HologramBoxedError.underived(value, Type.atom(kind));

          const thrown = thrownBy(() =>
            HologramBoxedError[functionName](() => {
              throw error;
            }),
          );

          assert.strictEqual(thrown, error);
          assert.isTrue(Object.hasOwn(error, "message"));
        }
      }
    });
  });

  describe("Inspect implementation that calls JS", () => {
    const faultyStruct = Type.struct("MyApp.Faulty", [
      [Type.atom("a"), Type.integer(1)],
    ]);

    const faultyText = "%{__struct__: MyApp.Faulty, a: 1}";
    const uninspectable = "a value that can't be inspected";

    const holderStruct = Type.struct("MyApp.Holder", [
      [Type.atom("b"), Type.integer(2)],
    ]);

    const userStruct = Type.struct("MyApp.User", [
      [Type.atom("secret"), Type.integer(42)],
    ]);

    const caseClause = Type.tuple([Type.atom("case_clause"), faultyStruct]);

    // What the implementation gives when its callback raises caseClause.
    const inspectErrorText = `#Inspect.Error<
    got CaseClauseError with message:

      """
      no case clause matching:

          ${faultyText}
      """

  while inspecting:

      ${faultyText}
>`;

    let callbackError;
    let implSpy;
    let messages;
    let undefineInspectFixture;

    // Calls a JS callback that throws the boxed error the function builds, and keeps the message the JS
    // code reads from it.
    const callThrowingCallback = (buildError) => {
      const callback = unbox(
        Type.compiledFunction(
          Type.atom("my_module"),
          "-my_fun/0-fun-0-",
          0,
          0,
          12345,
          [],
          () => {
            throw buildError();
          },
        ),
        Type.atom("my_module"),
      );

      try {
        callback();
      } catch (error) {
        messages.push(error.message);
        throw error;
      }
    };

    const putDelegatingInspectFun = () =>
      putDefaultInspectFun((term, opts) =>
        Type.isStruct(term, "MyApp.User")
          ? Bitstring.fromText("[redacted]")
          : globalThis.Elixir_Inspect["inspect/2"](term, opts),
      );

    beforeEach(() => {
      messages = [];

      // Capped, as endless calls would exhaust the memory instead of failing the test.
      implSpy = sinon.spy(() =>
        implSpy.callCount > 100
          ? Type.bitstring("#Faulty<>")
          : callThrowingCallback(
              () => new HologramBoxedError(...callbackError),
            ),
      );

      undefineInspectFixture = defineInspectFixture({
        implementations: {
          "MyApp.Faulty": implSpy,
          "MyApp.Holder": () => {
            try {
              callThrowingCallback(
                () =>
                  new HologramBoxedError(
                    Type.tuple([Type.atom("badmatch"), userStruct]),
                  ),
              );
            } catch {
              // The JS code goes on.
            }

            return Type.bitstring("#Holder<>");
          },
          "MyApp.User": () => Type.bitstring("#User<>"),
        },
        structFields: {
          "MyApp.Faulty": ["a"],
          "MyApp.Holder": ["b"],
          "MyApp.User": ["secret"],
        },
      });
    });

    afterEach(() => {
      eraseDefaultInspectFun();
      undefineInspectFixture();
    });

    describe("whose callback throws the same struct", () => {
      const thrownText = `(throw) ${faultyText} (message derivation failed: ** (throw) ${faultyText})`;

      beforeEach(() => {
        callbackError = [faultyStruct, Type.atom("throw")];
      });

      it("isn't run over and over for an uncaught throw", () => {
        const error = new HologramBoxedError(faultyStruct, Type.atom("throw"));

        assert.equal(boxedErrorMessage(error), thrownText);
        assert.isBelow(implSpy.callCount, 20);
      });

      it("isn't run over and over for an uncaught error", () => {
        const error = new HologramBoxedError(caseClause);

        assert.equal(
          boxedErrorMessage(error),
          `(CaseClauseError) %{__struct__: CaseClauseError, __exception__: true, term: ${faultyText}} (message derivation failed: ** (throw) ${faultyText})`,
        );

        assert.isBelow(implSpy.callCount, 20);
      });

      it("isn't run over and over for a plain inspect", () => {
        const error = thrownBy(() => Interpreter.inspect(faultyStruct));

        assert.equal(boxedErrorMessage(error), thrownText);
        assert.isBelow(implSpy.callCount, 20);
      });

      it("doesn't show the value in any of the messages with a custom default inspect_fun", () => {
        putDelegatingInspectFun();

        const error = new HologramBoxedError(faultyStruct, Type.atom("throw"));

        assert.equal(
          boxedErrorMessage(error),
          `(throw) ${uninspectable} (message derivation failed: ** (throw) ${uninspectable})`,
        );

        // The first message is the one of the error raised deepest.
        assert.deepStrictEqual(messages, [
          `\n\n** (throw) ${uninspectable}\nJavaScript stacktrace:`,
          `\n\n** (throw) ${uninspectable} (message derivation failed: ** (throw) ${uninspectable})\nJavaScript stacktrace:`,
        ]);
      });
    });

    describe("whose callback raises an error with the same struct", () => {
      beforeEach(() => {
        callbackError = [caseClause];
      });

      it("isn't run over and over for an uncaught throw", () => {
        const error = new HologramBoxedError(faultyStruct, Type.atom("throw"));

        assert.equal(boxedErrorMessage(error), `(throw) ${inspectErrorText}`);
        assert.isBelow(implSpy.callCount, 20);
      });

      it("isn't run over and over for an uncaught error", () => {
        const error = new HologramBoxedError(caseClause);

        assert.equal(
          boxedErrorMessage(error),
          `(CaseClauseError) no case clause matching:\n\n    ${inspectErrorText}\n`,
        );

        assert.isBelow(implSpy.callCount, 20);
      });

      it("isn't run over and over for a plain inspect", () => {
        assert.equal(Interpreter.inspect(faultyStruct), inspectErrorText);
        assert.isBelow(implSpy.callCount, 20);
      });
    });

    describe("that catches an error about another struct", () => {
      const holderMessage = (termText) =>
        `\n\n** (MatchError) %{__struct__: MatchError, __exception__: true, term: ${termText}}\nJavaScript stacktrace:`;

      it("reads a message with the other struct's Inspect text", () => {
        const error = new HologramBoxedError(holderStruct, Type.atom("throw"));

        assert.equal(boxedErrorMessage(error), "(throw) #Holder<>");
        assert.deepStrictEqual(messages, [holderMessage("#User<>")]);
      });

      it("reads a message printed with the custom default inspect_fun", () => {
        putDelegatingInspectFun();

        const error = new HologramBoxedError(holderStruct, Type.atom("throw"));

        assert.equal(boxedErrorMessage(error), "(throw) #Holder<>");
        assert.deepStrictEqual(messages, [holderMessage("[redacted]")]);
      });

      it("reads the same message after an implementation that ran into the limit", () => {
        callbackError = [faultyStruct, Type.atom("throw")];
        new HologramBoxedError(faultyStruct, Type.atom("throw"));
        messages = [];

        new HologramBoxedError(holderStruct, Type.atom("throw"));

        assert.deepStrictEqual(messages, [holderMessage("#User<>")]);
      });
    });
  });

  describe("is()", () => {
    it("is true for a boxed error of any kind", () => {
      for (const kind of ["error", "throw", "exit"]) {
        const error = new HologramBoxedError(Type.integer(1), Type.atom(kind));

        assert.isTrue(HologramBoxedError.is(error));
      }
    });

    it("is false for any other thrown value", () => {
      const {proxy, revoke} = Proxy.revocable({}, {});
      revoke();

      for (const value of [new TypeError("my fault"), null, "a", proxy]) {
        assert.isFalse(HologramBoxedError.is(value));
      }
    });

    it("runs no trap of a proxy, and is false for one around a boxed error", () => {
      const traps = [];

      // Every trap the engine looks up is read from the handler.
      const handler = new Proxy(
        {},
        {
          get(_target, trap) {
            traps.push(trap);
          },
        },
      );

      const proxy = new Proxy(
        new HologramBoxedError(Type.atom("badarg")),
        handler,
      );

      assert.isFalse(HologramBoxedError.is(proxy));
      assert.deepStrictEqual(traps, []);
    });
  });

  describe("isError()", () => {
    const badarg = Type.atom("badarg");

    it("tells an error from a throw and an exit", () => {
      const isError = (kind) =>
        HologramBoxedError.isError(
          new HologramBoxedError(badarg, Type.atom(kind)),
        );

      assert.isTrue(isError("error"));
      assert.isFalse(isError("throw"));
      assert.isFalse(isError("exit"));
    });

    it("is false for any other thrown value", () => {
      const {proxy, revoke} = Proxy.revocable({}, {});
      revoke();

      for (const value of [new TypeError("my fault"), null, "a", proxy]) {
        assert.isFalse(HologramBoxedError.isError(value));
      }
    });

    it("doesn't work out the struct", () => {
      const normalizeError = sinon.spy(Interpreter, "normalizeError");

      try {
        HologramBoxedError.deferring = true;

        assert.isTrue(
          HologramBoxedError.isError(new HologramBoxedError(badarg)),
        );

        sinon.assert.notCalled(normalizeError);
      } finally {
        HologramBoxedError.deferring = false;
        normalizeError.restore();
      }
    });
  });

  describe("cause", () => {
    const original = new TypeError("offline");

    const jsErrorStruct = (value) =>
      Type.struct("Hologram.JSError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("message"), Type.bitstring("offline")],
        [Type.atom("name"), Type.bitstring("TypeError")],
        [Type.atom("value"), value],
      ]);

    const nativeValue = (type, value) =>
      Type.struct("Hologram.JS.NativeValue", [
        [Type.atom("type"), Type.atom(type)],
        [Type.atom("value"), value],
      ]);

    // The struct wrap() makes for the thrown value.
    const structFor = (thrown) =>
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      JsError.wrap(thrown).value;

    const assertCause = (error) => {
      assert.deepStrictEqual(Object.getOwnPropertyDescriptor(error, "cause"), {
        value: original,
        writable: true,
        enumerable: false,
        configurable: true,
      });

      assert.strictEqual(error.cause, original);

      const names = Object.getOwnPropertyNames(error);
      assert.deepStrictEqual(names.slice(-2), ["message", "cause"]);

      // ChromeDriver reads the message from this preview.
      assert.include(previewedProperties(error), "message");
    };

    afterEach(() => {
      HologramBoxedError.deferring = false;
      sinon.restore();
    });

    it("is the thrown JS error, defined after the message", () => {
      assertCause(new HologramBoxedError(structFor(original)));
    });

    it("is there when the message is read from an error with no report yet", () => {
      const error = JsError.wrap(original);

      assert.isFalse(Object.hasOwn(error, "cause"));
      assert.include(error.message, "offline");
      assertCause(error);
    });

    it("stays after the message when rederived", () => {
      const error = new HologramBoxedError(structFor(original));
      error.rederive();

      assertCause(error);
    });

    it("stays after the message when rederived with the flag on, then settled", () => {
      const error = new HologramBoxedError(structFor(original));

      HologramBoxedError.deferring = true;
      error.rederive();
      assert.isFalse(Object.hasOwn(error, "message"));

      HologramBoxedError.settle(error, false);

      assertCause(error);
    });

    it("follows the value when rederived", () => {
      const error = new HologramBoxedError(structFor(original));

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      error.value = Type.errorStruct("MyType", "my message");
      error.rederive();

      assert.isFalse(Object.hasOwn(error, "cause"));
    });

    it("is there when the error is in its raw form", () => {
      sinon.stub(Interpreter, "blameError").throws(new TypeError("my fault"));

      const error = new HologramBoxedError(structFor(original));

      assert.include(error.message, "message derivation failed: my fault");
      assertCause(error);
    });

    it("survives a reraise", () => {
      const reraise = () =>
        Erlang["raise/3"](
          Type.atom("error"),
          structFor(original),
          Type.list([
            Type.tuple([
              Type.alias("MyModule"),
              Type.atom("my_fun"),
              Type.integer(1),
              Type.list(),
            ]),
          ]),
        );

      let reraised;

      try {
        reraise();
      } catch (error) {
        reraised = error;
      }

      assert.include(reraised.message, "MyModule.my_fun/1");
      assertCause(reraised);
    });

    it("survives an update of the struct", () => {
      const struct = Erlang_Maps["put/3"](
        Type.atom("message"),
        Type.bitstring("my message"),
        structFor(original),
      );

      const error = new HologramBoxedError(struct);

      assert.include(error.message, "my message");
      assertCause(error);
    });

    it("is there for a thrown object that isn't an instance of Error", () => {
      class MyThrown {}
      const thrown = new MyThrown();

      const error = new HologramBoxedError(structFor(thrown));

      assert.strictEqual(error.cause, thrown);
    });

    describe("isn't there", () => {
      const ref = () => ERTS.registerNativeObject(original);

      const cases = [
        ["a thrown string", () => structFor("my text")],
        ["a thrown undefined", () => structFor(undefined)],
        ["a thrown plain object", () => structFor({a: 1})],
        ["a thrown function", () => structFor(() => 1)],
        ["another exception", () => Type.errorStruct("MyType", "my message")],
        [
          "another exception with a native value",
          () =>
            Type.struct("MyType", [
              [Type.atom("__exception__"), Type.boolean(true)],
              [Type.atom("message"), Type.bitstring("my message")],
              [Type.atom("value"), nativeValue("object", ref())],
            ]),
        ],
        ["a raw reason", () => Type.atom("badarg")],
        [
          "an object that isn't in the registry",
          () => jsErrorStruct(nativeValue("object", ERTS.uniqueReference())),
        ],
        [
          "a native value that holds no reference",
          () => jsErrorStruct(nativeValue("object", Type.nil())),
        ],
        [
          "a native value with no fields",
          () => jsErrorStruct(Type.struct("Hologram.JS.NativeValue", [])),
        ],
        [
          "a struct with no value field",
          () =>
            Type.struct("Hologram.JSError", [
              [Type.atom("__exception__"), Type.boolean(true)],
              [Type.atom("message"), Type.bitstring("my message")],
            ]),
        ],
      ];

      for (const [name, buildValue] of cases) {
        it(`for ${name}`, () => {
          const error = new HologramBoxedError(buildValue());

          assert.isTrue(Object.hasOwn(error, "message"));
          assert.isFalse("cause" in error);
        });
      }

      for (const kind of ["throw", "exit"]) {
        it(`for the ${kind} kind`, () => {
          const error = new HologramBoxedError(
            structFor(original),
            Type.atom(kind),
          );

          assert.isTrue(Object.hasOwn(error, "message"));
          assert.isFalse("cause" in error);
        });
      }
    });
  });

  describe("addNote()", () => {
    const struct = Type.errorStruct("MyType", "my message");

    it("adds the note to the text and to a report that is already built", () => {
      const error = new HologramBoxedError(struct);
      assert.isTrue(Object.hasOwn(error, "message"));

      error.addNote("My note.");

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(error.text, "my message\n\nMy note.");

      assert.deepStrictEqual(
        Object.getOwnPropertyDescriptor(error, "message"),
        {
          value:
            "\n\n** (MyType) my message\n\nMy note.\nJavaScript stacktrace:",
          writable: true,
          enumerable: false,
          configurable: true,
        },
      );
    });

    it("puts the note between the text and the stacktrace", () => {
      CallStack.push(myModuleFrame);

      const error = new HologramBoxedError(struct);
      error.addNote("My note.");

      assert.equal(
        error.message,
        "\n\n** (MyType) my message\n\nMy note.\n    lib/my_module.ex:11: MyModule.my_fun/1\n\nJavaScript stacktrace:",
      );
    });

    it("keeps the newline at the end of a text that has one", () => {
      const error = new HologramBoxedError(
        Type.errorStruct("MyType", "my message:\n\n    my arg\n"),
      );

      error.addNote("My note.");

      assert.equal(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        error.text,
        "my message:\n\n    my arg\n\nMy note.\n",
      );
    });

    it("keeps the notes added before", () => {
      const error = new HologramBoxedError(struct);
      error.addNote("My note 1.");
      error.addNote("My note 2.");

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(error.text, "my message\n\nMy note 1.\n\nMy note 2.");
    });

    it("doesn't change the value, the structs and the type", () => {
      const readParts = (error) =>
        ["value", "struct", "blamedStruct", "type"].map((name) => error[name]);

      const error = new HologramBoxedError(Type.atom("badarg"));
      const parts = readParts(error);

      error.addNote("My note.");

      assert.deepStrictEqual(readParts(error), parts);

      assert.equal(
        Interpreter.resolveErrorMessage(error.blamedStruct),
        "argument error",
      );
    });

    it("leaves the report of a deferred error to settle()", () => {
      HologramBoxedError.deferring = true;

      try {
        const error = new HologramBoxedError(struct);
        error.addNote("My note.");
        assert.isFalse(Object.hasOwn(error, "message"));

        HologramBoxedError.settle(error, false);
        assert.isTrue(Object.hasOwn(error, "message"));
        assert.include(error.message, "my message\n\nMy note.");
      } finally {
        HologramBoxedError.deferring = false;
      }
    });

    it("has settle() build a report that was already built again when the note is added while deferring", () => {
      const error = new HologramBoxedError(struct);
      HologramBoxedError.deferring = true;

      try {
        error.addNote("My note.");
        HologramBoxedError.settle(error, false);

        assert.include(error.message, "my message\n\nMy note.");
      } finally {
        HologramBoxedError.deferring = false;
      }
    });

    it("keeps the note when rederived", () => {
      const error = new HologramBoxedError(struct);
      error.addNote("My note.");
      error.rederive();

      assert.include(error.message, "my message\n\nMy note.");
    });

    it("leaves the message in the preview that the browser's debugger gives", () => {
      const error = new HologramBoxedError(struct);
      error.addNote("My note.");

      const names = previewedProperties(error);

      assert.isAtMost(names.length, 5);
      assert.include(names, "message");
    });
  });

  describe("deferring", () => {
    const badarg = Type.atom("badarg");
    const errorKind = Type.atom("error");
    const partNames = ["struct", "blamedStruct", "type", "text", "message"];
    const struct = Type.errorStruct("MyType", "my message");
    const throwKind = Type.atom("throw");

    const kinds = [
      ["error", badarg],
      ["throw", Type.integer(42)],
      ["exit", Type.integer(42)],
    ];

    const readParts = (error) => partNames.map((name) => error[name]);

    // Builds an error the way the runtime does: the raising frame is attached
    // after construction.
    const buildRederived = (value, kind) => {
      const error = new HologramBoxedError(value, kind);
      error.stacktrace = [{...myModuleFrame}];
      error.rederive();

      return error;
    };

    const spyOnDerivation = () => ({
      blameError: sinon.spy(Interpreter, "blameError"),
      boxFrame: sinon.spy(CallStack, "boxFrame"),
      formatBoxedError: sinon.spy(Interpreter, "formatBoxedError"),
      inspect: sinon.spy(Interpreter, "inspect"),
      normalizeError: sinon.spy(Interpreter, "normalizeError"),
    });

    const calledNames = (spies) =>
      Object.keys(spies).filter((name) => spies[name].called);

    beforeEach(() => {
      HologramBoxedError.deferring = true;
    });

    afterEach(() => {
      HologramBoxedError.deferring = false;
      sinon.restore();
    });

    for (const [kindName, value] of kinds) {
      describe(`${kindName} kind`, () => {
        const kind = Type.atom(kindName);

        it("works nothing out when constructed", () => {
          const spies = spyOnDerivation();
          CallStack.push(myModuleFrame);

          const error = new HologramBoxedError(value, kind);

          assert.deepStrictEqual(calledNames(spies), []);
          assert.isFalse(Object.hasOwn(error, "message"));
        });

        it("works nothing out when rederived", () => {
          const spies = spyOnDerivation();
          const error = buildRederived(value, kind);

          assert.deepStrictEqual(calledNames(spies), []);
          assert.isFalse(Object.hasOwn(error, "message"));
        });

        it("works nothing out again at a second read", () => {
          const error = buildRederived(value, kind);
          const parts = readParts(error);
          const spies = spyOnDerivation();

          assert.deepStrictEqual(readParts(error), parts);
          assert.deepStrictEqual(calledNames(spies), []);
        });

        it("gives the parts an error built at once has", () => {
          const deferred = buildRederived(value, kind);
          HologramBoxedError.deferring = false;
          const builtAtOnce = buildRederived(value, kind);

          assert.deepStrictEqual(readParts(deferred), readParts(builtAtOnce));
        });

        it("gives the same parts when they are read in the reverse order", () => {
          const expected = readParts(buildRederived(value, kind));
          const error = buildRederived(value, kind);

          const parts = partNames
            .toReversed()
            .map((name) => error[name])
            .reverse();

          assert.deepStrictEqual(parts, expected);
        });
      });
    }

    it("gives the parts an error that isn't rederived has when built at once", () => {
      CallStack.push(myModuleFrame);
      const deferred = new HologramBoxedError(badarg);
      HologramBoxedError.deferring = false;
      const builtAtOnce = new HologramBoxedError(badarg);

      assert.deepStrictEqual(readParts(deferred), readParts(builtAtOnce));
    });

    it("only normalizes the reason when the struct is read", () => {
      const error = buildRederived(struct, errorKind);
      const spies = spyOnDerivation();

      assert.deepStrictEqual(error.struct, struct);
      assert.deepStrictEqual(calledNames(spies), ["normalizeError"]);
    });

    it("derives from the frames as they are at the first read", () => {
      const error = buildRederived(badarg, errorKind);
      error.stacktrace[0] = {...myModuleFrame, line: 22};

      assert.include(error.message, "lib/my_module.ex:22: MyModule.my_fun/1");
    });

    it("has no enumerable own properties once it is read", () => {
      const error = buildRederived(badarg, errorKind);
      readParts(error);

      assert.deepStrictEqual(Object.keys(error), []);
    });

    it("stays on when a part is read", () => {
      const error = HologramBoxedError.underived(badarg);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(error.text, "argument error");
      assert.isTrue(HologramBoxedError.deferring);
    });

    it("drops the parts when rederived", () => {
      const error = new HologramBoxedError(Type.atom("undef"));
      const {message, struct: oldStruct} = error;

      error.stacktrace = [myModuleFrame];
      error.rederive();

      assert.notDeepEqual(error.struct, oldStruct);
      assert.notEqual(error.message, message);
      assert.include(error.message, "MyModule.my_fun/1");
    });

    it("keeps the parts when the stacktrace is written", () => {
      const error = new HologramBoxedError(Type.atom("undef"));
      const parts = readParts(error);

      error.stacktrace = [myModuleFrame];

      assert.deepStrictEqual(readParts(error), parts);
    });

    it("makes an assigned message a real own property", () => {
      const error = new HologramBoxedError(badarg);
      error.message = "my assigned message";

      assert.deepStrictEqual(
        Object.getOwnPropertyDescriptor(error, "message"),
        {
          value: "my assigned message",
          writable: true,
          enumerable: false,
          configurable: true,
        },
      );

      error.message = "my other message";
      assert.equal(error.message, "my other message");
    });

    describe("derivation that fails", () => {
      it("leaves an error raised by it in the raw form when read afterwards", () => {
        const stub = sinon.stub(Interpreter, "normalizeError").callsFake(() => {
          throw new HologramBoxedError(struct);
        });

        const raised = thrownBy(() => new HologramBoxedError(badarg).struct);
        stub.restore();
        const spies = spyOnDerivation();

        assert.deepStrictEqual(raised.struct, struct);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(raised.text, "my message");
        assert.isFalse(spies.normalizeError.called);
        assert.isFalse(spies.blameError.called);
      });

      it("gives the raw form, with what was raised named, at each read", () => {
        const stub = sinon.stub(Interpreter, "blameError").callsFake(() => {
          throw new HologramBoxedError(badarg);
        });

        const error = new HologramBoxedError(struct);

        for (let i = 0; i < 2; ++i) {
          assert.equal(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            error.text,
            "my message (message derivation failed: ** (error) :badarg)",
          );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.equal(error.type, "MyType");
        }

        assert.isTrue(stub.calledOnce);
      });

      it("gives the raw form after an exit signal ended the process in it", () => {
        const processExit = new ProcessExit(Type.atom("my_reason"));
        sinon.stub(Interpreter, "normalizeError").throws(processExit);

        const error = new HologramBoxedError(struct);

        assert.strictEqual(
          thrownBy(() => error.struct),
          processExit,
        );

        assert.deepStrictEqual(error.struct, struct);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(error.text, "my message");
      });

      for (const functionName of ["blameError", "resolveErrorMessage"]) {
        it(`keeps the struct when ${functionName} faults`, () => {
          sinon
            .stub(Interpreter, functionName)
            .throws(new TypeError("my fault"));

          const error = new HologramBoxedError(badarg);
          const {struct: readStruct} = error;

          assert.isTrue(Type.isStruct(readStruct));

          assert.equal(
            boxedErrorMessage(error),
            "(ArgumentError) argument error (message derivation failed: my fault)",
          );

          assert.strictEqual(error.struct, readStruct);
          assert.deepStrictEqual(error.blamedStruct, readStruct);
        });
      }

      it("derives the next error normally", () => {
        const stub = sinon
          .stub(Interpreter, "normalizeError")
          .throws(new TypeError("my fault"));

        assert.deepStrictEqual(
          new HologramBoxedError(badarg).struct,
          Type.errorStruct("ArgumentError", "argument error"),
        );

        stub.restore();

        assert.equal(
          boxedErrorMessage(new HologramBoxedError(struct)),
          "(MyType) my message",
        );
      });
    });

    describe("settle()", () => {
      it("builds the report of a boxed error when the flag was off", () => {
        const error = new HologramBoxedError(struct);

        assert.strictEqual(HologramBoxedError.settle(error, false), error);
        assert.isFalse(HologramBoxedError.deferring);

        assert.deepStrictEqual(
          Object.getOwnPropertyDescriptor(error, "message"),
          {
            value: "\n\n** (MyType) my message\nJavaScript stacktrace:",
            writable: true,
            enumerable: false,
            configurable: true,
          },
        );
      });

      // ChromeDriver reads the message from this preview, which holds only the first five properties and
      // counts private fields among them.
      it("leaves the message in the preview that the browser's debugger gives", () => {
        const error = new HologramBoxedError(struct);
        HologramBoxedError.settle(error, false);

        const names = previewedProperties(error);

        assert.isAtMost(names.length, 5);
        assert.include(names, "message");
      });

      it("doesn't build the report when the flag was on", () => {
        const error = new HologramBoxedError(struct);
        HologramBoxedError.deferring = false;

        assert.strictEqual(HologramBoxedError.settle(error, true), error);
        assert.isTrue(HologramBoxedError.deferring);
        assert.isFalse(Object.hasOwn(error, "message"));
      });

      it("keeps a message that is already set", () => {
        const error = new HologramBoxedError(Type.integer(42), throwKind);
        error.message = "my assigned message";

        HologramBoxedError.settle(error, false);

        assert.equal(error.message, "my assigned message");
      });

      it("returns any other thrown value as it is", () => {
        const {proxy, revoke} = Proxy.revocable({}, {});
        revoke();

        for (const value of [new TypeError("my fault"), null, "a", proxy]) {
          HologramBoxedError.deferring = true;

          assert.isTrue(HologramBoxedError.settle(value, false) === value);
          assert.isFalse(HologramBoxedError.deferring);
        }
      });

      it("returns the error when a derivation raises, with the flag put back", () => {
        sinon.stub(Interpreter, "blameError").callsFake(() => {
          throw new HologramBoxedError(badarg);
        });

        const error = new HologramBoxedError(struct);

        assert.strictEqual(HologramBoxedError.settle(error, false), error);
        assert.isTrue(Object.hasOwn(error, "message"));
        assert.isFalse(HologramBoxedError.deferring);
      });
    });

    describe("withoutDeferring()", () => {
      it("runs the function with the flag off and returns its result", () => {
        const result = HologramBoxedError.withoutDeferring(() => [
          HologramBoxedError.deferring,
          Object.hasOwn(new HologramBoxedError(struct), "message"),
        ]);

        assert.deepStrictEqual(result, [false, true]);
        assert.isTrue(HologramBoxedError.deferring);
      });

      it("puts the flag back after a throw", () => {
        const fault = new TypeError("my fault");

        const thrown = thrownBy(() =>
          HologramBoxedError.withoutDeferring(() => {
            throw fault;
          }),
        );

        assert.strictEqual(thrown, fault);
        assert.isTrue(HologramBoxedError.deferring);
      });

      it("builds the report of an error that leaves it when the flag was off", () => {
        HologramBoxedError.deferring = false;
        const error = HologramBoxedError.underived(struct);

        const thrown = thrownBy(() =>
          HologramBoxedError.withoutDeferring(() => {
            throw error;
          }),
        );

        assert.strictEqual(thrown, error);
        assert.isTrue(Object.hasOwn(error, "message"));
        assert.isFalse(HologramBoxedError.deferring);
      });

      it("leaves the report of an error to the catcher when the flag was on", () => {
        const error = HologramBoxedError.underived(struct);

        const thrown = thrownBy(() =>
          HologramBoxedError.withoutDeferring(() => {
            throw error;
          }),
        );

        assert.strictEqual(thrown, error);
        assert.isFalse(Object.hasOwn(error, "message"));
        assert.isTrue(HologramBoxedError.deferring);
      });

      it("leaves the flag off when it was off", () => {
        HologramBoxedError.deferring = false;
        HologramBoxedError.withoutDeferring(() => null);

        assert.isFalse(HologramBoxedError.deferring);
      });
    });

    describe("withReport()", () => {
      it("runs the function with the flag off and returns its result", () => {
        const result = HologramBoxedError.withReport(
          () => HologramBoxedError.deferring,
        );

        assert.isFalse(result);
        assert.isTrue(HologramBoxedError.deferring);
      });

      for (const deferring of [true, false]) {
        it(`builds the report of an error that leaves it when the flag was ${deferring ? "on" : "off"}`, () => {
          HologramBoxedError.deferring = deferring;
          const error = HologramBoxedError.underived(struct);

          const thrown = thrownBy(() =>
            HologramBoxedError.withReport(() => {
              throw error;
            }),
          );

          assert.strictEqual(thrown, error);
          assert.isTrue(Object.hasOwn(error, "message"));
          assert.equal(HologramBoxedError.deferring, deferring);
        });
      }

      it("copies the frames of the error's stacktrace", () => {
        const frame = {...myModuleFrame};
        const error = HologramBoxedError.underived(struct);
        error.stacktrace = [frame];

        thrownBy(() =>
          HologramBoxedError.withReport(() => {
            throw error;
          }),
        );

        frame.line = 99;

        assert.deepStrictEqual(error.stacktrace, [myModuleFrame]);
      });

      it("keeps a stacktrace that is boxed already", () => {
        const stacktrace = Type.list();
        const error = HologramBoxedError.underived(struct);
        error.stacktrace = stacktrace;

        thrownBy(() =>
          HologramBoxedError.withReport(() => {
            throw error;
          }),
        );

        assert.strictEqual(error.stacktrace, stacktrace);
      });

      it("throws any other value as it is", () => {
        const fault = new TypeError("my fault");

        const thrown = thrownBy(() =>
          HologramBoxedError.withReport(() => {
            throw fault;
          }),
        );

        assert.strictEqual(thrown, fault);
        assert.isTrue(HologramBoxedError.deferring);
      });
    });
  });
});
