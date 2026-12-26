/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {mustConsume} from "./regex_auto_possessifier.mjs";
import {
  firstCodeUnit,
  isGroup,
  knownStarts,
  listItems,
  startFlags,
} from "./regex_crlf_starts.mjs";

// PCRE2 works out no minimum length with a backreference to a group above this number.
const MAX_BACKREFERENCE = 128;

// The longest minimum length that PCRE2 keeps.
const MAX_LENGTH = 0xffff;

// PCRE2 gives up on the minimum length after this many groups, where each copy of a repeated
// group counts. The limit also keeps nested repeats fast here.
const MAX_VISITED_GROUPS = 1001;

// Returns the given tree of a pattern with \C, with the start options in front that tell the
// engine which starts PCRE2 skips. It's worked out here so that the engine, which more pages
// download, only reads them. No verb has the options' names, which are the settings that
// startOptionSettings() reads them into. The settings are the ones in effect, after the
// pattern's start options.
//
// After a match that ends inside a character, the next run starts there. When PCRE2 knows what
// a match can start with, it jumps to the next character, since what's left of this one can't
// be the start of any. So \S\C matches once in "€€", though the \S could take the rest of the
// first €. PCRE2 also gives up when there are fewer bytes left than the characters that a
// match has at least, so \S*\C{2} matches once in "b\u212A". Both are start optimizations,
// copied on purpose to match the server.
//
// WARNING: must give the same tree as Hologram.Regex.TornStarts.put/3.
export function putTornStarts(ast, opts, settings) {
  const items = listItems(ast);

  const isOptimized =
    opts.no_start_optimize !== true &&
    !items.some(
      ({name, type}) => type === "startOption" && name === "NO_START_OPT",
    );

  if (!isOptimized) return ast;

  const flags = startFlags(opts, settings);
  const minLength = minimumLength(ast);
  const options = [];

  // No character starts with a byte that comes later in one, so it doesn't matter which bytes a
  // match can start with
  if (
    typeof firstCodeUnit(ast, flags) === "number" ||
    knownStarts(ast, flags) !== null
  ) {
    options.push({type: "startOption", name: "skipsTornStart", value: null});
  }

  // Any start but the one at the end has a byte left
  if (minLength > 1) {
    options.push({type: "startOption", name: "minLength", value: minLength});
  }

  return options.length === 0
    ? ast
    : {type: "concatenation", items: [...options, ...items]};
}

// Returns the groups by number, the numbers of the groups with each name, the references, and
// whether the pattern has a (*ACCEPT) or a (?|. A group has the numbers of the groups around it.
function collectGroups(ast) {
  const groups = new Map();
  const names = new Map();
  const references = [];
  let hasAccept = false;
  let hasBranchReset = false;

  const visit = (node, ancestors, repeat, isCopied) => {
    if (node === null || typeof node !== "object") return;

    switch (node.type) {
      case "backreference":
        references.push(node);
        return;

      case "branchResetGroup":
        hasBranchReset = true;
        break;

      case "group": {
        const {name, number} = node;
        const group = groups.get(number);

        if (group === undefined) {
          groups.set(number, {
            ancestors,
            isDuplicate: isCopied,
            // Then PCRE2 marks the copy that a call finds
            isMarked:
              repeat !== null && repeat.min < 2 && marksUnlimitedCopy(repeat),
            node,
          });
        } else {
          group.isDuplicate = true;
        }

        if (name !== null) {
          names.set(name, (names.get(name) ?? new Set()).add(number));
        }

        ancestors = [...ancestors, number];
        break;
      }

      case "quantifier":
        visit(
          node.item,
          ancestors,
          node,
          isCopied || (node.max ?? node.min) > 1,
        );

        return;

      case "verb":
        hasAccept ||= node.verb === "accept";
        return;
    }

    Object.values(node).forEach((child) =>
      visit(child, ancestors, null, isCopied),
    );
  };

  // The whole pattern is group 0
  visit(ast, [0], null, false);

  return {groups, hasAccept, hasBranchReset, names, references};
}

function listBranches(content) {
  const items = listItems(content).filter(({type}) => type !== "startOption");

  return items.length === 1 && items[0].type === "alternation"
    ? items[0].branches
    : [content];
}

