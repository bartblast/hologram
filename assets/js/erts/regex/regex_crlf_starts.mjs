/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {
  applyOptionSetting,
  describeItem,
  isNeverEntered,
  mustConsume,
} from "./regex_auto_possessifier.mjs";
import {ERTS} from "./regex_deps.mjs";

// PCRE2 stops looking for what a match can start with after this many groups, where each
// copy of a repeated group counts. The limit also keeps nested repeats fast here.
const MAX_VISITED_GROUPS = 1000;

// The options that an option letter stands for, when it's not only the one with its name.
const OPTIONS_OF_LETTERS = {
  a: ["aD", "aP", "aS", "aT", "aW"],
  aP: ["aP", "aT"],
  xx: ["x", "xx"],
};

// Returns the given tree, with a start option in front when a match can't start
// between the CR and LF of a CRLF pair, except at the position where the run
// starts. It's worked out here so that the engine, which more pages download, only
// reads it. No verb has the option's name, which is the setting that
// startOptionSettings() reads it into. The settings are the ones in effect, after the
// pattern's start options.
//
// WARNING: must give the same tree as Hologram.Regex.CrlfStarts.put/3.
export function putCrlfStarts(ast, opts, settings) {
  const canBeCrlf =
    ERTS.regex.newlineLengthAt(settings.newlineType, "\r\n", 0) ===
    "\r\n".length;

  if (!canBeCrlf || !skipsStartInsideCrlf(ast, opts, settings)) return ast;

  return {
    type: "concatenation",
    items: [
      {type: "startOption", name: "skipsStartInsideCrlf", value: null},
      ...listItems(ast),
    ],
  };
}

// Returns the letters of the options in effect after an option setting. Setting or unsetting
// x also unsets xx.
function applyOptionLetters(letters, {reset, set, unset}) {
  const [added, removed] = [set, unset].map((part) =>
    (part.match(/a[DPSTW]?|xx|./g) ?? []).flatMap(
      (letter) => OPTIONS_OF_LETTERS[letter] ?? letter,
    ),
  );

  if (added.includes("x") !== added.includes("xx") || removed.includes("x")) {
    removed.push("xx");
  }

  const kept = reset
    ? letters.filter((letter) => !"imnsxx".includes(letter))
    : letters;

  return [...new Set([...kept, ...added])].filter(
    (letter) => !removed.includes(letter),
  );
}

// PCRE2 puts some possessive repeats in an atomic group, as an ordinary repeat.
function atomicGreedyRepeat(node) {
  return {type: "atomicGroup", content: {...node, mode: "greedy"}};
}

