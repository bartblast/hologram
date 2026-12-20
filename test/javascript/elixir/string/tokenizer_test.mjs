"use strict";

import {
  assert,
  assertBoxedError,
  defineRuntimeGlobals,
} from "../../support/helpers.mjs";

import {runsLiteral} from "../../support/unicode_runs.mjs";

import CallStack from "../../../../assets/js/erts/call_stack.mjs";
import Elixir_String_Tokenizer from "../../../../assets/js/elixir/string/tokenizer.mjs";
import ERTS from "../../../../assets/js/erts.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// The server's answers about the characters the tests use.
ERTS.unicodeLiterals = {
  identifiers: {
    classes: runsLiteral([
      [0xb7, 0xb7, "continue"],
      [0xe9, 0xe9, "start"],
      [0x0301, 0x0301, "continue"],
      [0x03a9, 0x03a9, "atom"],
      [0x03bc, 0x03bc, "start"],
      [0x0431, 0x0431, "start"],
      [0x65e5, 0x65e5, "start"],
      [0x672c, 0x672c, "start"],
      [0x72d0, 0x72d0, "start"],
      [0x8a9e, 0x8a9e, "start"],
      [0x11301, 0x11301, "continue"],
    ]),
    names:
      "Latin,Avestan,Carian,Coptic,Cyrillic,Duployan,Elbasan,Georgian,Glagolitic,Gothic,Grantha,Greek,Gunjala_Gondi,Han,Han with Bopomofo,Japanese,Korean,Lydian,Mahajani,Old_Permic,Shavian,Tamil",
    normalizations: [[0xb5, 0x03bc]],
    scripts: runsLiteral([
      // All the names but Cyrillic, Grantha and Tamil.
      [0xb7, 0xb7, "abcdfghijlmnopqrstu"],
      // Every script.
      [0x03bc, 0x03bc, ""],
    ]),
  },
};

// Mirrors the clause heads the compiler emits for the ported function, which
// the runtime script registers when the bundle loads.
Interpreter.defineFunctionClauseHeads(
  "String.Tokenizer",
  "tokenize",
  1,
  "public",
  [
    {
      params: (_context) => [
        Type.consPattern(
          Type.variablePattern("head_0"),
          Type.variablePattern("tail_1"),
        ),
      ],
      guards: [],
      blame: {params: ["[head | tail]"], guards: []},
    },
    {
      params: (_context) => [Type.list()],
      guards: [],
      blame: {params: ["[]"], guards: []},
    },
  ],
);

const continueClauseHead = (pattern, source) => ({
  params: (_context) => [
    pattern,
    ...["acc", "length", "ascii_letters?", "scriptset", "special"].map(
      (name, index) => Type.variablePattern(`${name}_${index}`),
    ),
  ],
  guards: [],
  blame: {
    params: [source, "acc", "length", "ascii_letters?", "scriptset", "special"],
    guards: [],
  },
});

Interpreter.defineFunctionClauseHeads(
  "String.Tokenizer",
  "continue",
  6,
  "private",
  [
    ...[33, 63, 64].map((codePoint) =>
      continueClauseHead(
        Type.consPattern(Type.integer(codePoint), Type.variablePattern("tail")),
        `[${codePoint} | tail]`,
      ),
    ),
    continueClauseHead(
      Type.consPattern(
        Type.variablePattern("head"),
        Type.variablePattern("tail"),
      ),
      "[head | tail] = list",
    ),
    continueClauseHead(Type.list(), "[]"),
  ],
);

const tokenize = (codePoints) =>
  Elixir_String_Tokenizer["tokenize/1"](
    Type.list(codePoints.map((codePoint) => Type.integer(codePoint))),
  );

const tokenizeImproperTerms = (terms) =>
  Elixir_String_Tokenizer["tokenize/1"](Type.improperList(terms));

const tokenizeTerms = (terms) =>
  Elixir_String_Tokenizer["tokenize/1"](Type.list(terms));

const codePoints = (text) => Array.from(text).map((c) => c.codePointAt(0));

const charlist = (text) => Type.list(codePoints(text).map(Type.integer));

const success = (kind, acc, rest, length, asciiLetters, special) =>
  Type.tuple([
    Type.atom(kind),
    charlist(acc),
    charlist(rest),
    Type.integer(length),
    Type.boolean(asciiLetters),
    Type.list(special.map(Type.atom)),
  ]);

const assertMixedScript = (codePoints, text, lines) =>
  assert.deepStrictEqual(
    tokenize(codePoints),
    Type.tuple([
      Type.atom("error"),
      Type.tuple([
        Type.atom("mixed_script"),
        charlist(text),
        Type.tuple([
          charlist("invalid mixed-script identifier found: "),
          charlist(
            `\n\nMixed-script identifiers are not supported for security reasons. '${text}' is made of the following scripts:\n\n${lines.join("\n")}\n\nCharacters in identifiers from different scripts must be separated by underscore (_).\n`,
          ),
        ]),
      ]),
    ]),
  );

