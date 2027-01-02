"use strict";

import {
  assert,
  assertBoxedError,
  assertRaisedReason,
  buildCaseClauseErrorMsg,
  buildFunctionClauseErrorMsg,
  clauseFunFixture,
  contextFixture,
  deepIolistFixture,
  defineRuntimeGlobals,
  sinon,
  waitingFunFixture,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Binary from "../../../assets/js/erlang/binary.mjs";
import Erlang_Erl_Stdlib_Errors from "../../../assets/js/erlang/erl_stdlib_errors.mjs";
import Erlang_Ets from "../../../assets/js/erlang/ets.mjs";
import Erlang_Re from "../../../assets/js/erlang/re.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const errorInfo = Type.keywordList([
  [
    Type.atom("error_info"),
    Type.map([[Type.atom("module"), Type.atom("erl_stdlib_errors")]]),
  ],
]);

const badoptErrorInfo = Type.keywordList([
  [
    Type.atom("error_info"),
    Type.map([
      [Type.atom("cause"), Type.atom("badopt")],
      [Type.atom("module"), Type.atom("erl_stdlib_errors")],
    ]),
  ],
]);

const nonAtomCauseErrorInfo = Type.keywordList([
  [
    Type.atom("error_info"),
    Type.map([
      [Type.atom("cause"), Type.tuple([Type.atom("badopt")])],
      [Type.atom("module"), Type.atom("erl_stdlib_errors")],
    ]),
  ],
]);

function binaryStacktrace(functionName, argsOrArity, location = errorInfo) {
  return Type.list([
    Type.tuple([
      Type.atom("binary"),
      Type.atom(functionName),
      argsOrArity,
      location,
    ]),
  ]);
}

// The cause is a boxed term, or the name of an atom.
function etsStacktrace(functionName, argsOrArity, cause = null) {
  const location =
    cause === null
      ? errorInfo
      : Type.keywordList([
          [
            Type.atom("error_info"),
            Type.map([
              [
                Type.atom("cause"),
                typeof cause === "string" ? Type.atom(cause) : cause,
              ],
              [Type.atom("module"), Type.atom("erl_stdlib_errors")],
            ]),
          ],
        ]);

  return Type.list([
    Type.tuple([
      Type.atom("ets"),
      Type.atom(functionName),
      argsOrArity,
      location,
    ]),
  ]);
}

function formatIoError(functionName, args, cause) {
  const info = Type.map([
    [Type.atom("cause"), cause],
    [Type.atom("module"), Type.atom("erl_stdlib_errors")],
  ]);

  const location = Type.keywordList([[Type.atom("error_info"), info]]);
  const frame = Type.tuple([
    Type.atom("io"),
    Type.atom(functionName),
    args,
    location,
  ]);

  return Erlang_Erl_Stdlib_Errors["format_error/2"](
    Type.atom("badarg"),
    Type.list([frame]),
  );
}

function formatJsonError(reason, cause = null) {
  const info = Type.map([
    ...(cause === null ? [] : [[Type.atom("cause"), cause]]),
    [Type.atom("module"), Type.atom("erl_stdlib_errors")],
  ]);

  const location = Type.keywordList([[Type.atom("error_info"), info]]);
  const frame = Type.tuple([
    Type.atom("json"),
    Type.atom("decode"),
    Type.list([Type.bitstring("[1, 2")]),
    location,
  ]);

  return Erlang_Erl_Stdlib_Errors["format_error/2"](reason, Type.list([frame]));
}

function invalidByte(byte) {
  return Type.tuple([Type.atom("invalid_byte"), Type.integer(byte)]);
}

function jsonCause(position) {
  return Type.map([[Type.atom("position"), Type.integer(position)]]);
}

// Unit tests load no compiled Erlang, so the tests that need io_lib:format/2 define it. What was there
// before is put back.
function withIoLibFormat(formatter, callback) {
  const originalModule = globalThis.Erlang_Io_Lib;
  delete globalThis.Erlang_Io_Lib;

  try {
    Interpreter.defineErlangFunction("io_lib", "format", 2, formatter);

    return callback();
  } finally {
    if (originalModule === undefined) {
      delete globalThis.Erlang_Io_Lib;
    } else {
      globalThis.Erlang_Io_Lib = originalModule;
    }
  }
}

function listsStacktrace(functionName, argsOrArity) {
  return Type.list([
    Type.tuple([
      Type.atom("lists"),
      Type.atom(functionName),
      argsOrArity,
      errorInfo,
    ]),
  ]);
}

function mapsStacktrace(functionName, argsOrArity) {
  return Type.list([
    Type.tuple([
      Type.atom("maps"),
      Type.atom(functionName),
      argsOrArity,
      errorInfo,
    ]),
  ]);
}

function mathStacktrace(functionName, argsOrArity) {
  return Type.list([
    Type.tuple([
      Type.atom("math"),
      Type.atom(functionName),
      argsOrArity,
      errorInfo,
    ]),
  ]);
}

function reStacktrace(functionName, argsOrArity, location = errorInfo) {
  return Type.list([
    Type.tuple([
      Type.atom("re"),
      Type.atom(functionName),
      argsOrArity,
      location,
    ]),
  ]);
}

function unicodeStacktrace(functionName, argsOrArity) {
  return Type.list([
    Type.tuple([
      Type.atom("unicode"),
      Type.atom(functionName),
      argsOrArity,
      errorInfo,
    ]),
  ]);
}

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/erl_stdlib_errors_test.exs
// Always update both together.

