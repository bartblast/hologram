"use strict";

import {assert} from "../../support/helpers.mjs";

import {
  coveringRunsLiteral,
  numbersText,
  runsLiteral,
} from "../../support/unicode_runs.mjs";

import RegexUnicode from "../../../../assets/js/erts/unicode/regex_unicode.mjs";

const PROPERTIES = ["Lu", "Ll", "Cn", "Nope"];
const SCRIPTS = ["Latn", "Nope"];

const nothing = runsLiteral([]);

function build(regex, unassigned = nothing) {
  return new RegexUnicode({
    unassigned,
    regex: {
      ...listed([]),
      bidi: coveringRunsLiteral([[0x110000, "L"]]),
      unassignedProperties: "Cn",
      whole: {},
      ...regex,
    },
  });
}

// Returns the listed and groups fields for the given sorted runs, each as its first code point, its
// last one and the names of its properties.
function listed(runs) {
  const names = [
    PROPERTIES,
    ["sc", "scx"].flatMap((prefix) =>
      SCRIPTS.map((script) => `${prefix}=${script}`),
    ),
  ];

  const [properties, scripts] = names.map((groupNames) =>
    coveringRunsLiteral(
      runs.map(([first, last, runNames]) => [
        last - first + 1,
        gapsText(groupNames, runNames),
      ]),
    ),
  );

  return {
    groups: [
      {names: PROPERTIES.join(" "), runs: properties},
      {names: SCRIPTS.join(" "), runs: scripts},
    ],
    listed: runsLiteral(runs.map(([first, last]) => [first, last, ""])),
  };
}

function gapsText(groupNames, runNames) {
  const indexes = groupNames.flatMap((name, index) =>
    runNames.includes(name) ? [index] : [],
  );

  return numbersText(
    indexes.map((index, i) => (i === 0 ? index : index - indexes[i - 1] - 1)),
  );
}

