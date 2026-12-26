/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {startOptions} from "./regex_options.mjs";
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

// Resolves a reference by group number or name to its group numbers.
// A name maps to multiple numbers with dupnames, and an unknown name maps
// to no numbers.
export function resolveGroupNumbers(reference, names) {
  return reference.number !== null
    ? [reference.number]
    : (names.get(reference.name) ?? []);
}

// Walks the AST pre-order, calling visit on every node and recursing into
// all child nodes.
export function walkAst(node, visit) {
  visit(node);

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

    // A backreference that can be reached with its group unset, in PCRE2 or
    // in a lookbehind that JS reads backward, matches differently in JS
    // (empty match) than in PCRE2 (failure)
    if ($.#hasUnsafeBackreference(ast, groupMap)) return "interpreted";

    // JS can pick another way to match a lookbehind than PCRE2, and then its
    // groups capture other text
    if ($.#hasUnsafeLookbehindCapture(ast, opts)) return "interpreted";

    return "native";
  }

  // Returns true when two branches can't both match text that ends at the same
  // position, going by the literals at their ends. Only ASCII characters are
  // told apart, since others can match each other caselessly.
  static #areExclusiveBranches(branch1, branch2) {
    const items1 = $.#listItems(branch1);
    const items2 = $.#listItems(branch2);

    for (let index = 1; ; index++) {
      const item1 = items1.at(-index);
      const item2 = items2.at(-index);

      if (item1?.type !== "literal" || item2?.type !== "literal") return false;

      if (
        item1.codePoint < 128 &&
        item2.codePoint < 128 &&
        String.fromCharCode(item1.codePoint).toLowerCase() !==
          String.fromCharCode(item2.codePoint).toLowerCase()
      ) {
        return true;
      }
    }
  }

  // Returns true when JS can try two branches of an alternation in the other
  // order. V8 sorts literal branches by their first character when there are
  // more than two branches, as if only one of them could match. That's wrong in
  // a lookbehind, where (?<=(x|ba|a))c on "bac" captures "a" instead of "ba".
  static #canSwapBranches(alternation, branch1, branch2) {
    return (
      alternation.branches.length > 2 &&
      [branch1, branch2].every((branch) =>
        $.#listItems(branch).every((item) => item.type === "literal"),
      )
    );
  }

  // Returns true when the groups in a top-level branch of a lookbehind capture
  // the same text in JS as in PCRE2.
  static #capturesSameText(branch, context) {
    const items = $.#listItems(branch);
    const measures = items.map((item) => $.#measure(item, context));
    const captureIndex = measures.findIndex((measure) => measure.captures);

    if (captureIndex === -1) return true;

    // JS reads the translation of an atomic group or a possessive quantifier
    // in the wrong direction here. In a lookahead it reads them right, but
    // those are rare enough to not tell apart
    // TODO: remove when they work in a native lookbehind
    if (
      $.#hasNode(
        branch,
        (node) => node.type === "atomicGroup" || node.mode === "possessive",
      )
    ) {
      return false;
    }

    // With a fixed length from the first group on, what comes before it can't
    // move the groups
    const tail = $.#joinMeasures(measures.slice(captureIndex));

    return (
      (tail.min === tail.max && tail.ordered) ||
      $.#joinMeasures(measures).ordered
    );
  }

  // Returns the set of group numbers that have definitely participated after
  // the node matches, flagging backreferences that can be reached with their
  // group unset. JS matches the items of a lookbehind from right to left and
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
      case "optionGroup":
      case "scriptRun":
        return $.#collectDefiniteGroups(
          node.content,
          definite,
          groupMap,
          state,
        );

      case "backreference": {
        const numbers = resolveGroupNumbers(node, groupMap.names);

        if (!numbers.every((n) => definite.has(n))) state.unsafe = true;

        return definite;
      }

      case "concatenation": {
        if (state.backward) {
          const after = new Set(definite);

          for (const item of node.items) {
            const inner = $.#collectDefiniteGroups(
              item,
              new Set(definite),
              groupMap,
              state,
            );

            for (const number of inner) after.add(number);
          }

          return after;
        }

        let current = definite;

        for (const item of node.items) {
          current = $.#collectDefiniteGroups(item, current, groupMap, state);
        }

        return current;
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

  // Returns true when any part of the pattern can match caselessly: via the
  // caseless compile option or an inline option setting turning i on.
  static #hasCaselessScope(ast, opts) {
    return opts.caseless === true || $.#setsOption(ast, "i");
  }

  // Returns true when a node of the tree passes the test.
  static #hasNode(ast, test) {
    let found = false;

    walkAst(ast, (node) => {
      found ||= test(node);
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

  static #hasUnsafeBackreference(ast, groupMap) {
    const state = {backward: false, unsafe: false};

    $.#collectDefiniteGroups(ast, new Set(), groupMap, state);

    return state.unsafe;
  }

  // Returns true when a group in a lookbehind can capture other text in JS than
  // in PCRE2. Both take the top-level branches in order. PCRE2 then matches
  // a branch forward, from the farthest start its length allows to the nearest,
  // so it picks the longest match. JS matches it backward and picks the first
  // match it finds. For example, (?<=(a|ba))c on "bac" captures "ba" in PCRE2
  // and "a" in JS. The captures of a negated lookbehind can't be seen.
  static #hasUnsafeLookbehindCapture(ast, opts) {
    // An inline option counts for the whole pattern. The ungreedy option swaps
    // the meaning of greedy and lazy
    const context = {
      isGreedy: opts.ungreedy !== true && !$.#setsOption(ast, "U"),
      isMultiline: opts.multiline === true || $.#setsOption(ast, "m"),
    };

    return $.#hasNode(
      ast,
      (node) =>
        node.type === "lookaround" &&
        node.direction === "behind" &&
        !node.negated &&
        $.#listBranches(node.content).some(
          (branch) => !$.#capturesSameText(branch, context),
        ),
    );
  }

  static #hasUtfStartOption(ast) {
    for (const item of startOptions(ast)) {
      if (item.name === "UTF" || item.name === "UTF8") return true;
    }

    return false;
  }

  // Measures nodes matched one after another, see #measure(). Two of varying
  // length can share the text between them in more than one way.
  static #joinMeasures(measures) {
    return {
      captures: measures.some(({captures}) => captures),
      max: measures.reduce((sum, {max}) => sum + max, 0),
      min: measures.reduce((sum, {min}) => sum + min, 0),
      ordered:
        measures.every(({ordered}) => ordered) &&
        measures.filter(({max, min}) => min !== max).length < 2,
    };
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

  static #listBranches(node) {
    return node.type === "alternation" ? node.branches : [node];
  }

  static #listItems(node) {
    return node.type === "concatenation" ? node.items : [node];
  }

  // Measures a node in a lookbehind:
  // - captures: whether it has a group whose capture is kept
  // - min, max: how many characters it can match
  // - ordered: whether JS, matching backward, tries its longer matches before
  //   its shorter ones, and picks the same captures as PCRE2 among the matches
  //   of the same length. False also when that can't be told.
  static #measure(node, context) {
    switch (node.type) {
      case "alternation": {
        const {branches} = node;
        const measures = branches.map((item) => $.#measure(item, context));
        const captures = measures.some((measure) => measure.captures);
        const max = Math.max(...measures.map((measure) => measure.max));
        const min = Math.min(...measures.map((measure) => measure.min));

        return {
          captures,
          max,
          min,
          ordered:
            (!captures && min === max) ||
            measures.every(
              (measure, index) =>
                measure.ordered &&
                branches
                  .slice(0, index)
                  .every(
                    (earlier, earlierIndex) =>
                      $.#areExclusiveBranches(earlier, branches[index]) ||
                      (measure.min > 0 &&
                        measures[earlierIndex].max === 0 &&
                        $.#startsAtSubjectStart(earlier, context)) ||
                      (measures[earlierIndex].min >= measure.max &&
                        !$.#canSwapBranches(node, earlier, branches[index])),
                  ),
            ),
        };
      }

      case "anchor":
      case "optionSetting":
        return {captures: false, max: 0, min: 0, ordered: true};

      // Its length is the same for all the ways to match the lookbehind, but
      // not known here
      case "backreference":
        return {captures: false, max: Infinity, min: 0, ordered: true};

      case "concatenation":
        return $.#joinMeasures(
          node.items.map((item) => $.#measure(item, context)),
        );

      case "group":
        return {...$.#measure(node.content, context), captures: true};

      // Matched the same way in both, from the position it's at. A lookbehind
      // in a lookbehind is checked on its own
      case "lookaround":
        return {
          captures: !node.negated && $.#measure(node.content, context).captures,
          max: 0,
          min: 0,
          ordered: true,
        };

      case "newlineSequence":
        return {captures: false, max: 2, min: 1, ordered: true};

      case "atomicGroup":
      case "nonCapturingGroup":
      case "optionGroup":
        return $.#measure(node.content, context);

      case "quantifier": {
        const item = $.#measure(node.item, context);
        const max = item.max * node.max;
        const min = item.min * node.min;

        // PCRE2 keeps the captures of the rightmost round and JS those of the
        // leftmost one. JS also drops an optional round that matches nothing
        const ordered =
          node.max === 1
            ? item.ordered && (node.min === 1 || !item.captures || item.min > 0)
            : !item.captures && item.min === item.max;

        return {
          captures: item.captures,
          max,
          min,
          ordered:
            (!item.captures && min === max) ||
            (ordered &&
              (node.min === node.max ||
                (context.isGreedy && node.mode === "greedy"))),
        };
      }

      default:
        return {captures: false, max: 1, min: 1, ordered: true};
    }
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

      case "atomicGroup":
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
        // A possessive quantifier translates to a lookahead and a backreference
        // to what it matched, and JS reads a lookbehind backward, so there it
        // would check the backreference first
        return (
          (backward && node.mode === "possessive") ||
          $.#requiresInterpreter(node.item, unicode, backward)
        );

      case "startOption":
        // Match limits require step counting, which only the interpreter
        // does, and ucp semantics aren't implemented in the translator yet
        return node.name.startsWith("LIMIT_") || node.name === "UCP";

      case "unicodeProperty":
        return !unicode;

      default:
        return false;
    }
  }

  // Returns true when an inline option setting turns the option with the given
  // letter on.
  static #setsOption(ast, letter) {
    return $.#hasNode(
      ast,
      (node) =>
        (node.type === "optionSetting" || node.type === "optionGroup") &&
        node.set.includes(letter),
    );
  }

  // Returns true when a branch can only match from the start of the subject.
  // There, a branch that takes a character can't match in a lookbehind too.
  static #startsAtSubjectStart(branch, context) {
    const [item] = $.#listItems(branch);

    return (
      item?.kind === "subjectStart" ||
      (item?.kind === "lineStart" && !context.isMultiline)
    );
  }
}

const $ = RegexAnalyzer;
