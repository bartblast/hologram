"use strict";

import {ERTS} from "./regex_deps.mjs";

// Under caseless matching PCRE2 widens each of these categories to all cased
// letters, by category rather than by case folding.
const CASED_LETTER_CATEGORIES = new Set(["Ll", "Lt", "Lu"]);

// The sets of PCRE2's special properties: the properties they are made of, and
// class content with the other characters they have.
const SPECIAL_SETS = {
  Any: {names: [], extra: "\\p{Any}"},

  // Xan matches alphanumeric chars
  Xan: {names: ["L", "N"], extra: ""},

  // Xps and Xsp both match Perl space chars: white space plus the
  // Mongolian vowel separator, which PCRE2 keeps as horizontal space
  Xps: {names: ["space"], extra: "\\u180e"},
  Xsp: {names: ["space"], extra: "\\u180e"},

  // Xuc matches chars expressible as universal character names
  Xuc: {names: [], extra: "$@`\\u{a0}-\\u{d7ff}\\u{e000}-\\u{10ffff}"},

  // Xwd matches word chars: alphanumerics, nonspacing marks and connector
  // punctuation, the underscore among them
  Xwd: {names: ["L", "N", "Mn", "Pc"], extra: ""},
};

// Returns the property, or what it leaves out, as the inside of a JS u-mode
// character class, which can be joined with other content. Returns null when a class
// can't say it: JS classes can't leave characters out of a member, and a negated
// member has to be a single escape.
export function unicodePropertyClassContent(name, negated) {
  const {content, extra, removed} = propertySet(name, false);

  if (removed !== "") return null;
  if (!negated) return content + extra;

  return /^\\p\{[^}]*\}$/.test(content + extra)
    ? (content + extra).replace("\\p", "\\P")
    : null;
}

// Returns the source of a JS u-mode regex that matches one char with the Unicode
// property, or one without it. A quantifier after it takes all of it. Takes the name
// that stands for the property, as the parser gives it.
export function unicodePropertySource(name, negated, caseless) {
  return setSource(propertySet(name, caseless), negated);
}

// Like unicodePropertySource(), for the chars that have any of the given properties
// or are in the extra class content.
export function unicodeSetSource(names, extra, negated) {
  return setSource(buildSet(names, extra), negated);
}

// The server's chars with any of the given properties are the ones in content but not in
// removed. The ones in extra are in the set either way.
function buildSet(names, extra) {
  const {content, removed} =
    names.length === 0 ? {content: "", removed: ""} : ERTS.regexCharSet(names);

  return {content, extra, removed};
}

function propertySet(name, caseless) {
  if (Object.hasOwn(SPECIAL_SETS, name)) {
    const {names, extra} = SPECIAL_SETS[name];

    return buildSet(names, extra);
  }

  return buildSet(
    [caseless && CASED_LETTER_CATEGORIES.has(name) ? "LC" : name],
    "",
  );
}

function setSource({content, extra, removed}, negated) {
  if (removed === "") return `[${negated ? "^" : ""}${content}${extra}]`;

  const source = `(?![${removed}])[${content}]${extra === "" ? "" : `|[${extra}]`}`;

  return negated ? `(?:(?!${source})[^])` : `(?:${source})`;
}
