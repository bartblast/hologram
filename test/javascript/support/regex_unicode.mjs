"use strict";

import RegexUnicode from "../../../assets/js/erts/unicode/regex_unicode.mjs";

import {PROPERTY_NAMES} from "./regex_property_names.mjs";
import {
  coveringRunsLiteral,
  listedLiterals,
  runsLiteral,
} from "./unicode_runs.mjs";

// The characters the stub answers for instead of the browser: the middle dot and the Devanagari stress
// sign udatta, which PCRE2 gives their own script among the script extensions too.
const LISTED_CHARS = [
  [0xb7, 0xb7, ["P", "Po", "sc=Zyyy", "scx=Grek", "scx=Latn", "scx=Zyyy"]],
  [
    0x951,
    0x951,
    ["M", "Mn", "sc=Zinh", "scx=Beng", "scx=Deva", "scx=Latn", "scx=Zinh"],
  ],
];

// The special properties, which have no data of their own.
const SPECIAL_NAMES = ["Any", "Xan", "Xps", "Xsp", "Xuc", "Xwd"];

const PROPERTIES = firstSpellings(PROPERTY_NAMES.names).filter(
  (name) => !SPECIAL_NAMES.includes(name) && !name.startsWith("bidi"),
);

const SCRIPTS = firstSpellings(PROPERTY_NAMES.scripts);

// U+088F, a letter new in Unicode 17, for buildRegexUnicode().
export const NEW_LETTER = [0x88f, 0x88f, ["Alpha", "L", "Lo"]];

// Returns a small RegexUnicode for the properties in PROPERTY_NAMES. The given sorted runs, each as its
// first code point, its last one and the names of its properties, are the characters with other
// answers than the browser's. In bidi classes only the ASCII letters and the Arabic block have a
// class of their own.
export function buildRegexUnicode(listedChars = LISTED_CHARS) {
  return new RegexUnicode({
    unassigned: runsLiteral([]),
    regex: {
      ...listedLiterals(PROPERTIES, SCRIPTS, listedChars),
      bidi: coveringRunsLiteral([
        [0x41, "ON"],
        [0x1a, "L"],
        [0x06, "ON"],
        [0x1a, "L"],
        [0x585, "ON"],
        [0x100, "AL"],
        [0x10f900, "ON"],
      ]),
      unassignedProperties: "C Cn",
      whole: {},
    },
  });
}

function firstSpellings(names) {
  return names.split(" ").map((spellings) => spellings.split("/")[0]);
}