describe("RegexUnicode", () => {
  describe("charSet()", () => {
    it("has only the browser's property without anything different", () => {
      const unicode = build(
        listed([
          [0x41, 0x42, ["Lu", "sc=Latn", "scx=Latn"]],
          [0x61, 0x61, ["Ll", "sc=Latn", "scx=Latn"]],
        ]),
      );

      for (const property of ["Lu", "Ll", "sc=Latn", "scx=Latn"]) {
        assert.deepStrictEqual(unicode.charSet([property]), {
          content: `\\p{${property}}`,
          removed: "",
        });
      }
    });

    it("adds the listed characters that only the server gives the property", () => {
      const unicode = build(
        listed([
          [0x30, 0x32, ["Lu"]],
          [0x33, 0x33, ["Ll", "Lu"]],
          [0x35, 0x35, ["Lu"]],
          [0x36, 0x36, []],
          [0x1f600, 0x1f600, ["Lu"]],
        ]),
      );

      assert.deepStrictEqual(unicode.charSet(["Lu"]), {
        content: "\\p{Lu}\\u{30}-\\u{33}\\u{35}\\u{1f600}",
        removed: "",
      });
    });

    it("removes the listed characters that only the browser gives the property", () => {
      const unicode = build(
        listed([
          [0x41, 0x42, ["Lu"]],
          [0x43, 0x44, []],
          [0x46, 0x46, ["Ll"]],
        ]),
      );

      assert.deepStrictEqual(unicode.charSet(["Lu"]), {
        content: "\\p{Lu}",
        removed: "\\u{43}-\\u{44}\\u{46}",
      });
    });

    it("tells the scripts of a character from its script extensions", () => {
      const unicode = build(
        listed([
          [0x30, 0x30, ["sc=Latn"]],
          [0x31, 0x31, ["scx=Latn"]],
        ]),
      );

      assert.equal(unicode.charSet(["sc=Latn"]).content, "\\p{sc=Latn}\\u{30}");

      assert.equal(
        unicode.charSet(["scx=Latn"]).content,
        "\\p{scx=Latn}\\u{31}",
      );
    });

    it("removes the characters only the browser has assigned", () => {
      // E, F and G are assigned in the browser, U+0378 isn't.
      const unassigned = runsLiteral([
        [0x45, 0x47, ""],
        [0x378, 0x378, ""],
      ]);

      const unicode = build({}, unassigned);

      assert.deepStrictEqual(unicode.charSet(["Lu"]), {
        content: "\\p{Lu}",
        removed: "\\u{45}-\\u{47}",
      });

      assert.deepStrictEqual(unicode.charSet(["Ll"]), {
        content: "\\p{Ll}",
        removed: "",
      });
    });

    it("adds the characters only the browser has assigned to a property of unassigned ones", () => {
      const unassigned = runsLiteral([
        [0x45, 0x47, ""],
        [0x378, 0x378, ""],
      ]);

      assert.deepStrictEqual(build({}, unassigned).charSet(["Cn"]), {
        content: "\\p{Cn}\\u{45}-\\u{47}",
        removed: "",
      });
    });

    it("counts in the unassigned characters only the regex literal has", () => {
      const unicode = build(
        {unassigned: runsLiteral([[0x41, 0x41, ""]])},
        runsLiteral([[0x43, 0x43, ""]]),
      );

      assert.equal(unicode.charSet(["Lu"]).removed, "\\u{41}\\u{43}");
    });

    it("answers from the list for a listed character that's unassigned", () => {
      const unicode = build(
        listed([[0x45, 0x45, ["Lu"]]]),
        runsLiteral([[0x45, 0x46, ""]]),
      );

      assert.equal(unicode.charSet(["Lu"]).removed, "\\u{46}");
    });

    it("has only the listed characters for a property the browser doesn't know", () => {
      const unicode = build(
        listed([
          [0x41, 0x42, ["Nope", "sc=Nope"]],
          [0x43, 0x43, []],
          [0x44, 0x44, ["Nope"]],
        ]),
        runsLiteral([[0x46, 0x46, ""]]),
      );

      assert.deepStrictEqual(unicode.charSet(["Nope"]), {
        content: "\\u{41}-\\u{42}\\u{44}",
        removed: "",
      });

      assert.deepStrictEqual(unicode.charSet(["sc=Nope"]), {
        content: "\\u{41}-\\u{42}",
        removed: "",
      });
    });

    it("is empty for a property the browser doesn't know without characters", () => {
      assert.deepStrictEqual(build({}).charSet(["Nope"]), {
        content: "",
        removed: "",
      });
    });

    it("has all unassigned characters when the browser doesn't know their property", () => {
      const unicode = build(
        {
          ...listed([[0x46, 0x46, []]]),
          unassignedProperties: "Cn Nope",
        },
        runsLiteral([
          [0x45, 0x47, ""],
          [0x50000, 0x5ffff, ""],
        ]),
      );

      assert.deepStrictEqual(unicode.charSet(["Nope"]), {
        content: "\\u{45}\\u{47}\\u{50000}-\\u{5ffff}",
        removed: "",
      });
    });

    it("has all the characters of a whole property, without asking the browser", () => {
      const unicode = build({
        whole: {
          Lt: runsLiteral([
            [0x42, 0x43, ""],
            [0x60, 0x60, ""],
          ]),
        },
      });

      assert.deepStrictEqual(unicode.charSet(["Lt"]), {
        content: "\\u{42}-\\u{43}\\u{60}",
        removed: "",
      });
    });

    it("has all the characters of a bidi class", () => {
      const unicode = build({
        bidi: coveringRunsLiteral([
          [0x30, "L"],
          [0x0a, "EN"],
          [0x01, "L"],
          [0x10ffc5, "ON"],
        ]),
      });

      assert.deepStrictEqual(unicode.charSet(["bidiL"]), {
        content: "\\u{0}-\\u{2f}\\u{3a}",
        removed: "",
      });

      assert.deepStrictEqual(unicode.charSet(["bidiEN"]), {
        content: "\\u{30}-\\u{39}",
        removed: "",
      });

      assert.deepStrictEqual(unicode.charSet(["bidiON"]), {
        content: "\\u{3b}-\\u{10ffff}",
        removed: "",
      });
    });

    it("has the characters with any of many properties", () => {
      const unicode = build(
        listed([
          // The browser has a for Ll, and the server for Lu.
          [0x30, 0x30, ["Ll"]],
          [0x41, 0x41, []],
          [0x61, 0x61, ["Lu"]],
          [0x62, 0x62, []],
        ]),
        runsLiteral([[0x45, 0x45, ""]]),
      );

      assert.deepStrictEqual(unicode.charSet(["Lu", "Ll"]), {
        content: "\\p{Lu}\\p{Ll}\\u{30}",
        removed: "\\u{41}\\u{62}\\u{45}",
      });
    });

    it("keeps the unassigned characters when one of many properties has them", () => {
      const unicode = build({}, runsLiteral([[0x45, 0x46, ""]]));

      assert.deepStrictEqual(unicode.charSet(["Lu", "Cn"]), {
        content: "\\p{Lu}\\p{Cn}",
        removed: "",
      });
    });

    it("doesn't remove the characters of a whole property among many", () => {
      const unicode = build({
        ...listed([[0x41, 0x43, []]]),
        whole: {InCB: runsLiteral([[0x42, 0x42, ""]])},
      });

      assert.deepStrictEqual(unicode.charSet(["Lu", "InCB"]), {
        content: "\\p{Lu}\\u{42}",
        removed: "\\u{41}\\u{43}",
      });
    });

    it("compares with the browser once for each list of properties", () => {
      const unicode = build({});

      assert.strictEqual(
        unicode.charSet(["Lu", "Ll"]),
        unicode.charSet(["Lu", "Ll"]),
      );

      assert.notStrictEqual(
        unicode.charSet(["Lu", "Ll"]),
        unicode.charSet(["Lu"]),
      );
    });

    it("raises an error for an unknown property", () => {
      const unicode = build({});

      for (const property of ["Nd", "sc=Grek", "Latn", "bidiAL", "toString"]) {
        assert.throws(
          () => unicode.charSet([property]),
          `unknown regex property: ${property}`,
        );
      }
    });
  });

  describe("unassignedRanges()", () => {
    it("has the unassigned characters of both literals, joined when they touch", () => {
      const unicode = build(
        {
          unassigned: runsLiteral([
            [0x13, 0x14, ""],
            [0x30, 0x30, ""],
          ]),
        },
        runsLiteral([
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
      const unicode = build(
        listed([
          [0x05, 0x10, []],
          [0x13, 0x14, []],
          [0x16, 0x16, []],
          [0x1f, 0x31, []],
          [0x40, 0x41, []],
          [0x50, 0x50, []],
        ]),
        runsLiteral([
          [0x10, 0x18, ""],
          [0x20, 0x20, ""],
          [0x30, 0x38, ""],
          [0x40, 0x41, ""],
          [0x48, 0x49, ""],
          [0x4f, 0x50, ""],
        ]),
      );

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
      const unicode = build(listed([[0x41, 0x41, ["Lu"]]]));

      assert.deepStrictEqual(unicode.unassignedRanges(), []);
    });
  });
});
