/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {describeItem} from "./regex_auto_possessifier.mjs";

import {
  compiledItem,
  isLookaround,
  isPassedOver,
  isStartOptimized,
  isWordBoundary,
  startFlags,
} from "./regex_crlf_starts.mjs";

import {ERTS} from "./regex_deps.mjs";

// A code unit is a byte here, given as four times its value plus the flags below. It's null
// when PCRE2 knows of none, and undefined when no item has set it yet.

// The case of the code unit doesn't matter.
export const CASELESS = 1;

// A repeat with a variable count comes before the code unit in the pattern.
export const AFTER_REPEAT = 2;

// Returns the first code unit that PCRE2 knows every match of the tree to start with, and the last
// one, required, that it knows every match to have after it. Each is null when PCRE2 knows of none.
// They can be the first and the last byte of a character that takes more than one. The settings are
// the ones in effect, after the pattern's start options.
//
// requiredByte is the byte that PCRE2 compares with the one that a lookahead at the start asks for:
// it keeps the value of the last one it required, also when it finds that a match can go without it.
// It's 0 when there was none, or when the pattern has no positive lookahead.
export function knownCodeUnits(ast, opts, settings) {
  if (!isStartOptimized(ERTS.regex.listItems(ast), opts)) {
    return {first: null, required: null, requiredByte: 0};
  }

  const {first, hasLookahead, required, requiredByte} = patternCodeUnits(
    ast,
    startFlags(opts, settings),
  );

  return {
    first: first ?? null,
    required,
    requiredByte: hasLookahead ? requiredByte : 0,
  };
}

// Returns the given tree, with a start option in front when PCRE2 misses the matches with no
// second letter. The option holds that letter, and its name tells whether the letter's case
// doesn't matter. No verb has these names. The settings are the ones in effect, after the
// pattern's start options.
//
// When PCRE2 doesn't know what a match starts with, it takes a letter that a lookahead at the
// start asks for. It then looks for the last letter that every match has only after the first
// one, unless the two are the same. It compares them without looking at their case, so in
// caseless (?=a)b?A it takes a and A for two letters, and doesn't match in "a". It's a bug of
// PCRE2, copied to match the server.
//
// The letters have to be exactly the ones that PCRE2 finds, since with another one real
// matches would be lost. So the functions here are ports of the ones in pcre2_compile.c.
//
// With the anchored compile option PCRE2 looks for the last letter only when a repeat with a
// variable count comes before it. In (?=a)(?:|b)A there's none, but it still takes a and A for
// two characters, so it only misses a match at the last character.
//
// TODO: once an OTP release has the fix for https://github.com/PCRE2Project/pcre2/issues/1216,
// remove it with the functions that only it uses, and move knownCodeUnits() with its own to
// regex_needed_character.mjs.
//
// WARNING: must give the same tree as Hologram.Regex.LaterCharacter.put/3.
export function putLaterCharacter(ast, opts, settings) {
  const items = ERTS.regex.listItems(ast);
  if (!isStartOptimized(items, opts)) return ast;

  const flags = startFlags(opts, settings);

  const asserted = assertedLetter(ast, flags, false);
  if (asserted === null) return ast;

  const {first, required} = patternCodeUnits(ast, flags);

  if (
    isKnown(first) ||
    !isKnown(required) ||
    !isOtherCase(asserted >> 2, required >> 2) ||
    !((asserted | required) & CASELESS)
  ) {
    return ast;
  }

  let name = required & CASELESS ? "laterCaselessCharacter" : "laterCharacter";

  let value = required >> 2;

  if (opts.anchored === true && !(required & AFTER_REPEAT)) {
    name = "laterAnyCharacter";
    value = null;
  }

  return {
    type: "concatenation",
    items: [{type: "startOption", name, value}, ...items],
  };
}

