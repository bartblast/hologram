/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {ERTS} from "./regex_deps.mjs";

// Returns the last character that every match of the pattern has, as
// {codePoint, isCaseless}, or null when there is none, or when knowing it wouldn't
// save work or could skip a match.
//
// Only a character after a repeat that can vary in length counts, like a+, a? or
// a{1,9}, since without one a search that finds nothing usually ends soon anyway. A
// call counts as such a repeat.
function neededCharacter(ast, opts) {
  let hasRepeat = false;
  let isOff = opts.no_start_optimize === true;
  let needed = null;

  // Returns the caseless flag in effect after the node. isRequired tells whether
  // every match goes through the node.
  const visit = (node, isCaseless, isRequired) => {
    switch (node.type) {
      case "alternation":
        // An option setting in a branch also applies to the branches after it
        node.branches.reduce(
          (flag, branch) => visit(branch, flag, false),
          isCaseless,
        );

        break;

      case "atomicGroup":
      case "group":
      case "nonCapturingGroup":
        visit(node.content, isCaseless, isRequired);
        break;

      case "branchResetGroup":
      case "lookaround":
      case "scriptRun":
        visit(node.content, isCaseless, false);
        break;

      // PCRE2 takes [a] for the character itself
      case "class":
        if (!node.negated && node.items.length === 1) {
          visit(node.items[0], isCaseless, isRequired);
        }

        break;

      case "concatenation":
        return node.items.reduce(
          (flag, item) => visit(item, flag, isRequired),
          isCaseless,
        );

      case "conditional":
        [node.condition.assertion, node.yes, node.no]
          .filter(Boolean)
          .forEach((part) => visit(part, isCaseless, false));

        break;

      case "literal":
        if (isRequired && hasRepeat) {
          needed = {codePoint: node.codePoint, isCaseless: isCaseless};
        }

        break;

      case "optionGroup":
      case "optionSetting": {
        const {caseless} = ERTS.regex.applyOptionSetting(
          {caseless: isCaseless},
          node,
        );

        if (node.type === "optionSetting") return caseless;

        visit(node.content, caseless, isRequired);
        break;
      }

      case "quantifier":
        visit(node.item, isCaseless, isRequired && node.min > 0);
        hasRepeat ||= node.max !== node.min;
        break;

      // After \C a literal can match one byte of a character
      case "singleByte":
        isOff = true;
        break;

      case "startOption":
        isOff ||= node.name === "NO_START_OPT";
        break;

      case "subroutine":
        hasRepeat = true;
        break;

      case "verb":
        isOff ||= node.verb === "accept";
        break;
    }

    return isCaseless;
  };

  visit(ast, opts.caseless === true, true);

  return isOff ? null : needed;
}

// Returns the given tree, with a start option in front that holds the last character
// that every match has, when knowing it can save work. The engine then doesn't search
// a text that has no such character, which for \w+@ would take time quadratic to the
// text's length.
//
// It's like PCRE2's required code unit, one of its start optimizations. But PCRE2 keeps
// none for a caseless character above U+007F in UTF mode, or a caseless k or s in UTF
// mode or with :ucp, so where the engine finds no match there, the server can give a
// match limit error.
//
// It's worked out here so that the engine, which more pages download, only reads it.
// The option's name tells whether the case variants count too. The engine adds them,
// since they depend on the browser's Unicode version. No verb has these names.
//
// WARNING: must give the same tree as Hologram.Regex.NeededCharacter.put/2.
export function putNeededCharacter(ast, opts) {
  const needed = neededCharacter(ast, opts);

  if (needed === null) return ast;

  const name = needed.isCaseless
    ? "neededCaselessCharacter"
    : "neededCharacter";

  return {
    type: "concatenation",
    items: [
      {type: "startOption", name: name, value: needed.codePoint},
      ...(ast.type === "concatenation" ? ast.items : [ast]),
    ],
  };
}
