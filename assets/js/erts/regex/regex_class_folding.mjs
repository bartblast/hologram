/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {foldClassOperand} from "./regex_auto_possessifier.mjs";
import {startFlags} from "./regex_crlf_starts.mjs";
import {ERTS} from "./regex_deps.mjs";

// Returns the given tree, with each extended class that PCRE2 folds to one that matches
// everything replaced with an ordinary class of all characters. After a \C in Unicode mode
// such a class takes the rest of a character, so \C(?[ [^a] + [a] ]) matches all of "€".
// Changes the given tree. The settings are the ones in effect, after the pattern's start
// options.
//
// WARNING: must give the same tree as Hologram.Regex.ClassFolding.run/3.
export function foldClassOperations(ast, opts, settings) {
  // An option setting changes the flags up to the end of its group, the branches after it
  // included
  let flags = startFlags(opts, settings);

  const visit = (node) => {
    if (node === null || typeof node !== "object") return node;

    switch (node.type) {
      case "class":
        return node;

      case "classOperation":
        return matchesEverything(node, flags)
          ? allCharactersClass(flags.unicode)
          : node;

      case "optionSetting":
        flags = ERTS.regex.applyOptionSetting(flags, node);
        return node;
    }

    const outerFlags = flags;

    if (node.type === "optionGroup")
      flags = ERTS.regex.applyOptionSetting(flags, node);

    // Arrays too
    for (const [key, value] of Object.entries(node)) {
      node[key] = visit(value);
    }

    const isInSameGroup =
      Array.isArray(node) ||
      node.type === "alternation" ||
      node.type === "concatenation";

    if (!isInSameGroup) flags = outerFlags;

    return node;
  };

  return visit(ast);
}

function allCharactersClass(unicode) {
  return {
    type: "class",
    negated: false,
    items: [{type: "range", from: 0, to: unicode ? 0x10ffff : 0xff}],
  };
}

function matchesEverything(node, flags) {
  const {kind, low} = foldClassOperand(node, flags);

  return kind === "any" && low.every(Boolean);
}