// Returns the letter that the first item of a branch asks for, see assertedLetter().
function assertedItemLetter(node, flags, isInLookahead) {
  switch (node.type) {
    // A pattern's branches are an item of their own after a start option
    case "alternation":
      return assertedLetter(node, flags, isInLookahead);

    case "atomicGroup":
    case "branchResetGroup":
    case "group":
    case "nonCapturingGroup":
    case "scriptRun":
      return assertedLetter(node.content, flags, isInLookahead);

    case "class":
    case "literal": {
      const character = isInLookahead ? describeCharacter(node, flags) : null;

      return character !== null && isAsciiLetter(character.first >> 2)
        ? character.first
        : null;
    }

    case "lookaround":
      return node.direction === "ahead" && !node.negated
        ? assertedLetter(node.content, flags, true)
        : null;

    case "optionGroup":
      return assertedLetter(
        node.content,
        ERTS.regex.applyOptionSetting(flags, node),
        isInLookahead,
      );

    case "quantifier":
      return node.min === 0 || ERTS.regex.isMarkedEmptyRepeat(node)
        ? null
        : assertedItemLetter(node.item, flags, isInLookahead);

    default:
      return null;
  }
}

// Returns the letter that a lookahead at the start of every branch asks for, or null. A port
// of find_firstassertedcu(). Characters that aren't ASCII letters don't matter here.
function assertedLetter(node, flags, isInLookahead) {
  let letter;

  for (const branch of listAlternatives(node)) {
    let branchLetter;

    // An option setting in a branch also applies to the branches after it
    for (const item of ERTS.regex.listItems(branch)) {
      if (item.type === "optionSetting") {
        flags = ERTS.regex.applyOptionSetting(flags, item);
      } else if (branchLetter === undefined) {
        const compiled = compiledItem(item, flags);

        if (compiled !== null && !isSkipped(compiled)) {
          branchLetter = assertedItemLetter(compiled, flags, isInLookahead);
        }
      }
    }

    letter ??= branchLetter ?? null;
    if (letter === null || branchLetter !== letter) return null;
  }

  return letter;
}

// Returns the first and the required code unit of a branch, along with the flags in effect
// after it. A port of compile_branch().
//
// For an item that can be left out, PCRE2 goes back to the values that it saved before the
// item. Some items don't save them, so it goes back further there: after (?=a)b?Ax? it still
// requires A, but with caseless and unicode not after (?=a)b?As?, since s has three case
// forms. Copied on purpose, since it decides which matches the server misses.
function branchCodeUnits(branch, flags, context) {
  const state = {
    context,
    first: undefined,
    flags,
    required: null,
    // The value of the last required code unit, also when it's no longer required
    requiredByte: 0,
    savedFirst: undefined,
    savedRequired: null,
    savedRequiredByte: 0,
  };

  for (const item of ERTS.regex.listItems(branch)) {
    readItem(state, item);
    if (isKnown(state.required)) state.requiredByte = state.required >> 2;
  }

  return state;
}

// Returns the first and last byte of the character that an item stands for, or null when it's
// not a single character, or one that PCRE2 has no bytes for: a caseless one takes more than
// one byte, or has more than two case forms.
function describeCharacter(node, flags) {
  const {chars, negated} = describeItem(node, flags) ?? {};
  if (negated || !(chars?.length < 3)) return null;

  const ignoresCase = flags.caseless || chars.length > 1;

  const bytes = flags.unicode
    ? ERTS.utf8Encoder.encode(String.fromCodePoint(chars[0]))
    : [chars[0]];

  return ignoresCase && bytes.length > 1
    ? null
    : {
        first: bytes[0] * 4 + ignoresCase,
        isSingleByte: bytes.length === 1,
        last: bytes.at(-1) * 4 + ignoresCase,
      };
}

