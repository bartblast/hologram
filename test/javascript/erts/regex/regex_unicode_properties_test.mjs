"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {buildRegexUnicode} from "../../support/regex_unicode.mjs";

import ERTS from "../../../../assets/js/erts.mjs";

import {
  unicodePropertyClassContent,
  unicodePropertySource,
  unicodeSetSource,
} from "../../../../assets/js/erts/regex/regex_unicode_properties.mjs";

defineRuntimeGlobals();

const defaultData = ERTS.regexUnicode;

// The server takes 1 for a letter here, and b not.
const setDifferentLetters = () => {
  ERTS.regexUnicode = buildRegexUnicode([
    [0x31, 0x31, ["L", "Lu", "LC"]],
    [0x62, 0x62, []],
  ]);
};

afterEach(() => {
  ERTS.regexUnicode = defaultData;
});

describe("unicodePropertyClassContent()", () => {
  it("returns a property without anything different as its escape", () => {
    assert.equal(unicodePropertyClassContent("L", false), "\\p{L}");
    assert.equal(unicodePropertyClassContent("L", true), "\\P{L}");
    assert.equal(unicodePropertyClassContent("sc=Grek", true), "\\P{sc=Grek}");
    assert.equal(unicodePropertyClassContent("Any", true), "\\P{Any}");
  });

  it("returns the content of a compound property", () => {
    assert.equal(unicodePropertyClassContent("Xan", false), "\\p{L}\\p{N}");
    assert.equal(
      unicodePropertyClassContent("Xps", false),
      "\\p{space}\\u180e",
    );
  });

  it("returns null for a negated compound property", () => {
    assert.isNull(unicodePropertyClassContent("Xan", true));
    assert.isNull(unicodePropertyClassContent("Xps", true));
    assert.isNull(unicodePropertyClassContent("Xuc", true));
  });

  it("returns the added characters, but null for the property negated", () => {
    ERTS.regexUnicode = buildRegexUnicode([[0x31, 0x31, ["L"]]]);

    assert.equal(unicodePropertyClassContent("L", false), "\\p{L}\\u{31}");
    assert.isNull(unicodePropertyClassContent("L", true));
  });

  it("returns null for a property with removed characters", () => {
    setDifferentLetters();

    assert.isNull(unicodePropertyClassContent("L", false));
    assert.isNull(unicodePropertyClassContent("L", true));
  });
});

describe("unicodePropertySource()", () => {
  it("returns a class for a property without removed characters", () => {
    assert.equal(unicodePropertySource("L", false, false), "[\\p{L}]");
    assert.equal(unicodePropertySource("L", true, false), "[^\\p{L}]");
    assert.equal(unicodePropertySource("Any", false, false), "[\\p{Any}]");
  });

  it("returns the classes of the special names", () => {
    const cases = {
      Xan: "[\\p{L}\\p{N}]",
      Xps: "[\\p{space}\\u180e]",
      Xsp: "[\\p{space}\\u180e]",
      Xuc: "[$@`\\u{a0}-\\u{d7ff}\\u{e000}-\\u{10ffff}]",
      Xwd: "[\\p{L}\\p{N}\\p{Mn}\\p{Pc}]",
    };

    for (const [name, source] of Object.entries(cases)) {
      assert.equal(unicodePropertySource(name, false, false), source);
    }
  });

  it("leaves out the removed characters", () => {
    setDifferentLetters();

    assert.equal(
      unicodePropertySource("L", false, false),
      "(?:(?![\\u{62}])[\\p{L}\\u{31}])",
    );

    assert.equal(
      unicodePropertySource("L", true, false),
      "(?:(?!(?![\\u{62}])[\\p{L}\\u{31}])[^])",
    );
  });

  it("widens the categories of cased letters under caseless", () => {
    for (const name of ["Ll", "Lt", "Lu"]) {
      assert.equal(unicodePropertySource(name, false, true), "[\\p{LC}]");
      assert.equal(unicodePropertySource(name, true, true), "[^\\p{LC}]");
    }
  });

  it("keeps other categories under caseless", () => {
    assert.equal(unicodePropertySource("Mn", false, true), "[\\p{Mn}]");
  });

  it("returns the characters of a bidi class", () => {
    assert.equal(
      unicodePropertySource("bidiAL", false, false),
      "[\\u{600}-\\u{6ff}]",
    );
  });

  it("raises without the data of the property", () => {
    ERTS.regexUnicode = null;

    assert.throws(
      () => unicodePropertySource("Xan", false, false),
      "The Unicode data of \\p{L} is not loaded",
    );
  });

  it("needs no data for the special names without properties", () => {
    ERTS.regexUnicode = null;

    assert.equal(unicodePropertySource("Any", true, false), "[^\\p{Any}]");
  });
});

describe("unicodeSetSource()", () => {
  it("joins the properties and the extra content", () => {
    assert.equal(unicodeSetSource(["L", "N"], "_", false), "[\\p{L}\\p{N}_]");
    assert.equal(unicodeSetSource(["L", "N"], "_", true), "[^\\p{L}\\p{N}_]");
  });

  it("keeps an extra character that the server's properties don't have", () => {
    setDifferentLetters();

    const regex = new RegExp(`^${unicodeSetSource(["L"], "b", false)}$`, "u");
    const negatedRegex = new RegExp(
      `^${unicodeSetSource(["L"], "b", true)}$`,
      "u",
    );

    for (const [char, isMatched] of [
      ["1", true],
      ["a", true],
      ["b", true],
      ["2", false],
      ["😀", false],
    ]) {
      assert.equal(regex.test(char), isMatched, char);
      assert.equal(negatedRegex.test(char), !isMatched, char);
    }
  });
});