// Returns true for an unlimited repeat of a group that can match nothing. PCRE2 marks its last
// copy, and takes the length of that one for 0. It never marks a script run, or an atomic group
// that isn't in a possessive repeat.
function marksUnlimitedCopy({item, max, mode}) {
  return (
    max === null &&
    isGroup(item) &&
    !mustConsume(item) &&
    item.type !== "scriptRun" &&
    (item.type !== "atomicGroup" || mode === "possessive")
  );
}

// Returns the number of characters that PCRE2 finds every match to have at least, or 0 when it
// doesn't know. A port of find_minlength() in pcre2_study.c.
//
// PCRE2 counts more than it should at times. It ignores a branch that calls or references a group
// around it, except for the first one, so (aaa|b\1?) has 3 characters at least. Copied on
// purpose to match the server.
function minimumLength(ast) {
  const {groups, hasAccept, hasBranchReset, names, references} =
    collectGroups(ast);

  const numbersOf = ({name, number}) =>
    number === null ? [...names.get(name)] : [number];

  if (
    hasAccept ||
    !mustConsume(ast) ||
    references.flatMap(numbersOf).some((number) => number > MAX_BACKREFERENCE)
  ) {
    return 0;
  }

  const referenceLengths = new Map();
  let previousCall = null;
  let visitedGroupCount = 0;

  // The functions below return null when PCRE2 gives up, and "recursive" for a call or a
  // backreference to a group that it's in. The scope has the groups around the item, the called
  // ones that are open, and whether the item is in a later copy of a repeated group, which
  // isn't in the group that a call finds.

  const branchesLength = (branches, scope) => {
    if (++visitedGroupCount > MAX_VISITED_GROUPS) return null;

    const outerCall = previousCall;
    let length = null;
    previousCall = null;

    for (const branch of branches) {
      let branchLength = 0;
      let isRecursive = false;

      for (const item of listItems(branch)) {
        const result = itemLength(item, scope);
        if (result === null) return null;

        if (result === "recursive") {
          isRecursive = true;
        } else {
          branchLength = Math.min(branchLength + result, MAX_LENGTH);
        }

        if (branchLength === MAX_LENGTH) break;
      }

      if (length === null || (!isRecursive && branchLength < length)) {
        length = branchLength;
      }

      if (length === 0) break;
    }

    previousCall = outerCall;

    return length;
  };

  const itemLength = (node, scope) => {
    switch (node.type) {
      case "backreference":
        return referenceLength(node, scope);

      case "conditional":
        return node.no === null
          ? 0
          : branchesLength([node.yes, node.no], scope);

      case "group": {
        const {number} = node;

        const enclosing =
          !scope.isCopy && groups.get(number).node === node
            ? [...scope.enclosing, number]
            : scope.enclosing;

        return branchesLength(listBranches(node.content), {
          ...scope,
          enclosing,
        });
      }

      case "lookaround":
        return 0;

      case "quantifier":
        return repeatLength(node, scope);

      case "singleByte":
        return null;

      case "subroutine":
        return callLength(node, scope);
    }

    if (node.content === undefined) return mustConsume(node) ? 1 : 0;

    // PCRE2 looks at a call that is alone in a group as if there were no group
    const call = onlyCall(node);

    return call === undefined
      ? branchesLength(listBranches(node.content), scope)
      : callLength(call, scope);
  };

  const repeatLength = (node, scope) => {
    const {item, max, min, mode} = node;
    if (max === 0) return 0;

    if (item.type === "backreference") {
      const length = referenceLength(item, scope);
      return typeof length === "number" ? length * min : length;
    }

    if (min === 0) return 0;

    // PCRE2 compiles the first of one or a limited number of repetitions as the item itself,
    // so it gives up at \C{1,2} but not at \C+ or \C{2}
    if (item.type === "singleByte")
      return min === 1 && max !== null ? null : min;

    if (!isGroup(item)) return mustConsume(item) ? min : 0;

    // PCRE2 copies a repeated call without a group around the copies, except for the last one of
    // (?1)+ and for the atomic group of a possessive repeat with a limit
    if (item.type === "subroutine") {
      if (min === 1 && max === null) return 0;

      const measure = () => callLength(item, scope);

      const length =
        mode === "possessive" && max !== null
          ? atomicLength(measure)
          : measure();

      return typeof length === "number" ? length * min : length;
    }

    const isLastMarked = marksUnlimitedCopy(node);
    if (isLastMarked && min === 1) return 0;

    // PCRE2 keeps the length of a capturing group for the copies after it
    if (item.type === "group" && !hasBranchReset) {
      const length = itemLength(item, scope);
      return length === null ? null : length * min;
    }

    const measure = () =>
      copiesLength(item, isLastMarked ? min - 1 : min, scope);

    // The group of a possessive repeat is an atomic one, or one that PCRE2 looks at as a group
    // also with only a call in it
    return mode === "possessive" ? atomicLength(measure) : measure();
  };

  // PCRE2 looks at an atomic group on its own: it doesn't remember the last call from outside, and
  // a call to a group around it stays inside
  const atomicLength = (measure) => {
    const outerCall = previousCall;
    previousCall = null;

    const length = measure();
    previousCall = outerCall;

    return length === "recursive" ? 0 : length;
  };

  const copiesLength = (item, count, scope) => {
    let length = 0;

    for (let i = 0; i < count; i++) {
      const result = itemLength(item, {
        ...scope,
        isCopy: scope.isCopy || i > 0,
      });

      if (typeof result !== "number") return result;

      length += result;
    }

    return length;
  };

  const callLength = ({name, number}, scope) => {
    const [target] = numbersOf({name, number});
    if (previousCall?.number === target) return previousCall.length;

    const length = calledGroupLength(target, scope);
    if (length !== "recursive") previousCall = {length, number: target};

    return length;
  };

  const calledGroupLength = (number, {chain, enclosing}) => {
    if (enclosing.includes(number) || chain.includes(number)) {
      return "recursive";
    }

    const {ancestors, isMarked, node} = groups.get(number);

    return isMarked
      ? 0
      : branchesLength(listBranches(node.content), {
          chain: [...chain, number],
          enclosing: [...ancestors, number],
          isCopy: false,
        });
  };

  // PCRE2 keeps the length of each referenced group, and 0 for one that the first reference is
  // in, so only the branch with that reference is ignored
  const referenceLength = (node, scope) => {
    const numbers = numbersOf(node);
    if (hasBranchReset && numbers.length > 1) return 0;

    let isRecursive = false;
    let minLength = Infinity;

    for (const number of numbers) {
      if (!referenceLengths.has(number)) {
        const length =
          hasBranchReset && groups.get(number).isDuplicate
            ? 0
            : calledGroupLength(number, scope);

        if (length === null) return null;

        isRecursive = length === "recursive";
        referenceLengths.set(number, isRecursive ? 0 : length);

        // PCRE2 forgets the lengths of the groups after the one that it keeps a length for
        for (const other of referenceLengths.keys()) {
          if (other > number) referenceLengths.delete(other);
        }
      }

      minLength = Math.min(minLength, referenceLengths.get(number));
      if (minLength === 0) break;
    }

    return isRecursive ? "recursive" : minLength;
  };

  return (
    branchesLength(listBranches(ast), {
      chain: [],
      enclosing: [0],
      isCopy: false,
    }) ?? 0
  );
}

// Returns the call that a group consists of, or undefined for any other group. Option settings
// and characters repeated 0 times compile to nothing, and (?1){1} to the call itself.
function onlyCall({content, type}) {
  if (["atomicGroup", "scriptRun"].includes(type)) return undefined;

  const [first, ...rest] = listItems(content).filter(
    ({item, max, type}) =>
      type !== "optionSetting" &&
      !(type === "quantifier" && max === 0 && !isGroup(item)),
  );

  if (rest.length > 0 || first === undefined) return undefined;

  const isRepeatedOnce =
    first.type === "quantifier" &&
    first.min === 1 &&
    first.max === 1 &&
    first.mode !== "possessive";

  const item = isRepeatedOnce ? first.item : first;

  return item.type === "subroutine" ? item : undefined;
}
