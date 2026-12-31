/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {ERTS} from "./regex_deps.mjs";
import {applyOptionSetting} from "./regex_options.mjs";

// Items that take a character whatever follows them.
const CONSUMING_ITEM_TYPES = new Set([
  "class",
  "classOperation",
  "dot",
  "graphemeCluster",
  "literal",
  "newlineSequence",
  "notNewline",
  "shorthand",
  "singleByte",
  "unicodeProperty",
]);

// Returns true for (?!), also with option settings inside. PCRE2 leaves out a setting that
// changes no option, so (?!(?-i)) is empty where i is off, but (?!(?i)) isn't. Copied on
// purpose to match the server.
export function isEmptyNegativeLookahead(
  {content, direction, negated, type},
  flags,
) {
  const {letters} = flags;

  return (
    type === "lookaround" &&
    direction === "ahead" &&
    negated &&
    listItems(content).every((item) => {
      if (item.type !== "optionSetting") return false;

      const next = applyOptionSetting(flags, item);

      return (
        next.letters.length === letters.length &&
        next.letters.every((letter) => letters.includes(letter))
      );
    })
  );
}

// Returns true for a group repeated with + that can match nothing. PCRE2 marks it with
// an opcode of its own, which find_firstassertedcu() doesn't look into. It turns an atomic
// group repeated with ++ into a plain group first.
export function isMarkedEmptyRepeat({item, max, min, mode}) {
  return (
    min === 1 &&
    max === null &&
    (["branchResetGroup", "nonCapturingGroup", "optionGroup"].includes(
      item.type,
    ) ||
      (item.type === "atomicGroup" && mode === "possessive")) &&
    !mustConsume(item)
  );
}

// Returns true for a group whose repeat PCRE2 ignores, since its condition is always
// false and it has no other branch.
export function isNeverEntered({condition, no, type}) {
  return (
    type === "conditional" &&
    no === null &&
    (condition.kind === "define" ||
      (condition.kind === "version" && !versionHolds(condition)))
  );
}

// Returns what PCRE2 looks into for the last optional copy of a repeated condition: its branches,
// with the assertion as the first item of the first one. Returns null when it gives up there,
// at a condition that isn't an assertion, or at one repeated with *+, which is in another group.
export function lastCopyContent({item, max, mode}) {
  const {assertion} = item.condition;

  if (assertion === undefined || (max === null && mode === "possessive")) {
    return null;
  }

  const [yes, ...rest] = listBranches(item);

  return {
    type: "alternation",
    branches: [
      {type: "concatenation", items: [assertion, ...listItems(yes)]},
      ...rest,
    ],
  };
}

// Returns the branches of a group. Any other item counts as one branch, and so does
// an atomic script run, whose branches PCRE2 puts in an atomic group inside it.
export function listBranches(node) {
  if (node.type === "scriptRun" && node.atomic) return [node.content];

  if (node.type === "conditional") {
    return node.no === null ? [node.yes] : [node.yes, node.no];
  }

  return node.content?.branches ?? [node.content];
}

export function listItems(node) {
  return node.type === "concatenation" ? node.items : [node];
}

// Returns true for a lookbehind, except for one of no characters, which PCRE2 takes for a
// lookahead.
export function looksBack({direction, lengths}) {
  return direction === "behind" && !lengths?.every((length) => length === 0);
}

// Returns true when PCRE2 finds that the node can't match the empty string. False
// doesn't mean that it can, since PCRE2 doesn't look into calls and references.
export function mustConsume(node) {
  switch (node.type) {
    case "alternation":
      return node.branches.every(mustConsume);

    case "concatenation": {
      const end = node.items.findIndex(
        ({type, verb}) => type === "verb" && verb === "accept",
      );

      return node.items
        .slice(0, end === -1 ? undefined : end)
        .some(mustConsume);
    }

    case "conditional":
      return node.no !== null && [node.yes, node.no].every(mustConsume);

    case "lookaround":
      return false;

    case "quantifier":
      return node.min > 0 && mustConsume(node.item);

    default:
      return node.content === undefined
        ? CONSUMING_ITEM_TYPES.has(node.type)
        : mustConsume(node.content);
  }
}

// Returns the letters of the options that are set at the start of a pattern.
export function startLetters(opts) {
  return Object.entries({
    i: opts.caseless,
    J: opts.dupnames,
    m: opts.multiline,
    n: opts.no_auto_capture,
    s: opts.dotall,
    U: opts.ungreedy,
    x: opts.extended,
  }).flatMap(([letter, isSet]) => (isSet === true ? letter : []));
}

// Returns true when the server's PCRE2 version meets a VERSION condition
export function versionHolds(condition) {
  // The server's version, like "10.48 2026-08-31".
  const [major, minor] = ERTS.pcre2Version
    .split(".", 2)
    .map((part) => parseInt(part, 10));

  if (condition.gte) {
    return (
      major > condition.major ||
      (major === condition.major && minor >= condition.minor)
    );
  }

  return major === condition.major && minor === condition.minor;
}