// Returns true when PCRE2 finds that a match can start with LF but not with CR. A port of
// set_start_bits() in pcre2_study.c for a pattern without an explicit CR or LF, where
// only a class can match one of the two but not the other.
//
// PCRE2 gives up at many items, and then it doesn't know what a match can start with,
// like at a condition or a property, or after 1000 groups. So [\t-\f]b|\p{L} doesn't match
// in "a\r\nb". It also doesn't always look into a lookahead, see
// dropLookaheadsBeforeCharacter(), but it does look into an optional negative one, so
// (?!\s)?[\t-\f]b doesn't match there either. Copied on purpose to match the server.
function canStartWithLfOnly(ast, startFlags) {
  let hasLf = false;
  let visitedGroupCount = 0;

  // The visits return true when every match takes a character by the end of the node,
  // false when what follows matters too, and null when PCRE2 gives up. An item that can
  // match CR also gives null, since the answer is known then.

  const visit = (node, flags) => {
    return isOverGroupLimit() ? null : visitBranches(node, flags);
  };

  const isOverGroupLimit = () => ++visitedGroupCount > MAX_VISITED_GROUPS;

  const visitBranches = (node, flags) => {
    const branches = node.type === "alternation" ? node.branches : [node];
    let result = true;

    for (const branch of branches) {
      const steps = [];

      // An option setting in a branch also applies to the branches after it
      for (const item of listItems(branch)) {
        if (item.type === "optionSetting") {
          flags = {
            ...applyOptionSetting(flags, item),
            letters: applyOptionLetters(flags.letters, item),
          };
        } else if (item.type !== "startOption") {
          const node = compiledItem(item, flags);
          if (node !== null) steps.push({node, flags});
        }
      }

      const branchResult = visitSteps(steps);
      if (branchResult === null) return null;

      result &&= branchResult;
    }

    return result;
  };

  const visitSteps = (steps) => {
    for (const {node, flags} of dropLookaheadsBeforeCharacter(steps)) {
      const result = visitItem(node, flags);
      if (result !== false) return result;
    }

    return false;
  };

  const visitItem = (node, flags) => {
    switch (node.type) {
      // A pattern's branches are an item of their own after a start option
      case "alternation":
        return visitBranches(node, flags);

      case "anchor":
        return isWordBoundary(node) ||
          (node.kind === "lineStart" && !flags.multiline)
          ? false
          : null;

      case "conditional":
        return null;

      case "lookaround":
        return node.direction === "ahead" && !node.negated
          ? visit(node.content, flags)
          : false;

      case "optionGroup":
        return visit(node.content, {
          ...applyOptionSetting(flags, node),
          letters: applyOptionLetters(flags.letters, node),
        });

      case "quantifier":
        if (node.max === 0) return false;

        return isGroup(node.item)
          ? visitGroupRepeat(node, flags)
          : visitCharacter(node.item, flags, node.min === 0);

      default:
        return node.content === undefined
          ? visitCharacter(node, flags, false)
          : visit(node.content, flags);
    }
  };

  const visitCharacter = (node, flags, isOptional) => {
    const item = describeItem(node, flags);

    // PCRE2 takes a character with more than two case forms, like a caseless k, for a
    // property, and gives up at an optional one
    if (item?.chars !== undefined) {
      return item.negated || (isOptional && item.chars.length > 2)
        ? null
        : !isOptional;
    }

    // The types that match neither CR nor LF
    if ("Sdhw".includes(item?.type ?? "none")) return !isOptional;

    // PCRE2 also gives up at a negated class of characters above U+00FF
    if (
      item?.low === undefined ||
      item.low[0x0d] ||
      (item.listsOnlyHigh && item.negated)
    ) {
      return null;
    }

    hasLf ||= item.low[0x0a] === true;

    return !isOptional;
  };

  // PCRE2 writes a repeated group out: (?:x){2,4} as (?:x)(?:x)(?:(?:x)(?:x)?)?. The copies
  // are only visited here, one after another until the answer is known, since writing them
  // out takes seconds for a few hundred big repeats.
  const visitGroupRepeat = (node, flags) => {
    const {item, max, min} = node;

    for (let i = 0; i < min; i++) {
      const previousCount = visitedGroupCount;

      const result = visitItem(item, flags);
      if (result !== false) return result;

      // No group was visited, so the other copies change nothing either
      if (visitedGroupCount === previousCount) break;
    }

    if (max === min || (max === null && min > 0)) return false;

    // Each optional copy but the last is in a group with the next ones
    for (let i = min + 1; i < max; i++) {
      if (isOverGroupLimit()) return null;

      const result = visitItem(item, flags);
      if (result !== false) return result === null ? null : false;
    }

    return visitOptionalGroup(node, flags) === null ? null : false;
  };

  // PCRE2 looks into the group itself, so into a negative lookahead and a condition too.
  // It gives up at a lookbehind.
  const visitOptionalGroup = ({item, max, mode}, flags) => {
    if (item.type !== "conditional") {
      return item.content === undefined || looksBack(item)
        ? null
        : visitItem(
            item.type === "lookaround"
              ? {type: "nonCapturingGroup", content: item.content}
              : item,
            flags,
          );
    }

    const {assertion} = item.condition;

    // PCRE2 puts a condition repeated with *+ in another group
    if (assertion === undefined || (max === null && mode === "possessive")) {
      return null;
    }

    const [yes, ...rest] = listBranches(item);

    return visit(
      {
        type: "alternation",
        branches: [
          {type: "concatenation", items: [assertion, ...listItems(yes)]},
          ...rest,
        ],
      },
      flags,
    );
  };

  return visit(ast, startFlags) === true && hasLf;
}

// Returns the item that PCRE2 compiles the given one to, where it matters for what a match
// can start with, or null for a character repeated zero times, which it leaves out.
//
// PCRE2 also makes (?!) a (*FAIL), unless it's repeated.
function compiledItem(node, flags) {
  if (node.type !== "quantifier") {
    return isEmptyNegativeLookahead(node, flags)
      ? {type: "verb", verb: "fail", name: null}
      : node;
  }

  const {item, min} = node;

  if (!isGroup(item)) {
    if (node.max === 0) return null;

    return isAtomicCharacterRepeat(node, flags)
      ? atomicGreedyRepeat(node)
      : node;
  }

  if (isNeverEntered(item)) return item;
  if (node.max === 0) return node;

  const max =
    item.type === "lookaround" && node.max === null ? min + 1 : node.max;

  const repeat = {...node, max};

  // PCRE2 has opcodes of their own for *+ and ++
  return node.mode === "possessive" && (max !== null || min > 1)
    ? atomicGreedyRepeat(repeat)
    : repeat;
}

