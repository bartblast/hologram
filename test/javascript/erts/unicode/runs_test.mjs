"use strict";

import {assert} from "../../support/helpers.mjs";

import UnicodeRuns from "../../../../assets/js/erts/unicode/runs.mjs";

// Most literals here are the ones test/elixir/hologram/compiler/unicode_runs_test.exs expects. When
// one changes, change it there too.

// Runs: 10..19 b, 20 a, 60..61 b, 0x10FFFE..0x10FFFF c.
const runs = UnicodeRuns.decode("b;a;c kbOf36277jabbabac");

const emptyRuns = UnicodeRuns.decode(" ");

function collect(runs) {
  const result = [];
  UnicodeRuns.each(runs, (...args) => result.push(args));

  return result;
}

describe("UnicodeRuns", () => {
  describe("codePoints()", () => {
    it("integers after, before and equal to the code point", () => {
      assert.deepStrictEqual(
        UnicodeRuns.codePoints("32,-1,0", 65),
        [97, 64, 65],
      );
    });

    it("empty list", () => {
      assert.deepStrictEqual(UnicodeRuns.codePoints("", 65), []);
    });
  });

  describe("decode()", () => {
    it("no runs", () => {
      assert.deepStrictEqual(collect(emptyRuns), []);
    });

    it("run of one character", () => {
      const runs = UnicodeRuns.decode("Lu b3aa");

      assert.deepStrictEqual(collect(runs), [[0x41, 0x41, "Lu"]]);
    });

    it("run of many characters", () => {
      const runs = UnicodeRuns.decode("Lu b3za");

      assert.deepStrictEqual(collect(runs), [[0x41, 0x5a, "Lu"]]);
    });

    it("run with an empty text", () => {
      const runs = UnicodeRuns.decode(" b3aa");

      assert.deepStrictEqual(collect(runs), [[0x41, 0x41, ""]]);
    });

    it("run that starts at 0", () => {
      const runs = UnicodeRuns.decode("Cc aFa");

      assert.deepStrictEqual(collect(runs), [[0, 0x1f, "Cc"]]);
    });

    it("gap counted from the last character of the previous run", () => {
      const runs = UnicodeRuns.decode("a;b;c kbOjababc");

      assert.deepStrictEqual(collect(runs), [
        [10, 19, "a"],
        [20, 20, "b"],
        [60, 61, "c"],
      ]);
    });

    it("gaps and lengths above 51", () => {
      const runs = UnicodeRuns.decode("a;b e8e9e7Z9ab");

      assert.deepStrictEqual(collect(runs), [
        [100, 199, "a"],
        [300, 871, "b"],
      ]);
    });

    it("runs that share a text", () => {
      const runs = UnicodeRuns.decode("a bcbbaa");

      assert.deepStrictEqual(collect(runs), [
        [1, 2, "a"],
        [4, 5, "a"],
      ]);
    });

    it("text index above 51", () => {
      const texts = Array.from({length: 53}, (_item, index) => `t${index}`);
      const runs = UnicodeRuns.decode(`${texts.join(";")} bbaaZa0`);

      assert.deepStrictEqual(collect(runs), [
        [1, 1, "t51"],
        [2, 2, "t52"],
      ]);
    });

    it("gives the values made from the texts, each made once", () => {
      const texts = [];

      const runs = UnicodeRuns.decode("b;a;c kbOf36277jabbabac", (text) => {
        texts.push(text);
        return [text];
      });

      const value = UnicodeRuns.find(runs, 10);

      assert.deepStrictEqual(texts, ["b", "a", "c"]);
      assert.deepStrictEqual(value, ["b"]);
      assert.strictEqual(UnicodeRuns.find(runs, 60), value);

      assert.deepStrictEqual(
        collect(runs).map(([_first, _last, [text]]) => text),
        ["b", "a", "b", "c"],
      );
    });
  });

  describe("decodeCovering()", () => {
    it("no runs", () => {
      assert.deepStrictEqual(collect(UnicodeRuns.decodeCovering(" ")), []);
    });

    it("runs next to each other from 0", () => {
      const runs = UnicodeRuns.decodeCovering("a;b jae7aba");

      assert.deepStrictEqual(collect(runs), [
        [0, 9, "a"],
        [10, 10, "b"],
        [11, 110, "a"],
      ]);

      assert.equal(UnicodeRuns.find(runs, 10), "b");
      assert.isUndefined(UnicodeRuns.find(runs, 111));
    });

    it("gives the values made from the texts", () => {
      const runs = UnicodeRuns.decodeCovering(";a baab", (text) => [text]);

      assert.deepStrictEqual(collect(runs), [
        [0, 1, [""]],
        [2, 2, ["a"]],
      ]);
    });
  });

  describe("each()", () => {
    it("calls the function for each run in order", () => {
      assert.deepStrictEqual(collect(runs), [
        [10, 19, "b"],
        [20, 20, "a"],
        [60, 61, "b"],
        [0x10fffe, 0x10ffff, "c"],
      ]);
    });

    it("doesn't call the function when there are no runs", () => {
      assert.deepStrictEqual(collect(emptyRuns), []);
    });
  });

  describe("find()", () => {
    it("first code point of a run", () => {
      assert.equal(UnicodeRuns.find(runs, 10), "b");
      assert.equal(UnicodeRuns.find(runs, 60), "b");
      assert.equal(UnicodeRuns.find(runs, 0x10fffe), "c");
    });

    it("inside a run", () => {
      assert.equal(UnicodeRuns.find(runs, 15), "b");
    });

    it("last code point of a run", () => {
      assert.equal(UnicodeRuns.find(runs, 19), "b");
      assert.equal(UnicodeRuns.find(runs, 61), "b");
      assert.equal(UnicodeRuns.find(runs, 0x10ffff), "c");
    });

    it("run of one character", () => {
      assert.equal(UnicodeRuns.find(runs, 20), "a");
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
      const runs = UnicodeRuns.decode("a baa");

      assert.isUndefined(UnicodeRuns.find(runs, 2));
    });

    it("no runs", () => {
      assert.isUndefined(UnicodeRuns.find(emptyRuns, 65));
    });
  });

  describe("numbers()", () => {
    it("empty text", () => {
      assert.deepStrictEqual(UnicodeRuns.numbers(""), []);
    });

    it("integers below 52", () => {
      assert.deepStrictEqual(UnicodeRuns.numbers("azAZ"), [0, 25, 26, 51]);
    });

    it("integers from 52 up", () => {
      assert.deepStrictEqual(
        UnicodeRuns.numbers("a0a9b0Z9a00f36339"),
        [52, 61, 62, 571, 572, 0x10ffff],
      );
    });
  });
});
