/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

// Returns the given tree, with a start option in front when a group in a lookbehind can
// capture other text in JS than in PCRE2, so that the engine runs the pattern on the
// interpreter.
//
// Both take the top-level branches in order. PCRE2 then matches a branch forward, from
// the farthest start its length allows to the nearest, so it picks the longest match. JS
// matches it backward and picks the first match it finds. For example, (?<=(a|ba))c on
// "bac" captures "ba" in PCRE2 and "a" in JS. The captures of a negated lookbehind can
// be seen only when it's the condition of a conditional group, which always runs on the
// interpreter.
//
// It's worked out here so that the engine, which more pages download, only reads it. No
// verb has the option's name.
//
// WARNING: must give the same tree as Hologram.Regex.LookbehindCaptures.put/2.
export function putLookbehindCaptures(ast, opts) {
  // An inline option counts for the whole pattern. The ungreedy option swaps the meaning
  // of greedy and lazy
  const context = {
    isGreedy: opts.ungreedy !== true && !setsOption(ast, "U"),
    isMultiline: opts.multiline === true || setsOption(ast, "m"),
  };

  const isUnsafe = hasNode(
    ast,
    (node) =>
      node.type === "lookaround" &&
      node.direction === "behind" &&
      !node.negated &&
      listBranches(node.content).some(
        (branch) => !capturesSameText(branch, context),
      ),
  );

  if (!isUnsafe) return ast;

  return {
    type: "concatenation",
    items: [
      {type: "startOption", name: "unsafeLookbehindCapture", value: null},
      ...listItems(ast),
    ],
  };
}

