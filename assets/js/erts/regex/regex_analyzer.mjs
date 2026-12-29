/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {applyOptionSetting, startOptions} from "./regex_options.mjs";
import {isCompoundUnicodeProperty} from "./regex_unicode_properties.mjs";

// POSIX classes whose ASCII set contains a simple-fold target of U+017F or
// U+212A (s or k), so JS /iu canonicalization would fold those chars into
// the emitted ranges while PCRE2 keeps the class a fold-free type check.
const FOLD_SENSITIVE_POSIX_NAMES = new Set([
  "alnum",
  "alpha",
  "ascii",
  "graph",
  "lower",
  "print",
  "upper",
  "word",
]);

// Returns true when the whole pattern is matched caselessly, false when none of
// it is, and null when that changes inside the pattern. The option settings that
// open the pattern count for all of it, but not when they open a top-level
// branch, like in (?i)a|b, which only the interpreter matches.
export function patternCaseless(ast, opts) {
  const items = ast.type === "concatenation" ? ast.items : [ast];

  let caseless = opts.caseless === true;
  let isLeading = true;
  let isMixed = false;

  for (const item of items) {
    if (isLeading && item.type === "optionSetting") {
      caseless = applyOptionSetting({caseless}, item).caseless;
      continue;
    }

    if (item.type !== "startOption") isLeading = false;

    walkAst(item, (node) => {
      if (
        (node.type === "optionSetting" || node.type === "optionGroup") &&
        applyOptionSetting({caseless}, node).caseless !== caseless
      ) {
        isMixed = true;
      }
    });
  }

  return isMixed ? null : caseless;
}

// Resolves a reference by group number or name to its group numbers.
// A name maps to multiple numbers with dupnames, and an unknown name maps
// to no numbers.
export function resolveGroupNumbers(reference, names) {
  return reference.number !== null
    ? [reference.number]
    : (names.get(reference.name) ?? []);
}

// Walks the AST pre-order, calling visit on every node and recursing into
// all child nodes, except those of a node that visit returns false for.
export function walkAst(node, visit) {
  if (visit(node) === false) return;

  switch (node.type) {
    case "alternation":
      for (const branch of node.branches) walkAst(branch, visit);
      break;

    case "atomicGroup":
    case "branchResetGroup":
    case "group":
    case "lookaround":
    case "nonCapturingGroup":
    case "optionGroup":
    case "scriptRun":
      walkAst(node.content, visit);
      break;

    case "concatenation":
      for (const item of node.items) walkAst(item, visit);
      break;

    case "conditional":
      if (node.condition.kind === "assertion") {
        walkAst(node.condition.assertion, visit);
      }

      walkAst(node.yes, visit);

      if (node.no !== null) walkAst(node.no, visit);
      break;

    case "quantifier":
      walkAst(node.item, visit);
      break;

    default:
      break;
  }
}

export default class RegexAnalyzer {
  // Builds the capture group map for a parsed pattern: the total group count
  // and the mapping from group names to sorted, unique group numbers.
  // A name can map to multiple numbers with the dupnames option, and multiple
  // names can share a number in branch reset groups.
  static buildGroupMap(ast) {
    const groupMap = {count: 0, names: new Map()};

    $.#collectGroups(ast, groupMap);

    for (const [name, numbers] of groupMap.names) {
      groupMap.names.set(
        name,
        [...new Set(numbers)].sort((number1, number2) => number1 - number2),
      );
    }

    return groupMap;
  }

