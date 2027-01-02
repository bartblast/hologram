"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  assertRaisedReason,
  buildArgumentErrorMsg,
  buildMultiArgumentErrorMsg,
  collectGarbage,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Re from "../../../assets/js/erlang/re.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import HologramRuntimeError from "../../../assets/js/errors/runtime_error.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/re_test.exs
// Always update both together.

const assertCompileErrorTuple = (result, message, position) => {
  assert.deepEqual(
    result,
    Type.tuple([
      Type.atom("error"),
      Type.tuple([Type.charlist(message), Type.integer(position)]),
    ]),
  );
};

const assertMatchResult = (result, indexPairs) => {
  assert.deepEqual(
    result,
    Type.tuple([
      Type.atom("match"),
      Type.list(
        indexPairs.map(([start, length]) =>
          Type.tuple([Type.integer(start), Type.integer(length)]),
        ),
      ),
    ]),
  );
};

// Asserts an {:ok, {:re_pattern, _, _, _, ref}} result and returns the ref.
const assertOkResult = (result, captureCount, unicodeFlag, useCrlf) => {
  assert.isTrue(Type.isTuple(result));
  assert.equal(Type.tupleSize(result), 2);
  assert.deepEqual(Type.tupleGet(result, 0), Type.atom("ok"));

  return assertRePattern(
    Type.tupleGet(result, 1),
    captureCount,
    unicodeFlag,
    useCrlf,
  );
};

// Asserts a {:re_pattern, _, _, _, ref} tuple and returns the ref.
const assertRePattern = (rePattern, captureCount, unicodeFlag, useCrlf) => {
  assert.isTrue(Type.isTuple(rePattern));
  assert.equal(Type.tupleSize(rePattern), 5);
  assert.deepEqual(Type.tupleGet(rePattern, 0), Type.atom("re_pattern"));
  assert.deepEqual(Type.tupleGet(rePattern, 1), Type.integer(captureCount));
  assert.deepEqual(Type.tupleGet(rePattern, 2), Type.integer(unicodeFlag));
  assert.deepEqual(Type.tupleGet(rePattern, 3), Type.integer(useCrlf));
  assert.isTrue(Type.isReference(Type.tupleGet(rePattern, 4)));

  return Type.tupleGet(rePattern, 4);
};

// Compiles a pattern and returns the {:re_pattern, ...} tuple.
const compilePattern = (source, opts = []) => {
  const result = Erlang_Re["compile/2"](
    Type.bitstring(source),
    Type.list(opts),
  );

  return Type.tupleGet(result, 1);
};

// Asserts an {:ok, {:re_exported_pattern, _, source, options, _}} result with
// the blobs' magic bytes and the header size, and returns the exported pattern.
const assertExportedResult = (result, source, options) => {
  assert.equal(Type.tupleSize(result), 2);
  assert.deepEqual(Type.tupleGet(result, 0), Type.atom("ok"));

  const exported = Type.tupleGet(result, 1);
  assert.isTrue(Type.isRecordTuple(exported, "re_exported_pattern", 5));

  const [_tag, header, actualSource, actualOptions, code] =
    Type.tupleToArray(exported);

  assert.equal(Bitstring.byteCount(header), 14);

  assert.deepEqual(
    Array.from(Bitstring.toBytes(header).slice(0, 8)),
    Array.from("re-PCRE2", (char) => char.charCodeAt(0)),
  );

  assertBoxedStrictEqual(actualSource, source);
  assertBoxedStrictEqual(actualOptions, options);
  assert.isTrue(Bitstring.toText(code).startsWith("S2RP"));

  return exported;
};

// Compiles a pattern with the export option and returns the
// {:re_exported_pattern, ...} tuple.
const exportPattern = (source, opts = []) =>
  compilePattern(source, [Type.atom("export"), ...opts]);

// Builds the header a server gives an exported pattern with the given code. It
// differs from the client's only in the version.
const serverHeader = (code) =>
  Bitstring.fromBytes(
    Array.from(Bitstring.toBytes(ERTS.regex.clientHeader(code))).with(12, 1),
  );

const matchTuple = (values) =>
  Type.tuple([Type.atom("match"), Type.list(values)]);