const assertNoContinueClause = (terms, args) =>
  assertBoxedError(
    () => tokenizeImproperTerms(terms),
    "FunctionClauseError",
    `no function clause matching in String.Tokenizer.continue/6\n\nThe following arguments were given to String.Tokenizer.continue/6:\n\n${args
      .map((arg, index) => `    # ${index + 1}\n    ${arg}\n\n`)
      .join(
        "",
      )}Attempted function clauses (showing 5 out of 5):\n\n    defp continue(-[33 | tail]-, acc, length, ascii_letters?, scriptset, special)\n    defp continue(-[63 | tail]-, acc, length, ascii_letters?, scriptset, special)\n    defp continue(-[64 | tail]-, acc, length, ascii_letters?, scriptset, special)\n    defp continue(-[head | tail] = list-, acc, length, ascii_letters?, scriptset, special)\n    defp continue(-[]-, acc, length, ascii_letters?, scriptset, special)\n`,
  );

// Runs tokenize/1 as a call from my_fun/0 and returns the error's frames, without their locations.
const stacktraceFrames = (list) => {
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
    module: "String.Tokenizer",
    function: "tokenize",
    arityOrArgs: 1,
  });

  try {
    Elixir_String_Tokenizer["tokenize/1"](list);
  } catch (error) {
    return error.stacktrace.map(({module, function: name, arityOrArgs}) => [
      module,
      name,
      arityOrArgs,
    ]);
  } finally {
    CallStack.reset();
  }

  throw new Error("expected tokenize/1 to raise");
};

const successTerms = (kind, acc, rest, length) =>
  Type.tuple([
    Type.atom(kind),
    Type.list(acc),
    Type.list(rest),
    Type.integer(length),
    Type.boolean(true),
    Type.list([]),
  ]);

const unexpectedToken = (terms) =>
  Type.tuple([
    Type.atom("error"),
    Type.tuple([Type.atom("unexpected_token"), Type.list(terms)]),
  ]);

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/string/tokenizer_test.exs
// Always update both together.

describe("Elixir_String_Tokenizer", () => {
  describe("tokenize/1", () => {
    it("lowercase identifier", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("foo")),
        success("identifier", "foo", "", 3, true, []),
      );
    });

    it("identifier with underscore and digits", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("foo_bar1")),
        success("identifier", "foo_bar1", "", 8, true, []),
      );
    });

    it("identifier starting with underscore", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("_foo")),
        success("identifier", "_foo", "", 4, true, []),
      );
    });

    it("identifier closed by punctuation", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("foo?")),
        success("identifier", "foo?", "", 4, true, ["punctuation"]),
      );
    });

    it("punctuation closes the identifier before the rest", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("foo??")),
        success("identifier", "foo?", "?", 4, true, ["punctuation"]),
      );
    });

    it("identifier carrying the at sign", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("foo@bar")),
        success("identifier", "foo@bar", "", 7, true, ["at"]),
      );
    });

    it("alias", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("FooBar")),
        success("alias", "FooBar", "", 6, true, []),
      );
    });

    it("alias stops at the dot", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("Elixir.Foo")),
        success("alias", "Elixir", ".Foo", 6, true, []),
      );
    });

    it("identifier stops at an ASCII non-identifier character", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("foo bar")),
        success("identifier", "foo", " bar", 3, true, []),
      );
    });

    it("identifier stops at a number that is not a code point", () => {
      assert.deepStrictEqual(
        tokenizeTerms([Type.integer(97), Type.float(1.5), Type.integer(99)]),
        Type.tuple([
          Type.atom("identifier"),
          charlist("a"),
          Type.list([Type.float(1.5), Type.integer(99)]),
          Type.integer(1),
          Type.boolean(true),
          Type.list([]),
        ]),
      );
    });

    it("identifier stops before the tail of an improper list", () => {
      assert.deepStrictEqual(
        tokenizeImproperTerms([
          Type.integer(97),
          Type.integer(32),
          Type.integer(98),
        ]),
        Type.tuple([
          Type.atom("identifier"),
          charlist("a"),
          Type.improperList([Type.integer(32), Type.integer(98)]),
          Type.integer(1),
          Type.boolean(true),
          Type.list([]),
        ]),
      );
    });

    it("identifier reads up to the tail of an improper list", () => {
      assert.deepStrictEqual(
        tokenizeImproperTerms([
          Type.integer(97),
          Type.integer(33),
          Type.integer(98),
        ]),
        Type.tuple([
          Type.atom("identifier"),
          charlist("a!"),
          Type.integer(98),
          Type.integer(2),
          Type.boolean(true),
          Type.list([Type.atom("punctuation")]),
        ]),
      );
    });

    it("Unicode identifier", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("héllo")),
        success("identifier", "héllo", "", 5, false, []),
      );
    });

    it("Han identifier", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("日本語")),
        success("identifier", "日本語", "", 3, false, []),
      );
    });

    it("uppercase non-ASCII starts an atom", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("Ω")),
        success("atom", "Ω", "", 1, false, []),
      );
    });

    it("NFC-normalizes and flags an unstable identifier", () => {
      // e followed by combining acute normalizes to é
      assert.deepStrictEqual(
        tokenize([101, 769]),
        success("identifier", "é", "", 2, false, ["nfkc"]),
      );
    });

    it("micro sign normalizes to Greek mu", () => {
      assert.deepStrictEqual(
        tokenize([181]),
        success("identifier", "μ", "", 1, false, ["nfkc"]),
      );
    });

    it("micro sign inside an identifier normalizes to Greek mu", () => {
      assert.deepStrictEqual(
        tokenize([97, 181]),
        success("identifier", "aμ", "", 2, false, ["nfkc"]),
      );
    });

    it("Greek mu combines with any script", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("aμ")),
        success("identifier", "aμ", "", 2, false, []),
      );
    });

    it("underscore separates chunks checked for scripts on their own", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("fox_狐")),
        success("identifier", "fox_狐", "", 5, false, []),
      );
    });

    it("empty input", () => {
      assert.deepStrictEqual(
        tokenize([]),
        Type.tuple([Type.atom("error"), Type.atom("empty")]),
      );
    });

    it("digit can't start an identifier", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("1abc")),
        Type.tuple([Type.atom("error"), Type.atom("empty")]),
      );
    });

    it("at sign can't start an identifier", () => {
      assert.deepStrictEqual(
        tokenize(codePoints("@foo")),
        Type.tuple([Type.atom("error"), Type.atom("empty")]),
      );
    });

    it("restricted codepoint can't start an identifier", () => {
      // fullwidth f is excluded by UTS 39
      assert.deepStrictEqual(
        tokenize(codePoints("ｆｏｏ")),
        Type.tuple([Type.atom("error"), Type.atom("empty")]),
      );
    });

    it("term that is not a number can't start an identifier", () => {
      assert.deepStrictEqual(
        tokenizeTerms([Type.atom("b"), Type.integer(97)]),
        Type.tuple([Type.atom("error"), Type.atom("empty")]),
      );
    });

    it("restricted codepoint inside an identifier is unexpected", () => {
      // superscript two is excluded by UTS 39
      assert.deepStrictEqual(
        tokenize(codePoints("x²")),
        Type.tuple([
          Type.atom("error"),
          Type.tuple([Type.atom("unexpected_token"), charlist("x²")]),
        ]),
      );
    });

    it("term that is not a number inside an identifier is unexpected", () => {
      assert.deepStrictEqual(
        tokenizeTerms([Type.integer(97), Type.atom("b"), Type.integer(99)]),
        Type.tuple([
          Type.atom("error"),
          Type.tuple([
            Type.atom("unexpected_token"),
            Type.list([Type.integer(97), Type.atom("b")]),
          ]),
        ]),
      );
    });

    it("mixed scripts are rejected", () => {
      assertMixedScript(codePoints("a日é"), "a日é", [
        "  \\u0061 a {Latin}",
        "  \\u65E5 日 {Han,Han with Bopomofo,Japanese,Korean}",
        "  \\u00E9 é {Latin}",
      ]);
    });

    it("mixed-script error names no scripts for a character that goes with every script", () => {
      assertMixedScript(codePoints("aμ日·_1"), "aμ日·_1", [
        "  \\u0061 a {Latin}",
        "  \\u03BC μ",
        "  \\u65E5 日 {Han,Han with Bopomofo,Japanese,Korean}",
        "  \\u00B7 · {Latin,Avestan,Carian,Coptic,Duployan,Elbasan,Georgian,Glagolitic,Gothic,Greek,Gunjala_Gondi,Han,Han with Bopomofo,Japanese,Korean,Lydian,Mahajani,Old_Permic,Shavian}",
        "  \\u005F _",
        "  \\u0031 1",
      ]);
    });

    it("mixed-script error has no number for a character above U+FFFF", () => {
      assertMixedScript([97, 0x11301], "a\u{11301}", [
        "  \\u0061 a {Latin}",
        "  \\u**** \u{11301} {Grantha,Tamil}",
      ]);
    });

    it("middle dot doesn't go with Cyrillic", () => {
      assertMixedScript(codePoints("б·"), "б·", [
        "  \\u0431 б {Cyrillic}",
        "  \\u00B7 · {Latin,Avestan,Carian,Coptic,Duployan,Elbasan,Georgian,Glagolitic,Gothic,Greek,Gunjala_Gondi,Han,Han with Bopomofo,Japanese,Korean,Lydian,Mahajani,Old_Permic,Shavian}",
      ]);
    });

    it("composed character no identifier can have goes with every script", () => {
      // g followed by combining acute normalizes to U+01F5
      assert.deepStrictEqual(
        tokenize([103, 0x0301, 0x65e5]),
        success("identifier", "\u01F5日", "", 3, false, ["nfkc"]),
      );
    });

    it("float from U+0080 up can't start an identifier", () => {
      for (const number of [233.5, 181.0]) {
        assert.deepStrictEqual(
          tokenizeTerms([Type.float(number)]),
          Type.tuple([Type.atom("error"), Type.atom("empty")]),
        );
      }
    });

    it("float from U+0080 up inside an identifier is unexpected", () => {
      const terms = [Type.integer(97), Type.float(300.5)];

      assert.deepStrictEqual(tokenizeTerms(terms), unexpectedToken(terms));
    });

    it("identifier keeps a float that equals an ASCII letter, digit or underscore", () => {
      for (const terms of [
        [Type.float(97.0)],
        [Type.float(95.0)],
        [Type.integer(97), Type.float(98.0)],
        [Type.integer(97), Type.float(48.0)],
      ]) {
        assert.deepStrictEqual(
          tokenizeTerms(terms),
          successTerms("identifier", terms, [], terms.length),
        );
      }
    });

    it("identifier stops at a float that equals punctuation or the at sign", () => {
      for (const number of [33.0, 64.0]) {
        assert.deepStrictEqual(
          tokenizeTerms([Type.integer(97), Type.float(number)]),
          successTerms(
            "identifier",
            [Type.integer(97)],
            [Type.float(number)],
            1,
          ),
        );
      }
    });

    it("raises ArgumentError if an identifier has a float and a character from U+0080 up", () => {
      for (const terms of [
        [Type.float(97.0), Type.integer(233)],
        [Type.integer(233), Type.float(98.0)],
      ]) {
        assertBoxedError(
          () => tokenizeTerms(terms),
          "ArgumentError",
          "errors were found at the given arguments:\n\n  * 1st argument: not valid character data (an iodata term)\n",
        );
      }
    });

    it("raises FunctionClauseError if it reads past the last item of an improper list", () => {
      assertNoContinueClause(
        [Type.integer(97), Type.integer(98)],
        ["98", '~c"a"', "1", "true", "1", "[]"],
      );

      assertNoContinueClause(
        [Type.integer(233), Type.integer(98)],
        ["98", "[233]", "1", "false", "1", "[]"],
      );

      assertNoContinueClause(
        [
          Type.integer(97),
          Type.integer(64),
          Type.integer(181),
          Type.integer(98),
        ],
        ["98", "[956, 64, 97]", "3", "false", "1", "[:nfkc, :at]"],
      );
    });

    it("error for a float and a character from U+0080 up has the frames of the functions that led to it", () => {
      const list = Type.list([Type.integer(233), Type.float(98.0)]);

      assert.deepStrictEqual(stacktraceFrames(list), [
        ["unicode", "characters_to_nfc_list", Type.list([list])],
        ["String.Tokenizer", "validate", 2],
        ["MyModule", "my_fun", 0],
      ]);
    });

    it("error for reading past the last item of an improper list has the frames of the functions that led to it", () => {
      const list = Type.improperList([Type.integer(97), Type.integer(98)]);

      assert.deepStrictEqual(stacktraceFrames(list), [
        [
          "String.Tokenizer",
          "continue",
          Type.list([
            Type.integer(98),
            Type.list([Type.integer(97)]),
            Type.integer(1),
            Type.boolean(true),
            Type.integer(1),
            Type.list(),
          ]),
        ],
        ["String.Tokenizer", "tokenize", 1],
        ["MyModule", "my_fun", 0],
      ]);
    });

    it("raises FunctionClauseError if the argument is not a list", () => {
      assertBoxedError(
        () => Elixir_String_Tokenizer["tokenize/1"](Type.atom("abc")),
        "FunctionClauseError",
        "no function clause matching in String.Tokenizer.tokenize/1\n\nThe following arguments were given to String.Tokenizer.tokenize/1:\n\n    # 1\n    :abc\n\nAttempted function clauses (showing 2 out of 2):\n\n    def tokenize(-[head | tail]-)\n    def tokenize(-[]-)\n",
      );
    });
  });
});
