import {
  assert,
  assertBoxedError,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import CallStack from "../../../assets/js/erts/call_stack.mjs";
import * as Elixir_String from "../../../assets/js/elixir/string.mjs";
import Erlang_Binary from "../../../assets/js/erlang/binary.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/string_test.exs
// Always update both together.

describe("Elixir_String", () => {
  describe("contains?/2", () => {
    const contains = Elixir_String["contains?/2"];

    describe("with a single pattern", () => {
      it("returns true when pattern is found", () => {
        const subject = Type.bitstring("hello world");
        const pattern = Type.bitstring("world");

        const result = contains(subject, pattern);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      it("returns false when pattern is not found", () => {
        const subject = Type.bitstring("hello world");
        const pattern = Type.bitstring("xyz");

        const result = contains(subject, pattern);
        const expected = Type.boolean(false);

        assert.deepStrictEqual(result, expected);
      });

      it("returns true when subject is non-empty and pattern is empty", () => {
        const subject = Type.bitstring("hello");
        const pattern = Type.bitstring("");

        const result = contains(subject, pattern);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      it("returns true when subject is empty and pattern is empty", () => {
        const subject = Type.bitstring("");
        const pattern = Type.bitstring("");

        const result = contains(subject, pattern);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      it("returns false when subject is empty and pattern is non-empty", () => {
        const subject = Type.bitstring("");
        const pattern = Type.bitstring("test");

        const result = contains(subject, pattern);
        const expected = Type.boolean(false);

        assert.deepStrictEqual(result, expected);
      });

      it("works with Unicode text", () => {
        const subject = Type.bitstring("全息图测试");
        const pattern = Type.bitstring("息图");

        const result = contains(subject, pattern);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      it("is case sensitive", () => {
        const subject = Type.bitstring("Hello World");
        const pattern = Type.bitstring("hello");

        const result = contains(subject, pattern);
        const expected = Type.boolean(false);

        assert.deepStrictEqual(result, expected);
      });

      it("invalid bytes subject, never read as text", () => {
        const subject = Bitstring.fromBytes([255, 254]);
        const pattern = Type.bitstring("a");

        const result = contains(subject, pattern);
        const expected = Type.boolean(false);

        assert.deepStrictEqual(result, expected);
      });

      it("invalid bytes subject, already read as text", () => {
        const subject = Bitstring.fromBytes([255, 254]);
        Bitstring.toText(subject);

        const pattern = Type.bitstring("a");

        const result = contains(subject, pattern);
        const expected = Type.boolean(false);

        assert.deepStrictEqual(result, expected);
      });

      it("text pattern found in a subject with an invalid byte", () => {
        const subject = Bitstring.fromBytes([97, 255, 98]);
        const pattern = Type.bitstring("b");

        const result = contains(subject, pattern);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      it("invalid byte pattern found in a subject with an invalid byte", () => {
        const subject = Bitstring.fromBytes([97, 255, 98]);
        const pattern = Bitstring.fromBytes([255]);

        const result = contains(subject, pattern);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      it("invalid byte pattern not found in a text subject", () => {
        const subject = Type.bitstring("false");
        const pattern = Bitstring.fromBytes([255]);

        const result = contains(subject, pattern);
        const expected = Type.boolean(false);

        assert.deepStrictEqual(result, expected);
      });

      it("empty pattern in an invalid bytes subject", () => {
        const subject = Bitstring.fromBytes([255, 254]);
        const pattern = Type.bitstring("");

        const result = contains(subject, pattern);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      // Client-only, Elixir can't build a string holding a lone surrogate
      describe("lone surrogates", () => {
        it("doesn't find half of a surrogate pair in the whole pair", () => {
          const result = contains(
            Type.bitstring("😀"),
            Type.bitstring("\uD83D"),
          );

          assert.deepStrictEqual(result, Type.boolean(false));
        });

        it("finds U+FFFD in half of a surrogate pair", () => {
          const result = contains(
            Type.bitstring("\uD83D"),
            Type.bitstring("\uFFFD"),
          );

          assert.deepStrictEqual(result, Type.boolean(true));
        });
      });
    });

    describe("with multiple patterns", () => {
      it("returns true when first pattern is found", () => {
        const subject = Type.bitstring("hello world");

        const patterns = Type.list([
          Type.bitstring("world"),
          Type.bitstring("xyz"),
          Type.bitstring("abc"),
        ]);

        const result = contains(subject, patterns);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      it("returns true when non-first pattern is found", () => {
        const subject = Type.bitstring("hello world");

        const patterns = Type.list([
          Type.bitstring("xyz"),
          Type.bitstring("world"),
          Type.bitstring("abc"),
        ]);

        const result = contains(subject, patterns);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      it("returns true when multiple patterns are found", () => {
        const subject = Type.bitstring("hello world");

        const patterns = Type.list([
          Type.bitstring("hello"),
          Type.bitstring("world"),
        ]);

        const result = contains(subject, patterns);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      it("returns false when no patterns are found", () => {
        const subject = Type.bitstring("hello world");

        const patterns = Type.list([
          Type.bitstring("xyz"),
          Type.bitstring("abc"),
          Type.bitstring("def"),
        ]);

        const result = contains(subject, patterns);
        const expected = Type.boolean(false);

        assert.deepStrictEqual(result, expected);
      });

      it("returns false when pattern list is empty", () => {
        const subject = Type.bitstring("hello world");
        const patterns = Type.list([]);

        const result = contains(subject, patterns);
        const expected = Type.boolean(false);

        assert.deepStrictEqual(result, expected);
      });

      it("works with Unicode patterns", () => {
        const subject = Type.bitstring("全息图测试");

        const patterns = Type.list([
          Type.bitstring("ąćł"),
          Type.bitstring("测试"),
        ]);

        const result = contains(subject, patterns);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      it("invalid byte pattern found in a subject with an invalid byte", () => {
        const subject = Bitstring.fromBytes([97, 255]);

        const patterns = Type.list([
          Type.bitstring("x"),
          Bitstring.fromBytes([255]),
        ]);

        const result = contains(subject, patterns);
        const expected = Type.boolean(true);

        assert.deepStrictEqual(result, expected);
      });

      it("invalid byte pattern not found in a text subject", () => {
        const subject = Type.bitstring("false");

        const patterns = Type.list([
          Type.bitstring("x"),
          Bitstring.fromBytes([255]),
        ]);

        const result = contains(subject, patterns);
        const expected = Type.boolean(false);

        assert.deepStrictEqual(result, expected);
      });

      it("doesn't check the patterns after an empty one", () => {
        const patterns = Type.list([Type.bitstring(""), Type.atom("a")]);

        const result = contains(Type.bitstring("abc"), patterns);

        assert.deepStrictEqual(result, Type.boolean(true));
      });

      it("skips a pattern longer than the subject", () => {
        const patterns = Type.list([
          Type.bitstring("abcd"),
          Type.bitstring("b"),
        ]);

        const result = contains(Type.bitstring("abc"), patterns);

        assert.deepStrictEqual(result, Type.boolean(true));
      });

      it("skips a non-binary bitstring longer than the subject", () => {
        const patterns = Type.list([
          Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0, 1]),
          Type.bitstring("a"),
        ]);

        const result = contains(Type.bitstring("a"), patterns);

        assert.deepStrictEqual(result, Type.boolean(true));
      });

      it("returns false when every pattern is longer than the subject", () => {
        const patterns = Type.list([
          Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0, 1]),
          Type.bitstring("ab"),
        ]);

        const result = contains(Type.bitstring("a"), patterns);

        assert.deepStrictEqual(result, Type.boolean(false));
      });
    });

    describe("with a compiled pattern", () => {
      const compile = Erlang_Binary["compile_pattern/1"];

      it("returns true when a pattern of one string is found", () => {
        const pattern = compile(Type.bitstring("world"));
        const result = contains(Type.bitstring("hello world"), pattern);

        assert.deepStrictEqual(result, Type.boolean(true));
      });

      it("returns false when a pattern of one string is not found", () => {
        const pattern = compile(Type.bitstring("xyz"));
        const result = contains(Type.bitstring("hello world"), pattern);

        assert.deepStrictEqual(result, Type.boolean(false));
      });

      it("returns true when a pattern of several strings is found", () => {
        const pattern = compile(
          Type.list([Type.bitstring("xyz"), Type.bitstring("world")]),
        );

        const result = contains(Type.bitstring("hello world"), pattern);

        assert.deepStrictEqual(result, Type.boolean(true));
      });

      it("returns false when a pattern of several strings is not found", () => {
        const pattern = compile(
          Type.list([Type.bitstring("xyz"), Type.bitstring("abc")]),
        );

        const result = contains(Type.bitstring("hello world"), pattern);

        assert.deepStrictEqual(result, Type.boolean(false));
      });
    });

    describe("error cases", () => {
      // The attempted function clauses come from the clause heads the runtime script
      // registers at bundle load, which unit tests don't run, so this twin asserts
      // the message without them.
      it("raises FunctionClauseError when subject is not a bitstring", () => {
        const subject = Type.atom("hello");
        const pattern = Type.bitstring("test");

        assertBoxedError(
          () => contains(subject, pattern),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("String.contains?/2", [subject, pattern]),
        );
      });

      // The attempted function clauses come from the clause heads the runtime script
      // registers at bundle load, which unit tests don't run, so this twin asserts
      // the message without them.
      it("raises FunctionClauseError when subject is a non-binary bitstring", () => {
        const subject = Type.bitstring([1, 0, 1, 0]);
        const pattern = Type.bitstring("test");

        assertBoxedError(
          () => contains(subject, pattern),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("String.contains?/2", [subject, pattern]),
        );
      });

      it("raises ArgumentError when pattern is invalid type", () => {
        const subject = Type.bitstring("hello world");
        const pattern = Type.integer(123);

        assertBoxedError(
          () => contains(subject, pattern),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is a non-binary bitstring", () => {
        const subject = Type.bitstring("hello world");
        const pattern = Type.bitstring([1, 0, 1, 0]);

        assertBoxedError(
          () => contains(subject, pattern),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern list contains non-bitstring pattern", () => {
        const subject = Type.bitstring("hello world");

        const patterns = Type.list([
          Type.bitstring("hello"),
          Type.atom("world"),
        ]);

        assertBoxedError(
          () => contains(subject, patterns),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a bitstring"),
        );
      });

      it("raises ArgumentError when pattern list contains non-binary bitstring pattern", () => {
        const subject = Type.bitstring("hello world");

        const patterns = Type.list([
          Type.bitstring("hello"),
          Type.bitstring([1, 0, 1, 0]),
        ]);

        assertBoxedError(
          () => contains(subject, patterns),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      // The attempted function clauses come from the clause heads the runtime script
      // registers at bundle load, which unit tests don't run, so this twin asserts
      // the message without them.
      it("raises FunctionClauseError when pattern list is improper", () => {
        const subject = Type.bitstring("abc");

        const patterns = Type.improperList([
          Type.bitstring("a"),
          Type.bitstring("b"),
        ]);

        assertBoxedError(
          () => contains(subject, patterns),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("String.list_contains?/4", [
            subject,
            Type.integer(3),
            Type.bitstring("b"),
            Type.list([Type.bitstring("a")]),
          ]),
        );
      });

      it("raises FunctionClauseError when the tail of the pattern list is not a bitstring", () => {
        const subject = Type.bitstring("abc");

        const patterns = Type.improperList([
          Type.bitstring("x"),
          Type.bitstring("longer"),
          Type.bitstring("y"),
          Type.atom("b"),
        ]);

        assertBoxedError(
          () => contains(subject, patterns),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("String.list_contains?/4", [
            subject,
            Type.integer(3),
            Type.atom("b"),
            Type.list([Type.bitstring("y"), Type.bitstring("x")]),
          ]),
        );
      });
    });

    it("error frame carries args", () => {
      let caught;

      try {
        Elixir_String["contains?/2"](Type.atom("abc"), Type.bitstring("a"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "String",
          function: "contains?",
          arityOrArgs: Type.list([Type.atom("abc"), Type.bitstring("a")]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("error frame carries args and error_info for a non-bitstring pattern element", () => {
      let caught;

      try {
        Elixir_String["contains?/2"](
          Type.bitstring("abc"),
          Type.list([Type.integer(1)]),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erlang",
          function: "byte_size",
          arityOrArgs: Type.list([Type.integer(1)]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    });

    it("error frame carries the patterns that fit in the subject, reversed, for an invalid pattern element", () => {
      const invalidPattern = Type.bitstring([0, 0, 1]);
      let caught;

      try {
        Elixir_String["contains?/2"](
          Type.bitstring("abc"),
          Type.list([
            Type.bitstring("longer"),
            Type.bitstring("a"),
            invalidPattern,
            Type.bitstring("yy"),
          ]),
        );
      } catch (e) {
        caught = e;
      }

      const [frame] = caught.stacktrace;

      const expectedArgs = Type.list([
        Type.bitstring("abc"),
        Type.list([Type.bitstring("yy"), invalidPattern, Type.bitstring("a")]),
      ]);

      assert.equal(caught.stacktrace.length, 1);
      assert.equal(frame.module, "binary");
      assert.equal(frame.function, "match");

      // The port has read the bytes of the strings, so they aren't deeply equal to new ones.
      assert.isTrue(
        Interpreter.isStrictlyEqual(frame.arityOrArgs, expectedArgs),
      );

      assert.deepStrictEqual(
        frame.errorInfo,
        Type.map([[Type.atom("module"), Type.atom("erl_stdlib_errors")]]),
      );
    });

    it("error frame carries args and error_info for an invalid pattern type", () => {
      let caught;

      try {
        Elixir_String["contains?/2"](Type.bitstring("abc"), Type.integer(1));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "binary",
          function: "match",
          arityOrArgs: Type.list([Type.bitstring("abc"), Type.integer(1)]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });

    describe("error has the frames of the functions that led to it", () => {
      // Runs contains?/2 as a call from my_fun/0 and returns the error's frames, without their
      // args and locations.
      const stacktraceFrames = (patterns) => {
        const frame = {file: null, line: null, errorInfo: null};

        CallStack.reset();
        CallStack.push({
          ...frame,
          module: "MyModule",
          function: "my_fun",
          arityOrArgs: 0,
        });

        CallStack.push({
          ...frame,
          module: "String",
          function: "contains?",
          arityOrArgs: 2,
        });

        try {
          contains(Type.bitstring("abc"), patterns);
        } catch (error) {
          return error.stacktrace.map(({module, function: name}) => [
            module,
            name,
          ]);
        } finally {
          CallStack.reset();
        }

        throw new Error("expected contains?/2 to raise");
      };

      it("invalid pattern", () => {
        assert.deepStrictEqual(stacktraceFrames(Type.integer(1)), [
          ["binary", "match"],
          ["String", "contains?"],
          ["MyModule", "my_fun"],
        ]);
      });

      it("non-bitstring pattern element", () => {
        const patterns = Type.list([Type.bitstring("a"), Type.atom("b")]);

        assert.deepStrictEqual(stacktraceFrames(patterns), [
          ["erlang", "byte_size"],
          ["String", "list_contains?"],
          ["MyModule", "my_fun"],
        ]);
      });

      it("non-binary bitstring pattern element", () => {
        const patterns = Type.list([
          Type.bitstring("a"),
          Type.bitstring([0, 0, 1]),
        ]);

        assert.deepStrictEqual(stacktraceFrames(patterns), [
          ["binary", "match"],
          ["String", "list_contains?"],
          ["MyModule", "my_fun"],
        ]);
      });

      it("improper pattern list", () => {
        const patterns = Type.improperList([
          Type.bitstring("a"),
          Type.atom("b"),
        ]);

        assert.deepStrictEqual(stacktraceFrames(patterns), [
          ["String", "list_contains?"],
          ["MyModule", "my_fun"],
        ]);
      });
    });
  });

  describe("replace/3", () => {
    const replace = Elixir_String["replace/3"];

    const subject = Type.bitstring("abcabc");
    const pattern = Type.bitstring("ab");
    const replacement = Type.bitstring("xy");

    it("ASCII text", () => {
      const result = replace(subject, pattern, replacement);
      const expected = Type.bitstring("xycxyc");

      assert.deepStrictEqual(result, expected);
    });

    it("Unicode text", () => {
      const subject = Type.bitstring("全息图全息图");
      const pattern = Type.bitstring("全息");

      const result = replace(subject, pattern, replacement);
      const expected = Type.bitstring("xy图xy图");

      assert.deepStrictEqual(result, expected);
    });

    it("grapheme 'é' which is made of the characters 'e' and the acute accent (replacing across grapheme boundaries)", () => {
      // String.normalize("é", :nfd)
      const subject = Type.bitstring("é");

      const pattern = Type.bitstring("e");
      const replacement = Type.bitstring("o");

      const result = replace(subject, pattern, replacement);
      const expected = Type.bitstring("ó");

      assert.deepStrictEqual(result, expected);
    });

    it("grapheme 'é' which is represented by the single character 'e with acute' accent (no replacing at all)", () => {
      // String.normalize("é", :nfc)
      const subject = Type.bitstring("é");

      const pattern = Type.bitstring("e");
      const replacement = Type.bitstring("o");

      const result = replace(subject, pattern, replacement);
      const expected = Type.bitstring("é");

      assert.deepStrictEqual(result, expected);
    });

    it("replacement with $& is inserted literally", () => {
      const subject = Type.bitstring("aXb");
      const pattern = Type.bitstring("X");
      const replacement = Type.bitstring("$&");

      const result = replace(subject, pattern, replacement);
      const expected = Type.bitstring("a$&b");

      assert.deepStrictEqual(result, expected);
    });

    it("replacement with $$ is inserted literally", () => {
      const subject = Type.bitstring("aXb");
      const pattern = Type.bitstring("X");
      const replacement = Type.bitstring("$$");

      const result = replace(subject, pattern, replacement);
      const expected = Type.bitstring("a$$b");

      assert.deepStrictEqual(result, expected);
    });

    const assertReplace = (
      subject,
      pattern,
      replacement,
      expectedBytes,
      readAsText = false,
    ) => {
      if (readAsText) {
        Bitstring.toText(subject);
      }

      const result = replace(subject, pattern, replacement);
      assert.deepStrictEqual(
        Bitstring.toBytes(result),
        new Uint8Array(expectedBytes),
      );
    };

    it("invalid bytes subject without a match, never read as text", () => {
      assertReplace(
        Bitstring.fromBytes([255, 254]),
        Type.bitstring("a"),
        Type.bitstring("b"),
        [255, 254],
      );
    });

    it("invalid bytes subject without a match, already read as text", () => {
      assertReplace(
        Bitstring.fromBytes([255, 254]),
        Type.bitstring("a"),
        Type.bitstring("b"),
        [255, 254],
        true,
      );
    });

    it("text pattern in a subject with an invalid byte", () => {
      // "ab" <> <<255>> <> "b"
      assertReplace(
        Bitstring.fromBytes([97, 98, 255, 98]),
        Type.bitstring("b"),
        Type.bitstring("x"),
        [97, 120, 255, 120],
      );
    });

    it("invalid byte pattern in a subject with an invalid byte", () => {
      // " AbÉ" <> <<255>> <> "Cd "
      assertReplace(
        Bitstring.fromBytes([32, 65, 98, 0xc3, 0x89, 255, 67, 100, 32]),
        Bitstring.fromBytes([255]),
        Type.bitstring("x"),
        [32, 65, 98, 0xc3, 0x89, 120, 67, 100, 32],
      );
    });

    it("invalid byte pattern in a text subject", () => {
      // "false"
      assertReplace(
        Type.bitstring("false"),
        Bitstring.fromBytes([255]),
        Type.bitstring("x"),
        [102, 97, 108, 115, 101],
      );
    });

    it("invalid byte replacement", () => {
      assertReplace(
        Type.bitstring("aXb"),
        Type.bitstring("X"),
        Bitstring.fromBytes([255]),
        [97, 255, 98],
      );
    });

    // The attempted function clauses come from the clause heads the runtime script
    // registers at bundle load, which unit tests don't run, so this twin asserts
    // the message without them.
    it("non-binary subject arg", () => {
      const subject = Type.atom("abc");

      assertBoxedError(
        () => replace(subject, pattern, replacement),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("String.replace/4", [
          subject,
          pattern,
          replacement,
          Type.list(),
        ]),
      );
    });

    // Client-only, Elixir can't build a string holding a lone surrogate
    describe("lone surrogates", () => {
      it("doesn't replace half of a surrogate pair in the whole pair", () => {
        const result = replace(
          Type.bitstring("😀"),
          Type.bitstring("\uD83D"),
          Type.bitstring("x"),
        );

        assert.deepStrictEqual(result, Type.bitstring("😀"));
      });

      it("doesn't join the replacement with the text next to it", () => {
        const result = replace(
          Type.bitstring("x\uDE00"),
          Type.bitstring("x"),
          Type.bitstring("\uD83D"),
        );

        assert.deepStrictEqual(result, Type.bitstring("\uFFFD\uFFFD"));
      });
    });

    // Client-only, on the server String.replace/3 always calls String.replace/4. The unit tests load
    // no compiled code, so what the compiled String.replace/4 returns and raises is covered by the
    // differential test of String.
    describe("hand-over to the compiled String.replace/4", () => {
      const returned = Type.bitstring("returned");
      let compiledReplace, originalGlobal;

      beforeEach(() => {
        originalGlobal = globalThis.Elixir_String;
        compiledReplace = sinon.stub().returns(returned);
        globalThis.Elixir_String = {"replace/4": compiledReplace};
      });

      afterEach(() => {
        CallStack.reset();

        if (originalGlobal === undefined) {
          delete globalThis.Elixir_String;
        } else {
          globalThis.Elixir_String = originalGlobal;
        }
      });

      const assertHandedOver = (pattern, replacement) => {
        assert.equal(replace(subject, pattern, replacement), returned);

        sinon.assert.calledOnceWithExactly(
          compiledReplace,
          subject,
          pattern,
          replacement,
          Type.list(),
        );
      };

      it("empty pattern", () => {
        assertHandedOver(Type.bitstring(""), replacement);
      });

      it("list pattern", () => {
        assertHandedOver(Type.list([pattern]), replacement);
      });

      it("compiled pattern", () => {
        assertHandedOver(
          Erlang_Binary["compile_pattern/1"](pattern),
          replacement,
        );
      });

      it("struct pattern", () => {
        assertHandedOver(Type.struct("Regex", []), replacement);
      });

      it("invalid pattern", () => {
        assertHandedOver(Type.atom("ab"), replacement);
      });

      it("non-binary bitstring pattern", () => {
        assertHandedOver(Type.bitstring([1, 0, 1]), replacement);
      });

      it("function replacement", () => {
        assertHandedOver(
          pattern,
          Type.compiledFunction(
            Type.atom("my_module"),
            "-my_fun/0-fun-0-",
            1,
            0,
            0,
            [],
            (match) => match,
          ),
        );
      });

      it("invalid replacement", () => {
        assertHandedOver(pattern, Type.atom("xy"));
      });

      it("non-binary bitstring replacement", () => {
        assertHandedOver(pattern, Type.bitstring([1, 0, 1]));
      });

      it("hides the frame of String.replace/3", () => {
        CallStack.reset();

        CallStack.push({
          module: "String",
          function: "replace",
          arityOrArgs: 3,
          file: null,
          line: null,
          errorInfo: null,
        });

        replace(subject, Type.list([pattern]), replacement);

        assert.isTrue(CallStack.peek().hidden);
      });

      it("isn't made for a non-empty binary pattern and a binary replacement", () => {
        replace(subject, pattern, replacement);
        replace(Bitstring.fromBytes([255]), pattern, replacement);

        sinon.assert.notCalled(compiledReplace);
      });

      it("isn't made for a non-binary subject", () => {
        const subject = Type.atom("abc");
        const patterns = Type.list([pattern]);

        assertBoxedError(
          () => replace(subject, patterns, replacement),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("String.replace/4", [
            subject,
            patterns,
            replacement,
            Type.list(),
          ]),
        );

        sinon.assert.notCalled(compiledReplace);
      });
    });

    it("error frame carries args", () => {
      let caught;

      try {
        replace(Type.atom("abc"), Type.bitstring("a"), Type.bitstring("b"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "String",
          function: "replace",
          arityOrArgs: Type.list([
            Type.atom("abc"),
            Type.bitstring("a"),
            Type.bitstring("b"),
            Type.list(),
          ]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });
  });

  // Client-only, waiting code calls it in place of String.replace/3.
  describe("replace@async/3", () => {
    const replace = Elixir_String["replace@async/3"];

    const subject = Type.bitstring("abcabc");
    const pattern = Type.bitstring("ab");
    const replacement = Type.bitstring("xy");
    const returned = Type.bitstring("returned");

    let compiledReplace, originalGlobal, plainCompiledReplace;

    beforeEach(() => {
      CallStack.reset();
      originalGlobal = globalThis.Elixir_String;

      compiledReplace = sinon.stub().callsFake(async () => {
        await Promise.resolve();
        return returned;
      });

      plainCompiledReplace = sinon.stub();

      globalThis.Elixir_String = {
        "replace/4": plainCompiledReplace,
        "replace@async/4": compiledReplace,
      };
    });

    afterEach(() => {
      CallStack.reset();

      if (originalGlobal === undefined) {
        delete globalThis.Elixir_String;
      } else {
        globalThis.Elixir_String = originalGlobal;
      }
    });

    const assertAwaited = async (pattern, replacement) => {
      assert.equal(await replace(subject, pattern, replacement), returned);

      sinon.assert.calledOnceWithExactly(
        compiledReplace,
        subject,
        pattern,
        replacement,
        Type.list(),
      );

      sinon.assert.notCalled(plainCompiledReplace);
    };

    it("awaits the compiled function for a function replacement", async () => {
      await assertAwaited(
        pattern,
        Type.compiledFunction(
          Type.atom("my_module"),
          "-my_fun/0-fun-0-",
          1,
          0,
          0,
          [],
          (match) => match,
        ),
      );
    });

    it("awaits the compiled function for an empty pattern", async () => {
      await assertAwaited(Type.bitstring(""), replacement);
    });

    it("awaits the compiled function for a list pattern", async () => {
      await assertAwaited(Type.list([pattern]), replacement);
    });

    it("replaces a non-empty binary pattern with a binary itself", async () => {
      assert.deepStrictEqual(
        await replace(subject, pattern, replacement),
        Type.bitstring("xycxyc"),
      );

      sinon.assert.notCalled(compiledReplace);
      sinon.assert.notCalled(plainCompiledReplace);
    });

    it("rejects for a non-binary subject", async () => {
      const subject = Type.atom("abc");
      const patterns = Type.list([pattern]);
      let caught;

      try {
        await replace(subject, patterns, replacement);
      } catch (e) {
        caught = e;
      }

      assertBoxedError(
        () => {
          throw caught;
        },
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("String.replace/4", [
          subject,
          patterns,
          replacement,
          Type.list(),
        ]),
      );

      sinon.assert.notCalled(compiledReplace);
    });

    it("hides the frame of String.replace/3 when it calls the compiled function", async () => {
      CallStack.push({
        module: "String",
        function: "replace",
        arityOrArgs: 3,
        file: null,
        line: null,
        errorInfo: null,
      });

      await replace(subject, Type.list([pattern]), replacement);

      assert.isTrue(CallStack.peek().hidden);
    });
  });

  describe("trim/1", () => {
    const trim = Elixir_String["trim/1"];

    it("handles empty bitstrings", () => {
      const bitstring = Type.bitstring("");
      const result = trim(bitstring);

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("trims non-empty bitstrings", () => {
      const bitstring = Type.bitstring("  \n\tabc\t\n  ");
      const result = trim(bitstring);

      assert.deepStrictEqual(result, Type.bitstring("abc"));
    });

    it("trims every whitespace character at both ends", () => {
      const whitespace = String.fromCodePoint(
        0x0009,
        0x000a,
        0x000b,
        0x000c,
        0x000d,
        0x0020,
        0x0085,
        0x00a0,
        0x1680,
        0x2000,
        0x2001,
        0x2002,
        0x2003,
        0x2004,
        0x2005,
        0x2006,
        0x2007,
        0x2008,
        0x2009,
        0x200a,
        0x2028,
        0x2029,
        0x202f,
        0x205f,
        0x3000,
      );

      const result = trim(Type.bitstring(`${whitespace}abc${whitespace}`));

      assert.deepStrictEqual(result, Type.bitstring("abc"));
    });

    it("keeps U+FEFF at both ends", () => {
      const bitstring = Type.bitstring(" \ufeffabc\ufeff ");
      const result = trim(bitstring);

      assert.deepStrictEqual(result, Type.bitstring("\ufeffabc\ufeff"));
    });

    it("keeps whitespace inside the text", () => {
      const bitstring = Type.bitstring(" a \n\u0085 b ");
      const result = trim(bitstring);

      assert.deepStrictEqual(result, Type.bitstring("a \n\u0085 b"));
    });

    it("spaces only", () => {
      const result = trim(Type.bitstring("   "));

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("U+0085 only", () => {
      const result = trim(Type.bitstring("\u0085"));

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    const assertTrim = (bytes, expectedBytes, readAsText = false) => {
      const bitstring = Bitstring.fromBytes(bytes);

      if (readAsText) {
        Bitstring.toText(bitstring);
      }

      const result = trim(bitstring);
      assert.deepStrictEqual(
        Bitstring.toBytes(result),
        new Uint8Array(expectedBytes),
      );
    };

    it("invalid bytes only, never read as text", () => {
      assertTrim([255, 254], [255, 254]);
    });

    it("invalid bytes only, already read as text", () => {
      assertTrim([255, 254], [255, 254], true);
    });

    it("invalid byte before trailing whitespace", () => {
      assertTrim([255, 32], [255]);
    });

    it("invalid byte after leading whitespace", () => {
      assertTrim([32, 255], [255]);
    });

    it("invalid byte between text", () => {
      // " AbÉ" <> <<255>> <> "Cd "
      assertTrim(
        [32, 65, 98, 0xc3, 0x89, 255, 67, 100, 32],
        [65, 98, 0xc3, 0x89, 255, 67, 100],
      );
    });

    it("U+0085 next to an invalid byte", () => {
      // "\u0085" <> <<255>> <> "\u0085"
      assertTrim([0xc2, 0x85, 255, 0xc2, 0x85], [255]);
    });

    it("U+FEFF next to an invalid byte", () => {
      // "\uFEFF" <> <<255>> <> "\uFEFF"
      assertTrim(
        [0xef, 0xbb, 0xbf, 255, 0xef, 0xbb, 0xbf],
        [0xef, 0xbb, 0xbf, 255, 0xef, 0xbb, 0xbf],
      );
    });

    // The attempted function clauses come from the clause heads the runtime script
    // registers at bundle load, which unit tests don't run, so this twin asserts
    // the message without them.
    it("raises FunctionClauseError if the arg is a non-binary bitstring", () => {
      const bitstring = Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0]);

      assertBoxedError(
        () => trim(bitstring),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("String.trim/1", [bitstring]),
      );
    });

    // The attempted function clauses come from the clause heads the runtime script
    // registers at bundle load, which unit tests don't run, so this twin asserts
    // the message without them.
    it("raises FunctionClauseError if the arg is not a bitstring", () => {
      const atom = Type.atom("abc");

      assertBoxedError(
        () => trim(atom),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("String.trim/1", [atom]),
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        Elixir_String["trim/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "String",
          function: "trim",
          arityOrArgs: Type.list([Type.atom("abc")]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });
  });
});
