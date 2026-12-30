"use strict";

import {
  assert,
  assertBoxedStrictEqual,
  countDecodeCalls,
  DEEP_NESTING,
  deepIolistFixture,
  defineRuntimeGlobals,
  sinon,
} from "../../support/helpers.mjs";

import {buildRegexUnicode, NEW_LETTER} from "../../support/regex_unicode.mjs";

import Bitstring from "../../../../assets/js/bitstring.mjs";
import Erlang_Re from "../../../../assets/js/erlang/re.mjs";
import ERTS from "../../../../assets/js/erts.mjs";
import HologramRuntimeError from "../../../../assets/js/errors/runtime_error.mjs";
import RegexCompiler from "../../../../assets/js/erts/regex/regex_compiler.mjs";
import RegexEngine from "../../../../assets/js/erts/regex/regex_engine.mjs";
import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

const match = (source, subject, opts = {}, runOpts = {}) =>
  RegexEngine.match(RegexCompiler.compile(source, opts), subject, runOpts);

const navigatorDescriptor = Object.getOwnPropertyDescriptor(
  globalThis,
  "navigator",
);

const restoreVendor = () => {
  if (navigatorDescriptor === undefined) {
    delete globalThis.navigator;
  } else {
    Object.defineProperty(globalThis, "navigator", navigatorDescriptor);
  }
};

const setVendor = (vendor) =>
  Object.defineProperty(globalThis, "navigator", {
    configurable: true,
    value: {vendor: vendor},
  });

// Writes captures given as [start, end] pairs the way match() returns them.
const withSpans = ({start, end, captures}) => ({
  start: start,
  end: end,
  captures: captures.map(
    (capture) => capture && {start: capture[0], end: capture[1]},
  ),
});

