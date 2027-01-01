"use strict";

import {
  assert,
  assertBoxedError,
  assertCallbackCantWaitError,
  buildFunctionClauseErrorMsg,
  clauseFunFixture,
  contextFixture,
  defineRuntimeGlobals,
  sinon,
  waitingFunFixture,
} from "../support/helpers.mjs";

import {UNICODE_LITERALS} from "../support/unicode_runs.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import * as Elixir_Macro from "../../../assets/js/elixir/macro.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Type from "../../../assets/js/type.mjs";
import WaitingCall from "../../../assets/js/erts/waiting_call.mjs";

defineRuntimeGlobals();

ERTS.unicodeLiterals = UNICODE_LITERALS;

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/macro_test.exs
// Always update both together.

describe("Elixir_Macro", () => {
  describe("inspect_atom/3", () => {
    const inspectAtom = Elixir_Macro["inspect_atom/3"];

    const assertFormats = (name, literal, key, remoteCall) => {
      const results = ["literal", "key", "remote_call"].map((format) =>
        inspectAtom(Type.atom(format), Type.atom(name), Type.list()),
      );

      assert.deepStrictEqual(
        results,
        [literal, key, remoteCall].map((text) => Type.bitstring(text)),
      );
    };

    const assertFunctionClauseError = (...args) =>
      assertBoxedError(
        () => inspectAtom(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Macro.inspect_atom/3", args),
      );

    it("an identifier", () => {
      assertFormats("foo?", ":foo?", "foo?:", "foo?");
    });

    it("an operator", () => {
      assertFormats("<>", ":<>", "<>:", "<>");
    });

    it("an operator that is a word", () => {
      assertFormats("and", ":and", "and:", "and");
    });

    it("an operator quoted outside a call", () => {
      assertFormats("::", ':"::"', '"::":', "::");
    });

    it("a special form", () => {
      assertFormats("%{}", ":%{}", "%{}:", '"%{}"');
    });

    it("an operator that can't be called", () => {
      assertFormats("..//", ":..//", "..//:", '"..//"');
    });

    it("an alias", () => {
      assertFormats(
        "Elixir.Foo.Bar",
        "Foo.Bar",
        '"Elixir.Foo.Bar":',
        '"Elixir.Foo.Bar"',
      );
    });

    it("Elixir", () => {
      assertFormats("Elixir", "Elixir", '"Elixir":', '"Elixir"');
    });

    it("Elixir.Elixir", () => {
      assertFormats(
        "Elixir.Elixir",
        "Elixir.Elixir",
        '"Elixir.Elixir":',
        '"Elixir.Elixir"',
      );
    });

    it("an alias nested in Elixir.Elixir", () => {
      assertFormats(
        "Elixir.Elixir.Foo",
        "Elixir.Elixir.Foo",
        '"Elixir.Elixir.Foo":',
        '"Elixir.Elixir.Foo"',
      );
    });

    it("a lowercase name after Elixir", () => {
      assertFormats(
        "Elixir.foo",
        ':"Elixir.foo"',
        '"Elixir.foo":',
        '"Elixir.foo"',
      );
    });

    it("a capitalized name", () => {
      assertFormats("Foo", ":Foo", "Foo:", '"Foo"');
    });

    it("an identifier with @", () => {
      assertFormats("foo@", ":foo@", "foo@:", '"foo@"');
    });

    it("a name with a space", () => {
      assertFormats("a b", ':"a b"', '"a b":', '"a b"');
    });

    it("a name with characters to escape", () => {
      assertFormats(
        'a"#{\n',
        ':"a\\"\\#{\\n"',
        '"a\\"\\#{\\n":',
        '"a\\"\\#{\\n"',
      );
    });

    it("an empty name", () => {
      assertFormats("", ':""', '"":', '""');
    });

    it("a non-ASCII identifier", () => {
      assertFormats("é", ":é", "é:", "é");
    });

    it("a name that changes under NFKC", () => {
      assertFormats("µ", ':"µ"', '"µ":', '"µ"');
    });

    it("nil", () => {
      assertFormats("nil", "nil", "nil:", "nil");
    });

    it("true", () => {
      assertFormats("true", "true", "true:", "true");
    });

    it("false", () => {
      assertFormats("false", "false", "false:", "false");
    });

    it("escapes with the function given in the escape option", () => {
      const escape = clauseFunFixture(
        2,
        [
          {
            params: (_context) => [
              Type.variablePattern("name"),
              Type.variablePattern("char"),
            ],
            guards: [],
            body: (context) =>
              Type.list([
                Type.bitstring("<"),
                context.vars.name,
                context.vars.char,
                Type.bitstring(">"),
              ]),
          },
        ],
        contextFixture(),
      );

      const opts = Type.keywordList([[Type.atom("escape"), escape]]);

      const results = [
        inspectAtom(Type.atom("literal"), Type.atom("a b"), opts),
        inspectAtom(Type.atom("key"), Type.atom("a b"), opts),
        inspectAtom(Type.atom("remote_call"), Type.atom("a b"), opts),
        // Not called for a name with nothing to escape
        inspectAtom(Type.atom("key"), Type.alias("Foo"), opts),
      ];

      assert.deepStrictEqual(
        results.map((result) => Bitstring.toText(result)),
        [':"<a b">"', '"<a b">":', '"<a b">"', '"Elixir.Foo":'],
      );
    });

    it("escapes as by default when the escape option is nil", () => {
      const opts = Type.keywordList([[Type.atom("escape"), Type.nil()]]);
      const result = inspectAtom(Type.atom("key"), Type.atom("a\nb"), opts);

      assert.deepStrictEqual(result, Type.bitstring('"a\\nb":'));
    });

    // Client-only: on the BEAM an escape function can wait in any call.
    it("raises for an escape function that waits, when it can't wait for it", () => {
      const opts = Type.keywordList([
        [Type.atom("escape"), waitingFunFixture(["name", "char"])],
      ]);

      assertCallbackCantWaitError(
        () => inspectAtom(Type.atom("key"), Type.atom("a b"), opts),
        "Macro.inspect_atom/3",
      );
    });

    // Client-only: only the scheduler gives canWait.
    describe("with canWait", () => {
      const escape = Type.atom("my_escape");
      const opts = Type.keywordList([[Type.atom("escape"), escape]]);

      it("returns the call of the escape function, and quotes its result", () => {
        const result = inspectAtom(
          Type.atom("key"),
          Type.atom("a b"),
          opts,
          true,
        );

        assert.instanceOf(result, WaitingCall);
        assert.isNull(result.recover);

        const callFun = sinon.stub().returns("my block");

        assert.equal(result.enter({callFun}), "my block");

        sinon.assert.calledOnceWithExactly(callFun, escape, [
          Type.bitstring("a b"),
          Type.integer(34),
        ]);

        assert.deepStrictEqual(
          result.finish(Type.bitstring("A")),
          Type.bitstring('"A":'),
        );
      });

      it("returns the text at once when there is no escape function to call", () => {
        const inspectKey = (name, keyOpts) =>
          inspectAtom(Type.atom("key"), Type.atom(name), keyOpts, true);

        assert.deepStrictEqual(inspectKey("a", opts), Type.bitstring("a:"));

        assert.deepStrictEqual(
          inspectKey("a b", Type.list()),
          Type.bitstring('"a b":'),
        );
      });
    });

    it("raises FunctionClauseError if the format isn't one of the three", () => {
      assertFunctionClauseError(Type.atom("abc"), Type.atom("a"), Type.list());
    });

    it("raises FunctionClauseError if the format isn't an atom", () => {
      assertFunctionClauseError(
        Type.bitstring("key"),
        Type.atom("a"),
        Type.list(),
      );
    });

    it("raises FunctionClauseError if the second argument isn't an atom", () => {
      assertFunctionClauseError(
        Type.atom("literal"),
        Type.bitstring("a"),
        Type.list(),
      );
    });
  });
});
