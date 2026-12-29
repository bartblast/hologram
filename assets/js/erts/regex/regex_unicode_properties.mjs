"use strict";

// Under caseless matching PCRE2 widens each of these categories to all cased
// letters, by category rather than by case folding.
const CASED_LETTER_CATEGORIES = new Set(["Ll", "Lt", "Lu"]);

// PCRE2 special property names whose sets need more than one JS class atom,
// so a negated one can't be written as a single \P escape.
const COMPOUND_PROPERTY_NAMES = new Set(["Xan", "Xps", "Xsp", "Xuc", "Xwd"]);

// Scripts that PCRE2 matches by Script also as script extensions, where JS
// Script_Extensions gives a smaller set.
const SCRIPT_ONLY_NAMES = new Set(["Zinh", "Zyyy"]);

export function isCompoundUnicodeProperty(name) {
  return COMPOUND_PROPERTY_NAMES.has(name);
}

// Returns the JS u-mode class atoms for a Unicode property, as strings that join into
// class content with the same set. Takes the name that stands for the property, as
// the parser gives it, which JS has too when it knows the property.
export function unicodePropertyAtoms(name, caseless) {
  switch (name) {
    case "Any":
      return ["\\p{Any}"];

    // Xan matches alphanumeric chars
    case "Xan":
      return ["\\p{L}", "\\p{N}"];

    // Xps and Xsp both match Perl space chars: white space plus the
    // Mongolian vowel separator, which PCRE2 keeps as horizontal space
    case "Xps":
    case "Xsp":
      return ["\\p{White_Space}", "\\u180e"];

    // Xuc matches chars expressible as universal character names
    case "Xuc":
      return ["$", "@", "`", "\\u{a0}-\\u{d7ff}", "\\u{e000}-\\u{10ffff}"];

    // Xwd matches word chars: alphanumerics, nonspacing marks and connector
    // punctuation, the underscore among them
    case "Xwd":
      return ["\\p{L}", "\\p{N}", "\\p{Mn}", "\\p{Pc}"];

    default:
      if (caseless && CASED_LETTER_CATEGORIES.has(name)) return ["\\p{LC}"];

      return [`\\p{${toJsPropertyName(name)}}`];
  }
}

function toJsPropertyName(name) {
  const [key, value] = name.split("=");

  const jsName =
    key === "scx" && SCRIPT_ONLY_NAMES.has(value) ? `Script=${value}` : name;

  try {
    new RegExp(`\\p{${jsName}}`, "u");
  } catch {
    throw new Error(`unsupported Unicode property: ${name}`);
  }

  return jsName;
}
