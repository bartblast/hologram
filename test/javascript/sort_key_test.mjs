"use strict";

import {assert} from "./support/helpers.mjs";

import SortKey from "../../assets/js/sort_key.mjs";

// IMPORTANT!
// Each test here has a related Elixir test in test/elixir/hologram/db/sort_key_test.exs, in the
// same order - the two tiers must compute the same keys, or a client sorts its own rows differently
// from the server. Always update both together, and the two implementations with them. The Elixir
// module is the reference implementation.
describe("SortKey", () => {
  describe("compute()", () => {
    const compute = SortKey.compute;

    it("caps a multibyte key without splitting the boundary codepoint", () => {
      const value = "a".repeat(63) + "ωω";

      assert.equal(compute(value), "a".repeat(63));
    });

    it("caps the key at 64 bytes", () => {
      const value = "a".repeat(70);

      assert.equal(compute(value), "a".repeat(64));
    });

    it("computes an empty key from an empty string", () => {
      assert.equal(compute(""), "");
    });

    it("downcases the value", () => {
      assert.equal(compute("Apple"), "apple");
    });

    // The letter was added in Unicode 17, which not every supported browser knows.
    it("downcases a recently added letter", () => {
      assert.equal(compute("\u{16EA0}"), "\u{16EBB}");
    });

    it("folds non-decomposable letters", () => {
      assert.equal(compute("straße"), "strasse");
      assert.equal(compute("Łukasz"), "lukasz");
      assert.equal(compute("Œuvre"), "oeuvre");
    });

    // One letter with two lowercase spellings, so a dictionary puts them together.
    it("folds the two spellings of greek lowercase sigma together", () => {
      assert.equal(compute("ΑΘΗΝΑΣ"), "αθηνασ");
      assert.equal(compute("αθηνας"), "αθηνασ");
    });

    it("keeps cjk characters unchanged", () => {
      assert.equal(compute("中文"), "中文");
    });

    it("keeps indic vowel signs unchanged", () => {
      assert.equal(compute("कि"), "कि");
    });

    it("strips arabic vowel marks", () => {
      assert.equal(compute("كَتَبَ"), "كتب");
    });

    it("strips hebrew vowel points", () => {
      assert.equal(compute("שָׁלוֹם"), "שׁלום");
      assert.equal(compute("כׇל"), "כל");
    });

    it("strips diacritics via canonical decomposition", () => {
      assert.equal(compute("Zürich"), "zurich");
      assert.equal(compute("Łódź"), "lodz");
      assert.equal(compute("café"), "cafe");
    });
  });

  describe("fold()", () => {
    const fold = SortKey.fold;

    it("folds the value the way its sort key is folded", () => {
      assert.equal(fold("Łódź Zürich"), "lodz zurich");
    });

    it("keeps the whole folded value past the sort key's cap", () => {
      const value = "A".repeat(70);

      assert.equal(fold(value), "a".repeat(70));
    });

    // A Hangul syllable decomposes into its two or three jamo, so the folded form is longer.
    it("decomposes a hangul syllable into its jamo", () => {
      assert.equal(fold("한"), "\u1112\u1161\u11AB");
    });
  });

  it("version()", () => {
    assert.equal(SortKey.version(), 1);
  });
});
