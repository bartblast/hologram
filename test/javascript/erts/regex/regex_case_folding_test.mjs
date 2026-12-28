"use strict";

import {assert, defineRuntimeGlobals, sinon} from "../../support/helpers.mjs";

import {
  casedCodePoints,
  caseVariants,
} from "../../../../assets/js/erts/regex/regex_case_folding.mjs";

defineRuntimeGlobals();

describe("casedCodePoints()", () => {
  it("returns the code points of the range that have case variants", () => {
    assert.deepEqual(
      casedCodePoints(0x58, 0x62),
      [0x58, 0x59, 0x5a, 0x61, 0x62],
    );
  });

  it("returns nothing for a range without cased code points", () => {
    assert.deepEqual(casedCodePoints(0x30, 0x39), []);
  });

  it("returns the code points of a range that spans blocks", () => {
    assert.deepEqual(casedCodePoints(0xfe, 0x101), [0xfe, 0xff, 0x100, 0x101]);
  });

  it("returns every cased code point up to the last one", () => {
    const expected = [];

    for (let codePoint = 0; codePoint <= 0x10ffff; codePoint++) {
      if (caseVariants(codePoint).length > 0) expected.push(codePoint);
    }

    assert.deepEqual(casedCodePoints(0, 0x10ffff), expected);
  });

  it("scans a range only once", () => {
    casedCodePoints(0x41, 0x5a);

    const spy = sinon.spy(String, "fromCodePoint");

    try {
      casedCodePoints(0x41, 0x5a);
      sinon.assert.notCalled(spy);
    } finally {
      spy.restore();
    }
  });
});

describe("caseVariants()", () => {
  it("returns the uppercase partner of a lowercase letter", () => {
    assert.deepEqual(caseVariants(0x61), [0x41]);
  });

  it("returns the lowercase partner of an uppercase letter", () => {
    assert.deepEqual(caseVariants(0x41), [0x61]);
  });

  it("returns the partner of a supplementary plane letter", () => {
    assert.deepEqual(caseVariants(0x10400), [0x10428]);
  });

  it("returns both other cases of a titlecase letter", () => {
    assert.deepEqual(caseVariants(0x01c5), [0x01c4, 0x01c6]);
  });

  it("returns the full set for each Kelvin sign set member", () => {
    assert.deepEqual(caseVariants(0x006b), [0x004b, 0x212a]);
    assert.deepEqual(caseVariants(0x004b), [0x006b, 0x212a]);
    assert.deepEqual(caseVariants(0x212a), [0x004b, 0x006b]);
  });

  it("returns the full set for each long s set member", () => {
    assert.deepEqual(caseVariants(0x0073), [0x0053, 0x017f]);
    assert.deepEqual(caseVariants(0x017f), [0x0053, 0x0073]);
  });

  it("returns the set members for micro sign, which lowercases to itself", () => {
    assert.deepEqual(caseVariants(0x00b5), [0x039c, 0x03bc]);
  });

  it("returns the set members for final sigma, which lowercases to itself", () => {
    assert.deepEqual(caseVariants(0x03c2), [0x03a3, 0x03c3]);
  });

  it("returns the four-member set for combining iota subscript", () => {
    assert.deepEqual(caseVariants(0x0345), [0x0399, 0x03b9, 0x1fbe]);
  });

  it("returns capital sharp s for sharp s, whose uppercase is two chars", () => {
    assert.deepEqual(caseVariants(0x00df), [0x1e9e]);
  });

  it("returns the partner of a character whose uppercase is the same text of several chars", () => {
    assert.deepEqual(caseVariants(0x0390), [0x1fd3]);
    assert.deepEqual(caseVariants(0x1fe3), [0x03b0]);
    assert.deepEqual(caseVariants(0xfb05), [0xfb06]);
  });

  it("returns empty for dotless i, which folds only to itself", () => {
    assert.deepEqual(caseVariants(0x0131), []);
  });

  it("returns empty for capital I with dot, whose lowercase is two chars", () => {
    assert.deepEqual(caseVariants(0x0130), []);
  });

  it("returns empty for an uncased code point", () => {
    assert.deepEqual(caseVariants(0x35), []);
  });
});
