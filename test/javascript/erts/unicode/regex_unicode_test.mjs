"use strict";

import {assert} from "../../support/helpers.mjs";

import RegexUnicode from "../../../../assets/js/erts/unicode/regex_unicode.mjs";

const nothing = {k: [], r: "", v: ""};

// Returns the literal of the given runs, each as its first code point, its last one and its text.
function literal(runs) {
  let previousLast = 0;

  const ranges = runs.map(([first, last]) => {
    const gap = first - previousLast;
    previousLast = last;

    return `${gap.toString(36)}.${(last - first + 1).toString(36)}`;
  });

  return {
    k: runs.map(([_first, _last, text]) => text),
    r: ranges.join(" "),
    v: runs.map((_run, index) => index.toString(36)).join(" "),
  };
}

function build(regex, unassigned = nothing) {
  return new RegexUnicode({
    unassigned,
    regex: {
      names: "Lu Ll Cn sc=Nope",
      runs: nothing,
      unassignedProperties: "Cn",
      whole: {},
      ...regex,
    },
  });
}

// A and B are Lu, C has no property, and D is Ll and Nope.
const runs = literal([
  [0x41, 0x42, "0"],
  [0x43, 0x43, ""],
  [0x44, 0x44, "1,3"],
]);

describe("RegexUnicode", () => {
  describe("differences()", () => {
    it("has the listed characters with the property in added and the others in removed", () => {
      const unicode = build({runs});

      assert.deepStrictEqual(unicode.differences("Lu"), {
        isInBrowser: true,
        added: [[0x41, 0x42]],
        removed: [[0x43, 0x44]],
        unassigned: false,
      });

      assert.deepStrictEqual(unicode.differences("Ll"), {
        isInBrowser: true,
        added: [[0x44, 0x44]],
        removed: [[0x41, 0x43]],
        unassigned: false,
      });
    });

    it("doesn't join ranges with other characters between them", () => {
      const unicode = build({
        runs: literal([
          [0x41, 0x42, "0"],
          [0x44, 0x45, "0,1"],
          [0x46, 0x46, "0"],
        ]),
      });

      assert.deepStrictEqual(unicode.differences("Lu").added, [
        [0x41, 0x42],
        [0x44, 0x46],
      ]);
    });

    it("has nothing to add or remove without listed characters", () => {
      assert.deepStrictEqual(build({}).differences("Lu"), {
        isInBrowser: true,
        added: [],
        removed: [],
        unassigned: false,
      });
    });

    it("tells that the unassigned characters have the property", () => {
      assert.isTrue(build({}).differences("Cn").unassigned);
    });

    it("tells that the browser doesn't know the property", () => {
      assert.deepStrictEqual(build({runs}).differences("sc=Nope"), {
        isInBrowser: false,
        added: [[0x44, 0x44]],
        removed: [[0x41, 0x43]],
        unassigned: false,
      });
    });

    it("has all the characters of a whole property in added", () => {
      const unicode = build({
        runs,
        whole: {
          InCB: literal([
            [0x42, 0x43, ""],
            [0x60, 0x60, ""],
          ]),
        },
      });

      assert.deepStrictEqual(unicode.differences("InCB"), {
        isInBrowser: false,
        added: [
          [0x42, 0x43],
          [0x60, 0x60],
        ],
        removed: [],
        unassigned: false,
      });
    });

    it("doesn't count on the browser for a whole property it knows", () => {
      const unicode = build({
        names: "Ll Cn",
        whole: {Lu: literal([[0x41, 0x41, ""]])},
      });

      assert.deepStrictEqual(unicode.differences("Lu"), {
        isInBrowser: false,
        added: [[0x41, 0x41]],
        removed: [],
        unassigned: false,
      });

      assert.isFalse(unicode.matches("Lu", 0x42));
    });

    it("raises an error for an unknown property", () => {
      assert.throws(
        () => build({}).differences("Nd"),
        "unknown regex property: Nd",
      );
    });
  });

  describe("matches()", () => {
    it("gives the browser's answer for a character that isn't listed", () => {
      const unicode = build({runs}, literal([[0x46, 0x46, ""]]));

      assert.isTrue(unicode.matches("Lu", 0x45));
      assert.isFalse(unicode.matches("Ll", 0x45));
      assert.isTrue(unicode.matches("Lu", 0x10400));
      assert.isFalse(unicode.matches("Lu", 0x10428));
    });

    it("gives the answer of unassigned characters before the browser's", () => {
      const unicode = build({}, literal([[0x46, 0x46, ""]]));

      assert.isFalse(unicode.matches("Lu", 0x46));
      assert.isTrue(unicode.matches("Cn", 0x46));
    });

    it("gives the answer of unassigned characters for the ones only the regex literal has", () => {
      const unicode = build({unassigned: literal([[0x46, 0x46, ""]])});

      assert.isFalse(unicode.matches("Lu", 0x46));
      assert.isTrue(unicode.matches("Cn", 0x46));
    });

    it("gives the listed character's answer first", () => {
      const unicode = build({runs}, literal([[0x41, 0x44, ""]]));

      assert.isTrue(unicode.matches("Lu", 0x42));
      assert.isFalse(unicode.matches("Lu", 0x43));
      assert.isFalse(unicode.matches("Cn", 0x43));
      assert.isFalse(unicode.matches("Lu", 0x44));
      assert.isTrue(unicode.matches("Ll", 0x44));
    });

    it("has only the listed characters for a property the browser doesn't know", () => {
      const unicode = build({runs});

      assert.isTrue(unicode.matches("sc=Nope", 0x44));
      assert.isFalse(unicode.matches("sc=Nope", 0x43));
      assert.isFalse(unicode.matches("sc=Nope", 0x45));
    });

    it("gives the answer of a whole property before the listed character's", () => {
      const unicode = build({runs, whole: {InCB: literal([[0x42, 0x43, ""]])}});

      assert.isFalse(unicode.matches("InCB", 0x41));
      assert.isTrue(unicode.matches("InCB", 0x42));
      assert.isFalse(unicode.matches("InCB", 0x44));
    });

    it("raises an error for an unknown property", () => {
      assert.throws(
        () => build({}).matches("Nd", 0x30),
        "unknown regex property: Nd",
      );
    });
  });

  describe("unassignedRanges()", () => {
    it("has the unassigned characters of both literals, joined when they touch", () => {
      const unicode = build(
        {
          unassigned: literal([
            [0x13, 0x14, ""],
            [0x30, 0x30, ""],
          ]),
        },
        literal([
          [0x10, 0x12, ""],
          [0x20, 0x20, ""],
        ]),
      );

      assert.deepStrictEqual(unicode.unassignedRanges(), [
        [0x10, 0x14],
        [0x20, 0x20],
        [0x30, 0x30],
      ]);
    });

    it("leaves out the listed characters", () => {
      const listed = [
        [0x05, 0x10, ""],
        [0x13, 0x14, ""],
        [0x16, 0x16, ""],
        [0x1f, 0x31, ""],
        [0x40, 0x41, ""],
        [0x50, 0x50, ""],
      ];

      const unassigned = [
        [0x10, 0x18, ""],
        [0x20, 0x20, ""],
        [0x30, 0x38, ""],
        [0x40, 0x41, ""],
        [0x48, 0x49, ""],
        [0x4f, 0x50, ""],
      ];

      const unicode = build({runs: literal(listed)}, literal(unassigned));

      assert.deepStrictEqual(unicode.unassignedRanges(), [
        [0x11, 0x12],
        [0x15, 0x15],
        [0x17, 0x18],
        [0x32, 0x38],
        [0x48, 0x49],
        [0x4f, 0x4f],
      ]);
    });

    it("is empty without unassigned characters", () => {
      assert.deepStrictEqual(build({runs}).unassignedRanges(), []);
    });
  });
});
