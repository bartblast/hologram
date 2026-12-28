"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {
  codePointInRanges,
  POSIX_SETS,
  posixSet,
} from "../../../../assets/js/erts/regex/regex_char_sets.mjs";

defineRuntimeGlobals();

const ranges = [
  [0x09, 0x0d],
  [0x20, 0x20],
];

describe("codePointInRanges()", () => {
  it("returns true inside a range", () => {
    assert.isTrue(codePointInRanges(ranges, 0x0b));
  });

  it("returns true at the inclusive lower bound", () => {
    assert.isTrue(codePointInRanges(ranges, 0x09));
  });

  it("returns true at the inclusive upper bound", () => {
    assert.isTrue(codePointInRanges(ranges, 0x0d));
  });

  it("returns true in a single-char range", () => {
    assert.isTrue(codePointInRanges(ranges, 0x20));
  });

  it("returns false between ranges", () => {
    assert.isFalse(codePointInRanges(ranges, 0x0e));
  });

  it("returns false before the first range", () => {
    assert.isFalse(codePointInRanges(ranges, 0x08));
  });

  it("returns false after the last range", () => {
    assert.isFalse(codePointInRanges(ranges, 0x21));
  });

  it("returns false for empty ranges", () => {
    assert.isFalse(codePointInRanges([], 0x41));
  });
});

describe("posixSet()", () => {
  it("returns the ranges of the class", () => {
    assert.equal(posixSet("lower", false), POSIX_SETS.lower);
    assert.equal(posixSet("upper", false), POSIX_SETS.upper);
  });

  it("returns all the letters for lower and upper when caseless", () => {
    assert.equal(posixSet("lower", true), POSIX_SETS.alpha);
    assert.equal(posixSet("upper", true), POSIX_SETS.alpha);
  });

  it("returns the same ranges for the other classes when caseless", () => {
    assert.equal(posixSet("xdigit", true), POSIX_SETS.xdigit);
  });
});