describe("Erlang_Erl_Stdlib_Errors", () => {
  describe("format_error/2", () => {
    const format_error = Erlang_Erl_Stdlib_Errors["format_error/2"];

    it("returns an empty map when the module has no formatter", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("some_module"),
          Type.atom("f"),
          Type.list([Type.integer(1)]),
          errorInfo,
        ]),
      ]);

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("returns an empty map when the frame carries no error_info", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("some_module"),
          Type.atom("f"),
          Type.list([Type.integer(1)]),
          Type.list(),
        ]),
      ]);

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("consults only the first stacktrace frame", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("some_module"),
          Type.atom("f"),
          Type.list([Type.integer(1)]),
          errorInfo,
        ]),
        Type.tuple([
          Type.atom("maps"),
          Type.atom("get"),
          Type.list([Type.atom("a"), Type.atom("b")]),
          errorInfo,
        ]),
      ]);

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("returns an empty map when the module is not an atom", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.tuple([Type.atom("maps")]),
          Type.atom("get"),
          Type.list([Type.atom("a"), Type.atom("b")]),
          errorInfo,
        ]),
      ]);

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("binary at: bad position", () => {
      const stacktrace = binaryStacktrace(
        "at",
        Type.list([Type.bitstring("abc"), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not an integer")]]),
      );
    });

    it("binary at: negative position", () => {
      const stacktrace = binaryStacktrace(
        "at",
        Type.list([Type.bitstring("abc"), Type.integer(-1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("binary at: bitstring subject", () => {
      const stacktrace = binaryStacktrace(
        "at",
        Type.list([Type.bitstring([1]), Type.integer(0)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("is a bitstring (expected a binary)"),
          ],
        ]),
      );
    });

    it("binary at: valid arguments produce no fragments", () => {
      const stacktrace = binaryStacktrace(
        "at",
        Type.list([Type.bitstring("abc"), Type.integer(10)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("binary bin_to_list/1: not a binary", () => {
      const stacktrace = binaryStacktrace(
        "bin_to_list",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("binary bin_to_list/2: delegates to the part clauses", () => {
      const stacktrace = binaryStacktrace(
        "bin_to_list",
        Type.list([
          Type.bitstring("abc"),
          Type.tuple([Type.integer(1), Type.integer(5)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("binary bin_to_list/3: delegates to the part clauses", () => {
      const stacktrace = binaryStacktrace(
        "bin_to_list",
        Type.list([Type.bitstring("abc"), Type.integer(1), Type.integer(5)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("out of range")]]),
      );
    });

    it("binary compile_pattern: not a valid pattern", () => {
      const stacktrace = binaryStacktrace(
        "compile_pattern",
        Type.list([Type.bitstring("")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a valid pattern")]]),
      );
    });

    it("binary copy: bad subject and count", () => {
      const stacktrace = binaryStacktrace(
        "copy",
        Type.list([Type.atom("x"), Type.integer(-1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a binary")],
          [Type.integer(2), Type.bitstring("out of range")],
        ]),
      );
    });

    it("binary decode_hex: odd number of bytes", () => {
      const stacktrace = binaryStacktrace(
        "decode_hex",
        Type.list([Type.bitstring("abc")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("must contain an even number of bytes"),
          ],
        ]),
      );
    });

    it("binary decode_hex: not hex digits", () => {
      const stacktrace = binaryStacktrace(
        "decode_hex",
        Type.list([Type.bitstring("zz")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("must only contain hex digits 0-9, A-F, and a-f"),
          ],
        ]),
      );
    });

    it("binary decode_hex: not a binary", () => {
      const stacktrace = binaryStacktrace(
        "decode_hex",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("binary decode_hex: bitstring subject", () => {
      const stacktrace = binaryStacktrace(
        "decode_hex",
        Type.list([Type.bitstring([1])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("is a bitstring (expected a binary)"),
          ],
        ]),
      );
    });

    it("binary decode_unsigned/1: not a binary", () => {
      const stacktrace = binaryStacktrace(
        "decode_unsigned",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("binary decode_unsigned/2: bad endianness", () => {
      const stacktrace = binaryStacktrace(
        "decode_unsigned",
        Type.list([Type.bitstring("abc"), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("must be 'big' or 'little'")],
        ]),
      );
    });

    it("binary decode_unsigned/2: bad subject and endianness", () => {
      const stacktrace = binaryStacktrace(
        "decode_unsigned",
        Type.list([Type.atom("x"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a binary")],
          [Type.integer(2), Type.bitstring("must be 'big' or 'little'")],
        ]),
      );
    });

    it("binary decode_unsigned/2: bitstring subject", () => {
      const stacktrace = binaryStacktrace(
        "decode_unsigned",
        Type.list([Type.bitstring([0, 0, 1]), Type.atom("little")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("is a bitstring (expected a binary)"),
          ],
        ]),
      );
    });

    it("binary encode_hex/1: not a binary", () => {
      const stacktrace = binaryStacktrace(
        "encode_hex",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("binary encode_hex/2: bad subject and case", () => {
      const stacktrace = binaryStacktrace(
        "encode_hex",
        Type.list([Type.atom("x"), Type.atom("y")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a binary")],
          [Type.integer(2), Type.bitstring("not 'uppercase' or 'lowercase'")],
        ]),
      );
    });

    it("binary encode_hex/2: lowercase is valid", () => {
      const stacktrace = binaryStacktrace(
        "encode_hex",
        Type.list([Type.bitstring([1]), Type.atom("lowercase")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("is a bitstring (expected a binary)"),
          ],
        ]),
      );
    });

    it("binary encode_hex/2: uppercase is valid", () => {
      const stacktrace = binaryStacktrace(
        "encode_hex",
        Type.list([Type.bitstring([1]), Type.atom("uppercase")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("is a bitstring (expected a binary)"),
          ],
        ]),
      );
    });

    it("binary encode_unsigned/1: not an integer", () => {
      const stacktrace = binaryStacktrace(
        "encode_unsigned",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an integer")]]),
      );
    });

    it("binary encode_unsigned/1: negative integer", () => {
      const stacktrace = binaryStacktrace(
        "encode_unsigned",
        Type.list([Type.integer(-1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("out of range")]]),
      );
    });

    it("binary encode_unsigned/2: bad endianness", () => {
      const stacktrace = binaryStacktrace(
        "encode_unsigned",
        Type.list([Type.integer(1), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("must be 'big' or 'little'")],
        ]),
      );
    });

    it("binary encode_unsigned/2: bad value and endianness", () => {
      const stacktrace = binaryStacktrace(
        "encode_unsigned",
        Type.list([Type.atom("x"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an integer")],
          [Type.integer(2), Type.bitstring("must be 'big' or 'little'")],
        ]),
      );
    });

    it("binary first: empty binary", () => {
      const stacktrace = binaryStacktrace(
        "first",
        Type.list([Type.bitstring("")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("a zero-sized binary is not allowed"),
          ],
        ]),
      );
    });

    it("binary first: not a binary", () => {
      const stacktrace = binaryStacktrace("first", Type.list([Type.atom("x")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("binary join: not a list of binaries", () => {
      const stacktrace = binaryStacktrace(
        "join",
        Type.list([
          Type.list([Type.bitstring("a"), Type.atom("x")]),
          Type.bitstring(","),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list of binaries")]]),
      );
    });

    it("binary join: improper list", () => {
      const stacktrace = binaryStacktrace(
        "join",
        Type.list([
          Type.improperList([Type.bitstring("a"), Type.bitstring("b")]),
          Type.bitstring(","),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a proper list")]]),
      );
    });

    it("binary join: not a list", () => {
      const stacktrace = binaryStacktrace(
        "join",
        Type.list([Type.atom("x"), Type.bitstring(",")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("binary join: bad separator hides the bad list", () => {
      const stacktrace = binaryStacktrace(
        "join",
        Type.list([Type.atom("x"), Type.atom("y")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a binary")]]),
      );
    });

    it("binary last: empty binary", () => {
      const stacktrace = binaryStacktrace(
        "last",
        Type.list([Type.bitstring("")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("a zero-sized binary is not allowed"),
          ],
        ]),
      );
    });

    it("binary list_to_bin: not an iodata term", () => {
      const stacktrace = binaryStacktrace(
        "list_to_bin",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("binary longest_common_prefix: not a flat list of binaries", () => {
      const stacktrace = binaryStacktrace(
        "longest_common_prefix",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a flat list of binaries")],
        ]),
      );
    });

    it("binary longest_common_suffix: not a flat list of binaries", () => {
      const stacktrace = binaryStacktrace(
        "longest_common_suffix",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a flat list of binaries")],
        ]),
      );
    });

    it("binary match/2: bad subject and pattern", () => {
      const stacktrace = binaryStacktrace(
        "match",
        Type.list([Type.atom("x"), Type.atom("y")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a binary")],
          [Type.integer(2), Type.bitstring("not a valid pattern")],
        ]),
      );
    });

    it("binary match/2: empty binary pattern", () => {
      const stacktrace = binaryStacktrace(
        "match",
        Type.list([Type.bitstring("abc"), Type.bitstring("")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a valid pattern")]]),
      );
    });

    it("binary match/2: compiled pattern is valid", () => {
      const compiledPattern = Erlang_Binary["compile_pattern/1"](
        Type.bitstring("b"),
      );

      const stacktrace = binaryStacktrace(
        "match",
        Type.list([Type.bitstring("abc"), compiledPattern]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("binary match/3: scope not wholly inside binary", () => {
      const scopeOption = Type.tuple([
        Type.atom("scope"),
        Type.tuple([Type.integer(0), Type.integer(10)]),
      ]);

      const stacktrace = binaryStacktrace(
        "match",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("b"),
          Type.list([scopeOption]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(3),
            Type.bitstring("specified part is not wholly inside binary"),
          ],
        ]),
      );
    });

    it("binary match/3: bad options", () => {
      const stacktrace = binaryStacktrace(
        "match",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("b"),
          Type.list([Type.atom("x")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid options")]]),
      );
    });

    it("binary matches: delegates to the match clauses", () => {
      const stacktrace = binaryStacktrace(
        "matches",
        Type.list([Type.bitstring("abc"), Type.bitstring("")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a valid pattern")]]),
      );
    });

    it("binary part: position inside the binary", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([
          Type.bitstring("abcde"),
          Type.tuple([Type.integer(4), Type.integer(2)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("binary part: negative position", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([
          Type.bitstring("abcde"),
          Type.tuple([Type.integer(-1), Type.integer(2)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("binary part: not a 2-tuple", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([
          Type.bitstring("abcde"),
          Type.tuple([Type.integer(1), Type.integer(2), Type.integer(3)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not a valid {Pos,Length} tuple")],
        ]),
      );
    });

    it("binary part: non-integer position", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([
          Type.bitstring("abcde"),
          Type.tuple([Type.atom("a"), Type.integer(1)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not a valid {Pos,Length} tuple")],
        ]),
      );
    });

    it("binary part: non-integer length", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([
          Type.bitstring("abcde"),
          Type.tuple([Type.integer(1), Type.atom("a")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not a valid {Pos,Length} tuple")],
        ]),
      );
    });

    it("binary part: bitstring subject", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([
          Type.bitstring([0, 0, 1]),
          Type.tuple([Type.integer(0), Type.integer(0)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("is a bitstring (expected a binary)"),
          ],
        ]),
      );
    });

    it("binary part: not a binary", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([
          Type.atom("a"),
          Type.tuple([Type.integer(0), Type.integer(0)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("binary part: not a binary with position past the end", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([
          Type.atom("a"),
          Type.tuple([Type.integer(6), Type.integer(0)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("binary part: not a binary with negative position", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([
          Type.atom("a"),
          Type.tuple([Type.integer(-1), Type.integer(0)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a binary")],
          [Type.integer(2), Type.bitstring("out of range")],
        ]),
      );
    });

    it("binary part: not a binary and not a tuple", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([Type.atom("a"), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a binary")],
          [Type.integer(2), Type.bitstring("not a valid {Pos,Length} tuple")],
        ]),
      );
    });

    it("binary part/3: length out of range", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([Type.bitstring("abcde"), Type.integer(4), Type.integer(2)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("out of range")]]),
      );
    });

    it("binary part/3: position past the end", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([Type.bitstring("abcde"), Type.integer(6), Type.integer(0)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("binary part/3: negative position", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([Type.bitstring("abcde"), Type.integer(-1), Type.integer(2)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("binary part/3: position past the end and non-integer length", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([Type.bitstring("abcde"), Type.integer(6), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not an integer")]]),
      );
    });

    it("binary part/3: no valid argument", () => {
      const stacktrace = binaryStacktrace(
        "part",
        Type.list([Type.atom("a"), Type.atom("x"), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a binary")],
          [Type.integer(2), Type.bitstring("not an integer")],
          [Type.integer(3), Type.bitstring("not an integer")],
        ]),
      );
    });

    it("binary referenced_byte_size: not a binary", () => {
      const stacktrace = binaryStacktrace(
        "referenced_byte_size",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("binary referenced_byte_size: bitstring subject", () => {
      const stacktrace = binaryStacktrace(
        "referenced_byte_size",
        Type.list([Type.bitstring([0, 0, 1])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("is a bitstring (expected a binary)"),
          ],
        ]),
      );
    });

    it("binary replace/3: bad replacement", () => {
      const stacktrace = binaryStacktrace(
        "replace",
        Type.list([Type.bitstring("abc"), Type.bitstring("b"), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("not a valid replacement")],
        ]),
      );
    });

    it("binary replace/4: badopt cause adds the options fragment", () => {
      const stacktrace = binaryStacktrace(
        "replace",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("b"),
          Type.bitstring("x"),
          Type.list([Type.atom("y")]),
        ]),
        badoptErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(4), Type.bitstring("invalid options")]]),
      );
    });

    it("binary replace/4: bad replacement with badopt cause", () => {
      const stacktrace = binaryStacktrace(
        "replace",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("b"),
          Type.atom("x"),
          Type.list([Type.atom("y")]),
        ]),
        badoptErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("not a valid replacement")],
          [Type.integer(4), Type.bitstring("invalid options")],
        ]),
      );
    });

    it("binary replace/4: non-atom cause adds no options fragment", () => {
      const stacktrace = binaryStacktrace(
        "replace",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("b"),
          Type.atom("x"),
          Type.list([Type.atom("y")]),
        ]),
        nonAtomCauseErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("not a valid replacement")],
        ]),
      );
    });

    it("binary replace/4: valid arguments without cause blame the options", () => {
      const stacktrace = binaryStacktrace(
        "replace",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("b"),
          Type.bitstring("x"),
          Type.list([Type.atom("y")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(4), Type.bitstring("invalid options")]]),
      );
    });

    it("binary split/2: bad pattern", () => {
      const stacktrace = binaryStacktrace(
        "split",
        Type.list([Type.bitstring("abc"), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a valid pattern")]]),
      );
    });

    it("binary split/3: bad options", () => {
      const stacktrace = binaryStacktrace(
        "split",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("b"),
          Type.list([Type.atom("x")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid options")]]),
      );
    });

    it("ets delete/1: access cause", () => {
      const stacktrace = etsStacktrace(
        "delete",
        Type.list([Type.atom("my_table")]),
        "access",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier refers to an ETS table with insufficient access rights",
            ),
          ],
        ]),
      );
    });

    it("ets delete/1: id cause", () => {
      const stacktrace = etsStacktrace(
        "delete",
        Type.list([
          Type.reference(
            ERTS.nodeTable.CLIENT_NODE,
            ERTS.nodeTable.clientCreation,
            [1, 2, 3],
          ),
        ]),
        "id",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier does not refer to an existing ETS table",
            ),
          ],
        ]),
      );
    });

    it("ets delete/1: type cause with a reference", () => {
      const stacktrace = etsStacktrace(
        "delete",
        Type.list([
          Type.reference(
            ERTS.nodeTable.CLIENT_NODE,
            ERTS.nodeTable.clientCreation,
            [1, 2, 3],
          ),
        ]),
        "type",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid table identifier")],
        ]),
      );
    });

    it("ets delete/1: type cause with another term", () => {
      const stacktrace = etsStacktrace(
        "delete",
        Type.list([Type.integer(1)]),
        "type",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not an atom or a table identifier"),
          ],
        ]),
      );
    });

    it("ets delete/2: access cause", () => {
      const stacktrace = etsStacktrace(
        "delete",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
        "access",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier refers to an ETS table with insufficient access rights",
            ),
          ],
        ]),
      );
    });

    it("ets delete/2: id cause", () => {
      const stacktrace = etsStacktrace(
        "delete",
        Type.list([
          Type.reference(
            ERTS.nodeTable.CLIENT_NODE,
            ERTS.nodeTable.clientCreation,
            [1, 2, 3],
          ),
          Type.atom("a"),
        ]),
        "id",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier does not refer to an existing ETS table",
            ),
          ],
        ]),
      );
    });

    it("ets delete/2: type cause with a reference", () => {
      const stacktrace = etsStacktrace(
        "delete",
        Type.list([
          Type.reference(
            ERTS.nodeTable.CLIENT_NODE,
            ERTS.nodeTable.clientCreation,
            [1, 2, 3],
          ),
          Type.atom("a"),
        ]),
        "type",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid table identifier")],
        ]),
      );
    });

    it("ets delete/2: type cause with another term", () => {
      const stacktrace = etsStacktrace(
        "delete",
        Type.list([Type.integer(1), Type.atom("a")]),
        "type",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not an atom or a table identifier"),
          ],
        ]),
      );
    });

    it("ets delete_object: the table's cause and a bad object", () => {
      const a = Type.atom("a");
      const object = Type.tuple([Type.integer(1)]);
      const table = Type.atom("my_table");
      const idFragment = [
        Type.integer(1),
        Type.bitstring(
          "the table identifier does not refer to an existing ETS table",
        ),
      ];
      const objectFragment = (text) => [Type.integer(2), Type.bitstring(text)];

      for (const [args, cause, expected] of [
        [Type.list([table, object]), "none", []],
        [
          Type.list([table, Type.tuple([])]),
          "none",
          [objectFragment("is an empty tuple")],
        ],
        [
          Type.list([table, Type.list([object])]),
          "none",
          [objectFragment("not a tuple")],
        ],
        [Type.list([table, object]), "id", [idFragment]],
        [
          Type.list([table, a]),
          "id",
          [idFragment, objectFragment("not a tuple")],
        ],
        [
          Type.improperList([table, a, Type.atom("b")]),
          "none",
          [objectFragment("not a tuple")],
        ],
      ]) {
        assert.deepStrictEqual(
          format_error(
            Type.atom("badarg"),
            etsStacktrace("delete_object", args, cause),
          ),
          Type.map(expected),
        );
      }
    });

    it("ets give_away: the table's cause, the owner causes and a bad process", () => {
      const a = Type.atom("a");
      const pid = Type.pid("my_node@my_host", [0, 1, 2]);
      const table = Type.atom("my_table");

      const idMessage =
        "the table identifier does not refer to an existing ETS table";

      const ownedMessage = "the process is already the owner of the table";
      const notOwnedMessage = "the current process is not the owner";

      for (const [args, cause, expected] of [
        [
          Type.list([table, pid, a]),
          "none",
          {2: "the pid refers to a terminated process"},
        ],
        [Type.list([table, a, a]), "none", {2: "not a pid"}],
        [Type.list([table, pid, a]), "id", {1: idMessage}],
        [Type.list([table, a, a]), "id", {1: idMessage, 2: "not a pid"}],
        [Type.list([table, pid, a]), "owner", {2: ownedMessage}],
        [Type.list([table, a, a]), "owner", {2: ownedMessage}],
        [Type.list([table, pid, a]), "not_owner", {2: notOwnedMessage}],
        [Type.list([table, a, a]), "not_owner", {2: notOwnedMessage}],
        // Other arguments are formatted by the cause alone.
        [Type.integer(3), "owner", {}],
        [Type.integer(3), "id", {1: idMessage}],
        [Type.list([table, a]), "none", {}],
        [Type.improperList([table, a, a]), "none", {}],
      ]) {
        assert.deepStrictEqual(
          format_error(
            Type.atom("badarg"),
            etsStacktrace("give_away", args, cause),
          ),
          Type.map(
            Object.entries(expected).map(([position, message]) => [
              Type.integer(Number(position)),
              Type.bitstring(message),
            ]),
          ),
        );
      }
    });

    it("ets insert: access cause", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([Type.atom("my_table"), Type.tuple([Type.integer(1)])]),
        "access",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier refers to an ETS table with insufficient access rights",
            ),
          ],
        ]),
      );
    });

    it("ets insert: bad object with a cause", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
        "id",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier does not refer to an existing ETS table",
            ),
          ],
          [Type.integer(2), Type.bitstring("not a tuple")],
        ]),
      );
    });

    it("ets insert: empty tuple", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([Type.atom("my_table"), Type.tuple([])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("is an empty tuple")]]),
      );
    });

    it("ets insert: id cause", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([Type.atom("my_table"), Type.list()]),
        "id",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier does not refer to an existing ETS table",
            ),
          ],
        ]),
      );
    });

    it("ets insert: improper list", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([
          Type.atom("my_table"),
          Type.improperList([
            Type.tuple([Type.integer(1)]),
            Type.tuple([Type.integer(2)]),
          ]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring(
              "not a non-empty tuple or a list of non-empty tuples",
            ),
          ],
        ]),
      );
    });

    it("ets insert: list with an empty tuple", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([
          Type.atom("my_table"),
          Type.list([Type.tuple([Type.integer(1)]), Type.tuple([])]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring(
              "not a non-empty tuple or a list of non-empty tuples",
            ),
          ],
        ]),
      );
    });

    it("ets insert: list with a term that is not a tuple", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([
          Type.atom("my_table"),
          Type.list([Type.tuple([Type.integer(1)]), Type.atom("a")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring(
              "not a non-empty tuple or a list of non-empty tuples",
            ),
          ],
        ]),
      );
    });

    it("ets insert: neither a tuple nor a list", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a tuple")]]),
      );
    });

    it("ets insert: type cause with a reference", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([
          Type.reference(
            ERTS.nodeTable.CLIENT_NODE,
            ERTS.nodeTable.clientCreation,
            [1, 2, 3],
          ),
          Type.tuple([Type.integer(1)]),
        ]),
        "type",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid table identifier")],
        ]),
      );
    });

    it("ets insert: type cause with another term", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([Type.integer(1), Type.tuple([Type.integer(1)])]),
        "type",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not an atom or a table identifier"),
          ],
        ]),
      );
    });

    it("ets insert: a tuple smaller than keypos gives no fragments", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([Type.atom("my_table"), Type.tuple([Type.integer(1)])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("ets insert: a list with a tuple smaller than keypos gives no fragments", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.list([
          Type.atom("my_table"),
          Type.list([Type.tuple([Type.integer(1)])]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("ets insert: improper arguments are formatted by the first two", () => {
      const stacktrace = etsStacktrace(
        "insert",
        Type.improperList([
          Type.atom("my_table"),
          Type.tuple([]),
          Type.atom("a"),
        ]),
        "id",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier does not refer to an existing ETS table",
            ),
          ],
          [Type.integer(2), Type.bitstring("is an empty tuple")],
        ]),
      );
    });

    it("ets insert_new: formatted as insert", () => {
      const object = Type.tuple([Type.integer(1)]);
      const idFragment = [
        Type.integer(1),
        Type.bitstring(
          "the table identifier does not refer to an existing ETS table",
        ),
      ];
      const objectsFragment = (text) => [Type.integer(2), Type.bitstring(text)];

      for (const [objects, cause, expected] of [
        [object, "none", []],
        [Type.tuple([]), "none", [objectsFragment("is an empty tuple")]],
        [
          Type.list([object, Type.atom("a")]),
          "none",
          [
            objectsFragment(
              "not a non-empty tuple or a list of non-empty tuples",
            ),
          ],
        ],
        [Type.list([object]), "id", [idFragment]],
        [Type.atom("a"), "id", [idFragment, objectsFragment("not a tuple")]],
      ]) {
        const stacktrace = etsStacktrace(
          "insert_new",
          Type.list([Type.atom("my_table"), objects]),
          cause,
        );

        assert.deepStrictEqual(
          format_error(Type.atom("badarg"), stacktrace),
          Type.map(expected),
        );
      }
    });

    it("ets internal_delete_all: the table's cause", () => {
      for (const [cause, message] of [
        [
          "access",
          "the table identifier refers to an ETS table with insufficient access rights",
        ],
        ["id", "the table identifier does not refer to an existing ETS table"],
        ["type", "not an atom or a table identifier"],
      ]) {
        const stacktrace = etsStacktrace(
          "internal_delete_all",
          Type.list([Type.integer(1), Type.atom("undefined")]),
          cause,
        );

        assert.deepStrictEqual(
          format_error(Type.atom("badarg"), stacktrace),
          Type.map([[Type.integer(1), Type.bitstring(message)]]),
        );
      }
    });

    it("ets lookup: access cause", () => {
      const stacktrace = etsStacktrace(
        "lookup",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
        "access",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier refers to an ETS table with insufficient access rights",
            ),
          ],
        ]),
      );
    });

    it("ets lookup: id cause", () => {
      const stacktrace = etsStacktrace(
        "lookup",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
        "id",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier does not refer to an existing ETS table",
            ),
          ],
        ]),
      );
    });

    it("ets lookup: table_type cause", () => {
      const stacktrace = etsStacktrace(
        "lookup",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
        "table_type",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier refers to an ETS table of a type not supported by this operation",
            ),
          ],
        ]),
      );
    });

    it("ets lookup: type cause with a reference", () => {
      const stacktrace = etsStacktrace(
        "lookup",
        Type.list([
          Type.reference(
            ERTS.nodeTable.CLIENT_NODE,
            ERTS.nodeTable.clientCreation,
            [1, 2, 3],
          ),
          Type.atom("a"),
        ]),
        "type",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid table identifier")],
        ]),
      );
    });

    it("ets lookup: type cause with another term", () => {
      const stacktrace = etsStacktrace(
        "lookup",
        Type.list([Type.integer(1), Type.atom("a")]),
        "type",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not an atom or a table identifier"),
          ],
        ]),
      );
    });

    it("ets lookup: type cause with an arity", () => {
      const stacktrace = etsStacktrace("lookup", Type.integer(2), "type");

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not an atom or a table identifier"),
          ],
        ]),
      );
    });

    it("ets lookup_element: the table's cause, a missing key and a bad position", () => {
      const a = Type.atom("a");
      const b = Type.atom("b");
      const table = Type.atom("my_table");
      const idMessage =
        "the table identifier does not refer to an existing ETS table";
      const keyMessage = "not a key that exists in the table";
      const sizeMessage = "position is greater than the size of the object";

      for (const [position, cause, expected] of [
        [Type.integer(1), "none", [[3, sizeMessage]]],
        [Type.integer(0), "none", [[3, "out of range"]]],
        [b, "none", [[3, "not an integer"]]],
        [Type.integer(1), "badkey", [[2, keyMessage]]],
        [
          Type.integer(0),
          "badkey",
          [
            [2, keyMessage],
            [3, "out of range"],
          ],
        ],
        [Type.integer(1), "id", [[1, idMessage]]],
        [
          b,
          "id",
          [
            [1, idMessage],
            [3, "not an integer"],
          ],
        ],
      ]) {
        for (const rest of [[], [Type.atom("my_default")]]) {
          const args = Type.list([table, a, position, ...rest]);

          assert.deepStrictEqual(
            format_error(
              Type.atom("badarg"),
              etsStacktrace("lookup_element", args, cause),
            ),
            Type.map(
              expected.map(([index, message]) => [
                Type.integer(index),
                Type.bitstring(message),
              ]),
            ),
          );
        }
      }
    });

    it("ets lookup_element: other arguments are formatted by the cause alone", () => {
      const a = Type.atom("a");
      const table = Type.atom("my_table");
      const [zero, one, two] = [0, 1, 2].map((value) => Type.integer(value));

      for (const args of [
        Type.integer(3),
        Type.list([table, a]),
        Type.improperList([table, a, zero]),
        Type.list([table, a, zero, one, two]),
      ]) {
        for (const [cause, expected] of [
          ["none", []],
          [
            "id",
            [
              [
                one,
                Type.bitstring(
                  "the table identifier does not refer to an existing ETS table",
                ),
              ],
            ],
          ],
        ]) {
          assert.deepStrictEqual(
            format_error(
              Type.atom("badarg"),
              etsStacktrace("lookup_element", args, cause),
            ),
            Type.map(expected),
          );
        }
      }
    });

    it("ets new: name already exists", () => {
      const stacktrace = etsStacktrace(
        "new",
        Type.list([Type.atom("my_table"), Type.list()]),
        "already_exists",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("table name already exists")],
        ]),
      );
    });

    it("ets new: bad options", () => {
      const stacktrace = etsStacktrace(
        "new",
        Type.list([Type.atom("my_table"), Type.list([Type.atom("abc")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid options")]]),
      );
    });

    it("ets new: name not an atom", () => {
      const stacktrace = etsStacktrace(
        "new",
        Type.list([Type.integer(1), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("ets new: options not a list", () => {
      const stacktrace = etsStacktrace(
        "new",
        Type.list([Type.atom("my_table"), Type.atom("abc")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a list")]]),
      );
    });

    it("ets new: options an improper list", () => {
      const stacktrace = etsStacktrace(
        "new",
        Type.list([
          Type.atom("my_table"),
          Type.improperList([Type.atom("set"), Type.atom("abc")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a proper list")]]),
      );
    });

    it("ets new: bad name and options", () => {
      const stacktrace = etsStacktrace(
        "new",
        Type.list([Type.integer(1), Type.atom("abc")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not a list")],
        ]),
      );
    });

    it("ets new: bad name with already_exists cause", () => {
      const stacktrace = etsStacktrace(
        "new",
        Type.list([Type.integer(1), Type.list()]),
        "already_exists",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("ets new: an arity without a cause gives no fragments", () => {
      const stacktrace = etsStacktrace("new", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("ets new: improper arguments without a cause give no fragments", () => {
      const stacktrace = etsStacktrace(
        "new",
        Type.improperList([Type.integer(1), Type.atom("abc")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("ets next, next_lookup, prev and prev_lookup: bad key", () => {
      for (const name of ["next", "next_lookup", "prev", "prev_lookup"]) {
        for (const args of [
          Type.list([Type.atom("my_table"), Type.atom("a")]),
          Type.integer(2),
        ]) {
          const result = format_error(
            Type.atom("badarg"),
            etsStacktrace(name, args),
          );

          assert.deepStrictEqual(
            result,
            Type.map([
              [
                Type.integer(2),
                Type.bitstring("not a key that exists in the table"),
              ],
            ]),
          );
        }
      }
    });

    it("ets next, next_lookup, prev and prev_lookup: id cause", () => {
      for (const name of ["next", "next_lookup", "prev", "prev_lookup"]) {
        const stacktrace = etsStacktrace(
          name,
          Type.list([Type.atom("my_table"), Type.atom("a")]),
          "id",
        );

        const result = format_error(Type.atom("badarg"), stacktrace);

        assert.deepStrictEqual(
          result,
          Type.map([
            [
              Type.integer(1),
              Type.bitstring(
                "the table identifier does not refer to an existing ETS table",
              ),
            ],
          ]),
        );
      }
    });

    it("ets rename: name already exists", () => {
      const stacktrace = etsStacktrace(
        "rename",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("table name already exists")],
        ]),
      );
    });

    it("ets rename: bad table name", () => {
      const stacktrace = etsStacktrace(
        "rename",
        Type.list([Type.atom("my_table"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("invalid table name (must be an atom)"),
          ],
        ]),
      );
    });

    it("ets rename: id cause", () => {
      const stacktrace = etsStacktrace(
        "rename",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
        "id",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier does not refer to an existing ETS table",
            ),
          ],
        ]),
      );
    });

    it("ets rename: bad table name with a cause", () => {
      const stacktrace = etsStacktrace(
        "rename",
        Type.list([Type.atom("my_table"), Type.integer(1)]),
        "id",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier does not refer to an existing ETS table",
            ),
          ],
          [
            Type.integer(2),
            Type.bitstring("invalid table name (must be an atom)"),
          ],
        ]),
      );
    });

    it("ets rename: an arity or improper arguments without a cause give no fragments", () => {
      for (const args of [
        Type.integer(2),
        Type.improperList([Type.atom("my_table"), Type.integer(1)]),
      ]) {
        const result = format_error(
          Type.atom("badarg"),
          etsStacktrace("rename", args),
        );

        assert.deepStrictEqual(result, Type.map());
      }
    });

    it("ets info, internal_select_delete, safe_fixtable, select_replace, setopts and slot: a bad second argument, or only the table for a table cause", () => {
      const args = Type.list([Type.atom("my_table"), Type.integer(-1)]);

      for (const [fun, message] of [
        ["info", "not a valid info item"],
        ["internal_select_delete", "not a valid match specification"],
        ["safe_fixtable", "not a boolean value"],
        ["select_replace", "not a valid match specification"],
        ["setopts", "invalid options"],
        ["slot", "out of range"],
      ]) {
        for (const [argsOrArity, cause, position, expected] of [
          [args, null, 2, message],
          [Type.integer(2), null, 2, message],
          [
            args,
            "id",
            1,
            "the table identifier does not refer to an existing ETS table",
          ],
        ]) {
          const result = format_error(
            Type.atom("badarg"),
            etsStacktrace(fun, argsOrArity, cause),
          );

          assert.deepStrictEqual(
            result,
            Type.map([[Type.integer(position), Type.bitstring(expected)]]),
          );
        }
      }
    });

    it("ets match, match_object, select and select_reverse with 1 arg: a bad continuation, whatever the cause", () => {
      const expected = Type.map([
        [Type.integer(1), Type.bitstring("invalid continuation")],
      ]);

      for (const fun of ["match", "match_object", "select", "select_reverse"]) {
        for (const cause of [null, "access", "id", "type", "abc"]) {
          assert.deepStrictEqual(
            format_error(
              Type.atom("badarg"),
              etsStacktrace(fun, Type.list([Type.atom("a")]), cause),
            ),
            expected,
          );
        }
      }
    });

    it("ets match, match_object, select and select_reverse with 1 or 3 args: an arity or improper arguments without a cause give no fragments", () => {
      const a = Type.atom("a");

      for (const fun of ["match", "match_object", "select", "select_reverse"]) {
        for (const args of [
          Type.integer(1),
          Type.integer(3),
          Type.improperList([a, a, a]),
        ]) {
          assert.deepStrictEqual(
            format_error(Type.atom("badarg"), etsStacktrace(fun, args)),
            Type.map(),
          );
        }
      }
    });

    it("ets match, match_object, select and select_reverse with 3 args: the table's cause and a bad limit", () => {
      const myTable = Type.atom("my_table");

      const accessMessage =
        "the table identifier refers to an ETS table with insufficient access rights";

      const idMessage =
        "the table identifier does not refer to an existing ETS table";

      const typeMessage = "not an atom or a table identifier";

      const spec = Type.list([
        Type.tuple([Type.atom("_"), Type.list(), Type.list([Type.atom("$_")])]),
      ]);

      for (const [table, limit, cause, expected] of [
        [myTable, Type.integer(1), null, []],
        [myTable, Type.integer(0), null, [[3, "out of range"]]],
        [myTable, Type.integer(-1), null, [[3, "out of range"]]],
        [myTable, Type.float(1.5), null, [[3, "not an integer"]]],
        [myTable, Type.atom("a"), null, [[3, "not an integer"]]],
        [myTable, Type.integer(2n ** 64n), null, []],
        [myTable, Type.integer(1), "access", [[1, accessMessage]]],
        [myTable, Type.integer(1), "id", [[1, idMessage]]],
        [Type.integer(1), Type.integer(1), "type", [[1, typeMessage]]],
        [
          myTable,
          Type.integer(0),
          "id",
          [
            [1, idMessage],
            [3, "out of range"],
          ],
        ],
      ]) {
        const expectedMap = Type.map(
          expected.map(([position, message]) => [
            Type.integer(position),
            Type.bitstring(message),
          ]),
        );

        // For match and match_object the second argument is a pattern, which can be any term.
        for (const [fun, secondArg] of [
          ["match", Type.atom("a")],
          ["match_object", Type.atom("a")],
          ["select", spec],
          ["select_reverse", spec],
        ]) {
          assert.deepStrictEqual(
            format_error(
              Type.atom("badarg"),
              etsStacktrace(fun, Type.list([table, secondArg, limit]), cause),
            ),
            expectedMap,
          );
        }
      }
    });

    it("ets match_spec_compile: a bad match spec", () => {
      const spec = Type.atom("a");

      for (const [argsOrArity, expected] of [
        [Type.list([spec]), "not a valid match specification"],
        [Type.integer(1), null],
        [Type.list([spec, spec]), null],
      ]) {
        const stacktrace = etsStacktrace(
          "match_spec_compile",
          argsOrArity,
          null,
        );

        const expectedMap = Type.map(
          expected === null
            ? []
            : [[Type.integer(1), Type.bitstring(expected)]],
        );

        for (const reason of ["badarg", "system_limit"]) {
          assert.deepStrictEqual(
            format_error(Type.atom(reason), stacktrace),
            expectedMap,
          );
        }
      }
    });

    it("ets select, select_count and select_reverse: a bad match spec, or only the table for a table cause", () => {
      const args = Type.list([Type.atom("my_table"), Type.atom("a")]);

      for (const [argsOrArity, cause, expected] of [
        [args, null, [2, "not a valid match specification"]],
        [
          args,
          "id",
          [1, "the table identifier does not refer to an existing ETS table"],
        ],
        [Type.integer(2), null, null],
        [
          Type.improperList([Type.atom("my_table"), Type.atom("a")]),
          null,
          null,
        ],
      ]) {
        const expectedMap = Type.map(
          expected === null
            ? []
            : [[Type.integer(expected[0]), Type.bitstring(expected[1])]],
        );

        for (const name of ["select", "select_count", "select_reverse"]) {
          const stacktrace = etsStacktrace(name, argsOrArity, cause);

          for (const reason of ["badarg", "system_limit"]) {
            assert.deepStrictEqual(
              format_error(Type.atom(reason), stacktrace),
              expectedMap,
            );
          }
        }
      }
    });

    describe("ets select and select_reverse with 3 args: the match spec", () => {
      const idMessage =
        "the table identifier does not refer to an existing ETS table";

      const specMessage = "not a valid match specification";

      const specWithBody = (...body) =>
        Type.list([Type.tuple([Type.atom("_"), Type.list(), Type.list(body)])]);

      const goodSpec = specWithBody(Type.atom("$_"));

      const assertFragments = (spec, limit, cause, expected) => {
        const args = Type.list([Type.atom("my_table"), spec, limit]);

        const expectedMap = Type.map(
          expected.map(([position, message]) => [
            Type.integer(position),
            Type.bitstring(message),
          ]),
        );

        for (const fun of ["select", "select_reverse"]) {
          assert.deepStrictEqual(
            format_error(Type.atom("badarg"), etsStacktrace(fun, args, cause)),
            expectedMap,
          );
        }
      };

      it("a bad one", () => {
        for (const spec of [
          Type.atom("a"),
          Type.list(),
          Type.list([Type.atom("a")]),
          Type.improperList([Type.listToArray(goodSpec)[0], Type.atom("a")]),
          specWithBody(),
          Type.reference(ERTS.nodeTable.LOCAL_NODE, 0, [1, 2, 3]),
        ]) {
          assertFragments(spec, Type.integer(1), null, [[2, specMessage]]);
        }
      });

      it("a compiled one is fine", () => {
        const compiledSpec = Erlang_Ets["match_spec_compile/1"](goodSpec);

        assertFragments(compiledSpec, Type.integer(1), null, []);
        assertFragments(compiledSpec, Type.integer(0), null, [
          [3, "out of range"],
        ]);
      });

      it("a bad one with other bad arguments", () => {
        const spec = Type.atom("a");

        assertFragments(spec, Type.integer(0), null, [
          [2, specMessage],
          [3, "out of range"],
        ]);

        assertFragments(spec, Type.integer(1), "id", [
          [1, idMessage],
          [2, specMessage],
        ]);

        assertFragments(spec, Type.float(1.5), "id", [
          [1, idMessage],
          [2, specMessage],
          [3, "not an integer"],
        ]);
      });

      // Client-only: the server raises SystemLimitError here.
      it("one past the system limit gives no fragments", () => {
        let deep = Type.list();

        for (let i = 0; i < 50_000; ++i) {
          deep = Type.list([deep]);
        }

        assertFragments(specWithBody(deep), Type.integer(0), "id", []);
      });

      // Client-only: a page's bundle has the match spec compiler only when it can compile a spec.
      it("one that isn't a reference is fine without the compiler", () => {
        const originalModule = globalThis.Erlang_Ets;

        try {
          for (const module of [undefined, {}]) {
            globalThis.Erlang_Ets = module;

            assertFragments(Type.atom("a"), Type.integer(0), null, [
              [3, "out of range"],
            ]);
          }
        } finally {
          globalThis.Erlang_Ets = originalModule;
        }
      });
    });

    it("ets update_counter: the table's cause, a bad operation and a bad default", () => {
      const a = Type.atom("a");
      const b = Type.atom("b");
      const c = Type.atom("c");
      const one = Type.integer(1);
      const table = Type.atom("my_table");
      const pair = Type.tuple([one, one]);
      const quad = Type.tuple([one, one, one, one]);
      const badQuad = Type.tuple([one, one, one, b]);
      const triple = Type.tuple([one, one, one]);
      const empty = Type.tuple([]);
      const tupleC = Type.tuple([c]);

      const counterMessage =
        "the value in the given position, in the object, is not an integer";
      const idMessage =
        "the table identifier does not refer to an existing ETS table";
      const keyMessage = "not a key that exists in the table";
      const keyposMessage = "the position is the same as the key position";
      const opMessage = "not a valid update operation";
      const positionMessage =
        "the position in the update operation is out of range";
      const sizeMessage = "default tuple too small";

      for (const [args, cause, expected] of [
        [[one], "none", {3: counterMessage}],
        [[pair], "none", {3: counterMessage}],
        [[quad], "none", {3: counterMessage}],
        [[Type.list([pair, quad, one])], "none", {3: counterMessage}],
        [[b], "none", {3: opMessage}],
        [[triple], "none", {3: opMessage}],
        [[badQuad], "none", {3: opMessage}],
        [[Type.list([pair, b])], "none", {3: opMessage}],
        [[Type.improperList([b, one])], "none", {3: opMessage}],
        [[pair], "badkey", {2: keyMessage}],
        [[b], "badkey", {2: keyMessage, 3: opMessage}],
        [[b], "keypos", {3: keyposMessage}],
        [[b], "position", {3: positionMessage}],
        [[pair], "default", {}],
        [[pair], "id", {1: idMessage}],
        [[b], "id", {1: idMessage, 3: opMessage}],
        [[pair, tupleC], "none", {3: counterMessage}],
        [[b, tupleC], "none", {3: opMessage}],
        [[pair, empty], "none", {4: "is an empty tuple"}],
        [[b, c], "none", {3: opMessage, 4: "not a tuple"}],
        [[b, c], "badkey", {2: keyMessage, 3: opMessage, 4: "not a tuple"}],
        [[b, c], "keypos", {3: keyposMessage, 4: "not a tuple"}],
        [[b, c], "position", {3: positionMessage}],
        [[pair, tupleC], "default", {4: sizeMessage}],
        [[b, c], "id", {1: idMessage}],
        [[Type.improperList([pair, one]), c], "id", {1: idMessage}],
      ]) {
        assert.deepStrictEqual(
          format_error(
            Type.atom("badarg"),
            etsStacktrace(
              "update_counter",
              Type.list([table, a, ...args]),
              cause,
            ),
          ),
          Type.map(
            Object.entries(expected).map(([index, message]) => [
              Type.integer(Number(index)),
              Type.bitstring(message),
            ]),
          ),
        );
      }
    });

    it("ets update_element: the table's cause, a bad spec and a bad default", () => {
      const a = Type.atom("a");
      const b = Type.atom("b");
      const c = Type.atom("c");
      const table = Type.atom("my_table");
      const pair = Type.tuple([Type.integer(2), Type.integer(1)]);
      const zeroPair = Type.tuple([Type.integer(0), Type.integer(1)]);
      const empty = Type.tuple([]);
      const tupleC = Type.tuple([c]);

      const idMessage =
        "the table identifier does not refer to an existing ETS table";
      const keyposMessage = "the position is the same as the key position";
      const positionMessage =
        "the position in the update operation is out of range";
      const sizeMessage = "default tuple too small";
      const specMessage = "is not a valid element specification";

      for (const [args, cause, expected] of [
        [[pair], "none", {3: "out of range"}],
        [[Type.list()], "none", {3: "out of range"}],
        [[zeroPair], "none", {3: specMessage}],
        [[Type.list([pair, b])], "none", {3: specMessage}],
        [[Type.improperList([b, Type.integer(0)])], "none", {3: specMessage}],
        [[b], "keypos", {3: keyposMessage}],
        [[b], "position", {3: positionMessage}],
        [[pair], "id", {1: idMessage}],
        [[b], "id", {1: idMessage, 3: specMessage}],
        [[pair, tupleC], "none", {3: "out of range"}],
        [[b, tupleC], "none", {3: specMessage}],
        [[b, empty], "none", {4: "is an empty tuple"}],
        [[b, c], "keypos", {3: keyposMessage}],
        [[b, c], "position", {3: positionMessage}],
        [[b, empty], "default", {4: sizeMessage}],
        [[pair, c], "default", {4: "not a tuple"}],
        [[pair, tupleC], "id", {1: idMessage, 3: "out of range"}],
        [[b, c], "id", {1: idMessage, 4: "not a tuple"}],
      ]) {
        assert.deepStrictEqual(
          format_error(
            Type.atom("badarg"),
            etsStacktrace(
              "update_element",
              Type.list([table, a, ...args]),
              cause,
            ),
          ),
          Type.map(
            Object.entries(expected).map(([index, message]) => [
              Type.integer(Number(index)),
              Type.bitstring(message),
            ]),
          ),
        );
      }
    });

    it("ets update_counter and update_element: other arguments are formatted by the cause alone", () => {
      const a = Type.atom("a");
      const table = Type.atom("my_table");
      const [zero, one, two] = [0, 1, 2].map((value) => Type.integer(value));

      for (const args of [
        Type.integer(3),
        Type.list([table, a]),
        Type.improperList([table, a, zero]),
        Type.list([table, a, zero, one, two]),
      ]) {
        for (const fun of ["update_counter", "update_element"]) {
          assert.deepStrictEqual(
            format_error(Type.atom("badarg"), etsStacktrace(fun, args)),
            Type.map(),
          );
        }
      }
    });

    it("ets whereis: bad table name, whatever the cause and arguments", () => {
      for (const stacktrace of [
        etsStacktrace("whereis", Type.list([Type.integer(1)])),
        etsStacktrace("whereis", Type.list([Type.integer(1)]), "id"),
        etsStacktrace("whereis", Type.integer(1)),
      ]) {
        const result = format_error(Type.atom("badarg"), stacktrace);

        assert.deepStrictEqual(
          result,
          Type.map([
            [
              Type.integer(1),
              Type.bitstring("invalid table name (must be an atom)"),
            ],
          ]),
        );
      }
    });

    it("ets unknown functions are formatted by their cause", () => {
      const stacktrace = etsStacktrace(
        "my_fun",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
        "id",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the table identifier does not refer to an existing ETS table",
            ),
          ],
        ]),
      );
    });

    it("binary unhex: not a valid hex", () => {
      const stacktrace = binaryStacktrace(
        "unhex",
        Type.list([Type.bitstring("zz")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("zz is not a valid hex")]]),
      );
    });

    it("binary unhex: invalid UTF-8", () => {
      const stacktrace = binaryStacktrace(
        "unhex",
        Type.list([Bitstring.fromBytes(new Uint8Array([255]))]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Bitstring.concat([
              Bitstring.fromBytes(new Uint8Array([255])),
              Type.bitstring(" is not a valid hex"),
            ]),
          ],
        ]),
      );
    });

    it("ets causes about other arguments give no fragments", () => {
      for (const cause of [
        "badkey",
        "default",
        "keypos",
        "none",
        "not_owner",
        "owner",
        "position",
      ]) {
        const stacktrace = etsStacktrace(
          "lookup",
          Type.list([Type.atom("my_table"), Type.atom("a")]),
          cause,
        );

        const result = format_error(Type.atom("badarg"), stacktrace);

        assert.deepStrictEqual(result, Type.map());
      }
    });

    it("io format: terminated device", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.atom("my_device"), Type.bitstring("a"), Type.list()]),
        Type.tuple([Type.atom("io"), Type.atom("terminated")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("the device has terminated")],
        ]),
      );
    });

    it("io fwrite: current process as the device", () => {
      const result = formatIoError(
        "fwrite",
        Type.list([Type.atom("my_device"), Type.bitstring("a"), Type.list()]),
        Type.tuple([Type.atom("io"), Type.atom("calling_self")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the device is not allowed to be the current process",
            ),
          ],
        ]),
      );
    });

    it("io format: arguments not a list", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("~p"), Type.atom("x")]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a list")]]),
      );
    });

    it("io format: arguments not a list for a device", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.atom("my_device"),
          Type.bitstring("~p"),
          Type.atom("x"),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("io format: bad format and arguments", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.integer(1), Type.integer(2)]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid format string")],
          [Type.integer(2), Type.bitstring("not a list")],
        ]),
      );
    });

    it("io format: bad format and arguments for a device", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.atom("my_device"), Type.integer(1), Type.integer(2)]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not a valid format string")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("io format: bad format and improper arguments", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.integer(1),
          Type.improperList([Type.integer(1), Type.integer(2)]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid format string")],
          [Type.integer(2), Type.bitstring("not a proper list")],
        ]),
      );
    });

    it("io format: bad format and no argument list", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.integer(1)]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid format string")],
        ]),
      );
    });

    it("io format: a bitstring as the format", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring([1]), Type.list()]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid format string")],
        ]),
      );
    });

    it("io format: an improper list as the format", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.improperList([Type.integer(97), Type.integer(98)]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid format string")],
        ]),
      );
    });

    it("io format: a list with a binary as the format", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.list([Type.bitstring("a")]), Type.list()]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid format string")],
        ]),
      );
    });

    it("io format: a PID and a format string", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.pid("my_node", [0, 11, 222]), Type.bitstring("abc")]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid format string")],
          [Type.integer(2), Type.bitstring("not a list")],
          [
            Type.atom("general"),
            Type.bitstring("possibly missing argument list"),
          ],
        ]),
      );
    });

    it("io format: a PID and a format string for a device", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.atom("my_device"),
          Type.pid("my_node", [0, 11, 222]),
          Type.bitstring("abc"),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not a valid format string")],
          [Type.integer(3), Type.bitstring("not a list")],
          [
            Type.atom("general"),
            Type.bitstring("possibly missing argument list"),
          ],
        ]),
      );
    });

    it("io format: a PID and no format string", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.pid("my_node", [0, 11, 222]),
          Type.list([Type.atom("x")]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid format string")],
        ]),
      );
    });

    it("io format: too few arguments", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("~p"), Type.list()]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: no argument list", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("~p")]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: too many arguments for a device", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.atom("my_device"),
          Type.bitstring("abc"),
          Type.list([Type.integer(1)]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: wrong number of arguments for an atom", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.atom("user"), Type.list([Type.integer(1)])]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
          [
            Type.atom("general"),
            Type.bitstring("possibly missing argument list"),
          ],
        ]),
      );
    });

    it("io format: wrong number of arguments for an atom and a device", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.atom("my_device"),
          Type.atom("user"),
          Type.list([Type.integer(1)]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("wrong number of arguments")],
          [
            Type.atom("general"),
            Type.bitstring("possibly missing argument list"),
          ],
        ]),
      );
    });

    it("io format: too few arguments for width, precision, padding and modifier", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~*.*.*Kp"),
          Type.list([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
            Type.integer(4),
          ]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: too many arguments for width, precision, padding and modifier", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~*.*.*Kp"),
          Type.list([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
            Type.integer(4),
            Type.integer(5),
            Type.integer(6),
          ]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: too few arguments for a negative width", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("~-*p"), Type.list([Type.integer(1)])]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: too many arguments for a negative width", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~-*p"),
          Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: too few arguments for literal width, precision and padding", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~-10.5.*tlkp"),
          Type.list([Type.integer(1)]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: too many arguments for literal width, precision and padding", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~-10.5._tlkp"),
          Type.list([Type.integer(1), Type.integer(2)]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: too few arguments for controls that take two", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~x~X~W~P"),
          Type.list([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
            Type.integer(4),
            Type.integer(5),
            Type.integer(6),
            Type.integer(7),
          ]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: too many arguments for controls that take two", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~x~X~W~P"),
          Type.list([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
            Type.integer(4),
            Type.integer(5),
            Type.integer(6),
            Type.integer(7),
            Type.integer(8),
            Type.integer(9),
          ]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: too few arguments for controls that take one", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~c~f~e~g~s~w~p~b~B~+~#~i"),
          Type.list([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
            Type.integer(4),
            Type.integer(5),
            Type.integer(6),
            Type.integer(7),
            Type.integer(8),
            Type.integer(9),
            Type.integer(10),
            Type.integer(11),
          ]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: too many arguments for controls that take one", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~c~f~e~g~s~w~p~b~B~+~#~i"),
          Type.list([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
            Type.integer(4),
            Type.integer(5),
            Type.integer(6),
            Type.integer(7),
            Type.integer(8),
            Type.integer(9),
            Type.integer(10),
            Type.integer(11),
            Type.integer(12),
            Type.integer(13),
          ]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: arguments for controls that take none", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("~~~n"), Type.list([Type.integer(1)])]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: invalid control character", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("~y"), Type.list([Type.integer(1)])]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("format string invalid (invalid control ~y)"),
          ],
        ]),
      );
    });

    it("io format: invalid control character for a device", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.atom("my_device"),
          Type.bitstring("~y"),
          Type.list([Type.integer(1)]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("format string invalid (invalid control ~y)"),
          ],
        ]),
      );
    });

    it("io format: invalid control character in a list", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.list([Type.integer(126), Type.integer(322)]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("format string invalid (invalid control ~ł)"),
          ],
        ]),
      );
    });

    it("io format: invalid control character in an atom", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.atom("~ł"), Type.list()]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("format string invalid (invalid control ~ł)"),
          ],
        ]),
      );
    });

    it("io format: invalid control character and improper arguments", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~y"),
          Type.improperList([Type.integer(1), Type.integer(2)]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("format string invalid (invalid control ~y)"),
          ],
        ]),
      );
    });

    it("io format: a minus sign with no width", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("~-p"), Type.list([Type.integer(1)])]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("format string invalid (invalid control ~-)"),
          ],
        ]),
      );
    });

    it("io format: a dot after the precision at the end", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("~5.2."), Type.list([Type.integer(1)])]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("format string invalid (invalid control ~.)"),
          ],
        ]),
      );
    });

    it("io format: the bytes of a binary are read as characters", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("~ÿ"), Type.list()]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("format string invalid (invalid control ~Ã)"),
          ],
        ]),
      );
    });

    it("io format: a tilde with a combining character starts no control sequence", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.list([
            Type.integer(126),
            Type.integer(769),
            Type.integer(126),
            Type.integer(112),
          ]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: a tilde with more than one combining character starts no control sequence", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.list([
            Type.integer(126),
            Type.integer(769),
            Type.integer(770),
            Type.integer(126),
            Type.integer(112),
          ]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: a surrogate after a tilde with a combining character", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.list([
            Type.integer(126),
            Type.integer(769),
            Type.integer(55296),
            Type.integer(126),
            Type.integer(112),
          ]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: a character between a tilde with a combining character and an integer that is no character", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.list([
            Type.integer(126),
            Type.integer(769),
            Type.integer(97),
            Type.integer(1114112),
            Type.integer(126),
            Type.integer(112),
          ]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("wrong number of arguments")],
        ]),
      );
    });

    it("io format: truncated", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("abc~5.2t"), Type.list([Type.integer(1)])]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("format string invalid (truncated)"),
          ],
        ]),
      );
    });

    it("io format: truncated after the tilde", () => {
      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("~"), Type.list()]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("format string invalid (truncated)"),
          ],
        ]),
      );
    });

    // Client-only: OTP's formatter raises here. The client gives the bare "argument error" instead.
    it("io format: a control character above the last character, no fragments", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.list([Type.integer(126), Type.integer(1114112)]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(result, Type.map());
    });

    // Client-only: OTP's formatter raises here. The client gives the bare "argument error" instead.
    it("io format: a negative control character after a width, no fragments", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.list([Type.integer(126), Type.integer(49), Type.integer(-1)]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(result, Type.map());
    });

    // Client-only: OTP's formatter raises here. The client gives the bare "argument error" instead.
    it("io format: an integer that is no character after a tilde with a combining character, no fragments", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.list([
            Type.integer(126),
            Type.integer(769),
            Type.integer(1114112),
          ]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(result, Type.map());
    });

    // Client-only: OTP's formatter raises here. The client gives the bare "argument error" instead.
    it("io format: a negative integer after a tilde with a combining character, no fragments", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.list([Type.integer(126), Type.integer(769), Type.integer(-1)]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(result, Type.map());
    });

    // Client-only: OTP gives a text that is no valid chardata here, and Elixir raises when it builds the
    // message from it. The client gives the bare "argument error" instead.
    it("io format: a surrogate as the control character", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.list([Type.integer(126), Type.integer(55296)]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(result, Type.map());
    });

    it("io format: arguments of wrong types", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~s~f~b~c"),
          Type.list([
            Type.integer(1),
            Type.integer(1),
            Type.float(1.5),
            Type.atom("a"),
          ]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring(
              "element 1 must be of type string\nelement 2 must be of type float\nelement 3 must be of type integer\nelement 4 must be of type integer",
            ),
          ],
        ]),
      );
    });

    it("io format: arguments of wrong types for a device", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.atom("my_device"),
          Type.bitstring("~s"),
          Type.list([Type.float(1.5)]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("element 1 must be of type string")],
        ]),
      );
    });

    it("io format: an argument of a wrong type among valid ones", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~p~e~w~B~s"),
          Type.list([
            Type.atom("a"),
            Type.float(1.5),
            Type.atom("b"),
            Type.atom("c"),
            Type.atom("d"),
          ]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("element 4 must be of type integer"),
          ],
        ]),
      );
    });

    it("io format: arguments of wrong types for width, precision and padding", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.atom("my_device"),
          Type.bitstring("~*.*.*p"),
          Type.list([
            Type.atom("a"),
            Type.atom("b"),
            Type.atom("c"),
            Type.integer(1),
          ]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(3),
            Type.bitstring(
              "element 1 must be of type integer\nelement 2 must be of type integer\nelement 3 must be of type integer",
            ),
          ],
        ]),
      );
    });

    it("io format: arguments of wrong types for controls that take two", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~W~x"),
          Type.list([
            Type.integer(1),
            Type.atom("a"),
            Type.integer(2),
            Type.integer(3),
          ]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring(
              "element 2 must be of type integer\nelement 4 must be of type string",
            ),
          ],
        ]),
      );
    });

    it("io format: a bitstring that is no binary for a string", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~s"),
          Type.list([Type.bitstring([1, 0, 1])]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("element 1 must be of type string")],
        ]),
      );
    });

    it("io format: a binary that is no valid text for a string", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~s"),
          Type.list([Bitstring.fromBytes(new Uint8Array([255]))]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("failed to format string")],
        ]),
      );
    });

    it("io format: a list that is no chardata for a string", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~ts"),
          Type.list([Type.list([Type.atom("x")])]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("element 1 must be of type string")],
        ]),
      );
    });

    it("io format: a string with an invalid character before a term that is no chardata", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~s"),
          Type.list([Type.list([Type.integer(55296), Type.atom("x")])]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("element 1 must be of type string")],
        ]),
      );
    });

    it("io format: bad order of map keys", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~Kp"),
          Type.list([Type.integer(1), Type.integer(1)]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring(
              "element 1 must be 'undefined', 'ordered', 'reversed', or a fun that takes two arguments",
            ),
          ],
        ]),
      );
    });

    it("io format: a fun with a wrong arity as the order of map keys", () => {
      const fun1 = clauseFunFixture(1, [], contextFixture());

      const result = formatIoError(
        "format",
        Type.list([Type.bitstring("~Kp"), Type.list([fun1, Type.integer(1)])]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring(
              "element 1 must be 'undefined', 'ordered', 'reversed', or a fun that takes two arguments",
            ),
          ],
        ]),
      );
    });

    it("io format: valid order of map keys", () => {
      const fun2 = clauseFunFixture(2, [], contextFixture());

      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~Kp~Kp~Kp~Kp"),
          Type.list([
            Type.atom("undefined"),
            Type.integer(1),
            Type.atom("ordered"),
            Type.integer(1),
            Type.atom("reversed"),
            Type.integer(1),
            fun2,
            Type.integer(1),
          ]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("failed to format string")],
        ]),
      );
    });

    it("io format: formatting failed", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.bitstring("~s"),
          Type.list([Type.list([Type.integer(300)])]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("failed to format string")],
        ]),
      );
    });

    it("io format: formatting failed for a device", () => {
      const result = formatIoError(
        "format",
        Type.list([
          Type.atom("my_device"),
          Type.bitstring("~s"),
          Type.list([Type.list([Type.integer(300)])]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("failed to format string")],
        ]),
      );
    });

    // The device gives put_chars also when formatting failed.
    it("io format: formatting fails again for a device that names no reason", () => {
      const format = Type.bitstring("~s");
      const args = Type.list([Type.list([Type.integer(300)])]);
      const formatter = sinon.fake(() =>
        Interpreter.raiseArgumentError("my message"),
      );

      const result = withIoLibFormat(formatter, () =>
        formatIoError(
          "format",
          Type.list([format, args]),
          Type.tuple([Type.atom("device"), Type.atom("put_chars")]),
        ),
      );

      assert.deepStrictEqual(formatter.args, [[format, args]]);
      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("failed to format string")],
        ]),
      );
    });

    it("io format: formatting fails again for a given device that names no reason", () => {
      const format = Type.bitstring("~s");
      const args = Type.list([Type.list([Type.integer(300)])]);
      const formatter = sinon.fake(() =>
        Interpreter.raiseArgumentError("my message"),
      );

      const result = withIoLibFormat(formatter, () =>
        formatIoError(
          "format",
          Type.list([Type.atom("my_device"), format, args]),
          Type.tuple([Type.atom("device"), Type.atom("put_chars")]),
        ),
      );

      assert.deepStrictEqual(formatter.args, [[format, args]]);
      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("failed to format string")],
        ]),
      );
    });

    it("io format: formatting works but the device can't print the text", () => {
      const format = Type.bitstring("~ts");
      const args = Type.list([Type.list([Type.integer(55296)])]);
      const formatter = sinon.fake((_format, args) => args);

      const result = withIoLibFormat(formatter, () =>
        formatIoError(
          "format",
          Type.list([format, args]),
          Type.tuple([Type.atom("device"), Type.atom("put_chars")]),
        ),
      );

      assert.deepStrictEqual(formatter.args, [[format, args]]);
      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("general"), Type.bitstring("unknown error: put_chars")],
        ]),
      );
    });

    it("io format: formatting works but the given device can't print the text", () => {
      const format = Type.bitstring("~ts");
      const args = Type.list([Type.list([Type.integer(55296)])]);
      const formatter = sinon.fake((_format, args) => args);

      const result = withIoLibFormat(formatter, () =>
        formatIoError(
          "format",
          Type.list([Type.atom("my_device"), format, args]),
          Type.tuple([Type.atom("device"), Type.atom("put_chars")]),
        ),
      );

      assert.deepStrictEqual(formatter.args, [[format, args]]);
      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("general"), Type.bitstring("unknown error: put_chars")],
        ]),
      );
    });

    // Client-only: on the BEAM the fun can wait here too.
    it("io format: a fun that waits while formatting again is no failed formatting", () => {
      const format = Type.bitstring("~Kp");
      const args = Type.list([waitingFunFixture(["a", "b"]), Type.map()]);

      const formatter = sinon.fake((_format, args) =>
        Interpreter.callAnonymousFunctionSync(Type.listHead(args), [
          Type.integer(1),
          Type.integer(2),
        ]),
      );

      const result = withIoLibFormat(formatter, () =>
        formatIoError(
          "format",
          Type.list([format, args]),
          Type.tuple([Type.atom("device"), Type.atom("put_chars")]),
        ),
      );

      sinon.assert.calledOnceWithExactly(formatter, format, args);
      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("general"), Type.bitstring("unknown error: put_chars")],
        ]),
      );
    });

    // Client-only: a fault of the runtime itself is no failed formatting.
    it("io format: a JavaScript error while formatting again is passed on", () => {
      const error = new TypeError("my message");
      const formatter = sinon.fake.throws(error);

      assert.throws(
        () =>
          withIoLibFormat(formatter, () =>
            formatIoError(
              "format",
              Type.list([Type.bitstring("abc")]),
              Type.tuple([Type.atom("device"), Type.atom("put_chars")]),
            ),
          ),
        TypeError,
        "my message",
      );
    });

    it("io fwrite: an argument of a wrong type", () => {
      const result = formatIoError(
        "fwrite",
        Type.list([Type.bitstring("~s"), Type.list([Type.float(1.5)])]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("element 1 must be of type string")],
        ]),
      );
    });

    it("io fwrite: arguments not a list for a device", () => {
      const result = formatIoError(
        "fwrite",
        Type.list([
          Type.atom("my_device"),
          Type.bitstring("~p"),
          Type.atom("x"),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("io fwrite: bad format and arguments", () => {
      const result = formatIoError(
        "fwrite",
        Type.list([Type.integer(1), Type.integer(2)]),
        Type.tuple([Type.atom("device"), Type.atom("format")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid format string")],
          [Type.integer(2), Type.bitstring("not a list")],
        ]),
      );
    });

    // Client-only: a bundle has the checker only when its code reaches a function that takes a format.
    it("io format: no fragments when the checker isn't loaded", () => {
      const checker = Erlang_Erl_Stdlib_Errors["_check_io_format/3"];
      delete Erlang_Erl_Stdlib_Errors["_check_io_format/3"];

      try {
        const result = formatIoError(
          "format",
          Type.list([Type.integer(1), Type.integer(2)]),
          Type.tuple([Type.atom("device"), Type.atom("format")]),
        );

        assert.deepStrictEqual(result, Type.map());
      } finally {
        Erlang_Erl_Stdlib_Errors["_check_io_format/3"] = checker;
      }
    });

    it("io nl: terminated default device", () => {
      const result = formatIoError(
        "nl",
        Type.list(),
        Type.tuple([Type.atom("io"), Type.atom("terminated")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("general"), Type.bitstring("the device has terminated")],
        ]),
      );
    });

    it("io nl: another error of the device", () => {
      const result = formatIoError(
        "nl",
        Type.list([Type.atom("my_device")]),
        Type.tuple([Type.atom("device"), Type.atom("abc")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("general"), Type.bitstring("unknown error: abc")],
        ]),
      );
    });

    it("io put_chars: unknown device", () => {
      const result = formatIoError(
        "put_chars",
        Type.list([Type.atom("my_device"), Type.bitstring("a")]),
        Type.tuple([Type.atom("io"), Type.atom("arguments")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("the device does not exist")],
        ]),
      );
    });

    it("io put_chars: bad characters", () => {
      const result = formatIoError(
        "put_chars",
        Type.list([Type.atom("my_device"), Type.list([Type.atom("x")])]),
        Type.tuple([Type.atom("device"), Type.atom("put_chars")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("io put_chars: invalid UTF-8", () => {
      const result = formatIoError(
        "put_chars",
        Type.list([
          Type.atom("my_device"),
          Type.list([Bitstring.fromBytes([255]), Type.integer(10)]),
        ]),
        Type.tuple([Type.atom("device"), Type.atom("put_chars")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("io write: unknown device", () => {
      const result = formatIoError(
        "write",
        Type.list([Type.atom("my_device"), Type.integer(1)]),
        Type.tuple([Type.atom("io"), Type.atom("arguments")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("the device does not exist")],
        ]),
      );
    });

    it("io other functions: terminated device", () => {
      const result = formatIoError(
        "get_line",
        Type.list([Type.atom("my_device"), Type.bitstring("a")]),
        Type.tuple([Type.atom("io"), Type.atom("terminated")]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("general"), Type.bitstring("the device has terminated")],
        ]),
      );
    });

    // Client-only: OTP's formatter raises, which Elixir turns into the bare "argument error", as it does
    // no fragments.
    it("io put_chars: bad characters for the user device, no fragments", () => {
      const chars = Type.list([Type.atom("x")]);
      const reason = Type.tuple([
        Type.atom("put_chars"),
        Type.atom("unicode"),
        chars,
      ]);
      const cause = Type.tuple([Type.atom("device"), reason]);
      const args = Type.list([Type.atom("my_device"), chars]);
      const result = formatIoError("put_chars", args, cause);

      assert.deepStrictEqual(result, Type.map());
    });

    describe("io: reasons of a device process", () => {
      const badCharData = Type.bitstring(
        "not valid character data (an iodata term)",
      );

      const device = Type.atom("my_device");
      const enotsup = Type.tuple([Type.atom("device"), Type.atom("enotsup")]);

      const noTranslation = Type.tuple([
        Type.atom("device"),
        Type.tuple([
          Type.atom("no_translation"),
          Type.atom("unicode"),
          Type.atom("latin1"),
        ]),
      ]);

      const noTranslationText = Type.bitstring(
        "device failed to transcode string from unicode to latin1",
      );

      const posixText = Type.list([
        Type.charlist("operation not supported"),
        Type.integer(32),
        Type.integer(40),
        Type.charlist("enotsup"),
        Type.integer(41),
      ]);

      const general = (text) => Type.map([[Type.atom("general"), text]]);
      const firstArgument = (text) => Type.map([[Type.integer(1), text]]);

      // The functions with the device given, and without it.
      const callsWithDevice = [
        ["format", [device, Type.bitstring("a"), Type.list()]],
        ["fwrite", [device, Type.bitstring("a"), Type.list()]],
        ["nl", [device]],
        ["put_chars", [device, Type.bitstring("a")]],
        ["write", [device, Type.integer(1)]],
      ];

      const callsWithoutDevice = [
        ["format", [Type.bitstring("a"), Type.list()]],
        ["fwrite", [Type.bitstring("a"), Type.list()]],
        ["nl", []],
        ["put_chars", [Type.bitstring("a")]],
        ["write", [Type.integer(1)]],
      ];

      let originalModule;

      // Unit tests load only ports, so this stands in for the compiled function.
      beforeEach(() => {
        originalModule = globalThis.Erlang_Erl_Posix_Msg;

        globalThis.Erlang_Erl_Posix_Msg = {
          "message/1": (reason) => {
            const name = Type.atomToString(reason);

            return Type.charlist(
              name === "enotsup"
                ? "operation not supported"
                : `unknown POSIX error: ${name}`,
            );
          },
        };
      });

      afterEach(() => {
        if (originalModule === undefined) {
          delete globalThis.Erlang_Erl_Posix_Msg;
        } else {
          globalThis.Erlang_Erl_Posix_Msg = originalModule;
        }
      });

      it("failed translation, with the device given", () => {
        for (const [name, args] of callsWithDevice) {
          assert.deepStrictEqual(
            formatIoError(name, Type.list(args), noTranslation),
            firstArgument(noTranslationText),
          );
        }
      });

      it("failed translation, without the device", () => {
        for (const [name, args] of callsWithoutDevice) {
          assert.deepStrictEqual(
            formatIoError(name, Type.list(args), noTranslation),
            general(noTranslationText),
          );
        }
      });

      it("failed translation, another function", () => {
        assert.deepStrictEqual(
          formatIoError("get_line", Type.list([device]), noTranslation),
          general(noTranslationText),
        );
      });

      it("failed translation, encodings that aren't plain atoms", () => {
        const longList = Type.list(
          Array.from({length: 31}, (_item, index) =>
            Type.integer(1000 + index),
          ),
        );

        const testCases = [
          [
            Type.bitstring("é"),
            Type.atom("Ã©"),
            "device failed to transcode string from <<\"Ã©\">> to 'Ã©'",
          ],
          [
            longList,
            Type.atom("latin1"),
            "device failed to transcode string from [1000,1001,1002,1003,1004,1005,1006,\n" +
              "                                        1007,1008,1009,1010,1011,1012,1013,\n" +
              "                                        1014,1015,1016,1017,1018,1019,1020,\n" +
              "                                        1021,1022,1023,1024,1025,1026,1027,\n" +
              "                                        1028,1029,1030] to latin1",
          ],
          [
            Type.atom("unicode"),
            longList,
            "device failed to transcode string from unicode to [1000,1001,1002,1003,1004,\n" +
              "                                                   1005,1006,1007,1008,1009,\n" +
              "                                                   1010,1011,1012,1013,1014,\n" +
              "                                                   1015,1016,1017,1018,1019,\n" +
              "                                                   1020,1021,1022,1023,1024,\n" +
              "                                                   1025,1026,1027,1028,1029,\n" +
              "                                                   1030]",
          ],
          [
            longList,
            longList,
            "device failed to transcode string from [1000,1001,1002,1003,1004,1005,1006,\n" +
              "                                        1007,1008,1009,1010,1011,1012,1013,\n" +
              "                                        1014,1015,1016,1017,1018,1019,1020,\n" +
              "                                        1021,1022,1023,1024,1025,1026,1027,\n" +
              "                                        1028,1029,1030] to [1000,1001,1002,\n" +
              "                                                            1003,1004,1005,\n" +
              "                                                            1006,1007,1008,\n" +
              "                                                            1009,1010,1011,\n" +
              "                                                            1012,1013,1014,\n" +
              "                                                            1015,1016,1017,\n" +
              "                                                            1018,1019,1020,\n" +
              "                                                            1021,1022,1023,\n" +
              "                                                            1024,1025,1026,\n" +
              "                                                            1027,1028,1029,\n" +
              "                                                            1030]",
          ],
        ];

        for (const [from, to, text] of testCases) {
          const cause = Type.tuple([
            Type.atom("device"),
            Type.tuple([Type.atom("no_translation"), from, to]),
          ]);

          assert.deepStrictEqual(
            formatIoError("nl", Type.list([device]), cause),
            firstArgument(Type.bitstring(text)),
          );
        }
      });

      it("POSIX error, with the device given", () => {
        for (const [name, args] of callsWithDevice) {
          assert.deepStrictEqual(
            formatIoError(name, Type.list(args), enotsup),
            firstArgument(posixText),
          );
        }
      });

      it("POSIX error, without the device", () => {
        for (const [name, args] of callsWithoutDevice) {
          assert.deepStrictEqual(
            formatIoError(name, Type.list(args), enotsup),
            general(posixText),
          );
        }
      });

      it("POSIX error, put_chars with bad characters", () => {
        const badChars = Type.list([Type.atom("x")]);

        assert.deepStrictEqual(
          formatIoError("put_chars", Type.list([device, badChars]), enotsup),
          Type.map([
            [Type.integer(1), posixText],
            [Type.integer(2), badCharData],
          ]),
        );

        assert.deepStrictEqual(
          formatIoError("put_chars", Type.list([badChars]), enotsup),
          Type.map([
            [Type.atom("general"), posixText],
            [Type.integer(1), badCharData],
          ]),
        );
      });

      it("POSIX error, another function", () => {
        assert.deepStrictEqual(
          formatIoError("get_line", Type.list([device]), enotsup),
          Type.map(),
        );
      });

      // Client-only: OTP always has :erl_posix_msg.
      it("POSIX error, with :erl_posix_msg missing from the bundle", () => {
        delete globalThis.Erlang_Erl_Posix_Msg;

        assert.deepStrictEqual(
          formatIoError("nl", Type.list([device]), enotsup),
          general(Type.bitstring("unknown error: enotsup")),
        );

        assert.deepStrictEqual(
          formatIoError(
            "put_chars",
            Type.list([device, Type.bitstring("a")]),
            enotsup,
          ),
          general(Type.bitstring("unknown error: enotsup")),
        );
      });

      it("another atom, quoted when Erlang quotes it", () => {
        const testCases = [
          ["Foo bar", "unknown error: 'Foo bar'"],
          ["zażółć", "unknown error: 'zażółć'"],
        ];

        for (const [reason, text] of testCases) {
          const cause = Type.tuple([Type.atom("device"), Type.atom(reason)]);

          for (const [name, args] of [
            ...callsWithDevice,
            ...callsWithoutDevice,
          ]) {
            // format and fwrite format the text once more, to tell whether that is what failed.
            const result = withIoLibFormat(
              () => Type.list(),
              () => formatIoError(name, Type.list(args), cause),
            );

            assert.deepStrictEqual(result, general(Type.bitstring(text)));
          }
        }
      });

      // Client-only: OTP's formatter raises, which Elixir turns into the bare "argument error", as it does
      // no fragments.
      it("a reason that isn't an atom, no fragments", () => {
        const reason = Type.tuple([Type.atom("foo"), Type.integer(1)]);
        const cause = Type.tuple([Type.atom("device"), reason]);

        for (const [name, args] of [
          ...callsWithDevice,
          ...callsWithoutDevice,
        ]) {
          assert.deepStrictEqual(
            formatIoError(name, Type.list(args), cause),
            Type.map(),
          );
        }
      });
    });

    it("json decode: a printable byte", () => {
      const result = formatJsonError(invalidByte(97), jsonCause(5));

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.atom("general"),
            Type.bitstring("invalid byte 16#61 'a' at byte position 5"),
          ],
        ]),
      );
    });

    it("json decode: a byte that isn't printable", () => {
      const result = formatJsonError(invalidByte(255), jsonCause(5));

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.atom("general"),
            Type.bitstring("invalid byte 16#FF at byte position 5"),
          ],
        ]),
      );
    });

    it("json decode: the last byte before the printable ones", () => {
      const result = formatJsonError(invalidByte(31), jsonCause(5));

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.atom("general"),
            Type.bitstring("invalid byte 16#1F at byte position 5"),
          ],
        ]),
      );
    });

    it("json decode: the first printable byte", () => {
      const result = formatJsonError(invalidByte(32), jsonCause(5));

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.atom("general"),
            Type.bitstring("invalid byte 16#20 ' ' at byte position 5"),
          ],
        ]),
      );
    });

    it("json decode: the last printable byte", () => {
      const result = formatJsonError(invalidByte(126), jsonCause(5));

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.atom("general"),
            Type.bitstring("invalid byte 16#7E '~' at byte position 5"),
          ],
        ]),
      );
    });

    it("json decode: the first byte after the printable ones", () => {
      const result = formatJsonError(invalidByte(127), jsonCause(5));

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.atom("general"),
            Type.bitstring("invalid byte 16#7F at byte position 5"),
          ],
        ]),
      );
    });

    it("json decode: a byte with one hex digit", () => {
      const result = formatJsonError(invalidByte(10), jsonCause(5));

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.atom("general"),
            Type.bitstring("invalid byte 16#0A at byte position 5"),
          ],
        ]),
      );
    });

    it("json decode: another reason", () => {
      const result = formatJsonError(
        Type.tuple([
          Type.atom("unexpected_sequence"),
          Type.bitstring("\\ud800"),
        ]),
        jsonCause(5),
      );

      assert.deepStrictEqual(result, Type.map());
    });

    it("json decode: a reason that isn't a tuple", () => {
      const result = formatJsonError(Type.atom("unexpected_end"), jsonCause(5));

      assert.deepStrictEqual(result, Type.map());
    });

    it("json decode: no cause", () => {
      const result = formatJsonError(invalidByte(97));

      assert.deepStrictEqual(result, Type.map());
    });

    it("json decode: a cause with no position", () => {
      const result = formatJsonError(invalidByte(97), Type.map());

      assert.deepStrictEqual(result, Type.map());
    });

    it("lists keyfind: bad position", () => {
      const stacktrace = listsStacktrace(
        "keyfind",
        Type.list([
          Type.atom("k"),
          Type.atom("bad"),
          Type.list([Type.tuple([Type.atom("k"), Type.integer(1)])]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not an integer")]]),
      );
    });

    it("lists keyfind: position out of range", () => {
      const stacktrace = listsStacktrace(
        "keyfind",
        Type.list([
          Type.atom("k"),
          Type.integer(0),
          Type.list([Type.tuple([Type.atom("k"), Type.integer(1)])]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("lists keyfind: not a list", () => {
      const stacktrace = listsStacktrace(
        "keyfind",
        Type.list([Type.atom("k"), Type.integer(1), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("lists keyfind: improper list", () => {
      const stacktrace = listsStacktrace(
        "keyfind",
        Type.list([
          Type.atom("k"),
          Type.integer(1),
          Type.improperList([
            Type.tuple([Type.atom("k"), Type.integer(1)]),
            Type.atom("tail"),
          ]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("lists keyfind: bad position and bad list", () => {
      const stacktrace = listsStacktrace(
        "keyfind",
        Type.list([Type.atom("k"), Type.integer(0), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("out of range")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("lists keymember delegates to the keyfind clause", () => {
      const stacktrace = listsStacktrace(
        "keymember",
        Type.list([
          Type.atom("k"),
          Type.atom("bad"),
          Type.list([Type.tuple([Type.atom("k"), Type.integer(1)])]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not an integer")]]),
      );
    });

    it("lists keysearch delegates to the keyfind clause", () => {
      const stacktrace = listsStacktrace(
        "keysearch",
        Type.list([
          Type.atom("k"),
          Type.atom("bad"),
          Type.list([Type.tuple([Type.atom("k"), Type.integer(1)])]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not an integer")]]),
      );
    });

    it("lists member: not a list", () => {
      const stacktrace = listsStacktrace(
        "member",
        Type.list([Type.integer(1), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a list")]]),
      );
    });

    it("lists member: improper list", () => {
      const stacktrace = listsStacktrace(
        "member",
        Type.list([
          Type.integer(5),
          Type.improperList([Type.integer(1), Type.integer(2)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a proper list")]]),
      );
    });

    it("lists reverse: not a list", () => {
      const stacktrace = listsStacktrace(
        "reverse",
        Type.list([Type.atom("bad"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("lists reverse: improper list", () => {
      const stacktrace = listsStacktrace(
        "reverse",
        Type.list([
          Type.improperList([Type.integer(1), Type.integer(2)]),
          Type.list(),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a proper list")]]),
      );
    });

    it("lists seq: non-integer arguments", () => {
      const stacktrace = listsStacktrace(
        "seq",
        Type.list([Type.atom("a"), Type.atom("b"), Type.atom("c")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an integer")],
          [Type.integer(2), Type.bitstring("not an integer")],
          [Type.integer(3), Type.bitstring("not an integer")],
        ]),
      );
    });

    it("lists seq: zero increment", () => {
      const stacktrace = listsStacktrace(
        "seq",
        Type.list([Type.integer(1), Type.integer(10), Type.integer(0)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("not a positive increment")],
        ]),
      );
    });

    it("lists seq: wrong positive increment", () => {
      const stacktrace = listsStacktrace(
        "seq",
        Type.list([Type.integer(10), Type.integer(1), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("not a negative increment")],
        ]),
      );
    });

    it("lists seq: wrong negative increment", () => {
      const stacktrace = listsStacktrace(
        "seq",
        Type.list([Type.integer(1), Type.integer(10), Type.integer(-1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("not a positive increment")],
        ]),
      );
    });

    it("maps filter delegates to the map clause", () => {
      const stacktrace = mapsStacktrace(
        "filter",
        Type.list([Type.atom("x"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a fun that takes two arguments"),
          ],
          [Type.integer(2), Type.bitstring("not a map or an iterator")],
        ]),
      );
    });

    it("maps filtermap delegates to the map clause", () => {
      const stacktrace = mapsStacktrace(
        "filtermap",
        Type.list([Type.atom("x"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a fun that takes two arguments"),
          ],
          [Type.integer(2), Type.bitstring("not a map or an iterator")],
        ]),
      );
    });

    it("maps find: not a map", () => {
      const stacktrace = mapsStacktrace(
        "find",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a map")]]),
      );
    });

    it("maps fold: bad fun and bad collection", () => {
      const stacktrace = mapsStacktrace(
        "fold",
        Type.list([Type.atom("a"), Type.atom("b"), Type.atom("c")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a fun that takes three arguments"),
          ],
          [Type.integer(3), Type.bitstring("not a map or an iterator")],
        ]),
      );
    });

    it("maps fold: valid fun and iterator skip their fragments", () => {
      const fun = clauseFunFixture(3, [], contextFixture());

      const iterator = Type.improperList([
        Type.integer(0),
        Type.map([[Type.atom("a"), Type.integer(1)]]),
      ]);

      const stacktrace = mapsStacktrace(
        "fold",
        Type.list([fun, Type.atom("b"), iterator]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("maps fold: iterator validity is checked recursively", () => {
      const fun = clauseFunFixture(3, [], contextFixture());

      const invalidIterator = Type.tuple([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const stacktrace = mapsStacktrace(
        "fold",
        Type.list([fun, Type.atom("b"), invalidIterator]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("not a map or an iterator")],
        ]),
      );
    });

    it("maps fold: ordered iterator skips its fragment", () => {
      const fun = clauseFunFixture(3, [], contextFixture());

      const iterator = Type.improperList([
        Type.list([Type.atom("b"), Type.atom("a")]),
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]),
      ]);

      const stacktrace = mapsStacktrace(
        "fold",
        Type.list([fun, Type.atom("b"), iterator]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("maps fold: ordered iterator that names a missing key", () => {
      const fun = clauseFunFixture(3, [], contextFixture());

      const iterator = Type.improperList([
        Type.list([Type.atom("a"), Type.atom("c")]),
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]),
      ]);

      const stacktrace = mapsStacktrace(
        "fold",
        Type.list([fun, Type.atom("b"), iterator]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("not a map or an iterator")],
        ]),
      );
    });

    it("maps foreach delegates to the map clause", () => {
      const stacktrace = mapsStacktrace(
        "foreach",
        Type.list([Type.atom("x"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a fun that takes two arguments"),
          ],
          [Type.integer(2), Type.bitstring("not a map or an iterator")],
        ]),
      );
    });

    it("maps from_keys: improper list", () => {
      const stacktrace = mapsStacktrace(
        "from_keys",
        Type.list([
          Type.improperList([Type.integer(1), Type.integer(2)]),
          Type.atom("a"),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a proper list")]]),
      );
    });

    it("maps from_list: not a list", () => {
      const stacktrace = mapsStacktrace(
        "from_list",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("maps get/2: key not present in map", () => {
      const stacktrace = mapsStacktrace(
        "get",
        Type.list([
          Type.atom("a"),
          Type.map([[Type.atom("b"), Type.integer(2)]]),
        ]),
      );

      const result = format_error(Type.atom("badkey"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not present in map")]]),
      );
    });

    it("maps get/2: not a map", () => {
      const stacktrace = mapsStacktrace(
        "get",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a map")]]),
      );
    });

    it("maps get/3: not a map", () => {
      const stacktrace = mapsStacktrace(
        "get",
        Type.list([Type.atom("a"), Type.atom("b"), Type.atom("c")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a map")]]),
      );
    });

    it("maps groups_from_list/2: bad fun and bad list", () => {
      const stacktrace = mapsStacktrace(
        "groups_from_list",
        Type.list([Type.atom("x"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a fun that takes one argument"),
          ],
          [Type.integer(2), Type.bitstring("not a list")],
        ]),
      );
    });

    it("maps groups_from_list/3: bad second fun and improper list", () => {
      const stacktrace = mapsStacktrace(
        "groups_from_list",
        Type.list([
          clauseFunFixture(1, [], contextFixture()),
          clauseFunFixture(2, [], contextFixture()),
          Type.improperList([Type.integer(1), Type.integer(2)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not a fun that takes one argument"),
          ],
          [Type.integer(3), Type.bitstring("not a proper list")],
        ]),
      );
    });

    it("maps groups_from_list/3: bad first fun", () => {
      const stacktrace = mapsStacktrace(
        "groups_from_list",
        Type.list([
          clauseFunFixture(2, [], contextFixture()),
          clauseFunFixture(1, [], contextFixture()),
          Type.list([]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a fun that takes one argument"),
          ],
        ]),
      );
    });

    it("maps intersect: both arguments not maps", () => {
      const stacktrace = mapsStacktrace(
        "intersect",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a map")],
          [Type.integer(2), Type.bitstring("not a map")],
        ]),
      );
    });

    it("maps intersect_with: bad fun and bad maps", () => {
      const stacktrace = mapsStacktrace(
        "intersect_with",
        Type.list([Type.atom("a"), Type.atom("b"), Type.atom("c")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a fun that takes three arguments"),
          ],
          [Type.integer(2), Type.bitstring("not a map")],
          [Type.integer(3), Type.bitstring("not a map")],
        ]),
      );
    });

    it("maps is_key: not a map", () => {
      const stacktrace = mapsStacktrace(
        "is_key",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a map")]]),
      );
    });

    it("maps iterator: not a map", () => {
      const stacktrace = mapsStacktrace(
        "iterator",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a map")]]),
      );
    });

    it("maps iterator/2: bad map and order", () => {
      const stacktrace = mapsStacktrace(
        "iterator",
        Type.list([Type.integer(1), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a map")],
          [
            Type.integer(2),
            Type.bitstring(
              "not 'undefined', 'ordered', 'reversed', or a fun that takes two arguments",
            ),
          ],
        ]),
      );
    });

    it("maps iterator/2: undefined order is valid", () => {
      const stacktrace = mapsStacktrace(
        "iterator",
        Type.list([Type.integer(1), Type.atom("undefined")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a map")]]),
      );
    });

    it("maps iterator/2: ordered order is valid", () => {
      const stacktrace = mapsStacktrace(
        "iterator",
        Type.list([Type.integer(1), Type.atom("ordered")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a map")]]),
      );
    });

    it("maps iterator/2: fun order is valid", () => {
      const stacktrace = mapsStacktrace(
        "iterator",
        Type.list([Type.integer(1), clauseFunFixture(2, [], contextFixture())]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a map")]]),
      );
    });

    it("maps iterator/2: fun order with a wrong arity", () => {
      const stacktrace = mapsStacktrace(
        "iterator",
        Type.list([Type.integer(1), clauseFunFixture(1, [], contextFixture())]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a map")],
          [
            Type.integer(2),
            Type.bitstring(
              "not 'undefined', 'ordered', 'reversed', or a fun that takes two arguments",
            ),
          ],
        ]),
      );
    });

    it("maps iterator/2: reversed order gets a fragment", () => {
      const stacktrace = mapsStacktrace(
        "iterator",
        Type.list([Type.integer(1), Type.atom("reversed")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a map")],
          [
            Type.integer(2),
            Type.bitstring(
              "not 'undefined', 'ordered', 'reversed', or a fun that takes two arguments",
            ),
          ],
        ]),
      );
    });

    it("maps keys: not a map", () => {
      const stacktrace = mapsStacktrace("keys", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a map")]]),
      );
    });

    it("maps map: bad fun and bad collection", () => {
      const stacktrace = mapsStacktrace(
        "map",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a fun that takes two arguments"),
          ],
          [Type.integer(2), Type.bitstring("not a map or an iterator")],
        ]),
      );
    });

    it("maps merge: both arguments not maps", () => {
      const stacktrace = mapsStacktrace(
        "merge",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a map")],
          [Type.integer(2), Type.bitstring("not a map")],
        ]),
      );
    });

    it("maps merge_with: bad fun and bad maps", () => {
      const stacktrace = mapsStacktrace(
        "merge_with",
        Type.list([Type.atom("a"), Type.atom("b"), Type.atom("c")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a fun that takes three arguments"),
          ],
          [Type.integer(2), Type.bitstring("not a map")],
          [Type.integer(3), Type.bitstring("not a map")],
        ]),
      );
    });

    it("maps next: bad iterator", () => {
      const stacktrace = mapsStacktrace("next", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a valid iterator")]]),
      );
    });

    it("maps put: not a map", () => {
      const stacktrace = mapsStacktrace(
        "put",
        Type.list([Type.atom("a"), Type.atom("b"), Type.atom("c")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a map")]]),
      );
    });

    it("maps remove: not a map", () => {
      const stacktrace = mapsStacktrace(
        "remove",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a map")]]),
      );
    });

    it("maps size: not a map", () => {
      const stacktrace = mapsStacktrace("size", Type.list([Type.atom("x")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a map")]]),
      );
    });

    it("maps take: not a map", () => {
      const stacktrace = mapsStacktrace(
        "take",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a map")]]),
      );
    });

    it("maps to_list: not a map or iterator", () => {
      const stacktrace = mapsStacktrace("to_list", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a map or an iterator")],
        ]),
      );
    });

    it("maps update: key not present in map", () => {
      const stacktrace = mapsStacktrace(
        "update",
        Type.list([
          Type.atom("a"),
          Type.integer(1),
          Type.map([[Type.atom("b"), Type.integer(2)]]),
        ]),
      );

      const result = format_error(Type.atom("badkey"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not present in map")]]),
      );
    });

    it("maps update: not a map", () => {
      const stacktrace = mapsStacktrace(
        "update",
        Type.list([Type.atom("a"), Type.integer(1), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a map")]]),
      );
    });

    it("maps update_with/3: bad fun and bad map", () => {
      const stacktrace = mapsStacktrace(
        "update_with",
        Type.list([Type.atom("k"), Type.atom("x"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not a fun that takes one argument"),
          ],
          [Type.integer(3), Type.bitstring("not a map")],
        ]),
      );
    });

    it("maps update_with/4: bad fun and bad map", () => {
      const stacktrace = mapsStacktrace(
        "update_with",
        Type.list([
          Type.atom("k"),
          Type.atom("x"),
          Type.integer(0),
          Type.integer(1),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not a fun that takes one argument"),
          ],
          [Type.integer(4), Type.bitstring("not a map")],
        ]),
      );
    });

    it("maps values: not a map", () => {
      const stacktrace = mapsStacktrace("values", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a map")]]),
      );
    });

    it("maps with: bad list and bad map", () => {
      const stacktrace = mapsStacktrace(
        "with",
        Type.list([Type.atom("x"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list")],
          [Type.integer(2), Type.bitstring("not a map")],
        ]),
      );
    });

    it("maps without: bad list and bad map", () => {
      const stacktrace = mapsStacktrace(
        "without",
        Type.list([Type.atom("x"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list")],
          [Type.integer(2), Type.bitstring("not a map")],
        ]),
      );
    });

    it("math ceil: not a number", () => {
      const stacktrace = mathStacktrace("ceil", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a number")]]),
      );
    });

    it("math fmod: zero divisor is outside the domain", () => {
      for (const divisor of [
        Type.integer(0),
        Type.float(0.0),
        Type.float(-0.0),
      ]) {
        const stacktrace = mathStacktrace(
          "fmod",
          Type.list([Type.integer(5), divisor]),
        );

        const result = format_error(Type.atom("badarg"), stacktrace);

        assert.deepStrictEqual(
          result,
          Type.map([
            [
              Type.integer(2),
              Type.bitstring("is outside the domain for this function"),
            ],
          ]),
        );
      }
    });

    it("math fmod: nonzero divisor gives no fragments", () => {
      const stacktrace = mathStacktrace(
        "fmod",
        Type.list([Type.integer(5), Type.float(2.0)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("math fmod: first argument not a number", () => {
      const stacktrace = mathStacktrace(
        "fmod",
        Type.list([Type.atom("a"), Type.integer(0)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a number")]]),
      );
    });

    it("math fmod: second argument not a number", () => {
      const stacktrace = mathStacktrace(
        "fmod",
        Type.list([Type.integer(5), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a number")]]),
      );
    });

    it("math log: domain error", () => {
      const stacktrace = mathStacktrace("log", Type.list([Type.integer(0)]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("is outside the domain for this function"),
          ],
        ]),
      );
    });

    it("math log: not a number", () => {
      const stacktrace = mathStacktrace("log", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a number")]]),
      );
    });

    it("math pow: both arguments not numbers", () => {
      const stacktrace = mathStacktrace(
        "pow",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a number")],
          [Type.integer(2), Type.bitstring("not a number")],
        ]),
      );
    });

    it("math pow: valid number skips its fragment", () => {
      const stacktrace = mathStacktrace(
        "pow",
        Type.list([Type.integer(7), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a number")]]),
      );
    });

    it("math unknown functions fall to the argument-count clauses", () => {
      const stacktrace = mathStacktrace("unknown", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a number")]]),
      );
    });

    it("math non-atom function falls to the argument-count clauses", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("math"),
          Type.integer(1),
          Type.list([Type.atom("a")]),
          errorInfo,
        ]),
      ]);

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a number")]]),
      );
    });

    it("re compile/1: not an iodata term", () => {
      const stacktrace = reStacktrace("compile", Type.list([Type.atom("abc")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("re compile/2: parse-error pattern", () => {
      const stacktrace = reStacktrace(
        "compile",
        Type.list([Type.bitstring("a("), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "could not parse regular expression\nmissing closing parenthesis on character 2",
            ),
          ],
        ]),
      );
    });

    it("re compile/2: valid pattern with badopt cause", () => {
      const stacktrace = reStacktrace(
        "compile",
        Type.list([Type.bitstring("abc"), Type.list([Type.atom("bad")])]),
        badoptErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid options")]]),
      );
    });

    it("re compile/2: parse-error pattern with badopt cause", () => {
      const stacktrace = reStacktrace(
        "compile",
        Type.list([Type.bitstring("a("), Type.list([Type.atom("bad")])]),
        badoptErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "could not parse regular expression\nmissing closing parenthesis on character 2",
            ),
          ],
          [Type.integer(2), Type.bitstring("invalid options")],
        ]),
      );
    });

    // Client-only: the server always has the regex compiler. Raising here would hide the error the
    // message is for.
    it("re compile/2: says nothing of the pattern with no regex compiler loaded", () => {
      const originalCompiler = ERTS.regexCompiler;
      ERTS.regexCompiler = null;

      try {
        const stacktrace = reStacktrace(
          "compile",
          Type.list([Type.bitstring("a("), Type.list([Type.atom("bad")])]),
          badoptErrorInfo,
        );

        assert.deepStrictEqual(
          format_error(Type.atom("badarg"), stacktrace),
          Type.map([[Type.integer(2), Type.bitstring("invalid options")]]),
        );
      } finally {
        ERTS.regexCompiler = originalCompiler;
      }
    });

    // Client-only: the server always has the regex engine. On a page the compiler's script can come
    // before the engine's, which the compiler needs.
    it("re compile/2: says nothing of the pattern with no regex engine loaded", () => {
      const originalEngine = ERTS.regex;
      ERTS.regex = null;

      try {
        const stacktrace = reStacktrace(
          "compile",
          Type.list([Type.bitstring("a("), Type.list([Type.atom("bad")])]),
          badoptErrorInfo,
        );

        assert.deepStrictEqual(
          format_error(Type.atom("badarg"), stacktrace),
          Type.map([[Type.integer(2), Type.bitstring("invalid options")]]),
        );
      } finally {
        ERTS.regex = originalEngine;
      }
    });

    // Client-only: the server always has the Unicode data. On a page the compiler's script can come
    // before the one with the data.
    it("re compile/2: says nothing of the pattern with no regex Unicode data loaded", () => {
      const originalData = ERTS.regexUnicode;
      ERTS.regexUnicode = null;

      try {
        const stacktrace = reStacktrace(
          "compile",
          Type.list([
            Type.bitstring("\\p{L}+1"),
            Type.list([Type.atom("bad")]),
          ]),
          badoptErrorInfo,
        );

        assert.deepStrictEqual(
          format_error(Type.atom("badarg"), stacktrace),
          Type.map([[Type.integer(2), Type.bitstring("invalid options")]]),
        );
      } finally {
        ERTS.regexUnicode = originalData;
      }
    });

    // Client-only: the server builds a pattern when it compiles it.
    describe("with a compiled pattern that can't be built", () => {
      const ref = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [301, 2, 3],
      );

      const rePattern = Type.tuple([
        Type.atom("re_pattern"),
        Type.integer(0),
        Type.integer(0),
        Type.integer(0),
        ref,
      ]);

      beforeEach(() => {
        ERTS.regexPatternRegistry.putUnbuilt(ref, () => {
          throw new Error("built");
        });
      });

      it("re inspect/2: names only the item", () => {
        const stacktrace = reStacktrace(
          "inspect",
          Type.list([rePattern, Type.atom("bad")]),
        );

        assert.deepStrictEqual(
          format_error(Type.atom("badarg"), stacktrace),
          Type.map([[Type.integer(2), Type.bitstring("not a valid item")]]),
        );
      });

      it("re replace/3: names only the subject", () => {
        const stacktrace = reStacktrace(
          "replace",
          Type.list([Type.atom("abc"), rePattern, Type.bitstring("x")]),
        );

        assert.deepStrictEqual(
          format_error(Type.atom("badarg"), stacktrace),
          Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
        );
      });
    });

    it("re compile/2: non-iodata pattern with badopt cause", () => {
      const stacktrace = reStacktrace(
        "compile",
        Type.list([Type.atom("abc"), Type.list([Type.atom("bad")])]),
        badoptErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an iodata term")],
          [Type.integer(2), Type.bitstring("invalid options")],
        ]),
      );
    });

    it("re compile/2: non-atom cause adds no options fragment", () => {
      const stacktrace = reStacktrace(
        "compile",
        Type.list([Type.bitstring("abc"), Type.list([Type.atom("bad")])]),
        nonAtomCauseErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("re import: not an exported regular expression", () => {
      const stacktrace = reStacktrace("import", Type.list([Type.atom("abc")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not an exported regular expression"),
          ],
        ]),
      );
    });

    it("re inspect: not a compiled regular expression", () => {
      const stacktrace = reStacktrace(
        "inspect",
        Type.list([Type.atom("abc"), Type.atom("namelist")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a compiled regular expression"),
          ],
        ]),
      );
    });

    it("re inspect: bad item", () => {
      const compiledPattern = Type.tupleGet(
        Erlang_Re["compile/1"](Type.bitstring("a")),
        1,
      );

      const stacktrace = reStacktrace(
        "inspect",
        Type.list([compiledPattern, Type.atom("bad_item")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a valid item")]]),
      );
    });

    it("re inspect: non-atom item with a non-compiled first argument", () => {
      const stacktrace = reStacktrace(
        "inspect",
        Type.list([Type.atom("abc"), Type.bitstring("namelist")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a compiled regular expression"),
          ],
          [Type.integer(2), Type.bitstring("not a valid item")],
        ]),
      );
    });

    it("re replace/3: bad subject, pattern and replacement", () => {
      const stacktrace = reStacktrace(
        "replace",
        Type.list([Type.atom("abc"), Type.atom("bad"), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an iodata term")],
          [
            Type.integer(2),
            Type.bitstring(
              "neither an iodata term nor a compiled regular expression",
            ),
          ],
          [Type.integer(3), Type.bitstring("not a valid replacement")],
        ]),
      );
    });

    it("re replace/3: arity 2 function replacement", () => {
      const stacktrace = reStacktrace(
        "replace",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("a"),
          clauseFunFixture(2, [], contextFixture()),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("not a valid replacement")],
        ]),
      );
    });

    it("re replace/3: arity 1 function replacement is valid", () => {
      const stacktrace = reStacktrace(
        "replace",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("a"),
          clauseFunFixture(1, [], contextFixture()),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("re replace/3: iolist replacement is valid", () => {
      const stacktrace = reStacktrace(
        "replace",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("a"),
          Type.list([Type.integer(98), Type.bitstring("c")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("re replace/4: valid arguments with badopt cause", () => {
      const stacktrace = reStacktrace(
        "replace",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("a"),
          Type.bitstring("b"),
          Type.list([Type.atom("bad")]),
        ]),
        badoptErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(4), Type.bitstring("invalid options")]]),
      );
    });

    it("re replace/4: bad subject, pattern and replacement with badopt cause", () => {
      const stacktrace = reStacktrace(
        "replace",
        Type.list([
          Type.atom("abc"),
          Type.atom("bad"),
          Type.atom("x"),
          Type.list([Type.atom("y")]),
        ]),
        badoptErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an iodata term")],
          [
            Type.integer(2),
            Type.bitstring(
              "neither an iodata term nor a compiled regular expression",
            ),
          ],
          [Type.integer(3), Type.bitstring("not a valid replacement")],
          [Type.integer(4), Type.bitstring("invalid options")],
        ]),
      );
    });

    it("re replace/4: non-atom cause adds no options fragment", () => {
      const stacktrace = reStacktrace(
        "replace",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("a"),
          Type.bitstring("b"),
          Type.list([Type.atom("bad")]),
        ]),
        nonAtomCauseErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("re replace/4: bad replacement without a cause", () => {
      const stacktrace = reStacktrace(
        "replace",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("a"),
          Type.atom("x"),
          Type.list([Type.atom("global")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("not a valid replacement")],
        ]),
      );
    });

    it("re run/2: bad subject and pattern", () => {
      const stacktrace = reStacktrace(
        "run",
        Type.list([Type.atom("abc"), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an iodata term")],
          [
            Type.integer(2),
            Type.bitstring(
              "neither an iodata term nor a compiled regular expression",
            ),
          ],
        ]),
      );
    });

    it("re run/2: parse-error pattern", () => {
      const stacktrace = reStacktrace(
        "run",
        Type.list([Type.bitstring("abc"), Type.bitstring("a(")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring(
              "could not parse regular expression\nmissing closing parenthesis on character 2",
            ),
          ],
        ]),
      );
    });

    it("re run/2: compiled pattern is valid", () => {
      const compiledPattern = Type.tupleGet(
        Erlang_Re["compile/1"](Type.bitstring("a")),
        1,
      );

      const stacktrace = reStacktrace(
        "run",
        Type.list([Type.bitstring("abc"), compiledPattern]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("re run/2: fake compiled pattern tuple", () => {
      const fakePattern = Type.tuple([
        Type.atom("re_pattern"),
        Type.integer(0),
        Type.integer(0),
        Type.integer(0),
        Type.atom("fake"),
      ]);

      const stacktrace = reStacktrace(
        "run",
        Type.list([Type.bitstring("abc"), fakePattern]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring(
              "neither an iodata term nor a compiled regular expression",
            ),
          ],
        ]),
      );
    });

    it("re run/2: improper iolist subject with binary tail is valid", () => {
      const subject = Type.improperList([
        Type.integer(97),
        Type.bitstring("b"),
      ]);

      const stacktrace = reStacktrace(
        "run",
        Type.list([subject, Type.bitstring("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("re run/2: improper iolist subject with non-binary tail", () => {
      const subject = Type.improperList([Type.integer(97), Type.integer(98)]);

      const stacktrace = reStacktrace(
        "run",
        Type.list([subject, Type.bitstring("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("re run/2: iolist subject with out-of-range integer", () => {
      const subject = Type.list([Type.integer(256)]);

      const stacktrace = reStacktrace(
        "run",
        Type.list([subject, Type.bitstring("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("re run/2: deeply nested iolist subject is valid", () => {
      const subject = deepIolistFixture({
        leaf: Type.list([Type.integer(97)]),
      });

      const stacktrace = reStacktrace(
        "run",
        Type.list([subject, Type.bitstring("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("re run/2: deeply nested iolist subject with out-of-range integer at the bottom", () => {
      const subject = deepIolistFixture({
        leaf: Type.list([Type.integer(256)]),
      });

      const stacktrace = reStacktrace(
        "run",
        Type.list([subject, Type.bitstring("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("re run/2: deeply nested iolist subject with non-binary tail at the bottom", () => {
      const subject = deepIolistFixture({
        leaf: Type.improperList([Type.integer(97), Type.integer(98)]),
      });

      const stacktrace = reStacktrace(
        "run",
        Type.list([subject, Type.bitstring("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("re run/3: valid arguments with badopt cause", () => {
      const stacktrace = reStacktrace(
        "run",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("a"),
          Type.list([Type.atom("bad")]),
        ]),
        badoptErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid options")]]),
      );
    });

    it("re run/3: bad subject and pattern with badopt cause", () => {
      const stacktrace = reStacktrace(
        "run",
        Type.list([
          Type.atom("abc"),
          Type.atom("bad"),
          Type.list([Type.atom("x")]),
        ]),
        badoptErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an iodata term")],
          [
            Type.integer(2),
            Type.bitstring(
              "neither an iodata term nor a compiled regular expression",
            ),
          ],
          [Type.integer(3), Type.bitstring("invalid options")],
        ]),
      );
    });

    it("re run/3: non-atom cause adds no options fragment", () => {
      const stacktrace = reStacktrace(
        "run",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("a"),
          Type.list([Type.atom("bad")]),
        ]),
        nonAtomCauseErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("re run/3: valid arguments produce no fragments", () => {
      const stacktrace = reStacktrace(
        "run",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("a"),
          Type.list([Type.atom("caseless")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("re split/2: bad subject and pattern", () => {
      const stacktrace = reStacktrace(
        "split",
        Type.list([Type.atom("abc"), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an iodata term")],
          [
            Type.integer(2),
            Type.bitstring(
              "neither an iodata term nor a compiled regular expression",
            ),
          ],
        ]),
      );
    });

    it("re split/2: valid arguments produce no fragments", () => {
      const stacktrace = reStacktrace(
        "split",
        Type.list([Type.bitstring("abc"), Type.bitstring("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("re split/3: valid arguments with badopt cause", () => {
      const stacktrace = reStacktrace(
        "split",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("a"),
          Type.list([Type.atom("bad")]),
        ]),
        badoptErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid options")]]),
      );
    });

    it("re split/3: bad subject and pattern with badopt cause", () => {
      const stacktrace = reStacktrace(
        "split",
        Type.list([
          Type.atom("abc"),
          Type.atom("bad"),
          Type.list([Type.atom("x")]),
        ]),
        badoptErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an iodata term")],
          [
            Type.integer(2),
            Type.bitstring(
              "neither an iodata term nor a compiled regular expression",
            ),
          ],
          [Type.integer(3), Type.bitstring("invalid options")],
        ]),
      );
    });

    it("re split/3: non-atom cause adds no options fragment", () => {
      const stacktrace = reStacktrace(
        "split",
        Type.list([
          Type.bitstring("abc"),
          Type.bitstring("a"),
          Type.list([Type.atom("bad")]),
        ]),
        nonAtomCauseErrorInfo,
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("re split/3: bad subject without a cause", () => {
      const stacktrace = reStacktrace(
        "split",
        Type.list([
          Type.atom("abc"),
          Type.bitstring("a"),
          Type.list([Type.atom("trim")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("unicode category: bad character", () => {
      const stacktrace = unicodeStacktrace(
        "category",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a valid character")]]),
      );
    });

    it("unicode characters_to_binary/1: bad chardata", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_binary",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("unicode characters_to_binary/2: bad chardata and encoding", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_binary",
        Type.list([Type.atom("a"), Type.atom("foo")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
          [Type.integer(2), Type.bitstring("not a valid encoding")],
        ]),
      );
    });

    it("unicode characters_to_binary/3: bad chardata with valid encodings", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_binary",
        Type.list([Type.atom("a"), Type.atom("utf8"), Type.atom("utf8")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("unicode characters_to_binary/3: bad encodings", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_binary",
        Type.list([Type.bitstring("abc"), Type.atom("foo"), Type.atom("bar")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not a valid encoding")],
          [Type.integer(3), Type.bitstring("not a valid encoding")],
        ]),
      );
    });

    it("unicode characters_to_binary/3: endianness tuple encodings are valid", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_binary",
        Type.list([
          Type.bitstring("abc"),
          Type.tuple([Type.atom("utf16"), Type.atom("big")]),
          Type.tuple([Type.atom("utf32"), Type.atom("little")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("unicode characters_to_binary/3: latin1 and unicode encodings are valid", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_binary",
        Type.list([
          Type.bitstring("abc"),
          Type.atom("latin1"),
          Type.atom("unicode"),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("unicode characters_to_list delegates to the characters_to_binary clauses", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_list",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("unicode characters_to_nfc_binary: bad chardata", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_nfc_binary",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("unicode characters_to_nfc_list: bad chardata", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_nfc_list",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("unicode characters_to_nfd_binary: bad chardata", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_nfd_binary",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("unicode characters_to_nfd_list: bad chardata", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_nfd_list",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("unicode characters_to_nfkc_binary: bad chardata", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_nfkc_binary",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("unicode characters_to_nfkc_list: bad chardata", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_nfkc_list",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("unicode characters_to_nfkd_binary: bad chardata", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_nfkd_binary",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("unicode characters_to_nfkd_list: bad chardata", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_nfkd_list",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not valid character data (an iodata term)"),
          ],
        ]),
      );
    });

    it("unicode is_id_continue: bad character", () => {
      const stacktrace = unicodeStacktrace(
        "is_id_continue",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a valid character")]]),
      );
    });

    it("unicode is_id_start: bad character", () => {
      const stacktrace = unicodeStacktrace(
        "is_id_start",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a valid character")]]),
      );
    });

    it("unicode is_whitespace: bad character", () => {
      const stacktrace = unicodeStacktrace(
        "is_whitespace",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a valid character")]]),
      );
    });

    it("raises FunctionClauseError when the stacktrace is empty", () => {
      const stacktrace = Type.list();

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_error/2", [
          Type.atom("badarg"),
          stacktrace,
        ]),
      );
    });

    it("raises FunctionClauseError when the top frame is not a 4-tuple", () => {
      const fun = clauseFunFixture(0, [], contextFixture());

      const stacktrace = Type.list([
        Type.tuple([fun, Type.list([Type.integer(1)]), errorInfo]),
      ]);

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_error/2", [
          Type.atom("badarg"),
          stacktrace,
        ]),
      );
    });

    it("raises FunctionClauseError when a binary clause needs args but the frame carries an arity", () => {
      const stacktrace = binaryStacktrace("at", Type.integer(2));

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(
          ":erl_stdlib_errors.format_binary_error/3",
          [Type.atom("at"), Type.integer(2), Type.atom("none")],
        ),
      );
    });

    it("raises FunctionClauseError when the binary function is not an atom", () => {
      const args = Type.list([Type.bitstring("abc"), Type.integer(0)]);

      const stacktrace = Type.list([
        Type.tuple([Type.atom("binary"), Type.integer(1), args, errorInfo]),
      ]);

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(
          ":erl_stdlib_errors.format_binary_error/3",
          [Type.integer(1), args, Type.atom("none")],
        ),
      );
    });

    it("raises FunctionClauseError when bin_to_list delegates a frame that carries an arity", () => {
      const stacktrace = binaryStacktrace("bin_to_list", Type.integer(1));

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(
          ":erl_stdlib_errors.format_binary_error/3",
          [Type.atom("part"), Type.integer(1), Type.atom("none")],
        ),
      );
    });

    it("raises FunctionClauseError when matches delegates a frame that carries an arity", () => {
      const stacktrace = binaryStacktrace("matches", Type.integer(2));

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(
          ":erl_stdlib_errors.format_binary_error/3",
          [Type.atom("match"), Type.integer(2), Type.atom("none")],
        ),
      );
    });

    it("raises FunctionClauseError for an unknown io cause", () => {
      const cause = Type.tuple([Type.atom("io"), Type.atom("abc")]);

      assertBoxedError(
        () => formatIoError("nl", Type.list(), cause),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_io_error/4", [
          Type.atom("nl"),
          Type.list(),
          cause,
          Type.boolean(false),
        ]),
      );
    });

    it("raises FunctionClauseError when an io format has no arguments", () => {
      const args = Type.list();
      const reason = Type.atom("format");
      const cause = Type.tuple([Type.atom("device"), reason]);

      assertBoxedError(
        () => formatIoError("format", args, cause),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.check_io_format/2", [
          args,
          reason,
        ]),
      );
    });

    it("raises FunctionClauseError when an io format frame carries an arity", () => {
      const args = Type.integer(2);
      const reason = Type.atom("format");
      const cause = Type.tuple([Type.atom("device"), reason]);

      assertBoxedError(
        () => formatIoError("format", args, cause),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.check_io_format/2", [
          args,
          reason,
        ]),
      );
    });

    it("raises FunctionClauseError when an io format frame carries improper arguments", () => {
      const args = Type.improperList([
        Type.bitstring("a"),
        Type.bitstring("b"),
      ]);
      const reason = Type.atom("format");
      const cause = Type.tuple([Type.atom("device"), reason]);

      assertBoxedError(
        () => formatIoError("format", args, cause),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.check_io_format/2", [
          args,
          reason,
        ]),
      );
    });

    it("raises FunctionClauseError when an io format has an improper argument list", () => {
      const args = Type.list([
        Type.bitstring("~p~s"),
        Type.improperList([Type.integer(1), Type.integer(2)]),
      ]);
      const cause = Type.tuple([Type.atom("device"), Type.atom("format")]);

      assertBoxedError(
        () => formatIoError("format", args, cause),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.check_io_arguments/3", [
          Type.list([Type.atom("string")]),
          Type.integer(2),
          Type.integer(2),
        ]),
      );
    });

    it("raises FunctionClauseError when an io format has an improper argument list with more elements than the format takes", () => {
      const args = Type.list([
        Type.bitstring("abc"),
        Type.improperList([Type.integer(1), Type.integer(2)]),
      ]);
      const cause = Type.tuple([Type.atom("device"), Type.atom("format")]);

      assertBoxedError(
        () => formatIoError("format", args, cause),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.check_io_arguments/3", [
          Type.list([]),
          Type.improperList([Type.integer(1), Type.integer(2)]),
          Type.integer(1),
        ]),
      );
    });

    it("raises CaseClauseError for an unknown ets cause", () => {
      const stacktrace = etsStacktrace(
        "lookup",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
        "abc",
      );

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "CaseClauseError",
        buildCaseClauseErrorMsg(Type.atom("abc")),
      );
    });

    it("raises the raw case_clause reason for an unknown ets cause", () => {
      const stacktrace = etsStacktrace(
        "lookup",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
        "abc",
      );

      assertRaisedReason(
        () => format_error(Type.atom("badarg"), stacktrace),
        Type.tuple([Type.atom("case_clause"), Type.atom("abc")]),
      );
    });

    it("raises CaseClauseError for an ets cause that is not an atom", () => {
      const stacktrace = etsStacktrace(
        "lookup",
        Type.list([Type.atom("my_table"), Type.atom("a")]),
        Type.tuple([Type.atom("id")]),
      );

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "CaseClauseError",
        buildCaseClauseErrorMsg(Type.tuple([Type.atom("id")])),
      );
    });

    it("raises CaseClauseError for the already_exists ets cause when the frame carries an arity", () => {
      const stacktrace = etsStacktrace(
        "new",
        Type.integer(2),
        "already_exists",
      );

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "CaseClauseError",
        buildCaseClauseErrorMsg(Type.atom("already_exists")),
      );
    });

    it("raises FunctionClauseError when the ets delete_object frame has no second argument", () => {
      const table = Type.atom("my_table");

      for (const args of [
        Type.integer(2),
        Type.list([table]),
        Type.improperList([table, Type.atom("a")]),
      ]) {
        assertBoxedError(
          () =>
            format_error(
              Type.atom("badarg"),
              etsStacktrace("delete_object", args, "id"),
            ),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_object/2", [
            args,
            Type.atom("id"),
          ]),
        );
      }
    });

    it("raises FunctionClauseError when the ets insert frame carries an arity", () => {
      const args = Type.integer(2);

      assertBoxedError(
        () => format_error(Type.atom("badarg"), etsStacktrace("insert", args)),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_objects/2", [
          args,
          Type.atom("none"),
        ]),
      );
    });

    it("raises FunctionClauseError when the ets insert frame has too few arguments", () => {
      const args = Type.list([Type.atom("my_table")]);

      assertBoxedError(
        () =>
          format_error(
            Type.atom("badarg"),
            etsStacktrace("insert", args, "id"),
          ),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_objects/2", [
          args,
          Type.atom("id"),
        ]),
      );
    });

    it("raises FunctionClauseError when the ets insert frame has too few arguments before an improper tail", () => {
      const args = Type.improperList([Type.atom("my_table"), Type.atom("a")]);

      assertBoxedError(
        () =>
          format_error(
            Type.atom("badarg"),
            etsStacktrace("insert", args, "id"),
          ),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_objects/2", [
          args,
          Type.atom("id"),
        ]),
      );
    });

    it("raises FunctionClauseError when the ets insert_new frame carries an arity", () => {
      const args = Type.integer(2);

      assertBoxedError(
        () =>
          format_error(Type.atom("badarg"), etsStacktrace("insert_new", args)),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_objects/2", [
          args,
          Type.atom("none"),
        ]),
      );
    });

    it("raises FunctionClauseError when the ets update_counter operation or update_element spec is an improper list of valid ones", () => {
      const c = Type.atom("c");
      const pair = Type.tuple([Type.integer(2), Type.integer(1)]);
      const improper = Type.improperList([pair, Type.integer(0)]);

      for (const [fun, cause, rest] of [
        ["update_counter", "badkey", []],
        ["update_counter", "id", []],
        ["update_counter", "none", [Type.tuple([c])]],
        ["update_counter", "none", [c]],
        ["update_element", "id", []],
        ["update_element", "id", [Type.tuple([c])]],
        ["update_element", "id", [c]],
      ]) {
        const args = Type.list([
          Type.atom("my_table"),
          Type.atom("a"),
          improper,
          ...rest,
        ]);

        assertBoxedError(
          () =>
            format_error(Type.atom("badarg"), etsStacktrace(fun, args, cause)),
          "FunctionClauseError",
          /^no function clause matching in :lists\.all_1\/2/,
        );
      }
    });

    it("raises FunctionClauseError for an unknown lists function", () => {
      const fun = Type.atom("zip");
      const args = Type.list([Type.list(), Type.list()]);

      assertBoxedError(
        () => format_error(Type.atom("badarg"), listsStacktrace("zip", args)),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_lists_error/2", [
          fun,
          args,
        ]),
      );
    });

    it("raises FunctionClauseError when a lists clause needs args but the frame carries an arity", () => {
      const fun = Type.atom("keyfind");
      const arity = Type.integer(3);

      assertBoxedError(
        () =>
          format_error(Type.atom("badarg"), listsStacktrace("keyfind", arity)),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_lists_error/2", [
          fun,
          arity,
        ]),
      );
    });

    it("raises FunctionClauseError when a maps clause needs args but the frame carries an arity", () => {
      const stacktrace = mapsStacktrace("get", Type.integer(2));

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_maps_error/2", [
          Type.atom("get"),
          Type.integer(2),
        ]),
      );
    });

    it("raises FunctionClauseError when filter delegates a frame that carries an arity", () => {
      const stacktrace = mapsStacktrace("filter", Type.integer(2));

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_maps_error/2", [
          Type.atom("map"),
          Type.integer(2),
        ]),
      );
    });

    it("raises FunctionClauseError when a maps groups_from_list frame carries an arity", () => {
      const stacktrace = mapsStacktrace("groups_from_list", Type.integer(2));

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_maps_error/2", [
          Type.atom("groups_from_list"),
          Type.integer(2),
        ]),
      );
    });

    it("raises FunctionClauseError when a maps iterator frame carries an arity", () => {
      const stacktrace = mapsStacktrace("iterator", Type.integer(2));

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_maps_error/2", [
          Type.atom("iterator"),
          Type.integer(2),
        ]),
      );
    });

    it("raises FunctionClauseError when a maps update_with frame carries an arity", () => {
      const stacktrace = mapsStacktrace("update_with", Type.integer(3));

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_maps_error/2", [
          Type.atom("update_with"),
          Type.integer(3),
        ]),
      );
    });

    it("raises FunctionClauseError for a maps function named like an object member", () => {
      const args = Type.list([Type.atom("a")]);
      const stacktrace = mapsStacktrace("constructor", args);

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_maps_error/2", [
          Type.atom("constructor"),
          args,
        ]),
      );
    });

    it("raises FunctionClauseError when a math clause needs args but the frame carries an arity", () => {
      const stacktrace = mathStacktrace("ceil", Type.integer(1));

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_math_error/2", [
          Type.atom("ceil"),
          Type.integer(1),
        ]),
      );
    });

    it("raises FunctionClauseError when a math domain-error clause needs args but the frame carries an arity", () => {
      const stacktrace = mathStacktrace("log", Type.integer(1));

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.maybe_domain_error/1", [
          Type.integer(1),
        ]),
      );
    });

    it("raises FunctionClauseError for an unknown re function", () => {
      const fun = Type.atom("version");
      const args = Type.list();

      assertBoxedError(
        () => format_error(Type.atom("badarg"), reStacktrace("version", args)),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_re_error/3", [
          fun,
          args,
          Type.atom("none"),
        ]),
      );
    });

    it("raises FunctionClauseError when a re clause needs args but the frame carries an arity", () => {
      const stacktrace = reStacktrace("run", Type.integer(2));

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_stdlib_errors.format_re_error/3", [
          Type.atom("run"),
          Type.integer(2),
          Type.atom("none"),
        ]),
      );
    });

    it("raises FunctionClauseError when a unicode clause needs args but the frame carries an arity", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_nfc_binary",
        Type.integer(1),
      );

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(
          ":erl_stdlib_errors.format_unicode_error/2",
          [Type.atom("characters_to_nfc_binary"), Type.integer(1)],
        ),
      );
    });

    it("raises FunctionClauseError when characters_to_list delegates a frame that carries an arity", () => {
      const stacktrace = unicodeStacktrace(
        "characters_to_list",
        Type.integer(1),
      );

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(
          ":erl_stdlib_errors.format_unicode_error/2",
          [Type.atom("characters_to_binary"), Type.integer(1)],
        ),
      );
    });

    it("error frame carries args", () => {
      const stacktrace = Type.list();

      let caught;

      try {
        format_error(Type.atom("badarg"), stacktrace);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erl_stdlib_errors",
          function: "format_error",
          arityOrArgs: Type.list([Type.atom("badarg"), stacktrace]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });
  });
});
