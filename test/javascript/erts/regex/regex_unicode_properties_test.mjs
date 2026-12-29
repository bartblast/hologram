"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {
  isCompoundUnicodeProperty,
  unicodePropertyAtoms,
} from "../../../../assets/js/erts/regex/regex_unicode_properties.mjs";

defineRuntimeGlobals();

describe("isCompoundUnicodeProperty()", () => {
  it("returns true for a special name with more than one atom", () => {
    assert.isTrue(isCompoundUnicodeProperty("Xan"));
  });

  it("returns true for every other compound special name", () => {
    assert.isTrue(isCompoundUnicodeProperty("Xps"));
    assert.isTrue(isCompoundUnicodeProperty("Xsp"));
    assert.isTrue(isCompoundUnicodeProperty("Xuc"));
    assert.isTrue(isCompoundUnicodeProperty("Xwd"));
  });

  it("returns false for a category", () => {
    assert.isFalse(isCompoundUnicodeProperty("L"));
  });

  it("returns false for an unknown name", () => {
    assert.isFalse(isCompoundUnicodeProperty("Foo"));
  });
});

describe("unicodePropertyAtoms()", () => {
  it("returns a category escape", () => {
    assert.deepEqual(unicodePropertyAtoms("L", false), ["\\p{L}"]);
  });

  it("returns a binary property escape", () => {
    assert.deepEqual(unicodePropertyAtoms("Alpha", false), ["\\p{Alpha}"]);
  });

  it("returns the Any escape", () => {
    assert.deepEqual(unicodePropertyAtoms("Any", false), ["\\p{Any}"]);
  });

  it("returns a script escape", () => {
    assert.deepEqual(unicodePropertyAtoms("sc=Grek", false), ["\\p{sc=Grek}"]);
  });

  it("returns a script extensions escape", () => {
    assert.deepEqual(unicodePropertyAtoms("scx=Grek", false), [
      "\\p{scx=Grek}",
    ]);
  });

  it("matches the extensions of the Common script by script", () => {
    assert.deepEqual(unicodePropertyAtoms("scx=Zyyy", false), [
      "\\p{Script=Zyyy}",
    ]);
  });

  it("matches the extensions of the Inherited script by script", () => {
    assert.deepEqual(unicodePropertyAtoms("scx=Zinh", false), [
      "\\p{Script=Zinh}",
    ]);
  });

  it("returns the escape of the Common script", () => {
    assert.deepEqual(unicodePropertyAtoms("sc=Zyyy", false), ["\\p{sc=Zyyy}"]);
  });

  it("returns the Lu escape without caseless", () => {
    assert.deepEqual(unicodePropertyAtoms("Lu", false), ["\\p{Lu}"]);
  });

  it("widens Lu to cased letters under caseless", () => {
    assert.deepEqual(unicodePropertyAtoms("Lu", true), ["\\p{LC}"]);
  });

  it("widens Ll to cased letters under caseless", () => {
    assert.deepEqual(unicodePropertyAtoms("Ll", true), ["\\p{LC}"]);
  });

  it("widens Lt to cased letters under caseless", () => {
    assert.deepEqual(unicodePropertyAtoms("Lt", true), ["\\p{LC}"]);
  });

  it("keeps other categories under caseless", () => {
    assert.deepEqual(unicodePropertyAtoms("Mn", true), ["\\p{Mn}"]);
  });

  it("returns the Xan atoms", () => {
    assert.deepEqual(unicodePropertyAtoms("Xan", false), ["\\p{L}", "\\p{N}"]);
  });

  it("returns the Xps atoms", () => {
    assert.deepEqual(unicodePropertyAtoms("Xps", false), [
      "\\p{White_Space}",
      "\\u180e",
    ]);
  });

  it("returns the Xsp atoms", () => {
    assert.deepEqual(unicodePropertyAtoms("Xsp", false), [
      "\\p{White_Space}",
      "\\u180e",
    ]);
  });

  it("returns the Xuc atoms", () => {
    assert.deepEqual(unicodePropertyAtoms("Xuc", false), [
      "$",
      "@",
      "`",
      "\\u{a0}-\\u{d7ff}",
      "\\u{e000}-\\u{10ffff}",
    ]);
  });

  it("returns the Xwd atoms", () => {
    assert.deepEqual(unicodePropertyAtoms("Xwd", false), [
      "\\p{L}",
      "\\p{N}",
      "\\p{Mn}",
      "\\p{Pc}",
    ]);
  });

  it("raises on a name JS doesn't have", () => {
    assert.throws(
      () => unicodePropertyAtoms("bidiAL", false),
      Error,
      "unsupported Unicode property: bidiAL",
    );
  });
});
