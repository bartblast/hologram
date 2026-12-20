"use strict";

import {assert} from "../../support/helpers.mjs";
import {runsLiteral} from "../../support/unicode_runs.mjs";

import IdentifierUnicode from "../../../../assets/js/erts/unicode/identifier_unicode.mjs";

const nothing = runsLiteral([]);

function build(identifiers) {
  return new IdentifierUnicode({
    identifiers: {
      classes: nothing,
      names:
        "Latin,Bopomofo,Greek,Han,Han with Bopomofo,Hangul,Hiragana,Japanese,Katakana,Korean",
      normalizations: [],
      scripts: nothing,
      ...identifiers,
    },
  });
}

describe("IdentifierUnicode", () => {
  describe("classOf()", () => {
    const unicode = build({
      classes: runsLiteral([
        [0x0100, 0x0101, "start"],
        [0x0102, 0x0102, "atom"],
        [0x0104, 0x0104, "continue"],
      ]),
    });

    it("gives the class of a character an identifier can have", () => {
      assert.equal(unicode.classOf(0x0100), "start");
      assert.equal(unicode.classOf(0x0101), "start");
      assert.equal(unicode.classOf(0x0102), "atom");
      assert.equal(unicode.classOf(0x0104), "continue");
    });

    it("gives null for any other character", () => {
      assert.isNull(unicode.classOf(0xff));
      assert.isNull(unicode.classOf(0x0103));
      assert.isNull(unicode.classOf(0x0105));
    });
  });

  describe("normalize()", () => {
    const unicode = build({normalizations: [[0xb5, 0x03bc]]});

    it("gives the character that replaces the given one", () => {
      assert.equal(unicode.normalize(0xb5), 0x03bc);
    });

    it("gives any other character back", () => {
      assert.equal(unicode.normalize(0xb6), 0xb6);
      assert.equal(unicode.normalize(0x03bc), 0x03bc);
    });
  });

  describe("scriptMask()", () => {
    const unicode = build({names: "Latin,Greek,Han"});

    it("gives each script the bit of its place in the names", () => {
      assert.equal(unicode.scriptMask(["Latin"]), 1n);
      assert.equal(unicode.scriptMask(["Greek", "Han"]), 6n);
      assert.equal(unicode.scriptMask([]), 0n);
    });

    it("gives every bit for every script", () => {
      assert.equal(unicode.scriptMask(null), 7n);
    });

    it("keeps every bit of a long list of names", () => {
      const names = Array.from(
        {length: 64},
        (_value, index) => `Script${index}`,
      );

      assert.equal(
        build({names: names.join(",")}).scriptMask(null),
        18446744073709551615n,
      );
    });
  });

  describe("scripts()", () => {
    it("gives the browser's answer for a character that isn't listed", () => {
      assert.deepStrictEqual(build({}).scripts(0xe9), ["Latin"]);
      assert.deepStrictEqual(build({}).scripts(0x03b1), ["Greek"]);
    });

    it("gives the same answer when asked again", () => {
      const unicode = build({});

      for (let i = 0; i < 2; i++) {
        assert.deepStrictEqual(unicode.scripts(0xe9), ["Latin"]);
        assert.isNull(unicode.scripts(0xd7));
      }
    });

    it("gives the listed character's answer first", () => {
      // The number text "ce" has the indexes of Greek and Han with Bopomofo.
      const unicode = build({
        scripts: runsLiteral([
          [0xe9, 0xe9, "ce"],
          [0xea, 0xea, ""],
        ]),
      });

      assert.deepStrictEqual(unicode.scripts(0xe9), [
        "Greek",
        "Han with Bopomofo",
      ]);

      assert.isNull(unicode.scripts(0xea));
      assert.deepStrictEqual(unicode.scripts(0xeb), ["Latin"]);
    });

    it("gives null for a character the browser has in every script", () => {
      // The multiplication sign is Common, and U+0312 is Inherited.
      assert.isNull(build({}).scripts(0xd7));
      assert.isNull(build({}).scripts(0x0312));
    });

    it("adds the writing systems that mix several scripts", () => {
      const unicode = build({});

      assert.deepStrictEqual(unicode.scripts(0x4e00), [
        "Han",
        "Han with Bopomofo",
        "Japanese",
        "Korean",
      ]);

      assert.deepStrictEqual(unicode.scripts(0x3105), [
        "Bopomofo",
        "Han with Bopomofo",
      ]);

      assert.deepStrictEqual(unicode.scripts(0x3042), ["Hiragana", "Japanese"]);
      assert.deepStrictEqual(unicode.scripts(0x30a2), ["Japanese", "Katakana"]);
      assert.deepStrictEqual(unicode.scripts(0xac00), ["Hangul", "Korean"]);
    });

    it("gives the scripts in the order of the names", () => {
      const unicode = build({names: "Korean,Hangul"});

      assert.deepStrictEqual(unicode.scripts(0xac00), ["Korean", "Hangul"]);
    });

    it("leaves out a script the browser doesn't know", () => {
      const unicode = build({
        names: "Latin,Nope",
        scripts: runsLiteral([[0xea, 0xea, "b"]]),
      });

      assert.deepStrictEqual(unicode.scripts(0xe9), ["Latin"]);
      assert.deepStrictEqual(unicode.scripts(0x03b1), []);
      assert.deepStrictEqual(unicode.scripts(0xea), ["Nope"]);
    });
  });
});
