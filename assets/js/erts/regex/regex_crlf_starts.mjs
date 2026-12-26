/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {isNeverEntered, mustConsume} from "./regex_auto_possessifier.mjs";
import {ERTS} from "./regex_deps.mjs";

// Returns the given tree, with a start option in front when a match can't start
// between the CR and LF of a CRLF pair, except at the position where the run
// starts. It's worked out here so that the engine, which more pages download, only
// reads it. No verb has the option's name, which is the setting that
// startOptionSettings() reads it into.
//
// WARNING: must give the same tree as Hologram.Regex.CrlfStarts.put/3.
export function putCrlfStarts(ast, opts, newlineType) {
  const canBeCrlf =
    ERTS.regex.newlineLengthAt(newlineType, "\r\n", 0) === "\r\n".length;

  if (!canBeCrlf || !skipsStartInsideCrlf(ast, opts)) return ast;

  return {
    type: "concatenation",
    items: [
      {type: "startOption", name: "skipsStartInsideCrlf", value: null},
      ...listItems(ast),
    ],
  };
}

// PCRE2 keeps the groups inside and the referenced groups as bits of a 32-bit
// number, and those above 31 all share bit 0. So a backreference to one of them
// counts as one to each: in a pattern with 40 groups, \32 keeps .* from counting in
// (.*) as group 40 too. Copied on purpose to match the server.
function groupBit(number) {
  return number > 31 ? 0 : number;
}

// Returns true for a class with a CR or LF that PCRE2 takes for an explicit one. In
// a range only the ends count, and a negated class of one character, like [^\n],
// doesn't count.
function hasExplicitNewline({items, negated}) {
  return (
    !(negated && isOneCharacter(items)) &&
    items.some(({codePoint, from, to}) =>
      [codePoint, from, to].some(isNewlineCodePoint),
    )
  );
}

// Returns true for a possessive repeat that PCRE2 puts in an atomic group. It has an
// opcode of its own for ++.
function isAtomicRepeat({max, min, mode}) {
  return mode === "possessive" && !(min === 1 && max === null);
}

// Returns true for a condition, also a repeated one, unless it's in an atomic group.
function isConditional(node) {
  return (
    node.type === "conditional" ||
    (node.type === "quantifier" &&
      node.max !== 0 &&
      node.item.type === "conditional" &&
      !isAtomicRepeat(node))
  );
}

function isNewlineCodePoint(codePoint) {
  return codePoint === 0x0a || codePoint === 0x0d;
}

// Returns true for the items of a class like [a] or [a-a].
function isOneCharacter(items) {
  const [{from, to, type}] = items;

  return (
    items.length === 1 &&
    (type === "literal" || (type === "range" && from === to))
  );
}

// Returns true for an item that PCRE2 compiles to nothing, or passes over when it
// looks for the first item of a branch.
function isPassedOver(node) {
  switch (node.type) {
    case "conditional":
      return isNeverEntered(node);

    case "optionSetting":
    case "startOption":
      return true;

    case "quantifier":
      return (
        isNeverEntered(node.item) ||
        (node.max === 0 && listBranches(node.item).length === 1)
      );

    // One with a name starts with an item that holds the name, except for these
    case "verb":
      return node.name !== null && !["accept", "fail"].includes(node.verb);

    default:
      return false;
  }
}

// Returns the branches of a group. Any other item counts as one branch, and so does
// an atomic script run, whose branches PCRE2 puts in an atomic group inside it.
function listBranches(node) {
  if (node.type === "scriptRun" && node.atomic) return [node.content];

  if (node.type === "conditional") {
    return node.no === null ? [node.yes] : [node.yes, node.no];
  }

  return node.content?.branches ?? [node.content];
}

function listItems(node) {
  return node.type === "concatenation" ? node.items : [node];
}

// Returns the flags in effect after a branch. An option setting in it also applies
// to the branches after it.
function nextBranchFlags(branch, flags) {
  return listItems(branch)
    .filter((item) => item.type === "optionSetting")
    .reduce(ERTS.regex.applyOptionSetting, flags);
}

// When the newline can be CR LF, PCRE2 moves a start inside a pair past the LF,
// unless the pattern has an explicit CR or LF. A pattern whose every branch starts
// with ^ or .* is tried only after a newline and never inside a pair, so with
// multiline ^\n finds nothing in "a\r\nb", also when the newline is any and ^ itself
// matches between CR and LF. That's one of PCRE2's start optimizations, copied on
// purpose to match the server.
//
// Not copied: the server does start at an LF when a match can start with LF but not
// with CR, like [\t-\f]b in "a\r\nb".
function skipsStartInsideCrlf(ast, opts) {
  const groupNumbers = new Map();
  const names = new Set();
  const references = [];
  let hasNewline = false;

  const visit = (node) => {
    if (node === null || typeof node !== "object") return;

    switch (node.type) {
      case "backreference":
        references.push(node);
        return;

      case "class":
        hasNewline ||= hasExplicitNewline(node);
        return;

      case "group":
        if (node.name !== null) {
          const numbers = groupNumbers.get(node.name) ?? [];
          numbers.push(node.number);
          groupNumbers.set(node.name, numbers);
        }

        break;

      case "literal":
        hasNewline ||= isNewlineCodePoint(node.codePoint);
        return;

      case "startOption":
        names.add(node.name);
        return;

      case "verb":
        names.add(node.verb);
        return;
    }

    Object.values(node).forEach(visit);
  };

  visit(ast);

  if (!hasNewline) return true;
  if (opts.no_start_optimize === true || names.has("NO_START_OPT"))
    return false;

  if (startsWithLf(ast)) return false;

  const referencedBits = new Set(
    references
      .flatMap(({name, number}) => number ?? groupNumbers.get(name))
      .map(groupBit),
  );

  return startsAtLineStart(
    ast,
    {
      dotall: opts.dotall === true,
      dotStarCounts: !["NO_DOTSTAR_ANCHOR", "prune", "skip"].some((name) =>
        names.has(name),
      ),
    },
    referencedBits,
  );
}