describe("Erlang_Re", () => {
  describe("compile/1", () => {
    const compile = Erlang_Re["compile/1"];

    it("compiles a pattern with default options", () => {
      const result = compile(Type.bitstring("(a)b"));

      assertOkResult(result, 1, 0, 0);
    });

    it("returns a compile error tuple on invalid pattern", () => {
      const result = compile(Type.bitstring("a{2,1}"));

      assertCompileErrorTuple(
        result,
        "numbers out of order in {} quantifier",
        5,
      );
    });

    it("raises ArgumentError on non-iodata pattern", () => {
      assertBoxedError(
        () => compile(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("error frame carries args and error_info", () => {
      const pattern = Type.atom("abc");

      let caught;

      try {
        compile(pattern);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "compile",
          arityOrArgs: Type.list([pattern]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });
  });

  describe("compile/2", () => {
    const compile = Erlang_Re["compile/2"];

    const compileWithOpts = (pattern, opts) =>
      compile(pattern, Type.list(opts));

    it("compiles a binary pattern", () => {
      const result = compileWithOpts(Type.bitstring("ab"), []);

      assertOkResult(result, 0, 0, 0);
    });

    it("compiles a charlist pattern", () => {
      const result = compileWithOpts(Type.charlist("ab"), []);

      assertOkResult(result, 0, 0, 0);
    });

    it("compiles nested iodata with an improper binary tail", () => {
      const pattern = Type.improperList([
        Type.charlist("a("),
        Type.bitstring("b)"),
        Type.bitstring("c"),
      ]);

      const result = compileWithOpts(pattern, []);

      assertOkResult(result, 1, 0, 0);
    });

    it("compiles an empty pattern", () => {
      const result = compileWithOpts(Type.bitstring(""), []);

      assertOkResult(result, 0, 0, 0);
    });

    it("counts capture groups", () => {
      const result = compileWithOpts(Type.bitstring("(a)(b)(?<n>c)"), []);

      assertOkResult(result, 3, 0, 0);
    });

    it("counts branch reset groups with shared numbers", () => {
      const result = compileWithOpts(Type.bitstring("(?|(a)|(b))"), []);

      assertOkResult(result, 1, 0, 0);
    });

    it("sets the unicode flag with the unicode option", () => {
      const result = compileWithOpts(Type.bitstring("ab"), [
        Type.atom("unicode"),
      ]);

      assertOkResult(result, 0, 1, 0);
    });

    it("doesn't set the unicode flag with a UTF pattern verb", () => {
      const result = compileWithOpts(Type.bitstring("(*UTF)ab"), []);

      assertOkResult(result, 0, 0, 0);
    });

    it("decodes a UTF-8 binary pattern with the unicode option", () => {
      const result = compileWithOpts(Type.bitstring("é{2}"), [
        Type.atom("unicode"),
      ]);

      assertOkResult(result, 0, 1, 0);
    });

    it("decodes byte input as UTF-8 with a UTF pattern verb", () => {
      const result = compileWithOpts(Type.bitstring("(*UTF)é{2}"), []);

      assertOkResult(result, 0, 0, 0);
    });

    it("treats bytes as latin-1 without the unicode option", () => {
      const result = compileWithOpts(Bitstring.fromBytes([233, 255]), []);

      assertOkResult(result, 0, 0, 0);
    });

    it("accepts unicode char data with the unicode option", () => {
      const pattern = Type.list([Type.integer(233), Type.bitstring("é")]);

      const result = compileWithOpts(pattern, [Type.atom("unicode")]);

      assertOkResult(result, 0, 1, 0);
    });

    it("joins a character split between the binaries of a list pattern in unicode mode", () => {
      const pattern = Type.list([
        Bitstring.fromBytes([195]),
        Bitstring.fromBytes([169]),
      ]);

      const result = compileWithOpts(pattern, [Type.atom("unicode")]);

      assertOkResult(result, 0, 1, 0);

      const runResult = Erlang_Re["run/3"](
        Type.bitstring("é"),
        Type.tupleGet(result, 1),
        Type.list(),
      );

      assertMatchResult(runResult, [[0, 2]]);
    });

    it("sets the use_crlf flag with a crlf newline option", () => {
      const result = compileWithOpts(Type.bitstring("ab"), [
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      assertOkResult(result, 0, 0, 1);
    });

    it("sets the use_crlf flag with an any newline option", () => {
      const result = compileWithOpts(Type.bitstring("ab"), [
        Type.tuple([Type.atom("newline"), Type.atom("any")]),
      ]);

      assertOkResult(result, 0, 0, 1);
    });

    it("doesn't set the use_crlf flag with a cr newline option", () => {
      const result = compileWithOpts(Type.bitstring("ab"), [
        Type.tuple([Type.atom("newline"), Type.atom("cr")]),
      ]);

      assertOkResult(result, 0, 0, 0);
    });

    it("sets the use_crlf flag with a newline verb", () => {
      const result = compileWithOpts(Type.bitstring("(*CRLF)ab"), []);

      assertOkResult(result, 0, 0, 1);
    });

    it("newline verb beats the newline option", () => {
      const result = compileWithOpts(Type.bitstring("(*LF)ab"), [
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      assertOkResult(result, 0, 0, 0);
    });

    it("last newline option wins", () => {
      const result = compileWithOpts(Type.bitstring("ab"), [
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
        Type.tuple([Type.atom("newline"), Type.atom("lf")]),
      ]);

      assertOkResult(result, 0, 0, 0);
    });

    it("last newline verb wins", () => {
      const result = compileWithOpts(Type.bitstring("(*CRLF)(*LF)ab"), []);

      assertOkResult(result, 0, 0, 0);
    });

    it("accepts all compile options", () => {
      const opts = [
        "anchored",
        "bsr_anycrlf",
        "bsr_unicode",
        "caseless",
        "dollar_endonly",
        "dotall",
        "dupnames",
        "extended",
        "firstline",
        "multiline",
        "no_auto_capture",
        "no_start_optimize",
        "ucp",
        "ungreedy",
      ].map(Type.atom);

      const result = compileWithOpts(Type.bitstring("ab"), opts);

      assertOkResult(result, 0, 0, 0);
    });

    it("accepts duplicated options", () => {
      const result = compileWithOpts(Type.bitstring("ab"), [
        Type.atom("caseless"),
        Type.atom("caseless"),
      ]);

      assertOkResult(result, 0, 0, 0);
    });

    // Client-only: the test looks into the client's pattern registry.
    it("stores the compiled pattern in the registry", () => {
      const result = compileWithOpts(Type.bitstring("ab"), []);
      const ref = assertOkResult(result, 0, 0, 0);

      assert.isNotNull(ERTS.regexPatternRegistry.get(ref));
    });

    // Client-only: the test looks into the client's pattern registry.
    it("releases the compiled patterns that are no longer in memory", async () => {
      ERTS.regexPatternRegistry.clear();
      const heldPattern = compilePattern("a(b)");

      (() => {
        for (let i = 0; i < 100; i++) {
          compilePattern("ab");
        }
      })();

      await collectGarbage();

      assert.equal(ERTS.regexPatternRegistry.size, 1);

      assertMatchResult(
        Erlang_Re["run/3"](Type.bitstring("xab"), heldPattern, Type.list()),
        [
          [1, 2],
          [2, 1],
        ],
      );
    });

    it("returns a compile error tuple on invalid pattern", () => {
      const result = compileWithOpts(Type.bitstring("a{2,1}"), []);

      assertCompileErrorTuple(
        result,
        "numbers out of order in {} quantifier",
        5,
      );
    });

    it("returns an exported pattern with the export option", () => {
      const options = Type.list([Type.atom("caseless"), Type.atom("export")]);
      const result = compile(Type.bitstring("(a)b"), options);

      assertExportedResult(result, Type.bitstring("(a)b"), options);
    });

    it("exports an iodata pattern as a binary", () => {
      const pattern = Type.improperList([
        Type.charlist("a("),
        Type.bitstring("b)"),
        Type.bitstring("c"),
      ]);

      const options = Type.list([Type.atom("export")]);

      assertExportedResult(
        compile(pattern, options),
        Type.bitstring("a(b)c"),
        options,
      );
    });

    it("exports unicode char data as a UTF-8 binary", () => {
      const pattern = Type.list([Type.integer(256), Type.bitstring("é")]);
      const options = Type.list([Type.atom("export"), Type.atom("unicode")]);

      assertExportedResult(
        compile(pattern, options),
        Type.bitstring("Āé"),
        options,
      );
    });

    it("returns a compile error tuple on invalid pattern with the export option", () => {
      const result = compileWithOpts(Type.bitstring("a{2,1}"), [
        Type.atom("export"),
      ]);

      assertCompileErrorTuple(
        result,
        "numbers out of order in {} quantifier",
        5,
      );
    });

    it("returns a compile error tuple on too big VERSION condition number", () => {
      const result = compileWithOpts(
        Type.bitstring("(?(VERSION>=1001)a|b)"),
        [],
      );

      assertCompileErrorTuple(
        result,
        "syntax error or number too big in (?(VERSION condition",
        16,
      );
    });

    it("returns error position as byte offset in unicode mode", () => {
      const result = compileWithOpts(Type.bitstring("é("), [
        Type.atom("unicode"),
      ]);

      assertCompileErrorTuple(result, "missing closing parenthesis", 3);
    });

    it("returns error position at the end of the pattern as byte offset in unicode mode", () => {
      const result = compileWithOpts(Type.bitstring("é\\x{9"), [
        Type.atom("unicode"),
      ]);

      assertCompileErrorTuple(
        result,
        "non-hex character in \\x{} (closing brace missing?)",
        6,
      );
    });

    it("returns a UTF-8 error tuple for invalid UTF-8 binary in unicode mode", () => {
      const result = compileWithOpts(Bitstring.fromBytes([255, 97]), [
        Type.atom("unicode"),
      ]);

      assertCompileErrorTuple(
        result,
        "UTF-8 error: illegal byte (0xfe or 0xff)",
        0,
      );
    });

    it("returns a UTF-8 error tuple for invalid UTF-8 after a UTF pattern verb", () => {
      const pattern = Type.improperList([
        Type.bitstring("(*UTF)"),
        Bitstring.fromBytes([255]),
      ]);

      const result = compileWithOpts(pattern, []);

      assertCompileErrorTuple(
        result,
        "UTF-8 error: illegal byte (0xfe or 0xff)",
        6,
      );
    });

    it("returns a disabled UTF error with never_utf option and a UTF pattern verb", () => {
      const result = compileWithOpts(Type.bitstring("(*UTF)ab"), [
        Type.atom("never_utf"),
      ]);

      assertCompileErrorTuple(
        result,
        "using UTF is disabled by the application",
        6,
      );
    });

    it("returns a disabled UTF error past the last start verb with never_utf option", () => {
      assertCompileErrorTuple(
        compileWithOpts(Type.bitstring("(*UTF)(*CR)a"), [
          Type.atom("never_utf"),
        ]),
        "using UTF is disabled by the application",
        11,
      );
    });

    it("returns a disabled UTF error past the start verbs with unicode and never_utf options", () => {
      for (const [source, position] of [
        ["(*CR)a", 5],
        ["(*UTF)a", 6],
        ["(*UCP)a", 6],
        ["(*CR)(*UTF)a", 11],
      ]) {
        assertCompileErrorTuple(
          compileWithOpts(Type.bitstring(source), [
            Type.atom("unicode"),
            Type.atom("never_utf"),
          ]),
          "using UTF is disabled by the application",
          position,
        );
      }
    });

    it("returns a disabled UTF error past the start verbs of a charlist pattern with unicode and never_utf options", () => {
      assertCompileErrorTuple(
        compileWithOpts(Type.charlist("(*CR)é"), [
          Type.atom("unicode"),
          Type.atom("never_utf"),
        ]),
        "using UTF is disabled by the application",
        5,
      );
    });

    it("disabled UTF error past the start verbs beats UTF-8 validation with unicode and never_utf options", () => {
      assertCompileErrorTuple(
        compileWithOpts(
          Bitstring.fromBytes([...ERTS.utf8Encoder.encode("(*CR)"), 255]),
          [Type.atom("unicode"), Type.atom("never_utf")],
        ),
        "using UTF is disabled by the application",
        5,
      );
    });

    it("disabled UTF error beats UTF-8 validation", () => {
      const pattern = Type.improperList([
        Type.bitstring("(*UTF)"),
        Bitstring.fromBytes([255]),
      ]);

      const result = compileWithOpts(pattern, [Type.atom("never_utf")]);

      assertCompileErrorTuple(
        result,
        "using UTF is disabled by the application",
        6,
      );
    });

    it("returns a disabled UTF error with unicode and never_utf options", () => {
      const result = compileWithOpts(Type.bitstring("ab"), [
        Type.atom("unicode"),
        Type.atom("never_utf"),
      ]);

      assertCompileErrorTuple(
        result,
        "using UTF is disabled by the application",
        0,
      );
    });

    it("compiles a forward reference in a lookbehind", () => {
      const result = compileWithOpts(Type.bitstring("(?<=\\1)(a)"), []);

      assertOkResult(result, 1, 0, 0);
    });

    it("compiles a backreference to a bounded variable-length group in a lookbehind", () => {
      const result = compileWithOpts(Type.bitstring("(a{2,255})(?<=\\1)"), []);

      assertOkResult(result, 1, 0, 0);
    });

    it("compiles a DEFINE group in a lookbehind as zero-width", () => {
      const result = compileWithOpts(
        Type.bitstring("(?<=(?(DEFINE)a+)bb)"),
        [],
      );

      assertOkResult(result, 0, 0, 0);
    });

    it("returns a lookbehind error tuple on a backreference to a variable-length group", () => {
      const result = compileWithOpts(Type.bitstring("(a+)(?<=\\1)"), []);

      assertCompileErrorTuple(
        result,
        "length of lookbehind assertion is not limited",
        4,
      );
    });

    it("returns a lookbehind error tuple on a subroutine call to a variable-length group", () => {
      const result = compileWithOpts(Type.bitstring("(a+)(?<=(?1))"), []);

      assertCompileErrorTuple(
        result,
        "length of lookbehind assertion is not limited",
        4,
      );
    });

    it("returns a lookbehind error tuple on whole-pattern recursion", () => {
      const result = compileWithOpts(Type.bitstring("(?<=(?R))x"), []);

      assertCompileErrorTuple(
        result,
        "length of lookbehind assertion is not limited",
        0,
      );
    });

    it("returns a lookbehind error tuple on a recursive subroutine call", () => {
      const result = compileWithOpts(Type.bitstring("(a(?1)?)(?<=(?1))"), []);

      assertCompileErrorTuple(
        result,
        "length of lookbehind assertion is not limited",
        8,
      );
    });

    it("returns a lookbehind error tuple on a backreference under branch reset", () => {
      const result = compileWithOpts(Type.bitstring("(?|(a)|(b))(?<=\\1)"), []);

      assertCompileErrorTuple(
        result,
        "length of lookbehind assertion is not limited",
        11,
      );
    });

    it("returns a lookbehind error tuple on a backreference to a duplicated name", () => {
      const result = compileWithOpts(
        Type.bitstring("(?J)(?<g>a)(?<g>b)(?<=\\k<g>)"),
        [],
      );

      assertCompileErrorTuple(
        result,
        "length of lookbehind assertion is not limited",
        18,
      );
    });

    it("returns a branch too long error tuple on a variable-length branch over 255 chars", () => {
      const result = compileWithOpts(Type.bitstring("(a{2,256})(?<=\\1)"), []);

      assertCompileErrorTuple(
        result,
        "branch too long in variable-length lookbehind assertion",
        10,
      );
    });

    it("returns a branch too long error tuple on a fixed branch beside a variable branch", () => {
      const result = compileWithOpts(Type.bitstring("(?<=a{300}|a{1,2})"), []);

      assertCompileErrorTuple(
        result,
        "branch too long in variable-length lookbehind assertion",
        0,
      );
    });

    it("returns a too long error tuple on a fixed-length lookbehind over 65535 chars", () => {
      const result = compileWithOpts(Type.bitstring("(?<=a{65535}b)"), []);

      assertCompileErrorTuple(result, "lookbehind assertion is too long", 0);
    });

    it("reports a lookbehind error before a missing reference", () => {
      const result = compileWithOpts(Type.bitstring("(?2)(?<=a+)"), []);

      assertCompileErrorTuple(
        result,
        "length of lookbehind assertion is not limited",
        4,
      );
    });

    it("returns a reference error tuple on a missing reference inside a lookbehind", () => {
      const result = compileWithOpts(Type.bitstring("(?<=\\1)"), []);

      assertCompileErrorTuple(
        result,
        "reference to non-existent subpattern",
        6,
      );
    });

    it("reports the \\K error at the end of the pattern", () => {
      const result = compileWithOpts(Type.bitstring("(?=a\\K)xyz"), []);

      assertCompileErrorTuple(
        result,
        "\\K is not allowed in lookarounds (but see PCRE2_EXTRA_ALLOW_LOOKAROUND_BSK)",
        10,
      );
    });

    it("raises ArgumentError on non-iodata pattern", () => {
      assertBoxedError(
        () => compileWithOpts(Type.atom("abc"), []),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError on exported pattern", () => {
      const exported = exportPattern("ab");

      assertBoxedError(
        () => compileWithOpts(exported, []),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError on non-binary bitstring pattern", () => {
      assertBoxedError(
        () => compileWithOpts(Type.bitstring([1]), []),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError on code point above 255 in byte mode", () => {
      assertBoxedError(
        () => compileWithOpts(Type.list([Type.integer(256)]), []),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError on improper integer tail", () => {
      const pattern = Type.improperList([Type.integer(97), Type.integer(98)]);

      assertBoxedError(
        () => compileWithOpts(pattern, []),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError on non-binary bitstring pattern in unicode mode", () => {
      assertBoxedError(
        () => compileWithOpts(Type.bitstring([1]), [Type.atom("unicode")]),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises plain ArgumentError on non-chardata pattern in unicode mode", () => {
      assertBoxedError(
        () => compileWithOpts(Type.atom("abc"), [Type.atom("unicode")]),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises plain ArgumentError on surrogate code point in unicode mode", () => {
      assertBoxedError(
        () =>
          compileWithOpts(Type.list([Type.integer(0xd800)]), [
            Type.atom("unicode"),
          ]),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises plain ArgumentError on code point above 0x10FFFF in unicode mode", () => {
      assertBoxedError(
        () =>
          compileWithOpts(Type.list([Type.integer(0x110000)]), [
            Type.atom("unicode"),
          ]),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises plain ArgumentError on invalid UTF-8 binary inside list in unicode mode", () => {
      assertBoxedError(
        () =>
          compileWithOpts(Type.list([Bitstring.fromBytes([255])]), [
            Type.atom("unicode"),
          ]),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises plain ArgumentError on improper integer tail in unicode mode", () => {
      const pattern = Type.improperList([Type.integer(97), Type.integer(98)]);

      assertBoxedError(
        () => compileWithOpts(pattern, [Type.atom("unicode")]),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError on invalid option", () => {
      assertBoxedError(
        () => compileWithOpts(Type.bitstring("ab"), [Type.atom("bad")]),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options"),
      );
    });

    it("raises ArgumentError on invalid option beside the export option", () => {
      assertBoxedError(
        () =>
          compileWithOpts(Type.bitstring("ab"), [
            Type.atom("export"),
            Type.atom("bad"),
          ]),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options"),
      );
    });

    it("raises ArgumentError on run-only option", () => {
      assertBoxedError(
        () => compileWithOpts(Type.bitstring("ab"), [Type.atom("notempty")]),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options"),
      );
    });

    it("raises ArgumentError on non-atom option", () => {
      assertBoxedError(
        () => compileWithOpts(Type.bitstring("ab"), [Type.integer(1)]),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options"),
      );
    });

    it("raises ArgumentError on invalid newline type", () => {
      assertBoxedError(
        () =>
          compileWithOpts(Type.bitstring("ab"), [
            Type.tuple([Type.atom("newline"), Type.atom("xx")]),
          ]),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options"),
      );
    });

    it("raises ArgumentError on non-list options", () => {
      assertBoxedError(
        () => compile(Type.bitstring("ab"), Type.atom("unicode")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options"),
      );
    });

    it("raises ArgumentError on improper options list", () => {
      const options = Type.improperList([
        Type.atom("caseless"),
        Type.atom("foo"),
      ]);

      assertBoxedError(
        () => compile(Type.bitstring("ab"), options),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options"),
      );
    });

    it("raises ArgumentError with both bullets on non-iodata pattern and invalid options", () => {
      assertBoxedError(
        () => compileWithOpts(Type.atom("abc"), [Type.atom("bad")]),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an iodata term"],
          [2, "invalid options"],
        ]),
      );
    });

    it("raises ArgumentError with both bullets on parse-error pattern and invalid options", () => {
      assertBoxedError(
        () => compileWithOpts(Type.bitstring("a("), [Type.atom("bad")]),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [
            1,
            "could not parse regular expression\nmissing closing parenthesis on character 2",
          ],
          [2, "invalid options"],
        ]),
      );
    });

    it("error frame carries args on a char data failure in unicode mode", () => {
      const pattern = Type.list([Type.integer(0xd800)]);
      const options = Type.list([Type.atom("unicode")]);

      let caught;

      try {
        compile(pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "compile",
          arityOrArgs: Type.list([pattern, options]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("error frame carries args and error_info with badopt cause on invalid options", () => {
      const pattern = Type.bitstring("abc");
      const options = Type.list([Type.atom("bad")]);

      let caught;

      try {
        compile(pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "compile",
          arityOrArgs: Type.list([pattern, options]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
            [Type.atom("cause"), Type.atom("badopt")],
          ]),
        },
      ]);
    });

    it("error frame carries args and error_info on a non-iodata pattern", () => {
      const pattern = Type.atom("abc");
      const options = Type.list();

      let caught;

      try {
        compile(pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "compile",
          arityOrArgs: Type.list([pattern, options]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });
  });

  describe("import/1", () => {
    const importPattern = Erlang_Re["import/1"];

    // The form a server exports. The client checks only the header and the code's
    // checksum in it, so a synthetic code stands in for a PCRE2-native one.
    const code = Bitstring.fromBytes([
      ...[..."S2RP"].map((char) => char.charCodeAt(0)),
      1,
      2,
      3,
    ]);

    const buildExported = (source, opts) =>
      Type.tuple([
        Type.atom("re_exported_pattern"),
        serverHeader(code),
        Type.bitstring(source),
        Type.list(opts),
        code,
      ]);

    // Changes the bytes of the code and the source of a pattern this runtime
    // exported, with the checksum that matches the changed code
    const withChangedCode = (exported, source, changeBytes) => {
      const [tag, _header, _source, options, exportedCode] =
        Type.tupleToArray(exported);

      const bytes = Bitstring.toBytes(exportedCode).slice();
      changeBytes(bytes);
      const changedCode = Bitstring.fromBytes(bytes);

      return Type.tuple([
        tag,
        ERTS.regex.clientHeader(changedCode),
        Type.bitstring(source),
        options,
        changedCode,
      ]);
    };

    // Byte 6 is part of the version of the code
    const bumpVersion = (bytes) => {
      bytes[6]++;
    };

    // The magic bytes of the other byte order
    const swapMagic = (bytes) => {
      bytes.subarray(0, 4).reverse();
    };

    beforeEach(() => {
      ERTS.regexPatternRegistry.clear();
    });

    it("imports an exported pattern", () => {
      const result = importPattern(
        buildExported("(a)b", [Type.atom("export"), Type.atom("caseless")]),
      );

      assertRePattern(result, 1, 0, 0);
    });

    it("sets the unicode flag from the exported options", () => {
      const result = importPattern(
        buildExported("(a)é", [Type.atom("export"), Type.atom("unicode")]),
      );

      assertRePattern(result, 1, 1, 0);
    });

    it("sets the use_crlf flag from the exported options", () => {
      const result = importPattern(
        buildExported("a", [
          Type.atom("export"),
          Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
        ]),
      );

      assertRePattern(result, 0, 0, 1);
    });

    it("returns a new pattern ref on each call", () => {
      const exported = buildExported("(a)é", [
        Type.atom("export"),
        Type.atom("unicode"),
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      const ref1 = assertRePattern(importPattern(exported), 1, 1, 1);
      const ref2 = assertRePattern(importPattern(exported), 1, 1, 1);

      assert.notDeepEqual(ref1, ref2);
    });

    it("matches through the second import of the same pattern", () => {
      const exported = buildExported("ab", [Type.atom("export")]);

      importPattern(exported);
      const rePattern = importPattern(exported);

      const result = Erlang_Re["run/3"](
        Type.bitstring("xab"),
        rePattern,
        Type.list(),
      );

      assertMatchResult(result, [[1, 2]]);
    });

    it("applies each import's own options for the same source", () => {
      const caseless = importPattern(
        buildExported("ab", [Type.atom("export"), Type.atom("caseless")]),
      );

      const caseSensitive = importPattern(
        buildExported("ab", [Type.atom("export")]),
      );

      const subject = Type.bitstring("AB");

      assertMatchResult(Erlang_Re["run/3"](subject, caseless, Type.list()), [
        [0, 2],
      ]);

      assert.deepEqual(
        Erlang_Re["run/3"](subject, caseSensitive, Type.list()),
        Type.atom("nomatch"),
      );
    });

    it("imports what compile/2 exports", () => {
      const rePattern = importPattern(
        exportPattern("(a)é", [
          Type.atom("caseless"),
          Type.atom("unicode"),
          Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
        ]),
      );

      assertRePattern(rePattern, 1, 1, 1);

      assertMatchResult(
        Erlang_Re["run/3"](Type.bitstring("xAÉ"), rePattern, Type.list()),
        [
          [1, 3],
          [1, 1],
        ],
      );
    });

    it("imports an exported pattern with a UTF pattern verb", () => {
      const rePattern = importPattern(exportPattern("(*UTF)^.$"));

      assertRePattern(rePattern, 0, 0, 0);

      assertMatchResult(
        Erlang_Re["run/3"](Type.bitstring("é"), rePattern, Type.list()),
        [[0, 2]],
      );
    });

    it("imports the code of an exported pattern, not its source", () => {
      const tampered = Type.tuple(
        Type.tupleToArray(exportPattern("(a)b")).with(2, Type.bitstring("x")),
      );

      const rePattern = importPattern(tampered);

      assertRePattern(rePattern, 1, 0, 0);

      assertMatchResult(
        Erlang_Re["run/3"](Type.bitstring("xab"), rePattern, Type.list()),
        [
          [1, 2],
          [1, 1],
        ],
      );
    });

    it("imports the source of an exported pattern when its code has another version", () => {
      const rePattern = importPattern(
        withChangedCode(exportPattern("exported"), "fallback", bumpVersion),
      );

      assertMatchResult(
        Erlang_Re["run/3"](
          Type.bitstring("exported fallback"),
          rePattern,
          Type.list(),
        ),
        [[9, 8]],
      );
    });

    it("imports the source of an exported pattern when its code has another byte order", () => {
      const rePattern = importPattern(
        withChangedCode(exportPattern("exported"), "fallback", swapMagic),
      );

      assertMatchResult(
        Erlang_Re["run/3"](
          Type.bitstring("exported fallback"),
          rePattern,
          Type.list(),
        ),
        [[9, 8]],
      );
    });

    it("raises ArgumentError on a code of another version with a source that doesn't compile", () => {
      const tampered = withChangedCode(
        exportPattern("exported"),
        "(",
        bumpVersion,
      );

      assertBoxedError(
        () => importPattern(tampered),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an exported regular expression"),
      );
    });

    it("imports another node's pattern without the export option", () => {
      const rePattern = importPattern(
        buildExported("(a)b", [Type.atom("caseless")]),
      );

      assertRePattern(rePattern, 1, 0, 0);

      assertMatchResult(
        Erlang_Re["run/3"](Type.bitstring("xAB"), rePattern, Type.list()),
        [
          [1, 2],
          [1, 1],
        ],
      );
    });

    it("imports another node's pattern with a UTF pattern verb", () => {
      const rePattern = importPattern(
        buildExported("(*UTF)^.$", [Type.atom("export")]),
      );

      assertRePattern(rePattern, 0, 0, 0);

      assertMatchResult(
        Erlang_Re["run/3"](Type.bitstring("é"), rePattern, Type.list()),
        [[0, 2]],
      );
    });

    it("imports the source of a pattern with an unknown header version without checking its code", () => {
      const rePattern = importPattern(
        Type.tuple([
          Type.atom("re_exported_pattern"),
          Bitstring.fromText("re-PCRE2\0\0\0\0\u0002\0"),
          Type.bitstring("ab"),
          Type.list([Type.atom("export")]),
          Type.atom("abc"),
        ]),
      );

      assertMatchResult(
        Erlang_Re["run/3"](Type.bitstring("xab"), rePattern, Type.list()),
        [[1, 2]],
      );
    });

    it("raises ArgumentError on another node's pattern that doesn't compile", () => {
      const exported = buildExported("ab", [Type.atom("export")]);

      const tamperedPatterns = [
        buildExported("(", [Type.atom("export")]),
        buildExported("ab", [Type.atom("bad")]),
        buildExported("ab", [Type.atom("global")]),
        buildExported("ab", [Type.atom("unicode"), Type.atom("never_utf")]),
        buildExported("(*UTF)ab", [Type.atom("never_utf")]),
        Type.tuple(Type.tupleToArray(exported).with(2, Type.charlist("ab"))),
        Type.tuple(Type.tupleToArray(exported).with(3, Type.atom("bad"))),
      ];

      for (const tampered of tamperedPatterns) {
        assertBoxedError(
          () => importPattern(tampered),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not an exported regular expression"),
        );
      }
    });

    // Client-only: the client compiles the exported source again, while the server imports the
    // blobs.
    describe("client-only behaviour", () => {
      const assertNotExported = (exported) =>
        assertBoxedError(
          () => importPattern(exported),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not an exported regular expression"),
        );

      const withCode = (exported, code) =>
        Type.tuple(Type.tupleToArray(exported).with(4, code));

      const withHeader = (exported, header) =>
        Type.tuple(Type.tupleToArray(exported).with(1, header));

      // Puts in the code with the checksum that matches it
      const withCheckedCode = (exported, code) =>
        withHeader(withCode(exported, code), ERTS.regex.clientHeader(code));

      it("reuses an earlier import of the same client-exported pattern", () => {
        const ref1 = assertRePattern(
          importPattern(exportPattern("ab")),
          0,
          0,
          0,
        );

        const ref2 = assertRePattern(
          importPattern(exportPattern("ab")),
          0,
          0,
          0,
        );

        assert.notDeepEqual(ref1, ref2);

        assert.strictEqual(
          ERTS.regexPatternRegistry.get(ref2),
          ERTS.regexPatternRegistry.get(ref1),
        );
      });

      it("doesn't reuse an earlier import with the same source and options but another code", () => {
        const exported = exportPattern("ab");
        importPattern(exported);

        const rePattern = importPattern(
          withCheckedCode(exported, Bitstring.fromText('S2RP0001"cd"')),
        );

        assertMatchResult(
          Erlang_Re["run/3"](Type.bitstring("abcd"), rePattern, Type.list()),
          [[2, 2]],
        );
      });

      it("doesn't reuse an earlier import with the same code but another header", () => {
        const code = Bitstring.fromText('S2RP0001"cd"');
        const exported = withCheckedCode(exportPattern("ab"), code);
        importPattern(exported);

        const rePattern = importPattern(
          withHeader(exported, serverHeader(code)),
        );

        assertMatchResult(
          Erlang_Re["run/3"](Type.bitstring("abcd"), rePattern, Type.list()),
          [[0, 2]],
        );
      });

      it("raises ArgumentError on a code that is not a parsed pattern", () => {
        const codes = [
          Bitstring.fromText("S2RP0001"),
          Bitstring.fromText("S2RP0001["),
          Bitstring.fromText("S2RP0001null"),
          Bitstring.fromText("S2RP0001[99]"),
          Bitstring.fromText("S2RP0001[2,1]"),
          Bitstring.fromBytes([
            ...[..."S2RP0001"].map((char) => char.charCodeAt(0)),
            0x22,
            0xff,
            0x22,
          ]),
        ];

        for (const code of codes) {
          assertNotExported(withCheckedCode(exportPattern("ab"), code));
        }
      });

      it("raises ArgumentError on a code changed without its checksum", () => {
        const codes = [
          "S2RP0001[4,97,98]",
          'S2RP0001[8,"length"]',
          'S2RP0001[23,"a","b"]',
          'S2RP0001[2,1,null,"length","a"]',
          'S2RP0001"b"',
        ];

        for (const code of codes) {
          assertNotExported(
            withCode(exportPattern("a"), Bitstring.fromText(code)),
          );
        }
      });

      it("raises ArgumentError on a flipped byte of the code", () => {
        const exported = exportPattern("ab");
        const bytes = Bitstring.toBytes(Type.tupleGet(exported, 4)).slice();
        bytes[5] ^= 1;

        assertNotExported(withCode(exported, Bitstring.fromBytes(bytes)));
      });

      it("raises ArgumentError on a zeroed checksum", () => {
        const zeroed = Bitstring.fromText("re-PCRE2\0\0\0\0\0\0");

        assertNotExported(withHeader(exportPattern("ab"), zeroed));
      });

      it("raises ArgumentError on a changed code after an import of the pattern", () => {
        const exported = exportPattern("ab");
        importPattern(exported);

        assertNotExported(
          withCode(exported, Bitstring.fromText('S2RP0001"cd"')),
        );
      });

      it("raises ArgumentError on an invalid option of a client-exported pattern", () => {
        const options = Type.list([Type.atom("export"), Type.atom("bad")]);

        assertNotExported(
          Type.tuple(Type.tupleToArray(exportPattern("a")).with(3, options)),
        );
      });

      it("raises ArgumentError on the never_utf option of a client-exported pattern in unicode mode", () => {
        const neverUtf = Type.atom("never_utf");
        const unicode = Type.atom("unicode");

        const withOptions = (exported, options) =>
          Type.tuple(Type.tupleToArray(exported).with(3, Type.list(options)));

        assertNotExported(
          withOptions(exportPattern("a", [unicode]), [unicode, neverUtf]),
        );

        assertNotExported(withOptions(exportPattern("(*UTF)a"), [neverUtf]));
      });

      it("imports a client-exported pattern with the never_utf option", () => {
        const rePattern = importPattern(
          exportPattern("a", [Type.atom("never_utf")]),
        );

        assertRePattern(rePattern, 0, 0, 0);
      });

      it("registers the pattern compiled by an earlier import of the same source and options", () => {
        const exported = buildExported("ab", [Type.atom("export")]);

        const ref1 = assertRePattern(importPattern(exported), 0, 0, 0);
        const ref2 = assertRePattern(importPattern(exported), 0, 0, 0);

        assert.strictEqual(
          ERTS.regexPatternRegistry.get(ref2),
          ERTS.regexPatternRegistry.get(ref1),
        );
      });

      it("keeps a pattern dropped from the import cache only while it's held", async () => {
        const registry = ERTS.regexPatternRegistry;

        const heldPattern = importPattern(
          buildExported("ab", [Type.atom("export")]),
        );

        // As many as the cache keeps, so the held pattern is dropped from it
        for (let i = 1; i <= registry.MAX_IMPORTS; i++) {
          importPattern(buildExported(`a${i}`, [Type.atom("export")]));
        }

        await collectGarbage();

        assert.equal(registry.imports.size, registry.MAX_IMPORTS);
        assert.equal(registry.size, 1);

        assertMatchResult(
          Erlang_Re["run/3"](Type.bitstring("xab"), heldPattern, Type.list()),
          [[1, 2]],
        );
      });

      // No two option lists share an import key, so the earlier import is
      // stored under the key of other options by hand
      it("compiles anew on options that share the import key of an earlier import", () => {
        const registry = ERTS.regexPatternRegistry;
        const source = Type.bitstring("ab");

        importPattern(
          buildExported("ab", [Type.atom("export"), Type.atom("caseless")]),
        );

        registry.putImport(
          registry.importKey(
            source,
            Type.list([Type.atom("export"), Type.atom("unicode")]),
          ),
          registry.getImport(
            registry.importKey(
              source,
              Type.list([Type.atom("export"), Type.atom("caseless")]),
            ),
          ),
        );

        const pattern = importPattern(
          buildExported("ab", [Type.atom("export"), Type.atom("unicode")]),
        );

        assert.deepEqual(
          Erlang_Re["run/3"](Type.bitstring("AB"), pattern, Type.list()),
          Type.atom("nomatch"),
        );
      });

      // No two sources share an import key, so the earlier import is stored
      // under the key of another source by hand
      it("raises on a source that shares the import key of an earlier import", () => {
        const registry = ERTS.regexPatternRegistry;
        const options = Type.list([Type.atom("export")]);

        importPattern(buildExported("ab", [Type.atom("export")]));

        registry.putImport(
          registry.importKey(Type.bitstring("("), options),
          registry.getImport(registry.importKey(Type.bitstring("ab"), options)),
        );

        assertBoxedError(
          () => importPattern(buildExported("(", [Type.atom("export")])),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not an exported regular expression"),
        );
      });

      // The server imports from the blobs and ignores the source
      it("raises again on a repeated import of a tampered source", () => {
        const exported = buildExported("(", [Type.atom("export")]);

        for (let attempt = 0; attempt < 2; attempt++) {
          assertBoxedError(
            () => importPattern(exported),
            "ArgumentError",
            buildArgumentErrorMsg(1, "not an exported regular expression"),
          );
        }
      });
    });

    it("raises ArgumentError on non-tuple term", () => {
      assertBoxedError(
        () => importPattern(Type.atom("foo")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an exported regular expression"),
      );
    });

    it("raises ArgumentError on wrong tuple tag", () => {
      const exported = buildExported("ab", [Type.atom("export")]);
      const tampered = Type.tuple(
        Type.tupleToArray(exported).with(0, Type.atom("bad")),
      );

      assertBoxedError(
        () => importPattern(tampered),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an exported regular expression"),
      );
    });

    it("raises ArgumentError on wrong tuple size", () => {
      const exported = buildExported("ab", [Type.atom("export")]);
      const truncated = Type.tuple(Type.tupleToArray(exported).slice(0, 4));

      assertBoxedError(
        () => importPattern(truncated),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an exported regular expression"),
      );
    });

    it("raises ArgumentError on tampered header magic", () => {
      const exported = buildExported("ab", [Type.atom("export")]);
      const tampered = Type.tuple(
        Type.tupleToArray(exported).with(
          1,
          Bitstring.fromBytes([
            ...[..."XX-PCRE2"].map((char) => char.charCodeAt(0)),
            0,
            0,
            0,
            0,
            0,
            0,
          ]),
        ),
      );

      assertBoxedError(
        () => importPattern(tampered),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an exported regular expression"),
      );
    });

    it("raises ArgumentError on truncated header", () => {
      const exported = buildExported("ab", [Type.atom("export")]);
      const tampered = Type.tuple(
        Type.tupleToArray(exported).with(1, Type.bitstring("re-PCRE2")),
      );

      assertBoxedError(
        () => importPattern(tampered),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an exported regular expression"),
      );
    });

    it("raises ArgumentError on tampered code blob", () => {
      const exported = exportPattern("ab");
      const tampered = Type.tuple(
        Type.tupleToArray(exported).with(4, Bitstring.fromBytes([1, 2, 3])),
      );

      assertBoxedError(
        () => importPattern(tampered),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an exported regular expression"),
      );
    });

    it("raises ArgumentError on another node's pattern with a wrong checksum", () => {
      const exported = buildExported("ab", [Type.atom("export")]);
      const bytes = Bitstring.toBytes(Type.tupleGet(exported, 1)).slice();
      bytes[11] ^= 1;

      const tampered = Type.tuple(
        Type.tupleToArray(exported).with(1, Bitstring.fromBytes(bytes)),
      );

      assertBoxedError(
        () => importPattern(tampered),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an exported regular expression"),
      );
    });

    it("raises ArgumentError on another node's pattern with a code that isn't a binary", () => {
      const exported = buildExported("ab", [Type.atom("export")]);
      const tampered = Type.tuple(
        Type.tupleToArray(exported).with(4, Type.atom("abc")),
      );

      assertBoxedError(
        () => importPattern(tampered),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an exported regular expression"),
      );
    });

    it("error frame carries args and error_info", () => {
      const exportedPattern = Type.atom("abc");

      let caught;

      try {
        importPattern(exportedPattern);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "import",
          arityOrArgs: Type.list([exportedPattern]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });
  });

  // Client-only: the server always has the regex engine. Here the engine's script sets it, so a
  // page whose script isn't in has none.
  describe("with no regex engine loaded", () => {
    const ref = Type.reference(
      ERTS.nodeTable.CLIENT_NODE,
      ERTS.nodeTable.clientCreation,
      [3, 2, 1],
    );

    // A pattern from the server, built on first use
    const unbuiltPattern = Type.tuple([
      Type.atom("re_pattern"),
      Type.integer(0),
      Type.integer(0),
      Type.integer(0),
      ref,
    ]);

    let originalEngine;

    const assertMissingEngine = (fun) =>
      assert.throws(
        fun,
        HologramRuntimeError,
        "The regex engine is not loaded",
      );

    beforeEach(() => {
      originalEngine = ERTS.regex;
      ERTS.regex = null;

      ERTS.regexPatternRegistry.clear();

      ERTS.regexPatternRegistry.putUnbuilt(
        ref,
        () => ERTS.regex.entryFromParsed(Type.list(), "a"),
        "a",
      );
    });

    afterEach(() => {
      ERTS.regex = originalEngine;
      ERTS.regexPatternRegistry.clear();
    });

    it("compile/1 raises the missing engine's error", () => {
      assertMissingEngine(() => Erlang_Re["compile/1"](Type.bitstring("a")));
    });

    it("compile/2 raises the missing engine's error", () => {
      assertMissingEngine(() =>
        Erlang_Re["compile/2"](Type.bitstring("a"), Type.list()),
      );
    });

    it("import/1 raises the missing engine's error, not an ArgumentError", () => {
      const header = Bitstring.fromBytes([
        ...[..."re-PCRE2"].map((char) => char.charCodeAt(0)),
        207,
        31,
        115,
        169,
        1,
        0,
      ]);

      const exported = Type.tuple([
        Type.atom("re_exported_pattern"),
        header,
        Type.bitstring("a"),
        Type.list([Type.atom("export")]),
        Type.bitstring("S2RP"),
      ]);

      assertMissingEngine(() => Erlang_Re["import/1"](exported));
    });

    it("import/1 raises the missing engine's error on a client-exported pattern", () => {
      const exported = Type.tuple([
        Type.atom("re_exported_pattern"),
        Bitstring.fromText("re-PCRE2\0\0\0\0\0\0"),
        Type.bitstring("a"),
        Type.list([Type.atom("export")]),
        Bitstring.fromText('S2RP0001"a"'),
      ]);

      assertMissingEngine(() => Erlang_Re["import/1"](exported));
    });

    it("inspect/2 raises the missing engine's error on a pattern not built yet", () => {
      assertMissingEngine(() =>
        Erlang_Re["inspect/2"](unbuiltPattern, Type.atom("namelist")),
      );
    });

    it("run/2 raises the missing engine's error on a pattern not built yet", () => {
      assertMissingEngine(() =>
        Erlang_Re["run/2"](Type.bitstring("a"), unbuiltPattern),
      );
    });

    it("run/3 raises the missing engine's error on a pattern not built yet", () => {
      assertMissingEngine(() =>
        Erlang_Re["run/3"](Type.bitstring("a"), unbuiltPattern, Type.list()),
      );
    });

    it("run/3 raises the missing engine's error on a pattern given as text", () => {
      assertMissingEngine(() =>
        Erlang_Re["run/3"](
          Type.bitstring("a"),
          Type.bitstring("a"),
          Type.list(),
        ),
      );
    });

    it("run/3 matches a pattern that failed to build once the engine is loaded", () => {
      const run = () =>
        Erlang_Re["run/3"](Type.bitstring("a"), unbuiltPattern, Type.list());

      assertMissingEngine(run);

      ERTS.regex = originalEngine;

      assertMatchResult(run(), [[0, 1]]);
    });
  });

  // Client-only: the server always has the regex compiler.
  describe("without the regex compiler loaded", () => {
    let originalCompiler;

    const assertMissingCompiler = (fun) =>
      assert.throws(
        fun,
        HologramRuntimeError,
        "The regex compiler is not loaded",
      );

    beforeEach(() => {
      originalCompiler = ERTS.regexCompiler;
    });

    afterEach(() => {
      ERTS.regexCompiler = originalCompiler;
    });

    it("compile/2 raises the missing compiler's error on a binary pattern", () => {
      ERTS.regexCompiler = null;

      assertMissingCompiler(() =>
        Erlang_Re["compile/2"](Type.bitstring("a"), Type.list()),
      );
    });

    it("compile/2 raises the missing compiler's error on a char data pattern", () => {
      ERTS.regexCompiler = null;

      assertMissingCompiler(() =>
        Erlang_Re["compile/2"](
          Type.charlist("a"),
          Type.list([Type.atom("unicode")]),
        ),
      );
    });

    it("import/1 raises the missing compiler's error on a server-exported pattern", () => {
      ERTS.regexPatternRegistry.clear();
      ERTS.regexCompiler = null;

      const code = Type.bitstring("S2RP");

      const exported = Type.tuple([
        Type.atom("re_exported_pattern"),
        serverHeader(code),
        Type.bitstring("a"),
        Type.list([Type.atom("export")]),
        code,
      ]);

      assertMissingCompiler(() => Erlang_Re["import/1"](exported));
    });

    it("import/1 raises the missing compiler's error on a client-exported pattern of another version", () => {
      const code = Bitstring.fromText('S2RP0000"a"');

      const exported = Type.tuple([
        Type.atom("re_exported_pattern"),
        ERTS.regex.clientHeader(code),
        Type.bitstring("a"),
        Type.list([Type.atom("export")]),
        code,
      ]);

      ERTS.regexPatternRegistry.clear();
      ERTS.regexCompiler = null;

      assertMissingCompiler(() => Erlang_Re["import/1"](exported));
    });

    it("import/1 imports a client-exported pattern", () => {
      const exported = exportPattern("a");

      ERTS.regexPatternRegistry.clear();
      ERTS.regexCompiler = null;

      assertRePattern(Erlang_Re["import/1"](exported), 0, 0, 0);
    });

    it("run/3 raises the missing compiler's error on a pattern given as text", () => {
      ERTS.regexCompiler = null;

      for (const options of [Type.list(), Type.list([Type.atom("unicode")])]) {
        assertMissingCompiler(() =>
          Erlang_Re["run/3"](Type.bitstring("a"), Type.bitstring("a"), options),
        );
      }
    });

    it("run/3 matches a compiled pattern", () => {
      const compiled = Erlang_Re["compile/2"](Type.bitstring("a"), Type.list());
      ERTS.regexCompiler = null;

      assertMatchResult(
        Erlang_Re["run/3"](
          Type.bitstring("a"),
          Type.tupleGet(compiled, 1),
          Type.list(),
        ),
        [[0, 1]],
      );
    });
  });

  describe("inspect/2", () => {
    const inspect = Erlang_Re["inspect/2"];

    it("returns an empty namelist without named groups", () => {
      const compiled = compilePattern("(a)(b)");

      assert.deepEqual(
        inspect(compiled, Type.atom("namelist")),
        Type.tuple([Type.atom("namelist"), Type.list([])]),
      );
    });

    it("returns group names sorted by byte order", () => {
      const compiled = compilePattern("(?<zz>a)(?<aa>b)(?<mm>c)");

      assert.deepEqual(
        inspect(compiled, Type.atom("namelist")),
        Type.tuple([
          Type.atom("namelist"),
          Type.list([
            Type.bitstring("aa"),
            Type.bitstring("mm"),
            Type.bitstring("zz"),
          ]),
        ]),
      );
    });

    it("deduplicates names with the dupnames option", () => {
      const compiled = compilePattern("(?<x>a)|(?<x>b)", [
        Type.atom("dupnames"),
      ]);

      assert.deepEqual(
        inspect(compiled, Type.atom("namelist")),
        Type.tuple([Type.atom("namelist"), Type.list([Type.bitstring("x")])]),
      );
    });

    it("returns unicode group names", () => {
      const compiled = compilePattern("(?<héé>a)", [Type.atom("unicode")]);

      assert.deepEqual(
        inspect(compiled, Type.atom("namelist")),
        Type.tuple([Type.atom("namelist"), Type.list([Type.bitstring("héé")])]),
      );
    });

    it("raises ArgumentError on non-tuple pattern", () => {
      assertBoxedError(
        () => inspect(Type.atom("foo"), Type.atom("namelist")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a compiled regular expression"),
      );
    });

    it("raises ArgumentError on exported pattern", () => {
      const exported = exportPattern("ab");

      assertBoxedError(
        () => inspect(exported, Type.atom("namelist")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a compiled regular expression"),
      );
    });

    it("raises ArgumentError on unknown pattern reference", () => {
      const rePattern = Type.tuple([
        Type.atom("re_pattern"),
        Type.integer(0),
        Type.integer(0),
        Type.integer(0),
        Erlang["make_ref/0"](),
      ]);

      assertBoxedError(
        () => inspect(rePattern, Type.atom("namelist")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a compiled regular expression"),
      );
    });

    it("raises ArgumentError on invalid item", () => {
      const compiled = compilePattern("ab");

      assertBoxedError(
        () => inspect(compiled, Type.atom("foo")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a valid item"),
      );
    });

    it("raises ArgumentError on bad pattern before bad item", () => {
      assertBoxedError(
        () => inspect(Type.atom("foo"), Type.atom("bar")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a compiled regular expression"),
      );
    });

    it("error frame carries args and error_info", () => {
      const compiledPattern = compilePattern("ab");
      const item = Type.atom("foo");

      let caught;

      try {
        inspect(compiledPattern, item);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "inspect",
          arityOrArgs: Type.list([compiledPattern, item]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });
  });

  describe("run/2", () => {
    it("matches with default options", () => {
      const result = Erlang_Re["run/2"](
        Type.bitstring("abbc"),
        Type.bitstring("b+"),
      );

      assert.deepEqual(
        result,
        Type.tuple([
          Type.atom("match"),
          Type.list([Type.tuple([Type.integer(1), Type.integer(2)])]),
        ]),
      );
    });

    it("returns nomatch without a match", () => {
      const result = Erlang_Re["run/2"](
        Type.bitstring("x"),
        Type.bitstring("b+"),
      );

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("error frame carries run/3 args on a char data failure with a unicode compiled pattern", () => {
      const compiledPattern = compilePattern("a", [Type.atom("unicode")]);
      const subject = Type.list([Type.integer(0xd800)]);

      let caught;

      try {
        Erlang_Re["run/2"](subject, compiledPattern);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, compiledPattern, Type.list()]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("error frame carries run/2 args and error_info on a non-iodata subject", () => {
      const subject = Type.atom("abc");
      const pattern = Type.bitstring("a");

      let caught;

      try {
        Erlang_Re["run/2"](subject, pattern);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, pattern]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });

    it("error frame carries run/2 args and error_info on an invalid UTF-8 binary subject with a unicode compiled pattern", () => {
      const compiledPattern = compilePattern("a", [Type.atom("unicode")]);
      const subject = Bitstring.fromBytes([255]);

      let caught;

      try {
        Erlang_Re["run/2"](subject, compiledPattern);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, compiledPattern]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });
  });

  describe("run/3", () => {
    const run = (subject, pattern, opts = []) =>
      Erlang_Re["run/3"](subject, pattern, Type.list(opts));

    // Asserts an {:error, {:compile, {message, position}}} result.
    const assertCompileErrorResult = (result, message, position) => {
      assert.deepEqual(
        result,
        Type.tuple([
          Type.atom("error"),
          Type.tuple([
            Type.atom("compile"),
            Type.tuple([Type.charlist(message), Type.integer(position)]),
          ]),
        ]),
      );
    };

    const assertGlobalMatchResult = (result, matchesIndexPairs) => {
      assert.deepEqual(
        result,
        Type.tuple([
          Type.atom("match"),
          Type.list(
            matchesIndexPairs.map((indexPairs) =>
              Type.list(
                indexPairs.map(([start, length]) =>
                  Type.tuple([Type.integer(start), Type.integer(length)]),
                ),
              ),
            ),
          ),
        ]),
      );
    };

    // Asserts an ArgumentError with the plain "argument error" message.
    const assertPlainRunError = (callable) =>
      assertBoxedError(callable, "ArgumentError", "argument error");

    // Asserts an ArgumentError with a positional argument message.
    const assertRunError = (callable, index, message) =>
      assertBoxedError(
        callable,
        "ArgumentError",
        buildArgumentErrorMsg(index, message),
      );

    const captureOption = (valueSpec, type) =>
      type === undefined
        ? Type.tuple([Type.atom("capture"), valueSpec])
        : Type.tuple([Type.atom("capture"), valueSpec, Type.atom(type)]);

    const limitOption = (tag, limit) =>
      Type.tuple([Type.atom(tag), Type.integer(limit)]);

    const offsetOption = (offset) =>
      Type.tuple([Type.atom("offset"), Type.integer(offset)]);

    it("matches with a raw binary pattern", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("b+"));

      assertMatchResult(result, [[1, 2]]);
    });

    it("matches with a raw charlist pattern", () => {
      const result = run(Type.bitstring("abbc"), Type.charlist("b+"));

      assertMatchResult(result, [[1, 2]]);
    });

    it("matches with a compiled pattern", () => {
      const result = run(Type.bitstring("abbc"), compilePattern("b+"));

      assertMatchResult(result, [[1, 2]]);
    });

    it("matches at the leftmost position", () => {
      const result = run(Type.bitstring("abbb"), Type.bitstring("b+"));

      assertMatchResult(result, [[1, 3]]);
    });

    it("matches on the interpreter route", () => {
      const result = run(Type.bitstring("abc"), Type.bitstring("b\\Kc"));

      assertMatchResult(result, [[2, 1]]);
    });

    it("matches an iodata subject", () => {
      const subject = Type.improperList([
        Type.bitstring("ab"),
        Type.bitstring("bc"),
      ]);

      const result = run(subject, Type.bitstring("b+"));

      assertMatchResult(result, [[1, 2]]);
    });

    it("matches an empty pattern on an empty subject", () => {
      const result = run(Type.bitstring(""), Type.bitstring(""));

      assertMatchResult(result, [[0, 0]]);
    });

    it("returns nomatch without a match", () => {
      const result = run(Type.bitstring("abc"), Type.bitstring("x"));

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("returns capture group index tuples", () => {
      const result = run(Type.bitstring("abc"), Type.bitstring("(a)(b)(c)"));

      assertMatchResult(result, [
        [0, 3],
        [0, 1],
        [1, 1],
        [2, 1],
      ]);
    });

    it("returns {-1, 0} for unset group before a set group", () => {
      const result = run(Type.bitstring("b"), Type.bitstring("(a)|(b)"));

      assertMatchResult(result, [
        [0, 1],
        [-1, 0],
        [0, 1],
      ]);
    });

    it("omits trailing unset groups", () => {
      const result = run(
        Type.bitstring("ab"),
        Type.bitstring("(a)(b)(x)?(y)?"),
      );

      assertMatchResult(result, [
        [0, 2],
        [0, 1],
        [1, 1],
      ]);
    });

    it("compiles a raw pattern with compile options", () => {
      const result = run(Type.bitstring("ABC"), Type.bitstring("abc"), [
        Type.atom("caseless"),
      ]);

      assertMatchResult(result, [[0, 3]]);
    });

    it("anchored option matches at the start", () => {
      const result = run(Type.bitstring("abc"), Type.bitstring("a"), [
        Type.atom("anchored"),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("anchored option pins the match to the start", () => {
      const result = run(Type.bitstring("abc"), Type.bitstring("b"), [
        Type.atom("anchored"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("anchored option works with a compiled pattern", () => {
      const result = run(Type.bitstring("abc"), compilePattern("b"), [
        Type.atom("anchored"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("compile-time anchored pattern matches at the start", () => {
      const compiled = compilePattern("b", [Type.atom("anchored")]);

      const result = run(Type.bitstring("bbc"), compiled);

      assertMatchResult(result, [[0, 1]]);
    });

    it("compile-time anchored pattern pins the match", () => {
      const compiled = compilePattern("b", [Type.atom("anchored")]);

      const result = run(Type.bitstring("abc"), compiled);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("the anchored option at compile time finds a match that it misses at run time", () => {
      const anchored = Type.atom("anchored");
      const caseless = Type.atom("caseless");
      const pattern = "(?=a)(?:|b)A";
      const subject = Type.bitstring("ab");

      assertMatchResult(
        run(subject, compilePattern(pattern, [caseless, anchored])),
        [[0, 1]],
      );

      assertMatchResult(
        run(subject, Type.bitstring(pattern), [caseless, anchored]),
        [[0, 1]],
      );

      assert.deepEqual(
        run(subject, compilePattern(pattern, [caseless]), [anchored]),
        Type.atom("nomatch"),
      );
    });

    it("returns byte offsets with the unicode option", () => {
      const result = run(Type.bitstring("éb"), Type.bitstring("b"), [
        Type.atom("unicode"),
      ]);

      assertMatchResult(result, [[2, 1]]);
    });

    it("returns byte offsets past the first 64 characters with the unicode option", () => {
      const result = run(
        Type.bitstring("é".repeat(100) + "b"),
        Type.bitstring("b"),
        [Type.atom("unicode")],
      );

      assertMatchResult(result, [[200, 1]]);
    });

    it("returns byte offsets after a leading byte order mark with the unicode option", () => {
      const subject = Bitstring.fromBytes([0xef, 0xbb, 0xbf, 0x61]);

      const result = run(subject, Type.bitstring("a"), [Type.atom("unicode")]);

      assertMatchResult(result, [[3, 1]]);
    });

    it("decodes the subject with a unicode compiled pattern", () => {
      const compiled = compilePattern("é", [Type.atom("unicode")]);

      const result = run(Type.bitstring("aéb"), compiled);

      assertMatchResult(result, [[1, 2]]);
    });

    it("accepts unicode char data subject", () => {
      const subject = Type.list([Type.integer(233), Type.integer(98)]);

      const result = run(subject, Type.bitstring("b"), [Type.atom("unicode")]);

      assertMatchResult(result, [[2, 1]]);
    });

    it("joins a character split between the binaries of a list", () => {
      const split = Type.list([
        Bitstring.fromBytes([195]),
        Bitstring.fromBytes([169]),
      ]);

      const unicode = Type.atom("unicode");

      const calls = [
        [split, Type.bitstring("é"), [unicode]],
        [split, compilePattern("é", [unicode]), []],
        [split, Type.bitstring("(*UTF)é"), []],
        [Type.bitstring("é"), split, [unicode]],
        [split, split, [unicode]],
      ];

      for (const [subject, pattern, opts] of calls) {
        assertMatchResult(run(subject, pattern, opts), [[0, 2]]);
      }
    });

    it("reads a list subject as UTF-8 bytes when only a UTF verb turns unicode mode on", () => {
      const bytes = [Type.integer(0xc3), Type.integer(0xa9)];

      const subjects = [
        Type.list(bytes),
        Type.list([Type.integer(0xc3), Bitstring.fromBytes([0xa9])]),
        Type.improperList([Type.integer(0xc3), Bitstring.fromBytes([0xa9])]),
      ];

      const patterns = [
        Type.bitstring("(*UTF)^.$"),
        Type.bitstring("(*UTF8)^.$"),
        compilePattern("(*UTF)^.$"),
      ];

      for (const subject of subjects) {
        for (const pattern of patterns) {
          assertMatchResult(run(subject, pattern), [[0, 2]]);

          assertBoxedStrictEqual(
            run(subject, pattern, [captureOption(Type.atom("all"), "binary")]),
            matchTuple([Type.bitstring("é")]),
          );
        }
      }

      const pattern = Type.bitstring("(*UTF)a");

      const subjectWithByteOrderMark = Type.list(
        [0xef, 0xbb, 0xbf, 0x61].map((byte) => Type.integer(byte)),
      );

      assertMatchResult(run(subjectWithByteOrderMark, pattern), [[3, 1]]);

      assertMatchResult(
        run(Type.list([...bytes, Type.integer(0x61)]), pattern, [
          offsetOption(2),
        ]),
        [[2, 1]],
      );
    });

    it("reads a list subject as code points when a UTF verb is given with the unicode option", () => {
      const subject = Type.list([Type.integer(0xe9)]);
      const unicode = Type.atom("unicode");

      assertMatchResult(run(subject, Type.bitstring("(*UTF)^.$"), [unicode]), [
        [0, 2],
      ]);

      assertMatchResult(run(subject, compilePattern("(*UTF)^.$", [unicode])), [
        [0, 2],
      ]);
    });

    it("caseless unicode matches a literal across a folding class", () => {
      // The subject is long s, which folds together with S and s
      const result = run(Type.bitstring("ſ"), Type.bitstring("s"), [
        Type.atom("caseless"),
        Type.atom("unicode"),
      ]);

      assertMatchResult(result, [[0, 2]]);
    });

    it("caseless unicode matches a literal across a folding class when interpreted", () => {
      // The subject is long s, which folds together with S and s
      const result = run(
        Type.bitstring("ſ"),
        Type.bitstring("(*LIMIT_MATCH=1000)s"),
        [Type.atom("caseless"), Type.atom("unicode")],
      );

      assertMatchResult(result, [[0, 2]]);
    });

    it("caseless unicode matches a range across a folding class", () => {
      // The subject is the Kelvin sign, which folds together with K and k
      const result = run(Type.bitstring("K"), Type.bitstring("[f-m]"), [
        Type.atom("caseless"),
        Type.atom("unicode"),
      ]);

      assertMatchResult(result, [[0, 3]]);
    });

    it("caseless unicode matches a range across a folding class when interpreted", () => {
      // The subject is the Kelvin sign, which folds together with K and k
      const result = run(
        Type.bitstring("K"),
        Type.bitstring("(*LIMIT_MATCH=1000)[f-m]"),
        [Type.atom("caseless"), Type.atom("unicode")],
      );

      assertMatchResult(result, [[0, 3]]);
    });

    it("caseless unicode does not match a char that folds only to itself", () => {
      // The subject is dotless i, which neither I nor i folds to
      const result = run(Type.bitstring("ı"), Type.bitstring("I"), [
        Type.atom("caseless"),
        Type.atom("unicode"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("caseless unicode does not match a char that folds only to itself when interpreted", () => {
      // The subject is dotless i, which neither I nor i folds to
      const result = run(
        Type.bitstring("ı"),
        Type.bitstring("(*LIMIT_MATCH=1000)I"),
        [Type.atom("caseless"), Type.atom("unicode")],
      );

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("caseless unicode matches a backreference across a folding class", () => {
      // The second subject char is the Kelvin sign, which folds together
      // with K and k
      const result = run(Type.bitstring("kK"), Type.bitstring("(k)\\1"), [
        Type.atom("caseless"),
        Type.atom("unicode"),
      ]);

      assertMatchResult(result, [
        [0, 4],
        [0, 1],
      ]);
    });

    it("caseless unicode matches a backreference across a folding class when interpreted", () => {
      // The second subject char is the Kelvin sign, which folds together
      // with K and k
      const result = run(
        Type.bitstring("kK"),
        Type.bitstring("(*LIMIT_MATCH=1000)(k)\\1"),
        [Type.atom("caseless"), Type.atom("unicode")],
      );

      assertMatchResult(result, [
        [0, 4],
        [0, 1],
      ]);
    });

    it("caseless unicode keeps \\w fold-free", () => {
      // The subject is long s, which folds together with S and s
      const result = run(Type.bitstring("ſ"), Type.bitstring("\\w"), [
        Type.atom("caseless"),
        Type.atom("unicode"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("caseless unicode keeps a word boundary fold-free", () => {
      // The subject ends with long s, which folds together with S and s
      const result = run(Type.bitstring("aſ"), Type.bitstring("a\\b"), [
        Type.atom("caseless"),
        Type.atom("unicode"),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("caseless unicode keeps a shorthand class member fold-free", () => {
      // The subject is long s, which folds together with S and s
      const result = run(Type.bitstring("ſ"), Type.bitstring("[\\w]"), [
        Type.atom("caseless"),
        Type.atom("unicode"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("caseless unicode keeps a POSIX class member fold-free", () => {
      // The subject is long s, which folds together with S and s
      const result = run(Type.bitstring("ſ"), Type.bitstring("[[:alpha:]]"), [
        Type.atom("caseless"),
        Type.atom("unicode"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("matches a literal digit after an atomic group", () => {
      const result = run(Type.bitstring("a1"), Type.bitstring("(?>a)1"), []);

      assertMatchResult(result, [[0, 2]]);
    });

    it("matches a literal digit after an atomic group when interpreted", () => {
      const result = run(
        Type.bitstring("a1"),
        Type.bitstring("(*LIMIT_MATCH=1000)(?>a)1"),
        [],
      );

      assertMatchResult(result, [[0, 2]]);
    });

    it("matches a literal digit after a numeric backreference", () => {
      const result = run(
        Type.bitstring("aa1"),
        Type.bitstring("(a)\\g{1}1"),
        [],
      );

      assertMatchResult(result, [
        [0, 3],
        [0, 1],
      ]);
    });

    it("matches a literal digit after a numeric backreference when interpreted", () => {
      const result = run(
        Type.bitstring("aa1"),
        Type.bitstring("(*LIMIT_MATCH=1000)(a)\\g{1}1"),
        [],
      );

      assertMatchResult(result, [
        [0, 3],
        [0, 1],
      ]);
    });

    it("keeps \\K applied from inside an option scope", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("(?i)a\\Kb"), []);

      assertMatchResult(result, [[1, 1]]);
    });

    it("accepts the obsolete LIMIT_RECURSION limit verb", () => {
      const result = run(
        Type.bitstring("ab"),
        Type.bitstring("(*LIMIT_RECURSION=1000)a+b"),
        [],
      );

      assertMatchResult(result, [[0, 2]]);
    });

    it("matches with a backreference to a fixed-length group in a lookbehind", () => {
      const result = run(
        Type.bitstring("aax"),
        Type.bitstring("(a{2})x(?<=\\1x)"),
        [],
      );

      assertMatchResult(result, [
        [0, 3],
        [0, 2],
      ]);
    });

    it("matches with a backreference to a fixed-length group in a lookbehind when interpreted", () => {
      const result = run(
        Type.bitstring("aax"),
        Type.bitstring("(*LIMIT_MATCH=1000)(a{2})x(?<=\\1x)"),
        [],
      );

      assertMatchResult(result, [
        [0, 3],
        [0, 2],
      ]);
    });

    it("matches with a subroutine call to a fixed-length group in a lookbehind", () => {
      const result = run(
        Type.bitstring("aaxaa"),
        Type.bitstring("(a{2})x(?<=(?1)x)"),
        [],
      );

      assertMatchResult(result, [
        [0, 3],
        [0, 2],
      ]);
    });

    it("matches with a subroutine call to a fixed-length group in a lookbehind when interpreted", () => {
      const result = run(
        Type.bitstring("aaxaa"),
        Type.bitstring("(*LIMIT_MATCH=1000)(a{2})x(?<=(?1)x)"),
        [],
      );

      assertMatchResult(result, [
        [0, 3],
        [0, 2],
      ]);
    });

    it("matches a subroutine call with the options where the group is written", () => {
      const result = run(
        Type.bitstring("aaa-Aaa"),
        Type.bitstring("(\\w+)-(?U:(?1))"),
        [],
      );

      assertMatchResult(result, [
        [0, 7],
        [0, 3],
      ]);
    });

    it("matches a subroutine call in a case-sensitive group to a caseless one", () => {
      const result = run(
        Type.bitstring("AA"),
        Type.bitstring("(a)(?-i:(?1))"),
        [Type.atom("caseless")],
      );

      assertMatchResult(result, [
        [0, 2],
        [0, 1],
      ]);
    });

    it("matches recursion with the options of the whole pattern", () => {
      const result = run(
        Type.bitstring("aA"),
        Type.bitstring("a(?i:(?R)?)"),
        [],
      );

      assertMatchResult(result, [[0, 1]]);
    });

    it("doesn't give back to a repeat before an atomic group that PCRE2 forgets it entered", () => {
      const result = run(
        Type.bitstring("aa"),
        Type.bitstring("a*(?>b?|c)a"),
        [],
      );

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("doesn't give back to a repeat before a possessive group that PCRE2 forgets it entered", () => {
      const result = run(
        Type.bitstring("aa"),
        Type.bitstring("a*(?:b?|c)?+a"),
        [],
      );

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("matches with a long fixed-length lookbehind", () => {
      const result = run(
        Type.bitstring("x".repeat(300) + "y"),
        Type.bitstring("(?<=x{300})y"),
        [],
      );

      assertMatchResult(result, [[300, 1]]);
    });

    it("matches with a long fixed-length lookbehind when interpreted", () => {
      const result = run(
        Type.bitstring("x".repeat(300) + "y"),
        Type.bitstring("(*LIMIT_MATCH=10000000)(?<=x{300})y"),
        [],
      );

      assertMatchResult(result, [[300, 1]]);
    });

    it("defaults the capture type to index", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("a(b+)"), [
        captureOption(Type.atom("all")),
      ]);

      assertMatchResult(result, [
        [0, 3],
        [1, 2],
      ]);
    });

    it("captures all with the binary type", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("a(b+)"), [
        captureOption(Type.atom("all"), "binary"),
      ]);

      assert.deepEqual(
        result,
        matchTuple([
          Bitstring.fromBytes([97, 98, 98]),
          Bitstring.fromBytes([98, 98]),
        ]),
      );
    });

    it("captures all with the list type", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("a(b+)"), [
        captureOption(Type.atom("all"), "list"),
      ]);

      assert.deepEqual(
        result,
        matchTuple([Type.charlist("abb"), Type.charlist("bb")]),
      );
    });

    it("returns UTF-8 binaries with the binary type in unicode mode", () => {
      const result = run(Type.bitstring("aéb"), Type.bitstring("(éb)"), [
        Type.atom("unicode"),
        captureOption(Type.atom("all"), "binary"),
      ]);

      assert.deepEqual(
        result,
        matchTuple([Type.bitstring("éb"), Type.bitstring("éb")]),
      );
    });

    it("returns the bytes of a part of a character with the binary type in unicode mode", () => {
      const result = run(
        Type.bitstring("aéb"),
        Type.bitstring("(a\\C)(\\Cb)"),
        [Type.atom("unicode"), captureOption(Type.atom("all"), "binary")],
      );

      assert.deepEqual(
        result,
        matchTuple([
          Type.bitstring("aéb"),
          Bitstring.fromBytes([97, 195]),
          Bitstring.fromBytes([169, 98]),
        ]),
      );
    });

    it("returns raw bytes with the binary type in byte mode", () => {
      const result = run(
        Bitstring.fromBytes([97, 233]),
        Bitstring.fromBytes([233]),
        [captureOption(Type.atom("all"), "binary")],
      );

      assert.deepEqual(result, matchTuple([Bitstring.fromBytes([233])]));
    });

    it("returns the whole subject with the binary type in byte mode", () => {
      const subject = Bitstring.fromBytes([233, 0, 255]);

      const result = run(subject, Type.bitstring(".+"), [
        captureOption(Type.atom("all"), "binary"),
      ]);

      assert.deepEqual(
        result,
        matchTuple([Bitstring.fromBytes([233, 0, 255])]),
      );
    });

    it("returns the UTF-8 bytes of a text subject with the binary type in byte mode", () => {
      const result = run(Type.bitstring("aéb"), Bitstring.fromBytes([0xa9]), [
        captureOption(Type.atom("all"), "binary"),
      ]);

      assert.deepEqual(result, matchTuple([Bitstring.fromBytes([0xa9])]));
    });

    it("returns raw bytes of an iodata subject with the binary type in byte mode", () => {
      const subject = Type.list([
        Bitstring.fromBytes([97]),
        Bitstring.fromBytes([233, 98]),
      ]);

      const result = run(subject, Type.bitstring("[^a]+"), [
        captureOption(Type.atom("all"), "binary"),
      ]);

      assert.deepEqual(result, matchTuple([Bitstring.fromBytes([233, 98])]));
    });

    it("returns code points with the list type in unicode mode", () => {
      const result = run(Type.bitstring("a😀"), Type.bitstring("(😀)"), [
        Type.atom("unicode"),
        captureOption(Type.atom("all"), "list"),
      ]);

      assert.deepEqual(
        result,
        matchTuple([
          Type.list([Type.integer(128_512)]),
          Type.list([Type.integer(128_512)]),
        ]),
      );
    });

    it("returns a tuple for a part of a character with the list type in unicode mode", () => {
      const result = run(
        Type.bitstring("aéb"),
        Type.bitstring("(a\\C)(\\Cb)"),
        [Type.atom("unicode"), captureOption(Type.atom("all"), "list")],
      );

      assert.deepEqual(
        result,
        matchTuple([
          Type.list([Type.integer(97), Type.integer(233), Type.integer(98)]),
          Type.tuple([
            Type.atom("incomplete"),
            Type.list([Type.integer(97)]),
            Bitstring.fromBytes([195]),
          ]),
          Type.tuple([
            Type.atom("error"),
            Type.list(),
            Bitstring.fromBytes([169, 98]),
          ]),
        ]),
      );
    });

    it("returns an empty list for an empty capture inside a character with the list type in unicode mode", () => {
      const result = run(Type.bitstring("éa"), Type.bitstring("\\C()\\Ca"), [
        Type.atom("unicode"),
        captureOption(Type.atom("all"), "list"),
      ]);

      assert.deepEqual(
        result,
        matchTuple([
          Type.list([Type.integer(233), Type.integer(97)]),
          Type.list(),
        ]),
      );
    });

    it("returns bytes with the list type in byte mode", () => {
      const result = run(
        Bitstring.fromBytes([97, 233]),
        Bitstring.fromBytes([233]),
        [captureOption(Type.atom("all"), "list")],
      );

      assert.deepEqual(result, matchTuple([Type.list([Type.integer(233)])]));
    });

    it("returns bytes with the list type when only a UTF verb turns unicode mode on", () => {
      const compiled = compilePattern("(*UTF)é");
      const global = Type.atom("global");

      const byteList = (bytes) =>
        Type.list(bytes.map((byte) => Type.integer(byte)));

      const assertCaptured = (subject, pattern, opts, expected) => {
        const result = run(subject, pattern, [
          captureOption(Type.atom("all"), "list"),
          ...opts,
        ]);

        assert.deepEqual(result, matchTuple(expected));
      };

      assertCaptured(
        Type.bitstring("aé😀"),
        Type.bitstring("(*UTF)é(.)"),
        [],
        [
          byteList([195, 169, 240, 159, 152, 128]),
          byteList([240, 159, 152, 128]),
        ],
      );

      assertCaptured(Type.bitstring("é"), compiled, [], [byteList([195, 169])]);

      assertCaptured(
        Type.list([Type.bitstring("a"), Type.bitstring("é")]),
        Type.bitstring("(*UTF)é"),
        [],
        [byteList([195, 169])],
      );

      for (const pattern of [Type.bitstring("(*UTF)é"), compiled]) {
        assertCaptured(
          Type.bitstring("éaé"),
          pattern,
          [global],
          [
            Type.list([byteList([195, 169])]),
            Type.list([byteList([195, 169])]),
          ],
        );
      }

      assertCaptured(
        Type.bitstring("é"),
        Type.bitstring("(*UTF)\\C"),
        [],
        [byteList([195])],
      );

      assertCaptured(
        Type.bitstring("é"),
        Type.bitstring("(*UTF)\\C"),
        [global],
        [Type.list([byteList([195])]), Type.list([byteList([169])])],
      );

      assertCaptured(
        Type.bitstring("aéb"),
        Type.bitstring("(*UTF)(a\\C)(\\Cb)"),
        [],
        [
          byteList([97, 195, 169, 98]),
          byteList([97, 195]),
          byteList([169, 98]),
        ],
      );
    });

    it("returns code points with the list type when a UTF verb is given with the unicode option", () => {
      const capture = captureOption(Type.atom("all"), "list");
      const compiled = compilePattern("(*UTF)é", [Type.atom("unicode")]);
      const expected = Type.list([Type.integer(233)]);
      const subject = Type.bitstring("é");

      assert.deepEqual(
        run(subject, compiled, [capture]),
        matchTuple([expected]),
      );

      assert.deepEqual(
        run(subject, compiled, [Type.atom("global"), capture]),
        matchTuple([Type.list([expected])]),
      );

      assert.deepEqual(
        run(subject, Type.bitstring("(*UTF)é"), [
          Type.atom("unicode"),
          capture,
        ]),
        matchTuple([expected]),
      );
    });

    it("captures only the full match with the first spec", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("a(b+)"), [
        captureOption(Type.atom("first")),
      ]);

      assertMatchResult(result, [[0, 3]]);
    });

    it("captures the full match binary with the first spec", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("a(b+)"), [
        captureOption(Type.atom("first"), "binary"),
      ]);

      assert.deepEqual(result, matchTuple([Bitstring.fromBytes([97, 98, 98])]));
    });

    it("returns bare match with the none spec", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("a(b+)"), [
        captureOption(Type.atom("none")),
      ]);

      assert.deepEqual(result, Type.atom("match"));
    });

    it("returns bare match with the none spec and a type", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("a(b+)"), [
        captureOption(Type.atom("none"), "binary"),
      ]);

      assert.deepEqual(result, Type.atom("match"));
    });

    it("captures only groups with the all_but_first spec", () => {
      const result = run(Type.bitstring("abc"), Type.bitstring("a(b)(c)"), [
        captureOption(Type.atom("all_but_first")),
      ]);

      assertMatchResult(result, [
        [1, 1],
        [2, 1],
      ]);
    });

    it("returns empty list with the all_but_first spec and no groups", () => {
      const result = run(Type.bitstring("abc"), Type.bitstring("b"), [
        captureOption(Type.atom("all_but_first")),
      ]);

      assert.deepEqual(result, matchTuple([]));
    });

    it("truncates trailing unset groups with the all_but_first spec", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("(a)(b)?(c)?"), [
        captureOption(Type.atom("all_but_first")),
      ]);

      assertMatchResult(result, [
        [0, 1],
        [1, 1],
      ]);
    });

    it("sorts names by byte order with the all_names spec", () => {
      const result = run(
        Type.bitstring("xy"),
        Type.bitstring("(?<b>x)(?<a>y)"),
        [captureOption(Type.atom("all_names"))],
      );

      assertMatchResult(result, [
        [1, 1],
        [0, 1],
      ]);
    });

    it("keeps trailing unset names with the all_names spec", () => {
      const result = run(
        Type.bitstring("x"),
        Type.bitstring("(?<a>x)(?<b>z)?"),
        [captureOption(Type.atom("all_names"))],
      );

      assertMatchResult(result, [
        [0, 1],
        [-1, 0],
      ]);
    });

    it("returns bare match with the all_names spec and no named groups", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("a(b)"), [
        captureOption(Type.atom("all_names")),
      ]);

      assert.deepEqual(result, Type.atom("match"));
    });

    it("collapses duplicate names to the first set group with the all_names spec", () => {
      const result = run(
        Type.bitstring("b"),
        Type.bitstring("(?<n>a)?(?<n>b)?"),
        [Type.atom("dupnames"), captureOption(Type.atom("all_names"))],
      );

      assertMatchResult(result, [[0, 1]]);
    });

    it("captures listed group indices in the given order", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("(a)(b)"), [
        captureOption(Type.list([Type.integer(2), Type.integer(0)])),
      ]);

      assertMatchResult(result, [
        [1, 1],
        [0, 2],
      ]);
    });

    it("treats an out-of-range group index as unset", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("(a)"), [
        captureOption(Type.list([Type.integer(5)])),
      ]);

      assertMatchResult(result, [[-1, 0]]);
    });

    it("treats the maximum group index as unset", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("(a)"), [
        captureOption(Type.list([Type.integer(2_147_483_647)])),
      ]);

      assertMatchResult(result, [[-1, 0]]);
    });

    it("resolves an atom group name", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("(?<foo>b+)"), [
        captureOption(Type.list([Type.atom("foo")])),
      ]);

      assertMatchResult(result, [[1, 2]]);
    });

    it("resolves a binary group name", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("(?<foo>b+)"), [
        captureOption(Type.list([Type.bitstring("foo")])),
      ]);

      assertMatchResult(result, [[1, 2]]);
    });

    it("resolves a charlist group name", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("(?<foo>b+)"), [
        captureOption(Type.list([Type.charlist("foo")])),
      ]);

      assertMatchResult(result, [[1, 2]]);
    });

    it("resolves a nested chardata group name", () => {
      const name = Type.list([
        Type.bitstring("f"),
        Type.list([Type.integer(111), Type.bitstring("o")]),
      ]);

      const result = run(Type.bitstring("abbc"), Type.bitstring("(?<foo>b+)"), [
        captureOption(Type.list([name])),
      ]);

      assertMatchResult(result, [[1, 2]]);
    });

    it("reads a group name given as a list as bytes", () => {
      const assertCaptured = (name, expected) => {
        const result = run(Type.bitstring("a"), Type.bitstring("(?<é>a)"), [
          Type.atom("unicode"),
          captureOption(Type.list([name]), "binary"),
        ]);

        assert.deepEqual(result, matchTuple([Type.bitstring(expected)]));
      };

      const integers = (...values) =>
        values.map((value) => Type.integer(value));

      const first = Bitstring.fromBytes([195]);
      const second = Bitstring.fromBytes([169]);

      assertCaptured(Type.list(integers(195, 169)), "a");
      assertCaptured(Type.list([first, Type.integer(169)]), "a");
      assertCaptured(Type.list([first, second]), "a");
      assertCaptured(Type.improperList([Type.integer(195), second]), "a");
      assertCaptured(Type.list([first]), "");
      assertCaptured(Type.list(integers(233)), "");
      assertCaptured(Type.list([Type.list()]), "");
    });

    it("cuts a group name given as a binary or an atom at the first zero byte", () => {
      const assertCaptured = (name, expected) => {
        const result = run(Type.bitstring("a"), Type.bitstring("(?<é>a)"), [
          Type.atom("unicode"),
          captureOption(Type.list([name]), "binary"),
        ]);

        assert.deepEqual(result, matchTuple([Type.bitstring(expected)]));
      };

      assertCaptured(Bitstring.fromBytes([195, 169, 0, 98]), "a");
      assertCaptured(Bitstring.fromBytes([195, 169, 0, 255]), "a");
      assertCaptured(Bitstring.fromBytes([0, 195, 169]), "");
      assertCaptured(Type.atom("é\0b"), "a");
      assertCaptured(Type.atom("\0é"), "");
    });

    it("cuts a group name given as a list at the first zero byte", () => {
      const assertCaptured = (bytes, expected) => {
        const name = Type.list(bytes.map((byte) => Type.integer(byte)));

        const result = run(Type.bitstring("a"), Type.bitstring("(?<é>a)"), [
          Type.atom("unicode"),
          captureOption(Type.list([name]), "binary"),
        ]);

        assert.deepEqual(result, matchTuple([Type.bitstring(expected)]));
      };

      assertCaptured([195, 169, 0, 98], "a");
      assertCaptured([195, 169, 0, 255], "a");
      assertCaptured([0, 195, 169], "");
    });

    it("treats an unknown group name as unset", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("(?<foo>b+)"), [
        captureOption(Type.list([Type.atom("bar")]), "binary"),
      ]);

      assert.deepEqual(result, matchTuple([Type.bitstring("")]));
    });

    it("treats an invalid UTF-8 binary name as unset", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("(?<foo>b+)"), [
        captureOption(Type.list([Bitstring.fromBytes([255])]), "binary"),
      ]);

      assert.deepEqual(result, matchTuple([Type.bitstring("")]));
    });

    it("resolves a duplicate name to the first set group", () => {
      const result = run(
        Type.bitstring("b"),
        Type.bitstring("(?<n>a)?(?<n>b)?"),
        [Type.atom("dupnames"), captureOption(Type.list([Type.atom("n")]))],
      );

      assertMatchResult(result, [[0, 1]]);
    });

    it("returns bare match with an empty capture list", () => {
      const result = run(Type.bitstring("abbc"), Type.bitstring("a(b+)"), [
        captureOption(Type.list()),
      ]);

      assert.deepEqual(result, Type.atom("match"));
    });

    it("keeps trailing unset groups with a capture list", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("(a)(b)?"), [
        captureOption(Type.list([Type.integer(1), Type.integer(2)])),
      ]);

      assertMatchResult(result, [
        [0, 1],
        [-1, 0],
      ]);
    });

    it("returns nomatch with a capture spec", () => {
      const result = run(Type.bitstring("z"), Type.bitstring("a"), [
        captureOption(Type.atom("first"), "binary"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("uses the last capture option", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("a"), [
        captureOption(Type.atom("none")),
        captureOption(Type.atom("first")),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("keeps the capture type of an earlier capture option in a global run", () => {
      const all = Type.atom("all");
      const first = Type.atom("first");

      const assertCaptured = (captureOptions, expected) => {
        const result = run(Type.bitstring("ab"), Type.bitstring("a"), [
          Type.atom("global"),
          ...captureOptions,
        ]);

        assert.deepEqual(result, matchTuple([Type.list([expected])]));
      };

      assertCaptured(
        [captureOption(all, "list"), captureOption(all)],
        Type.charlist("a"),
      );

      assertCaptured(
        [
          captureOption(all, "binary"),
          captureOption(first),
          captureOption(all),
        ],
        Bitstring.fromBytes([97]),
      );

      assertCaptured(
        [
          captureOption(all, "binary"),
          captureOption(all, "list"),
          captureOption(first),
        ],
        Type.charlist("a"),
      );

      assertCaptured(
        [
          captureOption(all, "binary"),
          captureOption(first, "index"),
          captureOption(all),
        ],
        Type.tuple([Type.integer(0), Type.integer(1)]),
      );
    });

    it("keeps the capture type of an earlier capture option with char data in unicode mode", () => {
      const unicode = Type.atom("unicode");
      const typed = captureOption(Type.atom("all"), "binary");
      const untyped = captureOption(Type.atom("all"));

      const compiled = compilePattern("a", [unicode]);

      const calls = [
        [Type.charlist("ab"), Type.bitstring("a"), [unicode, typed, untyped]],
        [Type.bitstring("ab"), Type.charlist("a"), [unicode, typed, untyped]],
        [Type.charlist("ab"), compiled, [typed, untyped]],
        [
          Type.charlist("ab"),
          Type.bitstring("a"),
          [unicode, captureOption(Type.atom("bogus"), "binary"), untyped],
        ],
      ];

      for (const [subject, pattern, opts] of calls) {
        assert.deepEqual(
          run(subject, pattern, opts),
          matchTuple([Type.bitstring("a")]),
        );
      }
    });

    it("ignores the capture type of an earlier capture option in other runs", () => {
      const unicode = Type.atom("unicode");
      const typed = captureOption(Type.atom("all"), "list");
      const untyped = captureOption(Type.atom("all"));

      const compiled = compilePattern("a", [unicode]);

      const calls = [
        [Type.bitstring("ab"), Type.bitstring("a"), [typed, untyped]],
        [Type.charlist("ab"), Type.bitstring("a"), [typed, untyped]],
        [Type.bitstring("ab"), Type.bitstring("a"), [unicode, typed, untyped]],
        [Type.bitstring("ab"), compiled, [typed, untyped]],
      ];

      for (const [subject, pattern, opts] of calls) {
        assertMatchResult(run(subject, pattern, opts), [[0, 1]]);
      }
    });

    it("takes a bad capture type of an earlier capture option as index with char data in unicode mode", () => {
      const result = run(Type.charlist("ab"), Type.bitstring("a"), [
        Type.atom("unicode"),
        captureOption(Type.atom("all"), "bogus"),
        captureOption(Type.atom("all")),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("applies the capture spec to a compiled pattern", () => {
      const result = run(Type.bitstring("abbc"), compilePattern("a(b+)"), [
        captureOption(Type.atom("all_but_first"), "binary"),
      ]);

      assert.deepEqual(result, matchTuple([Bitstring.fromBytes([98, 98])]));
    });

    it("starts matching at the offset", () => {
      const result = run(Type.bitstring("abab"), Type.bitstring("ab"), [
        offsetOption(1),
      ]);

      assertMatchResult(result, [[2, 2]]);
    });

    it("matches an empty pattern at the end offset", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring(""), [
        offsetOption(2),
      ]);

      assertMatchResult(result, [[2, 0]]);
    });

    it("uses the last offset option", () => {
      const result = run(Type.bitstring("aba"), Type.bitstring("a"), [
        offsetOption(1),
        offsetOption(0),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("^ doesn't match at the offset", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("^b"), [
        offsetOption(1),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("^ matches after a newline before the offset with multiline", () => {
      const result = run(Type.bitstring("ab\ncd"), Type.bitstring("^c"), [
        offsetOption(3),
        Type.atom("multiline"),
      ]);

      assertMatchResult(result, [[3, 1]]);
    });

    it("\\A doesn't match at the offset", () => {
      const result = run(Type.bitstring("aa"), Type.bitstring("\\Aa"), [
        offsetOption(1),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("\\G matches at the offset", () => {
      const result = run(Type.bitstring("aba"), Type.bitstring("\\Ga"), [
        offsetOption(2),
      ]);

      assertMatchResult(result, [[2, 1]]);
    });

    it("a lookbehind sees before the offset", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("(?<=a)b"), [
        offsetOption(1),
      ]);

      assertMatchResult(result, [[1, 1]]);
    });

    it("a lookbehind in another one sees only as far before the offset as the longest one goes back in unicode mode", () => {
      for (const [subject, pattern, offset, opts, expected] of [
        ["abcd", "(?<=(?<=ab)c)d", 3, [], null],
        ["abcd", "(?<=(?<=ab)c)d", 3, ["anchored"], null],
        ["écd", "(?<=(?<=\u00e9)c)d", 3, [], null],
        ["acd", "(?<=\\bc)d", 2, [], [[2, 1]]],
        ["acd", "(?<=\\Bc)d", 2, [], null],
        ["acd", "(?<=(?<!a)c)d", 2, [], [[2, 1]]],
        ["abcdabcd", "(?<=(?<=ab)c)d", 3, [], [[7, 1]]],
      ]) {
        const result = run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("unicode"),
          offsetOption(offset),
          ...opts.map(Type.atom),
        ]);

        if (expected === null) {
          assert.deepEqual(result, Type.atom("nomatch"));
        } else {
          assertMatchResult(result, expected);
        }
      }

      const compiled = compilePattern("(?<=(?<=ab)c)d", [Type.atom("unicode")]);

      for (const pattern of [
        compiled,
        Type.bitstring("(*UTF)(?<=(?<=ab)c)d"),
      ]) {
        assert.deepEqual(
          run(Type.bitstring("abcd"), pattern, [offsetOption(3)]),
          Type.atom("nomatch"),
        );
      }

      // Without unicode mode it sees the whole text
      assertMatchResult(
        run(Type.bitstring("abcd"), Type.bitstring("(?<=(?<=ab)c)d"), [
          offsetOption(3),
        ]),
        [[3, 1]],
      );

      assert.deepEqual(
        run(Type.bitstring("acd"), Type.bitstring("(?<=\\bc)d"), [
          offsetOption(2),
        ]),
        Type.atom("nomatch"),
      );
    });

    it("a lookbehind that never runs counts as the longest one in unicode mode", () => {
      for (const [subject, pattern, offset, opts, expected] of [
        ["abcd", "(?<=(?<=\\bb)c)d", 3, [], null],
        ["abcd", "(?<=(?<=\\bb)c)d|(*F)(?<=xy)", 3, [], [[3, 1]]],
        ["abcd", "(?<=(?<=\\bb)c)d(?:(?<=xy)){0}", 3, [], [[3, 1]]],
        ["abcd", "(?<=(?<=\\bb)c)d(?(DEFINE)(?<=xy))", 3, [], [[3, 1]]],
      ]) {
        const result = run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("unicode"),
          offsetOption(offset),
          ...opts.map(Type.atom),
        ]);

        if (expected === null) {
          assert.deepEqual(result, Type.atom("nomatch"));
        } else {
          assertMatchResult(result, expected);
        }
      }
    });

    it("\\X counts flag halves only as far before the offset as the longest lookbehind goes back in unicode mode", () => {
      for (const [subject, pattern, offset, expected] of [
        ["🇦🇧🇨🇩", "\\X", 4, [[4, 8]]],
        ["🇦🇧🇨🇩", "\\X", 8, [[8, 8]]],
        ["🇦🇧🇨🇩", "\\X|\\b", 4, [[4, 4]]],
        ["🇦🇧🇨🇩", "(?<=..)\\X", 8, [[8, 8]]],
        ["🇦🇧🇨🇩", "..\\X", 4, [[4, 12]]],
      ]) {
        const result = run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("unicode"),
          offsetOption(offset),
        ]);

        assertMatchResult(result, expected);
      }

      for (const [subject, pattern, offset, expected] of [
        ["🇦🇧🇨🇩", "\\X", 4, [[[4, 8]], [[12, 4]]]],
        ["🇦🇧🇨🇩", "\\X|\\bz", 8, [[[8, 4]], [[12, 4]]]],
        ["🇦🇧🇨🇩", "\\X", 0, [[[0, 8]], [[8, 8]]]],
      ]) {
        const result = run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("global"),
          Type.atom("unicode"),
          offsetOption(offset),
        ]);

        assertGlobalMatchResult(result, expected);
      }
    });

    it("\\X reads on from a position inside a cluster", () => {
      for (const [subject, pattern, offset, expected] of [
        ["👩\u200d🔬", "\\X", 4, [[4, 3]]],
        ["👩\u200d🔬", "^\\X", 0, [[0, 11]]],
        ["👩\u200d🔬", "^.\\X", 0, [[0, 7]]],
        ["👩\u200d🔬", "^..\\X", 0, [[0, 11]]],
        ["👩\u200d🔬", "(?<=.)\\X", 4, [[4, 3]]],
        ["👩\u200d🔬", "\\X|\\bz", 4, [[4, 3]]],
        ["👩🏽\u200d🔬", "^.\\X", 0, [[0, 11]]],
      ]) {
        const result = run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("unicode"),
          offsetOption(offset),
        ]);

        assertMatchResult(result, expected);
      }

      const result = run(Type.bitstring("👩\u200d🔬"), Type.bitstring(".\\X"), [
        Type.atom("global"),
        Type.atom("unicode"),
      ]);

      assertGlobalMatchResult(result, [[[0, 7]]]);
    });

    it("accepts invalid UTF-8 that a run with an offset doesn't look back to in unicode mode", () => {
      const multiline = Type.atom("multiline");

      for (const [bytes, pattern, offset, opts, expected] of [
        [[255, 98], "b", 1, [], [[1, 1]]],
        [[255, 98], "^b|\\Zq|\\zq|\\Gb|$q", 1, [], [[1, 1]]],
        [[255, 98], "^b", 1, [multiline], null],
        [[255], "", 1, [], [[1, 0]]],
        [[255, 97, 98], "(?<=a)b", 2, [], [[2, 1]]],
        [[255, 0xc3, 0xa9, 98], "(?<=\u00e9)b", 3, [], [[3, 1]]],
      ]) {
        const result = run(
          Bitstring.fromBytes(bytes),
          Type.bitstring(pattern),
          [Type.atom("unicode"), offsetOption(offset), ...opts],
        );

        if (expected === null) {
          assert.deepEqual(result, Type.atom("nomatch"));
        } else {
          assertMatchResult(result, expected);
        }
      }

      const subject = Bitstring.fromBytes([255, 98]);
      const compiled = compilePattern("b", [Type.atom("unicode")]);

      assertMatchResult(run(subject, compiled, [offsetOption(1)]), [[1, 1]]);
    });

    it("captures text after invalid UTF-8 that a run with an offset doesn't look back to in unicode mode", () => {
      const all = Type.atom("all");
      const global = Type.atom("global");
      const subject = Bitstring.fromBytes([255, 98]);
      const unicode = Type.atom("unicode");

      assertBoxedStrictEqual(
        run(subject, Type.bitstring("b"), [
          unicode,
          offsetOption(1),
          captureOption(all, "binary"),
        ]),
        matchTuple([Type.bitstring("b")]),
      );

      const listOpts = [global, offsetOption(1), captureOption(all, "list")];
      const expected = matchTuple([Type.list([Type.charlist("b")])]);

      assertBoxedStrictEqual(
        run(subject, Type.bitstring("b"), [unicode, ...listOpts]),
        expected,
      );

      assertBoxedStrictEqual(
        run(subject, compilePattern("b", [unicode]), listOpts),
        expected,
      );
    });

    it("global accepts invalid UTF-8 that the first attempt doesn't look back to in unicode mode", () => {
      for (const [offset, expected] of [
        [1, [[[1, 1]]]],
        [2, null],
        [3, null],
      ]) {
        const result = run(
          Bitstring.fromBytes([255, 98]),
          Type.bitstring("b"),
          [Type.atom("global"), Type.atom("unicode"), offsetOption(offset)],
        );

        if (expected === null) {
          assert.deepEqual(result, Type.atom("nomatch"));
        } else {
          assertGlobalMatchResult(result, expected);
        }
      }
    });

    it("accepts invalid UTF-8 that a run with an offset doesn't look back to with a UTF verb pattern", () => {
      for (const [subject, pattern, offset, expected] of [
        [
          Type.list([Type.integer(0xc0), Type.integer(0x80)]),
          "(*UTF)x*",
          2,
          [[2, 0]],
        ],
        [Bitstring.fromBytes([0xc0, 0x80]), "(*UTF)x*", 2, [[2, 0]]],
        [
          Type.list([Type.integer(255), Type.integer(98)]),
          "(*UTF)b",
          1,
          [[1, 1]],
        ],
      ]) {
        const opts = [offsetOption(offset)];

        assertMatchResult(
          run(subject, Type.bitstring(pattern), opts),
          expected,
        );

        assertMatchResult(
          run(subject, compilePattern(pattern), opts),
          expected,
        );
      }
    });

    it("global looks back at invalid UTF-8 before the offset after the first attempt in unicode mode", () => {
      for (const [bytes, pattern, offset, expected] of [
        [
          [255, 97, 98, 99, 100],
          "(?<=(?<=ab)c)d|",
          4,
          [[[4, 0]], [[4, 1]], [[5, 0]]],
        ],
        [[255, 97, 98, 99, 100], "(?<=(?<=ab)c)d|$", 4, [[[5, 0]], [[4, 1]]]],
        [
          [255, 97, 98],
          "(?<=(?<=(.))a)b|",
          2,
          [
            [[2, 0]],
            [
              [2, 1],
              [0, 1],
            ],
            [[3, 0]],
          ],
        ],
      ]) {
        const result = run(
          Bitstring.fromBytes(bytes),
          Type.bitstring(pattern),
          [Type.atom("global"), Type.atom("unicode"), offsetOption(offset)],
        );

        assertGlobalMatchResult(result, expected);
      }
    });

    it("global captures invalid UTF-8 before the offset in unicode mode", () => {
      const invalidList = (reason, bytes) =>
        Type.tuple([
          Type.atom(reason),
          Type.list(),
          Bitstring.fromBytes(bytes),
        ]);

      const oneCharacter = "(?<=(?<=(.))a)b|";
      const twoCharacters = "(?<=(?<=(..))a)b|";

      // The bytes and the offset of the subject, the pattern, the capture type, and what
      // the group in the lookbehind captures
      for (const [bytes, offset, pattern, type, captured] of [
        [[255, 97, 98], 2, oneCharacter, "binary", Bitstring.fromBytes([255])],
        [[255, 97, 98], 2, oneCharacter, "list", invalidList("error", [255])],
        [
          [0xc3, 97, 98],
          2,
          oneCharacter,
          "list",
          invalidList("incomplete", [0xc3]),
        ],
        [
          [0xc0, 97, 98],
          2,
          oneCharacter,
          "list",
          invalidList("incomplete", [0xc0]),
        ],
        [
          [255, 0xc3, 0xa9, 97, 98],
          4,
          twoCharacters,
          "binary",
          Bitstring.fromBytes([255, 0xc3, 0xa9]),
        ],
        [
          [255, 0xc3, 0xa9, 97, 98],
          4,
          twoCharacters,
          "list",
          invalidList("error", [255, 0xc3, 0xa9]),
        ],
      ]) {
        const result = run(
          Bitstring.fromBytes(bytes),
          Type.bitstring(pattern),
          [
            Type.atom("global"),
            Type.atom("unicode"),
            offsetOption(offset),
            captureOption(Type.atom("all"), type),
          ],
        );

        const text = type === "binary" ? Type.bitstring : Type.charlist;

        assertBoxedStrictEqual(
          result,
          matchTuple([
            Type.list([text("")]),
            Type.list([text("b"), captured]),
            Type.list([text("")]),
          ]),
        );
      }
    });

    it("global captures invalid UTF-8 before the offset with a UTF verb pattern", () => {
      const pattern = Type.bitstring("(*UTF)(?<=(?<=(.))a)b|");

      for (const subject of [
        Type.list([Type.integer(255), Type.integer(97), Type.integer(98)]),
        Bitstring.fromBytes([255, 97, 98]),
      ]) {
        for (const [type, text, captured] of [
          ["binary", Type.bitstring, Bitstring.fromBytes([255])],
          ["list", Type.charlist, Type.list([Type.integer(255)])],
        ]) {
          const result = run(subject, pattern, [
            Type.atom("global"),
            offsetOption(2),
            captureOption(Type.atom("all"), type),
          ]);

          assertBoxedStrictEqual(
            result,
            matchTuple([
              Type.list([text("")]),
              Type.list([text("b"), captured]),
              Type.list([text("")]),
            ]),
          );
        }
      }
    });

    it("offset counts bytes in unicode mode", () => {
      const result = run(Type.bitstring("éb"), Type.bitstring("b"), [
        Type.atom("unicode"),
        offsetOption(2),
      ]);

      assertMatchResult(result, [[2, 1]]);
    });

    it("offset counts bytes past the first 64 characters in unicode mode", () => {
      const result = run(
        Type.bitstring("é".repeat(100) + "b"),
        Type.bitstring("b"),
        [Type.atom("unicode"), offsetOption(200)],
      );

      assertMatchResult(result, [[200, 1]]);
    });

    it("offset counts bytes of a char data list subject in unicode mode", () => {
      const subject = Type.list([Type.bitstring("é"), Type.bitstring("b")]);

      const result = run(subject, Type.bitstring("b"), [
        Type.atom("unicode"),
        offsetOption(2),
      ]);

      assertMatchResult(result, [[2, 1]]);
    });

    it("matches the same unicode subject at successive offsets", () => {
      const subject = Type.bitstring("é".repeat(100));
      const pattern = Type.bitstring("é");

      const results = [100, 4, 198].map((offset) =>
        run(subject, pattern, [Type.atom("unicode"), offsetOption(offset)]),
      );

      assertMatchResult(results[0], [[100, 2]]);
      assertMatchResult(results[1], [[4, 2]]);
      assertMatchResult(results[2], [[198, 2]]);
    });

    it("anchored pins the match to the offset", () => {
      const result = run(Type.bitstring("abb"), Type.bitstring("b"), [
        Type.atom("anchored"),
        offsetOption(1),
      ]);

      assertMatchResult(result, [[1, 1]]);
    });

    it("notbol makes ^ fail at the subject start", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("^a"), [
        Type.atom("notbol"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("notbol keeps ^ matching after an internal newline", () => {
      const result = run(Type.bitstring("a\nb"), Type.bitstring("^b"), [
        Type.atom("multiline"),
        Type.atom("notbol"),
      ]);

      assertMatchResult(result, [[2, 1]]);
    });

    it("notbol doesn't affect \\A", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("\\Aa"), [
        Type.atom("notbol"),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("notbol works with a compiled pattern", () => {
      const result = run(Type.bitstring("ab"), compilePattern("^a"), [
        Type.atom("notbol"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("noteol makes $ fail at the subject end", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("b$"), [
        Type.atom("noteol"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("noteol makes $ fail before a final newline", () => {
      const result = run(Type.bitstring("ab\n"), Type.bitstring("b$"), [
        Type.atom("noteol"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("noteol keeps $ matching before an internal newline", () => {
      const result = run(Type.bitstring("a\nb"), Type.bitstring("a$"), [
        Type.atom("multiline"),
        Type.atom("noteol"),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("noteol doesn't affect \\z", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("b\\z"), [
        Type.atom("noteol"),
      ]);

      assertMatchResult(result, [[1, 1]]);
    });

    it("multiline $ matches between CR and LF under the anycrlf convention", () => {
      const result = run(Type.bitstring("a\r\nb"), Type.bitstring("\\r$"), [
        Type.atom("multiline"),
        Type.tuple([Type.atom("newline"), Type.atom("anycrlf")]),
      ]);

      assertMatchResult(result, [[1, 1]]);
    });

    it("multiline $ matches between CR and LF under the anycrlf convention when interpreted", () => {
      const result = run(
        Type.bitstring("a\r\nb"),
        Type.bitstring("(*LIMIT_MATCH=1000)\\r$"),
        [
          Type.atom("multiline"),
          Type.tuple([Type.atom("newline"), Type.atom("anycrlf")]),
        ],
      );

      assertMatchResult(result, [[1, 1]]);
    });

    it("multiline $ does not match between CR and LF under the crlf convention", () => {
      const result = run(Type.bitstring("a\r\nb"), Type.bitstring("\\r$"), [
        Type.atom("multiline"),
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("multiline $ does not match between CR and LF under the crlf convention when interpreted", () => {
      const result = run(
        Type.bitstring("a\r\nb"),
        Type.bitstring("(*LIMIT_MATCH=1000)\\r$"),
        [
          Type.atom("multiline"),
          Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
        ],
      );

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("multiline ^ does not match after a newline at the subject end", () => {
      const result = run(Type.bitstring("a\nb\n"), Type.bitstring("^"), [
        Type.atom("global"),
        Type.atom("multiline"),
      ]);

      assertGlobalMatchResult(result, [[[0, 0]], [[2, 0]]]);
    });

    it("multiline ^ does not match after a newline at the subject end when interpreted", () => {
      const result = run(
        Type.bitstring("a\nb\n"),
        Type.bitstring("(*LIMIT_MATCH=1000)^"),
        [Type.atom("global"), Type.atom("multiline")],
      );

      assertGlobalMatchResult(result, [[[0, 0]], [[2, 0]]]);
    });

    it("multiline ^ matches between CR and LF under the anycrlf convention", () => {
      const result = run(Type.bitstring("a\r\nb"), Type.bitstring("\\r^\\nb"), [
        Type.atom("multiline"),
        Type.tuple([Type.atom("newline"), Type.atom("anycrlf")]),
      ]);

      assertMatchResult(result, [[1, 3]]);
    });

    it("multiline ^ matches between CR and LF under the anycrlf convention when interpreted", () => {
      const result = run(
        Type.bitstring("a\r\nb"),
        Type.bitstring("(*LIMIT_MATCH=1000)\\r^\\nb"),
        [
          Type.atom("multiline"),
          Type.tuple([Type.atom("newline"), Type.atom("anycrlf")]),
        ],
      );

      assertMatchResult(result, [[1, 3]]);
    });

    it("does not start a match between CR and LF under the crlf convention", () => {
      const result = run(Type.bitstring("a\r\nb"), Type.bitstring("[^a]b"), [
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("does not start a match between CR and LF under the crlf convention when interpreted", () => {
      const result = run(
        Type.bitstring("a\r\nb"),
        Type.bitstring("(*LIMIT_MATCH=1000)[^a]b"),
        [Type.tuple([Type.atom("newline"), Type.atom("crlf")])],
      );

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("starts a match between CR and LF at the offset", () => {
      const result = run(Type.bitstring("a\r\nb"), Type.bitstring("[^a]b"), [
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
        Type.tuple([Type.atom("offset"), Type.integer(2)]),
      ]);

      assertMatchResult(result, [[2, 2]]);
    });

    it("starts a match between CR and LF at the offset when interpreted", () => {
      const result = run(
        Type.bitstring("a\r\nb"),
        Type.bitstring("(*LIMIT_MATCH=1000)[^a]b"),
        [
          Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
          Type.tuple([Type.atom("offset"), Type.integer(2)]),
        ],
      );

      assertMatchResult(result, [[2, 2]]);
    });

    it("starts a match between CR and LF for an explicit newline", () => {
      const result = run(Type.bitstring("a\r\nb"), Type.bitstring("\\nb"), [
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      assertMatchResult(result, [[2, 2]]);
    });

    it("starts a match between CR and LF for an explicit newline when interpreted", () => {
      const result = run(
        Type.bitstring("a\r\nb"),
        Type.bitstring("(*LIMIT_MATCH=1000)\\nb"),
        [Type.tuple([Type.atom("newline"), Type.atom("crlf")])],
      );

      assertMatchResult(result, [[2, 2]]);
    });

    it(". stops before CRLF under the crlf convention", () => {
      const result = run(Type.bitstring("ab\r\nc"), Type.bitstring("a.*"), [
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      assertMatchResult(result, [[0, 2]]);
    });

    it(". stops before CRLF under the crlf convention when interpreted", () => {
      const result = run(
        Type.bitstring("ab\r\nc"),
        Type.bitstring("(*LIMIT_MATCH=1000)a.*"),
        [Type.tuple([Type.atom("newline"), Type.atom("crlf")])],
      );

      assertMatchResult(result, [[0, 2]]);
    });

    it("\\N stops before CRLF under the crlf convention", () => {
      const result = run(Type.bitstring("ab\r\nc"), Type.bitstring("a\\N+"), [
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      assertMatchResult(result, [[0, 2]]);
    });

    it("\\N stops before CRLF under the crlf convention when interpreted", () => {
      const result = run(
        Type.bitstring("ab\r\nc"),
        Type.bitstring("(*LIMIT_MATCH=1000)a\\N+"),
        [Type.tuple([Type.atom("newline"), Type.atom("crlf")])],
      );

      assertMatchResult(result, [[0, 2]]);
    });

    it("\\R never gives back the LF of a CRLF", () => {
      const result = run(Type.bitstring("\r\n"), Type.bitstring("\\R\\n"));

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("\\R never gives back the LF of a CRLF when interpreted", () => {
      const result = run(
        Type.bitstring("\r\n"),
        Type.bitstring("(*LIMIT_MATCH=1000)\\R\\n"),
      );

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("notempty backtracks to a non-empty match", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("|a"), [
        Type.atom("notempty"),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("notempty rejects empty matches at every position", () => {
      const result = run(Type.bitstring("b"), Type.bitstring("a*"), [
        Type.atom("notempty"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("notempty scans past rejected empty matches", () => {
      const result = run(Type.bitstring("ba"), Type.bitstring("a*"), [
        Type.atom("notempty"),
      ]);

      assertMatchResult(result, [[1, 1]]);
    });

    it("notempty_atstart rejects an empty match at the start position", () => {
      const result = run(Type.bitstring("ba"), Type.bitstring("a*"), [
        Type.atom("notempty_atstart"),
      ]);

      assertMatchResult(result, [[1, 1]]);
    });

    it("notempty_atstart allows an empty match past the offset", () => {
      const result = run(Type.bitstring("ba"), Type.bitstring("b*"), [
        Type.atom("notempty_atstart"),
        offsetOption(1),
      ]);

      assertMatchResult(result, [[2, 0]]);
    });

    it("notempty rejects an empty match reported after \\K", () => {
      const result = run(Type.bitstring("aa"), Type.bitstring("a\\K"), [
        Type.atom("notempty"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    // PCRE2 makes the last repeat possessive. Without that it fails with an internal error here.
    it("notempty rejects an empty match before a repeat that PCRE2 makes possessive", () => {
      const result = run(
        Type.bitstring("aa"),
        Type.bitstring("(a\\K|b)(?=(?1))a?"),
        [Type.atom("notempty")],
      );

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("notempty_atstart allows an empty match reported past the offset after \\K", () => {
      const result = run(Type.bitstring("aa"), Type.bitstring("a\\K"), [
        Type.atom("notempty_atstart"),
      ]);

      assertMatchResult(result, [[1, 0]]);
    });

    it("(*NOTEMPTY) scans past rejected empty matches", () => {
      const result = run(Type.bitstring("ba"), Type.bitstring("(*NOTEMPTY)a*"));

      assertMatchResult(result, [[1, 1]]);
    });

    it("(*NOTEMPTY_ATSTART) rejects an empty match at the start position", () => {
      const result = run(
        Type.bitstring("ba"),
        Type.bitstring("(*NOTEMPTY_ATSTART)a*"),
      );

      assertMatchResult(result, [[1, 1]]);
    });

    it("notempty backtracks from an empty match that (*ACCEPT) ends", () => {
      const result = run(Type.bitstring("b"), Type.bitstring("(*ACCEPT)a|b"), [
        Type.atom("anchored"),
        Type.atom("notempty"),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("firstline rejects a match past the first newline", () => {
      const result = run(Type.bitstring("a\nb"), Type.bitstring("b"), [
        Type.atom("firstline"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("firstline allows a match before the first newline", () => {
      const result = run(Type.bitstring("ab\ncd"), Type.bitstring("b"), [
        Type.atom("firstline"),
      ]);

      assertMatchResult(result, [[1, 1]]);
    });

    it("firstline allows a match crossing the first newline", () => {
      const result = run(Type.bitstring("ab\ncd"), Type.bitstring("b\\nc"), [
        Type.atom("firstline"),
      ]);

      assertMatchResult(result, [[1, 3]]);
    });

    it("firstline uses the newline convention", () => {
      const result = run(Type.bitstring("a\rb"), Type.bitstring("b"), [
        Type.atom("firstline"),
        Type.tuple([Type.atom("newline"), Type.atom("anycrlf")]),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("firstline counts newlines from the offset", () => {
      const result = run(Type.bitstring("a\nb"), Type.bitstring("b"), [
        Type.atom("firstline"),
        offsetOption(2),
      ]);

      assertMatchResult(result, [[2, 1]]);
    });

    it("global firstline looks up the first newline once per run", () => {
      const subject = "a".repeat(300);
      const charCodeAtSpy = sinon.spy(String.prototype, "charCodeAt");

      let result;

      try {
        result = run(Type.bitstring(subject), Type.bitstring("a"), [
          Type.atom("global"),
          Type.atom("firstline"),
        ]);
      } finally {
        charCodeAtSpy.restore();
      }

      const expected = [];

      for (let k = 0; k < 300; k++) {
        expected.push([[k, 1]]);
      }

      assertGlobalMatchResult(result, expected);
      assert.isAtMost(charCodeAtSpy.callCount, 4 * subject.length);
    });

    it("global firstline looks up the newline again past a crossing match", () => {
      const result = run(
        Type.bitstring("a\nab\nb"),
        Type.bitstring("a\\na|b"),
        [Type.atom("global"), Type.atom("firstline")],
      );

      assertGlobalMatchResult(result, [[[0, 3]], [[3, 1]]]);
    });

    it("global firstline looks up the newline again for a retry past it", () => {
      const result = run(
        Type.bitstring("a\nb\nb"),
        Type.bitstring("a\\n\\K|b"),
        [Type.atom("global"), Type.atom("firstline")],
      );

      assertGlobalMatchResult(result, [[[2, 0]], [[2, 1]]]);
    });

    it("global \\X segments the subject once per run", () => {
      const segmentSpy = sinon.spy(ERTS.graphemeSegmenter, "segment");

      let result;

      try {
        result = run(Type.bitstring("é".repeat(300)), Type.bitstring("\\X"), [
          Type.atom("global"),
          Type.atom("unicode"),
        ]);
      } finally {
        segmentSpy.restore();
      }

      const expected = [];

      for (let k = 0; k < 300; k++) {
        expected.push([[2 * k, 2]]);
      }

      assertGlobalMatchResult(result, expected);
      assert.equal(segmentSpy.callCount, 1);
    });

    it("global \\X segments the subject once per run with empty matches", () => {
      const segmentSpy = sinon.spy(ERTS.graphemeSegmenter, "segment");

      let result;

      try {
        result = run(
          Type.bitstring("é".repeat(50)),
          Type.bitstring("(?=\\X)"),
          [Type.atom("global"), Type.atom("unicode")],
        );
      } finally {
        segmentSpy.restore();
      }

      const expected = [];

      for (let k = 0; k < 50; k++) {
        expected.push([[2 * k, 0]]);
      }

      assertGlobalMatchResult(result, expected);
      assert.equal(segmentSpy.callCount, 1);
    });

    it("matches the same binary subject in byte mode after unicode mode", () => {
      const subject = Type.bitstring("é".repeat(40));
      const capture = captureOption(Type.atom("first"), "binary");

      const unicodeResult = run(subject, Type.bitstring("."), [
        Type.atom("unicode"),
        capture,
      ]);

      const byteResult = run(subject, Type.bitstring("."), [capture]);

      assert.deepEqual(unicodeResult, matchTuple([Type.bitstring("é")]));
      assert.deepEqual(byteResult, matchTuple([Bitstring.fromBytes([0xc3])]));
    });

    it("matches the same binary subject in unicode mode after byte mode", () => {
      const subject = Type.bitstring("é".repeat(40));
      const capture = captureOption(Type.atom("first"), "binary");

      const byteResult = run(subject, Type.bitstring("."), [capture]);

      const unicodeResult = run(subject, Type.bitstring("."), [
        Type.atom("unicode"),
        capture,
      ]);

      assert.deepEqual(byteResult, matchTuple([Bitstring.fromBytes([0xc3])]));
      assert.deepEqual(unicodeResult, matchTuple([Type.bitstring("é")]));
    });

    it("raises on the same invalid UTF-8 binary subject again in unicode mode", () => {
      const compiled = compilePattern("a", [Type.atom("unicode")]);
      const subject = Bitstring.fromBytes(new Array(64).fill(255));

      assertPlainRunError(() => run(subject, compiled));
      assertPlainRunError(() => run(subject, compiled));
    });

    it("compile-time firstline pattern applies when running", () => {
      const compiled = compilePattern("b", [Type.atom("firstline")]);

      const result = run(Type.bitstring("a\nb"), compiled, []);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("global collects successive matches", () => {
      const result = run(Type.bitstring("abab"), Type.bitstring("a"), [
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [[[0, 1]], [[2, 1]]]);
    });

    it("global collects captures per match", () => {
      const result = run(Type.bitstring("abab"), Type.bitstring("a(b)"), [
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [
        [
          [0, 2],
          [1, 1],
        ],
        [
          [2, 2],
          [3, 1],
        ],
      ]);
    });

    it("global truncates trailing unset groups per match", () => {
      const result = run(Type.bitstring("aba"), Type.bitstring("a(b)?"), [
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [
        [
          [0, 2],
          [1, 1],
        ],
        [[2, 1]],
      ]);
    });

    it("global advances past an empty match", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("a*"), [
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [[[0, 1]], [[1, 0]], [[2, 0]]]);
    });

    it("global reports a successful anchored retry after an empty match", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("|a"), [
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [[[0, 0]], [[0, 1]], [[1, 0]]]);
    });

    it("global matches once on an empty subject", () => {
      const result = run(Type.bitstring(""), Type.bitstring(""), [
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [[[0, 0]]]);
    });

    it("global continues at the previous match end", () => {
      const result = run(Type.bitstring("abab"), Type.bitstring("a\\Kb"), [
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [[[1, 1]], [[3, 1]]]);
    });

    it("global advances over a CRLF pair as one newline", () => {
      const result = run(Type.bitstring("\r\n"), Type.bitstring(""), [
        Type.atom("global"),
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      assertGlobalMatchResult(result, [[[0, 0]], [[2, 0]]]);
    });

    it("global advances over a whole character in unicode mode", () => {
      const result = run(Type.bitstring("😀"), Type.bitstring("x*"), [
        Type.atom("global"),
        Type.atom("unicode"),
      ]);

      assertGlobalMatchResult(result, [[[0, 0]], [[4, 0]]]);
    });

    it("global doesn't match inside a character in unicode mode", () => {
      const result = run(Type.bitstring("b😀"), Type.bitstring("(?<!b)"), [
        Type.atom("global"),
        Type.atom("unicode"),
      ]);

      assertGlobalMatchResult(result, [[[0, 0]], [[5, 0]]]);
    });

    it("global advances over one byte after an empty match when only a UTF verb turns unicode mode on", () => {
      for (const pattern of [
        Type.bitstring("(*UTF)x*"),
        Type.bitstring("(*UTF8)x*"),
        compilePattern("(*UTF)x*"),
      ]) {
        assertGlobalMatchResult(
          run(Type.bitstring("é"), pattern, [Type.atom("global")]),
          [[[0, 0]], [[1, 0]], [[2, 0]]],
        );
      }

      assertGlobalMatchResult(
        run(Type.bitstring("😀"), Type.bitstring("(*UTF)x*"), [
          Type.atom("global"),
        ]),
        [[[0, 0]], [[1, 0]], [[2, 0]], [[3, 0]], [[4, 0]]],
      );

      assertGlobalMatchResult(
        run(Type.bitstring("éa"), Type.bitstring("(*UTF)a|"), [
          Type.atom("global"),
        ]),
        [[[0, 0]], [[1, 0]], [[2, 1]], [[3, 0]]],
      );
    });

    it("global reads a list subject as UTF-8 bytes when only a UTF verb turns unicode mode on", () => {
      const bytes = Type.list([Type.integer(0xc3), Type.integer(0xa9)]);

      for (const pattern of [
        Type.bitstring("(*UTF)."),
        compilePattern("(*UTF)."),
      ]) {
        assertBoxedStrictEqual(
          run(bytes, pattern, [
            Type.atom("global"),
            captureOption(Type.atom("all"), "list"),
          ]),
          matchTuple([Type.list([bytes])]),
        );
      }

      assertGlobalMatchResult(
        run(bytes, Type.bitstring("(*UTF)x*"), [Type.atom("global")]),
        [[[0, 0]], [[1, 0]], [[2, 0]]],
      );
    });

    it("global advances over a whole character with a UTF verb and the unicode option", () => {
      const result = run(Type.bitstring("é"), Type.bitstring("(*UTF)x*"), [
        Type.atom("global"),
        Type.atom("unicode"),
      ]);

      assertGlobalMatchResult(result, [[[0, 0]], [[2, 0]]]);
    });

    it("global advances over a CRLF pair as one newline with a UTF verb", () => {
      const result = run(
        Type.bitstring("é\r\na"),
        Type.bitstring("(*UTF)(*CRLF)x*"),
        [Type.atom("global")],
      );

      assertGlobalMatchResult(result, [
        [[0, 0]],
        [[1, 0]],
        [[2, 0]],
        [[4, 0]],
        [[5, 0]],
      ]);
    });

    it("global matches from inside a character with a UTF verb", () => {
      assertGlobalMatchResult(
        run(Type.bitstring("é"), Type.bitstring("(*UTF)x*|[\\x{80}-\\x{bf}]"), [
          Type.atom("global"),
        ]),
        [[[0, 0]], [[1, 0]], [[1, 1]], [[2, 0]]],
      );

      assertGlobalMatchResult(
        run(Type.bitstring("é"), Type.bitstring("(*UTF)\\Gx*"), [
          Type.atom("global"),
        ]),
        [[[0, 0]], [[1, 0]], [[2, 0]]],
      );

      assertGlobalMatchResult(
        run(Type.bitstring("aé"), Type.bitstring("(*UTF)(?<=(.))|x*"), [
          Type.atom("global"),
        ]),
        [
          [[0, 0]],
          [
            [1, 0],
            [0, 1],
          ],
          [
            [2, 0],
            [1, 2],
          ],
          [
            [3, 0],
            [1, 2],
          ],
        ],
      );
    });

    it("global captures a part of a character with a UTF verb", () => {
      const subject = Type.bitstring("é");
      const pattern = Type.bitstring("(*UTF)(?=(.))|x*");

      assertGlobalMatchResult(run(subject, pattern, [Type.atom("global")]), [
        [
          [0, 0],
          [0, 2],
        ],
        [
          [1, 0],
          [1, 1],
        ],
        [[2, 0]],
      ]);

      assertBoxedStrictEqual(
        run(subject, pattern, [
          Type.atom("global"),
          captureOption(Type.list([Type.integer(1)]), "binary"),
        ]),
        Type.tuple([
          Type.atom("match"),
          Type.list([
            Type.list([Type.bitstring("é")]),
            Type.list([Bitstring.fromBytes([169])]),
            Type.list([Type.bitstring("")]),
          ]),
        ]),
      );
    });

    it("global skips the starts inside a character with a UTF verb when it's known what a match starts with", () => {
      const result = run(Type.bitstring("é"), Type.bitstring("(*UTF)(?=\\W)"), [
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [[[0, 0]]]);
    });

    it("global reports byte offsets of captures before the match start in unicode mode", () => {
      const result = run(
        Type.bitstring("aé😀b"),
        Type.bitstring("(?<=(é😀))b|é"),
        [Type.atom("global"), Type.atom("unicode")],
      );

      assertGlobalMatchResult(result, [
        [[1, 2]],
        [
          [7, 1],
          [1, 6],
        ],
      ]);
    });

    it("global reports byte offsets inside characters in unicode mode", () => {
      const result = run(Type.bitstring("a😀b"), Type.bitstring("(\\C)(\\C)"), [
        Type.atom("global"),
        Type.atom("unicode"),
      ]);

      assertGlobalMatchResult(result, [
        [
          [0, 2],
          [0, 1],
          [1, 1],
        ],
        [
          [2, 2],
          [2, 1],
          [3, 1],
        ],
        [
          [4, 2],
          [4, 1],
          [5, 1],
        ],
      ]);
    });

    it("global returns the bytes of parts of characters with the binary type in unicode mode", () => {
      const result = run(Type.bitstring("a😀b"), Type.bitstring("(\\C)(\\C)"), [
        Type.atom("global"),
        Type.atom("unicode"),
        captureOption(Type.atom("all"), "binary"),
      ]);

      assert.deepEqual(
        result,
        Type.tuple([
          Type.atom("match"),
          Type.list([
            Type.list([
              Bitstring.fromBytes([97, 240]),
              Type.bitstring("a"),
              Bitstring.fromBytes([240]),
            ]),
            Type.list([
              Bitstring.fromBytes([159, 152]),
              Bitstring.fromBytes([159]),
              Bitstring.fromBytes([152]),
            ]),
            Type.list([
              Bitstring.fromBytes([128, 98]),
              Bitstring.fromBytes([128]),
              Type.bitstring("b"),
            ]),
          ]),
        ]),
      );
    });

    it("global returns the span of a capture with a negative length", () => {
      const result = run(
        Type.bitstring("éx"),
        Type.bitstring("^\\C(.*)\\1{0,3}éx"),
        [Type.atom("global"), Type.atom("unicode"), Type.atom("caseless")],
      );

      assertGlobalMatchResult(result, [
        [
          [0, 3],
          [1, -1],
        ],
      ]);
    });

    it("raises MatchError on a capture with a negative length with the binary and list types", () => {
      for (const type of ["binary", "list"]) {
        assertBoxedError(
          () =>
            run(Type.bitstring("éx"), Type.bitstring("^\\C(.*)\\1{0,3}éx"), [
              Type.atom("global"),
              Type.atom("unicode"),
              Type.atom("caseless"),
              captureOption(Type.list([Type.integer(1)]), type),
            ]),
          "MatchError",
          'no match of right hand side value:\n\n    "éx"\n',
        );
      }
    });

    it("raises the raw badmatch reason on a capture with a negative length with the binary and list types", () => {
      const subject = Type.bitstring("éx");

      for (const type of ["binary", "list"]) {
        assertRaisedReason(
          () =>
            run(subject, Type.bitstring("^\\C(.*)\\1{0,3}éx"), [
              Type.atom("global"),
              Type.atom("unicode"),
              Type.atom("caseless"),
              captureOption(Type.list([Type.integer(1)]), type),
            ]),
          Type.tuple([Type.atom("badmatch"), subject]),
        );
      }
    });

    it("raises plain ArgumentError on a capture with a negative length with the list type when only a UTF verb turns unicode mode on", () => {
      assertBoxedError(
        () =>
          run(
            Type.bitstring("éx"),
            Type.bitstring("(*UTF)^\\C(.*)\\1{0,3}éx"),
            [
              Type.atom("global"),
              Type.atom("caseless"),
              captureOption(Type.list([Type.integer(1)]), "list"),
            ],
          ),
        "ArgumentError",
        "argument error",
      );
    });

    it("global returns tuples for parts of characters with the list type in unicode mode", () => {
      const result = run(Type.bitstring("a😀b"), Type.bitstring("(\\C)(\\C)"), [
        Type.atom("global"),
        Type.atom("unicode"),
        captureOption(Type.atom("all"), "list"),
      ]);

      assert.deepEqual(
        result,
        Type.tuple([
          Type.atom("match"),
          Type.list([
            Type.list([
              Type.tuple([
                Type.atom("incomplete"),
                Type.list([Type.integer(97)]),
                Bitstring.fromBytes([240]),
              ]),
              Type.list([Type.integer(97)]),
              Type.tuple([
                Type.atom("incomplete"),
                Type.list(),
                Bitstring.fromBytes([240]),
              ]),
            ]),
            Type.list([
              Type.tuple([
                Type.atom("error"),
                Type.list(),
                Bitstring.fromBytes([159, 152]),
              ]),
              Type.tuple([
                Type.atom("error"),
                Type.list(),
                Bitstring.fromBytes([159]),
              ]),
              Type.tuple([
                Type.atom("error"),
                Type.list(),
                Bitstring.fromBytes([152]),
              ]),
            ]),
            Type.list([
              Type.tuple([
                Type.atom("error"),
                Type.list(),
                Bitstring.fromBytes([128, 98]),
              ]),
              Type.tuple([
                Type.atom("error"),
                Type.list(),
                Bitstring.fromBytes([128]),
              ]),
              Type.list([Type.integer(98)]),
            ]),
          ]),
        ]),
      );
    });

    it("global converts byte offsets in one pass over a unicode subject", () => {
      // The spy counts every codePointAt() call of the run, so the pattern
      // takes the native route and never matches empty: the interpreter and
      // the empty-match scan advance read code points too
      const subject = "é ".repeat(100);
      const codePointAtSpy = sinon.spy(String.prototype, "codePointAt");

      let result;

      try {
        result = run(Type.bitstring(subject), Type.bitstring("é"), [
          Type.atom("global"),
          Type.atom("unicode"),
        ]);
      } finally {
        codePointAtSpy.restore();
      }

      const expected = [];

      for (let k = 0; k < 100; k++) {
        expected.push([[3 * k, 2]]);
      }

      assertGlobalMatchResult(result, expected);
      assert.isAtMost(codePointAtSpy.callCount, 2 * subject.length);
    });

    it("global converts byte offsets of a group in one pass over a unicode subject", () => {
      // The spy counts every codePointAt() call of the run, so the pattern
      // takes the native route and never matches empty: the interpreter and
      // the empty-match scan advance read code points too
      const subject = "é ".repeat(100);
      const codePointAtSpy = sinon.spy(String.prototype, "codePointAt");

      let result;

      try {
        result = run(Type.bitstring(subject), Type.bitstring("(é) "), [
          Type.atom("global"),
          Type.atom("unicode"),
        ]);
      } finally {
        codePointAtSpy.restore();
      }

      const expected = [];

      for (let k = 0; k < 100; k++) {
        expected.push([
          [3 * k, 3],
          [3 * k, 2],
        ]);
      }

      assertGlobalMatchResult(result, expected);
      assert.isAtMost(codePointAtSpy.callCount, 3 * subject.length);
    });

    it("global starts at the offset", () => {
      const result = run(Type.bitstring("abab"), Type.bitstring("a"), [
        Type.atom("global"),
        offsetOption(1),
      ]);

      assertGlobalMatchResult(result, [[[2, 1]]]);
    });

    it("global looks back to the subject start after the first match in unicode mode", () => {
      for (const [subject, pattern, offset, opts, expected] of [
        ["abcd", "(?<=(?<=ab)c)d|", 3, [], [[[3, 0]], [[3, 1]], [[4, 0]]]],
        ["acdacd cd", "(?<=\\bc)d", 2, ["ucp"], [[[2, 1]], [[8, 1]]]],
        ["abcd", "(?<=(?<=ab)c)d|abc", 0, [], [[[0, 3]], [[3, 1]]]],
      ]) {
        const result = run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("global"),
          Type.atom("unicode"),
          offsetOption(offset),
          ...opts.map(Type.atom),
        ]);

        assertGlobalMatchResult(result, expected);
      }
    });

    it("global retries at the offset after an empty match past it in unicode mode", () => {
      for (const [subject, pattern, offset, opts, expected] of [
        ["abcd", "(?<=(?<=ab)c)d|$", 3, [], [[[4, 0]], [[3, 1]]]],
        [
          "abcdxabcd",
          "(?<=(?<=ab)c)d|(?=x)",
          3,
          [],
          [[[4, 0]], [[3, 1]], [[8, 1]]],
        ],
        ["acd", "(?<=\\Bc)d|$", 2, ["ucp"], [[[3, 0]], [[2, 1]]]],
        [
          "abcd",
          "(?<=(?<=(?<=a)b)c)()|(?=d)",
          2,
          [],
          [
            [[3, 0]],
            [
              [3, 0],
              [3, 0],
            ],
          ],
        ],
        ["abcdé", "(?<=(?<=ab)c)d\u00e9|$", 3, [], [[[6, 0]], [[3, 3]]]],
        ["abcdefgh", "(?<=(?<=ab)c)de|(?=f)", 3, [], [[[5, 0]], [[3, 2]]]],
        ["xab", "(?<=a)b\\K", 2, [], [[[3, 0]]]],
        ["abcdy", "(?<=(?<=ab)c)d\\K|$", 3, [], [[[5, 0]], [[4, 0]]]],
        [
          "abcdyx",
          "(?<=(?<=ab)c)d\\K|(?=x)",
          3,
          [],
          [[[5, 0]], [[4, 0]], [[5, 0]]],
        ],
      ]) {
        const result = run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("global"),
          Type.atom("unicode"),
          offsetOption(offset),
          ...opts.map(Type.atom),
        ]);

        assertGlobalMatchResult(result, expected);
      }
    });

    it("global returns nomatch on offset beyond the subject", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("a"), [
        Type.atom("global"),
        offsetOption(5),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("global returns nomatch on unicode offset beyond the subject", () => {
      const result = run(Type.bitstring("éb"), Type.bitstring("b"), [
        Type.atom("global"),
        Type.atom("unicode"),
        offsetOption(9),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("global returns nomatch on offset beyond a subject that isn't valid UTF-8", () => {
      const binary = Bitstring.fromBytes([0xe9]);
      const list = Type.list([Type.integer(0xe9)]);
      const unicode = Type.atom("unicode");

      const calls = [
        [list, Type.bitstring("(*UTF)."), []],
        [list, compilePattern("(*UTF)."), []],
        [binary, Type.bitstring("(*UTF)."), []],
        [binary, compilePattern("(*UTF)."), []],
        [binary, Type.bitstring("."), [unicode]],
        [binary, compilePattern(".", [unicode]), []],
      ];

      for (const [subject, pattern, opts] of calls) {
        const result = run(subject, pattern, [
          Type.atom("global"),
          offsetOption(5),
          ...opts,
        ]);

        assert.deepEqual(result, Type.atom("nomatch"));
      }
    });

    it("global matches at the end of a list subject with a UTF verb", () => {
      const result = run(
        Type.list([Type.integer(0xc3), Type.integer(0xa9)]),
        Type.bitstring("(*UTF)x*"),
        [Type.atom("global"), offsetOption(2)],
      );

      assertGlobalMatchResult(result, [[[2, 0]]]);
    });

    it("global returns nomatch on offset beyond the subject with an invalid capture list", () => {
      const valueSpecs = [
        Type.list([Type.list()]),
        Type.list([Type.integer(-1)]),
        Type.improperList([Type.integer(1), Type.integer(2)]),
      ];

      for (const valueSpec of valueSpecs) {
        const result = run(Type.bitstring("a"), Type.bitstring("a"), [
          Type.atom("global"),
          Type.tuple([Type.atom("offset"), Type.integer(5)]),
          captureOption(valueSpec),
        ]);

        assert.deepEqual(result, Type.atom("nomatch"));
      }
    });

    it("global anchored continues while matches are adjacent", () => {
      const result = run(Type.bitstring("aab"), Type.bitstring("a"), [
        Type.atom("anchored"),
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [[[0, 1]], [[1, 1]]]);
    });

    it("global anchored stops at the first failed position", () => {
      const result = run(Type.bitstring("aba"), Type.bitstring("a"), [
        Type.atom("anchored"),
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [[[0, 1]]]);
    });

    it("global applies scan flags to every attempt", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("a*"), [
        Type.atom("global"),
        Type.atom("notempty"),
      ]);

      assertGlobalMatchResult(result, [[[0, 1]]]);
    });

    it("global finds every empty match reported after \\K", () => {
      const result = run(Type.bitstring("aaaa"), Type.bitstring("a\\K"), [
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [[[1, 0]], [[2, 0]], [[3, 0]], [[4, 0]]]);
    });

    it("global advances over a CRLF pair after an empty match reported after \\K", () => {
      const result = run(Type.bitstring("aa\r\n"), Type.bitstring("a?\\K"), [
        Type.atom("global"),
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      assertGlobalMatchResult(result, [[[1, 0]], [[2, 0]], [[4, 0]]]);
    });

    it("global moves on by the length of a retry reported later after \\K", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("|a\\Kb"), [
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [[[0, 0]], [[1, 1]], [[1, 0]], [[2, 0]]]);
    });

    it("global compares a match found again by the captures the capture option selects", () => {
      const runGlobal = (...options) =>
        run(Type.bitstring("ab"), Type.bitstring("(?<x>a)\\K|(?=b)"), [
          Type.atom("global"),
          ...options,
        ]);

      assertGlobalMatchResult(runGlobal(), [
        [
          [1, 0],
          [0, 1],
        ],
        [[1, 0]],
      ]);

      assertGlobalMatchResult(runGlobal(captureOption(Type.atom("first"))), [
        [[1, 0]],
      ]);

      assertGlobalMatchResult(
        runGlobal(captureOption(Type.atom("all_but_first"))),
        [[[0, 1]], []],
      );

      assertGlobalMatchResult(
        runGlobal(captureOption(Type.list([Type.integer(0)]))),
        [[[1, 0]]],
      );

      assertGlobalMatchResult(
        runGlobal(captureOption(Type.list([Type.integer(1)]))),
        [[[0, 1]], [[-1, 0]]],
      );

      assertGlobalMatchResult(
        runGlobal(captureOption(Type.list([Type.integer(5)]))),
        [[[-1, 0]]],
      );

      assertGlobalMatchResult(
        runGlobal(captureOption(Type.atom("all_names"))),
        [[[0, 1]], [[-1, 0]]],
      );
    });

    it("global returns nomatch without a match", () => {
      const result = run(Type.bitstring("ab"), Type.bitstring("x"), [
        Type.atom("global"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("global shapes binary captures per match", () => {
      const result = run(Type.bitstring("abab"), Type.bitstring("a(b)"), [
        Type.atom("global"),
        captureOption(Type.atom("all_but_first"), "binary"),
      ]);

      assert.deepEqual(
        result,
        matchTuple([
          Type.list([Bitstring.fromBytes([98])]),
          Type.list([Bitstring.fromBytes([98])]),
        ]),
      );
    });

    it("global returns bare match with the none spec", () => {
      const result = run(Type.bitstring("aa"), Type.bitstring("a"), [
        Type.atom("global"),
        captureOption(Type.atom("none")),
      ]);

      assert.deepEqual(result, Type.atom("match"));
    });

    it("global works with a compiled pattern", () => {
      const result = run(Type.bitstring("aba"), compilePattern("a"), [
        Type.atom("global"),
      ]);

      assertGlobalMatchResult(result, [[[0, 1]], [[2, 1]]]);
    });

    it("an exceeded match limit reports nomatch", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("a"), [
        limitOption("match_limit", 0),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("matches within the match limit", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("a"), [
        limitOption("match_limit", 100),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("the match limit stops runaway backtracking", () => {
      const result = run(
        Type.bitstring("aaaaaaaaaax"),
        Type.bitstring("(a+)+b"),
        [limitOption("match_limit", 1)],
      );

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("an exceeded recursion limit reports nomatch", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("a"), [
        limitOption("match_limit_recursion", 0),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("matches within the recursion limit", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("a"), [
        limitOption("match_limit_recursion", 100),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("match limit works with a compiled pattern", () => {
      const result = run(
        Type.bitstring("aaaaaaaaaax"),
        compilePattern("(a+)+b"),
        [limitOption("match_limit", 1)],
      );

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("the match limit counts from zero at each start position", () => {
      const runWithLimit = (limit) =>
        run(Type.bitstring("aaaaab"), Type.bitstring("(*NO_START_OPT)b"), [
          limitOption("match_limit", limit),
        ]);

      assertMatchResult(runWithLimit(2), [[5, 1]]);
      assert.deepEqual(runWithLimit(1), Type.atom("nomatch"));
    });

    it("the lowest match limits that a pattern matches with", () => {
      const subject = Type.bitstring("a".repeat(50) + "b");

      for (const [pattern, limit] of [
        ["a{10}b(*THEN)", 3],
        ["a+?b(*THEN)", 53],
        ["[a-c]*b(*THEN)", 5],
        ["(a)*b(*THEN)", 105],
        ["(?:ab|a)*b(*THEN)", 159],
        ["x|y|a+b(*THEN)", 6],
        ["(a)\\1*b(*THEN)", 5],
      ]) {
        const compiled = compilePattern("(*NO_AUTO_POSSESS)" + pattern, [
          Type.atom("no_start_optimize"),
        ]);

        const runWithLimit = (limit, ...opts) =>
          run(subject, compiled, [limitOption("match_limit", limit), ...opts]);

        const reportErrors = Type.atom("report_errors");

        assert.deepEqual(
          Type.tupleGet(runWithLimit(limit, reportErrors), 0),
          Type.atom("match"),
        );

        assert.deepEqual(
          runWithLimit(limit - 1, reportErrors),
          Type.tuple([Type.atom("error"), Type.atom("match_limit")]),
        );

        assert.deepEqual(runWithLimit(limit - 1), Type.atom("nomatch"));
      }
    });

    it("long repeats of a single character stay within the limits", () => {
      const letters = "a".repeat(20_000);
      const unicode = [Type.atom("unicode"), Type.atom("ucp")];

      for (const [subject, pattern, opts, expected] of [
        [letters + "b", "a*b(*THEN)", [], [[0, 20_001]]],
        [letters + "b", "a{600}b(*THEN)", [], [[19_400, 601]]],
        [letters + "b", ".*b\\K$", [], [[20_001, 0]]],
        [letters + "b", ".*b", unicode, [[0, 20_001]]],
        [letters + "b", ".*?b", unicode, [[0, 20_001]]],
        [letters + "@" + letters, "\\w+@\\w+", unicode, [[0, 40_001]]],
        [letters, ".*\\X", [], [[0, 20_000]]],
        ["😀".repeat(5_000) + "b", "😀*b", unicode, [[0, 20_001]]],
        [
          letters + "b",
          "(a)\\1*b",
          [Type.atom("ucp")],
          [
            [0, 20_001],
            [0, 1],
          ],
        ],
        [
          letters + " " + letters,
          "^(\\w+) (?1)$",
          [],
          [
            [0, 40_001],
            [0, 20_000],
          ],
        ],
      ]) {
        for (const allOpts of [opts, [Type.atom("report_errors"), ...opts]]) {
          assertMatchResult(
            run(Type.bitstring(subject), Type.bitstring(pattern), allOpts),
            expected,
          );
        }
      }
    }).timeout(10_000);

    it("a pattern isn't searched for in a text without a character that it needs", () => {
      const runWithLimit = (subject, pattern, ...opts) =>
        run(Type.bitstring(subject), Type.bitstring(pattern), [
          ...opts.map((opt) => Type.atom(opt)),
          Type.atom("report_errors"),
          limitOption("match_limit", 1),
        ]);

      const nomatch = Type.atom("nomatch");

      const error = Type.tuple([Type.atom("error"), Type.atom("match_limit")]);

      assert.deepEqual(runWithLimit("aaaa", "\\w+@"), nomatch);
      assert.deepEqual(runWithLimit("aaaB", "a+b"), nomatch);
      assert.deepEqual(runWithLimit("aaab", "a+c", "caseless"), nomatch);
      assert.deepEqual(runWithLimit("aaab", "a+(?i)c", "unicode"), nomatch);
      assert.deepEqual(runWithLimit("aa@", "\\w+@"), error);
      assert.deepEqual(runWithLimit("aaaB", "a+b", "caseless"), error);
      assert.deepEqual(
        runWithLimit("aaaa", "\\w+@", "no_start_optimize"),
        error,
      );
      assert.deepEqual(runWithLimit("aaaa", "(*NO_START_OPT)\\w+@"), error);

      // A limited repeat counts too
      assert.deepEqual(
        run(
          Type.bitstring("a".repeat(60)),
          Type.bitstring("(\\w{1,9}){1,9}@"),
          [Type.atom("report_errors"), limitOption("match_limit", 1_000)],
        ),
        nomatch,
      );

      assert.deepEqual(runWithLimit("aaaa", "(a?){20}@"), nomatch);

      // An anchored run doesn't look for it in a long text
      const text = "a".repeat(4_999);

      assert.deepEqual(runWithLimit(text, "\\w+@", "anchored"), nomatch);
      assert.deepEqual(runWithLimit(text + "a", "\\w+@", "anchored"), error);
      assert.deepEqual(runWithLimit(text + "a", "\\w+@"), nomatch);
    });

    it("a start where no match can begin doesn't count towards a match limit", () => {
      const limit = (value) => limitOption("match_limit", value);

      for (const [subject, pattern, opts] of [
        ["eb", "a", [limit(0)]],
        ["eb", "a", [limit(1)]],
        ["eb", "a", [limit(2)]],
        ["eb", "a", [limitOption("match_limit_recursion", 0)]],
        ["eb", "a", [Type.atom("anchored"), limit(0)]],
        ["eb", "a", [Type.atom("global"), limit(0)]],
        ["eb", "a", [Type.atom("firstline"), limit(0)]],
        ["eb", "ab", [limit(0)]],
        ["eb", "a|c", [limit(0)]],
        ["eb", "(a)", [limit(0)]],
        ["eb", "\\d", [limit(0)]],
        ["eb", "[xyz]", [limit(0)]],
        ["eb", "(?i)A", [limit(0)]],
        ["eb", "^a", [limit(0)]],
        ["eb", "^b", [limit(0)]],
        ["ab", "^c", [offsetOption(1), limit(0)]],
        ["eb", "\\Ab", [limit(0)]],
        ["eb", "(?i)^a", [limit(0)]],
        ["eb", "\\Kx", [limit(0)]],
        ["eb", "(?:a|c)?d", [limit(0)]],
        ["eb", "(-?)\\d", [limit(0)]],
        ["eb", "(*LIMIT_MATCH=0)a", []],
        ["e1", "^\\d+$", [limit(0)]],
        ["éb", "a", [Type.atom("unicode"), limit(0)]],
        ["e", "ab", [limit(0)]],
        ["e", "[^\\D1]", [limit(0)]],
        ["e", "[^\\w\\s]", [limit(0)]],
        ["é", "[^\\S\\n]", [Type.atom("unicode"), limit(0)]],
        ["é", "\\d", [Type.atom("unicode"), limit(0)]],
        ["é", "\\R", [Type.atom("unicode"), limit(0)]],
        ["é", "[a-c]", [Type.atom("unicode"), Type.atom("caseless"), limit(0)]],
        ["ey", "(?:(?=x)x|z)y", [limit(0)]],
        ["ey", "(?=x)(?i:X)y", [limit(0)]],
        ["e", "(?=[ab])(?:\\d|x)", [limit(0)]],
        ["e1", "(?=.)\\s\\d", [limit(0)]],
        ["e", "(?=a)\\s+", [limit(0)]],
        ["1", "(?=ab)\\d{2}", [limit(0)]],
        ["e", "\\b(?=a)\\s+", [limit(0)]],
        ["az", "(?=b)()a(?!(?-i))\\1?z", [limit(0)]],
        ["az", "(?x)(?=b)()a(?!(?x))\\1?z", [limit(0)]],
        ["bz", "(?=b)()a(?!(?i))\\1?z", [limit(0)]],
        ["bz", "(?=b)()a(?!(?x))\\1?z", [limit(0)]],
      ]) {
        assert.deepEqual(
          run(Type.bitstring(subject), Type.bitstring(pattern), [
            Type.atom("report_errors"),
            ...opts,
          ]),
          Type.atom("nomatch"),
          pattern,
        );
      }

      assert.deepEqual(
        run(Type.bitstring("eb"), compilePattern("a"), [
          Type.atom("report_errors"),
          limit(0),
        ]),
        Type.atom("nomatch"),
      );
    });

    it("a start where no match can begin doesn't reach the default match limit", () => {
      const words = "hello wonderful world and more";
      const unicode = Type.atom("unicode");

      for (const [subject, pattern, expected, ...opts] of [
        ["a".repeat(30) + "cb", "(?!(a+)+$)b", [31, 1]],
        [`${words} $`, "(?!(?:\\w+\\s?)+$)[^\\w\\s]+", [31, 1]],
        [`${words} xy`, "(?!(?:\\w+\\s?)+!)(?:(?=x)x|z)y", [31, 2]],
        [`${words} xy`, "(?=(?:\\w+\\s?)+;|x)(?i:X)y", [31, 2]],
        [`${words} $5`, "(?=(?:\\w+\\s?)+;|\\$)(?<n>\\$\\d)", [31, 2]],
        [`${words} 5`, "(?=(?:\\w+\\s?)+;|\\s)\\s\\d", [30, 2]],
        [`${words} $`, "(?!(?:\\w+\\s?)+$)[^\\w\\s]+", [31, 1], unicode],
      ]) {
        const result = run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("report_errors"),
          Type.tuple([
            Type.atom("capture"),
            Type.atom("first"),
            Type.atom("index"),
          ]),
          ...opts,
        ]);

        assert.deepEqual(
          result,
          Type.tuple([
            Type.atom("match"),
            Type.list([Type.tuple(expected.map((n) => Type.integer(n)))]),
          ]),
          pattern,
        );
      }
    });

    it("a start where a match may begin counts towards a match limit", () => {
      for (const [subject, pattern, ...opts] of [
        ["eb", "[ab]"],
        ["eb", "a*"],
        ["eb", "a?b"],
        ["eb", "(*NO_START_OPT)a"],
        ["eb", "a", Type.atom("no_start_optimize")],
        ["\n", "."],
        ["a", "[^a]"],
        ["eb", "\\d", Type.atom("ucp")],
        ["  ", "\\H"],
        ["éĨ", "è", Type.atom("unicode")],
        ["xa", "^a|b"],
        ["ab", "^b", offsetOption(1)],
        ["eb\na", "a", Type.atom("firstline")],
        ["eb", "\\A\\d"],
        ["eb", "\\G[xyz]"],
        ["eb", "\\K\\d"],
        ["ae", "(?=a)\\d"],
        ["eb", "(?i)k?[xy]", Type.atom("unicode")],
        ["", ".(*ACCEPT)"],
        ["", "\\C", Type.atom("unicode")],
        ["a", "(?=a)\\s+"],
        ["a", "(?=[ab])(?:\\d|x)"],
        ["a", "(?=a)(?:b){0}\\s"],
        ["ab", "(?=a)\\d{2}"],
        ["e", "(?!)(?=a)\\S+"],
        ["e", "(?=\\S)[^e]"],
        ["ł", "[a-z]", Type.atom("unicode"), Type.atom("caseless")],
        ["‰", "\\R", Type.atom("unicode")],
        ["é", "[^\\s]", Type.atom("unicode")],
        ["é1", "\\S1", Type.atom("unicode")],
        ["a", "(?:(?=a)\\d)+"],
        ["a", "(?=a|(?i)a)\\d"],
        ["a", "(?=(*MARK:x)a)\\d"],
        ["a", "(?m)(?=(?i)^)\\d"],
        ["a", "(?=[ab])(?=x){0}\\d"],
        ["b", "(?=(a|b){0}c)\\s"],
        ["1", "(?=[ab])(?!(?i))\\d"],
        ["1hello world", "(?=\\x00)\\d(?!(?:\\w+\\s?)+$)"],
        ["", "(?=[\\s\\S])"],
        ["\f", "\\R", Type.atom("bsr_anycrlf")],
        ["a", "(?=b)[a-aA]"],
        ["x", "()\\Ka(?!)\\1?"],
        ["c", "(?=(?<n>a)|(?<n>b))\\k<n>?c", Type.atom("dupnames")],
        ["d", "(?:a|b)|".repeat(1100) + "c"],
        ["c", "(?:a?|){1200}[bd]"],
        ["1z!", "(?!(?:\\w+\\s?)+$){2}+(?=a)\\dz"],
        ["a", "(?=(?(DEFINE)x)?a)\\d"],
        ["a", "(?=(?(VERSION>=99)x)a)\\d"],
        ["A", "(?=(?i:x|a){0}b)\\d"],
        ["b", "(?=(?(?=x)c|b){0}a)\\d"],
        ["az", "(?=b)()a(?!(?i))\\1?z"],
        // These settings change nothing, so PCRE2 makes the lookahead a (*FAIL)
        ["bz", "(?=b)()a(?!(?-i))\\1?z"],
        ["bz", "(?x)(?=b)()a(?!(?x))\\1?z"],
        ["bz", "(?=b)()a(?!(?x))\\1?z", Type.atom("extended")],
        ["az", "(?=b)()a(?!(?x))\\1?z"],
        ["az", "(?=b)()a(?!(?J))\\1?z"],
        ["1z!", "(?=(?<!x|y){0}a)\\d(*MARK:x)(?!(?:\\w+\\s?)+$)z"],
      ]) {
        assert.deepEqual(
          run(Type.bitstring(subject), Type.bitstring(pattern), [
            Type.atom("report_errors"),
            limitOption("match_limit", 0),
            ...opts,
          ]),
          Type.tuple([Type.atom("error"), Type.atom("match_limit")]),
          pattern,
        );
      }

      // Letters with a case variant above U+00FF
      for (const [byte, pattern] of [
        [0xff, "K"],
        [0xff, "k"],
        [0xff, "S"],
        [0xff, "s"],
        [0xff, "\\xb5"],
        [0xff, "\\xc5"],
        [0xff, "\\xe5"],
        [0x9e, "\\xdf"],
        [0x78, "\\xff"],
      ]) {
        assert.deepEqual(
          run(Bitstring.fromBytes([byte]), Type.bitstring(pattern), [
            Type.atom("report_errors"),
            limitOption("match_limit", 0),
            Type.atom("ucp"),
            Type.atom("caseless"),
          ]),
          Type.tuple([Type.atom("error"), Type.atom("match_limit")]),
          pattern,
        );
      }
    });

    it("a needed character can be any case variant", () => {
      const opts = [Type.atom("unicode"), Type.atom("caseless")];

      const runCaseless = (subject, pattern) =>
        run(Type.bitstring(subject), Type.bitstring(pattern), opts);

      assertMatchResult(runCaseless("aaK", "a+k"), [[0, 3]]);
      assertMatchResult(runCaseless("aa\u212a", "a+k"), [[0, 5]]);
      assertMatchResult(runCaseless("aak", "a+\u212a"), [[0, 3]]);
      assertMatchResult(runCaseless("aaſ", "a+S"), [[0, 4]]);
      assertMatchResult(runCaseless("aaẞ", "a+ß"), [[0, 5]]);
      assertMatchResult(runCaseless("aa\u1fd3", "a+\u0390"), [[0, 5]]);
      assertMatchResult(runCaseless("aa\u03b0", "a+\u1fe3"), [[0, 4]]);
      assertMatchResult(runCaseless("aa\ufb06", "a+\ufb05"), [[0, 5]]);
    });

    it("a repeat after \\C gives back only what matched", () => {
      const runUnicode = (subject, pattern, ...opts) =>
        run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("unicode"),
          ...opts.map((opt) => Type.atom(opt)),
        ]);

      const nomatch = Type.atom("nomatch");

      assert.deepEqual(runUnicode("🅅", "\\C\\C\\R?[^a]."), nomatch);
      assertMatchResult(runUnicode("éx", "^\\C(.*)\\1{0,3}éx", "caseless"), [
        [0, 3],
        [1, -1],
      ]);
    });

    it("doesn't start inside a character that can't start a match", () => {
      const runGlobal = (subject, pattern, ...opts) =>
        run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("unicode"),
          Type.atom("global"),
          ...opts.map((opt) => Type.atom(opt)),
        ]);

      const matches = (...indexes) =>
        Type.tuple([
          Type.atom("match"),
          Type.list(
            indexes.map(([start, length]) =>
              Type.list([
                Type.tuple([Type.integer(start), Type.integer(length)]),
              ]),
            ),
          ),
        ]);

      assert.deepEqual(runGlobal("€€", "\\S\\C"), matches([0, 4]));

      assert.deepEqual(
        runGlobal("€€", "\\S\\C", "no_start_optimize"),
        matches([0, 4], [4, 2]),
      );

      assert.deepEqual(runGlobal("€", "(?=\\S)\\C"), matches([0, 1]));

      assert.deepEqual(
        runGlobal("€", "(?=\\S)\\C", "no_start_optimize"),
        matches([0, 1], [1, 1], [2, 1]),
      );

      assert.deepEqual(runGlobal("€", "\\C"), matches([0, 1], [1, 1], [2, 1]));
    });

    it("doesn't match when fewer bytes are left than a match has characters", () => {
      const runUnicode = (subject, pattern, ...opts) =>
        run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("unicode"),
          ...opts.map((opt) => Type.atom(opt)),
        ]);

      const nomatch = Type.atom("nomatch");

      assert.deepEqual(runUnicode("b", "(aaa|b\\1?)\\C*"), nomatch);

      assertMatchResult(
        runUnicode("b", "(aaa|b\\1?)\\C*", "no_start_optimize"),
        [
          [0, 1],
          [0, 1],
        ],
      );
    });

    it("doesn't match a text too short for a backreference inside its own group", () => {
      const runText = (subject, pattern, ...opts) =>
        run(
          Type.bitstring(subject),
          Type.bitstring(pattern),
          opts.map((opt) => Type.atom(opt)),
        );

      const pattern = "(aa|b\\1?)";
      const nomatch = Type.atom("nomatch");

      assert.deepEqual(runText("b", pattern), nomatch);
      assert.deepEqual(runText("b", pattern, "unicode"), nomatch);
      assert.deepEqual(runText("b", "(?<x>aa|b\\k<x>?)"), nomatch);
      assert.deepEqual(runText("b", "(aa|b\\g{-1}?)"), nomatch);
      assert.deepEqual(runText("bdb", "(aa|b\\2?)(ccc|d\\1)"), nomatch);

      assertMatchResult(runText("bb", pattern), [
        [0, 1],
        [0, 1],
      ]);

      assertMatchResult(runText("b", pattern, "no_start_optimize"), [
        [0, 1],
        [0, 1],
      ]);
    });

    it("matches a group that calls itself after a word boundary at the end of the text", () => {
      const result = run(
        Type.bitstring("a"),
        Type.bitstring("a\\b(?1)c|(|(?=(?1)))a"),
        [],
      );

      assertMatchResult(result, [
        [0, 1],
        [0, 0],
      ]);
    });

    it("matches a group that calls itself after an empty match that notempty rejects", () => {
      const runNotempty = (subject, pattern) =>
        run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("notempty"),
        ]);

      assertMatchResult(runNotempty("ab", "(\\K|(?1)b)a(?1)"), [
        [1, 1],
        [0, 0],
      ]);

      assertMatchResult(runNotempty("a", "(a?|(?=(?1)))\\K(?1)"), [
        [0, 1],
        [0, 0],
      ]);
    });

    it("ignores a named (*SKIP) when its mark is in an atomic group or a lookahead", () => {
      for (const [subject, pattern] of [
        ["aa", "(a)(?1)(*SKIP:x)(?>(*:x))c|aa"],
        ["aa", "(a)(?1)(*SKIP:x)(?=(*:x))c|aa"],
        ["ab", "a(*SKIP:x)(?>(*:x))c|ab"],
      ]) {
        const result = run(
          Type.bitstring(subject),
          Type.bitstring(pattern),
          [],
        );

        assertMatchResult(result, [[0, 2]]);
      }
    });

    it("doesn't match a text too short for a call to a group around it that the match isn't in", () => {
      const runText = (subject, pattern, ...opts) =>
        run(
          Type.bitstring(subject),
          Type.bitstring(pattern),
          opts.map((opt) => Type.atom(opt)),
        );

      const pattern = "(?2)(x|(bbbb|c(?1)))";
      const nomatch = Type.atom("nomatch");

      assert.deepEqual(runText("cxx", pattern), nomatch);
      assert.deepEqual(runText("cxx", pattern, "unicode"), nomatch);
      assert.deepEqual(runText("xcx", "(x|(bbbb|c(?1)))(?2)"), nomatch);

      assertMatchResult(runText("cxx", pattern, "no_start_optimize"), [
        [0, 3],
        [2, 1],
      ]);
    });

    it("counts the bytes left for a backreference inside its own group", () => {
      const unicode = [Type.atom("unicode")];
      const nomatch = Type.atom("nomatch");

      assert.deepEqual(
        run(Bitstring.fromBytes([0xe9]), Type.bitstring("(aa|\\xE9\\1?)"), []),
        nomatch,
      );

      assertMatchResult(
        run(Type.bitstring("é"), Type.bitstring("(aa|é\\1?)"), unicode),
        [
          [0, 2],
          [0, 2],
        ],
      );

      assert.deepEqual(
        run(Type.bitstring("é"), Type.bitstring("(aaa|é\\1?)"), unicode),
        nomatch,
      );
    });

    it("doesn't match the rest of a text too short for a backreference inside its own group", () => {
      const runText = (subject, ...opts) =>
        run(Type.bitstring(subject), Type.bitstring("(aa|b\\1?)"), opts);

      const nomatch = Type.atom("nomatch");
      const offset = Type.tuple([Type.atom("offset"), Type.integer(1)]);
      const index = Type.tuple([Type.integer(0), Type.integer(1)]);

      assert.deepEqual(
        runText("bab", Type.atom("global")),
        Type.tuple([
          Type.atom("match"),
          Type.list([Type.list([index, index])]),
        ]),
      );

      assert.deepEqual(runText("xb", offset), nomatch);

      assertMatchResult(runText("xbx", offset), [
        [1, 1],
        [1, 1],
      ]);

      assert.deepEqual(runText("b", Type.atom("anchored")), nomatch);
      assert.deepEqual(runText("b", Type.atom("notempty")), nomatch);
    });

    it("a repeated \\X gives back joined characters together", () => {
      const runUnicode = (subject, pattern) =>
        run(Type.bitstring(subject), Type.bitstring(pattern), [
          Type.atom("unicode"),
        ]);

      const nomatch = Type.atom("nomatch");

      assertMatchResult(runUnicode("🇫🇷🇩🇪", "\\X*\\X"), [[0, 8]]);
      assert.deepEqual(runUnicode("🇫🇷🇩🇪", "^\\X*🇩"), nomatch);
      assert.deepEqual(runUnicode("a\u200d👦", "^\\X*👦"), nomatch);
      assertMatchResult(runUnicode("क्त", "^\\X*त"), [[0, 9]]);
    });

    it("uses the last match limit option", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("a"), [
        limitOption("match_limit", 0),
        limitOption("match_limit", 100),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("reports an exceeded match limit with report_errors", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("a"), [
        limitOption("match_limit", 0),
        Type.atom("report_errors"),
      ]);

      assert.deepEqual(
        result,
        Type.tuple([Type.atom("error"), Type.atom("match_limit")]),
      );
    });

    it("reports an exceeded recursion limit with report_errors", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("a"), [
        limitOption("match_limit_recursion", 0),
        Type.atom("report_errors"),
      ]);

      assert.deepEqual(
        result,
        Type.tuple([Type.atom("error"), Type.atom("match_limit_recursion")]),
      );
    });

    it("reports the match limit when both limits are exceeded with report_errors", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("a"), [
        limitOption("match_limit_recursion", 0),
        limitOption("match_limit", 0),
        Type.atom("report_errors"),
      ]);

      assert.deepEqual(
        result,
        Type.tuple([Type.atom("error"), Type.atom("match_limit")]),
      );
    });

    it("reports a limit set by a verb with report_errors", () => {
      const result = run(
        Type.bitstring("aaaaaaaaaab"),
        Type.bitstring("(*LIMIT_MATCH=5)(a+)+$"),
        [Type.atom("report_errors")],
      );

      assert.deepEqual(
        result,
        Type.tuple([Type.atom("error"), Type.atom("match_limit")]),
      );
    });

    it("reports an exceeded limit with report_errors and capture none", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("a"), [
        Type.atom("report_errors"),
        captureOption(Type.atom("none")),
        limitOption("match_limit", 0),
      ]);

      assert.deepEqual(
        result,
        Type.tuple([Type.atom("error"), Type.atom("match_limit")]),
      );
    });

    it("reports a limit exceeded after the first match of a global run with report_errors", () => {
      const result = run(
        Type.bitstring("x aaaaaaaaaaaaaaaaaaaac"),
        Type.bitstring("x|(a+)+$"),
        [
          Type.atom("global"),
          Type.atom("report_errors"),
          limitOption("match_limit", 50),
        ],
      );

      assert.deepEqual(
        result,
        Type.tuple([Type.atom("error"), Type.atom("match_limit")]),
      );
    });

    it("keeps the matches before an exceeded limit of a global run without report_errors", () => {
      const result = run(
        Type.bitstring("x aaaaaaaaaaaaaaaaaaaac"),
        Type.bitstring("x|(a+)+$"),
        [Type.atom("global"), limitOption("match_limit", 50)],
      );

      assertGlobalMatchResult(result, [[[0, 1]]]);
    });

    it("stops at the default match limit", () => {
      const cases = [
        ["a".repeat(24) + "b", "(a+)+$"],
        ["a".repeat(24) + "b", "(a|a)*$"],
        ["a".repeat(23) + "xb", "(.*)*x$"],
      ];

      for (const [subject, pattern] of cases) {
        assert.deepEqual(
          run(Type.bitstring(subject), Type.bitstring(pattern), []),
          Type.atom("nomatch"),
          pattern,
        );

        assert.deepEqual(
          run(Type.bitstring(subject), Type.bitstring(pattern), [
            Type.atom("report_errors"),
          ]),
          Type.tuple([Type.atom("error"), Type.atom("match_limit")]),
          pattern,
        );
      }
    }).timeout(60_000);

    it("stops a global run at the default match limit", () => {
      const subject = Type.bitstring("x " + "a".repeat(24) + "b");
      const pattern = Type.bitstring("x|(a+)+$");

      assertGlobalMatchResult(run(subject, pattern, [Type.atom("global")]), [
        [[0, 1]],
      ]);

      assert.deepEqual(
        run(subject, pattern, [
          Type.atom("global"),
          Type.atom("report_errors"),
        ]),
        Type.tuple([Type.atom("error"), Type.atom("match_limit")]),
      );
    }).timeout(30_000);

    it("gives no match on a text too short for a pattern that could reach the match limit", () => {
      const cases = [
        ["a".repeat(25), "(?:a|aa){30}"],
        ["a".repeat(25), "(?:a|a){30}"],
        ["a".repeat(35), "(?:a|aa){36}"],
      ];

      const opts = [Type.atom("report_errors")];

      for (const [subject, pattern] of cases) {
        assert.deepEqual(
          run(Type.bitstring(subject), Type.bitstring(pattern), opts),
          Type.atom("nomatch"),
          pattern,
        );
      }

      assert.deepEqual(
        run(
          Type.bitstring("a".repeat(25)),
          Type.bitstring("(*NO_START_OPT)(?:a|a){30}"),
          opts,
        ),
        Type.tuple([Type.atom("error"), Type.atom("match_limit")]),
      );
    }).timeout(30_000);

    it("gives no match at the end of a text for a pattern that could reach the match limit", () => {
      const result = run(
        Type.bitstring("1"),
        Type.bitstring("(?:a?|c?){25}\\d"),
        [Type.atom("global"), Type.atom("report_errors")],
      );

      assertGlobalMatchResult(result, [[[0, 1]]]);
    }).timeout(30_000);

    it("gives no match or the match limit error in a text without a character that every match has", () => {
      const group = "([ab]{1,9}){1,9}";
      const limitError = Type.tuple([
        Type.atom("error"),
        Type.atom("match_limit"),
      ]);

      // The ends of the patterns that PCRE2 knows no character of with each option
      const cases = [
        [[], []],
        [["ucp"], ["k", "xk*", "[k]"]],
        [["unicode"], ["é", "k", "xk*", "[k]", "中"]],
      ];

      const runWith = (subject, pattern, opts) =>
        run(
          Type.bitstring(subject),
          Type.bitstring(pattern),
          ["report_errors", ...opts].map(Type.atom),
        );

      const subject = "a".repeat(40);

      for (const [opts, unknownEnds] of cases) {
        for (const end of [
          "é",
          "k",
          "xé",
          "xk",
          "xk*",
          "x(?:k)*",
          "[k]",
          "中",
        ]) {
          const pattern = group + end;
          const message = `${pattern} ${opts}`;

          assert.deepEqual(
            runWith(subject, pattern, opts),
            Type.atom("nomatch"),
            message,
          );

          assert.deepEqual(
            runWith(subject, pattern, ["caseless", ...opts]),
            unknownEnds.includes(end) ? limitError : Type.atom("nomatch"),
            message,
          );
        }
      }

      // PCRE2 still looks for the é
      assert.deepEqual(
        runWith(subject, group + "é(?i:k)", ["unicode"]),
        Type.atom("nomatch"),
      );

      // PCRE2 still looks for the x
      assert.deepEqual(
        runWith(subject + "x", group + "xk", ["caseless", "unicode"]),
        limitError,
      );
    }).timeout(120_000);

    it("wants a repeat before a character that every match has only in an anchored pattern", () => {
      const limitError = Type.tuple([
        Type.atom("error"),
        Type.atom("match_limit"),
      ]);

      const nomatch = Type.atom("nomatch");

      const cases = [
        ["(?:a|a){30}b", [], nomatch],
        ["^(?:a|a){30}b", [], limitError],
        ["(?(?=^)^|^)(?:a|a){30}b", [], limitError],
        ["(?:x|^){0}(?:a|a){30}b", [], limitError],
        ["^(?:a|a){30,31}b", [], nomatch],
        ["^(?:a|a){30}b", ["multiline"], nomatch],
        ["(?:a|a){30}b", ["anchored"], limitError],
      ];

      for (const [pattern, opts, expected] of cases) {
        assert.deepEqual(
          run(
            Type.bitstring("a".repeat(40)),
            Type.bitstring(pattern),
            ["report_errors", ...opts].map(Type.atom),
          ),
          expected,
          pattern,
        );
      }
    }).timeout(60_000);

    it("tries only the first start when PCRE2 takes the pattern as anchored", () => {
      const pattern = Type.bitstring("(?:x|^){0}a(?:a|a)*b");
      const match = (start, length) =>
        Type.tuple([
          Type.atom("match"),
          Type.list([Type.tuple([Type.integer(start), Type.integer(length)])]),
        ]);

      assert.deepEqual(run(Type.bitstring("ab"), pattern, []), match(0, 2));

      assert.deepEqual(
        run(Type.bitstring("cab"), pattern, []),
        Type.atom("nomatch"),
      );

      assert.deepEqual(
        run(Type.bitstring("cab"), pattern, [
          Type.tuple([Type.atom("offset"), Type.integer(1)]),
        ]),
        match(1, 2),
      );
    });

    it("looks for a character that every match has only after the first one", () => {
      const limitError = Type.tuple([
        Type.atom("error"),
        Type.atom("match_limit"),
      ]);

      const nomatch = Type.atom("nomatch");

      const cases = [
        ['"(?:[^"]+)*"', [], '"', nomatch],
        ['^"(?:[^"]+)*"', [], '"', nomatch],
        ['"(?:[^"]+)*"', ["anchored"], '"', nomatch],
        ["x(?:[^x]+)*X", ["caseless"], "x", nomatch],
        ['(?m)^"(?:[^"]+)*"', [], '"', limitError],
        ['"?(?:[^"]+)*"', [], '"', limitError],
        ["\\*\\*(?:[^*]+)*\\*\\*", [], "**", limitError],
        ["é(?:[^é]+)*é", ["unicode"], "é", limitError],
      ];

      for (const [pattern, opts, start, expected] of cases) {
        assert.deepEqual(
          run(
            Type.bitstring(start + "a".repeat(44)),
            Type.bitstring(pattern),
            ["report_errors", ...opts].map(Type.atom),
          ),
          expected,
          pattern,
        );
      }
    }).timeout(60_000);

    it("doesn't look for a character that every match has in 5,000 bytes when anchored", () => {
      const limitError = Type.tuple([
        Type.atom("error"),
        Type.atom("match_limit"),
      ]);

      const nomatch = Type.atom("nomatch");

      const cases = [
        ["^(?:a|a)+b", [], "a", 4_999, nomatch],
        ["^(?:a|a)+b", [], "a", 5_000, limitError],
        ["\\A(?:a|a)+b", [], "a", 5_000, limitError],
        ["(?:a|a)+b", [], "a", 5_000, nomatch],
        ["(?:a|a)+b", ["anchored"], "a", 5_000, limitError],
        [".*(?:a|a)+b", ["dotall"], "a", 4_999, nomatch],
        [".*(?:a|a)+b", ["dotall"], "a", 5_000, limitError],
        [".*(?:a|a)+b", [], "a", 5_000, nomatch],
        ["(?>.*)(?:a|a)+b", ["dotall"], "a", 5_000, nomatch],
        ["^(?:é|é)+b", ["unicode"], "é", 2_499, nomatch],
        ["^(?:é|é)+b", ["unicode"], "é", 2_500, limitError],
        ["(?:é|é)+b", ["anchored", "unicode"], "é", 2_499, nomatch],
        ["(?:é|é)+b", ["anchored", "unicode"], "é", 2_500, limitError],
      ];

      for (const [pattern, opts, character, count, expected] of cases) {
        assert.deepEqual(
          run(
            Type.bitstring(character.repeat(count)),
            Type.bitstring(pattern),
            [
              Type.atom("report_errors"),
              Type.tuple([Type.atom("match_limit"), Type.integer(2_000)]),
              ...opts.map(Type.atom),
            ],
          ),
          expected,
          `${pattern} ${opts} ${count}`,
        );
      }
    }).timeout(60_000);

    it("returns nomatch on runaway recursion with report_errors", () => {
      const result = run(Type.bitstring("a"), Type.bitstring("a?(?R)"), [
        Type.atom("report_errors"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("returns nomatch instead of a limit on a group that calls itself at the same position", () => {
      const result = run(
        Type.bitstring("aaaa"),
        Type.bitstring("(.|(?1)a*)[xy]"),
        [Type.atom("report_errors"), limitOption("match_limit", 500)],
      );

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("matches a group that calls itself at the same position but looks further ahead each time", () => {
      const result = run(Type.bitstring("acc"), Type.bitstring("^(a|(?1)c)$"), [
        Type.atom("report_errors"),
      ]);

      assertMatchResult(result, [
        [0, 3],
        [0, 3],
      ]);
    });

    it("matches with report_errors", () => {
      const result = run(Type.bitstring("abc"), Type.bitstring("b"), [
        Type.atom("report_errors"),
      ]);

      assertMatchResult(result, [[1, 1]]);
    });

    it("returns nomatch without a match with report_errors", () => {
      const result = run(Type.bitstring("abc"), Type.bitstring("x"), [
        Type.atom("report_errors"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("returns nomatch without a match in a global run with report_errors", () => {
      const result = run(Type.bitstring("abc"), Type.bitstring("x"), [
        Type.atom("global"),
        Type.atom("report_errors"),
      ]);

      assert.deepEqual(result, Type.atom("nomatch"));
    });

    it("returns a compile error with report_errors", () => {
      const result = run(Type.bitstring(""), Type.bitstring("("), [
        Type.atom("report_errors"),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 1);
    });

    it("returns a compile error of a global run with report_errors", () => {
      const result = run(Type.bitstring(""), Type.bitstring("("), [
        Type.atom("report_errors"),
        Type.atom("global"),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 1);
    });

    it("returns a compile error with byte error position in unicode mode with report_errors", () => {
      const result = run(Type.bitstring(""), Type.bitstring("é("), [
        Type.atom("report_errors"),
        Type.atom("unicode"),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 3);
    });

    it("returns a compile error of a charlist pattern in unicode mode with report_errors", () => {
      const result = run(Type.bitstring(""), Type.charlist("é("), [
        Type.atom("report_errors"),
        Type.atom("unicode"),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 3);
    });

    it("compile error wins over subject error in byte mode with report_errors", () => {
      const result = run(Type.atom("x"), Type.bitstring("("), [
        Type.atom("report_errors"),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 1);
    });

    it("compile error wins over invalid UTF-8 subject in unicode mode with report_errors", () => {
      const result = run(Bitstring.fromBytes([255]), Type.bitstring("("), [
        Type.atom("report_errors"),
        Type.atom("unicode"),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 1);
    });

    it("compile error wins over non-binary bitstring subject in unicode mode with report_errors", () => {
      const result = run(Type.bitstring([1]), Type.bitstring("("), [
        Type.atom("report_errors"),
        Type.atom("unicode"),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 1);
    });

    it("compile error wins over offset error with report_errors", () => {
      const result = run(Type.bitstring(""), Type.bitstring("("), [
        Type.atom("report_errors"),
        offsetOption(5),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 1);
    });

    it("compile error wins over capture spec error with report_errors", () => {
      const result = run(Type.bitstring(""), Type.bitstring("("), [
        Type.atom("report_errors"),
        captureOption(Type.atom("bogus")),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 1);
    });

    it("returns a compile error on UTF pattern verb with never_utf and report_errors", () => {
      const result = run(Type.bitstring(""), Type.bitstring("(*UTF)a"), [
        Type.atom("report_errors"),
        Type.atom("never_utf"),
      ]);

      assertCompileErrorResult(
        result,
        "using UTF is disabled by the application",
        6,
      );
    });

    it("returns a compile error on never_utf and unicode option clash with report_errors", () => {
      const result = run(Type.bitstring(""), Type.bitstring("a"), [
        Type.atom("report_errors"),
        Type.atom("never_utf"),
        Type.atom("unicode"),
      ]);

      assertCompileErrorResult(
        result,
        "using UTF is disabled by the application",
        0,
      );
    });

    it("never_utf and unicode option clash wins over invalid UTF-8 pattern with report_errors", () => {
      const result = run(Type.bitstring(""), Bitstring.fromBytes([255]), [
        Type.atom("report_errors"),
        Type.atom("never_utf"),
        Type.atom("unicode"),
      ]);

      assertCompileErrorResult(
        result,
        "using UTF is disabled by the application",
        0,
      );
    });

    it("never_utf and unicode option clash wins over invalid UTF-8 subject with report_errors", () => {
      const result = run(Bitstring.fromBytes([255]), Type.bitstring("a"), [
        Type.atom("report_errors"),
        Type.atom("never_utf"),
        Type.atom("unicode"),
      ]);

      assertCompileErrorResult(
        result,
        "using UTF is disabled by the application",
        0,
      );
    });

    it("returns a disabled UTF error past the last start verb with never_utf and report_errors", () => {
      assertCompileErrorResult(
        run(Type.bitstring(""), Type.bitstring("(*UTF)(*CR)a"), [
          Type.atom("report_errors"),
          Type.atom("never_utf"),
        ]),
        "using UTF is disabled by the application",
        11,
      );
    });

    it("returns a disabled UTF error past the start verbs with never_utf, unicode and report_errors", () => {
      for (const [source, position] of [
        ["(*CR)a", 5],
        ["(*UTF)a", 6],
        ["(*UCP)a", 6],
        ["(*CR)(*UTF)a", 11],
      ]) {
        assertCompileErrorResult(
          run(Type.bitstring(""), Type.bitstring(source), [
            Type.atom("report_errors"),
            Type.atom("never_utf"),
            Type.atom("unicode"),
          ]),
          "using UTF is disabled by the application",
          position,
        );
      }
    });

    it("returns a disabled UTF error past the start verbs of a charlist pattern with never_utf, unicode and report_errors", () => {
      assertCompileErrorResult(
        run(Type.bitstring(""), Type.charlist("(*CR)é"), [
          Type.atom("report_errors"),
          Type.atom("never_utf"),
          Type.atom("unicode"),
        ]),
        "using UTF is disabled by the application",
        5,
      );
    });

    it("disabled UTF error past the start verbs wins over invalid UTF-8 pattern with report_errors", () => {
      assertCompileErrorResult(
        run(
          Type.bitstring(""),
          Bitstring.fromBytes([...ERTS.utf8Encoder.encode("(*CR)"), 255]),
          [
            Type.atom("report_errors"),
            Type.atom("never_utf"),
            Type.atom("unicode"),
          ],
        ),
        "using UTF is disabled by the application",
        5,
      );
    });

    it("invalid UTF-8 subject wins over compile error with capture type list and report_errors", () => {
      for (const valueSpec of ["all", "none"]) {
        assertPlainRunError(() =>
          run(Bitstring.fromBytes([255]), Type.bitstring("("), [
            Type.atom("report_errors"),
            Type.atom("unicode"),
            captureOption(Type.atom(valueSpec), "list"),
          ]),
        );
      }
    });

    it("non-binary bitstring subject wins over compile error with capture type list and report_errors", () => {
      assertPlainRunError(() =>
        run(Type.bitstring([1]), Type.bitstring("("), [
          Type.atom("report_errors"),
          Type.atom("unicode"),
          captureOption(Type.atom("all"), "list"),
        ]),
      );
    });

    it("invalid UTF-8 subject wins over never_utf and unicode option clash with capture type list and report_errors", () => {
      assertPlainRunError(() =>
        run(Bitstring.fromBytes([255]), Type.bitstring("a"), [
          Type.atom("report_errors"),
          Type.atom("unicode"),
          Type.atom("never_utf"),
          captureOption(Type.atom("all"), "list"),
        ]),
      );
    });

    it("returns a compile error of a valid subject with capture type list and report_errors", () => {
      const result = run(Type.bitstring("é"), Type.bitstring("("), [
        Type.atom("report_errors"),
        Type.atom("unicode"),
        captureOption(Type.atom("all"), "list"),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 1);
    });

    it("compile error wins over invalid UTF-8 subject in a global run with capture type list and report_errors", () => {
      const result = run(Bitstring.fromBytes([255]), Type.bitstring("("), [
        Type.atom("report_errors"),
        Type.atom("unicode"),
        Type.atom("global"),
        captureOption(Type.atom("all"), "list"),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 1);
    });

    it("compile error wins over invalid UTF-8 subject when the last capture type isn't list with report_errors", () => {
      const result = run(Bitstring.fromBytes([255]), Type.bitstring("("), [
        Type.atom("report_errors"),
        Type.atom("unicode"),
        captureOption(Type.atom("all"), "list"),
        captureOption(Type.atom("all")),
      ]);

      assertCompileErrorResult(result, "missing closing parenthesis", 1);
    });

    it("returns a compile error on invalid UTF-8 pattern in unicode mode with report_errors", () => {
      const result = run(Type.bitstring(""), Bitstring.fromBytes([255]), [
        Type.atom("report_errors"),
        Type.atom("unicode"),
      ]);

      assertCompileErrorResult(
        result,
        "UTF-8 error: illegal byte (0xfe or 0xff)",
        0,
      );
    });

    it("returns a compile error on invalid UTF-8 pattern with a charlist subject in unicode mode with report_errors", () => {
      const result = run(Type.charlist("ab"), Bitstring.fromBytes([255]), [
        Type.atom("report_errors"),
        Type.atom("unicode"),
      ]);

      assertCompileErrorResult(
        result,
        "UTF-8 error: illegal byte (0xfe or 0xff)",
        0,
      );
    });

    it("matches in unicode mode with report_errors", () => {
      const result = run(Type.bitstring("éb"), Type.bitstring("b"), [
        Type.atom("report_errors"),
        Type.atom("unicode"),
      ]);

      assertMatchResult(result, [[2, 1]]);
    });

    it("raises plain ArgumentError on non-chardata subject in unicode mode with report_errors", () => {
      assertPlainRunError(() =>
        run(Type.atom("x"), Type.bitstring("("), [
          Type.atom("report_errors"),
          Type.atom("unicode"),
        ]),
      );
    });

    it("raises plain ArgumentError on invalid UTF-8 subject in unicode mode with report_errors", () => {
      assertPlainRunError(() =>
        run(Bitstring.fromBytes([255]), Type.bitstring("a"), [
          Type.atom("report_errors"),
          Type.atom("unicode"),
        ]),
      );
    });

    it("invalid UTF-8 subject with a charlist pattern wins over never_utf and unicode option clash with report_errors", () => {
      assertPlainRunError(() =>
        run(Bitstring.fromBytes([255]), Type.charlist("a"), [
          Type.atom("report_errors"),
          Type.atom("never_utf"),
          Type.atom("unicode"),
        ]),
      );
    });

    it("raises plain ArgumentError on invalid UTF-8 in pattern char data with report_errors", () => {
      assertPlainRunError(() =>
        run(
          Type.bitstring(""),
          Type.improperList([Type.bitstring("a"), Bitstring.fromBytes([255])]),
          [Type.atom("report_errors"), Type.atom("unicode")],
        ),
      );
    });

    it("raises ArgumentError on invalid option with report_errors", () => {
      assertBoxedError(
        () =>
          run(Type.bitstring(""), Type.bitstring("("), [
            Type.atom("report_errors"),
            Type.tuple([Type.atom("newline"), Type.atom("bogus")]),
          ]),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [
            2,
            "could not parse regular expression\nmissing closing parenthesis on character 1",
          ],
          [3, "invalid options"],
        ]),
      );
    });

    it("raises ArgumentError on non-iodata pattern with report_errors", () => {
      assertRunError(
        () =>
          run(Type.bitstring(""), Type.atom("x"), [Type.atom("report_errors")]),
        2,
        "neither an iodata term nor a compiled regular expression",
      );
    });

    it("raises ArgumentError on non-iodata subject", () => {
      assertRunError(
        () => run(Type.atom("abc"), Type.bitstring("a")),
        1,
        "not an iodata term",
      );
    });

    it("raises ArgumentError on non-binary bitstring subject", () => {
      assertRunError(
        () => run(Type.bitstring([1]), Type.bitstring("a")),
        1,
        "not an iodata term",
      );
    });

    it("raises ArgumentError on subject code point above 255 in byte mode", () => {
      assertRunError(
        () => run(Type.list([Type.integer(256)]), Type.bitstring("a")),
        1,
        "not an iodata term",
      );
    });

    it("raises ArgumentError on non-iodata pattern", () => {
      assertRunError(
        () => run(Type.bitstring("x"), Type.atom("foo")),
        2,
        "neither an iodata term nor a compiled regular expression",
      );
    });

    it("raises ArgumentError on exported pattern", () => {
      assertRunError(
        () => run(Type.bitstring("ab"), exportPattern("ab")),
        2,
        "neither an iodata term nor a compiled regular expression",
      );
    });

    it("raises ArgumentError on non-binary bitstring pattern", () => {
      assertRunError(
        () => run(Type.bitstring("x"), Type.bitstring([1])),
        2,
        "neither an iodata term nor a compiled regular expression",
      );
    });

    it("raises ArgumentError on pattern code point above 255 in byte mode", () => {
      assertRunError(
        () => run(Type.bitstring("x"), Type.list([Type.integer(256)])),
        2,
        "neither an iodata term nor a compiled regular expression",
      );
    });

    it("raises ArgumentError on unknown compiled pattern reference", () => {
      const rePattern = Type.tuple([
        Type.atom("re_pattern"),
        Type.integer(0),
        Type.integer(0),
        Type.integer(0),
        Erlang["make_ref/0"](),
      ]);

      assertRunError(
        () => run(Type.bitstring("x"), rePattern),
        2,
        "neither an iodata term nor a compiled regular expression",
      );
    });

    it("raises ArgumentError on non-chardata pattern with the unicode option", () => {
      assertRunError(
        () =>
          run(Type.bitstring("x"), Type.atom("foo"), [Type.atom("unicode")]),
        2,
        "neither an iodata term nor a compiled regular expression",
      );
    });

    it("raises ArgumentError on invalid raw pattern", () => {
      assertRunError(
        () => run(Type.bitstring("abc"), Type.bitstring("a{2,1}")),
        2,
        "could not parse regular expression\nnumbers out of order in {} quantifier on character 5",
      );
    });

    it("raises ArgumentError with byte error position in unicode mode", () => {
      assertRunError(
        () =>
          run(Type.bitstring("x"), Type.bitstring("é("), [
            Type.atom("unicode"),
          ]),
        2,
        "could not parse regular expression\nmissing closing parenthesis on character 3",
      );
    });

    it("raises ArgumentError on invalid UTF-8 after a UTF pattern verb", () => {
      const pattern = Type.improperList([
        Type.bitstring("(*UTF)"),
        Bitstring.fromBytes([255]),
      ]);

      assertRunError(
        () => run(Type.bitstring("x"), pattern),
        2,
        "could not parse regular expression\nUTF-8 error: illegal byte (0xfe or 0xff) on character 6",
      );
    });

    it("raises ArgumentError on invalid option", () => {
      assertRunError(
        () => run(Type.bitstring("x"), Type.bitstring("a"), [Type.atom("bad")]),
        3,
        "invalid options",
      );
    });

    it("raises ArgumentError on non-list options", () => {
      assertRunError(
        () =>
          Erlang_Re["run/3"](
            Type.bitstring("x"),
            Type.bitstring("a"),
            Type.atom("bad"),
          ),
        3,
        "invalid options",
      );
    });

    it("raises ArgumentError on improper options list", () => {
      const options = Type.improperList([
        Type.atom("anchored"),
        Type.atom("bad"),
      ]);

      assertRunError(
        () =>
          Erlang_Re["run/3"](Type.bitstring("x"), Type.bitstring("a"), options),
        3,
        "invalid options",
      );
    });

    it("combines subject and pattern errors", () => {
      assertBoxedError(
        () => run(Type.atom("a"), Type.atom("b")),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an iodata term"],
          [2, "neither an iodata term nor a compiled regular expression"],
        ]),
      );
    });

    it("combines pattern and options errors", () => {
      assertBoxedError(
        () =>
          run(Type.bitstring("x"), Type.bitstring("a{2,1}"), [
            Type.atom("bad"),
          ]),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [
            2,
            "could not parse regular expression\nnumbers out of order in {} quantifier on character 5",
          ],
          [3, "invalid options"],
        ]),
      );
    });

    it("combines subject and options errors", () => {
      assertBoxedError(
        () => run(Type.atom("a"), Type.bitstring("ok"), [Type.atom("bad")]),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an iodata term"],
          [3, "invalid options"],
        ]),
      );
    });

    it("combines subject, pattern and options errors", () => {
      assertBoxedError(
        () => run(Type.atom("a"), Type.atom("b"), [Type.atom("bad")]),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an iodata term"],
          [2, "neither an iodata term nor a compiled regular expression"],
          [3, "invalid options"],
        ]),
      );
    });

    it("combines pattern shape and options errors with the unicode option", () => {
      assertBoxedError(
        () =>
          run(Type.bitstring("x"), Type.atom("foo"), [
            Type.atom("unicode"),
            Type.atom("bad"),
          ]),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [2, "neither an iodata term nor a compiled regular expression"],
          [3, "invalid options"],
        ]),
      );
    });

    it("subject error wins over compile option error with a compiled pattern", () => {
      assertRunError(
        () =>
          run(Type.atom("abc"), compilePattern("b"), [Type.atom("caseless")]),
        1,
        "not an iodata term",
      );
    });

    it("options error wins over unicode conversion errors", () => {
      assertRunError(
        () =>
          run(Type.bitstring("x"), Bitstring.fromBytes([255]), [
            Type.atom("unicode"),
            Type.atom("bad"),
          ]),
        3,
        "invalid options",
      );
    });

    it("raises plain ArgumentError on compile option with a compiled pattern", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("x"), compilePattern("b"), [Type.atom("caseless")]),
      );
    });

    it("raises plain ArgumentError on unicode option with a compiled pattern", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("x"), compilePattern("b"), [Type.atom("unicode")]),
      );
    });

    it("raises plain ArgumentError on invalid UTF-8 pattern with the unicode option", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("x"), Bitstring.fromBytes([255]), [
          Type.atom("unicode"),
        ]),
      );
    });

    it("raises plain ArgumentError on invalid pattern char data with the unicode option", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("x"), Type.list([Type.atom("bad")]), [
          Type.atom("unicode"),
        ]),
      );
    });

    it("raises plain ArgumentError on surrogate pattern code point with the unicode option", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("x"), Type.list([Type.integer(0xd800)]), [
          Type.atom("unicode"),
        ]),
      );
    });

    it("raises plain ArgumentError on never_utf and unicode option clash", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("x"), Type.bitstring("a"), [
          Type.atom("unicode"),
          Type.atom("never_utf"),
        ]),
      );
    });

    it("raises plain ArgumentError on UTF pattern verb with never_utf option", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("x"), Type.bitstring("(*UTF)a"), [
          Type.atom("never_utf"),
        ]),
      );
    });

    it("raises plain ArgumentError on bad subject with parse error and unicode option", () => {
      assertPlainRunError(() =>
        run(Type.atom("abc"), Type.bitstring("a{2,1}"), [Type.atom("unicode")]),
      );
    });

    it("raises plain ArgumentError on non-chardata subject with the unicode option", () => {
      assertPlainRunError(() =>
        run(Type.atom("abc"), Type.bitstring("a"), [Type.atom("unicode")]),
      );
    });

    it("raises plain ArgumentError on surrogate subject code point with the unicode option", () => {
      assertPlainRunError(() =>
        run(Type.list([Type.integer(0xd800)]), Type.bitstring("a"), [
          Type.atom("unicode"),
        ]),
      );
    });

    it("raises plain ArgumentError on a character split between a binary and an integer with the unicode option", () => {
      const subject = Type.list([
        Bitstring.fromBytes([195]),
        Type.integer(169),
      ]);

      assertPlainRunError(() =>
        run(subject, Type.bitstring("a"), [Type.atom("unicode")]),
      );
    });

    it("raises plain ArgumentError on parse error with a charlist subject and the unicode option", () => {
      assertPlainRunError(() =>
        run(Type.charlist("a"), Type.bitstring("("), [Type.atom("unicode")]),
      );
    });

    it("raises plain ArgumentError on parse error in a charlist pattern with the unicode option", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.charlist("("), [Type.atom("unicode")]),
      );
    });

    it("raises plain ArgumentError on invalid UTF-8 subject with a charlist pattern and the unicode option", () => {
      assertPlainRunError(() =>
        run(Bitstring.fromBytes([255]), Type.charlist("("), [
          Type.atom("unicode"),
        ]),
      );
    });

    it("raises plain ArgumentError on non-binary bitstring subject with a charlist pattern and the unicode option", () => {
      assertPlainRunError(() =>
        run(Type.bitstring([0, 0, 1]), Type.charlist("a"), [
          Type.atom("unicode"),
        ]),
      );
    });

    it("raises plain ArgumentError on non-binary bitstring pattern with a charlist subject and the unicode option", () => {
      assertPlainRunError(() =>
        run(Type.charlist("a"), Type.bitstring([0, 0, 1]), [
          Type.atom("unicode"),
        ]),
      );
    });

    it("raises plain ArgumentError on non-binary bitstring subject in a global run with the unicode option", () => {
      assertPlainRunError(() =>
        run(Type.bitstring([0, 0, 1]), Type.bitstring("a"), [
          Type.atom("unicode"),
          Type.atom("global"),
        ]),
      );
    });

    it("raises plain ArgumentError on non-iodata subject in a global run", () => {
      assertPlainRunError(() =>
        run(Type.atom("abc"), Type.bitstring("a"), [Type.atom("global")]),
      );
    });

    it("raises plain ArgumentError on non-iodata subject in a global run with a compiled pattern", () => {
      assertPlainRunError(() =>
        run(Type.atom("abc"), compilePattern("a"), [Type.atom("global")]),
      );
    });

    it("raises ArgumentError on non-iodata subject with a compiled UTF verb pattern", () => {
      assertRunError(
        () => run(Type.atom("abc"), compilePattern("(*UTF)a")),
        1,
        "not an iodata term",
      );
    });

    it("raises ArgumentError on an integer above 255 in a list subject with a compiled UTF verb pattern", () => {
      const compiled = compilePattern("(*UTF).");
      const subject = Type.list([Type.integer(300)]);

      assertRunError(() => run(subject, compiled), 1, "not an iodata term");

      assertPlainRunError(() => run(subject, compiled, [Type.atom("global")]));
    });

    it("raises ArgumentError on parse error with an invalid UTF-8 subject in a global run with the unicode option", () => {
      assertRunError(
        () =>
          run(Bitstring.fromBytes([255]), Type.bitstring("("), [
            Type.atom("unicode"),
            Type.atom("global"),
          ]),
        2,
        "could not parse regular expression\nmissing closing parenthesis on character 1",
      );
    });

    it("raises ArgumentError on invalid option with a charlist subject and the unicode option", () => {
      assertRunError(
        () =>
          run(Type.charlist("a"), Type.bitstring("a"), [
            Type.atom("unicode"),
            Type.atom("banana"),
          ]),
        3,
        "invalid options",
      );
    });

    it("raises ArgumentError on non-chardata pattern with a charlist subject and the unicode option", () => {
      assertRunError(
        () => run(Type.charlist("a"), Type.atom("x"), [Type.atom("unicode")]),
        2,
        "neither an iodata term nor a compiled regular expression",
      );
    });

    it("raises plain ArgumentError on invalid UTF-8 subject with a unicode compiled pattern", () => {
      const compiled = compilePattern("é", [Type.atom("unicode")]);

      const subject = Bitstring.fromBytes([255, 97, 98]);

      assertPlainRunError(() => run(subject, compiled));
    });

    it("raises plain ArgumentError on non-iodata subject with a unicode compiled pattern", () => {
      const compiled = compilePattern("é", [Type.atom("unicode")]);

      assertPlainRunError(() => run(Type.atom("abc"), compiled));
    });

    it("raises plain ArgumentError on invalid UTF-8 subject with a UTF verb pattern", () => {
      assertPlainRunError(() =>
        run(Bitstring.fromBytes([255]), Type.bitstring("(*UTF)é")),
      );
    });

    it("raises plain ArgumentError on invalid UTF-8 that a run with an offset looks at in unicode mode", () => {
      const global = Type.atom("global");
      const listCapture = captureOption(Type.atom("all"), "list");
      const unicode = Type.atom("unicode");

      for (const [bytes, pattern, opts] of [
        [[255, 98], "\\bb", [offsetOption(1)]],
        [[255, 98], "\\Ab|b", [offsetOption(1)]],
        [[255, 98], "b(?:\\b){0}", [offsetOption(1)]],
        [[255, 98], "b", [offsetOption(1), listCapture]],
        [[255, 98], "b", [global]],
        [[255, 98], "b", [offsetOption(0)]],
        [[255, 98], "b", [offsetOption(5)]],
        [[98, 255], "b", [offsetOption(1)]],
        [[255, 0xa9, 98], "b", [offsetOption(1)]],
        [[255, 97, 98], "(?<=..)b", [offsetOption(2)]],
        [[255, 0xc3, 0xa9, 98], "b", [offsetOption(2)]],
      ]) {
        assertPlainRunError(() =>
          run(Bitstring.fromBytes(bytes), Type.bitstring(pattern), [
            unicode,
            ...opts,
          ]),
        );
      }

      const subject = Bitstring.fromBytes([255, 98]);
      const compiled = compilePattern("b", [unicode]);

      assertPlainRunError(() =>
        run(subject, compiled, [offsetOption(1), listCapture]),
      );

      // The server converts these before it runs them
      assertPlainRunError(() =>
        run(subject, Type.charlist("b"), [unicode, offsetOption(1)]),
      );

      const listSubject = Type.list([
        Bitstring.fromBytes([255]),
        Type.integer(98),
      ]);

      for (const [pattern, opts] of [
        [Type.bitstring("b"), [unicode]],
        [compiled, []],
      ]) {
        assertPlainRunError(() =>
          run(listSubject, pattern, [offsetOption(1), ...opts]),
        );
      }
    });

    it("raises plain ArgumentError on a list subject that isn't valid UTF-8 with a UTF verb pattern", () => {
      const subject = Type.list([Type.integer(0xe9)]);

      for (const pattern of [
        Type.bitstring("(*UTF)."),
        compilePattern("(*UTF)."),
      ]) {
        assertPlainRunError(() => run(subject, pattern));
        assertPlainRunError(() => run(subject, pattern, [Type.atom("global")]));
      }
    });

    it("raises plain ArgumentError on invalid UTF-8 in a list subject in a global run with an offset beyond the subject and the unicode option", () => {
      const subject = Type.list([Bitstring.fromBytes([0xe9])]);
      const unicode = Type.atom("unicode");
      const opts = [Type.atom("global"), offsetOption(5)];

      assertPlainRunError(() =>
        run(subject, Type.bitstring("."), [unicode, ...opts]),
      );

      assertPlainRunError(() =>
        run(subject, compilePattern(".", [unicode]), opts),
      );
    });

    it("raises plain ArgumentError on invalid capture spec atom", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          captureOption(Type.atom("bogus")),
        ]),
      );
    });

    it("raises plain ArgumentError on non-list capture spec", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          captureOption(Type.integer(1)),
        ]),
      );
    });

    it("raises plain ArgumentError on improper capture spec list", () => {
      const valueSpec = Type.improperList([Type.integer(0), Type.integer(1)]);

      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          captureOption(valueSpec),
        ]),
      );
    });

    it("raises plain ArgumentError on invalid capture type", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          captureOption(Type.atom("all"), "bogus"),
        ]),
      );
    });

    it("raises plain ArgumentError on non-atom capture type", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          Type.tuple([Type.atom("capture"), Type.atom("all"), Type.integer(5)]),
        ]),
      );
    });

    it("raises plain ArgumentError on invalid capture type with the none spec", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          captureOption(Type.atom("none"), "bogus"),
        ]),
      );
    });

    it("raises plain ArgumentError on negative group index", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          captureOption(Type.list([Type.integer(-1)])),
        ]),
      );
    });

    it("raises plain ArgumentError on group index above the 32-bit range", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          captureOption(Type.list([Type.integer(2_147_483_648n)])),
        ]),
      );
    });

    it("raises plain ArgumentError on float capture spec element", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          captureOption(Type.list([Type.float(1.5)])),
        ]),
      );
    });

    it("raises plain ArgumentError on non-binary bitstring capture spec element", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          captureOption(Type.list([Type.bitstring([1])])),
        ]),
      );
    });

    it("raises plain ArgumentError on invalid code point in a name", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          captureOption(Type.list([Type.list([Type.integer(99_999_999)])])),
        ]),
      );
    });

    it("raises plain ArgumentError on a name list that isn't a list of bytes", () => {
      const names = [
        Type.list(),
        Type.list([Type.integer(256)]),
        Type.list([Type.integer(-1)]),
        Type.list([Type.integer(97), Type.integer(0), Type.integer(256)]),
        Type.list([Type.atom("a")]),
        Type.list([Type.bitstring([1])]),
        Type.improperList([Type.integer(97), Type.bitstring([1])]),
      ];

      for (const name of names) {
        assertPlainRunError(() =>
          run(Type.bitstring("a"), Type.bitstring("a"), [
            captureOption(Type.list([name])),
          ]),
        );
      }
    });

    it("raises plain ArgumentError on improper name charlist", () => {
      const name = Type.improperList([Type.integer(102), Type.integer(111)]);

      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          captureOption(Type.list([name])),
        ]),
      );
    });

    it("raises plain ArgumentError on invalid capture spec without a match", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("z"), Type.bitstring("a"), [
          captureOption(Type.atom("bogus")),
        ]),
      );
    });

    it("raises plain ArgumentError on invalid capture spec atom in a global run with an offset beyond the subject", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a"), Type.bitstring("a"), [
          Type.atom("global"),
          Type.tuple([Type.atom("offset"), Type.integer(5)]),
          captureOption(Type.atom("bogus")),
        ]),
      );
    });

    it("raises plain ArgumentError on invalid capture list element in a global run without a match", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("b"), Type.bitstring("a"), [
          Type.atom("global"),
          captureOption(Type.list([Type.list()])),
        ]),
      );
    });

    it("raises ArgumentError on capture option with extra elements", () => {
      assertRunError(
        () =>
          run(Type.bitstring("a"), Type.bitstring("a"), [
            Type.tuple([
              Type.atom("capture"),
              Type.atom("all"),
              Type.atom("index"),
              Type.atom("extra"),
            ]),
          ]),
        3,
        "invalid options",
      );
    });

    it("subject error wins over capture spec error", () => {
      assertRunError(
        () =>
          run(Type.atom("x"), Type.bitstring("a"), [
            captureOption(Type.atom("bogus")),
          ]),
        1,
        "not an iodata term",
      );
    });

    it("unicode pattern error wins over capture spec error", () => {
      assertRunError(
        () =>
          run(Type.bitstring("x"), Type.bitstring("("), [
            Type.atom("unicode"),
            captureOption(Type.atom("bogus")),
          ]),
        2,
        "could not parse regular expression\nmissing closing parenthesis on character 1",
      );
    });

    it("raises ArgumentError on negative offset", () => {
      assertRunError(
        () =>
          run(Type.bitstring("ab"), Type.bitstring("a"), [offsetOption(-1)]),
        3,
        "invalid options",
      );
    });

    it("raises ArgumentError on non-integer offset", () => {
      assertRunError(
        () =>
          run(Type.bitstring("ab"), Type.bitstring("a"), [
            Type.tuple([Type.atom("offset"), Type.atom("x")]),
          ]),
        3,
        "invalid options",
      );
    });

    it("raises ArgumentError on offset above the 32-bit range", () => {
      assertRunError(
        () =>
          run(Type.bitstring("ab"), Type.bitstring("a"), [
            offsetOption(2_147_483_648n),
          ]),
        3,
        "invalid options",
      );
    });

    it("raises ArgumentError on offset tuple with extra elements", () => {
      assertRunError(
        () =>
          run(Type.bitstring("ab"), Type.bitstring("a"), [
            Type.tuple([Type.atom("offset"), Type.integer(1), Type.integer(2)]),
          ]),
        3,
        "invalid options",
      );
    });

    it("raises plain ArgumentError on offset beyond the subject", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("ab"), Type.bitstring("a"), [offsetOption(3)]),
      );
    });

    it("raises plain ArgumentError on maximum offset beyond the subject", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("ab"), Type.bitstring("a"), [
          offsetOption(2_147_483_647),
        ]),
      );
    });

    it("raises plain ArgumentError on offset inside a character", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("éb"), Type.bitstring("b"), [
          Type.atom("unicode"),
          offsetOption(1),
        ]),
      );
    });

    it("raises plain ArgumentError on offset inside a character past the first 64 characters", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("é".repeat(100) + "b"), Type.bitstring("b"), [
          Type.atom("unicode"),
          offsetOption(199),
        ]),
      );
    });

    it("raises plain ArgumentError on firstline with a compiled pattern", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a\nb"), compilePattern("b"), [
          Type.atom("firstline"),
        ]),
      );
    });

    it("raises plain ArgumentError on offset inside a character with global", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("éb"), Type.bitstring("b"), [
          Type.atom("global"),
          Type.atom("unicode"),
          offsetOption(1),
        ]),
      );
    });

    it("capture spec error wins over global nomatch", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("ab"), Type.bitstring("a"), [
          Type.atom("global"),
          offsetOption(5),
          captureOption(Type.atom("bogus")),
        ]),
      );
    });

    it("raises ArgumentError on negative match limit", () => {
      assertRunError(
        () =>
          run(Type.bitstring("a"), Type.bitstring("a"), [
            limitOption("match_limit", -1),
          ]),
        3,
        "invalid options",
      );
    });

    it("raises ArgumentError on non-integer match limit", () => {
      assertRunError(
        () =>
          run(Type.bitstring("a"), Type.bitstring("a"), [
            Type.tuple([Type.atom("match_limit"), Type.atom("x")]),
          ]),
        3,
        "invalid options",
      );
    });

    it("raises ArgumentError on match limit above the 32-bit range", () => {
      assertRunError(
        () =>
          run(Type.bitstring("a"), Type.bitstring("a"), [
            limitOption("match_limit", 2_147_483_648n),
          ]),
        3,
        "invalid options",
      );
    });

    it("raises ArgumentError on match limit recursion above the 32-bit range", () => {
      assertRunError(
        () =>
          run(Type.bitstring("a"), Type.bitstring("a"), [
            limitOption("match_limit_recursion", 2_147_483_648n),
          ]),
        3,
        "invalid options",
      );
    });

    it("raises ArgumentError on match limit tuple with extra elements", () => {
      assertRunError(
        () =>
          run(Type.bitstring("a"), Type.bitstring("a"), [
            Type.tuple([
              Type.atom("match_limit"),
              Type.integer(1),
              Type.integer(2),
            ]),
          ]),
        3,
        "invalid options",
      );
    });

    it("raises plain ArgumentError on newline option with a compiled pattern", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a\rb"), compilePattern("a.b"), [
          Type.tuple([Type.atom("newline"), Type.atom("cr")]),
        ]),
      );
    });

    it("raises plain ArgumentError on bsr option with a compiled pattern", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("a\vb"), compilePattern("a\\Rb"), [
          Type.atom("bsr_anycrlf"),
        ]),
      );
    });

    it("accepts newline option equal to the default with a compiled pattern", () => {
      const result = run(Type.bitstring("abc"), compilePattern("abc"), [
        Type.tuple([Type.atom("newline"), Type.atom("lf")]),
      ]);

      assertMatchResult(result, [[0, 3]]);
    });

    it("accepts newline option equal to the compile option with a compiled pattern", () => {
      const result = run(
        Type.bitstring("abc"),
        compilePattern("abc", [
          Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
        ]),
        [Type.tuple([Type.atom("newline"), Type.atom("crlf")])],
      );

      assertMatchResult(result, [[0, 3]]);
    });

    it("accepts newline option equal to the newline verb with a compiled pattern", () => {
      const result = run(Type.bitstring("abc"), compilePattern("(*CRLF)abc"), [
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      assertMatchResult(result, [[0, 3]]);
    });

    it("raises plain ArgumentError on newline option equal to a compile option beaten by a verb", () => {
      assertPlainRunError(() =>
        run(
          Type.bitstring("abc"),
          compilePattern("(*CRLF)abc", [
            Type.tuple([Type.atom("newline"), Type.atom("cr")]),
          ]),
          [Type.tuple([Type.atom("newline"), Type.atom("cr")])],
        ),
      );
    });

    it("accepts changed newline option followed by an unchanged one with a compiled pattern", () => {
      const result = run(Type.bitstring("abc"), compilePattern("abc"), [
        Type.tuple([Type.atom("newline"), Type.atom("cr")]),
        Type.tuple([Type.atom("newline"), Type.atom("lf")]),
      ]);

      assertMatchResult(result, [[0, 3]]);
    });

    it("raises plain ArgumentError on unchanged newline option followed by a changed one with a compiled pattern", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("abc"), compilePattern("abc"), [
          Type.tuple([Type.atom("newline"), Type.atom("lf")]),
          Type.tuple([Type.atom("newline"), Type.atom("cr")]),
        ]),
      );
    });

    it("raises plain ArgumentError on compile option next to an unchanged newline option with a compiled pattern", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("abc"), compilePattern("abc"), [
          Type.tuple([Type.atom("newline"), Type.atom("lf")]),
          Type.atom("caseless"),
        ]),
      );
    });

    it("accepts bsr option equal to the default with a compiled pattern", () => {
      const result = run(Type.bitstring("abc"), compilePattern("abc"), [
        Type.atom("bsr_unicode"),
      ]);

      assertMatchResult(result, [[0, 3]]);
    });

    it("accepts bsr option equal to the compile option with a compiled pattern", () => {
      const result = run(
        Type.bitstring("abc"),
        compilePattern("abc", [Type.atom("bsr_anycrlf")]),
        [Type.atom("bsr_anycrlf")],
      );

      assertMatchResult(result, [[0, 3]]);
    });

    it("accepts bsr option equal to the bsr verb with a compiled pattern", () => {
      const result = run(
        Type.bitstring("abc"),
        compilePattern("(*BSR_ANYCRLF)abc"),
        [Type.atom("bsr_anycrlf")],
      );

      assertMatchResult(result, [[0, 3]]);
    });

    it("raises plain ArgumentError on bsr option equal to a compile option beaten by a verb", () => {
      assertPlainRunError(() =>
        run(
          Type.bitstring("abc"),
          compilePattern("(*BSR_UNICODE)abc", [Type.atom("bsr_anycrlf")]),
          [Type.atom("bsr_anycrlf")],
        ),
      );
    });

    it("accepts changed bsr option followed by an unchanged one with a compiled pattern", () => {
      const result = run(Type.bitstring("abc"), compilePattern("abc"), [
        Type.atom("bsr_anycrlf"),
        Type.atom("bsr_unicode"),
      ]);

      assertMatchResult(result, [[0, 3]]);
    });

    it("raises plain ArgumentError on unchanged bsr option followed by a changed one with a compiled pattern", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("abc"), compilePattern("abc"), [
          Type.atom("bsr_unicode"),
          Type.atom("bsr_anycrlf"),
        ]),
      );
    });

    it("raises plain ArgumentError on compile option next to an unchanged bsr option with a compiled pattern", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("abc"), compilePattern("abc"), [
          Type.atom("bsr_unicode"),
          Type.atom("caseless"),
        ]),
      );
    });

    it("raises plain ArgumentError on newline or bsr option beaten by a verb in a global run", () => {
      const bin = Type.bitstring;
      const crlf = Type.tuple([Type.atom("newline"), Type.atom("crlf")]);
      const offset = offsetOption(2);

      const calls = [
        [bin("a\r\nb"), bin("(*CR)a"), [crlf]],
        [bin("ab"), bin("(*BSR_UNICODE)a"), [Type.atom("bsr_anycrlf")]],
        [bin("b"), bin("(*CR)a"), [crlf]],
        [
          Type.charlist("ab"),
          Type.charlist("(*CR)a"),
          [Type.atom("unicode"), crlf],
        ],
        [bin("ab"), bin("(*CR)a"), [crlf, offset]],
        [bin("ab"), bin("(*CR)a"), [Type.atom("report_errors"), crlf]],
        [bin("ab"), compilePattern("(*CR)a"), [crlf]],
      ];

      for (const [subject, pattern, opts] of calls) {
        assertPlainRunError(() =>
          run(subject, pattern, [Type.atom("global"), ...opts]),
        );
      }
    });

    it("returns :nomatch on newline option beaten by a verb in a global run with offset past the subject", () => {
      for (const pattern of [
        Type.bitstring("(*CR)a"),
        compilePattern("(*CR)a"),
      ]) {
        const result = run(Type.bitstring("ab"), pattern, [
          Type.atom("global"),
          Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
          offsetOption(5),
        ]);

        assert.deepEqual(result, Type.atom("nomatch"));
      }
    });

    it("raises plain ArgumentError on compile option with a compiled pattern in a global run with offset past the subject", () => {
      assertPlainRunError(() =>
        run(Type.bitstring("ab"), compilePattern("a"), [
          Type.atom("global"),
          Type.atom("caseless"),
          offsetOption(5),
        ]),
      );
    });

    it("accepts newline or bsr option that agrees with the verb in a global run", () => {
      const cr = Type.tuple([Type.atom("newline"), Type.atom("cr")]);
      const crlf = Type.tuple([Type.atom("newline"), Type.atom("crlf")]);

      const calls = [
        ["(*CRLF)a", [crlf]],
        ["(*BSR_ANYCRLF)a", [Type.atom("bsr_anycrlf")]],
        ["(*CRLF)a", [cr, crlf]],
      ];

      for (const [pattern, opts] of calls) {
        const result = run(Type.bitstring("ab"), Type.bitstring(pattern), [
          Type.atom("global"),
          ...opts,
        ]);

        assert.deepEqual(
          result,
          matchTuple([
            Type.list([Type.tuple([Type.integer(0), Type.integer(1)])]),
          ]),
        );
      }
    });

    it("accepts newline option beaten by a verb in a run that isn't global", () => {
      const result = run(Type.bitstring("a\r\nb"), Type.bitstring("(*CR)a"), [
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      assertMatchResult(result, [[0, 1]]);
    });

    it("raises ArgumentError on invalid newline type with a compiled pattern", () => {
      assertRunError(
        () =>
          run(Type.bitstring("a"), compilePattern("a"), [
            Type.tuple([Type.atom("newline"), Type.atom("bogus")]),
          ]),
        3,
        "invalid options",
      );
    });

    it("error frame carries args on a non-chardata subject with the unicode option", () => {
      const subject = Type.atom("abc");
      const pattern = Type.bitstring("a");
      const options = Type.list([Type.atom("unicode")]);

      let caught;

      try {
        Erlang_Re["run/3"](subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, pattern, options]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("error frame carries args on an invalid UTF-8 binary subject with capture type list and report_errors", () => {
      const subject = Bitstring.fromBytes([255]);
      const pattern = Type.bitstring("(");
      const options = Type.list([
        Type.atom("report_errors"),
        Type.atom("unicode"),
        captureOption(Type.atom("all"), "list"),
      ]);

      let caught;

      try {
        Erlang_Re["run/3"](subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, pattern, options]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("error frame carries args on a surrogate pattern code point with the unicode option", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.list([Type.integer(0xd800)]);
      const options = Type.list([Type.atom("unicode")]);

      let caught;

      try {
        Erlang_Re["run/3"](subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, pattern, options]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("error frame carries args on an offset beyond the subject with a charlist subject and the unicode option", () => {
      const subject = Type.charlist("abc");
      const pattern = Type.bitstring("a");
      const options = Type.list([Type.atom("unicode"), offsetOption(10)]);

      let caught;

      try {
        Erlang_Re["run/3"](subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, pattern, options]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("error frame carries args on an invalid UTF-8 binary subject in a global run with the unicode option", () => {
      const subject = Bitstring.fromBytes([255]);
      const pattern = Type.bitstring("a");
      const options = Type.list([Type.atom("unicode"), Type.atom("global")]);

      let caught;

      try {
        Erlang_Re["run/3"](subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, pattern, options]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("error frame carries args on an invalid capture spec in a global run", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("a");
      const options = Type.list([
        Type.atom("global"),
        captureOption(Type.atom("bad_kind")),
      ]);

      let caught;

      try {
        Erlang_Re["run/3"](subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, pattern, options]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("error frame carries args and error_info on a compile option in a global run with a compiled pattern", () => {
      const subject = Type.bitstring("a");
      const compiledPattern = compilePattern("a");
      const options = Type.list([Type.atom("global"), Type.atom("caseless")]);

      let caught;

      try {
        Erlang_Re["run/3"](subject, compiledPattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, compiledPattern, options]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });

    it("error frame carries args and error_info on an invalid UTF-8 binary subject with a unicode compiled pattern", () => {
      const compiledPattern = compilePattern("a", [Type.atom("unicode")]);
      const subject = Bitstring.fromBytes([255]);
      const options = Type.list();

      let caught;

      try {
        Erlang_Re["run/3"](subject, compiledPattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, compiledPattern, options]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });

    it("error frame carries args and error_info on an invalid UTF-8 binary pattern with the unicode option", () => {
      const subject = Type.bitstring("abc");
      const pattern = Bitstring.fromBytes([255, 97]);
      const options = Type.list([Type.atom("unicode")]);

      let caught;

      try {
        Erlang_Re["run/3"](subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, pattern, options]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });

    it("error frame carries args and error_info with badopt cause on invalid options", () => {
      const subject = Type.bitstring("x");
      const pattern = Type.bitstring("a");
      const options = Type.list([Type.atom("bad")]);

      let caught;

      try {
        Erlang_Re["run/3"](subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, pattern, options]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
            [Type.atom("cause"), Type.atom("badopt")],
          ]),
        },
      ]);
    });

    it("error frame carries args and error_info on an invalid capture spec", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("a");

      const options = Type.list([
        Type.tuple([Type.atom("capture"), Type.atom("bad_kind")]),
      ]);

      let caught;

      try {
        Erlang_Re["run/3"](subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, pattern, options]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });

    it("error frame carries args and error_info on an offset beyond the subject", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("a");

      const options = Type.list([
        Type.tuple([Type.atom("offset"), Type.integer(10)]),
      ]);

      let caught;

      try {
        Erlang_Re["run/3"](subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "re",
          function: "run",
          arityOrArgs: Type.list([subject, pattern, options]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });

    const runForBinaries = (subject, pattern) =>
      Type.listItems(
        Type.tupleGet(
          run(subject, Type.bitstring(pattern), [
            captureOption(Type.atom("all"), "binary"),
          ]),
          1,
        ),
      );

    it("returns the whole binary for a capture of a whole iolist subject in byte mode", () => {
      const subject = Type.list([
        Bitstring.fromBytes([97]),
        Bitstring.fromBytes([233, 98]),
      ]);

      const [fullMatch] = runForBinaries(subject, ".+");

      assert.deepEqual(fullMatch, Bitstring.fromBytes([97, 233, 98]));
    });

    it("returns new binaries for captures that only touch one end of the subject in byte mode", () => {
      const subject = Bitstring.fromBytes([97, 98, 99]);
      const [prefix] = runForBinaries(subject, "ab");
      const [suffix] = runForBinaries(subject, "bc");

      assert.deepEqual(prefix, Bitstring.fromBytes([97, 98]));
      assert.deepEqual(suffix, Bitstring.fromBytes([98, 99]));
    });

    // Client-only: the server's process exits on some of these patterns, copies a capture of the whole
    // subject, and runs the patterns with the parts that the client's engine lacks.
    describe("client-only behaviour", () => {
      // The server's process exits here, which a consistency test can't catch
      it("raises when a match ends before its start", () => {
        assertBoxedError(
          () =>
            run(Type.bitstring("😀"), Type.bitstring("\\C\\K[^x]*(?=😀)"), [
              Type.atom("unicode"),
            ]),
          "ErlangError",
          "Erlang error: :internal_error",
        );
      });

      it("raises when a global match starts before the previous match end", () => {
        assertBoxedError(
          () =>
            run(Type.bitstring("é"), Type.bitstring(".?\\K\\C"), [
              Type.atom("global"),
              Type.atom("unicode"),
            ]),
          "ErlangError",
          "Erlang error: :internal_error",
        );
      });

      it("returns the subject itself for a capture of the whole subject in byte mode", () => {
        const subject = Bitstring.fromBytes([97, 233, 98]);
        const [fullMatch, group] = runForBinaries(subject, "a(.+)");

        assert.strictEqual(fullMatch, subject);
        assert.notStrictEqual(group, subject);
        assert.deepEqual(group, Bitstring.fromBytes([233, 98]));
      });

      it("returns the subject itself for an empty match on an empty subject in byte mode", () => {
        const subject = Type.bitstring("");
        const [fullMatch] = runForBinaries(subject, "");

        assert.strictEqual(fullMatch, subject);
      });

      // The server runs these patterns
      it("raises the error of a missing case for a pattern part the engine lacks", () => {
        for (const [pattern, part] of [
          ["(*sr:ab)", "scriptRun"],
          ["(*asr:ab)", "scriptRun"],
        ]) {
          let thrown;

          try {
            run(Type.bitstring("ab"), Type.bitstring(pattern), [
              Type.atom("unicode"),
            ]);
          } catch (error) {
            thrown = error;
          }

          assert.isTrue(HologramInterpreterError.isUnported(thrown), pattern);

          assert.include(
            thrown.message,
            `Function :re.run/3 is not yet ported for the ${part} part of a pattern.`,
          );
        }
      });
    });
  });

  describe("version/0", () => {
    const version = Erlang_Re["version/0"];

    it("returns the version of the server's PCRE2", () => {
      assert.deepEqual(version(), Type.bitstring(ERTS.pcre2Version));
    });
  });
});