  // Decides which engine matches a parsed pattern: "native" when every
  // construct translates to a JS RegExp with identical semantics (directly or
  // via rewriting), "interpreted" otherwise.
  static route(ast, groupMap, opts = {}) {
    // TODO: remove when ucp semantics (\d, \w, \b as Unicode sets) are
    // implemented in the translator
    if (opts.ucp === true) return "interpreted";

    // JS RegExp can't express one name mapping to multiple group numbers
    for (const numbers of groupMap.names.values()) {
      if (numbers.length > 1) return "interpreted";
    }

    const unicode = opts.unicode === true || $.#hasUtfStartOption(ast);

    // JS /iu canonicalization folds U+017F and U+212A into the ASCII word
    // set, while PCRE2 keeps \w, \b and POSIX classes as fold-free type
    // checks under caseless matching
    if (
      unicode &&
      $.#hasCaselessScope(ast, opts) &&
      $.#hasFoldSensitiveWordSet(ast)
    ) {
      return "interpreted";
    }

    // JS /iu folds property escapes by case, while PCRE2 never folds them and
    // widens only Lu, Ll and Lt to all cased letters
    if (
      unicode &&
      $.#hasCaselessScope(ast, opts) &&
      $.#hasUnicodeProperty(ast)
    ) {
      return "interpreted";
    }

    if ($.#requiresInterpreter(ast, unicode)) return "interpreted";

    if ($.#hasUnsafeRepeat(ast, groupMap, opts)) return "interpreted";

    // A backreference that can be reached with its group unset, in PCRE2 or
    // in a lookbehind that JS reads backward, matches differently in JS
    // (empty match) than in PCRE2 (failure). A caseless one needs the i flag,
    // which a pattern that changes the case mode inside can't have
    if ($.#hasUnsafeBackreference(ast, groupMap, opts)) return "interpreted";

    return "native";
  }

  // Returns the set of group numbers that have definitely participated after
  // the node matches, flagging backreferences that can be reached with their
  // group unset and, in a pattern that changes the case mode inside, caseless
  // ones. JS matches the items of a lookbehind from right to left and
  // PCRE2 from left to right, so there a group is definite for the items after
  // the whole concatenation, not for the other items in it. A lookahead inside
  // a lookbehind is matched from left to right in both.
  static #collectDefiniteGroups(node, definite, groupMap, state) {
    switch (node.type) {
      case "alternation": {
        const branchSets = node.branches.map((branch) =>
          $.#collectDefiniteGroups(branch, new Set(definite), groupMap, state),
        );

        // Only groups definite in every branch stay definite
        let result = branchSets[0];

        for (const branchSet of branchSets.slice(1)) {
          result = new Set([...result].filter((n) => branchSet.has(n)));
        }

        return result;
      }

      case "atomicGroup":
      case "nonCapturingGroup":
      case "scriptRun":
        return $.#collectDefiniteGroups(
          node.content,
          definite,
          groupMap,
          state,
        );

      case "backreference": {
        const numbers = resolveGroupNumbers(node, groupMap.names);

        if (
          (state.isMixed && state.caseless) ||
          !numbers.every((n) => definite.has(n))
        ) {
          state.unsafe = true;
        }

        return definite;
      }

      case "concatenation": {
        const outerCaseless = state.caseless;
        let after = definite;

        for (const item of node.items) {
          // Applies to the items after it. One that is alone in its group
          // applies to nothing.
          if (item.type === "optionSetting") {
            state.caseless = applyOptionSetting(state, item).caseless;
          } else if (state.backward) {
            const inner = $.#collectDefiniteGroups(
              item,
              new Set(definite),
              groupMap,
              state,
            );

            after = new Set([...after, ...inner]);
          } else {
            after = $.#collectDefiniteGroups(item, after, groupMap, state);
          }
        }

        state.caseless = outerCaseless;

        return after;
      }

      case "group": {
        const after = $.#collectDefiniteGroups(
          node.content,
          definite,
          groupMap,
          state,
        );

        after.add(node.number);

        return after;
      }

      case "lookaround": {
        const outerBackward = state.backward;
        state.backward = node.direction === "behind";

        const inner = $.#collectDefiniteGroups(
          node.content,
          new Set(definite),
          groupMap,
          state,
        );

        state.backward = outerBackward;

        return node.negated ? definite : inner;
      }

      case "optionGroup": {
        const outerCaseless = state.caseless;
        state.caseless = applyOptionSetting(state, node).caseless;

        const after = $.#collectDefiniteGroups(
          node.content,
          definite,
          groupMap,
          state,
        );

        state.caseless = outerCaseless;

