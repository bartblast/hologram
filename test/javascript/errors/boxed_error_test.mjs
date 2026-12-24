"use strict";

import {
  assert,
  boxedErrorMessage,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import CallStack from "../../../assets/js/erts/call_stack.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const myModuleFrame = {
  module: "MyModule",
  function: "my_fun",
  arityOrArgs: 1,
  file: "lib/my_module.ex",
  line: 11,
  errorInfo: null,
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
    it("defines the internal carriers as non-enumerable", () => {
      const struct = Type.errorStruct("MyType", "my message");
      const error = new HologramBoxedError(struct);

      const carriers = [
        "blamedStruct",
        "kind",
        "stacktrace",
        "struct",
        "text",
        "type",
        "value",
      ];

      for (const carrier of carriers) {
        assert.equal(
          Object.getOwnPropertyDescriptor(error, carrier).enumerable,
          false,
          `${carrier} must be non-enumerable`,
        );
      }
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
    const stacktrace = Type.list([CallStack.boxFrame(myModuleFrame)]);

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
          error.rederive(stacktrace);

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

    // Mirrors a derivation that raises - a port missing from the bundle, a formatter failing on
    // the term it is given - by raising a boxed error out of the first thing derivation calls.
    const deriveByRaising = (reason) => {
      normalizeErrorStub = sinon
        .stub(Interpreter, "normalizeError")
        .callsFake(() => {
          throw new HologramBoxedError(reason);
        });
    };

    afterEach(() => {
      normalizeErrorStub?.restore();
      normalizeErrorStub = null;
    });

    it("carries the raised error out instead of exhausting the stack", () => {
      const reason = Type.errorStruct("MyRaisedType", "my raised message");
      deriveByRaising(reason);

      let caught;

      try {
        new HologramBoxedError(Type.errorStruct("MyType", "my message"));
      } catch (error) {
        caught = error;
      }

      assert.instanceOf(caught, HologramBoxedError);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, reason);
    });

    it("leaves the raised error in the raw form it arrived in", () => {
      const reason = Type.errorStruct("MyRaisedType", "my raised message");
      deriveByRaising(reason);

      let caught;

      try {
        new HologramBoxedError(Type.errorStruct("MyType", "my message"));
      } catch (error) {
        caught = error;
      }

      assert.deepStrictEqual(caught.struct, reason);
      assert.deepStrictEqual(caught.blamedStruct, reason);

      assert.equal(
        boxedErrorMessage(caught),
        '(MyRaisedType) %{__struct__: MyRaisedType, __exception__: true, message: "my raised message"}',
      );
    });

    it("names no struct for a bare reason raised while deriving", () => {
      deriveByRaising(Type.atom("badarg"));

      let caught;

      try {
        new HologramBoxedError(Type.errorStruct("MyType", "my message"));
      } catch (error) {
        caught = error;
      }

      assert.isNull(caught.struct);
      assert.isNull(caught.blamedStruct);
      assert.equal(boxedErrorMessage(caught), "(error) :badarg");
    });

    it("carries the raw form parts of a bare reason raised while deriving", () => {
      deriveByRaising(Type.atom("badarg"));

      let caught;

      try {
        new HologramBoxedError(Type.errorStruct("MyType", "my message"));
      } catch (error) {
        caught = error;
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(caught.type, "error");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(caught.text, ":badarg");
    });

    // These reasons were raised as structs before, which rescue caught even while a message was
    // being derived, as Exception.message/1 does around a message/1 that raises.
    describe("raw reason rescued while deriving", () => {
      const fun = Type.anonymousFunction(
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
          raise: () => Interpreter.raiseBadMapError(Type.integer(1)),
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
          const structModule = Type.mapGet(struct, Type.atom("__struct__"));
          let rescued = null;

          normalizeErrorStub = sinon
            .stub(Interpreter, "normalizeError")
            .callsFake((reason) => {
              Interpreter.try(
                () => raise(),
                [
                  {
                    variable: Type.variablePattern("e"),
                    modules: [structModule],
                    body: (context) => {
                      rescued = context.vars.e;
                      return Type.nil();
                    },
                  },
                ],
                [],
                [],
                null,
                Interpreter.buildContext(),
              );

              return reason;
            });

          const error = new HologramBoxedError(outerStruct);

          assert.deepStrictEqual(rescued, struct);
          assert.deepStrictEqual(error.struct, outerStruct);
          assert.equal(boxedErrorMessage(error), "(MyType) my message");
        });
      }
    });

    it("derives the next error normally once the raise has unwound", () => {
      deriveByRaising(Type.atom("badarg"));

      try {
        new HologramBoxedError(Type.errorStruct("MyType", "my message"));
      } catch {
        // The raise is the point - what matters is the state it leaves behind.
      }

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
        '(MyType) %{__struct__: MyType, __exception__: true, message: "my message"} ' +
          "(message derivation failed: my fault)",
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
        '%{__struct__: MyType, __exception__: true, message: "my message"} ' +
          "(message derivation failed: my fault)",
      );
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

  describe("underived()", () => {
    afterEach(() => {
      delete globalThis.Elixir_MyCountedType;
    });

    it("leaves out what is derived for the error kind", () => {
      const value = Type.errorStruct("MyType", "my message");

      CallStack.push(myModuleFrame);
      const error = HologramBoxedError.underived(value);
      CallStack.pop();

      assert.instanceOf(error, HologramBoxedError);
      assert.deepStrictEqual(error.kind, Type.atom("error"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(error.value, value);
      assert.deepStrictEqual(error.stacktrace, [myModuleFrame]);

      assert.isNull(error.struct);
      assert.isNull(error.blamedStruct);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.isNull(error.type);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.isNull(error.text);
      assert.equal(error.message, "");
    });

    it("equals a constructed error once both derive with the same stacktrace", () => {
      const reason = Type.atom("undef");

      const [underived, constructed] = [
        HologramBoxedError.underived(reason),
        new HologramBoxedError(reason),
      ].map((error) => {
        error.stacktrace = [myModuleFrame];
        error.rederive(Interpreter.boxStacktrace(error));

        return Object.fromEntries(
          Object.getOwnPropertyNames(error)
            .filter((name) => name !== "stack")
            .map((name) => [name, error[name]]),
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
      error.rederive(Interpreter.boxStacktrace(error));

      assert.equal(
        error.message,
        "\n\n** (throw) 42\n" +
          "    lib/my_module.ex:11: MyModule.my_fun/1\n" +
          "\nJavaScript stacktrace:",
      );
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
});