// Returns the first and the required code unit of a pattern or a group. The required one is
// the last that every match has. A port of compile_regex(). The context has the names that
// scanPattern() finds and the flag for code units that come after the items read so far.
function groupCodeUnits(node, flags, context) {
  const [{first, required, requiredByte}, ...rest] = listAlternatives(node).map(
    (branch) => {
      const state = branchCodeUnits(branch, flags, context);

      // An option setting in a branch also applies to the branches after it
      flags = state.flags;

      return state;
    },
  );

  return rest.reduce(
    (group, branch) => {
      if (group.first !== branch.first) {
        // The first code unit of a branch is one that the branch requires too
        if (isKnown(group.first) && !isKnown(group.required)) {
          group.required = group.first;
          group.requiredByte = group.first >> 2;
        }

        group.first = null;
      }

      const branchRequired =
        !isKnown(group.first) && isKnown(branch.first)
          ? (branch.required ?? branch.first)
          : branch.required;

      // Every flag but the one for a repeat has to be the same too
      group.required =
        isKnown(group.required) &&
        isKnown(branchRequired) &&
        (group.required | AFTER_REPEAT) === (branchRequired | AFTER_REPEAT)
          ? group.required | branchRequired
          : null;

      return group;
    },
    {first, required, requiredByte},
  );
}

function isAsciiLetter(byte) {
  return (byte >= 0x41 && byte <= 0x5a) || (byte >= 0x61 && byte <= 0x7a);
}

function isKnown(codeUnit) {
  return codeUnit !== null && codeUnit !== undefined;
}

// Returns true when the bytes are the two cases of the same ASCII letter. The first one has to
// be an ASCII letter.
function isOtherCase(letter, byte) {
  return (letter ^ byte) === 0x20;
}

// Returns true for an item that PCRE2 passes over when it looks for the first one of a branch,
// also a word boundary, a negative lookahead or a lookbehind.
function isSkipped(node) {
  const {direction, negated} = node.type === "quantifier" ? node.item : node;

  return (
    isPassedOver(node) ||
    isWordBoundary(node) ||
    (isLookaround(node) && (negated || direction === "behind"))
  );
}

function listAlternatives(node) {
  return node.type === "alternation" ? node.branches : [node];
}

// Returns the first and the required code unit of a pattern. With an (*ACCEPT) PCRE2 requires
// none, but it keeps the first one.
function patternCodeUnits(ast, flags) {
  const {hasAccept, hasLookahead, sharedNames} = scanPattern(ast);

  // A pattern's branches are an item of their own after a start option
  const lastItem = ERTS.regex.listItems(ast).at(-1);
  const pattern = lastItem?.type === "alternation" ? lastItem : ast;

  const {first, required, requiredByte} = groupCodeUnits(pattern, flags, {
    repeatFlag: 0,
    sharedNames,
  });

  return {
    first,
    hasLookahead,
    required: hasAccept ? null : required,
    requiredByte: hasAccept ? 0 : requiredByte,
  };
}

function readCharacter(state, node) {
  // One with more than two case forms, like k with unicode, is a property for PCRE2
  const {chars, negated} = describeItem(node, state.flags) ?? {};

  if (!negated && chars?.length > 2) {
    if (state.first === undefined) state.first = state.savedFirst = null;
    return;
  }

  const isLetter = !negated && chars !== undefined;
  if (!isLetter) return readUnknown(state);

  const character = describeCharacter(node, state.flags);
  const {repeatFlag} = state.context;

  if (state.first === undefined) {
    state.savedFirst = null;
    state.savedRequired = state.required;
    state.savedRequiredByte = state.requiredByte;
    state.first = character?.first ?? null;

    if (character === null) {
      state.required = null;
    } else if (!character.isSingleByte) {
      state.required = character.last | repeatFlag;
    }
  } else {
    save(state);
    if (character !== null) state.required = character.last | repeatFlag;
  }
}

// Updates the state by a group. Returns whether the group gave the branch its first code unit.
function readGroup(state, node, flags = state.flags) {
  const {repeatFlag} = state.context;
  let {first, required} = groupCodeUnits(node, flags, state.context);

  save(state);

  const isFirst = state.first === undefined && first !== undefined;

  if (isFirst) {
    state.first = first;
    state.savedFirst = null;
  } else if (isKnown(first)) {
    required ??= first | repeatFlag;
  }

  state.required = required ?? state.required;

  return isFirst && isKnown(first);
}