// Returns true when every branch starts with ^ or .*, looking into groups,
// lookaheads and assertion conditions. As in PCRE2, .* counts only without dotall,
// and not in an atomic group, an assertion or a group that a backreference points
// to. A port of is_startline() in pcre2_compile.c.
function startsAtLineStart(node, flags, referencedBits) {
  const check = (child, childFlags = flags) =>
    startsAtLineStart(child, childFlags, referencedBits);

  const withoutDotStar = {...flags, dotStarCounts: false};

  switch (node.type) {
    case "alternation": {
      let branchFlags = flags;

      return node.branches.every((branch) => {
        const result = check(branch, branchFlags);
        branchFlags = nextBranchFlags(branch, branchFlags);

        return result;
      });
    }

    case "anchor":
      return node.kind === "lineStart";

    case "atomicGroup":
      return check(node.content, withoutDotStar);

    case "branchResetGroup":
    case "nonCapturingGroup":
      return check(node.content);

    case "concatenation": {
      let itemFlags = flags;

      for (const item of node.items) {
        if (!isPassedOver(item)) return check(item, itemFlags);

        itemFlags = nextBranchFlags(item, itemFlags);
      }

      return false;
    }

    // PCRE2 doesn't look whether the lookahead is negative, or into a condition that
    // the yes branch starts with, and takes a lookbehind of no characters for a
    // lookahead. Copied on purpose to match the server.
    case "conditional": {
      const {assertion} = node.condition;
      const first = listItems(node.yes).find((item) => !isPassedOver(item));

      return (
        assertion !== undefined &&
        (assertion.direction === "ahead" ||
          assertion.lengths?.every((length) => length === 0)) &&
        first !== undefined &&
        !isConditional(first) &&
        check(assertion.content, withoutDotStar) &&
        check(node.yes)
      );
    }

    case "group":
      return check(
        node.content,
        referencedBits.has(groupBit(node.number)) ? withoutDotStar : flags,
      );

    case "lookaround":
      return (
        node.direction === "ahead" &&
        !node.negated &&
        check(node.content, withoutDotStar)
      );

    case "optionGroup":
      return check(node.content, ERTS.regex.applyOptionSetting(flags, node));

    case "quantifier":
      // PCRE2 passes only over the first branch of a group repeated 0 times, and
      // judges by the second: (?:x|y){0}^\n doesn't count as starting with ^, but
      // (?:x|^y){0}\n does. Copied on purpose to match the server.
      if (node.max === 0) {
        const [first, second] = listBranches(node.item);

        const groupFlags =
          node.item.type === "optionGroup"
            ? ERTS.regex.applyOptionSetting(flags, node.item)
            : flags;

        return (
          second !== undefined &&
          check(second, nextBranchFlags(first, groupFlags))
        );
      }

      if (node.min > 0) {
        // PCRE2 marks a repeated condition that can match nothing, and doesn't look
        // into it then
        if (
          node.item.type === "conditional" &&
          node.min === 1 &&
          node.max === null &&
          !mustConsume(node.item)
        ) {
          return false;
        }

        // PCRE2 makes (?>x)++ an ordinary possessive group
        const item =
          node.item.type === "atomicGroup" &&
          node.mode === "possessive" &&
          !isAtomicRepeat(node)
            ? node.item.content
            : node.item;

        return check(item, isAtomicRepeat(node) ? withoutDotStar : flags);
      }

      return (
        node.max === null &&
        flags.dotStarCounts &&
        (node.item.type === "notNewline" ||
          (node.item.type === "dot" && !flags.dotall))
      );

    default:
      return false;
  }
}

// Returns true when PCRE2 knows that every match starts with LF. It checks for that
// before it looks for a ^ or .* at the start, so (?=^)\n doesn't count as starting
// with ^. Returns undefined for a node that leaves the first character to what comes
// after it.
function startsWithLf(node) {
  switch (node.type) {
    case "alternation": {
      const [first, ...rest] = node.branches.map(startsWithLf);

      return rest.every((result) => result === first) ? first : false;
    }

    case "anchor":
      return node.kind === "lineStart" ? false : undefined;

    case "class":
      return (
        !node.negated &&
        isOneCharacter(node.items) &&
        (node.items[0].codePoint ?? node.items[0].from) === 0x0a
      );

    case "concatenation":
      return node.items
        .map(startsWithLf)
        .find((result) => result !== undefined);

    case "conditional":
      if (node.condition.kind === "define") return undefined;

      return (
        node.no !== null &&
        startsWithLf({type: "alternation", branches: [node.yes, node.no]})
      );

    case "literal":
      return node.codePoint === 0x0a;

    case "lookaround":
    case "matchStartReset":
    case "optionSetting":
    case "startOption":
      return undefined;

    case "quantifier": {
      const result = startsWithLf(node.item);

      return node.min === 0 && result !== undefined ? false : result;
    }

    case "verb":
      return node.verb === "accept" ? false : undefined;

    default:
      return node.content !== undefined && startsWithLf(node.content);
  }
}