// Returns true when two branches can't both match text that ends at the same position,
// going by the literals at their ends. Only ASCII characters are told apart, since others
// can match each other caselessly.
function areExclusiveBranches(branch1, branch2) {
  const items1 = listItems(branch1);
  const items2 = listItems(branch2);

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

// Returns true when JS can try two branches of an alternation in the other order. V8 sorts
// literal branches by their first character when there are more than two branches, as if
// only one of them could match. That's wrong in a lookbehind, where (?<=(x|ba|a))c on
// "bac" captures "a" instead of "ba".
function canSwapBranches(alternation, branch1, branch2) {
  return (
    alternation.branches.length > 2 &&
    [branch1, branch2].every((branch) =>
      listItems(branch).every((item) => item.type === "literal"),
    )
  );
}

// Returns true when the groups in a top-level branch of a lookbehind capture the same text
// in JS as in PCRE2.
function capturesSameText(branch, context) {
  const measures = listItems(branch).map((item) => measure(item, context));
  const captureIndex = measures.findIndex(({captures}) => captures);

  if (captureIndex === -1) return true;

  // JS reads the translation of an atomic group or a possessive quantifier in the wrong
  // direction here. In a lookahead it reads them right, but those are rare enough to not
  // tell apart
  // TODO: remove when they work in a native lookbehind
  if (
    hasNode(
      branch,
      (node) => node.type === "atomicGroup" || node.mode === "possessive",
    )
  ) {
    return false;
  }

  // With a fixed length from the first group on, what comes before it can't move the
  // groups
  const tail = joinMeasures(measures.slice(captureIndex));

  return (
    (tail.min === tail.max && tail.ordered) || joinMeasures(measures).ordered
  );
}

// Returns true when a node of the tree passes the test.
function hasNode(value, test) {
  if (value === null || typeof value !== "object") return false;

  return (
    test(value) || Object.values(value).some((child) => hasNode(child, test))
  );
}

// Measures nodes matched one after another, see measure(). Two of varying length can share
// the text between them in more than one way.
function joinMeasures(measures) {
  return {
    captures: measures.some(({captures}) => captures),
    max: measures.reduce((sum, {max}) => sum + max, 0),
    min: measures.reduce((sum, {min}) => sum + min, 0),
    ordered:
      measures.every(({ordered}) => ordered) &&
      measures.filter(({max, min}) => min !== max).length < 2,
  };
}

function listBranches(node) {
  return node.type === "alternation" ? node.branches : [node];
}

function listItems(node) {
  return node.type === "concatenation" ? node.items : [node];
}

// Measures a node in a lookbehind:
// - captures: whether it has a group whose capture is kept
// - min, max: how many characters it can match
// - ordered: whether JS, matching backward, tries its longer matches before its shorter
//   ones, and picks the same captures as PCRE2 among the matches of the same length. False
//   also when that can't be told.
//
// A node that always runs on the interpreter gets the measure of one character, which
// doesn't matter.
function measure(node, context) {
  switch (node.type) {
    case "alternation":
      return measureAlternation(node, context);

    case "anchor":
    case "optionSetting":
      return {captures: false, max: 0, min: 0, ordered: true};

    // Its length is the same for all the ways to match the lookbehind, but not known here
    case "backreference":
      return {captures: false, max: Infinity, min: 0, ordered: true};

    case "concatenation":
      return joinMeasures(node.items.map((item) => measure(item, context)));

    case "group":
      return {...measure(node.content, context), captures: true};

    // Matched the same way in both, from the position it's at. A lookbehind in a
    // lookbehind is checked on its own
    case "lookaround":
      return {
        captures: !node.negated && measure(node.content, context).captures,
        max: 0,
        min: 0,
        ordered: true,
      };

    case "newlineSequence":
      return {captures: false, max: 2, min: 1, ordered: true};

    case "atomicGroup":
    case "nonCapturingGroup":
    case "optionGroup":
      return measure(node.content, context);

    case "quantifier":
      return measureQuantifier(node, context);

    default:
      return {captures: false, max: 1, min: 1, ordered: true};
  }
}

function measureAlternation(alternation, context) {
  const {branches} = alternation;
  const measures = branches.map((branch) => measure(branch, context));
  const captures = measures.some((item) => item.captures);
  const max = Math.max(...measures.map((item) => item.max));
  const min = Math.min(...measures.map((item) => item.min));

  // Whether an earlier branch is tried first in both, or can't match where the later one
  // does
  const isOrderedPair = (earlierIndex, index) => {
    const [earlier, later] = [branches[earlierIndex], branches[index]];
    const earlierMeasure = measures[earlierIndex];
    const laterMeasure = measures[index];

    return (
      areExclusiveBranches(earlier, later) ||
      (laterMeasure.min > 0 &&
        earlierMeasure.max === 0 &&
        startsAtSubjectStart(earlier, context)) ||
      (earlierMeasure.min >= laterMeasure.max &&
        !canSwapBranches(alternation, earlier, later))
    );
  };

  const ordered =
    (!captures && min === max) ||
    measures.every(
      (item, index) =>
        item.ordered &&
        branches
          .slice(0, index)
          .every((_branch, earlierIndex) => isOrderedPair(earlierIndex, index)),
    );

  return {captures, max, min, ordered};
}

function measureQuantifier(node, context) {
  const item = measure(node.item, context);

  // The length of an unlimited repeat doesn't matter. It can only be of or in a lookahead,
  // or after a verb, which always runs on the interpreter.
  // Infinity repeated 0 times is NaN, which differs from any min just like Infinity
  const max = item.max * (node.max ?? 0);
  const min = item.min * node.min;

  // PCRE2 keeps the captures of the rightmost round and JS those of the leftmost one. JS
  // also drops an optional round that matches nothing
  const isItemOrdered =
    node.max === 1
      ? item.ordered && (node.min === 1 || !item.captures || item.min > 0)
      : !item.captures && item.min === item.max;

  const isLongestFirst =
    node.min === node.max || (context.isGreedy && node.mode === "greedy");

  return {
    captures: item.captures,
    max,
    min,
    ordered:
      (!item.captures && min === max) || (isItemOrdered && isLongestFirst),
  };
}

// Returns true when an inline option setting turns the option with the given letter on.
function setsOption(ast, letter) {
  return hasNode(
    ast,
    (node) =>
      (node.type === "optionSetting" || node.type === "optionGroup") &&
      node.set.includes(letter),
  );
}

// Returns true when a branch can only match from the start of the subject. There, a branch
// that takes a character can't match in a lookbehind too.
function startsAtSubjectStart(branch, context) {
  const [item] = listItems(branch);

  return (
    item?.kind === "subjectStart" ||
    (item?.kind === "lineStart" && !context.isMultiline)
  );
}
