"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";
import {PROPERTY_NAMES} from "../../support/regex_property_names.mjs";

import {
  canonicalPropertyName,
  providePropertyNames,
} from "../../../../assets/js/erts/regex/regex_property_names.mjs";

defineRuntimeGlobals();

// Any changes to this file should be mirrored in the canonical_name/1 tests in
// test/elixir/hologram/compiler/regex_unicode_test.exs
describe("canonicalPropertyName()", () => {
  const assertNames = (expected) => {
    for (const [spelling, name] of expected) {
      assert.strictEqual(canonicalPropertyName(spelling), name, spelling);
    }
  };

  it("returns the first spelling of a property", () => {
    assertNames([
      ["Lu", "Lu"],
      ["L&", "LC"],
      ["LC", "LC"],
      ["Any", "Any"],
      ["Xan", "Xan"],
      ["Alphabetic", "Alpha"],
      ["White_Space", "space"],
    ]);
  });

  it("ignores case, whitespace, hyphens and underscores", () => {
    assertNames([
      ["lU", "Lu"],
      [" \t\n\v\f\rL-_u ", "Lu"],
      ["ascii hex-digit", "AHex"],
      ["SCRIPT extensions = gr_eek", "scx=Grek"],
    ]);
  });

  it("takes a bare script for its extensions", () => {
    assertNames([
      ["Greek", "scx=Grek"],
      ["grek", "scx=Grek"],
      ["Common", "scx=Zyyy"],
      ["Qaai", "scx=Zinh"],
    ]);
  });

  it("takes a prefix with either separator", () => {
    assertNames([
      ["sc=Greek", "sc=Grek"],
      ["Script:Grek", "sc=Grek"],
      ["scx=Greek", "scx=Grek"],
      ["Script_Extensions:Greek", "scx=Grek"],
      ["bc=AL", "bidiAL"],
      ["Bidi_Class:al", "bidiAL"],
      ["bidi_AL", "bidiAL"],
    ]);
  });

  // PCRE2 looks up the value with "bidi" before it, among all the names
  it("takes the binary bidi properties for bidi classes", () => {
    assertNames([
      ["bc=C", "Bidi_C"],
      ["bc=Mirrored", "Bidi_M"],
    ]);
  });

  it("returns null for a name PCRE2 refuses", () => {
    assertNames([
      ["", null],
      ["Foo", null],
      ["Letter", null],
      ["gc=Lu", null],
      ["sc=", null],
      ["=Lu", null],
      ["sc=Lu", null],
      ["sc=Any", null],
      ["sc=Grek=", null],
      ["bc=bidiAL", null],
      ["bidic=AL", null],
      ["bc=Greek", null],
      ["L.u", null],
    ]);
  });

  it("returns null for the names of JS object properties", () => {
    assertNames([
      ["constructor", null],
      ["constructor=Greek", null],
      ["__proto__=Greek", null],
    ]);
  });
});

describe("providePropertyNames()", () => {
  afterEach(() => {
    providePropertyNames(PROPERTY_NAMES);
  });

  it("replaces the names handed over before", () => {
    assert.strictEqual(canonicalPropertyName("Greek"), "scx=Grek");

    providePropertyNames({names: "L", prefixes: {}, scripts: "Latn/Latin"});

    assert.strictEqual(canonicalPropertyName("Greek"), null);
    assert.strictEqual(canonicalPropertyName("sc=Latin"), null);
    assert.strictEqual(canonicalPropertyName("Latin"), "scx=Latn");
  });
});
