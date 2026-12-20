"use strict";

import {assert} from "../../support/helpers.mjs";

import UnicodeRuns from "../../../../assets/js/erts/unicode/runs.mjs";

// Runs: 10..19 a, 20 b, 60..61 a, 0x10FFFE..0x10FFFF c.
const runs = UnicodeRuns.decode({
  k: ["a", "b", "c"],
  r: "a.a 1 14.2 nvlt.2",
  v: "0 1 0 2",
});

const emptyRuns = UnicodeRuns.decode({k: [], r: "", v: ""});

function collect(runs) {
  const result = [];
  UnicodeRuns.each(runs, (...args) => result.push(args));

  return result;
}

describe("UnicodeRuns", () => {
  describe("codePoints()", () => {
    it("absolute integers", () => {
      assert.deepStrictEqual(UnicodeRuns.codePoints("65,768", 100), [65, 768]);
    });

    it("integers relative to the code point", () => {
      assert.deepStrictEqual(
        UnicodeRuns.codePoints("@32,@-1,@0", 65),
        [97, 64, 65],
      );
    });

    it("absolute and relative integers", () => {
      assert.deepStrictEqual(
        UnicodeRuns.codePoints("@-100,768", 200),
        [100, 768],
      );
    });

    it("empty list", () => {
      assert.deepStrictEqual(UnicodeRuns.codePoints("", 65), []);
    });
  });

  describe("decode()", () => {
    it("run that starts at 0", () => {
      const runs = UnicodeRuns.decode({k: ["Cc"], r: "0.w", v: "0"});

      assert.deepStrictEqual(collect(runs), [[0, 31, "Cc"]]);
    });

    it("text indexes in base 36", () => {
      const texts = Array.from({length: 37}, (_item, index) => `t${index}`);
      const runs = UnicodeRuns.decode({k: texts, r: "1 1 1", v: "9 z 10"});

      assert.deepStrictEqual(collect(runs), [
        [1, 1, "t9"],
        [2, 2, "t35"],
        [3, 3, "t36"],
      ]);
    });
  });

  describe("each()", () => {
    it("calls the function for each run in order", () => {
      assert.deepStrictEqual(collect(runs), [
        [10, 19, "a"],
        [20, 20, "b"],
        [60, 61, "a"],
        [0x10fffe, 0x10ffff, "c"],
      ]);
    });

    it("doesn't call the function when there are no runs", () => {
      assert.deepStrictEqual(collect(emptyRuns), []);
    });
  });

  describe("find()", () => {
    it("first code point of a run", () => {
      assert.equal(UnicodeRuns.find(runs, 10), "a");
      assert.equal(UnicodeRuns.find(runs, 60), "a");
      assert.equal(UnicodeRuns.find(runs, 0x10fffe), "c");
    });

    it("inside a run", () => {
      assert.equal(UnicodeRuns.find(runs, 15), "a");
    });

    it("last code point of a run", () => {
      assert.equal(UnicodeRuns.find(runs, 19), "a");
      assert.equal(UnicodeRuns.find(runs, 61), "a");
      assert.equal(UnicodeRuns.find(runs, 0x10ffff), "c");
    });

    it("run of one character", () => {
      assert.equal(UnicodeRuns.find(runs, 20), "b");
    });

    it("before the first run", () => {
      assert.isUndefined(UnicodeRuns.find(runs, 0));
      assert.isUndefined(UnicodeRuns.find(runs, 9));
    });

    it("between runs", () => {
      assert.isUndefined(UnicodeRuns.find(runs, 21));
      assert.isUndefined(UnicodeRuns.find(runs, 59));
      assert.isUndefined(UnicodeRuns.find(runs, 62));
    });

    it("after the last run", () => {
      const runs = UnicodeRuns.decode({k: ["a"], r: "1", v: "0"});

      assert.isUndefined(UnicodeRuns.find(runs, 2));
    });

    it("no runs", () => {
      assert.isUndefined(UnicodeRuns.find(emptyRuns, 65));
    });
  });
});