// Updates the state by an item of a branch. Returns whether the item is a group that gave the
// branch its first code unit.
function readItem(state, node) {
  const {context, flags} = state;

  switch (node.type) {
    case "anchor":
      if (node.kind === "lineStart") {
        if (flags.multiline && state.first === undefined) {
          state.first = state.savedFirst = null;
        }
      } else if (node.kind !== "lineEnd") {
        save(state);
      }

      return false;

    // PCRE2 doesn't save the first code unit at a name that several groups share
    case "backreference":
      if (state.first === undefined) {
        state.first = null;
        if (!context.sharedNames.has(node.name)) state.savedFirst = null;
      }

      return false;

    case "class":
    case "literal":
      readCharacter(state, node);
      return false;

    case "conditional": {
      const {assertion, kind} = node.condition;

      // PCRE2 puts the condition's lookaround in front of the yes branch
      const yes = {
        type: "concatenation",
        items: [
          ...(assertion ? [assertion] : []),
          ...ERTS.regex.listItems(node.yes),
        ],
      };

      if (node.no !== null) {
        return readGroup(state, {
          type: "alternation",
          branches: [yes, node.no],
        });
      }

      // Only for the repeats in it, since a match can go without it
      groupCodeUnits(yes, flags, context);

      if (kind !== "define") readUnknown(state);

      return false;
    }

    case "lookaround": {
      save(state);

      // Also reads the other lookarounds, for the repeats in them
      const group = groupCodeUnits(node.content, flags, context);

      if (
        node.direction === "ahead" &&
        !node.negated &&
        isKnown(group.first) &&
        isKnown(group.required)
      ) {
        state.required = group.required;
      }

      return false;
    }

    case "matchStartReset":
      save(state);
      return false;

    case "optionGroup":
      return readGroup(
        state,
        node.content,
        ERTS.regex.applyOptionSetting(flags, node),
      );

    case "optionSetting":
      state.flags = ERTS.regex.applyOptionSetting(flags, node);
      return false;

    case "quantifier":
      readRepeat(state, node);
      return false;

    case "startOption":
      return false;

    // No first code unit can come after an (*ACCEPT)
    case "verb":
      if (node.verb === "accept" && state.first === undefined) {
        state.first = null;
      }

      return false;

    case "subroutine":
      state.first ??= null;
      state.savedFirst = state.first;
      return false;

    default:
      if (node.content === undefined) {
        readUnknown(state);
        return false;
      }

      return readGroup(state, node.content);
  }
}

function readRepeat(state, {item, max, min}) {
  const {repeatFlag} = state.context;
  const isFirst = readItem(state, item);

  if (min === 0) {
    state.first = state.savedFirst;
    state.required = state.savedRequired;
    state.requiredByte = state.savedRequiredByte;
  } else if (min > 1) {
    // The second copy comes after the first one
    if (isFirst) state.required ??= state.first;

    if (item.type === "class" || item.type === "literal") {
      const character = describeCharacter(item, state.flags);
      if (character?.isSingleByte) {
        state.required = character.last | repeatFlag;
      }
    }
  }

  if (min !== max) state.context.repeatFlag = AFTER_REPEAT;
}

// Reads an item that can match different characters.
function readUnknown(state) {
  state.first ??= null;
  save(state);
}

function save(state) {
  state.savedFirst = state.first;
  state.savedRequired = state.required;
  state.savedRequiredByte = state.requiredByte;
}

// Returns whether the pattern has an (*ACCEPT), after which PCRE2 requires no code unit, whether it
// has a positive lookahead, and the names that groups with different numbers share.
function scanPattern(ast) {
  const numbers = new Map();
  const sharedNames = new Set();
  let hasAccept = false;
  let hasLookahead = false;

  const visit = (node) => {
    if (node === null || typeof node !== "object") return;

    if (node.type === "verb") {
      hasAccept ||= node.verb === "accept";
    } else if (node.type === "lookaround") {
      hasLookahead ||= node.direction === "ahead" && !node.negated;
    } else if (node.type === "group" && node.name !== null) {
      const number = numbers.get(node.name) ?? node.number;
      if (number !== node.number) sharedNames.add(node.name);
      numbers.set(node.name, number);
    }

    Object.values(node).forEach(visit);
  };

  visit(ast);

  return {hasAccept, hasLookahead, sharedNames};
}
