"use strict";

import {
  assert,
  assertBoxedStrictEqual,
  countDecodeCalls,
  defineRuntimeGlobals,
} from "../../support/helpers.mjs";

import Bitstring from "../../../../assets/js/bitstring.mjs";
import RegexCompiler from "../../../../assets/js/erts/regex/regex_compiler.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("RegexCompiler", () => {
  describe("compile()", () => {
    it("compiles a pattern and keeps its source", () => {
      const compiled = RegexCompiler.compile("a+b", {caseless: true});

      assert.equal(compiled.source, "a+b");
      assert.equal(compiled.strategy, "native");
      assert.deepEqual(compiled.opts, {caseless: true});
    });

    it("returns the parse error as data on invalid pattern", () => {
      assert.deepEqual(RegexCompiler.compile("a{2,1}"), {
        error: {message: "numbers out of order in {} quantifier", position: 5},
      });
    });
  });

  describe("compileBinary()", () => {
    // (*UTF)é: ASCII verb bytes followed by the 2-byte UTF-8 encoding of é
    const utfVerbBytes = [0x28, 0x2a, 0x55, 0x54, 0x46, 0x29];

    it("expands bytes as latin-1 without the unicode option", () => {
      const compiled = RegexCompiler.compileBinary(
        Bitstring.fromBytes([0x61, 0xe9]),
        {},
      );

      assert.equal(compiled.source, "aé");
      assert.isUndefined(compiled.opts.unicode);
    });

    it("decodes bytes as UTF-8 with the unicode option", () => {
      const compiled = RegexCompiler.compileBinary(
        Bitstring.fromBytes([0xc3, 0xa9]),
        {
          unicode: true,
        },
      );

      assert.equal(compiled.source, "é");
      assert.isTrue(compiled.opts.unicode);
    });

    it("switches to UTF-8 with a UTF start option verb", () => {
      const compiled = RegexCompiler.compileBinary(
        Bitstring.fromBytes([...utfVerbBytes, 0xc3, 0xa9]),
        {},
      );

      assert.equal(compiled.source, "(*UTF)é");
      assert.isTrue(compiled.opts.unicode);
    });

    it("keeps latin-1 with a UTF start option verb when UTF is disabled", () => {
      const result = RegexCompiler.compileBinary(
        Bitstring.fromBytes([...utfVerbBytes, 0x61]),
        {never_utf: true},
      );

      assert.deepEqual(result, {
        error: {
          message: "using UTF is disabled by the application",
          position: 6,
        },
      });
    });

    it("disabled UTF error beats invalid UTF-8 in unicode mode", () => {
      const result = RegexCompiler.compileBinary(
        Bitstring.fromBytes([...utfVerbBytes, 0xff]),
        {never_utf: true, unicode: true},
      );

      assert.deepEqual(result, {
        error: {
          message: "using UTF is disabled by the application",
          position: 6,
        },
      });
    });

    it("returns a UTF-8 error with byte position in unicode mode", () => {
      const result = RegexCompiler.compileBinary(
        Bitstring.fromBytes([0x61, 0xff]),
        {
          unicode: true,
        },
      );

      assert.deepEqual(result, {
        error: {
          message: "UTF-8 error: illegal byte (0xfe or 0xff)",
          position: 1,
        },
      });
    });

    it("returns a UTF-8 error from the UTF start option verb switch", () => {
      const result = RegexCompiler.compileBinary(
        Bitstring.fromBytes([...utfVerbBytes, 0xff]),
        {},
      );

      assert.deepEqual(result, {
        error: {
          message: "UTF-8 error: illegal byte (0xfe or 0xff)",
          position: 6,
        },
      });
    });

    describe("wrong limit verb value before invalid UTF-8", () => {
      const compileInvalid = (verbs, opts) =>
        RegexCompiler.compileBinary(
          Bitstring.fromBytes([...new TextEncoder().encode(verbs), 0xff]),
          opts,
        );

      it("beats the UTF-8 error after a UTF start option verb", () => {
        assert.deepEqual(compileInvalid("(*UTF)(*LIMIT_MATCH=x)", {}), {
          error: {
            message: "(*VERB) not recognized or malformed",
            position: 20,
          },
        });
      });

      it("beats the UTF-8 error in unicode mode", () => {
        assert.deepEqual(compileInvalid("(*LIMIT_MATCH=x)", {unicode: true}), {
          error: {
            message: "(*VERB) not recognized or malformed",
            position: 14,
          },
        });
      });

      it("doesn't beat the UTF-8 error when the value is missing", () => {
        assert.deepEqual(compileInvalid("(*LIMIT_MATCH)", {unicode: true}), {
          error: {
            message: "UTF-8 error: illegal byte (0xfe or 0xff)",
            position: 14,
          },
        });
      });
    });

    it("converts parse error positions to byte offsets in unicode mode", () => {
      const result = RegexCompiler.compileBinary(
        Bitstring.fromBytes([0xc3, 0xa9, 0x28]),
        {unicode: true},
      );

      assert.deepEqual(result, {
        error: {message: "missing closing parenthesis", position: 3},
      });
    });

    it("keeps parse error positions as byte offsets in latin-1 mode", () => {
      const result = RegexCompiler.compileBinary(
        Bitstring.fromBytes([0xe9, 0x28]),
        {},
      );

      assert.deepEqual(result, {
        error: {message: "missing closing parenthesis", position: 2},
      });
    });

    it("doesn't decode a pattern that holds its text in unicode mode", () => {
      const pattern = Type.bitstring("é+");

      const callCount = countDecodeCalls(() => {
        const compiled = RegexCompiler.compileBinary(pattern, {unicode: true});
        assert.equal(compiled.source, "é+");
      });

      assert.equal(callCount, 0);
    });

    it("doesn't decode an ASCII pattern that holds its text in byte mode", () => {
      const pattern = Type.bitstring("a+");

      const callCount = countDecodeCalls(() => {
        const compiled = RegexCompiler.compileBinary(pattern, {});
        assert.equal(compiled.source, "a+");
      });

      assert.equal(callCount, 0);
    });
  });

  describe("compileText()", () => {
    it("compiles a pattern", () => {
      const compiled = RegexCompiler.compileText("a+b", {});

      assert.equal(compiled.strategy, "native");
      assert.instanceOf(compiled.regexp, RegExp);
    });

    it("converts only the low 32 bits of a parse error position", () => {
      const groups = Array.from(
        {length: 699},
        (_item, index) => `((?<=(?${index + 2})))`,
      );

      const result = RegexCompiler.compileText(
        `é😀(?<=(?1))${groups.join("")}(a)é`,
        {unicode: true},
      );

      assert.deepEqual(result, {
        error: {
          message: "lookbehind is too complicated",
          position: 65535 * 2 ** 32 + 7723,
        },
      });
    });

    it("converts parse error positions to byte offsets", () => {
      const result = RegexCompiler.compileText("é(", {unicode: true});

      assert.deepEqual(result, {
        error: {message: "missing closing parenthesis", position: 3},
      });
    });
  });

  describe("decodeUtf8()", () => {
    const decode = (bytes) => RegexCompiler.decodeUtf8(new Uint8Array(bytes));

    const assertError = (bytes, message, position) => {
      assert.deepEqual(decode(bytes), {
        error: {message: message, position: position},
      });
    };

    it("decodes empty input", () => {
      assert.deepEqual(decode([]), {text: ""});
    });

    it("decodes ASCII bytes", () => {
      assert.deepEqual(decode([0x61, 0x62, 0x63]), {text: "abc"});
    });

    it("decodes multi-byte characters of each length", () => {
      // a: 1 byte, é: 2 bytes, €: 3 bytes, 😀: 4 bytes
      assert.deepEqual(
        decode([0x61, 0xc3, 0xa9, 0xe2, 0x82, 0xac, 0xf0, 0x9f, 0x98, 0x80]),
        {text: "aé€😀"},
      );
    });

    it("decodes long input", () => {
      const text = "aé€😀".repeat(1500);
      const bytes = new TextEncoder().encode(text);

      assert.deepEqual(RegexCompiler.decodeUtf8(bytes), {text: text});
    });

    it("keeps a leading byte order mark", () => {
      assert.deepEqual(decode([0xef, 0xbb, 0xbf, 0x61]), {text: "\ufeffa"});
    });

    it("rejects isolated continuation byte", () => {
      assertError([0x80], "UTF-8 error: isolated byte with 0x80 bit set", 0);
    });

    it("rejects 0xfe and 0xff bytes", () => {
      assertError(
        [0x61, 0x62, 0xff],
        "UTF-8 error: illegal byte (0xfe or 0xff)",
        2,
      );
    });

    it("rejects truncated character with 1 byte missing at end", () => {
      assertError([0xe2, 0x82], "UTF-8 error: 1 byte missing at end", 0);
    });

    it("rejects truncated character with 2 bytes missing at end", () => {
      assertError([0x78, 0x79, 0xe2], "UTF-8 error: 2 bytes missing at end", 2);
    });

    it("rejects truncated character with 3 bytes missing at end", () => {
      assertError([0xf0], "UTF-8 error: 3 bytes missing at end", 0);
    });

    it("rejects truncated 5-byte character", () => {
      assertError(
        [0xf8, 0x88, 0x80, 0x80],
        "UTF-8 error: 1 byte missing at end",
        0,
      );
    });

    it("rejects bad byte 2 top bits", () => {
      assertError([0xc3, 0x28], "UTF-8 error: byte 2 top bits not 0x80", 0);
    });

    it("rejects bad byte 3 top bits", () => {
      assertError(
        [0xe2, 0x82, 0x28],
        "UTF-8 error: byte 3 top bits not 0x80",
        0,
      );
    });

    it("rejects bad byte 4 top bits", () => {
      assertError(
        [0xf0, 0x90, 0x80, 0x28],
        "UTF-8 error: byte 4 top bits not 0x80",
        0,
      );
    });

    it("rejects bad byte 5 top bits", () => {
      assertError(
        [0xf8, 0x88, 0x80, 0x80, 0x28],
        "UTF-8 error: byte 5 top bits not 0x80",
        0,
      );
    });

    it("rejects bad byte 6 top bits", () => {
      assertError(
        [0xfc, 0x84, 0x80, 0x80, 0x80, 0x28],
        "UTF-8 error: byte 6 top bits not 0x80",
        0,
      );
    });

    it("rejects overlong 2-byte sequence", () => {
      assertError([0xc0, 0x80], "UTF-8 error: overlong 2-byte sequence", 0);
    });

    it("rejects overlong 3-byte sequence", () => {
      assertError(
        [0xe0, 0x80, 0x80],
        "UTF-8 error: overlong 3-byte sequence",
        0,
      );
    });

    it("rejects overlong 4-byte sequence", () => {
      assertError(
        [0xf0, 0x80, 0x80, 0x80],
        "UTF-8 error: overlong 4-byte sequence",
        0,
      );
    });

    it("rejects overlong 5-byte sequence", () => {
      assertError(
        [0xf8, 0x80, 0x80, 0x80, 0x80],
        "UTF-8 error: overlong 5-byte sequence",
        0,
      );
    });

    it("rejects overlong 6-byte sequence", () => {
      assertError(
        [0xfc, 0x80, 0x80, 0x80, 0x80, 0x80],
        "UTF-8 error: overlong 6-byte sequence",
        0,
      );
    });

    it("rejects surrogate code points", () => {
      assertError(
        [0xed, 0xa0, 0x80],
        "UTF-8 error: code points 0xd800-0xdfff are not defined",
        0,
      );
    });

    it("rejects code points greater than 0x10ffff", () => {
      assertError(
        [0xf4, 0x90, 0x80, 0x80],
        "UTF-8 error: code points greater than 0x10ffff are not defined",
        0,
      );
    });

    it("rejects code points greater than 0x10ffff from 0xf5 lead byte", () => {
      assertError(
        [0xf5, 0x80, 0x80, 0x80],
        "UTF-8 error: code points greater than 0x10ffff are not defined",
        0,
      );
    });

    it("rejects 5-byte character with valid continuation bytes", () => {
      assertError(
        [0xf8, 0x88, 0x80, 0x80, 0x80],
        "UTF-8 error: 5-byte character is not allowed (RFC 3629)",
        0,
      );
    });

    it("rejects 6-byte character with valid continuation bytes", () => {
      assertError(
        [0xfc, 0x84, 0x80, 0x80, 0x80, 0x80],
        "UTF-8 error: 6-byte character is not allowed (RFC 3629)",
        0,
      );
    });
  });

  describe("encodeAst()", () => {
    it("writes a parsed pattern as text", () => {
      const {ast} = RegexCompiler.compile("ab(c)");

      assert.equal(RegexCompiler.encodeAst(ast), '[0,["ab",[26,1,null,"c"]]]');
    });
  });

  describe("exportedPatternTuple()", () => {
    it("builds an exported pattern with the parsed form as its code", () => {
      const {ast} = RegexCompiler.compile("(é)\\d");
      const source = Type.bitstring("(é)\\d");
      const options = Type.list([Type.atom("export"), Type.atom("unicode")]);

      // The same tuple as in test/elixir/hologram/regex_test.exs
      assertBoxedStrictEqual(
        RegexCompiler.exportedPatternTuple(source, options, ast),
        Type.tuple([
          Type.atom("re_exported_pattern"),
          Bitstring.fromBytes([
            ...[..."re-PCRE2"].map((char) => char.charCodeAt(0)),
            37,
            143,
            149,
            245,
            0,
            0,
          ]),
          source,
          options,
          Type.bitstring('S2RP0001[0,[[26,1,null,"é"],[5,"d",0]]]'),
        ]),
      );
    });

    it("builds an exported pattern of a non-ASCII pattern without the unicode option", () => {
      const source = Type.bitstring("é+");
      const options = Type.list([Type.atom("export")]);
      const {ast} = RegexCompiler.compileBinary(source, {});

      // The same tuple as in test/elixir/hologram/regex_test.exs
      assertBoxedStrictEqual(
        RegexCompiler.exportedPatternTuple(source, options, ast),
        Type.tuple([
          Type.atom("re_exported_pattern"),
          Bitstring.fromBytes([
            ...[..."re-PCRE2"].map((char) => char.charCodeAt(0)),
            48,
            243,
            170,
            246,
            0,
            0,
          ]),
          source,
          options,
          Type.bitstring('S2RP0001[0,["Ã",[2,1,null,0,"\u00A9"]]]'),
        ]),
      );
    });
  });

  describe("hasUtfStartOption()", () => {
    it("returns true for UTF verb at pattern start", () => {
      assert.isTrue(RegexCompiler.hasUtfStartOption("(*UTF)a"));
    });

    it("returns true for UTF8 alias", () => {
      assert.isTrue(RegexCompiler.hasUtfStartOption("(*UTF8)a"));
    });

    it("returns true for UTF verb after other option verbs", () => {
      assert.isTrue(RegexCompiler.hasUtfStartOption("(*UCP)(*CRLF)(*UTF)a"));
    });

    it("returns true for UTF verb after limit verb with value", () => {
      assert.isTrue(
        RegexCompiler.hasUtfStartOption("(*LIMIT_MATCH=100)(*UTF)a"),
      );
    });

    it("returns false without UTF verb", () => {
      assert.isFalse(RegexCompiler.hasUtfStartOption("abc"));
    });

    it("returns false for other option verbs only", () => {
      assert.isFalse(RegexCompiler.hasUtfStartOption("(*CRLF)a"));
    });

    it("returns false for UTF verb after backtracking verb", () => {
      assert.isFalse(RegexCompiler.hasUtfStartOption("(*COMMIT)(*UTF)a"));
    });

    it("returns false for UTF verb after unknown verb", () => {
      assert.isFalse(RegexCompiler.hasUtfStartOption("(*FOO)(*UTF)a"));
    });

    it("returns false for UTF verb not at pattern start", () => {
      assert.isFalse(RegexCompiler.hasUtfStartOption("a(*UTF)"));
    });

    it("returns false for unterminated verb", () => {
      assert.isFalse(RegexCompiler.hasUtfStartOption("(*UTF"));
    });

    it("returns false for UTF verb after limit verb without value", () => {
      assert.isFalse(RegexCompiler.hasUtfStartOption("(*LIMIT_MATCH)(*UTF)a"));
    });

    it("returns false for UTF verb before limit verb with a wrong value", () => {
      assert.isFalse(RegexCompiler.hasUtfStartOption("(*UTF)(*LIMIT_MATCH=x)"));
    });

    it("returns false for UTF verb after option verb with unexpected value", () => {
      assert.isFalse(RegexCompiler.hasUtfStartOption("(*CRLF=5)(*UTF)a"));
    });

    it("returns false for empty source", () => {
      assert.isFalse(RegexCompiler.hasUtfStartOption(""));
    });
  });
});
