"use strict";

// The names \p{...} takes, from Hologram.Compiler.RegexUnicode.names_literal/0,
// which the regex compiler's script hands over.
let literal = null;

// The name each spelling stands for, by the spelling's key, built from the literal
// at the first use.
let namesByKey = null;

// Returns the name that stands for the property with the given spelling, the text
// between the braces of \p{...} without a leading ^, or null when the server's PCRE2
// has no such property. A script comes with sc= or scx= before it, and a bare script
// name stands for its extensions.
//
// WARNING: must give the same names as
// Hologram.Compiler.RegexUnicode.canonical_name/1.
export function canonicalPropertyName(spelling) {
  namesByKey ??= buildNamesByKey();

  const separatorIndex = spelling.search(/[:=]/);

  if (separatorIndex === -1) return namesByKey.get(keyOf(spelling)) ?? null;

  const prefix = keyOf(spelling.slice(0, separatorIndex));
  if (!Object.hasOwn(literal.prefixes, prefix)) return null;

  const value = keyOf(spelling.slice(separatorIndex + 1));

  return namesByKey.get(literal.prefixes[prefix] + value) ?? null;
}

export function providePropertyNames(names) {
  literal = names;
  namesByKey = null;
}

function buildNamesByKey() {
  const names = new Map();

  const add = (properties, namePrefix, keyPrefix) => {
    for (const property of properties.split(" ")) {
      const spellings = property.split("/");

      for (const spelling of spellings) {
        names.set(keyPrefix + keyOf(spelling), namePrefix + spellings[0]);
      }
    }
  };

  add(literal.names, "", "");
  add(literal.scripts, "scx=", "");
  add(literal.scripts, "sc=", "sc=");
  add(literal.scripts, "scx=", "scx=");

  return names;
}

// PCRE2 ignores the case of ASCII letters, whitespace, - and _ in names
function keyOf(name) {
  return name.replace(/[ \t\n\v\f\r_-]/g, "").toLowerCase();
}