describe("RegexEngine", () => {
  describe("buildEntry()", () => {
    it("builds an entry from the parsed options and the compiled pattern", () => {
      const compiled = RegexCompiler.compile("(a)(b)", {unicode: true});

      const parsedOptions = {
        anchored: true,
        engineOpts: {},
        firstline: true,
        unicodeOption: true,
      };

      assert.deepEqual(RegexEngine.buildEntry(parsedOptions, compiled), {
        anchored: true,
        captureCount: 2,
        compiled: compiled,
        firstline: true,
        unicode: true,
        unicodeOption: true,
      });
    });

    it("tells UTF mode enabled by the pattern from the unicode option", () => {
      const compiled = RegexCompiler.compileBinary(
        Type.bitstring("(*UTF)a"),
        {},
      );

      const parsedOptions = RegexEngine.parseCompileOptions(Type.list());
      const entry = RegexEngine.buildEntry(parsedOptions, compiled);

      assert.isTrue(entry.unicode);
      assert.isFalse(entry.unicodeOption);
    });
  });

  describe("charDataToText()", () => {
    it("converts a binary, decoding UTF-8", () => {
      assert.equal(RegexEngine.charDataToText(Type.bitstring("aé")), "aé");
    });

    it("keeps the decoded text on the binary", () => {
      const binary = Bitstring.fromBytes([0x61, 0xc3, 0xa9]);
      RegexEngine.charDataToText(binary);

      assert.equal(Bitstring.cachedText(binary), "aé");
    });

    it("returns null on a non-binary bitstring", () => {
      assert.isNull(RegexEngine.charDataToText(Type.bitstring([1, 0, 1])));
    });

    it("converts a nested list with an improper binary tail", () => {
      const charData = Type.improperList([
        Type.integer(97),
        Type.list([Type.integer(233)]),
        Type.bitstring("b"),
        Type.bitstring("c"),
      ]);

      assert.equal(RegexEngine.charDataToText(charData), "aébc");
    });

    it("converts deeply nested char data", () => {
      const charData = deepIolistFixture({leaf: Type.bitstring("é")});

      const expected =
        "\u0001".repeat(DEEP_NESTING) + "é" + "\u0002".repeat(DEEP_NESTING);

      assert.isTrue(RegexEngine.charDataToText(charData) === expected);
    });

    it("joins a character split between binaries", () => {
      const first = Bitstring.fromBytes([0xc3]);
      const second = Bitstring.fromBytes([0xa9]);

      const calls = [
        [Type.list([first, second]), "é"],
        [Type.list([first, Type.list(), Type.bitstring(""), second]), "é"],
        [Type.list([Type.list([first]), Type.list([second])]), "é"],
        [Type.improperList([first, second]), "é"],
        [Type.improperList([Type.list([first]), second]), "é"],
        [
          Type.list([
            Bitstring.fromBytes([0xe2]),
            Bitstring.fromBytes([0x82]),
            Bitstring.fromBytes([0xac]),
          ]),
          "€",
        ],
        [
          Type.list([
            Bitstring.fromBytes([0xf0]),
            Bitstring.fromBytes([0x9f]),
            Type.list([Bitstring.fromBytes([0x98])]),
            Bitstring.fromBytes([0x80]),
          ]),
          "😀",
        ],
        [
          Type.list([
            Type.bitstring("a"),
            first,
            Bitstring.fromBytes([0xa9, 0x62, 0xc3]),
            second,
            Type.bitstring("c"),
            Type.integer(233),
            first,
            second,
          ]),
          "aébécéé",
        ],
      ];

      for (const [charData, expected] of calls) {
        assert.equal(RegexEngine.charDataToText(charData), expected);
      }
    });

    it("returns null on a character that the binaries don't complete", () => {
      const first = Bitstring.fromBytes([0xc3]);
      const second = Bitstring.fromBytes([0xa9]);

      const calls = [
        Type.list([first]),
        Type.list([first, Type.integer(0xa9)]),
        Type.list([first, Type.integer(0xa9), second]),
        Type.list([first, Type.bitstring("a")]),
        Type.list([first, Type.bitstring([1])]),
        Type.improperList([first, Type.bitstring([1])]),
      ];

      for (const charData of calls) {
        assert.isNull(RegexEngine.charDataToText(charData));
      }
    });

    it("returns null on an invalid code point at the bottom of deeply nested char data", () => {
      const charData = deepIolistFixture({
        leaf: Type.list([Type.integer(0xd800)]),
      });

      assert.isNull(RegexEngine.charDataToText(charData));
    });

    it("returns null on an improper list with a tail that's not a binary", () => {
      const charData = Type.list([
        Type.improperList([Type.integer(97), Type.integer(98)]),
        Type.integer(99),
      ]);

      assert.isNull(RegexEngine.charDataToText(charData));
    });

    it("returns null on an improper list with a tail that's a non-UTF-8 binary", () => {
      const charData = Type.improperList([
        Type.integer(97),
        Bitstring.fromBytes([255]),
      ]);

      assert.isNull(RegexEngine.charDataToText(charData));
    });

    it("returns null on an invalid code point", () => {
      assert.isNull(
        RegexEngine.charDataToText(Type.list([Type.integer(0x110000)])),
      );
    });

    it("returns null on a non-UTF-8 binary", () => {
      assert.isNull(RegexEngine.charDataToText(Bitstring.fromBytes([255])));
    });

    it("returns null on a term that is not char data", () => {
      assert.isNull(RegexEngine.charDataToText(Type.atom("abc")));
    });
  });

  describe("checkStart()", () => {
    const checkStart = (source, subject, startPosition) =>
      RegexEngine.checkStart(
        RegexCompiler.compile(source, {unicode: true}),
        subject,
        startPosition,
      );

    it("goes back by the longest lookbehind", () => {
      assert.equal(checkStart("(?<=a)b|(?<=abc|a{1,2})d", "abcdefg", 6), 3);
    });

    it("doesn't add up lookbehinds inside each other", () => {
      assert.equal(checkStart("(?<=(?<=ab)c)d", "abcdefg", 6), 4);
    });

    it("counts a lookbehind that never runs", () => {
      assert.equal(checkStart("a(?:(?<=xyz)){0}", "abcdefg", 6), 3);
    });

    it("counts a lookbehind in a condition", () => {
      assert.equal(checkStart("(?(?<=xyz)a|b)", "abcdefg", 6), 3);
    });

    it("goes back by one character for \\b, \\B and \\A", () => {
      for (const source of ["\\ba", "\\Ba", "\\Aa"]) {
        assert.equal(checkStart(source, "abcdefg", 6), 5);
      }
    });

    it("doesn't go back without anything that looks behind", () => {
      for (const source of ["a", "^a", "(?=a)a"]) {
        assert.equal(checkStart(source, "abcdefg", 6), 6);
      }
    });

    it("stops at the subject start", () => {
      assert.equal(checkStart("(?<=abc)d", "abcdefg", 2), 0);
    });

    it("counts a surrogate pair as one character", () => {
      assert.equal(checkStart("(?<=ab)c", "a😀😀b", 5), 1);
    });
  });

  describe("checksumMatches()", () => {
    // CRC32's published check value for this text is 0xCBF43926
    const code = Type.bitstring("123456789");

    const headerOf = (...rest) =>
      Bitstring.fromBytes([
        ...[..."re-PCRE2"].map((char) => char.charCodeAt(0)),
        ...rest,
      ]);

    it("returns true when the header holds the checksum of the code", () => {
      const header = headerOf(0xcb, 0xf4, 0x39, 0x26, 1, 0);

      assert.isTrue(RegexEngine.checksumMatches(header, code));
    });

    it("returns true when the checksum's highest bit is not set", () => {
      // The CRC32 of "S2RP0001[0,[[26,1,null,"é"],[5,"d",0]]]"
      const header = headerOf(37, 143, 149, 245, 0, 0);

      assert.isTrue(
        RegexEngine.checksumMatches(
          header,
          Type.bitstring('S2RP0001[0,[[26,1,null,"é"],[5,"d",0]]]'),
        ),
      );
    });

    it("returns false when any byte of the checksum differs", () => {
      const checksum = [0xcb, 0xf4, 0x39, 0x26];

      for (let index = 0; index < checksum.length; index++) {
        const header = headerOf(
          ...checksum.with(index, checksum[index] ^ 1),
          1,
          0,
        );

        assert.isFalse(RegexEngine.checksumMatches(header, code));
      }
    });

    it("ignores the bytes after the checksum in a longer header", () => {
      const header = headerOf(0xcb, 0xf4, 0x39, 0x26, 1, 0, 7, 8);

      assert.isTrue(RegexEngine.checksumMatches(header, code));
    });
  });

  it("CLIENT_CODE_PREFIX", () => {
    assert.equal(RegexEngine.CLIENT_CODE_PREFIX, "S2RP0001");
  });

  describe("clientHeader()", () => {
    const headerOf = (...rest) =>
      Bitstring.fromBytes([
        ...[..."re-PCRE2"].map((char) => char.charCodeAt(0)),
        ...rest,
      ]);

    it("puts the big-endian CRC32 of the code before a zero version", () => {
      // CRC32's published check value, 0xCBF43926
      assertBoxedStrictEqual(
        RegexEngine.clientHeader(Type.bitstring("123456789")),
        headerOf(0xcb, 0xf4, 0x39, 0x26, 0, 0),
      );
    });

    it("computes the CRC32 of the UTF-8 bytes of a non-ASCII code", () => {
      assertBoxedStrictEqual(
        RegexEngine.clientHeader(
          Type.bitstring('S2RP0001[0,[[26,1,null,"é"],[5,"d",0]]]'),
        ),
        headerOf(37, 143, 149, 245, 0, 0),
      );
    });
  });

  describe("compareByUtf8Bytes()", () => {
    it("returns a negative number when the first string sorts lower", () => {
      assert.isBelow(RegexEngine.compareByUtf8Bytes("aa", "ab"), 0);
    });

    it("returns zero for equal strings", () => {
      assert.equal(RegexEngine.compareByUtf8Bytes("abc", "abc"), 0);
    });

    it("sorts a prefix before its extension", () => {
      assert.isAbove(RegexEngine.compareByUtf8Bytes("abc", "ab"), 0);
    });

    it("sorts astral code points after BMP ones, unlike default JS order", () => {
      assert.isAbove(RegexEngine.compareByUtf8Bytes("\u{10000}", "\uffff"), 0);
      assert.isTrue("\u{10000}" < "\uffff");
    });
  });

  describe("compileAst()", () => {
    const compileAst = (source, opts = {}) =>
      RegexEngine.compileAst(RegexParser.parse(source, opts), opts);

    it("routes translatable pattern to the native engine", () => {
      const compiled = compileAst("a+b");

      assert.equal(compiled.strategy, "native");
      assert.instanceOf(compiled.regexp, RegExp);
    });

    it("routes exotic pattern to the interpreter", () => {
      const compiled = compileAst("a\\Kb");

      assert.equal(compiled.strategy, "interpreted");
      assert.isNull(compiled.regexp);
    });

    it("defaults the newline type to lf", () => {
      assert.equal(compileAst("ab").newlineType, "lf");
    });

    it("takes the newline type from the newline option", () => {
      assert.equal(compileAst("ab", {newline: "crlf"}).newlineType, "crlf");
    });

    it("newline verb beats the newline option", () => {
      assert.equal(compileAst("(*LF)ab", {newline: "crlf"}).newlineType, "lf");
    });

    it("last newline verb wins", () => {
      assert.equal(compileAst("(*CRLF)(*LF)ab").newlineType, "lf");
    });

    it("tells whether a match can start between CR and LF", () => {
      const skips = (source, opts) =>
        compileAst(source, opts).startOptionSettings.skipsStartInsideCrlf;

      assert.isUndefined(skips("[^a]b"));
      assert.isTrue(skips("[^a]b", {newline: "crlf"}));
      assert.isUndefined(skips("(*LF)[^a]b", {newline: "crlf"}));
      assert.isTrue(skips("^\\n", {newline: "crlf", multiline: true}));

      assert.isUndefined(
        skips("^\\n", {
          newline: "crlf",
          multiline: true,
          no_start_optimize: true,
        }),
      );
    });

    it("tells which starts are skipped after a match that ends inside a character", () => {
      assert.deepEqual(
        compileAst("a\\C{2}", {unicode: true}).startOptionSettings,
        {minLength: 3, skipsTornStart: true},
      );
    });

    describe("in Safari", () => {
      beforeEach(() => setVendor("Apple Computer, Inc."));
      afterEach(restoreVendor);

      it("splits the groups of a pattern with several repeated ones", () => {
        const compiled = compileAst("(a)+(?:b)+");

        assert.equal(compiled.strategy, "native");
        assert.equal(compiled.regexp.source, "(?<=)(a)(a)*(?:b)(?:b)*");
        assert.equal(compiled.regexp.flags, "dg");
        assert.deepEqual(compiled.groupMapping, new Map([[1, 2]]));
        assert.deepEqual(compiled.earlierCopies, new Map([[1, [1]]]));
      });

      it("keeps the source of a pattern with one repeated group", () => {
        assert.equal(compileAst("(a)+b").regexp.source, "(a)+b");
      });

      it("routes a pattern that can't be split to the interpreter", () => {
        const compiled = compileAst("(a|b)+(?:c)+\\1");

        assert.equal(compiled.strategy, "interpreted");
        assert.isNull(compiled.regexp);
      });

      it("keeps the source in other browsers", () => {
        for (const vendor of ["Google Inc.", "", undefined]) {
          setVendor(vendor);

          const compiled = compileAst("(a|b)+(?:c)+\\1");

          assert.equal(compiled.strategy, "native");
          assert.equal(compiled.regexp.source, "(a|b)+(?:c)+(?:\\1)");
          assert.deepEqual(compiled.earlierCopies, new Map());
        }
      });

      it("keeps the source without a navigator", () => {
        delete globalThis.navigator;

        assert.equal(compileAst("(a)+(?:b)+").regexp.source, "(a)+(?:b)+");
      });
    });
  });

  describe("entryFromParsed()", () => {
    const parsedOf = (source, opts = {}) =>
      JSON.parse(RegexCompiler.encodeAst(RegexParser.parse(source, opts)));

    // What :re.compile/2 registers for the same source and options, without
    // the source, which the parsed form doesn't hold, and with the parsed form
    const entryFromSource = (options, source, parsed) => {
      const result = Erlang_Re["compile/2"](Type.bitstring(source), options);

      const {compiled, ...rest} = ERTS.regexPatternRegistry.lookupByTerm(
        Type.tupleGet(result, 1),
      );

      const {source: _source, ...compiledRest} = compiled;

      return {...rest, compiled: compiledRest, parsed: parsed};
    };

    it("builds the entry that compiling the source does", () => {
      const options = Type.list([
        Type.atom("anchored"),
        Type.atom("caseless"),
        Type.atom("firstline"),
        Type.tuple([Type.atom("newline"), Type.atom("crlf")]),
      ]);

      const parsed = parsedOf("(?<x>a)+b", {
        caseless: true,
        newline: "crlf",
      });

      assert.deepStrictEqual(
        RegexEngine.entryFromParsed(options, parsed),
        entryFromSource(options, "(?<x>a)+b", parsed),
      );
    });

    it("builds an entry on the interpreter route", () => {
      const parsed = parsedOf("a\\Kb");
      const entry = RegexEngine.entryFromParsed(Type.list(), parsed);

      assert.deepStrictEqual(
        entry,
        entryFromSource(Type.list(), "a\\Kb", parsed),
      );
      assert.equal(entry.compiled.strategy, "interpreted");
    });

    it("uses UTF mode with the unicode option", () => {
      const options = Type.list([Type.atom("unicode")]);

      const parsed = parsedOf("é", {unicode: true});
      const entry = RegexEngine.entryFromParsed(options, parsed);

      assert.deepStrictEqual(entry, entryFromSource(options, "é", parsed));
      assert.isTrue(entry.unicode);
      assert.isTrue(entry.unicodeOption);
    });

    it("uses UTF mode with a UTF start option verb", () => {
      const parsed = parsedOf("(*UTF)é", {unicode: true});
      const entry = RegexEngine.entryFromParsed(Type.list(), parsed);

      assert.deepStrictEqual(
        entry,
        entryFromSource(Type.list(), "(*UTF)é", parsed),
      );
      assert.isTrue(entry.unicode);
      assert.isFalse(entry.unicodeOption);
    });

    it("doesn't use UTF mode with the never_utf option", () => {
      const entry = RegexEngine.entryFromParsed(
        Type.list([Type.atom("never_utf")]),
        parsedOf("a"),
      );

      assert.isFalse(entry.unicode);
    });

    it("ignores the export option", () => {
      const parsed = parsedOf("a");

      assert.deepStrictEqual(
        RegexEngine.entryFromParsed(
          Type.list([Type.atom("export"), Type.atom("caseless")]),
          parsed,
        ),
        RegexEngine.entryFromParsed(Type.list([Type.atom("caseless")]), parsed),
      );
    });

    it("returns null on an invalid option", () => {
      assert.isNull(
        RegexEngine.entryFromParsed(
          Type.list([Type.atom("bad")]),
          parsedOf("a"),
        ),
      );
    });

    it("returns null on the never_utf option in UTF mode", () => {
      assert.isNull(
        RegexEngine.entryFromParsed(
          Type.list([Type.atom("unicode"), Type.atom("never_utf")]),
          parsedOf("a"),
        ),
      );

      assert.isNull(
        RegexEngine.entryFromParsed(
          Type.list([Type.atom("never_utf")]),
          parsedOf("(*UTF)a"),
        ),
      );
    });

    it("returns null on a value that is not a parsed pattern", () => {
      assert.isNull(RegexEngine.entryFromParsed(Type.list(), [99]));
    });

    it("doesn't hide a failure to compile a parsed pattern", () => {
      const stub = sinon
        .stub(RegexEngine, "compileAst")
        .throws(new SyntaxError("Invalid regular expression"));

      try {
        assert.throws(
          () => RegexEngine.entryFromParsed(Type.list(), parsedOf("a")),
          SyntaxError,
        );
      } finally {
        stub.restore();
      }
    });

    it("returns null on options that are not a proper list", () => {
      assert.isNull(
        RegexEngine.entryFromParsed(Type.atom("caseless"), parsedOf("a")),
      );
    });
  });

  describe("entryFromSource()", () => {
    const entryFromSource = (source, ...options) =>
      RegexEngine.entryFromSource(
        Type.list(options.map((option) => Type.atom(option))),
        Type.bitstring(source),
      );

    it("builds the entry that :re.compile/2 does", () => {
      const options = Type.list([Type.atom("caseless"), Type.atom("unicode")]);
      const source = Type.bitstring("(é)+b");
      const result = Erlang_Re["compile/2"](source, options);

      assert.deepStrictEqual(
        RegexEngine.entryFromSource(options, source),
        ERTS.regexPatternRegistry.lookupByTerm(Type.tupleGet(result, 1)),
      );
    });

    it("ignores the export option", () => {
      assert.deepStrictEqual(
        entryFromSource("a", "export"),
        entryFromSource("a"),
      );
    });

    it("returns null on a source that doesn't compile", () => {
      assert.isNull(entryFromSource("a("));
    });

    it("returns null on a source that is not a binary", () => {
      assert.isNull(RegexEngine.entryFromSource(Type.list(), Type.atom("abc")));
    });

    it("returns null on an invalid option", () => {
      assert.isNull(entryFromSource("a", "bad"));
    });

    it("returns null on the unicode and never_utf options together", () => {
      assert.isNull(entryFromSource("a", "unicode", "never_utf"));
    });

    it("raises when the regex compiler is not loaded", () => {
      const originalCompiler = ERTS.regexCompiler;
      ERTS.regexCompiler = null;

      try {
        assert.throws(
          () => entryFromSource("a"),
          HologramRuntimeError,
          "The regex compiler is not loaded",
        );
      } finally {
        ERTS.regexCompiler = originalCompiler;
      }
    });
  });

  it("errorPair()", () => {
    const result = RegexEngine.errorPair("missing closing parenthesis", 1);

    assert.deepEqual(
      result,
      Type.tuple([
        Type.charlist("missing closing parenthesis"),
        Type.integer(1),
      ]),
    );
  });

  describe("hasStandIn()", () => {
    // Stand-ins at 1 and 3
    const text = "a\udcffb\udc80c";

    it("finds a stand-in at the position", () => {
      assert.isTrue(RegexEngine.hasStandIn(text, 3));
    });

    it("finds a stand-in after the position", () => {
      assert.isTrue(RegexEngine.hasStandIn(text, 2));
    });

    it("ignores a stand-in before the position", () => {
      assert.isFalse(RegexEngine.hasStandIn(text, 4));
    });

    it("returns false at the end of the text", () => {
      assert.isFalse(RegexEngine.hasStandIn("a\udcff", 2));
    });

    it("finds the first and the last stand-in", () => {
      assert.isTrue(RegexEngine.hasStandIn("a\udc80", 0));
      assert.isTrue(RegexEngine.hasStandIn("a\udcff", 0));
    });

    it("doesn't take the low half of a surrogate pair for one", () => {
      // D83D DC80
      const skull = "\u{1F480}";

      assert.isFalse(RegexEngine.hasStandIn(`a${skull}b`, 0));
      assert.isFalse(RegexEngine.hasStandIn(`a${skull}b`, 1));
      assert.isTrue(RegexEngine.hasStandIn(`${skull}\udc80`, 0));
      assert.isTrue(RegexEngine.hasStandIn(`${skull}\udc80`, 2));
    });
  });

  describe("match()", () => {
    it("matches on the native engine", () => {
      assert.deepEqual(match("b+c", "abbc"), {
        start: 1,
        end: 4,
        captures: [null],
      });
    });

    it("matches on the interpreter", () => {
      assert.deepEqual(match("b\\Kc", "abc"), {
        start: 2,
        end: 3,
        captures: [null],
      });
    });

    it("returns null without a match on the native engine", () => {
      assert.isNull(match("x", "abc"));
    });

    it("returns null without a match on the interpreter", () => {
      assert.isNull(match("x\\K", "abc"));
    });

    it("doesn't run the native engine without a character that every match needs", () => {
      const compiled = RegexCompiler.compile("\\w+@");

      assert.equal(compiled.strategy, "native");
      assert.equal(RegexEngine.match(compiled, "aa@").end, 3);

      const exec = sinon.spy(compiled.regexp, "exec");

      assert.isNull(RegexEngine.match(compiled, "aaaa"));
      assert.isNull(RegexEngine.match(compiled, "aa@a", {startPosition: 3}));

      sinon.assert.notCalled(exec);
    });

    it("doesn't run the native engine from a start inside a character", () => {
      const compiled = RegexCompiler.compile("x*", {unicode: true});

      assert.equal(compiled.strategy, "native");

      const exec = sinon.spy(compiled.regexp, "exec");

      assert.deepEqual(
        RegexEngine.match(compiled, "é", {startPosition: 0.25}),
        {start: 0.25, end: 0.25, captures: [null]},
      );

      sinon.assert.notCalled(exec);
    });

    it("doesn't run the native engine only when a match could look back past the check start", () => {
      const nested = "(?<=(?<=ab)c)d";

      for (const [source, opts, runOpts, isNative] of [
        [nested, {unicode: true}, {startPosition: 3}, false],
        ["(?<=\\bc)d", {unicode: true}, {startPosition: 3}, false],
        ["(?<=(?=\\B)c)d", {unicode: true}, {startPosition: 3}, false],
        // The check start is the subject start
        [nested, {unicode: true}, {startPosition: 2}, true],
        [nested, {unicode: true}, {}, true],
        [
          nested,
          {unicode: true},
          {skipsUtfCheck: true, startPosition: 3},
          true,
        ],
        [nested, {}, {startPosition: 3}, true],
        ["(?<=bc)d", {unicode: true}, {startPosition: 3}, true],
        ["(?<=b)(?<=c)d", {unicode: true}, {startPosition: 3}, true],
        ["\\Bd", {unicode: true}, {startPosition: 3}, true],
      ]) {
        const compiled = RegexCompiler.compile(source, opts);

        assert.equal(compiled.strategy, "native");

        const exec = sinon.spy(compiled.regexp, "exec");

        RegexEngine.match(compiled, "abcd", runOpts);

        assert.equal(exec.called, isNative, source);
      }
    });

    it("reads the characters around \\b and \\B by Unicode with ucp from a start offset", () => {
      for (const [source, subject, startPosition, expected] of [
        ["\\bé", "aéé", 1, null],
        ["\\Bé", "aéé", 1, [1, 2]],
        ["\\b", "ééa", 1, [3, 3]],
        ["\\B", "ééa", 1, [1, 1]],
        ["\\b", "𝒜𝒜𝒜", 2, [6, 6]],
        ["\\B", "𝒜𝒜𝒜", 4, [4, 4]],
        ["\\b𝒜", "😀𝒜", 2, [2, 4]],
        ["\\b𝒜", "é𝒜", 1, null],
        // From 3 the text begins at the 𝒜, which has nothing before it then
        ["(?<=\\b𝒜)é", "é𝒜é", 1, null],
        ["(?<=\\b𝒜)é", "é𝒜é", 3, [3, 4]],
        ["(?<=\\B𝒜)é", "é𝒜é", 1, [3, 4]],
        ["(?<=\\B𝒜)é", "é𝒜é", 3, null],
      ]) {
        const result = match(
          source,
          subject,
          {ucp: true, unicode: true},
          {startPosition: startPosition},
        );

        assert.deepEqual(
          result && [result.start, result.end],
          expected,
          `${source} on ${subject} from ${startPosition}`,
        );
      }
    });

    it("doesn't look for a needed character in a long text of an anchored run", () => {
      const compiled = RegexCompiler.compile("\\d+C");
      const {neededCharacter} = compiled.startOptionSettings;

      neededCharacter.exec = () => assert.fail("the text was searched");

      const subject = "1".repeat(4_999) + "C";

      assert.equal(
        RegexEngine.match(compiled, subject, {anchored: true}).end,
        5_000,
      );
    });

    it("returns captures with PCRE numbering on the native engine", () => {
      assert.deepEqual(match("(a)(?>b)(c)", "abc"), {
        start: 0,
        end: 3,
        captures: [null, {start: 0, end: 1}, {start: 2, end: 3}],
      });
    });

    it("returns unset captures as null on the native engine", () => {
      assert.deepEqual(match("(a)|(b)", "b"), {
        start: 0,
        end: 1,
        captures: [null, null, {start: 0, end: 1}],
      });
    });

    it("returns captures on the interpreter", () => {
      assert.deepEqual(match("(a)(?1)\\K", "aa"), {
        start: 2,
        end: 2,
        captures: [null, {start: 0, end: 1}],
      });
    });

    it("matches a backreference to a group in the same lookbehind", () => {
      const expected = {
        start: 2,
        end: 3,
        captures: [null, {start: 0, end: 1}],
      };

      assert.deepEqual(match("(?<=^(a|b)\\1)c", "aac"), expected);
      assert.deepEqual(match("(?<=(?<n>a)\\k<n>)c", "aac"), expected);
    });

    it("fails a backreference to a group in the same lookbehind when the text differs", () => {
      assert.isNull(match("(?<=^(a|b)\\1)c", "ac"));
      assert.isNull(match("(?<=^(a|b)\\1)c", "abc"));
    });

    it("captures the longest text a lookbehind can match", () => {
      const expected = {
        start: 2,
        end: 3,
        captures: [null, {start: 0, end: 2}],
      };

      assert.deepEqual(match("(?<=(a|ba))c", "bac"), expected);
      assert.deepEqual(match("(?<=(x|ba|a))c", "bac"), expected);
      assert.deepEqual(match("(?<=(b??a))c", "bac"), expected);
    });

    it("matches a backreference to the longest text a lookbehind can match", () => {
      assert.deepEqual(match("(?<=(a|ba))c\\1", "bacba"), {
        start: 2,
        end: 5,
        captures: [null, {start: 0, end: 2}],
      });
    });

    it("captures the groups of a lookbehind from left to right", () => {
      assert.deepEqual(match("(?<=(\\d{1,2})(\\d{1,2}))x", "123x"), {
        start: 3,
        end: 4,
        captures: [null, {start: 0, end: 2}, {start: 2, end: 3}],
      });
    });

    it("captures the last round of a repeated group in a lookbehind", () => {
      assert.deepEqual(match("(?<=(\\d){2})x", "12x"), {
        start: 2,
        end: 3,
        captures: [null, {start: 1, end: 2}],
      });
    });

    it("matches an atomic group before a captured group in a lookbehind", () => {
      assert.deepEqual(match("(?<=(?>a)(b))c", "abc"), {
        start: 2,
        end: 3,
        captures: [null, {start: 1, end: 2}],
      });
    });

    it("matches an atomic group in a lookbehind", () => {
      assert.deepEqual(match("(?<=(?>a))b", "ab"), {
        start: 1,
        end: 2,
        captures: [null],
      });

      assert.isNull(match("(?<!(?>a))b", "ab"));
    });

    it("matches an atomic group in a lookahead in a lookbehind", () => {
      const source = "(?<=(?=(a)(?>b))a)";

      const compiled = RegexCompiler.compile(source, {});

      assert.equal(compiled.strategy, "native");

      assert.deepEqual(RegexEngine.match(compiled, "cab"), {
        start: 2,
        end: 2,
        captures: [null, {start: 1, end: 2}],
      });
    });

    it("keeps the captures of earlier rounds of a repeat", () => {
      assert.deepEqual(match("^(?:(\\d+)|(\\w+)|\\s)*$", "12 ab"), {
        start: 0,
        end: 5,
        captures: [null, {start: 0, end: 2}, {start: 3, end: 5}],
      });
    });

    it("matches a quantified lookaround", () => {
      const empty = {start: 0, end: 0, captures: [null]};

      for (const opts of [{}, {unicode: true}]) {
        assert.deepEqual(match("(?<!ia)?", "a", opts), empty);
        assert.deepEqual(match("(?<=x)?", "a", opts), empty);
        assert.deepEqual(match("(?=a)?", "a", opts), empty);
        assert.deepEqual(match("(?!a){0}", "a", opts), empty);

        assert.deepEqual(match("a(?!c)*", "ac", opts), {
          start: 0,
          end: 1,
          captures: [null],
        });

        assert.deepEqual(match("(?=(a))?a", "a", opts), {
          start: 0,
          end: 1,
          captures: [null, {start: 0, end: 1}],
        });
      }
    });

    it("captures a greedy repeat in a lookbehind", () => {
      assert.deepEqual(match("(?<=(\\d{1,3}))px", "120px"), {
        start: 3,
        end: 5,
        captures: [null, {start: 0, end: 3}],
      });
    });

    it("matches a backreference to a group in the same negated lookbehind", () => {
      assert.isNull(match("(?<!(a)\\1)c", "aac"));

      assert.deepEqual(match("(?<!(a)\\1)c", "bac"), {
        start: 2,
        end: 3,
        captures: [null, null],
      });
    });

    it("honors compile options on the native engine", () => {
      assert.deepEqual(match("a", "A", {caseless: true}), {
        start: 0,
        end: 1,
        captures: [null],
      });
    });

    it("honors compile options on the interpreter", () => {
      assert.deepEqual(match("a\\Kb", "AB", {caseless: true}), {
        start: 1,
        end: 2,
        captures: [null],
      });
    });

    it("anchored matches at the start position on the native engine", () => {
      assert.deepEqual(match("a", "ab", {}, {anchored: true}), {
        start: 0,
        end: 1,
        captures: [null],
      });
    });

    it("anchored matches at the start position on the interpreter", () => {
      assert.deepEqual(match("a\\Kb", "ab", {}, {anchored: true}), {
        start: 1,
        end: 2,
        captures: [null],
      });
    });

    it("anchored returns null off the start position on the native engine", () => {
      assert.isNull(match("b", "ab", {}, {anchored: true}));
    });

    it("anchored returns null off the start position on the interpreter", () => {
      assert.isNull(match("b\\K", "ab", {}, {anchored: true}));
    });

    it("anchored honors the start position on the native engine", () => {
      assert.deepEqual(
        match("b", "ab", {}, {anchored: true, startPosition: 1}),
        {
          start: 1,
          end: 2,
          captures: [null],
        },
      );
    });

    it("anchored honors the start position on the interpreter", () => {
      assert.deepEqual(
        match("b\\K", "ab", {}, {anchored: true, startPosition: 1}),
        {start: 2, end: 2, captures: [null]},
      );
    });

    it("scans from the start position on the native engine", () => {
      assert.deepEqual(match("a", "aba", {}, {startPosition: 1}), {
        start: 2,
        end: 3,
        captures: [null],
      });
    });

    it("scans from the start position on the interpreter", () => {
      assert.deepEqual(match("a\\K", "aba", {}, {startPosition: 1}), {
        start: 3,
        end: 3,
        captures: [null],
      });
    });

    it("notbol makes ^ fail at the subject start", () => {
      assert.isNull(match("^a", "ab", {}, {notbol: true}));
    });

    it("notbol keeps ^ matching after an internal newline", () => {
      assert.deepEqual(match("^b", "a\nb", {multiline: true}, {notbol: true}), {
        start: 2,
        end: 3,
        captures: [null],
      });
    });

    it("notbol doesn't affect \\A", () => {
      assert.deepEqual(match("\\Aa", "ab", {}, {notbol: true}), {
        start: 0,
        end: 1,
        captures: [null],
      });
    });

    it("noteol makes $ fail at the subject end", () => {
      assert.isNull(match("b$", "ab", {}, {noteol: true}));
    });

    it("noteol makes $ fail before a final newline", () => {
      assert.isNull(match("b$", "ab\n", {}, {noteol: true}));
    });

    it("noteol keeps $ matching before an internal newline", () => {
      assert.deepEqual(match("a$", "a\nb", {multiline: true}, {noteol: true}), {
        start: 0,
        end: 1,
        captures: [null],
      });
    });

    it("noteol makes multiline $ fail at the subject end", () => {
      assert.isNull(match("b$", "a\nb", {multiline: true}, {noteol: true}));
    });

    it("noteol makes dollar_endonly $ fail at the subject end", () => {
      assert.isNull(match("b$", "ab", {dollar_endonly: true}, {noteol: true}));
    });

    it("noteol doesn't affect \\Z", () => {
      assert.deepEqual(match("b\\Z", "ab", {}, {noteol: true}), {
        start: 1,
        end: 2,
        captures: [null],
      });
    });

    it("notempty backtracks to a non-empty match", () => {
      assert.deepEqual(match("|a", "a", {}, {notempty: true}), {
        start: 0,
        end: 1,
        captures: [null],
      });
    });

    it("notempty rejects empty matches at every position", () => {
      assert.isNull(match("a*", "b", {}, {notempty: true}));
    });

    it("notempty scans past rejected empty matches", () => {
      assert.deepEqual(match("a*", "ba", {}, {notempty: true}), {
        start: 1,
        end: 2,
        captures: [null],
      });
    });

    it("notempty rejects an empty match reported after \\K", () => {
      assert.isNull(match("a\\K", "a", {}, {notempty: true}));
    });

    it("notempty rejects an empty accepted match", () => {
      assert.isNull(match("(*ACCEPT)", "a", {}, {notempty: true}));
    });

    it("notemptyAtStart rejects an empty match at the start position", () => {
      assert.deepEqual(match("a*", "ba", {}, {notemptyAtStart: true}), {
        start: 1,
        end: 2,
        captures: [null],
      });
    });

    it("notemptyAtStart allows an empty match past the start position", () => {
      assert.deepEqual(
        match("b*", "ba", {}, {notemptyAtStart: true, startPosition: 1}),
        {start: 2, end: 2, captures: [null]},
      );
    });

    it("notemptyAtStart allows an empty match reported past the start position after \\K", () => {
      assert.deepEqual(match("a\\K", "aa", {}, {notemptyAtStart: true}), {
        start: 1,
        end: 1,
        captures: [null],
      });
    });

    it("notemptyAtStart allows an empty accepted match reported past the start position", () => {
      assert.deepEqual(
        match("a\\K(*ACCEPT)", "aa", {}, {notemptyAtStart: true}),
        {start: 1, end: 1, captures: [null]},
      );
    });

    it("fails on a match that \\K starts before the start position", () => {
      assert.deepEqual(
        match("(?<=(?1)b)|(a\\K)", "ab", {}, {startPosition: 2}),
        {internalError: true},
      );
    });

    it("fails on a match that \\K starts after its end", () => {
      assert.deepEqual(match("(?=(?1))a|(ab\\K)", "ab"), {internalError: true});
    });

    it("firstline rejects a match past the first newline", () => {
      assert.isNull(match("b", "a\nb", {}, {firstline: true}));
    });

    it("firstline allows a match before the first newline", () => {
      assert.deepEqual(match("b", "ab\ncd", {}, {firstline: true}), {
        start: 1,
        end: 2,
        captures: [null],
      });
    });

    it("firstline allows a match starting at the first newline", () => {
      assert.deepEqual(match("\\nb", "a\nb", {}, {firstline: true}), {
        start: 1,
        end: 3,
        captures: [null],
      });
    });

    it("firstline allows a match crossing the first newline", () => {
      assert.deepEqual(match("b\\nc", "ab\ncd", {}, {firstline: true}), {
        start: 1,
        end: 4,
        captures: [null],
      });
    });

    it("firstline bounds the attempt start, not the reported start", () => {
      assert.deepEqual(match("a\\n\\Kb", "a\nb", {}, {firstline: true}), {
        start: 2,
        end: 3,
        captures: [null],
      });
    });

    it("firstline rejects an attempt past the first newline on the interpreter", () => {
      assert.isNull(match("b\\K", "a\nb", {}, {firstline: true}));
    });

    it("firstline goes on to the next newline after a (*SKIP) past the first one", () => {
      assert.deepEqual(
        match("a\\na(*SKIP)b|c", "a\na c\nc", {}, {firstline: true}),
        {start: 4, end: 5, captures: [null]},
      );
    });

    it("firstline uses the newline convention", () => {
      assert.isNull(
        match("b", "a\rb", {newline: "anycrlf"}, {firstline: true}),
      );
    });

    it("firstline counts newlines from the start position", () => {
      assert.deepEqual(
        match("b", "a\nb", {}, {firstline: true, startPosition: 2}),
        {start: 2, end: 3, captures: [null]},
      );
    });

    it("an exceeded match limit reports no match", () => {
      assert.isNull(match("a", "a", {}, {matchLimit: 0}));
    });

    it("matches within the match limit", () => {
      assert.deepEqual(match("a", "a", {}, {matchLimit: 100}), {
        start: 0,
        end: 1,
        captures: [null],
      });
    });

    it("the match limit stops runaway backtracking", () => {
      assert.isNull(match("(a+)+b", "aaaaaaaaaax", {}, {matchLimit: 1}));
    });

    it("an exceeded recursion limit reports no match", () => {
      assert.isNull(match("a", "a", {}, {matchLimitRecursion: 0}));
    });

    it("matches within the recursion limit", () => {
      assert.deepEqual(match("a", "a", {}, {matchLimitRecursion: 100}), {
        start: 0,
        end: 1,
        captures: [null],
      });
    });

    it("a lower match limit verb beats the run limit", () => {
      assert.isNull(
        match("(*LIMIT_MATCH=5)(a+)+b", "aaaaaaaaaax", {}, {matchLimit: 1000}),
      );
    });

    it("a lower run limit beats the match limit verb", () => {
      assert.isNull(
        match("(*LIMIT_MATCH=1000)(a+)+b", "aaaaaaaaaax", {}, {matchLimit: 1}),
      );
    });

    it("matches a property escape with the unicode option", () => {
      assert.deepEqual(match("\\p{L}+", "1zażółć2", {unicode: true}), {
        start: 1,
        end: 7,
        captures: [null],
      });
    });

    it("matches a negated property escape with the unicode option", () => {
      assert.deepEqual(match("\\P{L}", "ż1", {unicode: true}), {
        start: 1,
        end: 2,
        captures: [null],
      });
    });

    it("matches a property class member with the unicode option", () => {
      assert.deepEqual(match("[\\p{L}]+", "1żó2", {unicode: true}), {
        start: 1,
        end: 3,
        captures: [null],
      });
    });

    it("matches a colon-separated property escape with the unicode option", () => {
      assert.deepEqual(match("\\p{sc:Greek}+", "aαβ1", {unicode: true}), {
        start: 1,
        end: 3,
        captures: [null],
      });
    });

    it("matches a property escape after a literal with the unicode option", () => {
      assert.deepEqual(match("a\\p{Lu}", "abaB", {unicode: true}), {
        start: 2,
        end: 4,
        captures: [null],
      });
    });

    it("matches a property escape with the caseless and unicode options", () => {
      assert.deepEqual(
        match("\\p{Lu}", "1a", {caseless: true, unicode: true}),
        {start: 1, end: 2, captures: [null]},
      );
    });

    it("matches an extended character class", () => {
      const source = "(?[ [a-z] - [m] ])+";

      assert.deepEqual(match(source, "mabmc"), {
        start: 1,
        end: 3,
        captures: [null],
      });

      assert.isNull(match(source, "m1"));
    });

    // One that PCRE2 compiles as a class of all characters takes the rest of the
    // character after \C, and any other one a single byte of it
    it("matches an extended character class after \\C in a 3-byte character", () => {
      const end = (source, opts = {}) =>
        match(source, "€", {unicode: true, ...opts}).end;

      assert.equal(end("\\C(?[ [^a] + [a] ])"), 1);
      assert.equal(end("\\C(?[ [\\w] + [\\W] ])"), 1);
      assert.equal(end("(?i)\\C(?[ [^a] + [a] ])"), 1);

      assert.equal(end("\\C(?[ [^a] + [b] ])"), 0.5);
      assert.equal(end("\\C(?[ [\\w] + [\\W] ])", {ucp: true}), 0.5);
      assert.equal(end("(?i)\\C(?[ [^k] + [k] ])"), 0.5);
    });

    describe("with characters the browser gets wrong", () => {
      const defaultData = ERTS.regexUnicode;

      beforeEach(() => {
        ERTS.regexUnicode = buildRegexUnicode([
          // The server takes b for no letter here
          [0x62, 0x62, []],
          NEW_LETTER,
        ]);
      });

      afterEach(() => {
        ERTS.regexUnicode = defaultData;
      });

      // Each case has the span of the match, or null for no match
      const assertSpans = (cases) => {
        // A match limit forces the interpreter
        for (const runOpts of [{}, {matchLimit: 1000}]) {
          for (const [source, subject, span] of cases) {
            const result = match(source, subject, {unicode: true}, runOpts);

            assert.deepEqual(
              result && [result.start, result.end],
              span,
              `${source} on ${subject}`,
            );
          }
        }
      };

      it("matches a letter new in Unicode 17 on both routes", () => {
        assertSpans([
          ["\\p{L}", "\u088f", [0, 1]],
          ["\\P{L}", "\u088f1", [1, 2]],
          ["[\\p{L}]", "\u088f", [0, 1]],
          ["[^\\p{L}]", "\u088f1", [1, 2]],
          ["[\\P{L}x]", "\u088fx", [1, 2]],
          ["[^\\P{L}x]", "x\u088f", [1, 2]],
          ["(?<=\\p{L})1", "1\u088f1", [2, 3]],
          ["(?<=\\P{L})1", "\u088f1", null],
          ["(?<=[\\P{L}x])1", "\u088f1x1", [3, 4]],
          ["\\p{L}+", "1a\u088fc1", [1, 4]],
          ["\\P{L}+a", "1\u088f12a", [2, 5]],
          ["\\p{Cn}", "\u088f", null],
        ]);
      });

      it("matches groups with such a letter in the name on both routes", () => {
        assertSpans([
          ["(?<\u088f>a)\\k<\u088f>", "baa", [1, 3]],
          ["(?<a\u088f1>a)b", "aab", [1, 3]],
        ]);
      });

      it("rejects a character without the property on the server on both routes", () => {
        assertSpans([
          ["\\p{L}", "ba", [1, 2]],
          ["\\P{L}", "ab", [1, 2]],
          ["[\\p{L}]", "ba", [1, 2]],
          ["[\\p{L}b]", "ba", [0, 1]],
          ["[^\\p{L}]", "ab", [1, 2]],
          ["[\\P{L}x]", "abx", [1, 2]],
          ["[^\\P{L}x]", "bxa", [2, 3]],
          ["(?<=\\p{L})1", "b1a1", [3, 4]],
          ["(?<=\\P{L})1", "a1b1", [3, 4]],
          ["\\p{L}{2}", "abacd", [2, 4]],
          ["\\P{L}+", "a😀b1a", [1, 5]],
          ["[^\\p{L}1]+", "a😀b1a", [1, 4]],
        ]);
      });
    });

    it("matches a bidi class on both routes", () => {
      // A match limit forces the interpreter
      for (const runOpts of [{}, {matchLimit: 1000}]) {
        assert.deepEqual(
          match("\\p{bc=AL}+", "a\u0628\u0629", {unicode: true}, runOpts),
          {start: 1, end: 3, captures: [null]},
        );
      }
    });

    it("matches negated special properties in a class on both routes", () => {
      // A match limit forces the interpreter
      for (const runOpts of [{}, {matchLimit: 1000}]) {
        for (const [source, subject, start] of [
          ["[\\P{Xan}]", "a1_", 2],
          ["[\\P{Xan}a]", "b1a", 2],
          ["[^\\P{Xwd}a]", "a_", 1],
          ["[\\P{Xsp}]", " a", 1],
        ]) {
          assert.equal(
            match(source, subject, {unicode: true}, runOpts)?.start,
            start,
            source,
          );
        }
      }
    });

    it("matches upper and lower POSIX classes caselessly on both routes", () => {
      // A match limit forces the interpreter
      for (const runOpts of [{}, {matchLimit: 1000}]) {
        for (const [source, subject, start] of [
          ["[[:upper:]]", "1a", 1],
          ["[[:lower:]]", "1A", 1],
          ["[[:^upper:]]", "aA1", 2],
          ["[[:^lower:]]", "aA1", 2],
          ["[^[:upper:]]", "aA1", 2],
          ["[^[:^lower:]]", "1A", 1],
        ]) {
          assert.deepEqual(
            match(source, subject, {caseless: true}, runOpts),
            {start: start, end: start + 1, captures: [null]},
            source,
          );
        }

        assert.deepEqual(match("(?i)[[:upper:]]|x", "a", {}, runOpts), {
          start: 0,
          end: 1,
          captures: [null],
        });
      }
    });

    it("matches patterns with inline case changes caselessly on the native engine", () => {
      for (const [source, subject, start, end, opts = {}] of [
        ["(?i:foo|bar)", "FOO", 0, 3],
        ["(?i:foo|bar)", "xBar", 1, 4],
        ["(?i)\\.(jpg|png)$", "a.JPG", 1, 5],
        ["(?i:x|[a-c])", "B", 0, 1],
        ["x(?i)(1|[a-c])", "xB", 0, 2],
        ["(?i:jpe?g|[a-z]{3})$", "x.PNG", 2, 5],
        ["(?i:\\d+|[a-f]+)", "FF", 0, 2],
        ["(?i:ſ)", "s", 0, 1, {unicode: true}],
        ["(?-i:a)b", "ABaB", 2, 4, {caseless: true}],
      ]) {
        const compiled = RegexCompiler.compile(source, opts);

        assert.equal(compiled.strategy, "native", source);

        const result = RegexEngine.match(compiled, subject);

        assert.isNotNull(result, source);
        assert.equal(result.start, start, source);
        assert.equal(result.end, end, source);
      }
    });

    it("keeps the case outside the caseless part of a pattern", () => {
      assert.isNull(match("(?i:foo|bar)x", "FOOX"));
      assert.isNull(match("x(?i)(1|[a-c])", "XB"));
      assert.isNull(match("(?-i:a)b", "AB", {caseless: true}));
    });

    it("matches a caseless backreference after an inline case change", () => {
      assert.deepEqual(match("(a)(?i)\\1", "AAaA"), {
        start: 2,
        end: 4,
        captures: [null, {start: 2, end: 3}],
      });
    });

    it("matches many rounds of a group after an inline case change", () => {
      const subject = `x${"FOObar".repeat(2500)}Y`;

      assert.deepEqual(match("x(?i)(?:foo|bar)+y", subject), {
        start: 0,
        end: subject.length,
        captures: [null],
      });
    });

    describe("a subject on which a match could exceed the default limit", () => {
      const compileNative = (source) => {
        const compiled = RegexCompiler.compile(source);
        assert.equal(compiled.strategy, "native");

        return compiled;
      };

      const cases = [
        ["(a+)+$", "a".repeat(24) + "b"],
        ["(a|a)*$", "a".repeat(24) + "b"],
        ["(.+)*x$", "a".repeat(23) + "xb"],
      ];

      for (const [source, subject] of cases) {
        it(`stops ${source} at the limit`, () => {
          const compiled = compileNative(source);

          assert.isNull(RegexEngine.match(compiled, subject));

          assert.deepEqual(
            RegexEngine.match(compiled, subject, {reportErrors: true}),
            {limitError: "match_limit"},
          );
        }).timeout(30_000);
      }

      it("takes the interpreter from the risky length on", () => {
        const compiled = compileNative("(a+)+$");
        const {riskyLength} = compiled.startOptionSettings;

        sinon.spy(compiled.regexp, "exec");

        const matchSpan = (length, runOpts = {}) => {
          const {start, end} = RegexEngine.match(
            compiled,
            "a".repeat(length),
            runOpts,
          );

          return [start, end];
        };

        assert.deepEqual(matchSpan(riskyLength - 1), [0, riskyLength - 1]);
        sinon.assert.calledOnce(compiled.regexp.exec);

        assert.deepEqual(matchSpan(riskyLength), [0, riskyLength]);
        sinon.assert.calledOnce(compiled.regexp.exec);

        // The text before the start position counts too
        assert.deepEqual(
          matchSpan(riskyLength, {startPosition: riskyLength - 1}),
          [riskyLength - 1, riskyLength],
        );

        sinon.assert.calledOnce(compiled.regexp.exec);
      });

      it("skips the starts where no match can begin from the risky length on", () => {
        const text = "hello wonderful world and more";

        for (const [source, subject, expected] of [
          ["(?!(a+)+$)b", "a".repeat(30) + "cb", [31, 32]],
          ["(?!(?:\\w+\\s?)+$)[^\\w\\s]+", `${text} $`, [31, 32]],
          ["(?=(?:\\w+\\s?)+;|x)(?i:X)y", `${text} xy`, [31, 33]],
          ["(?=(?:\\w+\\s?)+;|\\s)\\s\\d", `${text} 5`, [30, 32]],
        ]) {
          const compiled = compileNative(source);
          const {riskyLength} = compiled.startOptionSettings;

          assert.isAtLeast(subject.length, riskyLength);

          const result = RegexEngine.match(compiled, subject, {
            reportErrors: true,
          });

          assert.deepEqual([result.start, result.end], expected);
        }
      });

      it("looks for the needed character in a long text when the pattern isn't risky", () => {
        const compiled = RegexCompiler.compile("\\w+é", {
          caseless: true,
          unicode: true,
        });

        const {neededCharacter, riskyLength} = compiled.startOptionSettings;
        const exec = sinon.spy(neededCharacter, "exec");

        assert.isUndefined(riskyLength);
        assert.isNull(RegexEngine.match(compiled, "a".repeat(8_000)));
        sinon.assert.calledOnce(exec);
      });

      it("looks for the short needed character only below the risky length and without a limit", () => {
        const compiled = RegexCompiler.compile("([ab]{1,9}){1,9}k", {
          caseless: true,
          unicode: true,
        });

        const {riskyLength, shortNeededCharacter} =
          compiled.startOptionSettings;

        const isLookedFor = (length, runOpts = {}) => {
          const exec = sinon.spy(shortNeededCharacter, "exec");

          RegexEngine.match(compiled, "a".repeat(length), runOpts);

          exec.restore();

          return exec.called;
        };

        assert.isTrue(isLookedFor(riskyLength - 1));
        assert.isTrue(isLookedFor(riskyLength - 1, {notempty: true}));
        assert.isFalse(isLookedFor(riskyLength - 1, {matchLimit: 100}));
        assert.isFalse(isLookedFor(riskyLength - 1, {matchLimitRecursion: 5}));
        assert.isFalse(isLookedFor(riskyLength));
      });

      it("looks for the needed character only after the first one of a match", () => {
        const match = (pattern, subject) =>
          RegexEngine.match(RegexCompiler.compile(pattern), subject, {
            matchLimit: 1_000,
            reportErrors: true,
          });

        const text = "a".repeat(44);
        const limitError = {limitError: "match_limit"};

        assert.isNull(match('"(?:[^"]+)*"', '"' + text));
        assert.isNull(match('"(?:[^"]+)*"', 'a"' + text));
        assert.deepEqual(match('(?m)^"(?:[^"]+)*"', '"' + text), limitError);
        assert.isNotNull(match('"(?:[^"]+)*"', '"a"'));
        assert.isNotNull(match('"(?:[^"]+)*"', '""'));
        assert.isNotNull(match('"(?:[^"]+)*"', 'b""'));
      });

      it("doesn't run the native engine when the only needed character is the first one", () => {
        const compiled = compileNative('"(?:[^"]+)*"');
        const exec = sinon.spy(compiled.regexp, "exec");

        assert.isNull(RegexEngine.match(compiled, '"aa'));
        sinon.assert.notCalled(exec);
      });

      it("tries only the first start when the pattern is anchored by itself", () => {
        const compiled = RegexCompiler.compile("(?s).*x(?:a|a)+b", {});
        const {neededCharacter} = compiled.startOptionSettings;
        const exec = sinon.spy(neededCharacter, "exec");

        // Another start would look for a "b" after the first one
        assert.isNull(RegexEngine.match(compiled, "b" + "a".repeat(100)));
        sinon.assert.calledOnce(exec);
      });

      it("tries only the first start in the native engine when the pattern is anchored by itself", () => {
        const compiled = compileNative("(?:x|^){0}a(?:a|a)*b");

        assert.isNull(RegexEngine.match(compiled, "cab"));
        assert.equal(RegexEngine.match(compiled, "abcab").start, 0);
        assert.isNull(RegexEngine.match(compiled, "abcab", {startPosition: 2}));
        assert.equal(
          RegexEngine.match(compiled, "abcab", {startPosition: 3}).start,
          3,
        );
      });

      it("counts the bytes of a text only when it lacks the needed character", () => {
        const compiled = RegexCompiler.compile("(?:é|é)+b", {unicode: true});
        const encode = sinon.spy(ERTS.utf8Encoder, "encode");

        RegexEngine.match(compiled, "é".repeat(2_400) + "b", {anchored: true});
        const isCountedWithCharacter = encode.called;

        RegexEngine.match(compiled, "é".repeat(2_400), {anchored: true});
        const isCountedWithout = encode.called;

        encode.restore();

        assert.isFalse(isCountedWithCharacter);
        assert.isTrue(isCountedWithout);
      });

      it("doesn't look for the needed character in 5,000 bytes when the pattern is anchored", () => {
        const match = (pattern, subject, opts = {}, runOpts = {}) =>
          RegexEngine.match(RegexCompiler.compile(pattern, opts), subject, {
            matchLimit: 1_000,
            reportErrors: true,
            ...runOpts,
          });

        const limitError = {limitError: "match_limit"};
        const unicode = {unicode: true};

        for (const pattern of ["^(?:a|a)+b", "(?s).*(?:a|a)+b"]) {
          assert.isNull(match(pattern, "a".repeat(4_999)), pattern);
          assert.deepEqual(match(pattern, "a".repeat(5_000)), limitError);
        }

        assert.isNull(match("(?:a|a)+b", "a".repeat(5_000)));

        assert.isNull(match("^(?:é|é)+b", "é".repeat(2_499), unicode));

        assert.deepEqual(
          match("^(?:é|é)+b", "é".repeat(2_500), unicode),
          limitError,
        );

        assert.deepEqual(
          match("(?:é|é)+b", "é".repeat(2_500), unicode, {anchored: true}),
          limitError,
        );

        assert.isNull(match("^(?:é|é)+b", "é".repeat(2_500)));
      });

      it("looks only for the last byte of a needed character", () => {
        const match = (pattern, subject, runOpts = {}) =>
          RegexEngine.match(
            RegexCompiler.compile(pattern, {unicode: true}),
            subject,
            {matchLimit: 1_000, reportErrors: true, ...runOpts},
          );

        const limitError = {limitError: "match_limit"};
        const start = "a".repeat(30);

        // "é" is C3 A9
        for (const character of ["©", "\u1a40", "\u{1f929}", "\u{29000}"]) {
          assert.deepEqual(
            match("(?:a|a){30}é", start + character),
            limitError,
          );
        }

        for (const character of ["x", "è", "\u1a00", "\u{1f600}"]) {
          assert.isNull(match("(?:a|a){30}é", start + character));
        }

        assert.isNull(match("(?:a|a){30}é", "©" + start));

        // With a limit given it's the same for a pattern without a risky length
        assert.deepEqual(match("a+a+é", "a".repeat(1_500) + "©"), limitError);
        assert.isNull(match("a+a+é", "a".repeat(1_500) + "x"));

        // The first byte of the match is passed over
        assert.deepEqual(match("a(?:a|a){29}é", start + "©"), limitError);
        assert.isNull(match("a(?:a|a){29}é", "©" + start));
      });

      it("doesn't look for the needed character in 5,000,000 bytes when a match limit counts", () => {
        const match = (pattern, subject, opts = {}, runOpts = {}) =>
          RegexEngine.match(RegexCompiler.compile(pattern, opts), subject, {
            reportErrors: true,
            ...runOpts,
          });

        const limit = {matchLimit: 1_000};
        const limitError = {limitError: "match_limit"};
        const start = "a".repeat(30);
        const unicode = {unicode: true};

        assert.isNull(
          match("(?:a|a){30}b", start + "x".repeat(4_999_969), {}, limit),
        );

        assert.deepEqual(
          match("(?:a|a){30}b", start + "x".repeat(4_999_970), {}, limit),
          limitError,
        );

        assert.isNull(
          match("(?:a|a){30}b", start + "é".repeat(2_499_984), unicode, limit),
        );

        assert.deepEqual(
          match("(?:a|a){30}b", start + "é".repeat(2_499_985), unicode, limit),
          limitError,
        );

        assert.deepEqual(
          match("\\w+b", "a".repeat(5_000_000), {}, limit),
          limitError,
        );

        // Without a limit it would take too long
        assert.isNull(match("\\w+b", "a".repeat(5_000_000)));
      });

      it("leaves out the bytes before a start inside a character when it counts the ones left", () => {
        const compiled = RegexCompiler.compile("\\C(?:a+)+b\\C", {
          unicode: true,
        });

        // The first match ends after the first byte of the é
        const match = (count) =>
          RegexEngine.matchGlobal(compiled, "xabé" + "a".repeat(count), {
            anchored: true,
            matchLimit: 1_000,
            reportErrors: true,
          });

        assert.deepEqual(match(4_998), [
          {start: 0, end: 3.25, captures: [null]},
        ]);
        assert.deepEqual(match(4_999), {limitError: "match_limit"});
      });

      it("stops a risky pattern on an empty text", () => {
        const compiled = compileNative("(?:a?|b?){24}(?!)");

        assert.deepEqual(
          RegexEngine.match(compiled, "", {reportErrors: true}),
          {limitError: "match_limit"},
        );
      }).timeout(30_000);

      it("takes the native engine at any length without a risky length", () => {
        const compiled = compileNative("(a|b)*c");
        assert.isUndefined(compiled.startOptionSettings.riskyLength);

        sinon.spy(compiled.regexp, "exec");

        assert.equal(
          RegexEngine.match(compiled, "a".repeat(1_000) + "c").end,
          1_001,
        );

        sinon.assert.calledOnce(compiled.regexp.exec);
      });
    });

    describe("when the native engine throws", () => {
      const compileThrowing = (regexpKey, source, opts = {}) => {
        const compiled = RegexCompiler.compile(source, opts);
        assert.equal(compiled.strategy, "native");

        compiled[regexpKey] = {
          exec: () => {
            throw new RangeError("Maximum call stack size exceeded");
          },
        };

        return compiled;
      };

      it("matches on the interpreter", () => {
        const compiled = compileThrowing("regexp", "(a|c)*(d)?b");

        assert.deepEqual(RegexEngine.match(compiled, "xacb"), {
          start: 1,
          end: 4,
          captures: [null, {start: 2, end: 3}, null],
        });
      });

      it("matches on the interpreter when anchored", () => {
        const compiled = compileThrowing("regexpSticky", "(a|c)*b");

        assert.deepEqual(
          RegexEngine.match(compiled, "xacb", {
            anchored: true,
            startPosition: 1,
          }),
          {start: 1, end: 4, captures: [null, {start: 2, end: 3}]},
        );

        assert.isNull(RegexEngine.match(compiled, "xacb", {anchored: true}));
      });

      it("matches on the interpreter when a later search throws", () => {
        const compiled = RegexCompiler.compile("(?<!b)", {unicode: true});
        const regexp = compiled.regexp;
        const exec = sinon.stub();

        exec.onFirstCall().callsFake((subject) => {
          regexp.lastIndex = compiled.regexp.lastIndex;
          return regexp.exec(subject);
        });

        exec.onSecondCall().throws(new RangeError());
        compiled.regexp = {exec: exec};

        // The first search matches between the halves of the emoji
        assert.deepEqual(
          RegexEngine.match(compiled, "b😀", {startPosition: 1}),
          {start: 3, end: 3, captures: [null]},
        );

        sinon.assert.calledTwice(exec);
      });

      it("matches a text too long for the native engine", () => {
        const length = 12_000_000;

        assert.deepEqual(match(".*", "a".repeat(length), {newline: "crlf"}), {
          start: 0,
          end: length,
          captures: [null],
        });
      }).timeout(30_000);
    });

    describe("when Safari's engine gives up", () => {
      // Returns a compiled entry with its regexps replaced by spies. A search gives
      // up on every text, and a run at a single start gives up at the given starts.
      const compileGivingUp = (source, opts = {}, startsGivenUp = []) => {
        const compiled = RegexCompiler.compile(source, opts);
        assert.equal(compiled.strategy, "native");

        const {flags, source: jsSource} = compiled.regexp;
        const stickyFlags = flags.replace("g", "y");

        const start = new RegExp(`${jsSource}|()`, stickyFlags);
        const startExec = start.exec.bind(start);

        compiled.regexpCheck = new RegExp(`(?:${jsSource}|(?![^])())`, flags);
        compiled.regexpStart = start;
        compiled.regexpSticky = new RegExp(jsSource, stickyFlags);

        sinon.stub(compiled.regexp, "exec").returns(null);
        sinon.stub(compiled.regexpSticky, "exec").returns(null);
        sinon.spy(compiled.regexpCheck, "exec");

        sinon
          .stub(start, "exec")
          .callsFake((subject) =>
            startsGivenUp.includes(start.lastIndex) ? null : startExec(subject),
          );

        return compiled;
      };

      beforeEach(() => setVendor("Apple Computer, Inc."));
      afterEach(restoreVendor);

      it("matches on the interpreter at a start that the engine gives up on", () => {
        const compiled = compileGivingUp("(a|c)*(d)?b", {}, [1]);

        assert.deepEqual(RegexEngine.match(compiled, "xacb"), {
          start: 1,
          end: 4,
          captures: [null, {start: 2, end: 3}, null],
        });

        sinon.assert.calledTwice(compiled.regexpStart.exec);
      });

      it("tries each start when the check gives up too", () => {
        const compiled = compileGivingUp("(a|c)*b", {}, [1]);

        compiled.regexpCheck.exec.restore();
        const checkExec = sinon
          .stub(compiled.regexpCheck, "exec")
          .returns(null);

        assert.deepEqual(RegexEngine.match(compiled, "xacb"), {
          start: 1,
          end: 4,
          captures: [null, {start: 2, end: 3}],
        });

        sinon.assert.calledOnce(checkExec);
      });

      it("goes on to the next start when the interpreter finds no match", () => {
        const compiled = compileGivingUp("(a|c)+b", {}, [0, 1]);

        assert.deepEqual(RegexEngine.match(compiled, "aaxcb"), {
          start: 3,
          end: 5,
          captures: [null, {start: 3, end: 4}],
        });

        sinon.assert.callCount(compiled.regexpStart.exec, 4);
      });

      it("matches natively at a later start when only the search gives up", () => {
        const compiled = compileGivingUp("(x)?(a|c)+(b)");

        assert.deepEqual(RegexEngine.match(compiled, "ddacb"), {
          start: 2,
          end: 5,
          captures: [null, null, {start: 3, end: 4}, {start: 4, end: 5}],
        });

        sinon.assert.calledThrice(compiled.regexpStart.exec);
      });

      it("gives the same result from the regexps it builds as from the plain one", () => {
        const source = "(a|c)+(b)\\2|(?<x>d)(e)?\\k<x>|f";

        for (const subject of ["xacbb", "xdd", "xacbf", "", "xacb"]) {
          const compiled = RegexCompiler.compile(source);
          assert.equal(compiled.strategy, "native");

          const expected = RegexEngine.match(compiled, subject);
          assert.equal(expected === null, ["", "xacb"].includes(subject));

          sinon.stub(compiled.regexp, "exec").returns(null);
          assert.deepEqual(RegexEngine.match(compiled, subject), expected);

          assert.isNotNull(compiled.regexpCheck);
          assert.equal(compiled.regexpStart === null, expected === null);
        }
      });

      // A top-level alternative would make Safari's engine miss this match in the
      // check, since the pattern has a ^. The engine of Node doesn't have that bug.
      it("adds no top-level alternative to the check", () => {
        const compiled = RegexCompiler.compile("(?:a|b)*$(?<=c)|^b");
        sinon.stub(compiled.regexp, "exec").returns(null);

        assert.deepEqual(
          RegexEngine.match(compiled, "aac", {startPosition: 1}),
          {start: 3, end: 3, captures: [null]},
        );

        assert.equal(
          compiled.regexpCheck.source,
          "(?:(?:a|b)*(?=\\n?$)(?<=c)|^b|(?![^])())",
        );
      });

      it("returns null without trying each start when there is no match", () => {
        const compiled = compileGivingUp("(a|c)+[bd]");

        assert.isNull(RegexEngine.match(compiled, "xacac"));

        sinon.assert.calledOnce(compiled.regexpCheck.exec);
        sinon.assert.notCalled(compiled.regexpStart.exec);
      });

      // PCRE2 misses these matches, see putLaterCharacter()
      it("misses a match when the letter doesn't come again", () => {
        const source = "(?=a)(b|c)*A";
        const missed = "xa" + "x".repeat(6_000);

        for (const startsGivenUp of [[], [1]]) {
          const compiled = compileGivingUp(
            source,
            {caseless: true},
            startsGivenUp,
          );

          assert.isNull(RegexEngine.match(compiled, missed));

          assert.deepEqual(RegexEngine.match(compiled, missed + "a"), {
            start: 1,
            end: 2,
            captures: [null, null],
          });
        }
      });

      it("tries only the start position when anchored", () => {
        const compiled = compileGivingUp("(a|c)*b", {}, [0, 1]);

        const matchAnchored = (startPosition) =>
          RegexEngine.match(compiled, "xacb", {
            anchored: true,
            startPosition: startPosition,
          });

        assert.deepEqual(matchAnchored(1), {
          start: 1,
          end: 4,
          captures: [null, {start: 2, end: 3}],
        });

        assert.isNull(matchAnchored(0));

        sinon.assert.calledTwice(compiled.regexpStart.exec);
        sinon.assert.notCalled(compiled.regexpCheck.exec);
      });

      it("keeps a start inside a surrogate pair skipped", () => {
        const compiled = RegexCompiler.compile("(?<!b)(?:a|c)*", {
          unicode: true,
        });

        assert.equal(compiled.strategy, "native");

        const regexp = compiled.regexp;
        const nativeExec = regexp.exec.bind(regexp);
        const exec = sinon.stub(regexp, "exec");

        // The first search matches between the halves of the emoji
        exec.onFirstCall().callsFake(nativeExec);

        exec.onSecondCall().callsFake(() => {
          regexp.lastIndex = 0;
          return null;
        });

        assert.deepEqual(
          RegexEngine.match(compiled, "b😀ac", {startPosition: 1}),
          {start: 3, end: 5, captures: [null]},
        );

        sinon.assert.calledTwice(exec);
      });

      it("skips a start inside a surrogate pair when trying each start", () => {
        const compiled = compileGivingUp("(?<!b)(?:a|c)*", {unicode: true});

        assert.deepEqual(
          RegexEngine.match(compiled, "b😀ac", {startPosition: 1}),
          {start: 3, end: 5, captures: [null]},
        );
      });

      it("skips a start inside a CRLF when trying each start", () => {
        const compiled = compileGivingUp("[^a](?:b|c)+", {newline: "crlf"});

        assert.isNull(RegexEngine.match(compiled, "a\r\nb"));
        assert.equal(RegexEngine.match(compiled, "a\r\nb b").start, 4);
      });

      it("matches only up to the first newline with firstline", () => {
        const compiled = compileGivingUp("(a|c)+b", {}, [1]);
        const runOpts = {firstline: true};

        assert.deepEqual(RegexEngine.match(compiled, "xacb\n", runOpts), {
          start: 1,
          end: 4,
          captures: [null, {start: 2, end: 3}],
        });

        assert.equal(RegexEngine.match(compiled, "x\nacb").start, 2);
        assert.isNull(RegexEngine.match(compiled, "x\nacb", runOpts));
      });

      it("stops at a start that exceeds a limit in the interpreter", () => {
        const compiled = compileGivingUp("(a+)+x|b", {}, [0]);

        // A limit verb in the pattern or a limit option would skip the native engine
        compiled.startOptionSettings.matchLimit = 50;

        // Short enough for the native engine to run first
        const subject = "a".repeat(14) + "b";

        assert.isNull(RegexEngine.match(compiled, subject));

        assert.deepEqual(
          RegexEngine.match(compiled, subject, {reportErrors: true}),
          {limitError: "match_limit"},
        );

        sinon.assert.calledTwice(compiled.regexpStart.exec);
      });

      it("doesn't check a pattern without a repeated group", () => {
        const compiled = compileGivingUp("(a)c+b");

        assert.isNull(RegexEngine.match(compiled, "acb"));

        sinon.assert.notCalled(compiled.regexpCheck.exec);
        sinon.assert.notCalled(compiled.regexpStart.exec);
      });

      it("doesn't check in another browser", () => {
        const compiled = compileGivingUp("(a|c)+b");

        for (const vendor of ["Google Inc.", "", undefined]) {
          setVendor(vendor);
          assert.isNull(RegexEngine.match(compiled, "acb"));
        }

        sinon.assert.notCalled(compiled.regexpCheck.exec);
        sinon.assert.notCalled(compiled.regexpStart.exec);
      });
    });

    describe("several repeated groups in Safari", () => {
      beforeEach(() => setVendor("Apple Computer, Inc."));
      afterEach(restoreVendor);

      const compileSplit = (source, opts = {}) => {
        const compiled = RegexCompiler.compile(source, opts);

        assert.equal(compiled.strategy, "native");
        assert.isTrue(compiled.regexp.source.startsWith("(?<=)"));

        return compiled;
      };

      // The engine of Node doesn't have Safari's bug, so these check that the split
      // source is the one that matches, and that its result is the server's
      for (const [source, subject, expected] of [
        [
          "((c+)+)+c",
          "cca",
          {start: 0, end: 2, captures: [null, [0, 1], [0, 1]]},
        ],
        ["(?:(?:c*)+)+c", "ca", {start: 0, end: 1, captures: [null]}],
        [
          "((b|bb)+)+b",
          "bba",
          {start: 0, end: 2, captures: [null, [0, 1], [0, 1]]},
        ],
        [
          "((?:c){2,}|b+)+b",
          "bbd",
          {start: 0, end: 2, captures: [null, [0, 1]]},
        ],
        [
          "(c(d)+)|([b]+){2,}b",
          "bbbc",
          {start: 0, end: 3, captures: [null, null, null, [1, 2]]},
        ],
      ]) {
        it(`matches ${source} like the server`, () => {
          assert.deepEqual(
            RegexEngine.match(compileSplit(source), subject),
            withSpans(expected),
          );
        });
      }

      it("takes a capture from an earlier copy when the last one has none", () => {
        const compiled = compileSplit("(a|b)+(?:c)+");

        assert.deepEqual(
          RegexEngine.match(compiled, "xbcc"),
          withSpans({start: 1, end: 4, captures: [null, [1, 2]]}),
        );
      });

      // A split can't give these captures, or RegExp matches the repeats wrong
      for (const [source, subject, expected] of [
        [
          "((c*)+)+c",
          "ca",
          {start: 0, end: 1, captures: [null, [0, 0], [0, 0]]},
        ],
        [
          "((b?)+)+b",
          "ba",
          {start: 0, end: 1, captures: [null, [0, 0], [0, 0]]},
        ],
        [
          "((c){2,}|b*)+b",
          "bd",
          {start: 0, end: 1, captures: [null, [0, 0], null]},
        ],
        [
          "(c()+)|([b]*){2,}b",
          "bc",
          {start: 0, end: 1, captures: [null, null, null, [0, 0]]},
        ],
        [
          "(?:(a)|b)+(?:c)+",
          "aabbc",
          {start: 0, end: 5, captures: [null, [1, 2]]},
        ],
        ["(?:(a)|b)+(?:c)+", "xbc", {start: 1, end: 3, captures: [null, null]}],
        [
          "(?:(?:(a|x)|b)+c)+d",
          "axcbcd",
          {start: 0, end: 6, captures: [null, [1, 2]]},
        ],
        ["(?:[ab]?|bc){0,2}b", "bcab", {start: 0, end: 1, captures: [null]}],
      ]) {
        it(`matches ${source} on the interpreter, on "${subject}"`, () => {
          const compiled = RegexCompiler.compile(source);

          assert.equal(compiled.strategy, "interpreted");

          assert.deepEqual(
            RegexEngine.match(compiled, subject),
            withSpans(expected),
          );
        });
      }

      it("takes a capture from the last copy when it has one", () => {
        const compiled = compileSplit("(a|b)+(?:c)+");

        assert.deepEqual(
          RegexEngine.match(compiled, "abc"),
          withSpans({start: 0, end: 3, captures: [null, [1, 2]]}),
        );
      });

      it("takes a capture from the latest of several earlier copies", () => {
        const compiled = compileSplit("(?:(a|x)+c)+d");

        assert.deepEqual(
          RegexEngine.match(compiled, "axcacd"),
          withSpans({start: 0, end: 6, captures: [null, [3, 4]]}),
        );
      });

      it("returns no capture when no copy has one", () => {
        const compiled = compileSplit("(?:(a|b)+|d)(?:c)+");

        assert.deepEqual(RegexEngine.match(compiled, "xdc"), {
          start: 1,
          end: 3,
          captures: [null, null],
        });
      });

      it("matches a backreference into a repeated group on the interpreter", () => {
        const compiled = RegexCompiler.compile("(a|b)+(?:c)+\\1");

        assert.equal(compiled.strategy, "interpreted");

        assert.deepEqual(
          RegexEngine.match(compiled, "abcb"),
          withSpans({start: 0, end: 4, captures: [null, [1, 2]]}),
        );

        assert.isNull(RegexEngine.match(compiled, "abca"));
      });

      it("matches at the start position when anchored", () => {
        const compiled = compileSplit("(a|b)+(?:c)+");

        const matchAnchored = (startPosition) =>
          RegexEngine.match(compiled, "xabc", {
            anchored: true,
            startPosition: startPosition,
          });

        assert.deepEqual(
          matchAnchored(1),
          withSpans({start: 1, end: 4, captures: [null, [2, 3]]}),
        );

        assert.isNull(matchAnchored(0));

        assert.equal(
          compiled.regexpSticky.source,
          "(?<=)(a|b)(a|b)*(?:c)(?:c)*",
        );
      });

      it("tries each start when the engine gives up", () => {
        const compiled = compileSplit("(a|b)+(?:c)+");
        sinon.stub(compiled.regexp, "exec").returns(null);

        assert.deepEqual(
          RegexEngine.match(compiled, "xabc"),
          withSpans({start: 1, end: 4, captures: [null, [2, 3]]}),
        );

        const jsSource = "(?<=)(a|b)(a|b)*(?:c)(?:c)*";

        assert.equal(compiled.regexpCheck.source, `(?:${jsSource}|(?![^])())`);
        assert.equal(compiled.regexpStart.source, `${jsSource}|()`);

        assert.isNull(RegexEngine.match(compiled, "xab"));
      });

      it("finds all matches", () => {
        const compiled = compileSplit("(a|b)+(?:c)+");

        assert.deepEqual(RegexEngine.matchGlobal(compiled, "abcxbcc"), [
          withSpans({start: 0, end: 3, captures: [null, [1, 2]]}),
          withSpans({start: 4, end: 7, captures: [null, [4, 5]]}),
        ]);
      });
    });

    describe("other patterns that Safari's engine gets wrong", () => {
      beforeEach(() => setVendor("Apple Computer, Inc."));
      afterEach(restoreVendor);

      // The engine of Node doesn't have Safari's bugs, so these check that the safe
      // source is the one that matches, and that its result is the server's
      for (const {name, source, opts, jsSource, subject, runOpts, expected} of [
        {
          name: "a lazy repeat of a group",
          source: "(?:a(?:ac)?)*?c",
          jsSource: "(?<=)(?:a(?:ac)?)*?c",
          subject: "aaca",
          expected: {start: 0, end: 3, captures: [null]},
        },
        {
          name: "a {0,n} repeat of a group",
          source: "(?:[ab]|bc){0,2}b",
          jsSource: "(?<=)(?:[ab]|bc){0,2}b",
          subject: "bcab",
          expected: {start: 0, end: 4, captures: [null]},
        },
        {
          name: "a capture in a lookahead",
          source: "(?=(b)*)a",
          jsSource: "(?<=)(?=(b)*)a",
          subject: "ba",
          expected: {start: 1, end: 2, captures: [null, null]},
        },
        {
          name: "an optional ^",
          source: "(?:^)?a",
          jsSource: "(?<=)(?:(?<![^]))?a",
          subject: "ba",
          expected: {start: 1, end: 2, captures: [null]},
        },
        {
          name: "a multiline ^ in a top-level alternation",
          source: "^|b",
          opts: {multiline: true},
          jsSource: "(?<=)(?:(?<![^])|(?<=\\n)(?!$))|b",
          subject: "a\nb",
          runOpts: {startPosition: 1},
          expected: {start: 2, end: 2, captures: [null]},
        },
        {
          name: "a ^ that opens a later one of three branches",
          source: "(?<=\\$)\\d|^x|\\d+",
          jsSource: "(?<=)(?<=\\$)\\d|(?<![^])x|\\d+",
          subject: "$12",
          expected: {start: 1, end: 2, captures: [null]},
        },
        {
          name: "a \\b next to an emoji",
          source: "(?:hi|yo){0,2}\\b.",
          opts: {unicode: true},
          jsSource:
            "(?<=)(?:hi|yo){0,2}(?:(?<=\\w)(?!\\w)|(?<!\\w)(?=\\w))[^\\n]",
          subject: "hi😀",
          expected: {start: 0, end: 4, captures: [null]},
        },
      ]) {
        it(`matches ${name} like the server`, () => {
          const compiled = RegexCompiler.compile(source, opts);

          assert.equal(compiled.strategy, "native");
          assert.equal(compiled.regexp.source, jsSource);

          assert.deepEqual(
            RegexEngine.match(compiled, subject, runOpts),
            withSpans(expected),
          );
        });
      }
    });

    it("doesn't match inside a surrogate pair on the native engine", () => {
      const compiled = RegexCompiler.compile("(?<!b)(?!b)", {unicode: true});

      assert.equal(compiled.strategy, "native");

      const expected = {start: 3, end: 3, captures: [null]};

      assert.deepEqual(RegexEngine.match(compiled, "b😀"), expected);

      assert.deepEqual(
        RegexEngine.match(compiled, "b😀", {startPosition: 1}),
        expected,
      );

      assert.isNull(
        RegexEngine.match(compiled, "b😀", {anchored: true, startPosition: 1}),
      );
    });

    it("returns null when the only match is inside a surrogate pair", () => {
      assert.isNull(match("(?<!^|b)(?!$|b)", "b😀", {unicode: true}));
    });

    it("firstline rejects a start past the first newline after one inside a surrogate pair", () => {
      const compiled = RegexCompiler.compile("(?<![b😀])(?![b😀])", {
        unicode: true,
      });

      assert.equal(compiled.strategy, "native");
      assert.equal(RegexEngine.match(compiled, "b😀\nc").start, 4);

      assert.isNull(RegexEngine.match(compiled, "b😀\nc", {firstline: true}));
    });
  });

  // A match limit forces the interpreter
  for (const [route, runOpts] of [
    ["native", {}],
    ["interpreted", {matchLimit: 1000}],
  ]) {
    // PCRE2 misses these matches, see putLaterCharacter()
    describe(`later character on the ${route} route`, () => {
      const span = (source, subject, extraRunOpts = {}, opts = {}) => {
        const compiled = RegexCompiler.compile(source, {
          caseless: true,
          ...opts,
        });

        assert.equal(compiled.strategy, "native");

        const result = RegexEngine.match(compiled, subject, {
          ...runOpts,
          ...extraRunOpts,
        });

        return result === null ? null : [result.start, result.end];
      };

      it("misses a match when the letter doesn't come again", () => {
        assert.isNull(span("(?=m)\\w*M", "m"));
        assert.isNull(span("(?=a)b?A", "xa"));
        assert.isNull(span("(?=a)b?A", "aba", {startPosition: 1}));
      });

      it("finds a match when the letter comes again", () => {
        assert.deepEqual(span("(?=m)\\w*M", "mM"), [0, 2]);
        assert.deepEqual(span("(?=a)b?A", "a a"), [0, 1]);
      });

      it("finds a match when PCRE2 looks for another letter", () => {
        assert.deepEqual(span("(?=a)b?A(?=bc)", "abc"), [0, 1]);
        assert.deepEqual(span("(?=a)b?As?", "a", {}, {unicode: true}), [0, 1]);
      });

      it("looks for any character when the pattern is compiled as anchored", () => {
        const run = {anchored: true};

        assert.isNull(span("(?=a)(?:|b)A", "ab", run));

        assert.isNull(span("(?=a)(?:|b)A", "a", run, {anchored: true}));

        assert.deepEqual(
          span("(?=a)(?:|b)A", "a\n", run, {anchored: true}),
          [0, 1],
        );
      });

      it("looks for the letter only in the last 5,000 bytes of an anchored run", () => {
        const anchored = {anchored: true};
        const unicode = {unicode: true};

        assert.isNull(span("(?=a)b?A", "a" + "x".repeat(4_998), anchored));

        assert.deepEqual(
          span("(?=a)b?A", "a" + "x".repeat(4_999), anchored),
          [0, 1],
        );

        // é is 2 bytes with unicode and 1 byte without it
        assert.isNull(span("(?=a)b?A", "a" + "é".repeat(2_500), anchored));

        assert.isNull(
          span("(?=a)b?A", "a" + "é".repeat(2_499), anchored, unicode),
        );

        assert.deepEqual(
          span("(?=a)b?A", "a" + "é".repeat(2_500), anchored, unicode),
          [0, 1],
        );
      });

      it("looks for the letter only in the last 5,000,000 bytes of any other run", () => {
        assert.isNull(span("(?=a)b?A", "a" + "x".repeat(4_999_998)));

        assert.deepEqual(span("(?=a)b?A", "a" + "x".repeat(4_999_999)), [0, 1]);
      });
    });
  }

  // A match limit forces the interpreter
  for (const [route, runOpts] of [
    ["native", {}],
    ["interpreted", {matchLimit: 1000}],
  ]) {
    describe(`newlines at line and match starts on the ${route} route`, () => {
      const starts = (source, subject, opts, extraRunOpts = {}) =>
        RegexEngine.matchGlobal(RegexCompiler.compile(source, opts), subject, {
          ...runOpts,
          ...extraRunOpts,
        }).map((result) => result.start);

      it("doesn't match multiline ^ after a newline at the subject end", () => {
        const opts = {multiline: true};

        assert.deepEqual(starts("^", "a\nb\n", opts), [0, 2]);
        assert.deepEqual(starts("^", "\n", opts), [0]);
        assert.deepEqual(starts("^", "", opts), [0]);
      });

      for (const newline of ["any", "anycrlf", "crlf"]) {
        it(`doesn't start a match between CR and LF under ${newline}`, () => {
          assert.deepEqual(starts("[^a]b", "a\r\nb", {newline}), []);
          assert.deepEqual(
            starts("\\s", "a\r\n\r\nb", {newline}),
            [1, 2, 3, 4],
          );
          assert.deepEqual(starts("\\sb", "a\r\nb b", {newline}), [4]);
        });
      }

      it("starts a match between CR and LF when the newline is a single character", () => {
        assert.deepEqual(starts("[^a]b", "a\r\nb", {}), [2]);
      });

      it("starts a match between CR and LF at the start position", () => {
        assert.deepEqual(
          starts("[^a]b", "a\r\nb", {newline: "crlf"}, {startPosition: 2}),
          [2],
        );
      });

      it("starts a match between CR and LF for an explicit newline", () => {
        assert.deepEqual(starts("\\nb", "a\r\nb", {newline: "crlf"}), [2]);
      });

      it("starts a match between CR and LF when it can start with LF but not with CR", () => {
        const subject = "a\r\nb";

        for (const newline of ["any", "anycrlf", "crlf"]) {
          assert.deepEqual(starts("[\\t-\\f]b", subject, {newline}), [2]);
        }

        const opts = {newline: "crlf"};

        assert.deepEqual(starts("[^\\x0b-\\x20]b", subject, opts), [2]);
        assert.deepEqual(starts("[\\t-\\f]b|\\p{L}x", subject, opts), []);

        assert.deepEqual(
          starts("[\\t-\\f]b", subject, {...opts, no_start_optimize: true}),
          [],
        );
      });

      it("doesn't start a match between CR and LF for an explicit newline after ^ or .*", () => {
        const opts = {multiline: true, newline: "any"};

        assert.deepEqual(starts("^\\n", "a\r\nb", opts), []);
        assert.deepEqual(starts(".*\\nb", "a\r\nb", opts), []);
      });

      it("firstline rejects a start past the first newline after a skipped one", () => {
        assert.deepEqual(
          starts("[^a]b", "a\r\nb b", {newline: "crlf"}, {firstline: true}),
          [],
        );
      });
    });
  }

  // A match limit forces the interpreter
  for (const [route, runOpts] of [
    ["native", {}],
    ["interpreted", {matchLimit: 1000}],
  ]) {
    describe(`. and \\N under the crlf newline on the ${route} route`, () => {
      const spans = (source, subject, opts = {newline: "crlf"}) =>
        RegexEngine.matchGlobal(
          RegexCompiler.compile(source, opts),
          subject,
          runOpts,
        ).map((result) => [result.start, result.end]);

      it("don't match a CR before an LF", () => {
        assert.deepEqual(spans("a.*", "ab\r\nc"), [[0, 2]]);
        assert.deepEqual(spans("a\\N+", "ab\r\nc"), [[0, 2]]);
        assert.deepEqual(spans("(*CRLF)a.*", "ab\r\nc", {}), [[0, 2]]);
      });

      it("match a lone CR or LF", () => {
        assert.deepEqual(spans(".+", "a\rb\n"), [[0, 4]]);
        assert.deepEqual(spans("\\N+", "a\n\r"), [[0, 3]]);
      });

      it("only \\N stops before CRLF with dotall", () => {
        const opts = {dotall: true, newline: "crlf"};

        assert.deepEqual(spans("a.*", "ab\r\nc", opts), [[0, 5]]);
        assert.deepEqual(spans("a\\N*", "ab\r\nc", opts), [[0, 2]]);
      });

      it("don't match a CR before an LF in a lookbehind", () => {
        assert.deepEqual(spans("(?<=.)\\n", "a\r\n\n"), [[3, 4]]);
      });

      it("leave the CRLF to a following \\R", () => {
        for (const source of [".*\\R", "\\N{0,2}\\R"]) {
          assert.deepEqual(spans(source, "a\r\n"), [[0, 3]]);
          assert.deepEqual(spans(source, "\r\n"), [[0, 2]]);
        }
      });
    });
  }

  // A match limit forces the interpreter
  for (const [route, runOpts] of [
    ["native", {}],
    ["interpreted", {matchLimit: 1000}],
  ]) {
    describe(`\\R at a CRLF on the ${route} route`, () => {
      const spans = (source, subject, opts = {}) =>
        RegexEngine.matchGlobal(
          RegexCompiler.compile(source, opts),
          subject,
          runOpts,
        ).map((result) => [result.start, result.end]);

      for (const opts of [{}, {bsr_anycrlf: true}, {unicode: true}]) {
        const suffix = `with ${JSON.stringify(opts)}`;

        it(`never gives back the LF ${suffix}`, () => {
          assert.deepEqual(spans("\\R\\n", "\r\n", opts), []);
          assert.deepEqual(spans("\\R+\\n", "\r\n\r\n", opts), []);
          assert.deepEqual(spans("\\R+?\\n", "\r\n\r\n", opts), []);
          assert.deepEqual(spans("\\R{2}", "\r\n", opts), []);
          assert.deepEqual(spans("(\\R)\\n", "\r\n", opts), []);
        });

        it(`gives back a whole pair ${suffix}`, () => {
          assert.deepEqual(spans("\\R+\\r", "\r\n\r\n", opts), [[0, 3]]);
        });

        it(`matches a pair, a lone CR and a lone LF ${suffix}`, () => {
          assert.deepEqual(spans("\\R", "\r\r\n\n", opts), [
            [0, 1],
            [1, 3],
            [3, 4],
          ]);

          assert.deepEqual(spans("\\R\\n", "\r\n\n", opts), [[0, 3]]);
        });

        it(`doesn't split the pair in a lookbehind ${suffix}`, () => {
          assert.deepEqual(spans("(?<=\\R)", "\r\na", opts), [[2, 2]]);
          assert.deepEqual(spans("(?<=\\R\\n)a", "\r\na", opts), []);
          assert.deepEqual(spans("(?<=\\r\\R)a", "\r\na", opts), [[2, 3]]);
        });
      }
    });
  }

  describe("matchGlobal()", () => {
    const matchGlobal = (source, subject, opts = {}, runOpts = {}) =>
      RegexEngine.matchGlobal(
        RegexCompiler.compile(source, opts),
        subject,
        runOpts,
      );

    it("collects successive matches", () => {
      assert.deepEqual(matchGlobal("a", "abab"), [
        {start: 0, end: 1, captures: [null]},
        {start: 2, end: 3, captures: [null]},
      ]);
    });

    it("collects captures per match", () => {
      assert.deepEqual(matchGlobal("a(b)", "abab"), [
        {start: 0, end: 2, captures: [null, {start: 1, end: 2}]},
        {start: 2, end: 4, captures: [null, {start: 3, end: 4}]},
      ]);
    });

    it("returns an empty array without a match", () => {
      assert.deepEqual(matchGlobal("x", "ab"), []);
    });

    it("returns the limit error of a failed attempt when errors are reported", () => {
      const runOpts = {matchLimit: 50, reportErrors: true};

      assert.deepEqual(
        matchGlobal("x|(a+)+$", "x " + "a".repeat(20) + "c", {}, runOpts),
        {limitError: "match_limit"},
      );
    });

    it("returns the limit error of a retry after an empty match when errors are reported", () => {
      const runOpts = {matchLimit: 50, reportErrors: true};

      assert.deepEqual(
        matchGlobal("|(a+)+$", "a".repeat(20) + "c", {}, runOpts),
        {limitError: "match_limit"},
      );
    });

    it("returns the limit error of a retry at the first attempt's position when errors are reported", () => {
      assert.deepEqual(
        matchGlobal(
          "(?<=(?<=ab)c)(a+)+$|(?=x)",
          "abc" + "a".repeat(20) + "x",
          {unicode: true},
          {matchLimit: 50, reportErrors: true, startPosition: 3},
        ),
        {limitError: "match_limit"},
      );
    });

    it("stops at the default limit", () => {
      const subject = "x " + "a".repeat(24) + "b";

      assert.deepEqual(
        matchGlobal("x|(a+)+$", subject, {}, {reportErrors: true}),
        {limitError: "match_limit"},
      );

      assert.deepEqual(matchGlobal("x|(a+)+$", subject), [
        {start: 0, end: 1, captures: [null, null]},
      ]);
    }).timeout(30_000);

    it("continues at the previous match end", () => {
      assert.deepEqual(matchGlobal("a\\Kb", "abab"), [
        {start: 1, end: 2, captures: [null]},
        {start: 3, end: 4, captures: [null]},
      ]);
    });

    it("advances past an empty match", () => {
      assert.deepEqual(matchGlobal("a*", "ab"), [
        {start: 0, end: 1, captures: [null]},
        {start: 1, end: 1, captures: [null]},
        {start: 2, end: 2, captures: [null]},
      ]);
    });

    it("reports a successful anchored retry after an empty match", () => {
      assert.deepEqual(matchGlobal("|a", "a"), [
        {start: 0, end: 0, captures: [null]},
        {start: 0, end: 1, captures: [null]},
        {start: 1, end: 1, captures: [null]},
      ]);
    });

    it("matches once on an empty subject", () => {
      assert.deepEqual(matchGlobal("", ""), [
        {start: 0, end: 0, captures: [null]},
      ]);
    });

    it("advances over a CRLF pair as one newline", () => {
      assert.deepEqual(matchGlobal("", "\r\n", {newline: "crlf"}), [
        {start: 0, end: 0, captures: [null]},
        {start: 2, end: 2, captures: [null]},
      ]);
    });

    it("advances into a CRLF pair with the lf convention", () => {
      assert.deepEqual(matchGlobal("", "\r\n"), [
        {start: 0, end: 0, captures: [null]},
        {start: 1, end: 1, captures: [null]},
        {start: 2, end: 2, captures: [null]},
      ]);
    });

    it("advances over an astral character in unicode mode", () => {
      assert.deepEqual(matchGlobal("x*", "😀", {unicode: true}), [
        {start: 0, end: 0, captures: [null]},
        {start: 2, end: 2, captures: [null]},
      ]);
    });

    it("doesn't match inside surrogate pairs in unicode mode", () => {
      assert.deepEqual(matchGlobal("(?<!b)", "b😀😀b", {unicode: true}), [
        {start: 0, end: 0, captures: [null]},
        {start: 3, end: 3, captures: [null]},
        {start: 5, end: 5, captures: [null]},
      ]);
    });

    it("anchored continues while matches are adjacent", () => {
      assert.deepEqual(matchGlobal("a", "aab", {}, {anchored: true}), [
        {start: 0, end: 1, captures: [null]},
        {start: 1, end: 2, captures: [null]},
      ]);
    });

    it("anchored stops at the first failed position", () => {
      assert.deepEqual(matchGlobal("a", "aba", {}, {anchored: true}), [
        {start: 0, end: 1, captures: [null]},
      ]);
    });

    it("anchored still advances past a rejected empty retry", () => {
      assert.deepEqual(matchGlobal("a*", "ab", {}, {anchored: true}), [
        {start: 0, end: 1, captures: [null]},
        {start: 1, end: 1, captures: [null]},
        {start: 2, end: 2, captures: [null]},
      ]);
    });

    it("starts at the start position", () => {
      assert.deepEqual(matchGlobal("a", "abab", {}, {startPosition: 1}), [
        {start: 2, end: 3, captures: [null]},
      ]);
    });

    it("returns an empty array with the start position past the subject", () => {
      assert.deepEqual(matchGlobal("a", "ab", {}, {startPosition: 3}), []);
    });

    it("applies scan flags to every attempt", () => {
      assert.deepEqual(matchGlobal("a*", "ab", {}, {notempty: true}), [
        {start: 0, end: 1, captures: [null]},
      ]);
    });

    it("continues at a match end inside a character", () => {
      assert.deepEqual(matchGlobal("\\C", "éa", {unicode: true}), [
        {start: 0, end: 0.25, captures: [null]},
        {start: 0.25, end: 1, captures: [null]},
        {start: 1, end: 2, captures: [null]},
      ]);
    });

    it("goes on from the next character when a match can't start inside one", () => {
      assert.deepEqual(matchGlobal("\\S\\C", "€€", {unicode: true}), [
        {start: 0, end: 1.25, captures: [null]},
      ]);
    });

    it("stops when PCRE2 thinks that a match has more characters than are left", () => {
      assert.deepEqual(matchGlobal("(aa|b\\1?)", "bab"), [
        {start: 0, end: 1, captures: [null, {start: 0, end: 1}]},
      ]);
    });

    it("advances over one byte from an empty match inside a character", () => {
      assert.deepEqual(matchGlobal("^\\C|", "😀", {unicode: true}), [
        {start: 0, end: 0.25, captures: [null]},
        {start: 0.25, end: 0.25, captures: [null]},
        {start: 0.5, end: 0.5, captures: [null]},
        {start: 0.75, end: 0.75, captures: [null]},
        {start: 2, end: 2, captures: [null]},
      ]);
    });

    it("steps by one byte after an empty match with stepsByByte in unicode mode", () => {
      const starts = (subject, opts, runOpts) =>
        matchGlobal("x*", subject, opts, runOpts).map(({start}) => start);

      const unicode = {unicode: true};
      const stepsByByte = {stepsByByte: true};

      assert.deepEqual(starts("é", unicode, stepsByByte), [0, 0.25, 1]);

      assert.deepEqual(
        starts("a😀", unicode, stepsByByte),
        [0, 1, 1.25, 1.5, 1.75, 3],
      );

      assert.deepEqual(starts("a😀", unicode, {}), [0, 1, 3]);
      assert.deepEqual(starts("é", {}, stepsByByte), [0, 1]);
    });

    it("steps over a CRLF pair as one newline with stepsByByte", () => {
      assert.deepEqual(
        matchGlobal(
          "x*",
          "é\r\na",
          {newline: "crlf", unicode: true},
          {stepsByByte: true},
        ).map(({start}) => start),
        [0, 0.25, 1, 3, 4],
      );
    });

    it("fails on a match that ends before its start", () => {
      assert.deepEqual(matchGlobal("\\C[^x]*\\C", "😀", {unicode: true}), {
        internalError: true,
      });
    });

    it("fails on a match that \\K starts before the previous match end", () => {
      assert.deepEqual(matchGlobal(".?\\K\\C", "é", {unicode: true}), {
        internalError: true,
      });
    });

    it("finds every empty match reported after \\K", () => {
      assert.deepEqual(matchGlobal("a\\K", "aaaa"), [
        {start: 1, end: 1, captures: [null]},
        {start: 2, end: 2, captures: [null]},
        {start: 3, end: 3, captures: [null]},
        {start: 4, end: 4, captures: [null]},
      ]);
    });

    it("stops at an empty match reported at the subject's end after \\K", () => {
      assert.deepEqual(matchGlobal("(a)?\\K", "aa"), [
        {start: 1, end: 1, captures: [null, {start: 0, end: 1}]},
        {start: 2, end: 2, captures: [null, {start: 1, end: 2}]},
      ]);
    });

    it("advances over a CRLF pair after an empty match reported after \\K", () => {
      assert.deepEqual(matchGlobal("a?\\K", "aa\r\n", {newline: "crlf"}), [
        {start: 1, end: 1, captures: [null]},
        {start: 2, end: 2, captures: [null]},
        {start: 4, end: 4, captures: [null]},
      ]);
    });

    it("counts an empty match found again from its own start once", () => {
      assert.deepEqual(matchGlobal("a\\K|(?!a)", "ab"), [
        {start: 1, end: 1, captures: [null]},
        {start: 2, end: 2, captures: [null]},
      ]);
    });

    it("counts an empty match found again with other captures twice", () => {
      assert.deepEqual(matchGlobal("(a)\\K|(?!a)", "ab"), [
        {start: 1, end: 1, captures: [null, {start: 0, end: 1}]},
        {start: 1, end: 1, captures: [null, null]},
        {start: 2, end: 2, captures: [null, null]},
      ]);
    });

    it("counts an empty match found again with the same selected captures once", () => {
      const runOpts = {selectCaptures: () => []};

      assert.deepEqual(matchGlobal("(a)\\K|(?!a)", "ab", {}, runOpts), [
        {start: 1, end: 1, captures: [null, {start: 0, end: 1}]},
        {start: 2, end: 2, captures: [null, null]},
      ]);
    });

    it("moves on by the length of a retry reported later after \\K", () => {
      assert.deepEqual(matchGlobal("|a\\Kb", "ab"), [
        {start: 0, end: 0, captures: [null]},
        {start: 1, end: 2, captures: [null]},
        {start: 1, end: 1, captures: [null]},
        {start: 2, end: 2, captures: [null]},
      ]);
    });

    it("moves on by the length in bytes of a retry reported later after \\K", () => {
      assert.deepEqual(matchGlobal("|é\\Ka", "éa", {unicode: true}), [
        {start: 0, end: 0, captures: [null]},
        {start: 1, end: 2, captures: [null]},
        {start: 0.25, end: 0.25, captures: [null]},
        {start: 1, end: 1, captures: [null]},
        {start: 2, end: 2, captures: [null]},
      ]);
    });

    it("(*NOTEMPTY) applies to every attempt", () => {
      assert.deepEqual(matchGlobal("(*NOTEMPTY)a??", "aa"), [
        {start: 0, end: 1, captures: [null]},
        {start: 1, end: 2, captures: [null]},
      ]);
    });

    it("(*NOTEMPTY_ATSTART) looks at the start position of each attempt", () => {
      assert.deepEqual(matchGlobal("(*NOTEMPTY_ATSTART)a??", "aab"), [
        {start: 0, end: 1, captures: [null]},
        {start: 1, end: 2, captures: [null]},
        {start: 3, end: 3, captures: [null]},
      ]);
    });

    it("notemptyAtStart searches on from the start of an empty match", () => {
      assert.deepEqual(matchGlobal("", "aa", {}, {notemptyAtStart: true}), [
        {start: 1, end: 1, captures: [null]},
        {start: 2, end: 2, captures: [null]},
      ]);
    });

    it("judges the first line by the byte after a match end inside a character", () => {
      // The second byte of Å is 0x85, a newline with the any convention
      assert.deepEqual(
        matchGlobal(
          "^\\C|b",
          "Åb",
          {newline: "any", unicode: true},
          {firstline: true},
        ),
        [{start: 0, end: 0.25, captures: [null]}],
      );
    });

    it("keeps the first newline past match ends inside characters", () => {
      assert.deepEqual(
        matchGlobal("\\C", "é\nb", {unicode: true}, {firstline: true}),
        [
          {start: 0, end: 0.25, captures: [null]},
          {start: 0.25, end: 1, captures: [null]},
          {start: 1, end: 2, captures: [null]},
          {start: 2, end: 3, captures: [null]},
        ],
      );
    });

    it("looks for the next newline after the character that a match ends inside of", () => {
      assert.deepEqual(
        matchGlobal(
          "^\\C|a",
          "\u2028a",
          {newline: "any", unicode: true},
          {firstline: true},
        ),
        [
          {start: 0, end: 0.25, captures: [null]},
          {start: 1, end: 2, captures: [null]},
        ],
      );
    });

    it("recomputes the firstline bound per attempt", () => {
      assert.deepEqual(matchGlobal("[a-d]", "ab\ncd", {}, {firstline: true}), [
        {start: 0, end: 1, captures: [null]},
        {start: 1, end: 2, captures: [null]},
      ]);
    });
  });

  describe("parseCompileOption()", () => {
    const buildAcc = () => ({
      anchored: false,
      engineOpts: {},
      firstline: false,
      unicodeOption: false,
    });

    it("classifies an engine option atom as compile and enables the engine opt", () => {
      const acc = buildAcc();
      const kind = RegexEngine.parseCompileOption(Type.atom("caseless"), acc);

      assert.equal(kind, "compile");
      assert.deepEqual(acc.engineOpts, {caseless: true});
    });

    it("classifies anchored and sets the anchored flag", () => {
      const acc = buildAcc();
      const kind = RegexEngine.parseCompileOption(Type.atom("anchored"), acc);

      assert.equal(kind, "anchored");
      assert.isTrue(acc.anchored);
      assert.deepEqual(acc.engineOpts, {anchored: true});
    });

    it("classifies firstline as compile and sets the firstline flag", () => {
      const acc = buildAcc();
      const kind = RegexEngine.parseCompileOption(Type.atom("firstline"), acc);

      assert.equal(kind, "compile");
      assert.isTrue(acc.firstline);
      assert.deepEqual(acc.engineOpts, {});
    });

    it("classifies no_start_optimize as compile", () => {
      const acc = buildAcc();

      const kind = RegexEngine.parseCompileOption(
        Type.atom("no_start_optimize"),
        acc,
      );

      assert.equal(kind, "compile");
      assert.deepEqual(acc.engineOpts, {no_start_optimize: true});
    });

    it("classifies unicode as compile and sets the unicode option flag", () => {
      const acc = buildAcc();
      const kind = RegexEngine.parseCompileOption(Type.atom("unicode"), acc);

      assert.equal(kind, "compile");
      assert.isTrue(acc.unicodeOption);
      assert.deepEqual(acc.engineOpts, {});
    });

    it("classifies bsr_anycrlf as dual and enables the engine opt", () => {
      const acc = buildAcc();

      const kind = RegexEngine.parseCompileOption(
        Type.atom("bsr_anycrlf"),
        acc,
      );

      assert.equal(kind, "dual");
      assert.deepEqual(acc.engineOpts, {bsr_anycrlf: true});
    });

    it("classifies bsr_unicode as dual and disables the bsr_anycrlf engine opt", () => {
      const acc = buildAcc();

      const kind = RegexEngine.parseCompileOption(
        Type.atom("bsr_unicode"),
        acc,
      );

      assert.equal(kind, "dual");
      assert.deepEqual(acc.engineOpts, {bsr_anycrlf: false});
    });

    it("classifies a newline tuple as dual and sets the newline type", () => {
      const acc = buildAcc();
      const option = Type.tuple([Type.atom("newline"), Type.atom("crlf")]);
      const kind = RegexEngine.parseCompileOption(option, acc);

      assert.equal(kind, "dual");
      assert.deepEqual(acc.engineOpts, {newline: "crlf"});
    });

    it("returns invalid for an unknown atom", () => {
      const kind = RegexEngine.parseCompileOption(Type.atom("bam"), buildAcc());

      assert.equal(kind, "invalid");
    });

    it("returns invalid for a newline tuple with an invalid type", () => {
      const option = Type.tuple([Type.atom("newline"), Type.atom("abc")]);
      const kind = RegexEngine.parseCompileOption(option, buildAcc());

      assert.equal(kind, "invalid");
    });

    it("returns invalid for a term that is not an atom or a tuple", () => {
      const kind = RegexEngine.parseCompileOption(Type.integer(1), buildAcc());

      assert.equal(kind, "invalid");
    });
  });

  describe("parseCompileOptions()", () => {
    it("accumulates all the options", () => {
      const options = Type.list([
        Type.atom("anchored"),
        Type.atom("caseless"),
        Type.atom("firstline"),
        Type.atom("unicode"),
      ]);

      assert.deepEqual(RegexEngine.parseCompileOptions(options), {
        anchored: true,
        engineOpts: {anchored: true, caseless: true},
        export: false,
        firstline: true,
        unicodeOption: true,
      });
    });

    it("tells whether the export option is given", () => {
      const options = Type.list([Type.atom("export"), Type.atom("caseless")]);

      assert.deepEqual(RegexEngine.parseCompileOptions(options), {
        anchored: false,
        engineOpts: {caseless: true},
        export: true,
        firstline: false,
        unicodeOption: false,
      });
    });

    it("returns the defaults for an empty list", () => {
      assert.deepEqual(RegexEngine.parseCompileOptions(Type.list()), {
        anchored: false,
        engineOpts: {},
        export: false,
        firstline: false,
        unicodeOption: false,
      });
    });

    it("returns null on an invalid option", () => {
      const options = Type.list([Type.atom("caseless"), Type.atom("bad")]);

      assert.isNull(RegexEngine.parseCompileOptions(options));
    });

    it("returns null on a term that is not a list", () => {
      assert.isNull(RegexEngine.parseCompileOptions(Type.atom("caseless")));
    });

    it("returns null on an improper list", () => {
      const options = Type.improperList([
        Type.atom("caseless"),
        Type.atom("dotall"),
      ]);

      assert.isNull(RegexEngine.parseCompileOptions(options));
    });
  });

  describe("patternTuple()", () => {
    const ref = Type.reference("nonode@nohost", 0, [0, 1, 2, 3]);

    const patternTuple = (options, source) => {
      const parsedOptions = RegexEngine.parseCompileOptions(options);

      const compiled = RegexCompiler.compileBinary(
        Type.bitstring(source),
        parsedOptions.engineOpts,
      );

      return RegexEngine.patternTuple(
        RegexEngine.buildEntry(parsedOptions, compiled),
        ref,
      );
    };

    const expected = (captureCount, unicode, useCrlf) =>
      Type.tuple([
        Type.atom("re_pattern"),
        Type.integer(captureCount),
        Type.integer(unicode),
        Type.integer(useCrlf),
        ref,
      ]);

    it("holds the capture count and the ref", () => {
      assert.deepEqual(patternTuple(Type.list(), "(a)(b)"), expected(2, 0, 0));
    });

    it("sets the unicode flag with the unicode option", () => {
      assert.deepEqual(
        patternTuple(Type.list([Type.atom("unicode")]), "a"),
        expected(0, 1, 0),
      );
    });

    it("doesn't set the unicode flag with a UTF start option verb", () => {
      assert.deepEqual(patternTuple(Type.list(), "(*UTF)a"), expected(0, 0, 0));
    });

    it("sets the CRLF flag when CR LF is one newline", () => {
      assert.deepEqual(
        patternTuple(Type.list(), "(*CRLF)a"),
        expected(0, 0, 1),
      );
    });
  });

  describe("subjectOffsetMap()", () => {
    it("converts offsets of a binary subject", () => {
      const offsetMap = RegexEngine.subjectOffsetMap(
        Type.bitstring("aé"),
        "aé",
      );

      assert.equal(offsetMap.toByteOffset(2), 3);
      assert.equal(offsetMap.byteLength(), 3);
    });

    it("converts offsets of a char data list subject", () => {
      const subject = Type.list([Type.integer(97), Type.bitstring("é")]);
      const offsetMap = RegexEngine.subjectOffsetMap(subject, "aé");

      assert.equal(offsetMap.toByteOffset(2), 3);
      assert.equal(offsetMap.byteLength(), 3);
    });

    it("returns the same map again for a 64-byte binary subject", () => {
      const subject = Type.bitstring("é".repeat(32));
      const text = "é".repeat(32);

      assert.strictEqual(
        RegexEngine.subjectOffsetMap(subject, text),
        RegexEngine.subjectOffsetMap(subject, text),
      );
    });
  });

  describe("textFromBinary()", () => {
    it("maps every byte to one JS char in byte mode", () => {
      const binary = Bitstring.fromBytes([0x61, 0xe9, 0xff]);

      assert.equal(RegexEngine.textFromBinary(binary, false), "aéÿ");
    });

    it("maps the UTF-8 bytes of a text binary in byte mode", () => {
      assert.equal(
        RegexEngine.textFromBinary(Type.bitstring("é"), false),
        "\u00c3\u00a9",
      );
    });

    it("decodes UTF-8 in unicode mode", () => {
      assert.equal(
        RegexEngine.textFromBinary(Type.bitstring("aé"), true),
        "aé",
      );
    });

    it("returns null for a non-UTF-8 binary in unicode mode", () => {
      assert.isNull(
        RegexEngine.textFromBinary(Bitstring.fromBytes([0xff]), true),
      );
    });

    it("returns the same text again for a 64-byte binary in byte mode", () => {
      const binary = Bitstring.fromBytes(new Array(64).fill(0xe9));

      assert.equal(RegexEngine.textFromBinary(binary, false), "é".repeat(64));

      assert.equal(RegexEngine.textFromBinary(binary, false), "é".repeat(64));
    });

    it("returns the same text again for a 64-byte binary in unicode mode", () => {
      const binary = Type.bitstring("é".repeat(32));

      assert.equal(RegexEngine.textFromBinary(binary, true), "é".repeat(32));

      assert.equal(RegexEngine.textFromBinary(binary, true), "é".repeat(32));
    });

    it("returns null again for a 64-byte non-UTF-8 binary in unicode mode", () => {
      const binary = Bitstring.fromBytes(new Array(64).fill(0xff));

      assert.isNull(RegexEngine.textFromBinary(binary, true));
      assert.isNull(RegexEngine.textFromBinary(binary, true));
    });

    it("returns each mode's text for the same 64-byte binary", () => {
      const binary = Type.bitstring("é".repeat(32));

      assert.equal(RegexEngine.textFromBinary(binary, true), "é".repeat(32));

      assert.equal(
        RegexEngine.textFromBinary(binary, false),
        "\u00c3\u00a9".repeat(32),
      );
    });

    it("returns empty text for an empty binary in both modes", () => {
      assert.equal(RegexEngine.textFromBinary(Type.bitstring(""), false), "");
      assert.equal(RegexEngine.textFromBinary(Type.bitstring(""), true), "");

      assert.equal(
        RegexEngine.textFromBinary(Bitstring.fromBytes([]), false),
        "",
      );

      assert.equal(
        RegexEngine.textFromBinary(Bitstring.fromBytes([]), true),
        "",
      );
    });

    it("takes a lone surrogate as U+FFFD in both modes", () => {
      assert.equal(
        RegexEngine.textFromBinary(Type.bitstring("a\ud800"), false),
        "a\u00ef\u00bf\u00bd",
      );

      assert.equal(
        RegexEngine.textFromBinary(Type.bitstring("a\ud800"), true),
        "a\ufffd",
      );
    });

    // Sizes below and above the one from which texts are cached
    for (const charCount of [3, 100]) {
      describe(`with ${charCount} characters`, () => {
        const asciiText = "a".repeat(charCount);
        const nonAsciiText = "é".repeat(charCount);

        const fromText = (text) =>
          Bitstring.fromBytes(new TextEncoder().encode(text));

        it("keeps the decoded text on an ASCII binary in both modes", () => {
          for (const unicode of [false, true]) {
            const binary = fromText(asciiText);

            assert.equal(
              RegexEngine.textFromBinary(binary, unicode),
              asciiText,
            );

            assert.equal(Bitstring.cachedText(binary), asciiText);
          }
        });

        it("keeps the decoded text on a non-ASCII binary in unicode mode", () => {
          const binary = fromText(nonAsciiText);

          assert.equal(RegexEngine.textFromBinary(binary, true), nonAsciiText);
          assert.equal(Bitstring.cachedText(binary), nonAsciiText);
        });

        it("doesn't set the text of a non-ASCII binary in byte mode", () => {
          const binary = fromText(nonAsciiText);

          assert.equal(
            RegexEngine.textFromBinary(binary, false),
            "\u00c3\u00a9".repeat(charCount),
          );

          assert.isNull(Bitstring.cachedText(binary));
        });

        it("doesn't decode a binary that holds its text", () => {
          const asciiBinary = Type.bitstring(asciiText);
          const nonAsciiBinary = Type.bitstring(nonAsciiText);

          const callCount = countDecodeCalls(() => {
            RegexEngine.textFromBinary(asciiBinary, false);
            RegexEngine.textFromBinary(asciiBinary, true);
            RegexEngine.textFromBinary(nonAsciiBinary, true);
          });

          assert.equal(callCount, 0);
        });
      });
    }
  });

  describe("textFromLatin1Bytes()", () => {
    it("maps every byte to one JS char", () => {
      assert.equal(
        RegexEngine.textFromLatin1Bytes(new Uint8Array([0x61, 0xe9, 0xff])),
        "aéÿ",
      );
    });

    it("returns empty text for empty bytes", () => {
      assert.equal(RegexEngine.textFromLatin1Bytes(new Uint8Array([])), "");
    });

    it("maps ASCII bytes", () => {
      assert.equal(
        RegexEngine.textFromLatin1Bytes(new Uint8Array([0x00, 0x61, 0x7f])),
        "\u0000a\u007f",
      );
    });

    it("maps bytes 0x80-0x9f to the same code points", () => {
      assert.equal(
        RegexEngine.textFromLatin1Bytes(new Uint8Array([0x80, 0x8a, 0x9f])),
        "\u0080\u008a\u009f",
      );
    });

    it("maps bytes after a non-ASCII byte", () => {
      assert.equal(
        RegexEngine.textFromLatin1Bytes(new Uint8Array([0x61, 0xe9, 0x62])),
        "aéb",
      );
    });

    it("maps non-ASCII bytes past the first 4096 bytes", () => {
      const bytes = new Uint8Array(5000).fill(0xe9);
      bytes[0] = 0x61;

      assert.equal(
        RegexEngine.textFromLatin1Bytes(bytes),
        "a" + "é".repeat(4999),
      );
    });

    it("maps a non-ASCII byte past the first 4096 bytes", () => {
      const bytes = new Uint8Array(5000).fill(0x61);
      bytes[4999] = 0xe9;

      assert.equal(
        RegexEngine.textFromLatin1Bytes(bytes),
        "a".repeat(4999) + "é",
      );
    });
  });

  describe("textOffsetMap()", () => {
    it("converts offsets of a text", () => {
      const offsetMap = RegexEngine.textOffsetMap("aéb");

      assert.equal(offsetMap.toByteOffset(2), 3);
      assert.equal(offsetMap.byteLength(), 4);
    });
  });

  describe("textWithStandIns()", () => {
    const decode = (bytes) =>
      RegexEngine.textWithStandIns(Bitstring.fromBytes(bytes));

    it("keeps ASCII around a bad byte", () => {
      assert.equal(decode([0x61, 0xff, 0x62]), "a\udcffb");
    });

    it("keeps valid characters of 2 to 4 bytes around bad bytes", () => {
      const bytes = [
        0xff, 0xc3, 0xa9, 0xfe, 0xe2, 0x82, 0xac, 0xff, 0xf0, 0x9f, 0x98, 0x80,
        0xfe,
      ];

      assert.equal(decode(bytes), "\udcffé\udcfe€\udcff😀\udcfe");
    });

    it("gives each byte of a cut-off sequence a stand-in", () => {
      assert.equal(decode([0xe2, 0x82, 0x61]), "\udce2\udc82a");
      assert.equal(decode([0x61, 0xf0, 0x9f, 0x98]), "a\udcf0\udc9f\udc98");
    });

    it("gives a stray continuation byte a stand-in", () => {
      assert.equal(decode([0x80, 0xc3, 0xa9, 0xbf]), "\udc80é\udcbf");
    });

    it("gives each byte of an overlong encoding a stand-in", () => {
      assert.equal(decode([0xc0, 0x80]), "\udcc0\udc80");
      assert.equal(decode([0xe0, 0x80, 0x80]), "\udce0\udc80\udc80");
    });

    it("gives each byte of an encoded surrogate a stand-in", () => {
      assert.equal(decode([0xed, 0xa0, 0x80]), "\udced\udca0\udc80");
    });

    it("gives each byte of a code point above U+10FFFF a stand-in", () => {
      assert.equal(
        decode([0xf4, 0x90, 0x80, 0x80]),
        "\udcf4\udc90\udc80\udc80",
      );
    });

    it("keeps a byte order mark", () => {
      assert.equal(decode([0xef, 0xbb, 0xbf, 0xff]), "\ufeff\udcff");
    });

    it("leaves textFromBinary() returning null for the binary", () => {
      const binary = Bitstring.fromBytes(new Array(64).fill(0xff));

      assert.equal(RegexEngine.textWithStandIns(binary), "\udcff".repeat(64));
      assert.isNull(RegexEngine.textFromBinary(binary, true));
    });
  });
});