// Drops the lookaheads before an item that PCRE2 knows takes a character. It doesn't look
// into those, so (?=\s)a|[\t-\f]b can start with LF but not with CR. It doesn't know that
// of a class or of a repeat like \s+, so (?=\s)[ab]|[\t-\f]b can start with CR too. Copied
// on purpose to match the server.
function dropLookaheadsBeforeCharacter(steps) {
  const keptSteps = [];
  let nextStep = null;
  let isBeforeCharacter = null;

  for (const step of [...steps].reverse()) {
    if (isLookaround(step.node)) {
      isBeforeCharacter ??= nextStep !== null && takesKnownCharacter(nextStep);
      if (isBeforeCharacter) continue;
    } else if (!isWordBoundary(step.node)) {
      nextStep = step;
      isBeforeCharacter = null;
    }

    keptSteps.push(step);
  }

  return keptSteps.reverse();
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

// Returns true for a possessive repeat of a single character that PCRE2 puts in an atomic
// group, like \d{1,3}+. It writes that out as \d\d{0,2}, and has no possessive opcode for
// the first part. Characters and classes, as in a{1,3}+, have one for the whole repeat.
function isAtomicCharacterRepeat({item, max, min, mode}, flags) {
  if (mode !== "possessive" || min !== 1 || max === null || max === 1) {
    return false;
  }

  const {chars, low} = describeItem(item, flags) ?? {};

  return low === undefined && !(chars?.length < 3);
}

// Returns true for a possessive repeat of a group that PCRE2 puts in an atomic group. It has an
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

// Returns true for (?!), also with option settings inside. PCRE2 leaves out a setting that
// changes no option, so (?!(?-i)) is empty where i is off, but (?!(?i)) isn't. Copied on
// purpose to match the server.
function isEmptyNegativeLookahead(
  {content, direction, negated, type},
  {letters},
) {
  return (
    type === "lookaround" &&
    direction === "ahead" &&
    negated &&
    listItems(content).every((item) => {
      if (item.type !== "optionSetting") return false;

      const newLetters = applyOptionLetters(letters, item);

      return (
        newLetters.length === letters.length &&
        newLetters.every((letter) => letters.includes(letter))
      );
    })
  );
}

// Returns true for an item that PCRE2 repeats as a group.
function isGroup({content, type}) {
  return (
    content !== undefined || type === "conditional" || type === "subroutine"
  );
}

// Returns true for a lookaround, also one repeated a fixed number of times, since each copy
// is a lookaround.
function isLookaround({item, max, min, type}) {
  return (
    type === "lookaround" ||
    (item?.type === "lookaround" && max === min && max > 0)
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

function isWordBoundary({kind}) {
  return kind === "wordBoundary" || kind === "nonWordBoundary";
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

// Returns true for a lookbehind, except for one of no characters, which PCRE2 takes for a
// lookahead.
function looksBack({direction, lengths}) {
  return direction === "behind" && !lengths?.every((length) => length === 0);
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
// Another one makes an exception. PCRE2 jumps to the first character that a match can
// start with, so when that can be LF but not CR, it jumps over the CR and does start at
// the LF: [\t-\f]b matches in "a\r\nb". Copied on purpose too. One case isn't: after a
// (*SKIP) to the LF, PCRE2 moves the start past it anyway.
function skipsStartInsideCrlf(ast, opts, {ucp, unicode}) {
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

  const isOptimized =
    opts.no_start_optimize !== true && !names.has("NO_START_OPT");

  if (!isOptimized) return !hasNewline;

  if (hasNewline) {
    if (startsWithLf(ast)) return false;
  } else {
    const flags = {
      ascii: [],
      caseless: opts.caseless === true,
      letters: Object.entries({
        i: opts.caseless,
        J: opts.dupnames,
        m: opts.multiline,
        n: opts.no_auto_capture,
        s: opts.dotall,
        U: opts.ungreedy,
        x: opts.extended,
      }).flatMap(([letter, isSet]) => (isSet === true ? letter : [])),
      multiline: opts.multiline === true,
      ucp,
      unicode,
    };

    if (!canStartWithLfOnly(ast, flags)) return true;
  }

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
        !looksBack(assertion) &&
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

// Returns true for an item that PCRE2 knows takes a character.
function takesKnownCharacter({flags, node}) {
  const {item, max, min} =
    node.type === "quantifier" ? node : {item: node, max: 1, min: 1};

  if (min === 0 || isGroup(item)) return false;

  const {chars, negated, type} = describeItem(item, flags) ?? {};

  if (chars?.length < 3) return !negated;

  return (
    min === 1 &&
    max !== null &&
    (chars === undefined ? "DRSWdhsvw".includes(type ?? "none") : !negated)
  );
}
