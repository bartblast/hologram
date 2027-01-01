"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  clauseFunFixture,
  contextFixture,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Erl_Erts_Errors from "../../../assets/js/erlang/erl_erts_errors.mjs";
import Erlang_Erts_Internal from "../../../assets/js/erlang/erts_internal.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const errorInfo = buildErrorInfo();

const localPid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
  0,
  1,
  ERTS.nodeTable.clientCreation,
]);
const localPort = Type.port(ERTS.nodeTable.CLIENT_NODE, [
  99999,
  ERTS.nodeTable.clientCreation,
]);
const remotePid = Type.pid("a@host", [5, 0, 7]);
const remotePort = Type.port("a@host", [5, 7]);

function atomicsArray(size, opts) {
  return Erlang_Erts_Internal["atomics_new/2"](
    Type.integer(size),
    Type.integer(opts),
  );
}

function atomicsStacktrace(functionName, argsOrArity, cause = null) {
  return Type.list([
    Type.tuple([
      Type.atom("atomics"),
      Type.atom(functionName),
      argsOrArity,
      buildErrorInfo(cause),
    ]),
  ]);
}

function buildErrorInfo(cause = null) {
  const data = [[Type.atom("module"), Type.atom("erl_erts_errors")]];

  if (cause !== null) {
    data.push([Type.atom("cause"), Type.atom(cause)]);
  }

  return Type.keywordList([[Type.atom("error_info"), Type.map(data)]]);
}

function countersArray(size, tag) {
  const ref =
    tag === "atomics"
      ? atomicsArray(size, 1)
      : Erlang_Erts_Internal["counters_new/1"](Type.integer(size));

  return Type.tuple([Type.atom(tag), ref]);
}

function countersStacktrace(functionName, argsOrArity, cause = null) {
  return Type.list([
    Type.tuple([
      Type.atom("counters"),
      Type.atom(functionName),
      argsOrArity,
      buildErrorInfo(cause),
    ]),
  ]);
}

function erlangStacktrace(functionName, argsOrArity, cause = null) {
  return Type.list([
    Type.tuple([
      Type.atom("erlang"),
      Type.atom(functionName),
      argsOrArity,
      buildErrorInfo(cause),
    ]),
  ]);
}

function persistentTermStacktrace(functionName, args) {
  return Type.list([
    Type.tuple([
      Type.atom("persistent_term"),
      Type.atom(functionName),
      args,
      errorInfo,
    ]),
  ]);
}

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/erl_erts_errors_test.exs
// Always update both together.

