"use strict";

// The characters of the POSIX classes with ucp, where PCRE2 reads them as Unicode
// properties: the ones with any of the properties in names or in the extra content of
// a JS u-mode class, or all the others when negated. The blank class is \h instead,
// and the ascii one stays as it is.
export const UCP_POSIX_SETS = {
  alnum: {names: ["L", "N"]},
  alpha: {names: ["L"]},
  cntrl: {names: ["Cc"]},
  digit: {names: ["Nd"]},
  graph: {
    names: ["Z", "Cc", "Cn", "Co", "Cs"],
    extra: "\\u061c\\u180e\\u2066-\\u2069",
    negated: true,
  },
  lower: {names: ["Ll"]},
  print: {
    names: ["Zl", "Zp", "Cc", "Cn", "Co", "Cs"],
    extra: "\\u061c\\u2066-\\u2069",
    negated: true,
  },
  punct: {names: ["P"], extra: "$+<=>^`|~"},
  space: {names: ["space"], extra: "\\u180e"},
  upper: {names: ["Lu"]},
  word: {names: ["L", "N", "Mn", "Pc"]},
  xdigit: {
    names: [],
    extra: "0-9A-Fa-f\\uff10-\\uff19\\uff21-\\uff26\\uff41-\\uff46",
  },
};

// The POSIX classes with the same characters as the shorthands that ucp changes.
export const UCP_SHORTHAND_CLASSES = {d: "digit", s: "space", w: "word"};

// Returns true when a shorthand or a POSIX class is read by Unicode properties with the
// given flags: ucp is on and no ASCII option letter keeps the item from it (see
// applyOptionSetting()). Also true for the items that ucp leaves as they are, like \h and
// the ascii class.
export function isReadWithUcp({letter, name}, {ascii, ucp}) {
  // The interpreter can call this for each character, mostly without any ASCII letter
  if (!ucp || ascii.length === 0) return ucp;

  let kinds = letter?.toUpperCase() ?? "P";
  if (name === "digit" || name === "xdigit") kinds = "PT";

  return !ascii.some((kind) => kinds.includes(kind));
}