        return after;
      }

      case "quantifier": {
        const inner = $.#collectDefiniteGroups(
          node.item,
          new Set(definite),
          groupMap,
          state,
        );

        return node.min >= 1 ? inner : definite;
      }

      default:
        return definite;
    }
  }

  static #collectGroups(node, groupMap) {
    walkAst(node, (visited) => {
      if (visited.type !== "group") return;

      if (visited.number > groupMap.count) groupMap.count = visited.number;

      if (visited.name !== null) {
        if (!groupMap.names.has(visited.name)) {
          groupMap.names.set(visited.name, []);
        }

        groupMap.names.get(visited.name).push(visited.number);
      }
    });
  }

  // Tells whether a node can match nothing, and when it tries that:
  // - "never": it always takes at least one character
  // - "only": it never takes any
  // - "last": only after all the longer matches
  // - "early": before a longer match, or when that can't be ruled out
  //
  // mayBeUngreedy tells that a greedy repeat can be a lazy one. The nodes that
  // always run on the interpreter count as "never", which doesn't matter.
  static #emptiness(node, mayBeUngreedy) {
    switch (node.type) {
      case "alternation": {
        const kinds = node.branches.map((branch) =>
          $.#emptiness(branch, mayBeUngreedy),
        );

        if (kinds.every((kind) => kind === "never")) return "never";
        if (kinds.every((kind) => kind === "only")) return "only";

        const firstEmpty = kinds.findIndex((kind) => kind !== "never");

        const isLast =
          !kinds.includes("early") &&
          kinds.slice(firstEmpty + 1).every((kind) => kind === "only");

        return isLast ? "last" : "early";
      }

      case "anchor":
      case "lookaround":
      case "optionSetting":
      case "startOption":
        return "only";

      // It has a single match, so it never tries another one after an empty one
      case "atomicGroup": {
        const kind = $.#emptiness(node.content, mayBeUngreedy);

        return kind === "early" ? "last" : kind;
      }

      // The group it refers to can hold an empty text
      case "backreference":
        return "last";

      case "concatenation": {
        const kinds = node.items.map((item) =>
          $.#emptiness(item, mayBeUngreedy),
        );

        return (
          ["never", "early", "last"].find((kind) => kinds.includes(kind)) ??
          "only"
        );
      }

      case "group":
      case "nonCapturingGroup":
      case "optionGroup":
        return $.#emptiness(node.content, mayBeUngreedy);

      case "quantifier": {
        if (node.max === 0) return "only";

        const kind = $.#emptiness(node.item, mayBeUngreedy);

        if (kind === "only" || (kind === "never" && node.min > 0)) return kind;

        if (node.mode === "possessive") return "last";
        if (node.min === node.max) return kind;

        return kind === "early" || node.mode === "lazy" || mayBeUngreedy
          ? "early"
          : "last";
      }

      default:
        return "never";
    }
  }

  // Returns true when any part of the pattern can match caselessly: via the
  // caseless compile option or an inline option setting turning i on.
  static #hasCaselessScope(ast, opts) {
    if (opts.caseless === true) return true;

    let found = false;

    walkAst(ast, (node) => {
      if (
        (node.type === "optionSetting" || node.type === "optionGroup") &&
        node.set.includes("i")
      ) {
        found = true;
      }
    });

    return found;
  }

  // Returns true when the pattern contains a word-set construct that PCRE2
  // matches as a fold-free type check: \w, \W, \b, \B, or a class with a
  // \w member or a fold-sensitive POSIX class.
  static #hasFoldSensitiveWordSet(ast) {
    let found = false;

    walkAst(ast, (node) => {
      if (node.type === "anchor") {
        if (node.kind === "wordBoundary" || node.kind === "nonWordBoundary") {
          found = true;
        }
      } else if (node.type === "shorthand") {
        if (node.letter === "w") found = true;
      } else if (node.type === "class") {
        for (const item of node.items) {
          if (item.type === "shorthand" && item.letter === "w") {
            found = true;
          } else if (
            item.type === "posixClass" &&
            FOLD_SENSITIVE_POSIX_NAMES.has(item.name)
          ) {
            found = true;
          }
        }
      }
    });

    return found;
  }

  // Returns true when the pattern contains a property escape, standalone or
  // as a class member.
  static #hasUnicodeProperty(ast) {
    let found = false;

    walkAst(ast, (node) => {
      if (node.type === "unicodeProperty") {
        found = true;
      } else if (node.type === "class") {
        if (node.items.some((item) => item.type === "unicodeProperty")) {
          found = true;
        }
      }
    });

    return found;
  }

  static #hasUnsafeBackreference(ast, groupMap, opts) {
    const state = {
      backward: false,
      caseless: opts.caseless === true,
      isMixed: patternCaseless(ast, opts) === null,
      unsafe: false,
    };

    $.#collectDefiniteGroups(ast, new Set(), groupMap, state);

    return state.unsafe;
  }

  // Returns true when the pattern has a repeat that JS matches differently than
  // PCRE2, see #isUnsafeRepeat().
  static #hasUnsafeRepeat(ast, groupMap, opts) {
    let mayBeUngreedy = opts.ungreedy === true;

    walkAst(ast, (node) => {
      if (
        (node.type === "optionSetting" || node.type === "optionGroup") &&
        node.set.includes("U")
      ) {
        mayBeUngreedy = true;
      }
    });

    let found = false;

    walkAst(ast, (node) => {
      if (
        !found &&
        node.type === "quantifier" &&
        $.#isUnsafeRepeat(node, groupMap, mayBeUngreedy)
      ) {
        found = true;
      }
    });

    return found;
  }

  static #hasUtfStartOption(ast) {
    for (const item of startOptions(ast)) {
      if (item.name === "UTF" || item.name === "UTF8") return true;
    }

    return false;
  }

  // Returns true when JS matches a repeat differently than PCRE2:
  // - it refuses a quantifier on a lookbehind, and with the u flag on any
  //   lookaround
  // - it drops an optional round that matched nothing, with its captures, and
  //   goes on to the item's longer matches. PCRE2 keeps the round.
  // - it clears the captures in the item at the start of each round. PCRE2 keeps
  //   the ones from earlier rounds.
  static #isUnsafeRepeat({item, max, min}, groupMap, mayBeUngreedy) {
    if (item.type === "lookaround") return true;

    if (max === 0) return false;

    const groupNumbers = $.#visibleGroupNumbers(item);

    if (min !== max) {
      const emptiness = $.#emptiness(item, mayBeUngreedy);

      if (
        emptiness === "early" ||
        (emptiness !== "never" && groupNumbers.size > 0)
      ) {
        return true;
      }
    }

    if (max === 1 || groupNumbers.size === 0) return false;

    // Only the groups matter here, not the backreferences
    const state = {backward: false, caseless: false, isMixed: false};

    const definite = $.#collectDefiniteGroups(item, new Set(), groupMap, state);

    return [...groupNumbers].some((number) => !definite.has(number));
  }

  // An option setting leaks out of an alternation branch unless a group
  // encloses it within the branch.
  static #leaksOptionSetting(node) {
    if (node.type === "optionSetting") return true;

    if (node.type === "concatenation") {
      return node.items.some((item) => $.#leaksOptionSetting(item));
    }

    return false;
  }

  static #requiresInterpreter(node, unicode, backward = false) {
    switch (node.type) {
      case "anchor":
        return node.kind === "matchStart";

      case "alternation":
        // Inline option settings leak into subsequent alternation branches
        // in PCRE2, which the tail-scoped native translation can't express
        return node.branches.some(
          (branch) =>
            $.#requiresInterpreter(branch, unicode, backward) ||
            $.#leaksOptionSetting(branch),
        );

      // It translates to a lookahead and a backreference to what it matched,
      // and JS reads a lookbehind backward, so there it would check the
      // backreference first
      case "atomicGroup":
        return (
          backward || $.#requiresInterpreter(node.content, unicode, backward)
        );

      case "group":
      case "nonCapturingGroup":
      case "optionGroup":
        return $.#requiresInterpreter(node.content, unicode, backward);

      case "branchResetGroup":
      case "conditional":
      case "graphemeCluster":
      case "matchStartReset":
      case "scriptRun":
      case "singleByte":
      case "subroutine":
      case "verb":
        return true;

      case "class":
        // Property escapes need the JS u flag, unavailable on the byte-mode
        // native path, and a negated compound property member is the
        // intersection of negated escapes, which a JS u-mode class can't
        // express
        return node.items.some(
          (item) =>
            item.type === "unicodeProperty" &&
            (!unicode ||
              (item.negated && isCompoundUnicodeProperty(item.name))),
        );

      case "concatenation":
        return node.items.some((item) =>
          $.#requiresInterpreter(item, unicode, backward),
        );

      case "lookaround":
        return (
          !node.atomic ||
          $.#requiresInterpreter(
            node.content,
            unicode,
            node.direction === "behind",
          )
        );

      case "quantifier":
        // A possessive quantifier translates like an atomic group
        return (
          (backward && node.mode === "possessive") ||
          $.#requiresInterpreter(node.item, unicode, backward)
        );

      case "startOption":
        // Match limits require step counting, which only the interpreter
        // does, and ucp semantics aren't implemented in the translator yet.
        // The parser adds the last one, see putLookbehindCaptures()
        return (
          node.name.startsWith("LIMIT_") ||
          node.name === "UCP" ||
          node.name === "unsafeLookbehindCapture"
        );

      case "unicodeProperty":
        return !unicode;

      default:
        return false;
    }
  }

  // Returns the numbers of the groups in a node whose captures can be seen
  // outside it. The ones in a negated lookaround can't.
  static #visibleGroupNumbers(node) {
    const numbers = new Set();

    walkAst(node, (visited) => {
      if (visited.type === "group") numbers.add(visited.number);

      return !(visited.type === "lookaround" && visited.negated);
    });

    return numbers;
  }
}

const $ = RegexAnalyzer;