describe("Erlang_Erl_Erts_Errors", () => {
  describe("format_bs_fail/2", () => {
    const format_bs_fail = Erlang_Erl_Erts_Errors["format_bs_fail/2"];

    const bsStacktrace = (errorInfoMap) =>
      Type.list([
        Type.tuple([
          Type.atom("m"),
          Type.atom("f"),
          Type.integer(1),
          Type.keywordList([[Type.atom("error_info"), errorInfoMap]]),
        ]),
      ]);

    const causeErrorInfo = (cause) => Type.map([[Type.atom("cause"), cause]]);

    const expectedResult = (general) =>
      Type.map([
        [Type.atom("general"), Type.bitstring(general)],
        [Type.atom("reason"), Type.bitstring("construction of binary failed")],
      ]);

    const inspectPrettyPrinter = () =>
      clauseFunFixture(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("value")],
            guards: [],
            body: (context) =>
              // eslint-disable-next-line hologram/no-term-field-access -- not a term
              Type.bitstring(Interpreter.inspect(context.vars.value)),
          },
        ],
        contextFixture(),
      );

    it("returns an empty map when the error_info carries no cause", () => {
      const stacktrace = bsStacktrace(
        Type.map([[Type.atom("module"), Type.atom("erl_erts_errors")]]),
      );

      const result = format_bs_fail(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("returns an empty map when the frame carries no error_info", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("m"),
          Type.atom("f"),
          Type.integer(1),
          Type.list(),
        ]),
      ]);

      const result = format_bs_fail(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("formats an integer type mismatch", () => {
      const cause = Type.tuple([
        Type.integer(1),
        Type.atom("integer"),
        Type.atom("type"),
        Type.float(1.5),
      ]);

      const result = format_bs_fail(
        Type.atom("badarg"),
        bsStacktrace(causeErrorInfo(cause)),
      );

      assert.deepStrictEqual(
        result,
        expectedResult(
          "segment 1 of type 'integer': expected an integer but got: 1.5",
        ),
      );
    });

    it("formats a binary type mismatch", () => {
      const cause = Type.tuple([
        Type.integer(1),
        Type.atom("binary"),
        Type.atom("type"),
        Type.integer(5),
      ]);

      const result = format_bs_fail(
        Type.atom("badarg"),
        bsStacktrace(causeErrorInfo(cause)),
      );

      assert.deepStrictEqual(
        result,
        expectedResult(
          "segment 1 of type 'binary': expected a binary but got: 5",
        ),
      );
    });

    it("formats a utf type mismatch", () => {
      const cause = Type.tuple([
        Type.integer(2),
        Type.atom("utf8"),
        Type.atom("type"),
        Type.integer(5),
      ]);

      const result = format_bs_fail(
        Type.atom("badarg"),
        bsStacktrace(causeErrorInfo(cause)),
      );

      assert.deepStrictEqual(
        result,
        expectedResult(
          "segment 2 of type 'utf8': expected a non-negative integer encodable as utf8 but got: 5",
        ),
      );
    });

    it("formats an invalid float size", () => {
      const cause = Type.tuple([
        Type.integer(1),
        Type.atom("float"),
        Type.atom("invalid"),
        Type.integer(8),
      ]);

      const result = format_bs_fail(
        Type.atom("badarg"),
        bsStacktrace(causeErrorInfo(cause)),
      );

      assert.deepStrictEqual(
        result,
        expectedResult(
          "segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 8",
        ),
      );
    });

    it("formats a short value", () => {
      const cause = Type.tuple([
        Type.integer(1),
        Type.atom("integer"),
        Type.atom("short"),
        Type.integer(5),
      ]);

      const result = format_bs_fail(
        Type.atom("badarg"),
        bsStacktrace(causeErrorInfo(cause)),
      );

      assert.deepStrictEqual(
        result,
        expectedResult(
          "segment 1 of type 'integer': the value 5 is shorter than the size of the segment",
        ),
      );
    });

    it("formats an invalid size", () => {
      const cause = Type.tuple([
        Type.integer(1),
        Type.atom("integer"),
        Type.atom("size"),
        Type.integer(-1),
      ]);

      const result = format_bs_fail(
        Type.atom("badarg"),
        bsStacktrace(causeErrorInfo(cause)),
      );

      assert.deepStrictEqual(
        result,
        expectedResult(
          "segment 1 of type 'integer': expected a non-negative integer as size but got: -1",
        ),
      );
    });

    it("honors the override_segment_position", () => {
      const cause = Type.tuple([
        Type.integer(1),
        Type.atom("integer"),
        Type.atom("type"),
        Type.integer(5),
      ]);

      const errorInfoMap = Type.map([
        [Type.atom("cause"), cause],
        [Type.atom("override_segment_position"), Type.integer(3)],
      ]);

      const result = format_bs_fail(
        Type.atom("badarg"),
        bsStacktrace(errorInfoMap),
      );

      assert.deepStrictEqual(
        result,
        expectedResult(
          "segment 3 of type 'integer': expected an integer but got: 5",
        ),
      );
    });

    it("applies the error_info pretty printer", () => {
      const cause = Type.tuple([
        Type.integer(1),
        Type.atom("binary"),
        Type.atom("unit"),
        Type.bitstring([0, 0, 1]),
      ]);

      const errorInfoMap = Type.map([
        [Type.atom("cause"), cause],
        [Type.atom("pretty_printer"), inspectPrettyPrinter()],
      ]);

      const result = format_bs_fail(
        Type.atom("badarg"),
        bsStacktrace(errorInfoMap),
      );

      assert.deepStrictEqual(
        result,
        expectedResult(
          "segment 1 of type 'binary': the size of the value <<1::size(3)>> is not a multiple of the unit for the segment",
        ),
      );
    });

    it("formats a float outside the expressible range with the pretty printer", () => {
      const cause = Type.tuple([
        Type.integer(1),
        Type.atom("float"),
        Type.atom("no_float"),
        Type.atom("abc"),
      ]);

      const errorInfoMap = Type.map([
        [Type.atom("cause"), cause],
        [Type.atom("pretty_printer"), inspectPrettyPrinter()],
      ]);

      const result = format_bs_fail(
        Type.atom("badarg"),
        bsStacktrace(errorInfoMap),
      );

      assert.deepStrictEqual(
        result,
        expectedResult(
          "segment 1 of type 'float': the value :abc is outside the range expressible as a float",
        ),
      );
    });

    it("formats a too large size for a system_limit reason", () => {
      const cause = Type.tuple([
        Type.integer(1),
        Type.atom("integer"),
        Type.atom("size"),
        Type.integer(99),
      ]);

      const result = format_bs_fail(
        Type.atom("system_limit"),
        bsStacktrace(causeErrorInfo(cause)),
      );

      assert.deepStrictEqual(
        result,
        expectedResult("segment 1 of type 'integer': the size 99 is too large"),
      );
    });

    it("formats a too large binary for a system_limit reason", () => {
      const cause = Type.tuple([
        Type.integer(1),
        Type.atom("binary"),
        Type.atom("binary"),
        Type.atom("size"),
      ]);

      const result = format_bs_fail(
        Type.atom("system_limit"),
        bsStacktrace(causeErrorInfo(cause)),
      );

      assert.deepStrictEqual(
        result,
        expectedResult(
          "segment 1 of type 'binary': the size of the binary/bitstring is too large (exceeding 2147483647 bits)",
        ),
      );
    });

    it("raises FunctionClauseError when the stacktrace is empty", () => {
      const stacktrace = Type.list();

      assertBoxedError(
        () => format_bs_fail(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_erts_errors.format_bs_fail/2", [
          Type.atom("badarg"),
          stacktrace,
        ]),
      );
    });
  });

  describe("format_error/2", () => {
    const format_error = Erlang_Erl_Erts_Errors["format_error/2"];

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

    it("returns an empty map for a system_limit reason", () => {
      const stacktrace = erlangStacktrace(
        "length",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("system_limit"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("returns an empty map for a function without a formatter clause", () => {
      const stacktrace = erlangStacktrace(
        "++",
        Type.list([Type.atom("x"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("returns an empty map when the module is not an atom", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.tuple([Type.atom("erlang")]),
          Type.atom("atom_to_list"),
          Type.list([Type.integer(1)]),
          errorInfo,
        ]),
      ]);

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("returns an empty map when the function is not an atom", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("erlang"),
          Type.integer(1),
          Type.list([Type.integer(1)]),
          errorInfo,
        ]),
      ]);

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang adler32/1: not an iodata term", () => {
      const stacktrace = erlangStacktrace(
        "adler32",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("erlang adler32/2: sum not an integer", () => {
      const stacktrace = erlangStacktrace(
        "adler32",
        Type.list([Type.atom("a"), Type.bitstring("data")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang adler32/2: sum out of range and data not iodata", () => {
      const stacktrace = erlangStacktrace(
        "adler32",
        Type.list([Type.integer(4294967296), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("out of range")],
          [Type.integer(2), Type.bitstring("not an iodata term")],
        ]),
      );
    });

    it("erlang adler32/2: valid args", () => {
      const stacktrace = erlangStacktrace(
        "adler32",
        Type.list([Type.integer(4294967295), Type.bitstring("data")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang adler32_combine: args not integers", () => {
      const stacktrace = erlangStacktrace(
        "adler32_combine",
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

    it("erlang adler32_combine: args out of range", () => {
      const stacktrace = erlangStacktrace(
        "adler32_combine",
        Type.list([
          Type.integer(-1),
          Type.integer(4294967296),
          Type.integer(-1),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("out of range")],
          [Type.integer(2), Type.bitstring("out of range")],
          [Type.integer(3), Type.bitstring("out of range")],
        ]),
      );
    });

    it("erlang adler32_combine: size over 32 bits", () => {
      const stacktrace = erlangStacktrace(
        "adler32_combine",
        Type.list([Type.integer(1), Type.integer(1), Type.integer(4294967296)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang atom_to_binary/1: not an atom", () => {
      const stacktrace = erlangStacktrace(
        "atom_to_binary",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang atom_to_binary/2: not an atom", () => {
      const stacktrace = erlangStacktrace(
        "atom_to_binary",
        Type.list([Type.integer(1), Type.atom("utf8")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang atom_to_binary/2: latin1-inexpressible atom", () => {
      const stacktrace = erlangStacktrace(
        "atom_to_binary",
        Type.list([Type.atom("hologram"), Type.atom("latin1")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("contains a character not expressible in latin1"),
          ],
        ]),
      );
    });

    it("erlang atom_to_binary/2: invalid encoding", () => {
      const stacktrace = erlangStacktrace(
        "atom_to_binary",
        Type.list([Type.atom("a"), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("is an invalid encoding option")],
        ]),
      );
    });

    it("erlang atom_to_list: not an atom", () => {
      const stacktrace = erlangStacktrace(
        "atom_to_list",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang binary_to_atom/1: not a binary", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_atom",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang binary_to_atom/1: invalid UTF-8", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_atom",
        Type.list([Bitstring.fromBytes([255])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid UTF8 encoding")]]),
      );
    });

    it("erlang binary_to_atom/2: invalid encoding", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_atom",
        Type.list([Type.bitstring("a"), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not one of the atoms: latin1, utf8, or unicode"),
          ],
        ]),
      );
    });

    it("erlang binary_to_atom/2: latin1 with a non-binary", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_atom",
        Type.list([Type.integer(1), Type.atom("latin1")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang binary_to_existing_atom/1: valid binary", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_existing_atom",
        Type.list([Type.bitstring("nonexistent")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an already existing atom")],
        ]),
      );
    });

    it("erlang binary_to_float: not a binary", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_float",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang binary_to_float: bad content", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_float",
        Type.list([Type.bitstring("abc")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.list([
              Type.bitstring("not a textual representation of "),
              Type.bitstring("a float"),
            ]),
          ],
        ]),
      );
    });

    it("erlang binary_to_integer/1: bad content", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_integer",
        Type.list([Type.bitstring("abc")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.list([
              Type.bitstring("not a textual representation of "),
              Type.bitstring("an integer"),
            ]),
          ],
        ]),
      );
    });

    it("erlang binary_to_integer/2: bad base", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_integer",
        Type.list([Type.bitstring("abc"), Type.integer(50)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not an integer in the range 2 through 36"),
          ],
        ]),
      );
    });

    it("erlang binary_to_integer/2: not a binary and bad base", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_integer",
        Type.list([Type.integer(1), Type.integer(50)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a binary")],
          [
            Type.integer(2),
            Type.bitstring("not an integer in the range 2 through 36"),
          ],
        ]),
      );
    });

    it("erlang binary_to_list: not a binary", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_list",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang binary_to_list/3: not a binary, a start out of range and a stop that is not an integer", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_list",
        Type.list([Type.atom("abc"), Type.integer(0), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a binary")],
          [Type.integer(2), Type.bitstring("out of range")],
          [Type.integer(3), Type.bitstring("not an integer")],
        ]),
      );
    });

    it("erlang binary_to_list/3: start greater than stop", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_list",
        Type.list([Type.bitstring("abc"), Type.integer(3), Type.integer(2)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("start position greater than stop position"),
          ],
        ]),
      );
    });

    it("erlang binary_to_list/3: start and stop past the end", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_list",
        Type.list([Type.bitstring("abc"), Type.integer(4), Type.integer(5)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("out of range")],
          [Type.integer(3), Type.bitstring("out of range")],
        ]),
      );
    });

    it("erlang binary_to_list/3: stop past the end", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_list",
        Type.list([Type.bitstring("abc"), Type.integer(1), Type.integer(4)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("out of range")]]),
      );
    });

    it("erlang binary_to_term: bad content", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_term",
        Type.list([Type.bitstring("abc")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("invalid external representation of a term"),
          ],
        ]),
      );
    });

    it("erlang binary_to_term: not a binary", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_term",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang binary_to_term/2: bad content", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_term",
        Type.list([Type.bitstring("abc"), Type.list([Type.atom("used")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("invalid external representation of a term"),
          ],
        ]),
      );
    });

    it("erlang binary_to_term/2: bad content with the safe option", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_term",
        Type.list([
          Type.bitstring("abc"),
          Type.list([Type.atom("used"), Type.atom("safe")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "invalid or unsafe external representation of a term",
            ),
          ],
        ]),
      );
    });

    it("erlang binary_to_term/2: not a binary", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_term",
        Type.list([Type.integer(1), Type.list([Type.atom("safe")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang binary_to_term/2: bad option", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_term",
        Type.list([Type.bitstring("abc"), Type.list([Type.atom("bad")])]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang binary_to_term/2: bad option next to a non-binary", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_term",
        Type.list([Type.integer(1), Type.list([Type.atom("bad")])]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a binary")],
          [Type.integer(2), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang binary_to_term/2: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_term",
        Type.list([Type.bitstring("abc"), Type.atom("used")]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a list")]]),
      );
    });

    it("erlang binary_to_term/2: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "binary_to_term",
        Type.list([
          Type.bitstring("abc"),
          Type.improperList([Type.atom("used"), Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang bit_size: arity or a wrong argument count instead of args", () => {
      for (const args of [Type.integer(1), Type.list()]) {
        const stacktrace = erlangStacktrace("bit_size", args);
        const result = format_error(Type.atom("badarg"), stacktrace);

        assert.deepStrictEqual(result, Type.map());
      }
    });

    it("erlang bit_size: not a bitstring", () => {
      const stacktrace = erlangStacktrace(
        "bit_size",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a bitstring")]]),
      );
    });

    it("erlang bitstring_to_list: arity or a wrong argument count instead of args", () => {
      for (const args of [Type.integer(1), Type.list()]) {
        const stacktrace = erlangStacktrace("bitstring_to_list", args);
        const result = format_error(Type.atom("badarg"), stacktrace);

        assert.deepStrictEqual(result, Type.map());
      }
    });

    it("erlang bitstring_to_list: not a bitstring", () => {
      const stacktrace = erlangStacktrace(
        "bitstring_to_list",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a bitstring")]]),
      );
    });

    it("erlang bump_reductions: arity or a wrong argument count instead of args", () => {
      for (const args of [Type.integer(1), Type.list()]) {
        const stacktrace = erlangStacktrace("bump_reductions", args);
        const result = format_error(Type.atom("badarg"), stacktrace);

        assert.deepStrictEqual(result, Type.map());
      }
    });

    it("erlang bump_reductions: bad argument", () => {
      const cases = [
        [Type.atom("a"), "not an integer"],
        [Type.integer(-1), "out of range"],
      ];

      for (const [arg, text] of cases) {
        const stacktrace = erlangStacktrace(
          "bump_reductions",
          Type.list([arg]),
        );

        const result = format_error(Type.atom("badarg"), stacktrace);

        assert.deepStrictEqual(
          result,
          Type.map([[Type.integer(1), Type.bitstring(text)]]),
        );
      }
    });

    it("erlang bump_reductions: integer that is too large, which isn't blamed", () => {
      const stacktrace = erlangStacktrace(
        "bump_reductions",
        Type.list([Type.integer(2n ** 59n)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang byte_size: arity or a wrong argument count instead of args", () => {
      for (const args of [Type.integer(1), Type.list()]) {
        const stacktrace = erlangStacktrace("byte_size", args);
        const result = format_error(Type.atom("badarg"), stacktrace);

        assert.deepStrictEqual(result, Type.map());
      }
    });

    it("erlang byte_size: not a bitstring", () => {
      const stacktrace = erlangStacktrace(
        "byte_size",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a bitstring")]]),
      );
    });

    it("erlang cancel_timer: arity instead of args", () => {
      const stacktrace = erlangStacktrace("cancel_timer", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map([]));
    });

    it("erlang cancel_timer/1: not a reference", () => {
      const stacktrace = erlangStacktrace(
        "cancel_timer",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a reference")]]),
      );
    });

    it("erlang cancel_timer/2: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "cancel_timer",
        Type.list([ERTS.uniqueReference(), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a list")]]),
      );
    });

    it("erlang cancel_timer/2: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "cancel_timer",
        Type.list([
          ERTS.uniqueReference(),
          Type.improperList([Type.integer(1), Type.integer(2)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang cancel_timer/2: bad option", () => {
      const stacktrace = erlangStacktrace(
        "cancel_timer",
        Type.list([ERTS.uniqueReference(), Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang cancel_timer/2: not a reference and options not a list", () => {
      const stacktrace = erlangStacktrace(
        "cancel_timer",
        Type.list([Type.atom("a"), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a reference")],
          [Type.integer(2), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang cancel_timer/2: bad option not blamed next to a bad reference", () => {
      const stacktrace = erlangStacktrace(
        "cancel_timer",
        Type.list([Type.atom("a"), Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a reference")]]),
      );
    });

    it("erlang ceil: not a number", () => {
      const stacktrace = erlangStacktrace("ceil", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a number")]]),
      );
    });

    it("erlang crc32/1: not an iodata term", () => {
      const stacktrace = erlangStacktrace("crc32", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("erlang crc32/2: sum not an integer", () => {
      const stacktrace = erlangStacktrace(
        "crc32",
        Type.list([Type.atom("a"), Type.bitstring("data")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang crc32/2: sum out of range and data not iodata", () => {
      const stacktrace = erlangStacktrace(
        "crc32",
        Type.list([Type.integer(4294967296), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("out of range")],
          [Type.integer(2), Type.bitstring("not an iodata term")],
        ]),
      );
    });

    it("erlang crc32/2: valid args", () => {
      const stacktrace = erlangStacktrace(
        "crc32",
        Type.list([Type.integer(4294967295), Type.bitstring("data")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang crc32_combine: args not integers", () => {
      const stacktrace = erlangStacktrace(
        "crc32_combine",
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

    it("erlang crc32_combine: args out of range", () => {
      const stacktrace = erlangStacktrace(
        "crc32_combine",
        Type.list([
          Type.integer(-1),
          Type.integer(4294967296),
          Type.integer(-1),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("out of range")],
          [Type.integer(2), Type.bitstring("out of range")],
          [Type.integer(3), Type.bitstring("out of range")],
        ]),
      );
    });

    it("erlang crc32_combine: size over 32 bits", () => {
      const stacktrace = erlangStacktrace(
        "crc32_combine",
        Type.list([Type.integer(1), Type.integer(1), Type.integer(4294967296)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang check_old_code: arity instead of args", () => {
      const stacktrace = erlangStacktrace("check_old_code", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang check_old_code: not an atom", () => {
      const stacktrace = erlangStacktrace(
        "check_old_code",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang check_old_code: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "check_old_code",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang load_module and prepare_loading: arity instead of args", () => {
      for (const functionName of ["load_module", "prepare_loading"]) {
        const stacktrace = erlangStacktrace(functionName, Type.integer(2));

        const result = format_error(Type.atom("badarg"), stacktrace);

        assert.deepStrictEqual(result, Type.map());
      }
    });

    it("erlang load_module and prepare_loading: invalid args", () => {
      const module = Type.atom("m");
      const one = Type.integer(1);
      const notAtom = [one, Type.bitstring("not an atom")];
      const notBinary = [Type.integer(2), Type.bitstring("not a binary")];

      const cases = [
        [[module, Type.bitstring("code")], []],
        [[one, Type.bitstring("code")], [notAtom]],
        [[module, Type.atom("code")], [notBinary]],
        [
          [one, Type.bitstring([1])],
          [notAtom, notBinary],
        ],
        [[one], []],
      ];

      for (const functionName of ["load_module", "prepare_loading"]) {
        for (const [args, expected] of cases) {
          const stacktrace = erlangStacktrace(functionName, Type.list(args));

          const result = format_error(Type.atom("badarg"), stacktrace);

          assert.deepStrictEqual(result, Type.map(expected));
        }
      }
    });

    it("erlang check_process_code: arity instead of args", () => {
      for (const arity of [2, 3]) {
        const stacktrace = erlangStacktrace(
          "check_process_code",
          Type.integer(arity),
        );

        const result = format_error(Type.atom("badarg"), stacktrace);

        assert.deepStrictEqual(result, Type.map());
      }
    });

    it("erlang check_process_code: wrong PID and module", () => {
      const pid = Type.pid("hologram_client", [0, 1, 2]);
      const remotePid = Type.pid("a@host", [5, 0, 7]);
      const module = Type.atom("a");
      const one = Type.integer(1);
      const notAtom = [Type.integer(2), Type.bitstring("not an atom")];
      const notPid = [one, Type.bitstring("not a pid")];
      const notLocal = [one, Type.bitstring("not a local pid")];

      for (const [checked, name, errors] of [
        [pid, module, []],
        [one, module, [notPid]],
        [remotePid, module, [notLocal]],
        [pid, one, [notAtom]],
        [one, one, [notPid, notAtom]],
      ]) {
        for (const options of [[], [Type.list()]]) {
          const stacktrace = erlangStacktrace(
            "check_process_code",
            Type.list([checked, name, ...options]),
          );

          const result = format_error(Type.atom("badarg"), stacktrace);

          assert.deepStrictEqual(result, Type.map(errors));
        }
      }
    });

    it("erlang check_process_code: wrong options", () => {
      const pid = Type.pid("hologram_client", [0, 1, 2]);

      const stacktrace = erlangStacktrace(
        "check_process_code",
        Type.list([pid, Type.integer(1), Type.atom("a")]),
        "bad_option",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang check_process_code: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "check_process_code",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang delete_module: arity instead of args", () => {
      const stacktrace = erlangStacktrace("delete_module", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang delete_module: not an atom", () => {
      const stacktrace = erlangStacktrace(
        "delete_module",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang delete_module: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "delete_module",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang floor: not a number", () => {
      const stacktrace = erlangStacktrace("floor", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a number")]]),
      );
    });

    it("erlang float_to_binary/1: not a float", () => {
      const stacktrace = erlangStacktrace(
        "float_to_binary",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a float")]]),
      );
    });

    it("erlang float_to_binary/2: bad option", () => {
      const stacktrace = erlangStacktrace(
        "float_to_binary",
        Type.list([Type.float(1.0), Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang float_to_binary/2: not a float", () => {
      const stacktrace = erlangStacktrace(
        "float_to_binary",
        Type.list([Type.integer(1), Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a float")]]),
      );
    });

    it("erlang float_to_binary/2: improper options", () => {
      const stacktrace = erlangStacktrace(
        "float_to_binary",
        Type.list([
          Type.float(1.0),
          Type.improperList([Type.atom("a"), Type.atom("b")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang float_to_list/1: not a float", () => {
      const stacktrace = erlangStacktrace(
        "float_to_list",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a float")]]),
      );
    });

    it("erlang integer_to_binary/1: not an integer", () => {
      const stacktrace = erlangStacktrace(
        "integer_to_binary",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang integer_to_binary/2: bad base", () => {
      const stacktrace = erlangStacktrace(
        "integer_to_binary",
        Type.list([Type.integer(1), Type.integer(50)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not an integer in the range 2 through 36"),
          ],
        ]),
      );
    });

    it("erlang integer_to_list/1: not an integer", () => {
      const stacktrace = erlangStacktrace(
        "integer_to_list",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang integer_to_list/2: not an integer and bad base", () => {
      const stacktrace = erlangStacktrace(
        "integer_to_list",
        Type.list([Type.atom("a"), Type.integer(50)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an integer")],
          [
            Type.integer(2),
            Type.bitstring("not an integer in the range 2 through 36"),
          ],
        ]),
      );
    });

    it("erlang link/1: pid", () => {
      const stacktrace = erlangStacktrace("link", Type.list([remotePid]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("the pid does not refer to an existing process"),
          ],
        ]),
      );
    });

    it("erlang link/1: port", () => {
      const stacktrace = erlangStacktrace("link", Type.list([remotePort]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring(
              "the port identifier does not refer to an existing port",
            ),
          ],
        ]),
      );
    });

    it("erlang link/1: not a pid or a port", () => {
      const stacktrace = erlangStacktrace("link", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid or a port")]]),
      );
    });

    it("erlang link: arity instead of args", () => {
      const stacktrace = erlangStacktrace("link", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang link/2: not a pid or a port", () => {
      const stacktrace = erlangStacktrace(
        "link",
        Type.list([Type.atom("a"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid or a port")]]),
      );
    });

    it("erlang link/2: bad option next to an invalid pid or port", () => {
      const stacktrace = erlangStacktrace(
        "link",
        Type.list([Type.atom("a"), Type.list([Type.atom("a")])]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang link/2: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "link",
        Type.list([Type.atom("a"), Type.atom("a")]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a list")]]),
      );
    });

    it("erlang link/2: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "link",
        Type.list([
          Type.atom("a"),
          Type.improperList([Type.atom("a"), Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang list_to_atom: not a list", () => {
      const stacktrace = erlangStacktrace(
        "list_to_atom",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("erlang list_to_atom: improper list", () => {
      const stacktrace = erlangStacktrace(
        "list_to_atom",
        Type.list([Type.improperList([Type.integer(97), Type.integer(98)])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang list_to_atom: bad content", () => {
      const stacktrace = erlangStacktrace(
        "list_to_atom",
        Type.list([Type.list([Type.atom("a")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list of characters")],
        ]),
      );
    });

    it("erlang list_to_binary: not an iolist", () => {
      const stacktrace = erlangStacktrace(
        "list_to_binary",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iolist term")]]),
      );
    });

    it("erlang list_to_bitstring: not a bitstring list", () => {
      const stacktrace = erlangStacktrace(
        "list_to_bitstring",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a bitstring list")]]),
      );
    });

    it("erlang list_to_existing_atom: flat char list", () => {
      const stacktrace = erlangStacktrace(
        "list_to_existing_atom",
        Type.list([Type.list([Type.integer(104), Type.integer(105)])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an already existing atom")],
        ]),
      );
    });

    it("erlang list_to_existing_atom: bad content", () => {
      const stacktrace = erlangStacktrace(
        "list_to_existing_atom",
        Type.list([Type.list([Type.atom("a")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list of characters")],
        ]),
      );
    });

    it("erlang list_to_float: bad content", () => {
      const stacktrace = erlangStacktrace(
        "list_to_float",
        Type.list([Type.list([Type.integer(97)])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.list([
              Type.bitstring("not a textual representation of "),
              Type.bitstring("a float"),
            ]),
          ],
        ]),
      );
    });

    it("erlang list_to_float: not a list", () => {
      const stacktrace = erlangStacktrace(
        "list_to_float",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("erlang list_to_float: improper list", () => {
      const stacktrace = erlangStacktrace(
        "list_to_float",
        Type.list([Type.improperList([Type.integer(97), Type.integer(98)])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("erlang list_to_integer/1: bad content", () => {
      const stacktrace = erlangStacktrace(
        "list_to_integer",
        Type.list([Type.list([Type.integer(97)])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.list([
              Type.bitstring("not a textual representation of "),
              Type.bitstring("an integer"),
            ]),
          ],
        ]),
      );
    });

    it("erlang list_to_integer/2: bad base", () => {
      const stacktrace = erlangStacktrace(
        "list_to_integer",
        Type.list([Type.list([Type.integer(97)]), Type.integer(50)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not an integer in the range 2 through 36"),
          ],
        ]),
      );
    });

    it("erlang list_to_integer/2: not a list and bad base", () => {
      const stacktrace = erlangStacktrace(
        "list_to_integer",
        Type.list([Type.atom("a"), Type.integer(50)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list")],
          [
            Type.integer(2),
            Type.bitstring("not an integer in the range 2 through 36"),
          ],
        ]),
      );
    });

    it("erlang list_to_pid: bad content", () => {
      const stacktrace = erlangStacktrace(
        "list_to_pid",
        Type.list([Type.list([Type.integer(97)])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.list([
              Type.bitstring("not a textual representation of "),
              Type.bitstring("a pid"),
            ]),
          ],
        ]),
      );
    });

    it("erlang list_to_port: bad content", () => {
      const stacktrace = erlangStacktrace(
        "list_to_port",
        Type.list([Type.list([Type.integer(97)])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.list([
              Type.bitstring("not a textual representation of "),
              Type.bitstring("a port"),
            ]),
          ],
        ]),
      );
    });

    it("erlang list_to_port: arity instead of args", () => {
      const stacktrace = erlangStacktrace("list_to_port", Type.integer(1));
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang list_to_ref: bad content", () => {
      const stacktrace = erlangStacktrace(
        "list_to_ref",
        Type.list([Type.list([Type.integer(97)])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.list([
              Type.bitstring("not a textual representation of "),
              Type.bitstring("a reference"),
            ]),
          ],
        ]),
      );
    });

    it("erlang list_to_tuple: not a list", () => {
      const stacktrace = erlangStacktrace(
        "list_to_tuple",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("erlang localtime_to_universaltime/1: not a valid local time", () => {
      const stacktrace = erlangStacktrace(
        "localtime_to_universaltime",
        Type.list([Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a valid local time")]]),
      );
    });

    it("erlang localtime_to_universaltime/2: not a valid local time", () => {
      const stacktrace = erlangStacktrace(
        "localtime_to_universaltime",
        Type.list([Type.atom("bad"), Type.atom("true")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a valid local time")]]),
      );
    });

    it("erlang localtime_to_universaltime/2: bad DST flag", () => {
      const stacktrace = erlangStacktrace(
        "localtime_to_universaltime",
        Type.list([
          Type.tuple([
            Type.tuple([Type.integer(2026), Type.integer(7), Type.integer(15)]),
            Type.tuple([Type.integer(12), Type.integer(0), Type.integer(0)]),
          ]),
          Type.atom("bad"),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not 'true', 'false', or 'undefined'"),
          ],
        ]),
      );
    });

    it("erlang localtime_to_universaltime/2: not a valid local time and bad DST flag", () => {
      const stacktrace = erlangStacktrace(
        "localtime_to_universaltime",
        Type.list([Type.atom("bad"), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid local time")],
          [
            Type.integer(2),
            Type.bitstring("not 'true', 'false', or 'undefined'"),
          ],
        ]),
      );
    });

    it("erlang tuple_to_list: not a tuple", () => {
      const stacktrace = erlangStacktrace(
        "tuple_to_list",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a tuple")]]),
      );
    });

    it("erlang element: bad index", () => {
      const stacktrace = erlangStacktrace(
        "element",
        Type.list([Type.atom("x"), Type.tuple([Type.atom("a")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang element: index out of range", () => {
      const stacktrace = erlangStacktrace(
        "element",
        Type.list([Type.integer(0), Type.tuple([Type.atom("a")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("out of range")]]),
      );
    });

    it("erlang element: index beyond the tuple size", () => {
      const stacktrace = erlangStacktrace(
        "element",
        Type.list([Type.integer(5), Type.tuple([Type.atom("a")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("out of range")]]),
      );
    });

    it("erlang element: not a tuple", () => {
      const stacktrace = erlangStacktrace(
        "element",
        Type.list([Type.integer(1), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a tuple")]]),
      );
    });

    it("erlang element: bad index and not a tuple", () => {
      const stacktrace = erlangStacktrace(
        "element",
        Type.list([Type.atom("x"), Type.atom("y")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an integer")],
          [Type.integer(2), Type.bitstring("not a tuple")],
        ]),
      );
    });

    it("erlang exit/2: invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "exit",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid destination")]]),
      );
    });

    it("erlang exit: arity instead of args", () => {
      const stacktrace = erlangStacktrace("exit", Type.integer(3));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang exit/3: invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "exit",
        Type.list([Type.atom("a"), Type.atom("a"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid destination")]]),
      );
    });

    it("erlang exit/3: bad option next to an invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "exit",
        Type.list([
          Type.atom("a"),
          Type.atom("a"),
          Type.list([Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang exit/3: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "exit",
        Type.list([Type.atom("a"), Type.atom("a"), Type.atom("a")]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("erlang exit/3: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "exit",
        Type.list([
          Type.atom("a"),
          Type.atom("a"),
          Type.improperList([Type.atom("a"), Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang exit_signal: arity instead of args", () => {
      const stacktrace = erlangStacktrace("exit_signal", Type.integer(3));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang exit_signal/2: invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "exit_signal",
        Type.list([Type.atom("a"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid destination")]]),
      );
    });

    it("erlang exit_signal/3: invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "exit_signal",
        Type.list([Type.atom("a"), Type.atom("a"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid destination")]]),
      );
    });

    it("erlang exit_signal/3: bad option next to an invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "exit_signal",
        Type.list([
          Type.atom("a"),
          Type.atom("a"),
          Type.list([Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang exit_signal/3: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "exit_signal",
        Type.list([Type.atom("a"), Type.atom("a"), Type.atom("a")]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("erlang exit_signal/3: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "exit_signal",
        Type.list([
          Type.atom("a"),
          Type.atom("a"),
          Type.improperList([Type.atom("a"), Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang external_size/2: bad option", () => {
      const stacktrace = erlangStacktrace(
        "external_size",
        Type.list([Type.integer(1), Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang external_size/2: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "external_size",
        Type.list([Type.integer(1), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a list")]]),
      );
    });

    it("erlang external_size/2: improper options", () => {
      const stacktrace = erlangStacktrace(
        "external_size",
        Type.list([
          Type.integer(1),
          Type.improperList([Type.atom("a"), Type.atom("b")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang is_function/2: non-integer arity", () => {
      const stacktrace = erlangStacktrace(
        "is_function",
        Type.list([Type.atom("f"), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang is_function/2: negative arity", () => {
      const stacktrace = erlangStacktrace(
        "is_function",
        Type.list([Type.atom("f"), Type.integer(-1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("erlang is_integer/3: non-integer bound", () => {
      const stacktrace = erlangStacktrace(
        "is_integer",
        Type.list([Type.integer(5), Type.integer(1), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang is_map_key: not a map", () => {
      const stacktrace = erlangStacktrace(
        "is_map_key",
        Type.list([Type.atom("k"), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a map")]]),
      );
    });

    it("erlang is_process_alive/1: not a pid", () => {
      const stacktrace = erlangStacktrace(
        "is_process_alive",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang is_process_alive/1: process of another node", () => {
      const stacktrace = erlangStacktrace(
        "is_process_alive",
        Type.list([remotePid]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang is_record/2: not an atom", () => {
      const stacktrace = erlangStacktrace(
        "is_record",
        Type.list([Type.tuple([]), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang is_record/3: not an atom", () => {
      const stacktrace = erlangStacktrace(
        "is_record",
        Type.list([Type.tuple([]), Type.integer(1), Type.integer(2)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang is_record/3: not an integer", () => {
      const stacktrace = erlangStacktrace(
        "is_record",
        Type.list([Type.tuple([]), Type.atom("a"), Type.float(2.0)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang is_record/3: not an atom and not an integer", () => {
      const stacktrace = erlangStacktrace(
        "is_record",
        Type.list([Type.tuple([]), Type.integer(1), Type.float(2.0)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not an integer")],
        ]),
      );
    });

    it("erlang is_record/3: not an atom with an atom size", () => {
      const stacktrace = erlangStacktrace(
        "is_record",
        Type.list([Type.tuple([]), Type.integer(1), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not an integer")],
        ]),
      );
    });

    it("erlang is_record/3: bignum size", () => {
      const stacktrace = erlangStacktrace(
        "is_record",
        Type.list([Type.tuple([]), Type.atom("a"), Type.integer(2n ** 59n)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map([]));
    });

    it("erlang length: not a list", () => {
      const stacktrace = erlangStacktrace(
        "length",
        Type.list([Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("erlang map_get: key not present in map", () => {
      const stacktrace = erlangStacktrace(
        "map_get",
        Type.list([Type.atom("k"), Type.map()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not present in map")]]),
      );
    });

    it("erlang map_get: not a map", () => {
      const stacktrace = erlangStacktrace(
        "map_get",
        Type.list([Type.atom("k"), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a map")]]),
      );
    });

    it("erlang match_spec_test: trace dialect with a term that is not a list", () => {
      const stacktrace = erlangStacktrace(
        "match_spec_test",
        Type.list([Type.atom("a"), Type.list(), Type.atom("trace")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("erlang match_spec_test: invalid type", () => {
      const stacktrace = erlangStacktrace(
        "match_spec_test",
        Type.list([Type.atom("a"), Type.list(), Type.atom("x")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(3), Type.bitstring("invalid type for match spec")],
        ]),
      );
    });

    // The texts are given by the argument number.
    const assertTexts = (stacktrace, texts, reason = "badarg") => {
      const expected = Object.entries(texts).map(([number, text]) => [
        Type.integer(Number(number)),
        Type.bitstring(text),
      ]);

      assert.deepStrictEqual(
        format_error(Type.atom(reason), stacktrace),
        Type.map(expected),
      );
    };

    describe("atomics", () => {
      it("compare_exchange: args out of range, signed array", () => {
        const args = Type.list([
          atomicsArray(3, 1),
          Type.integer(4),
          Type.integer(-(2n ** 63n) - 1n),
          Type.integer(2n ** 63n),
        ]);

        assertTexts(atomicsStacktrace("compare_exchange", args), {
          2: "out of range",
          3: "out of range",
          4: "out of range",
        });
      });

      it("compare_exchange: args out of range, unsigned array", () => {
        const args = Type.list([
          atomicsArray(3, 0),
          Type.integer(0),
          Type.integer(-1),
          Type.integer(2n ** 64n),
        ]);

        assertTexts(atomicsStacktrace("compare_exchange", args), {
          2: "out of range",
          3: "out of range",
          4: "out of range",
        });
      });

      it("compare_exchange: highest index and values", () => {
        const args = Type.list([
          atomicsArray(3, 1),
          Type.integer(3),
          Type.integer(-(2n ** 63n)),
          Type.integer(2n ** 63n - 1n),
        ]);

        assertTexts(atomicsStacktrace("compare_exchange", args), {});
      });

      it("compare_exchange: wrong reference", () => {
        const args = Type.list([
          Erlang["make_ref/0"](),
          Type.integer(0),
          Type.integer(2n ** 64n),
          Type.atom("a"),
        ]);

        // Without an array there is no range to check the values against.
        assertTexts(atomicsStacktrace("compare_exchange", args), {
          1: "invalid atomics reference",
          2: "out of range",
          4: "not an integer",
        });
      });

      it("get: index out of range", () => {
        const args = Type.list([atomicsArray(3, 1), Type.integer(4)]);

        assertTexts(atomicsStacktrace("get", args), {2: "out of range"});
      });

      it("info: wrong reference", () => {
        const args = Type.list([Type.atom("a")]);

        assertTexts(atomicsStacktrace("info", args), {
          1: "invalid atomics reference",
        });
      });

      it("new: bad size", () => {
        for (const [size, text] of [
          [Type.integer(0), "out of range"],
          [Type.float(1.0), "not an integer"],
        ]) {
          const args = Type.list([size, Type.list()]);

          assertTexts(atomicsStacktrace("new", args), {1: text});
        }
      });

      it("new: bad options", () => {
        const signed = Type.tuple([Type.atom("signed"), Type.boolean(true)]);

        for (const [options, text] of [
          [Type.list([Type.atom("a")]), "invalid option in list"],
          [Type.atom("a"), "not a list"],
          [Type.improperList([signed, Type.atom("a")]), "not a proper list"],
        ]) {
          const args = Type.list([Type.integer(0), options]);

          assertTexts(atomicsStacktrace("new", args, "badopt"), {
            1: "out of range",
            2: text,
          });
        }
      });

      it("new: size over the limit", () => {
        const args = Type.list([Type.integer(2n ** 64n), Type.list()]);

        assertTexts(
          atomicsStacktrace("new", args),
          {1: "atomics array size reached a system limit"},
          "system_limit",
        );
      });

      it("functions with a value: not integers", () => {
        const args = Type.list([
          atomicsArray(3, 1),
          Type.float(1.0),
          Type.atom("a"),
        ]);

        for (const functionName of [
          "add",
          "add_get",
          "exchange",
          "put",
          "sub",
          "sub_get",
        ]) {
          assertTexts(atomicsStacktrace(functionName, args), {
            2: "not an integer",
            3: "not an integer",
          });
        }
      });

      // Client-only, with no Elixir consistency twin - OTP raises a FunctionClauseError here.
      it("add: arity instead of args", () => {
        assertTexts(atomicsStacktrace("add", Type.integer(3)), {});
      });
    });

    describe("counters", () => {
      const tags = ["atomics", "write_concurrency"];

      it("get: index out of range", () => {
        for (const tag of tags) {
          for (const index of [0, 4]) {
            const args = Type.list([
              countersArray(3, tag),
              Type.integer(index),
            ]);

            assertTexts(countersStacktrace("get", args), {2: "out of range"});
          }
        }
      });

      it("get: good args", () => {
        // OTP blames a third argument, which the function doesn't have.
        for (const tag of tags) {
          const args = Type.list([countersArray(3, tag), Type.integer(3)]);

          assertTexts(countersStacktrace("get", args), {3: "out of range"});
        }
      });

      it("get: wrong reference", () => {
        const args = Type.list([Type.atom("a"), Type.integer(0)]);

        assertTexts(countersStacktrace("get", args), {
          1: "invalid atomics reference",
          2: "out of range",
        });
      });

      it("info: wrong reference", () => {
        const args = Type.list([Type.atom("a")]);

        assertTexts(countersStacktrace("info", args), {
          1: "invalid atomics reference",
        });
      });

      it("new: bad size", () => {
        for (const [size, text] of [
          [Type.integer(0), "out of range"],
          [Type.float(1.0), "not an integer"],
        ]) {
          const args = Type.list([size, Type.list()]);

          assertTexts(countersStacktrace("new", args), {1: text});
        }
      });

      it("new: bad options", () => {
        for (const [options, text] of [
          [Type.list([Type.atom("a")]), "invalid option in list"],
          [Type.atom("a"), "not a list"],
          [
            Type.improperList([Type.atom("atomics"), Type.atom("a")]),
            "not a proper list",
          ],
        ]) {
          const args = Type.list([Type.integer(0), options]);

          assertTexts(countersStacktrace("new", args, "badopt"), {
            1: "out of range",
            2: text,
          });
        }
      });

      it("new: size over the limit", () => {
        const args = Type.list([Type.integer(2n ** 64n), Type.list()]);

        assertTexts(
          countersStacktrace("new", args),
          {1: "counters array size reached a system limit"},
          "system_limit",
        );
      });

      describe("functions with a value", () => {
        const functionNames = ["add", "put", "sub"];

        it("value out of range", () => {
          for (const tag of tags) {
            const args = Type.list([
              countersArray(3, tag),
              Type.integer(3),
              Type.integer(2n ** 64n),
            ]);

            for (const functionName of functionNames) {
              assertTexts(countersStacktrace(functionName, args), {
                3: "out of range",
              });
            }
          }
        });

        it("value not an integer", () => {
          for (const tag of tags) {
            const args = Type.list([
              countersArray(3, tag),
              Type.integer(1),
              Type.float(1.0),
            ]);

            for (const functionName of functionNames) {
              assertTexts(countersStacktrace(functionName, args), {
                3: "not an integer",
              });
            }
          }
        });

        it("wrong index and value", () => {
          // The error of the index hides the one of the value.
          for (const tag of tags) {
            for (const [index, text] of [
              [Type.integer(4), "out of range"],
              [Type.float(1.0), "not an integer"],
            ]) {
              const args = Type.list([
                countersArray(3, tag),
                index,
                Type.atom("a"),
              ]);

              for (const functionName of functionNames) {
                assertTexts(countersStacktrace(functionName, args), {2: text});
              }
            }
          }
        });

        it("wrong reference, index and value", () => {
          const atomicsRef = atomicsArray(3, 1);

          const countersRef = Erlang_Erts_Internal["counters_new/1"](
            Type.integer(3),
          );

          for (const ref of [
            Type.atom("a"),
            countersRef,
            Type.tuple([Type.atom("a"), countersRef]),
            Type.tuple([Type.atom("atomics"), Erlang["make_ref/0"]()]),
            Type.tuple([Type.atom("atomics"), countersRef]),
            Type.tuple([Type.atom("atomics"), atomicsRef, Type.atom("a")]),
            Type.tuple([Type.atom("write_concurrency"), atomicsRef]),
          ]) {
            const args = Type.list([ref, Type.integer(0), Type.atom("a")]);

            for (const functionName of functionNames) {
              assertTexts(countersStacktrace(functionName, args), {
                1: "invalid atomics reference",
                2: "out of range",
                3: "not an integer",
              });
            }
          }
        });

        it("wrong reference, index and value good for any array", () => {
          // Without an array there is no range to check the index and value against.
          const args = Type.list([
            Type.atom("a"),
            Type.integer(2n ** 64n),
            Type.integer(2n ** 64n),
          ]);

          for (const functionName of functionNames) {
            assertTexts(countersStacktrace(functionName, args), {
              1: "invalid atomics reference",
            });
          }
        });
      });

      // Client-only, with no Elixir consistency twin - OTP raises a FunctionClauseError here.
      it("add: arity instead of args", () => {
        assertTexts(countersStacktrace("add", Type.integer(3)), {});
      });
    });

    it("erlang abs: not a number", () => {
      const stacktrace = erlangStacktrace("abs", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a number")]]),
      );
    });

    it("erlang alias: not a list", () => {
      const stacktrace = erlangStacktrace("alias", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("erlang alias: not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "alias",
        Type.list([Type.improperList([Type.atom("reply"), Type.atom("a")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang alias: invalid option", () => {
      const stacktrace = erlangStacktrace(
        "alias",
        Type.list([Type.list([Type.atom("a")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang append_element: not a tuple", () => {
      const stacktrace = erlangStacktrace(
        "append_element",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a tuple")]]),
      );
    });

    it("erlang apply: bad module and args", () => {
      const stacktrace = erlangStacktrace(
        "apply",
        Type.list([Type.integer(1), Type.atom("f"), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang binary_part/2: bad binary", () => {
      const stacktrace = erlangStacktrace(
        "binary_part",
        Type.list([
          Type.atom("a"),
          Type.tuple([Type.integer(1), Type.integer(2)]),
        ]),
      );
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang binary_part/2: range not a tuple of two integers", () => {
      const stacktrace = erlangStacktrace(
        "binary_part",
        Type.list([Type.atom("a"), Type.atom("b")]),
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

    it("erlang binary_part/2: bad binary and negative start", () => {
      const stacktrace = erlangStacktrace(
        "binary_part",
        Type.list([
          Type.atom("a"),
          Type.tuple([Type.integer(-1), Type.integer(2)]),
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

    it("erlang binary_part/2: length out of range", () => {
      const stacktrace = erlangStacktrace(
        "binary_part",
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

    // On the server format_error/2 raises for it, and the error message has no details
    it("erlang binary_part/2: start out of range", () => {
      const stacktrace = erlangStacktrace(
        "binary_part",
        Type.list([
          Type.bitstring("abc"),
          Type.tuple([Type.integer(5), Type.integer(1)]),
        ]),
      );
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang binary_part: bad positions", () => {
      const stacktrace = erlangStacktrace(
        "binary_part",
        Type.list([Type.bitstring("abc"), Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not an integer")],
          [Type.integer(3), Type.bitstring("not an integer")],
        ]),
      );
    });

    it("erlang binary_part: start out of range", () => {
      const stacktrace = erlangStacktrace(
        "binary_part",
        Type.list([Type.bitstring("abc"), Type.integer(5), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("erlang binary_part: length out of range", () => {
      const stacktrace = erlangStacktrace(
        "binary_part",
        Type.list([Type.bitstring("abc"), Type.integer(1), Type.integer(5)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("out of range")]]),
      );
    });

    it("erlang convert_time_unit: bad time and unit", () => {
      const stacktrace = erlangStacktrace(
        "convert_time_unit",
        Type.list([Type.atom("a"), Type.atom("second"), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an integer")],
          [Type.integer(3), Type.bitstring("invalid time unit")],
        ]),
      );
    });

    it("erlang decode_packet: arity instead of args", () => {
      const stacktrace = erlangStacktrace("decode_packet", Type.integer(3));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map([]));
    });

    it("erlang decode_packet: bad type", () => {
      const stacktrace = erlangStacktrace(
        "decode_packet",
        Type.list([Type.atom("a"), Type.bitstring("abc"), Type.list()]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("invalid packet type")],
          [Type.integer(3), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang decode_packet: bad type and not a binary", () => {
      const stacktrace = erlangStacktrace(
        "decode_packet",
        Type.list([Type.atom("a"), Type.atom("a"), Type.list()]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("invalid packet type")],
          [Type.integer(2), Type.bitstring("not a binary")],
        ]),
      );
    });

    it("erlang decode_packet: not a binary", () => {
      const stacktrace = erlangStacktrace(
        "decode_packet",
        Type.list([Type.atom("raw"), Type.atom("a"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang decode_packet: bitstring instead of a binary", () => {
      const stacktrace = erlangStacktrace(
        "decode_packet",
        Type.list([Type.atom("raw"), Type.bitstring([1, 0, 1]), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang decode_packet: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "decode_packet",
        Type.list([Type.atom("raw"), Type.bitstring("abc"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("erlang decode_packet: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "decode_packet",
        Type.list([
          Type.atom("raw"),
          Type.bitstring("abc"),
          Type.improperList([Type.atom("a"), Type.atom("b")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang decode_packet: bad option", () => {
      const stacktrace = erlangStacktrace(
        "decode_packet",
        Type.list([
          Type.atom("raw"),
          Type.bitstring("abc"),
          Type.list([Type.atom("a")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang decode_packet: bad option not blamed next to a bad binary", () => {
      const stacktrace = erlangStacktrace(
        "decode_packet",
        Type.list([
          Type.atom("raw"),
          Type.atom("a"),
          Type.list([Type.atom("a")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang decode_packet: not a binary and options not a list", () => {
      const stacktrace = erlangStacktrace(
        "decode_packet",
        Type.list([Type.atom("raw"), Type.atom("a"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not a binary")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang delete_element delegates to the element clause", () => {
      const stacktrace = erlangStacktrace(
        "delete_element",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an integer")],
          [Type.integer(2), Type.bitstring("not a tuple")],
        ]),
      );
    });

    it("erlang demonitor: arity instead of args", () => {
      const stacktrace = erlangStacktrace("demonitor", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map([]));
    });

    it("erlang demonitor/1: not a reference", () => {
      const stacktrace = erlangStacktrace(
        "demonitor",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a reference")]]),
      );
    });

    it("erlang demonitor/2: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "demonitor",
        Type.list([
          ERTS.uniqueReference(),
          Type.improperList([Type.atom("info"), Type.atom("flush")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang demonitor/2: bad option", () => {
      const stacktrace = erlangStacktrace(
        "demonitor",
        Type.list([ERTS.uniqueReference(), Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang demonitor/2: not a reference and options not a list", () => {
      const stacktrace = erlangStacktrace(
        "demonitor",
        Type.list([Type.atom("a"), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a reference")],
          [Type.integer(2), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang demonitor/2: bad option not blamed next to a bad reference", () => {
      const stacktrace = erlangStacktrace(
        "demonitor",
        Type.list([Type.atom("a"), Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a reference")]]),
      );
    });

    it("erlang display_string/1: not a string", () => {
      const stacktrace = erlangStacktrace(
        "display_string",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list of characters")],
        ]),
      );
    });

    it("erlang display_string/2: not a string", () => {
      const stacktrace = erlangStacktrace(
        "display_string",
        Type.list([Type.atom("stdout"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not a list of characters")],
        ]),
      );
    });

    it("erlang display_string/2: not a device", () => {
      const stacktrace = erlangStacktrace(
        "display_string",
        Type.list([Type.atom("a"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid device type")],
        ]),
      );
    });

    it("erlang display_string/2: POSIX error", () => {
      const stacktrace = erlangStacktrace(
        "display_string",
        Type.list([Type.atom("stdin"), Type.charlist("a")]),
        "enxio",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("no such device or address (enxio)"),
          ],
        ]),
      );
    });

    it("erlang float: not a number", () => {
      const stacktrace = erlangStacktrace("float", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a number")]]),
      );
    });

    it("erlang fun_info: not a fun", () => {
      const stacktrace = erlangStacktrace(
        "fun_info",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a fun")]]),
      );
    });

    it("erlang fun_info_mfa: not a fun", () => {
      const stacktrace = erlangStacktrace(
        "fun_info_mfa",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a fun")]]),
      );
    });

    it("erlang fun_to_list: not a fun", () => {
      const stacktrace = erlangStacktrace(
        "fun_to_list",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a fun")]]),
      );
    });

    it("erlang function_exported: bad args", () => {
      const stacktrace = erlangStacktrace(
        "function_exported",
        Type.list([Type.integer(1), Type.integer(2), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not an integer")],
        ]),
      );
    });

    it("erlang garbage_collect: arity instead of args", () => {
      const stacktrace = erlangStacktrace("garbage_collect", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang garbage_collect/1: another creation of the local node", () => {
      const stacktrace = erlangStacktrace(
        "garbage_collect",
        Type.list([
          Type.pid(ERTS.nodeTable.CLIENT_NODE, [
            0,
            0,
            ERTS.nodeTable.clientCreation + 1,
          ]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang garbage_collect/1: not a PID", () => {
      const stacktrace = erlangStacktrace(
        "garbage_collect",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang garbage_collect/1: PID of another node", () => {
      const stacktrace = erlangStacktrace(
        "garbage_collect",
        Type.list([remotePid]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang garbage_collect/2: another creation of the local node", () => {
      const stacktrace = erlangStacktrace(
        "garbage_collect",
        Type.list([
          Type.pid(ERTS.nodeTable.CLIENT_NODE, [
            0,
            0,
            ERTS.nodeTable.clientCreation + 1,
          ]),
          Type.list([Type.atom("a")]),
        ]),
        "bad_option",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang garbage_collect/2: bad option", () => {
      const stacktrace = erlangStacktrace(
        "garbage_collect",
        Type.list([localPid, Type.list([Type.atom("a")])]),
        "bad_option",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang garbage_collect/2: bad option next to an invalid PID", () => {
      const stacktrace = erlangStacktrace(
        "garbage_collect",
        Type.list([Type.atom("a"), Type.list([Type.atom("a")])]),
        "bad_option",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a pid")],
          [Type.integer(2), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang garbage_collect/2: not a PID", () => {
      const stacktrace = erlangStacktrace(
        "garbage_collect",
        Type.list([Type.atom("a"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang garbage_collect/2: PID of another node", () => {
      const stacktrace = erlangStacktrace(
        "garbage_collect",
        Type.list([remotePid, Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang garbage_collect: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "garbage_collect",
        Type.list([Type.atom("a"), Type.atom("a"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang get_cookie: arity instead of args", () => {
      const stacktrace = erlangStacktrace("get_cookie", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang get_cookie/1: node not an atom", () => {
      const stacktrace = erlangStacktrace(
        "get_cookie",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang group_leader: arity instead of args", () => {
      const stacktrace = erlangStacktrace("group_leader", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang group_leader/2: both arguments PIDs", () => {
      const stacktrace = erlangStacktrace(
        "group_leader",
        Type.list([remotePid, remotePid]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang group_leader/2: no argument a PID", () => {
      const stacktrace = erlangStacktrace(
        "group_leader",
        Type.list([Type.atom("a"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a pid")],
          [Type.integer(2), Type.bitstring("not a pid")],
        ]),
      );
    });

    it("erlang hd: not a nonempty list", () => {
      const stacktrace = erlangStacktrace("hd", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a nonempty list")]]),
      );
    });

    it("erlang hibernate/3: bad module, function and args", () => {
      const stacktrace = erlangStacktrace(
        "hibernate",
        Type.list([Type.integer(1), Type.integer(2), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang insert_element delegates to the element clause", () => {
      const stacktrace = erlangStacktrace(
        "insert_element",
        Type.list([Type.atom("a"), Type.atom("b"), Type.atom("c")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an integer")],
          [Type.integer(2), Type.bitstring("not a tuple")],
        ]),
      );
    });

    it("erlang iolist_size: not an iodata term", () => {
      const stacktrace = erlangStacktrace(
        "iolist_size",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("erlang iolist_to_binary: not an iodata term", () => {
      const stacktrace = erlangStacktrace(
        "iolist_to_binary",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("erlang iolist_to_iovec: not an iodata term", () => {
      const stacktrace = erlangStacktrace(
        "iolist_to_iovec",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("erlang make_fun: bad args", () => {
      const stacktrace = erlangStacktrace(
        "make_fun",
        Type.list([Type.integer(1), Type.integer(2), Type.integer(-1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("out of range")],
        ]),
      );
    });

    it("erlang make_tuple/2: bad arity", () => {
      const stacktrace = erlangStacktrace(
        "make_tuple",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("out of range")]]),
      );
    });

    it("erlang make_tuple/3: arity not an integer", () => {
      const stacktrace = erlangStacktrace(
        "make_tuple",
        Type.list([Type.atom("a"), Type.atom("b"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang make_tuple/3: negative arity", () => {
      const stacktrace = erlangStacktrace(
        "make_tuple",
        Type.list([Type.integer(-1), Type.atom("b"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("out of range")]]),
      );
    });

    it("erlang make_tuple/3: arity past the max tuple size", () => {
      const stacktrace = erlangStacktrace(
        "make_tuple",
        Type.list([Type.integer(16_777_216), Type.atom("b"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang make_tuple/3: not a list", () => {
      const stacktrace = erlangStacktrace(
        "make_tuple",
        Type.list([Type.integer(3), Type.atom("b"), Type.atom("c")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("erlang make_tuple/3: improper list", () => {
      const stacktrace = erlangStacktrace(
        "make_tuple",
        Type.list([
          Type.integer(3),
          Type.atom("b"),
          Type.improperList([
            Type.tuple([Type.integer(1), Type.atom("x")]),
            Type.atom("c"),
          ]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang make_tuple/3: bad list item", () => {
      const stacktrace = erlangStacktrace(
        "make_tuple",
        Type.list([
          Type.integer(3),
          Type.atom("b"),
          Type.list([Type.atom("c")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang make_tuple/3: bad arity and not a list", () => {
      const stacktrace = erlangStacktrace(
        "make_tuple",
        Type.list([Type.atom("a"), Type.atom("b"), Type.atom("c")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an integer")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang md5: not an iodata term", () => {
      const stacktrace = erlangStacktrace("md5", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an iodata term")]]),
      );
    });

    it("erlang md5_final: context not a binary", () => {
      const stacktrace = erlangStacktrace(
        "md5_final",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang md5_final: context with a wrong size", () => {
      const stacktrace = erlangStacktrace(
        "md5_final",
        Type.list([Type.bitstring("abc")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid MD5 context")]]),
      );
    });

    it("erlang md5_final: valid context", () => {
      const stacktrace = erlangStacktrace(
        "md5_final",
        Type.list([Erlang["md5_init/0"]()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang md5_update: context not a binary", () => {
      const stacktrace = erlangStacktrace(
        "md5_update",
        Type.list([Type.atom("a"), Type.bitstring("data")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a binary")]]),
      );
    });

    it("erlang md5_update: context with a wrong size", () => {
      const stacktrace = erlangStacktrace(
        "md5_update",
        Type.list([Type.bitstring("abc"), Type.bitstring("data")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid MD5 context")]]),
      );
    });

    it("erlang md5_update: data not iodata", () => {
      const stacktrace = erlangStacktrace(
        "md5_update",
        Type.list([Erlang["md5_init/0"](), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not an iodata term")]]),
      );
    });

    it("erlang md5_update: bad context and data", () => {
      const stacktrace = erlangStacktrace(
        "md5_update",
        Type.list([Type.bitstring("abc"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("invalid MD5 context")],
          [Type.integer(2), Type.bitstring("not an iodata term")],
        ]),
      );
    });

    it("erlang md5_update: valid args", () => {
      const stacktrace = erlangStacktrace(
        "md5_update",
        Type.list([Erlang["md5_init/0"](), Type.bitstring("data")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang memory: arity instead of args", () => {
      const stacktrace = erlangStacktrace("memory", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang memory: improper list", () => {
      const stacktrace = erlangStacktrace(
        "memory",
        Type.list([Type.improperList([Type.atom("a"), Type.atom("a")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom or a list of atoms")],
        ]),
      );
    });

    it("erlang memory: invalid type", () => {
      const stacktrace = erlangStacktrace(
        "memory",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("invalid memory type option")],
        ]),
      );
    });

    it("erlang memory: list with an invalid type", () => {
      const stacktrace = erlangStacktrace(
        "memory",
        Type.list([Type.list([Type.atom("a")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang memory: not an atom or a list", () => {
      const stacktrace = erlangStacktrace(
        "memory",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom or a list of atoms")],
        ]),
      );
    });

    it("erlang memory: valid type with the notsup reason", () => {
      const stacktrace = erlangStacktrace(
        "memory",
        Type.list([Type.atom("total")]),
      );

      const result = format_error(Type.atom("notsup"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("invalid memory type option")],
        ]),
      );
    });

    it("erlang memory: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "memory",
        Type.list([Type.atom("a"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang monitor: arity instead of args", () => {
      const stacktrace = erlangStacktrace("monitor", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang monitor/2: badtype cause", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([Type.atom("a"), localPid]),
        "badtype",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid monitor type")]]),
      );
    });

    it("erlang monitor/2: process type and not a pid", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([Type.atom("process"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang monitor/2: process type and a pid", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([Type.atom("process"), localPid]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang monitor/2: port type and not a port", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([
          Type.atom("port"),
          Type.tuple([Type.atom("a"), Type.atom("b")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a port")]]),
      );
    });

    it("erlang monitor/2: port type and a server node port", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([Type.atom("port"), remotePort]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a local port")]]),
      );
    });

    it("erlang monitor/2: port type and a name", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([Type.atom("port"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    // Client-only: OTP's formatter has no clause for this type and crashes, which leaves the error
    // without a text too.
    it("erlang monitor/2: time_offset type", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([Type.atom("time_offset"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang monitor/3: bad option", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([
          Type.atom("process"),
          localPid,
          Type.list([Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang monitor/3: bad options next to a bad process item", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([Type.atom("process"), Type.integer(1), Type.atom("a")]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not a pid")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang monitor/3: bad option next to a bad port item", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([
          Type.atom("port"),
          Type.integer(1),
          Type.list([Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("not a port")],
          [Type.integer(3), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang monitor/3: improper list of options next to a bad type", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([
          Type.atom("a"),
          localPid,
          Type.improperList([Type.atom("a"), Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang monitor/3: badtype cause", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([Type.atom("a"), localPid, Type.list()]),
        "badtype",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid monitor type")]]),
      );
    });

    it("erlang monitor/3: bad item", () => {
      const stacktrace = erlangStacktrace(
        "monitor",
        Type.list([Type.atom("process"), Type.integer(1), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang monitor_node: arity instead of args", () => {
      const stacktrace = erlangStacktrace("monitor_node", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang monitor_node/2: bad node and flag", () => {
      const stacktrace = erlangStacktrace(
        "monitor_node",
        Type.list([Type.integer(1), Type.integer(2)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [
            Type.integer(2),
            Type.bitstring("not a boolean ('true' or 'false')"),
          ],
        ]),
      );
    });

    it("erlang monitor_node/2: bad flag", () => {
      const stacktrace = erlangStacktrace(
        "monitor_node",
        Type.list([Type.atom("a"), Type.integer(2)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not a boolean ('true' or 'false')"),
          ],
        ]),
      );
    });

    it("erlang monitor_node/2: bad flag with the notalive reason", () => {
      const stacktrace = erlangStacktrace(
        "monitor_node",
        Type.list([Type.atom("a@host"), Type.integer(2)]),
      );

      const result = format_error(Type.atom("notalive"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not a boolean ('true' or 'false')"),
          ],
        ]),
      );
    });

    it("erlang monitor_node/2: valid args", () => {
      const stacktrace = erlangStacktrace(
        "monitor_node",
        Type.list([Type.atom("a@host"), Type.boolean(true)]),
      );

      const result = format_error(Type.atom("notalive"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang monitor_node/3: bad node, flag and option", () => {
      const stacktrace = erlangStacktrace(
        "monitor_node",
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.list([Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [
            Type.integer(2),
            Type.bitstring("not a boolean ('true' or 'false')"),
          ],
          [Type.integer(3), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang monitor_node/3: bad option without the badopt cause", () => {
      const stacktrace = erlangStacktrace(
        "monitor_node",
        Type.list([
          Type.atom("a"),
          Type.boolean(true),
          Type.list([Type.atom("bad")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang monitor_node/3: options are not a list", () => {
      const stacktrace = erlangStacktrace(
        "monitor_node",
        Type.list([Type.atom("a"), Type.boolean(true), Type.atom("bad")]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("erlang monitor_node/3: options are an improper list", () => {
      const stacktrace = erlangStacktrace(
        "monitor_node",
        Type.list([
          Type.atom("a"),
          Type.boolean(true),
          Type.improperList([
            Type.atom("allow_passive_connect"),
            Type.atom("bad"),
          ]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang monitor_node/3: options are not a list, without the badopt cause", () => {
      const stacktrace = erlangStacktrace(
        "monitor_node",
        Type.list([Type.atom("a"), Type.boolean(true), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("erlang monitor_node/3: bad flag with the notalive reason", () => {
      const stacktrace = erlangStacktrace(
        "monitor_node",
        Type.list([Type.atom("a@host"), Type.integer(2), Type.list()]),
      );

      const result = format_error(Type.atom("notalive"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("not a boolean ('true' or 'false')"),
          ],
        ]),
      );
    });

    it("erlang monitor_node/3: valid args", () => {
      const stacktrace = erlangStacktrace(
        "monitor_node",
        Type.list([Type.atom("a@host"), Type.boolean(true), Type.list()]),
      );

      const result = format_error(Type.atom("notalive"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang monotonic_time: invalid time unit", () => {
      const stacktrace = erlangStacktrace(
        "monotonic_time",
        Type.list([Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid time unit")]]),
      );
    });

    it("erlang node: arity instead of args", () => {
      const stacktrace = erlangStacktrace("node", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang node: not a pid", () => {
      const stacktrace = erlangStacktrace("node", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang nodes: arity instead of args", () => {
      const stacktrace = erlangStacktrace("nodes", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang nodes/1: invalid node type", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([Type.atom("abc")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a valid node type")]]),
      );
    });

    it("erlang nodes/1: invalid list of node types", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([Type.list([Type.atom("abc")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list of valid node types")],
        ]),
      );
    });

    it("erlang nodes/1: improper list", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([Type.improperList([Type.atom("this"), Type.atom("known")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list of valid node types")],
        ]),
      );
    });

    it("erlang nodes/1: not an atom or a list", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a valid node type or list of valid node types"),
          ],
        ]),
      );
    });

    it("erlang nodes/2: invalid type", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([Type.atom("abc"), Type.map()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a valid node type")]]),
      );
    });

    it("erlang nodes/2: list with an invalid type", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([
          Type.list([Type.atom("this"), Type.atom("abc")]),
          Type.map(),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list of valid node types")],
        ]),
      );
    });

    it("erlang nodes/2: list with an item that isn't an atom", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([Type.list([Type.integer(1)]), Type.map()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list of valid node types")],
        ]),
      );
    });

    it("erlang nodes/2: types not an atom or a list", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([Type.integer(1), Type.map()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("not a valid node type or list of valid node types"),
          ],
        ]),
      );
    });

    // Client-only, with no Elixir consistency twin - OTP raises a FunctionClauseError here.
    it("erlang nodes/2: improper list of valid types", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([
          Type.improperList([Type.atom("this"), Type.atom("known")]),
          Type.map(),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    // Client-only, with no Elixir consistency twin - OTP raises a FunctionClauseError here.
    it("erlang nodes/2: improper list with an invalid tail", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([
          Type.improperList([Type.atom("this"), Type.atom("abc")]),
          Type.map(),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    // Client-only, with no Elixir consistency twin - OTP raises a FunctionClauseError here.
    it("erlang nodes/2: improper list of valid types, options not a map", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([
          Type.improperList([Type.atom("this"), Type.atom("known")]),
          Type.integer(1),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang nodes/2: improper list with an invalid type before the tail", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([
          Type.improperList([Type.atom("abc"), Type.atom("this")]),
          Type.map(),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list of valid node types")],
        ]),
      );
    });

    it("erlang nodes/2: improper list with an invalid type before the tail, options not a map", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([
          Type.improperList([Type.atom("abc"), Type.atom("this")]),
          Type.integer(1),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list of valid node types")],
          [Type.integer(2), Type.bitstring("not a map")],
        ]),
      );
    });

    it("erlang nodes/2: options not a map", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([Type.atom("this"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a map")]]),
      );
    });

    it("erlang nodes/2: unknown option", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([
          Type.atom("this"),
          Type.map([[Type.atom("abc"), Type.boolean(true)]]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid options in map")]]),
      );
    });

    it("erlang nodes/2: unknown option next to a valid one", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([
          Type.atom("this"),
          Type.map([
            [Type.atom("abc"), Type.boolean(true)],
            [Type.atom("node_type"), Type.boolean(true)],
          ]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid options in map")]]),
      );
    });

    it("erlang nodes/2: option key not an atom", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([
          Type.atom("this"),
          Type.map([[Type.integer(1), Type.boolean(true)]]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid options in map")]]),
      );
    });

    it("erlang nodes/2: option value not a boolean", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([
          Type.atom("this"),
          Type.map([[Type.atom("node_type"), Type.integer(1)]]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid options in map")]]),
      );
    });

    it("erlang nodes/2: invalid type, options not a map", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([Type.atom("abc"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid node type")],
          [Type.integer(2), Type.bitstring("not a map")],
        ]),
      );
    });

    it("erlang nodes/2: list with an invalid type, unknown option", () => {
      const stacktrace = erlangStacktrace(
        "nodes",
        Type.list([
          Type.list([Type.atom("abc")]),
          Type.map([[Type.atom("abc"), Type.boolean(true)]]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a list of valid node types")],
          [Type.integer(2), Type.bitstring("invalid options in map")],
        ]),
      );
    });

    it("erlang open_port: arity instead of args", () => {
      const stacktrace = erlangStacktrace("open_port", Type.integer(2));
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang open_port: badopt cause, name is a tuple", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([
          Type.tuple([Type.atom("spawn"), Type.bitstring("a")]),
          Type.list([Type.atom("b")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang open_port: badopt cause, name is not a tuple", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([Type.atom("a"), Type.list([Type.atom("b")])]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a tuple")],
          [Type.integer(2), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang open_port: no args option", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([
          Type.tuple([Type.atom("spawn"), Type.bitstring("a")]),
          Type.list([Type.atom("eof")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid port name")]]),
      );
    });

    it("erlang open_port: reason other than badarg", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([
          Type.tuple([Type.atom("spawn_executable"), Type.bitstring("a")]),
          Type.list(),
        ]),
      );

      const result = format_error(Type.atom("enoent"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid port name")]]),
      );
    });

    it("erlang open_port: args option and spawn_executable", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([
          Type.tuple([Type.atom("spawn_executable"), Type.bitstring("a")]),
          Type.list([Type.tuple([Type.atom("args"), Type.list()])]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid port name")]]),
      );
    });

    it("erlang open_port: args option and another kind of name", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([
          Type.tuple([Type.atom("spawn"), Type.bitstring("a")]),
          Type.list([
            Type.atom("eof"),
            Type.tuple([Type.atom("args"), Type.list()]),
          ]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("must be spawn_executable")],
        ]),
      );
    });

    it("erlang open_port: args option and an empty name tuple", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([
          Type.tuple([]),
          Type.list([Type.tuple([Type.atom("args"), Type.list()])]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid port name")]]),
      );
    });

    it("erlang open_port: args in a tuple with one element", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([
          Type.tuple([Type.atom("spawn"), Type.bitstring("a")]),
          Type.list([Type.tuple([Type.atom("args")])]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("must be spawn_executable")],
        ]),
      );
    });

    it("erlang open_port: args not as the first element of a tuple", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([
          Type.tuple([Type.atom("spawn"), Type.bitstring("a")]),
          Type.list([
            Type.atom("args"),
            Type.tuple([]),
            Type.tuple([Type.atom("b"), Type.atom("args")]),
          ]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid port name")]]),
      );
    });

    it("erlang open_port: improper list of options with args", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([
          Type.tuple([Type.atom("spawn"), Type.bitstring("a")]),
          Type.improperList([
            Type.tuple([Type.atom("args"), Type.list()]),
            Type.atom("b"),
          ]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("must be spawn_executable")],
        ]),
      );
    });

    // Client-only, with no Elixir consistency twin - OTP raises here.
    it("erlang open_port: improper list of options without args", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([
          Type.tuple([Type.atom("spawn"), Type.bitstring("a")]),
          Type.improperList([
            Type.atom("eof"),
            Type.tuple([Type.atom("args"), Type.list()]),
          ]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    // Client-only, with no Elixir consistency twin - OTP raises here.
    it("erlang open_port: options are not a list", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([
          Type.tuple([Type.atom("spawn"), Type.bitstring("a")]),
          Type.atom("b"),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    // Client-only, with no Elixir consistency twin - OTP raises here.
    it("erlang open_port: name is not a tuple", () => {
      const stacktrace = erlangStacktrace(
        "open_port",
        Type.list([Type.atom("a"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang phash: arity instead of args", () => {
      const stacktrace = erlangStacktrace("phash", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang phash: range not an integer", () => {
      const stacktrace = erlangStacktrace(
        "phash",
        Type.list([Type.atom("a"), Type.float(1.0)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang phash: range below 1", () => {
      const stacktrace = erlangStacktrace(
        "phash",
        Type.list([Type.atom("a"), Type.integer(0)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("erlang phash: range over 2^32", () => {
      const stacktrace = erlangStacktrace(
        "phash",
        Type.list([Type.atom("a"), Type.integer(2 ** 32 + 1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang phash: wrong arg count", () => {
      const stacktrace = erlangStacktrace("phash", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang phash2: arity instead of args", () => {
      const stacktrace = erlangStacktrace("phash2", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang phash2: range not an integer", () => {
      const stacktrace = erlangStacktrace(
        "phash2",
        Type.list([Type.atom("a"), Type.float(1.0)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang phash2: range below 1", () => {
      const stacktrace = erlangStacktrace(
        "phash2",
        Type.list([Type.atom("a"), Type.integer(0)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("erlang phash2: range over 2^32", () => {
      const stacktrace = erlangStacktrace(
        "phash2",
        Type.list([Type.atom("a"), Type.integer(2 ** 32 + 1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang phash2: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "phash2",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang pid_to_list: not a pid", () => {
      const stacktrace = erlangStacktrace(
        "pid_to_list",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang port_call: arity instead of args", () => {
      const stacktrace = erlangStacktrace("port_call", Type.integer(3));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_call: two args", () => {
      const stacktrace = erlangStacktrace(
        "port_call",
        Type.list([Type.integer(1), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_call: closed local port and the lowest operation", () => {
      const stacktrace = erlangStacktrace(
        "port_call",
        Type.list([localPort, Type.integer(0), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_call: closed local port and the highest operation", () => {
      const stacktrace = erlangStacktrace(
        "port_call",
        Type.list([localPort, Type.integer(4294967295), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_call: server node port and a negative operation", () => {
      const stacktrace = erlangStacktrace(
        "port_call",
        Type.list([remotePort, Type.integer(-1), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a local port")],
          [Type.integer(2), Type.bitstring("out of range")],
        ]),
      );
    });

    it("erlang port_call: not a port and a too large operation", () => {
      const stacktrace = erlangStacktrace(
        "port_call",
        Type.list([Type.integer(1), Type.integer(4294967296), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a port")],
          [Type.integer(2), Type.bitstring("out of range")],
        ]),
      );
    });

    it("erlang port_call: operation is not an integer", () => {
      const stacktrace = erlangStacktrace(
        "port_call",
        Type.list([localPort, Type.float(1.0), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang port_close: arity instead of args", () => {
      const stacktrace = erlangStacktrace("port_close", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_close: closed local port", () => {
      const stacktrace = erlangStacktrace("port_close", Type.list([localPort]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_close: atom", () => {
      const stacktrace = erlangStacktrace(
        "port_close",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_close: server node port", () => {
      const stacktrace = erlangStacktrace(
        "port_close",
        Type.list([remotePort]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a local port")]]),
      );
    });

    // Client-only: the BEAM compares only the node's name
    it("erlang port_close: client node port of another creation", () => {
      const stacktrace = erlangStacktrace(
        "port_close",
        Type.list([Type.port(ERTS.nodeTable.CLIENT_NODE, [5, 1])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a local port")]]),
      );
    });

    it("erlang port_close: not a port", () => {
      const stacktrace = erlangStacktrace(
        "port_close",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a port")]]),
      );
    });

    it("erlang port_command: arity instead of args", () => {
      const stacktrace = erlangStacktrace("port_command", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_command/2: closed local port and iodata", () => {
      const stacktrace = erlangStacktrace(
        "port_command",
        Type.list([
          localPort,
          Type.list([Type.bitstring("a"), Type.integer(98)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_command/2: server node port and not iodata", () => {
      const stacktrace = erlangStacktrace(
        "port_command",
        Type.list([remotePort, Type.list([Type.integer(256)])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a local port")],
          [Type.integer(2), Type.bitstring("not an iodata term")],
        ]),
      );
    });

    it("erlang port_command/3: badopt cause, unknown option", () => {
      const stacktrace = erlangStacktrace(
        "port_command",
        Type.list([
          Type.integer(1),
          Type.atom("a"),
          Type.list([Type.atom("b")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a port")],
          [Type.integer(2), Type.bitstring("not an iodata term")],
          [Type.integer(3), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang port_command/3: badopt cause, options are not a list", () => {
      const stacktrace = erlangStacktrace(
        "port_command",
        Type.list([localPort, Type.bitstring("a"), Type.atom("b")]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("erlang port_command/3: badopt cause, options are an improper list", () => {
      const stacktrace = erlangStacktrace(
        "port_command",
        Type.list([
          localPort,
          Type.bitstring("a"),
          Type.improperList([Type.atom("b"), Type.atom("c")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang port_command/3: no badopt cause", () => {
      const stacktrace = erlangStacktrace(
        "port_command",
        Type.list([
          Type.integer(1),
          Type.atom("a"),
          Type.list([Type.atom("b")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a port")],
          [Type.integer(2), Type.bitstring("not an iodata term")],
        ]),
      );
    });

    it("erlang port_connect: arity instead of args", () => {
      const stacktrace = erlangStacktrace("port_connect", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_connect: closed local port and local PID", () => {
      const stacktrace = erlangStacktrace(
        "port_connect",
        Type.list([localPort, localPid]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_connect: server node port and PID", () => {
      const stacktrace = erlangStacktrace(
        "port_connect",
        Type.list([remotePort, remotePid]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a local port")],
          [Type.integer(2), Type.bitstring("not a local pid")],
        ]),
      );
    });

    // Client-only: the BEAM compares only the node's name
    it("erlang port_connect: client node PID of another creation", () => {
      const stacktrace = erlangStacktrace(
        "port_connect",
        Type.list([localPort, Type.pid(ERTS.nodeTable.CLIENT_NODE, [5, 0, 1])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang port_connect: not a port and not a PID", () => {
      const stacktrace = erlangStacktrace(
        "port_connect",
        Type.list([Type.integer(1), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a port")],
          [Type.integer(2), Type.bitstring("not a pid")],
        ]),
      );
    });

    it("erlang port_control: arity instead of args", () => {
      const stacktrace = erlangStacktrace("port_control", Type.integer(3));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_control: closed local port, valid operation and iodata", () => {
      const stacktrace = erlangStacktrace(
        "port_control",
        Type.list([localPort, Type.integer(0), Type.bitstring("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_control: server node port, operation out of range and not iodata", () => {
      const stacktrace = erlangStacktrace(
        "port_control",
        Type.list([remotePort, Type.integer(-1), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a local port")],
          [Type.integer(2), Type.bitstring("out of range")],
          [Type.integer(3), Type.bitstring("not an iodata term")],
        ]),
      );
    });

    it("erlang port_control: not a port and the operation is not an integer", () => {
      const stacktrace = erlangStacktrace(
        "port_control",
        Type.list([Type.integer(1), Type.atom("a"), Type.bitstring("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a port")],
          [Type.integer(2), Type.bitstring("not an integer")],
        ]),
      );
    });

    it("erlang port_info: arity instead of args", () => {
      const stacktrace = erlangStacktrace("port_info", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang port_info/1: not a port", () => {
      const stacktrace = erlangStacktrace(
        "port_info",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a port")]]),
      );
    });

    it("erlang port_info/2: badtype cause", () => {
      const stacktrace = erlangStacktrace(
        "port_info",
        Type.list([Type.integer(1), Type.atom("id")]),
        "badtype",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a port")]]),
      );
    });

    it("erlang port_info/2: no badtype cause", () => {
      const stacktrace = erlangStacktrace(
        "port_info",
        Type.list([Type.integer(1), Type.atom("id")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a port")],
          [Type.integer(2), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang port_to_list: not a port", () => {
      const stacktrace = erlangStacktrace(
        "port_to_list",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a port")]]),
      );
    });

    it("erlang posixtime_to_universaltime: arity instead of args", () => {
      const stacktrace = erlangStacktrace(
        "posixtime_to_universaltime",
        Type.integer(1),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang posixtime_to_universaltime: not an integer", () => {
      const stacktrace = erlangStacktrace(
        "posixtime_to_universaltime",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang process_flag/2: invalid flag", () => {
      const stacktrace = erlangStacktrace(
        "process_flag",
        Type.list([Type.atom("a"), Type.boolean(true)]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid process flag")]]),
      );
    });

    it("erlang process_flag/2: invalid value", () => {
      const stacktrace = erlangStacktrace(
        "process_flag",
        Type.list([Type.atom("trap_exit"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("invalid value for this process flag"),
          ],
        ]),
      );
    });

    it("erlang process_flag/3: bad PID and flag with the badtype cause", () => {
      const stacktrace = erlangStacktrace(
        "process_flag",
        Type.list([Type.atom("a"), Type.atom("priority"), Type.atom("high")]),
        "badtype",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a pid")],
          [Type.integer(2), Type.bitstring("invalid process flag")],
        ]),
      );
    });

    it("erlang process_flag/3: dead process", () => {
      const stacktrace = erlangStacktrace(
        "process_flag",
        Type.list([localPid, Type.atom("save_calls"), Type.integer(1)]),
        "badtype",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("the pid does not refer to an existing process"),
          ],
        ]),
      );
    });

    it("erlang process_flag/3: invalid flag", () => {
      const stacktrace = erlangStacktrace(
        "process_flag",
        Type.list([localPid, Type.atom("priority"), Type.atom("high")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid process flag")]]),
      );
    });

    it("erlang process_flag/3: invalid value", () => {
      const stacktrace = erlangStacktrace(
        "process_flag",
        Type.list([localPid, Type.atom("save_calls"), Type.integer(-1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(3),
            Type.bitstring("invalid value for process flag 'save_calls'"),
          ],
        ]),
      );
    });

    it("erlang process_flag/3: process of another node", () => {
      const stacktrace = erlangStacktrace(
        "process_flag",
        Type.list([remotePid, Type.atom("save_calls"), Type.integer(1)]),
        "badtype",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang process_flag/3: process of another node without the badtype cause", () => {
      const stacktrace = erlangStacktrace(
        "process_flag",
        Type.list([remotePid, Type.atom("save_calls"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang process_info/1: not a PID", () => {
      const stacktrace = erlangStacktrace(
        "process_info",
        Type.list([Type.atom("a")]),
      );
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang process_info/1: PID of another node", () => {
      const stacktrace = erlangStacktrace(
        "process_info",
        Type.list([remotePid]),
      );
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang process_info/2: arity instead of args", () => {
      const stacktrace = erlangStacktrace("process_info", Type.integer(2));
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang process_info/2: invalid item", () => {
      const stacktrace = erlangStacktrace(
        "process_info",
        Type.list([ERTS.INIT_PID, Type.atom("a")]),
      );
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("invalid item or item list")],
        ]),
      );
    });

    it("erlang process_info/2: invalid item, another creation of the local node", () => {
      const stacktrace = erlangStacktrace(
        "process_info",
        Type.list([
          Type.pid(ERTS.nodeTable.CLIENT_NODE, [5, 0, 7]),
          Type.atom("a"),
        ]),
      );
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(2), Type.bitstring("invalid item or item list")],
        ]),
      );
    });

    it("erlang process_info/2: not a PID", () => {
      const stacktrace = erlangStacktrace(
        "process_info",
        Type.list([Type.atom("a"), Type.atom("a")]),
      );
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang process_info/2: PID of another node", () => {
      const stacktrace = erlangStacktrace(
        "process_info",
        Type.list([remotePid, Type.atom("a")]),
      );
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang process_info: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "process_info",
        Type.list([Type.atom("a"), Type.atom("a"), Type.atom("a")]),
      );
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang processes_next: arity instead of args", () => {
      const stacktrace = erlangStacktrace("processes_next", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang processes_next: invalid iterator", () => {
      const stacktrace = erlangStacktrace(
        "processes_next",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("invalid processes iterator")],
        ]),
      );
    });

    it("erlang processes_next: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "processes_next",
        Type.list([Type.atom("a"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang read_timer/1: not a reference", () => {
      const stacktrace = erlangStacktrace(
        "read_timer",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a reference")]]),
      );
    });

    it("erlang read_timer/2: bad option", () => {
      const stacktrace = erlangStacktrace(
        "read_timer",
        Type.list([ERTS.uniqueReference(), Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang read_timer/2: not a reference and options not a list", () => {
      const stacktrace = erlangStacktrace(
        "read_timer",
        Type.list([Type.atom("a"), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a reference")],
          [Type.integer(2), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang ref_to_list: not a reference", () => {
      const stacktrace = erlangStacktrace(
        "ref_to_list",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a reference")]]),
      );
    });

    it("erlang register: another creation of the local node", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([
          Type.atom("a"),
          Type.pid(ERTS.nodeTable.CLIENT_NODE, [0, 1, 1]),
        ]),
        "none",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("name is in use")]]),
      );
    });

    it("erlang register: arity instead of args", () => {
      const stacktrace = erlangStacktrace("register", Type.integer(2), "none");

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang register: both args invalid", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([Type.integer(1), Type.integer(2)]),
        "none",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not a pid or port")],
        ]),
      );
    });

    it("erlang register: name is undefined", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([Type.atom("undefined"), localPid]),
        "none",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("'undefined' is not a valid name")],
        ]),
      );
    });

    it("erlang register: name not an atom", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([Type.integer(1), localPid]),
        "none",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang register: no invalid args, PID", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([Type.atom("a"), localPid]),
        "none",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("name is in use")]]),
      );
    });

    it("erlang register: no invalid args, port", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([Type.atom("a"), localPort]),
        "none",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("name is in use")]]),
      );
    });

    it("erlang register: not a PID or a port", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([Type.atom("a"), Type.integer(1)]),
        "none",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a pid or port")]]),
      );
    });

    it("erlang register: notalive cause", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([Type.atom("a"), localPid]),
        "notalive",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("the pid does not refer to an existing process"),
          ],
        ]),
      );
    });

    it("erlang register: PID of another node", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([Type.atom("a"), remotePid]),
        "none",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang register: port of another node", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([Type.atom("a"), remotePort]),
        "none",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a local port")]]),
      );
    });

    it("erlang register: registered_name cause", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([Type.atom("a"), localPid]),
        "registered_name",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("this process or port already has a name"),
          ],
        ]),
      );
    });

    it("erlang register: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "register",
        Type.list([Type.atom("a")]),
        "registered_name",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang resume_process: another creation of the local node", () => {
      const stacktrace = erlangStacktrace(
        "resume_process",
        Type.list([
          Type.pid(ERTS.nodeTable.CLIENT_NODE, [
            0,
            0,
            ERTS.nodeTable.clientCreation + 1,
          ]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("process is not suspended or is not alive"),
          ],
        ]),
      );
    });

    it("erlang resume_process: arity instead of args", () => {
      const stacktrace = erlangStacktrace("resume_process", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang resume_process: local PID", () => {
      const stacktrace = erlangStacktrace(
        "resume_process",
        Type.list([localPid]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("process is not suspended or is not alive"),
          ],
        ]),
      );
    });

    it("erlang resume_process: not a PID", () => {
      const stacktrace = erlangStacktrace(
        "resume_process",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang resume_process: PID of another node", () => {
      const stacktrace = erlangStacktrace(
        "resume_process",
        Type.list([remotePid]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang round: not a number", () => {
      const stacktrace = erlangStacktrace("round", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a number")]]),
      );
    });

    it("erlang send: invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "send",
        Type.list([Type.integer(1), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid destination")]]),
      );
    });

    it("erlang send: arity instead of args", () => {
      const stacktrace = erlangStacktrace("send", Type.integer(3));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang send/3: invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "send",
        Type.list([Type.integer(1), Type.atom("a"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid destination")]]),
      );
    });

    it("erlang send/3: bad option next to an invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "send",
        Type.list([
          Type.integer(1),
          Type.atom("a"),
          Type.list([Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang send/3: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "send",
        Type.list([Type.integer(1), Type.atom("a"), Type.atom("a")]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("erlang send/3: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "send",
        Type.list([
          Type.integer(1),
          Type.atom("a"),
          Type.improperList([Type.atom("a"), Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang send_nosuspend: arity instead of args", () => {
      const stacktrace = erlangStacktrace("send_nosuspend", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang send_nosuspend/2: invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "send_nosuspend",
        Type.list([Type.integer(1), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid destination")]]),
      );
    });

    it("erlang send_nosuspend/3: bad option next to an invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "send_nosuspend",
        Type.list([
          Type.integer(1),
          Type.atom("a"),
          Type.list([Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang send_nosuspend/3: invalid destination", () => {
      const stacktrace = erlangStacktrace(
        "send_nosuspend",
        Type.list([Type.integer(1), Type.atom("a"), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid destination")]]),
      );
    });

    it("erlang send_nosuspend/3: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "send_nosuspend",
        Type.list([Type.integer(1), Type.atom("a"), Type.atom("a")]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("erlang send_nosuspend/3: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "send_nosuspend",
        Type.list([
          Type.integer(1),
          Type.atom("a"),
          Type.improperList([Type.atom("a"), Type.atom("a")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang send_nosuspend: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "send_nosuspend",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang send_after: arity instead of args", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.integer(3),
        "time",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map([]));
    });

    it("erlang send_after/3: time not an integer", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.list([Type.atom("a"), ERTS.INIT_PID, Type.atom("m")]),
        "time",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an integer")]]),
      );
    });

    it("erlang send_after/3: negative time", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.list([Type.integer(-1), ERTS.INIT_PID, Type.atom("m")]),
        "time",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("out of range")]]),
      );
    });

    it("erlang send_after/3: time past the end of the clock", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.list([Type.integer(1), ERTS.INIT_PID, Type.atom("m")]),
        "time",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("exceeds the maximum supported time value"),
          ],
        ]),
      );
    });

    it("erlang send_after/3: PID of another node", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.list([
          Type.integer(1),
          Type.pid("my_node@my_host", [1, 0, 0]),
          Type.atom("m"),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang send_after/3: destination not a PID or an atom", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.list([Type.integer(1), Type.integer(2), Type.atom("m")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a pid or an atom")]]),
      );
    });

    it("erlang send_after/3: no invalid args", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.list([Type.integer(1), Type.atom("a"), Type.atom("m")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map([]));
    });

    it("erlang send_after/4: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.list([
          Type.integer(1),
          ERTS.INIT_PID,
          Type.atom("m"),
          Type.atom("bad"),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a list")]]),
      );
    });

    it("erlang send_after/4: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.list([
          Type.integer(1),
          ERTS.INIT_PID,
          Type.atom("m"),
          Type.improperList([Type.integer(1), Type.integer(2)]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang send_after/4: bad option", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.list([
          Type.integer(1),
          ERTS.INIT_PID,
          Type.atom("m"),
          Type.list([Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang send_after/4: all args bad", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.list([
          Type.integer(-1),
          Type.integer(2),
          Type.atom("m"),
          Type.list([Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("out of range")],
          [Type.integer(2), Type.bitstring("not a pid or an atom")],
          [Type.integer(3), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang send_after/4: options not blamed for another cause", () => {
      const stacktrace = erlangStacktrace(
        "send_after",
        Type.list([
          Type.integer(1),
          ERTS.INIT_PID,
          Type.atom("m"),
          Type.list([]),
        ]),
        "time",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("exceeds the maximum supported time value"),
          ],
        ]),
      );
    });

    it("erlang set_cookie: arity instead of args", () => {
      const stacktrace = erlangStacktrace("set_cookie", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang set_cookie/1: cookie not an atom", () => {
      const stacktrace = erlangStacktrace(
        "set_cookie",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang set_cookie/2: bad node and cookie", () => {
      const stacktrace = erlangStacktrace(
        "set_cookie",
        Type.list([Type.integer(1), Type.integer(2)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
        ]),
      );
    });

    it("erlang set_cookie/2: local node", () => {
      const stacktrace = erlangStacktrace(
        "set_cookie",
        Type.list([Type.atom(ERTS.nodeTable.CLIENT_NODE), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("the node name is not part of a distributed system"),
          ],
        ]),
      );
    });

    // On the server it's the local node's name, so the "local node" test there covers it
    it("erlang set_cookie/2: nonode@nohost", () => {
      const stacktrace = erlangStacktrace(
        "set_cookie",
        Type.list([Type.atom("nonode@nohost"), Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("the node name is not part of a distributed system"),
          ],
        ]),
      );
    });

    it("erlang setelement delegates to the element clause", () => {
      const stacktrace = erlangStacktrace(
        "setelement",
        Type.list([
          Type.integer(0),
          Type.tuple([Type.atom("a")]),
          Type.atom("x"),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("out of range")]]),
      );
    });

    it("erlang size: arity instead of args", () => {
      const stacktrace = erlangStacktrace("size", Type.integer(1));
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang size: not a tuple or a bitstring", () => {
      const stacktrace = erlangStacktrace("size", Type.list([Type.atom("a")]));
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not tuple or binary")]]),
      );
    });

    it("erlang spawn/1: not a fun", () => {
      const stacktrace = erlangStacktrace(
        "spawn",
        Type.list([Type.integer(1)]),
      );
      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a fun")]]),
      );
    });

    it("erlang spawn/3: bad module, function and args", () => {
      const stacktrace = erlangStacktrace(
        "spawn",
        Type.list([Type.integer(1), Type.integer(2), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn/2: bad node and not a fun", () => {
      const stacktrace = erlangStacktrace(
        "spawn",
        Type.list([Type.integer(1), Type.integer(2)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not a fun")],
        ]),
      );
    });

    it("erlang spawn/4: bad node, module, function and args", () => {
      const stacktrace = erlangStacktrace(
        "spawn",
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
          Type.atom("bad"),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not an atom")],
          [Type.integer(4), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn_link/1: not a fun", () => {
      const stacktrace = erlangStacktrace(
        "spawn_link",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a fun")]]),
      );
    });

    it("erlang spawn_link/2: bad node and not a fun", () => {
      const stacktrace = erlangStacktrace(
        "spawn_link",
        Type.list([Type.integer(1), Type.integer(2)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not a fun")],
        ]),
      );
    });

    it("erlang spawn_link/2: a fun", () => {
      const stacktrace = erlangStacktrace(
        "spawn_link",
        Type.list([Type.integer(1), clauseFunFixture(0, [], contextFixture())]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang spawn_link/3: bad module, function and args", () => {
      const stacktrace = erlangStacktrace(
        "spawn_link",
        Type.list([Type.integer(1), Type.integer(2), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn_link/4: bad node, module, function and args", () => {
      const stacktrace = erlangStacktrace(
        "spawn_link",
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
          Type.improperList([Type.integer(1), Type.integer(2)]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not an atom")],
          [Type.integer(4), Type.bitstring("not a proper list")],
        ]),
      );
    });

    it("erlang spawn_monitor/1: not a fun", () => {
      const stacktrace = erlangStacktrace(
        "spawn_monitor",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a fun")]]),
      );
    });

    it("erlang spawn_monitor/2: bad node and not a fun", () => {
      const stacktrace = erlangStacktrace(
        "spawn_monitor",
        Type.list([Type.integer(1), Type.integer(2)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not a fun")],
        ]),
      );
    });

    it("erlang spawn_monitor/3: bad module, function and args", () => {
      const stacktrace = erlangStacktrace(
        "spawn_monitor",
        Type.list([Type.integer(1), Type.integer(2), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn_monitor/4: bad node, module, function and args", () => {
      const stacktrace = erlangStacktrace(
        "spawn_monitor",
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
          Type.atom("bad"),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not an atom")],
          [Type.integer(4), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn_opt/2: not a fun", () => {
      const stacktrace = erlangStacktrace(
        "spawn_opt",
        Type.list([Type.integer(1), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a fun")]]),
      );
    });

    it("erlang spawn_opt/2: bad option", () => {
      const stacktrace = erlangStacktrace(
        "spawn_opt",
        Type.list([
          clauseFunFixture(0, [], contextFixture()),
          Type.list([Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid spawn option")]]),
      );
    });

    it("erlang spawn_opt/3: bad node, not a fun and options not a list", () => {
      const stacktrace = erlangStacktrace(
        "spawn_opt",
        Type.list([Type.integer(1), Type.integer(2), Type.atom("bad")]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not a fun")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn_opt/4: bad module, function and args", () => {
      const stacktrace = erlangStacktrace(
        "spawn_opt",
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.atom("bad"),
          Type.list([Type.atom("bad")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn_opt/4: bad option", () => {
      const stacktrace = erlangStacktrace(
        "spawn_opt",
        Type.list([
          Type.atom("m"),
          Type.atom("f"),
          Type.list(),
          Type.list([Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(4), Type.bitstring("invalid spawn option")]]),
      );
    });

    it("erlang spawn_opt/4: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "spawn_opt",
        Type.list([
          Type.atom("m"),
          Type.atom("f"),
          Type.list(),
          Type.improperList([Type.atom("link"), Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(4), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang spawn_opt/5: all args bad", () => {
      const stacktrace = erlangStacktrace(
        "spawn_opt",
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
          Type.atom("bad"),
          Type.atom("bad"),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not an atom")],
          [Type.integer(4), Type.bitstring("not a list")],
          [Type.integer(5), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn_opt: arity instead of args", () => {
      const stacktrace = erlangStacktrace("spawn_opt", Type.integer(4));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang spawn_request/1: not a fun", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a fun")]]),
      );
    });

    it("erlang spawn_request/2: a fun and a bad option", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([
          clauseFunFixture(0, [], contextFixture()),
          Type.list([Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang spawn_request/2: a fun and no cause", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([clauseFunFixture(0, [], contextFixture()), Type.list()]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang spawn_request/2: bad node", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([Type.integer(1), clauseFunFixture(0, [], contextFixture())]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang spawn_request/2: a node and not a fun", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([Type.atom("n"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a fun")]]),
      );
    });

    it("erlang spawn_request/2: neither a fun nor a node", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([Type.integer(1), Type.integer(2)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a fun or an atom")]]),
      );
    });

    it("erlang spawn_request/3: a fun, bad node and bad option", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([
          Type.integer(1),
          clauseFunFixture(0, [], contextFixture()),
          Type.list([Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang spawn_request/3: a fun and options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([
          Type.atom("n"),
          clauseFunFixture(0, [], contextFixture()),
          Type.improperList([Type.atom("link"), Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang spawn_request/3: a fun and no cause", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([
          Type.integer(1),
          clauseFunFixture(0, [], contextFixture()),
          Type.list([Type.atom("bad")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang spawn_request/3: bad module, function and args", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([Type.integer(1), Type.integer(2), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn_request/4: bad node, module and args", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.atom("f"),
          Type.atom("bad"),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(4), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn_request/4: bad module, function, args and option", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
          Type.list([Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not a list")],
          [Type.integer(4), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang spawn_request/4: bad module, function and args, and no cause", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
          Type.list([Type.atom("bad")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn_request/5: bad node, module, function, args and option", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
          Type.atom("bad"),
          Type.list([Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not an atom")],
          [Type.integer(4), Type.bitstring("not a list")],
          [Type.integer(5), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang spawn_request/5: bad node, module, function and args, and no cause", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request",
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
          Type.atom("bad"),
          Type.list([Type.atom("bad")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not an atom")],
          [Type.integer(2), Type.bitstring("not an atom")],
          [Type.integer(3), Type.bitstring("not an atom")],
          [Type.integer(4), Type.bitstring("not a list")],
        ]),
      );
    });

    it("erlang spawn_request: arity instead of args", () => {
      const stacktrace = erlangStacktrace("spawn_request", Type.integer(3));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang spawn_request_abandon/1: not a reference", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request_abandon",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a reference")]]),
      );
    });

    it("erlang spawn_request_abandon: arity instead of args", () => {
      const stacktrace = erlangStacktrace(
        "spawn_request_abandon",
        Type.integer(1),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang split_binary: bad args", () => {
      const stacktrace = erlangStacktrace(
        "split_binary",
        Type.list([Type.atom("a"), Type.integer(-1)]),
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

    it("erlang split_binary: position out of range", () => {
      const stacktrace = erlangStacktrace(
        "split_binary",
        Type.list([Type.bitstring("abc"), Type.integer(5)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("out of range")]]),
      );
    });

    it("erlang start_timer/3: bad time and destination", () => {
      const stacktrace = erlangStacktrace(
        "start_timer",
        Type.list([Type.integer(1), Type.integer(2), Type.atom("m")]),
        "time",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("exceeds the maximum supported time value"),
          ],
          [Type.integer(2), Type.bitstring("not a pid or an atom")],
        ]),
      );
    });

    it("erlang start_timer/4: bad option", () => {
      const stacktrace = erlangStacktrace(
        "start_timer",
        Type.list([
          Type.integer(1),
          ERTS.INIT_PID,
          Type.atom("m"),
          Type.list([Type.atom("bad")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang suspend_process/1: another creation of the local node", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([
          Type.pid(ERTS.nodeTable.CLIENT_NODE, [
            0,
            0,
            ERTS.nodeTable.clientCreation + 1,
          ]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("the pid does not refer to an existing process"),
          ],
        ]),
      );
    });

    it("erlang suspend_process/1: not a PID", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang suspend_process/1: PID of another node", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([remotePid]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a local pid")]]),
      );
    });

    it("erlang suspend_process/1: PID of another process", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([localPid]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("the pid does not refer to an existing process"),
          ],
        ]),
      );
    });

    it("erlang suspend_process/1: PID of the caller", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([ERTS.INIT_PID]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("the pid refers to the current process"),
          ],
        ]),
      );
    });

    it("erlang suspend_process/2: another creation of the local node", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([
          Type.pid(ERTS.nodeTable.CLIENT_NODE, [
            0,
            0,
            ERTS.nodeTable.clientCreation + 1,
          ]),
          Type.list(),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("the pid does not refer to an existing process"),
          ],
        ]),
      );
    });

    it("erlang suspend_process/2: bad option", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([localPid, Type.list([Type.atom("bad")])]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang suspend_process/2: bad option next to an invalid PID", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([remotePid, Type.list([Type.atom("bad")])]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a local pid")],
          [Type.integer(2), Type.bitstring("invalid option in list")],
        ]),
      );
    });

    it("erlang suspend_process/2: not a PID", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([Type.atom("a"), Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang suspend_process/2: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([localPid, Type.atom("a")]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a list")]]),
      );
    });

    it("erlang suspend_process/2: options not a proper list", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([
          localPid,
          Type.improperList([Type.atom("a"), Type.atom("b")]),
        ]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang suspend_process/2: PID of the caller", () => {
      const stacktrace = erlangStacktrace(
        "suspend_process",
        Type.list([ERTS.INIT_PID, Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("the pid refers to the current process"),
          ],
        ]),
      );
    });

    it("erlang suspend_process: arity instead of args", () => {
      const stacktrace = erlangStacktrace("suspend_process", Type.integer(2));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang system_flag: invalid flag", () => {
      const stacktrace = erlangStacktrace(
        "system_flag",
        Type.list([Type.atom("bad"), Type.integer(1)]),
        "badopt",
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid system flag")]]),
      );
    });

    it("erlang system_flag: invalid value", () => {
      const stacktrace = erlangStacktrace(
        "system_flag",
        Type.list([Type.atom("backtrace_depth"), Type.integer(-1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(2),
            Type.bitstring("invalid value for this system flag"),
          ],
        ]),
      );
    });

    it("erlang system_info: invalid item", () => {
      const stacktrace = erlangStacktrace(
        "system_info",
        Type.list([Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("invalid system info item")],
        ]),
      );
    });

    it("erlang system_monitor: arity instead of args", () => {
      const stacktrace = erlangStacktrace("system_monitor", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang system_monitor/1: invalid item", () => {
      const stacktrace = erlangStacktrace(
        "system_monitor",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("invalid system monitor item")],
        ]),
      );
    });

    it("erlang system_time: invalid time unit", () => {
      const stacktrace = erlangStacktrace(
        "system_time",
        Type.list([Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid time unit")]]),
      );
    });

    it("erlang term_to_binary/2: bad option", () => {
      const stacktrace = erlangStacktrace(
        "term_to_binary",
        Type.list([Type.integer(1), Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang term_to_binary/2: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "term_to_binary",
        Type.list([Type.integer(1), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a list")]]),
      );
    });

    it("erlang term_to_binary/2: improper options", () => {
      const stacktrace = erlangStacktrace(
        "term_to_binary",
        Type.list([
          Type.integer(1),
          Type.improperList([Type.atom("a"), Type.atom("b")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang term_to_iovec/2: bad option", () => {
      const stacktrace = erlangStacktrace(
        "term_to_iovec",
        Type.list([Type.integer(1), Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("invalid option in list")]]),
      );
    });

    it("erlang term_to_iovec/2: options not a list", () => {
      const stacktrace = erlangStacktrace(
        "term_to_iovec",
        Type.list([Type.integer(1), Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a list")]]),
      );
    });

    it("erlang term_to_iovec/2: improper options", () => {
      const stacktrace = erlangStacktrace(
        "term_to_iovec",
        Type.list([
          Type.integer(1),
          Type.improperList([Type.atom("a"), Type.atom("b")]),
        ]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("not a proper list")]]),
      );
    });

    it("erlang time_offset: invalid time unit", () => {
      const stacktrace = erlangStacktrace(
        "time_offset",
        Type.list([Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid time unit")]]),
      );
    });

    it("erlang tl: not a nonempty list", () => {
      const stacktrace = erlangStacktrace("tl", Type.list([Type.list()]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a nonempty list")]]),
      );
    });

    it("erlang trunc: not a number", () => {
      const stacktrace = erlangStacktrace("trunc", Type.list([Type.atom("a")]));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a number")]]),
      );
    });

    it("erlang tuple_size: not a tuple", () => {
      const stacktrace = erlangStacktrace(
        "tuple_size",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a tuple")]]),
      );
    });

    it("erlang unalias: not a reference", () => {
      const stacktrace = erlangStacktrace(
        "unalias",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a reference")]]),
      );
    });

    it("erlang unique_integer: not a list", () => {
      const stacktrace = erlangStacktrace(
        "unique_integer",
        Type.list([Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a list")]]),
      );
    });

    it("erlang unique_integer: invalid modifier", () => {
      const stacktrace = erlangStacktrace(
        "unique_integer",
        Type.list([Type.list([Type.atom("bad")])]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("invalid modifier")]]),
      );
    });

    it("erlang universaltime_to_localtime: arity instead of args", () => {
      const stacktrace = erlangStacktrace(
        "universaltime_to_localtime",
        Type.integer(1),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang universaltime_to_localtime: not a valid universal time", () => {
      const stacktrace = erlangStacktrace(
        "universaltime_to_localtime",
        Type.list([Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid universal time")],
        ]),
      );
    });

    it("erlang universaltime_to_posixtime: arity instead of args", () => {
      const stacktrace = erlangStacktrace(
        "universaltime_to_posixtime",
        Type.integer(1),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang universaltime_to_posixtime: not a valid universal time", () => {
      const stacktrace = erlangStacktrace(
        "universaltime_to_posixtime",
        Type.list([Type.atom("bad")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("not a valid universal time")],
        ]),
      );
    });

    it("erlang unlink: not a pid", () => {
      const stacktrace = erlangStacktrace(
        "unlink",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang unregister: arity instead of args", () => {
      const stacktrace = erlangStacktrace("unregister", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang unregister: unused name", () => {
      const stacktrace = erlangStacktrace(
        "unregister",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not a pid")]]),
      );
    });

    it("erlang unregister: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "unregister",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang whereis: arity instead of args", () => {
      const stacktrace = erlangStacktrace("whereis", Type.integer(1));

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("erlang whereis: not an atom", () => {
      const stacktrace = erlangStacktrace(
        "whereis",
        Type.list([Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(1), Type.bitstring("not an atom")]]),
      );
    });

    it("erlang whereis: wrong arg count", () => {
      const stacktrace = erlangStacktrace(
        "whereis",
        Type.list([Type.atom("a"), Type.atom("b")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("persistent_term get: missing key", () => {
      const stacktrace = persistentTermStacktrace(
        "get",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("no persistent term stored with this key"),
          ],
        ]),
      );
    });

    it("persistent_term get: missing key with a system_limit reason", () => {
      const stacktrace = persistentTermStacktrace(
        "get",
        Type.list([Type.atom("a")]),
      );

      const result = format_error(Type.atom("system_limit"), stacktrace);

      assert.deepStrictEqual(
        result,
        Type.map([
          [
            Type.integer(1),
            Type.bitstring("no persistent term stored with this key"),
          ],
        ]),
      );
    });

    // Client-only, with no Elixir consistency twin - OTP raises a FunctionClauseError here.
    it("persistent_term put_new: no formatter clause", () => {
      const stacktrace = persistentTermStacktrace(
        "put_new",
        Type.list([Type.atom("a"), Type.integer(1)]),
      );

      const result = format_error(Type.atom("badarg"), stacktrace);

      assert.deepStrictEqual(result, Type.map());
    });

    it("raises FunctionClauseError when the stacktrace is empty", () => {
      const stacktrace = Type.list();

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_erts_errors.format_error/2", [
          Type.atom("badarg"),
          stacktrace,
        ]),
      );
    });

    it("raises FunctionClauseError when the top frame is not a 4-tuple", () => {
      const stacktrace = Type.list([Type.tuple([Type.atom("erlang")])]);

      assertBoxedError(
        () => format_error(Type.atom("badarg"), stacktrace),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erl_erts_errors.format_error/2", [
          Type.atom("badarg"),
          stacktrace,
        ]),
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
          module: "erl_erts_errors",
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
