/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {describeItem, itemMatches} from "./regex_auto_possessifier.mjs";
import {isGroup, startFlags} from "./regex_crlf_starts.mjs";
import {ERTS} from "./regex_deps.mjs";

// The pattern is first converted to simpler nodes, see convert(). Each has the items that its
// matches can start with (ANY for a check like \b), whether a match can start with what follows
// the node (isEmpty), whether it can take no character (canTakeNothing), and whether it always
// matches at least that. An end like $ takes no character, but it isn't empty, since it settles
// what can follow.
//
// An item is ANY or an object with:
//
//   - chars: the characters of a literal, or undefined
//   - description: what the item matches, for itemMatches()
//   - isEnd: whether it's an end like $, which matches only before a newline or nothing
//   - isWide: whether it can match many characters past the samples
//   - samples: the set of the sample characters that it matches
//
// What can come next is a linked list of items, with {item, rest} for each and null at the end,
// so that the lists for the items of a long sequence share their ends. With arrays the time would
// be quadratic.

// An item that can match anything.
const ANY = {};

const END_TYPES = ["$", "Z", "m", "z"];

// The items that can take more than one character.
const LONG_ITEM_TYPES = ["graphemeCluster", "newlineSequence", "singleByte"];

// A length above this one is left out. A single unlimited repeat has about as many ways as the
// text has characters, so it would count as risky from about twice this length, far below the
// match limit.
const MAX_LENGTH = 500_000;

// The match limit is 10 million, but a pattern takes more than one step for each way to match.
// Each product stops here, so this value also stands for an unlimited number.
const MAX_WAYS = 1_000_000;

// When the branches of an alternation can start with more items than this in all, each branch
// counts as one that can start like an earlier one, since comparing them would take too long. An
// empty branch counts as one item. A length that comes out too short because of it only makes a
// match slower.
const MAX_BRANCH_STARTS = 2_000;

// The types of items that match no characters past the samples, or only a few.
const NARROW_TYPES = ["R", "d", "h", "s", "v", "w"];

const NEWLINES = [0x0a, 0x0b, 0x0c, 0x0d, 0x85, 0x2028, 0x2029];

// The characters that the dot doesn't match, by the newline option. With CR LF it checks for
// the pair.
const NEWLINES_BY_OPTION = {
  any: NEWLINES,
  anycrlf: [0x0a, 0x0d],
  cr: [0x0d],
  crlf: [],
  lf: [0x0a],
  nul: [0],
};

const NO_COST = {
  choices: 0,
  degree: 0,
  emptyWays: 1,
  hasWalk: false,
  peakDegree: 0,
  peakEmptyWays: 1,
  peakWays: 1,
  ways: 1,
};

// The sample characters by whether the pattern is a Unicode one, see sampleCodePoints().
const sampleCodePointLists = new Map();

// The samples that each type matches, by the type and whether the pattern is a Unicode one,
// since looking them up takes long.
const samplesOfTypes = new Map();

// Returns the given tree, with a start option in front that has the length of the shortest text
// on which a match from one start could take more steps than PCRE2's default match limit, when
// there's such a length.
//
// The browser's RegExp has no such limit, so on a text like that it can freeze the page. The
// engine then runs the pattern on the interpreter, which counts the steps.
//
// The length is an estimate from the pattern's choices, the places where the next character
// doesn't settle how to go on: how often to repeat a in a+a, or which branch to take in a|ab.
// When the rest of the pattern fails, each combination of them can be tried. In (a+)+b their
// number doubles with each character, in a*a*a*b it grows with the square of the length. A
// choice that nothing after it can fail doesn't count, since nobody comes back to it.
//
// A length that is too short only makes a match slower than it could be. One that is too long
// lets the browser's RegExp take more steps than the limit.
//
// It's worked out here so that the engine, which more pages download, only reads it. No verb
// has the option's name, which is the setting that the engine reads it into. The settings are
// the ones in effect, after the pattern's start options. The tree has to be the one after
// autoPossessify(), since a possessive repeat isn't a choice.
//
// WARNING: must give the same tree as Hologram.Regex.RiskyLength.put/3, so all the numbers are
// integers.
export function putRiskyLength(ast, opts, settings) {
  const pattern = convert(ast, opts, settings);

  const scope = {
    callChoices: 1,
    callEmptyWays: 1,
    hasOneStop: false,
    isAfterChoice: false,
    isTail: true,
    next: null,
  };

  let patternCost = cost(pattern, scope);
  const {choices, peakEmptyWays, peakWays} = patternCost;

  // A pattern with a call has the highest ways. The call can go through any of the choices and
  // the ways on an empty text again, and only now it's known how many there are.
  if (peakWays === MAX_WAYS) {
    patternCost = cost(pattern, {
      ...scope,
      callChoices: Math.max(1, choices),
      callEmptyWays: peakEmptyWays,
    });
  }

  if (!isRisky(patternCost, MAX_LENGTH)) return ast;

  return {
    type: "concatenation",
    items: [
      {
        type: "startOption",
        name: "riskyLength",
        value: shortestRiskyLength(patternCost),
      },
      ...ERTS.regex.listItems(ast),
    ],
  };
}

function alternation(branches) {
  return {
    alwaysMatches: branches.some((branch) => branch.alwaysMatches),
    branches,
    canTakeNothing: branches.some((branch) => branch.canTakeNothing),
    isEmpty: branches.some((branch) => branch.isEmpty),
    kind: "alternation",
    starts: branches.reduceRight(
      (rest, branch) => prepend(branch.starts, rest),
      null,
    ),
  };
}

// Returns true when the two branches have different characters at some position.
function areToldApart(characters1, characters2) {
  return characters1.some(
    (item, index) =>
      index < characters2.length && !shareCharacter(item, characters2[index]),
  );
}

function atomic(content) {
  const {alwaysMatches, canTakeNothing, isEmpty, starts} = content;

  return {
    alwaysMatches,
    canTakeNothing,
    content,
    isEmpty,
    kind: "atomic",
    starts,
  };
}

function character(item, isLong) {
  return {
    alwaysMatches: false,
    canTakeNothing: item.isEnd === true,
    isEmpty: false,
    isLong,
    item,
    kind: "character",
    starts: {item, rest: null},
  };
}

// Returns a check that takes no character. What comes next doesn't tell whether it fails, so it
// starts with ANY.
function check(alwaysMatches = false) {
  return {...sequence([]), alwaysMatches, starts: {item: ANY, rest: null}};
}

// The way count is null for an unlimited repeat.
function choiceCost(wayCount, emptyWayCount) {
  const emptyWays = Math.min(emptyWayCount, MAX_WAYS);
  const emptyCost = {...NO_COST, emptyWays, peakEmptyWays: emptyWays};

  if (wayCount === null) {
    return {
      ...emptyCost,
      choices: 1,
      degree: 1,
      peakDegree: 1,
      peakWays: emptyWays,
      ways: emptyWays,
    };
  }

  const ways = Math.min(wayCount, MAX_WAYS);

  return {...emptyCost, choices: wayCount - 1, peakWays: ways, ways};
}

// Returns the number of combinations C(length + degree, degree), or one that is too high to
// matter.
function combinations(length, degree) {
  const small = Math.min(length, degree);
  const large = Math.max(length, degree);

  let count = 1;

  for (let index = 1; index <= small && count < MAX_WAYS; index++) {
    count = Math.floor((count * (large + index)) / index);
  }

  return count;
}

function convert(ast, opts, settings) {
  // An option setting in a branch also applies to the branches after it
  let flags = {
    ...startFlags(opts, settings),
    dotall: opts.dotall === true,
    newlineType: settings.newlineType,
    ungreedy: opts.ungreedy === true,
  };

  // An option setting in a group applies only to the rest of the group
  const visitGroup = (content, groupFlags = flags) => {
    const outerFlags = flags;
    flags = groupFlags;

    const converted = visit(content);
    flags = outerFlags;

    return converted;
  };

  const visit = (node) => {
    switch (node.type) {
      case "alternation":
        return alternation(node.branches.map(visit));

      case "anchor": {
        const description = describeItem(node, flags);

        return description === null
          ? check()
          : character(describeForCost(description, flags), false);
      }

      case "atomicGroup":
        return atomic(visitGroup(node.content));

      // It can start with anything
      case "backreference":
      case "subroutine":
        return reference(node.type);

      case "concatenation":
        return sequence(node.items.map(visit));

      case "conditional": {
        const {condition, no, yes} = node;

        const convertedCondition =
          condition.kind === "assertion"
            ? visitGroup(condition.assertion)
            : check(true);

        const converted = visitGroup({
          type: "alternation",
          branches: [yes, no ?? {type: "concatenation", items: []}],
        });

        // When the branch that the condition picks fails, the other one isn't tried
        converted.alwaysMatches = converted.branches.every(
          (branch) => branch.alwaysMatches,
        );

        return sequence([convertedCondition, converted]);
      }

      case "lookaround": {
        const content = visitGroup(node.content);

        return {
          alwaysMatches: false,
          canTakeNothing: true,
          // A match can come back to the choices of one that isn't atomic
          content: node.atomic ? atomic(content) : sequence([content, check()]),
          isEmpty: true,
          kind: "lookaround",
          starts: {item: ANY, rest: null},
        };
      }

      // autoPossessify() doesn't look past it, so a repeat before it still tries each place to
      // stop
      case "matchStartReset":
        return check(true);

      case "optionGroup":
        return visitGroup(
          node.content,
          ERTS.regex.applyOptionSetting(flags, node),
        );

      case "optionSetting":
        flags = ERTS.regex.applyOptionSetting(flags, node);
        return sequence([]);

      case "quantifier":
        return node.max === 0
          ? sequence([])
          : repeat(node, visitGroup(node.item), flags);

      // The check of the scripts comes at the end
      case "scriptRun": {
        const content = visitGroup(node.content);

        return sequence([node.atomic ? atomic(content) : content, check()]);
      }

      case "startOption":
        return sequence([]);

      case "verb":
        return check();
    }

    if (isGroup(node)) return visitGroup(node.content);

    return character(
      describeForCost(describeItem(node, flags), flags),
      LONG_ITEM_TYPES.includes(node.type),
    );
  };

  return visit(ast);
}

// The number of ways to match n characters is estimated as ways * C(n + degree, degree), where
// ways counts as emptyWays * (choices + 1)^n at most: the ways that there are already on an
// empty text, like the two of a?|b?, and one choice for each character. When a round of a repeat
// takes characters and also has ways on an empty text, its choices count those too. A cost has
// the ways, the empty ones and the degree for what comes after the node, which can come back to
// all the choices in it, and as peakWays, peakEmptyWays and peakDegree their largest values
// anywhere in the node, since an atomic group drops its choices at its end. It also has the
// number of choices, and whether an unlimited repeat walks over the text again after a choice.
//
// The scope has what can follow the node (next), whether nothing after the node can fail
// (isTail), whether a choice comes before it (isAfterChoice), whether what follows leaves a
// repeat only one place to stop (hasOneStop), and the choices of a call (callChoices) and its
// ways on an empty text (callEmptyWays).
function cost(node, scope) {
  switch (node.kind) {
    case "alternation": {
      const clashCount = scope.isTail
        ? 0
        : countClashingBranches(node.branches, scope.next);

      const branchScope = {
        ...scope,
        isAfterChoice: scope.isAfterChoice || clashCount > 0,
      };

      const branchCost = node.branches
        .map((branch) => cost(branch, branchScope))
        .reduce(largestCost);

      if (clashCount === 0) return branchCost;

      const emptyCount = node.branches.filter(
        ({canTakeNothing}) => canTakeNothing,
      ).length;

      return costInRow(
        choiceCost(
          clashCount + 1,
          Math.max(1, Math.min(emptyCount, clashCount + 1)),
        ),
        branchCost,
      );
    }

    case "atomic":
      return dropChoices(
        cost(node.content, {...scope, isTail: true, next: null}),
      );

    case "lookaround":
      return cost(node.content, scope);

    case "repeat": {
      const {content, isPossessive, max, min} = node;

      const contentCost = repeatCost(
        cost(content, repeatedScope(node, scope)),
        node,
      );

      if (isChoice(node, scope)) {
        const optionCount = max === null ? null : max - min + 1;

        // On an empty text an unlimited repeat only has the choice to take an empty round
        return costInRow(
          contentCost,
          choiceCost(
            optionCount,
            content.canTakeNothing ? (optionCount ?? 2) : 1,
          ),
        );
      }

      const ownCost = {
        ...contentCost,
        hasWalk: contentCost.hasWalk || walksAgain(node, scope),
      };

      return isPossessive ? dropChoices(ownCost) : ownCost;
    }

    case "sequence":
      return sequenceCost(node.items, scope);

    // The call can go round any number of times
    case "subroutine":
      return {
        ...NO_COST,
        choices: scope.callChoices,
        emptyWays: scope.callEmptyWays,
        peakEmptyWays: scope.callEmptyWays,
        peakWays: MAX_WAYS,
        ways: MAX_WAYS,
      };

    default:
      return NO_COST;
  }
}

// Returns the cost of one node after another.
function costInRow(cost1, cost2) {
  return {
    choices: cost1.choices + cost2.choices,
    degree: cost1.degree + cost2.degree,
    emptyWays: multiply(cost1.emptyWays, cost2.emptyWays),
    hasWalk: cost1.hasWalk || cost2.hasWalk,
    peakDegree: Math.max(cost1.peakDegree, cost1.degree + cost2.peakDegree),
    peakEmptyWays: Math.max(
      cost1.peakEmptyWays,
      multiply(cost1.emptyWays, cost2.peakEmptyWays),
    ),
    peakWays: Math.max(cost1.peakWays, multiply(cost1.ways, cost2.peakWays)),
    ways: multiply(cost1.ways, cost2.ways),
  };
}

// Returns the number of branches that can start like an earlier one. Two that can match nothing
// always do, since both go on from the same place, whatever comes next.
function countClashingBranches(branches, next) {
  const startCount = branches.reduce(
    (sum, {starts}) => sum + Math.max(1, countItems(starts)),
    0,
  );

  if (startCount > MAX_BRANCH_STARTS) return branches.length - 1;

  const earlier = [];
  let count = 0;

  for (const branch of branches) {
    const {canTakeNothing} = branch;
    const starts = startsBefore(branch, next);
    const {characters} = leadingCharacters(branch);

    const clashes = earlier.some(
      (other) =>
        (canTakeNothing && other.canTakeNothing) ||
        (shareStart(starts, other.starts) &&
          !areToldApart(characters, other.characters)),
    );

    if (clashes) count++;

    earlier.push({canTakeNothing, characters, starts});
  }

  return count;
}

function countItems(items) {
  let count = 0;
  for (let cell = items; cell !== null; cell = cell.rest) count++;

  return count;
}

// Returns an item from the description that describeItem() gives.
function describeForCost(description, {newlineType, unicode}) {
  if (description === null) return ANY;

  const {chars, isNarrow, negated, type} = description;

  if (END_TYPES.includes(type)) {
    return {
      isEnd: true,
      isWide: false,
      samples: new Set(
        type === "z" ? [] : [...NEWLINES, ...NEWLINES_BY_OPTION[newlineType]],
      ),
    };
  }

  if (type === ".") {
    const newlines = NEWLINES_BY_OPTION[newlineType];

    return describeForCost(
      {matches: (codePoint) => !newlines.includes(codePoint)},
      {newlineType, unicode},
    );
  }

  const isLiteral = chars !== undefined && !negated;

  return {
    chars: isLiteral ? chars : undefined,
    description,
    isEnd: false,
    isWide:
      unicode &&
      !isLiteral &&
      isNarrow !== true &&
      !NARROW_TYPES.includes(type),
    samples: isLiteral ? new Set(chars) : matchedSamples(description, unicode),
  };
}

// Nobody comes back to the choices of an atomic part once it's matched.
function dropChoices(cost) {
  return {...cost, degree: 0, emptyWays: 1, ways: 1};
}

// Returns true for a repeat of a single character that has fixed characters after it and then
// something that neither they nor the repeat match, like \w+@\w. So however many characters the
// repeat gives back, it finds only one place to go on from. The scopes are the ones of the
// sequence's items.
function hasOneStop(items, index, scopes) {
  const {content, kind} = items[index];

  if (kind !== "repeat" || content.kind !== "character") return false;

  let characters = {item: content.item, rest: null};
  let last = index;

  while (last + 1 < items.length) {
    const {isLong, item, kind} = items[last + 1];

    if (kind !== "character" || isLong || item.isEnd) break;

    characters = {item, rest: characters};
    last++;
  }

  if (last === index) return false;

  const {next} = scopes[last];

  return next !== null && !shareStart(characters, next);
}

// A round that can match nothing is a choice whatever comes next, since taking it and leaving it
// out both go on from the same place.
function isChoice({content, isPossessive, max, min}, scope) {
  return (
    !isPossessive &&
    max !== min &&
    !scope.isTail &&
    !scope.hasOneStop &&
    (content.canTakeNothing || shareStart(content.starts, scope.next))
  );
}

function isRisky(cost, length) {
  const degree = cost.peakDegree + (cost.hasWalk ? 1 : 0);

  const ways = Math.min(
    cost.peakWays,
    multiply(cost.peakEmptyWays, power(cost.choices + 1, length)),
  );

  return ways * combinations(length, degree) >= MAX_WAYS;
}

// Of the branches of an alternation only one is taken at a time.
function largestCost(cost1, cost2) {
  return {
    choices: cost1.choices + cost2.choices,
    degree: Math.max(cost1.degree, cost2.degree),
    emptyWays: Math.max(cost1.emptyWays, cost2.emptyWays),
    hasWalk: cost1.hasWalk || cost2.hasWalk,
    peakDegree: Math.max(cost1.peakDegree, cost2.peakDegree),
    peakEmptyWays: Math.max(cost1.peakEmptyWays, cost2.peakEmptyWays),
    peakWays: Math.max(cost1.peakWays, cost2.peakWays),
    ways: Math.max(cost1.ways, cost2.ways),
  };
}

// Returns the items for the single characters that every match of the node starts with, and
// whether they are the whole match. Ends and lookarounds take no character, so they're left out.
function leadingCharacters(node) {
  if (node.kind === "lookaround" || node.item?.isEnd) {
    return {characters: [], isWhole: true};
  }

  if (node.kind === "character") {
    return {characters: [node.item], isWhole: !node.isLong};
  }

  if (node.kind !== "sequence") return {characters: [], isWhole: false};

  const characters = [];

  for (const item of node.items) {
    const part = leadingCharacters(item);
    characters.push(...part.characters);

    if (!part.isWhole) return {characters, isWhole: false};
  }

  return {characters, isWhole: true};
}

function matchedSamples(description, unicode) {
  const {type} = description;
  const key = `${type}${unicode}`;

  if (type !== undefined && samplesOfTypes.has(key)) {
    return samplesOfTypes.get(key);
  }

  const matched = new Set(
    sampleCodePoints(unicode).filter((codePoint) =>
      itemMatches(description, codePoint),
    ),
  );

  if (type !== undefined) samplesOfTypes.set(key, matched);

  return matched;
}

function multiply(number1, number2) {
  return Math.min(number1 * number2, MAX_WAYS);
}

function power(base, exponent) {
  if (base === 1) return 1;

  let product = 1;

  for (; exponent > 0 && product < MAX_WAYS; exponent--) {
    product = multiply(product, base);
  }

  return product;
}

// Returns the linked list with the given items in front of the rest.
function prepend(items, rest) {
  if (rest === null) return items;

  const added = [];
  for (let cell = items; cell !== null; cell = cell.rest) added.push(cell.item);

  return added.reduceRight((next, item) => ({item, rest: next}), rest);
}

function reference(kind) {
  return {
    alwaysMatches: false,
    canTakeNothing: true,
    isEmpty: true,
    kind,
    starts: {item: ANY, rest: null},
  };
}

function repeat({item, max, min, mode}, content, {ungreedy}) {
  return {
    alwaysMatches: min === 0 || content.alwaysMatches,
    canTakeNothing: min === 0 || content.canTakeNothing,
    content,
    isEmpty: min === 0 || content.isEmpty,
    isGroup: isGroup(item) && content.kind !== "subroutine",
    // The ungreedy option swaps the meaning of greedy and lazy
    isLazy: mode === (ungreedy ? "greedy" : "lazy"),
    isPossessive: mode === "possessive",
    kind: "repeat",
    max,
    min,
    starts: content.starts,
  };
}

// Returns the cost of a repeat that isn't a choice itself, from the cost of what it repeats.
function repeatCost(cost, repeat) {
  const {
    choices,
    degree,
    emptyWays,
    peakDegree,
    peakEmptyWays,
    peakWays,
    ways,
  } = cost;
  const {content, max, min} = repeat;

  if ((peakDegree === 0 && peakWays === 1) || (degree === 0 && ways === 1)) {
    return cost;
  }

  // The rounds up to the minimum are the only ones that go on after matching nothing
  if (max === null) {
    const requiredCost = repeatCost(cost, {...repeat, max: Math.max(min, 1)});

    return {
      ...requiredCost,
      choices: roundChoices(requiredCost.choices, emptyWays),
      peakWays: MAX_WAYS,
      ways: MAX_WAYS,
    };
  }

  const previousWays = power(ways, max - 1);
  const allWays = multiply(previousWays, ways);

  let emptyCost = {};

  if (max > 1 && content.canTakeNothing) {
    // Rounds that can match nothing all have their choices on any text, however short
    const previousEmptyWays = power(emptyWays, max - 1);

    emptyCost = {
      choices: multiply(choices, max),
      emptyWays: multiply(previousEmptyWays, emptyWays),
      peakEmptyWays: multiply(previousEmptyWays, peakEmptyWays),
    };
  } else if (max > 1) {
    emptyCost = {choices: roundChoices(choices, emptyWays)};
  }

  return {
    ...cost,
    ...emptyCost,
    degree: multiply(degree, max),
    peakDegree: multiply(degree, max - 1) + peakDegree,
    peakWays: multiply(previousWays, peakWays),
    ways: allWays,
  };
}

// What follows a round of a repeat is another round or what comes after the repeat. With a
// minimum below 2, a failed round after the first one just ends the repeat.
function repeatedScope({content, isPossessive, max, min}, scope) {
  let {next} = scope;

  if (max !== 1) {
    next = isPossessive ? content.starts : prepend(content.starts, next);
  }

  return {
    ...scope,
    hasOneStop: false,
    isTail: (scope.isTail || isPossessive) && min < 2,
    next,
  };
}

// Returns the number of choices for each character in a repeat whose rounds take characters. Each
// of them can start another round, which has all the ways on an empty text again.
function roundChoices(choices, emptyWays) {
  return multiply(choices + 1, emptyWays) - 1;
}

// Returns the low characters, and for a Unicode pattern also the ones past them that \h and \v
// match.
function sampleCodePoints(unicode) {
  if (!sampleCodePointLists.has(unicode)) {
    const {h, v} = ERTS.regex.SHORTHAND_SETS;

    const codePoints = Array.from({length: 256}, (_item, index) => index);

    if (unicode) {
      for (const [from, to] of [...h, ...v]) {
        for (let codePoint = from; codePoint <= to; codePoint++) {
          if (codePoint > 0xff) codePoints.push(codePoint);
        }
      }
    }

    sampleCodePointLists.set(unicode, codePoints);
  }

  return sampleCodePointLists.get(unicode);
}

function sequence(items) {
  return {
    alwaysMatches: items.every((item) => item.alwaysMatches),
    canTakeNothing: items.every((item) => item.canTakeNothing),
    isEmpty: items.every((item) => item.isEmpty),
    items,
    kind: "sequence",
    starts: items.reduceRight((next, item) => startsBefore(item, next), null),
  };
}

function sequenceCost(items, scope) {
  const scopes = [];
  let {isTail, next} = scope;

  for (let index = items.length - 1; index >= 0; index--) {
    const item = items[index];

    scopes[index] = {...scope, isTail, next};
    scopes[index].hasOneStop = hasOneStop(items, index, scopes);

    isTail &&= item.alwaysMatches;
    next = startsBefore(item, next);
  }

  return items.reduce((previousCost, item, index) => {
    const isAfterChoice =
      scope.isAfterChoice || previousCost.degree > 0 || previousCost.ways > 1;

    return costInRow(
      previousCost,
      cost(item, {...scopes[index], isAfterChoice}),
    );
  }, NO_COST);
}

// areDisjoint() of the auto-possessifier won't do. It copies PCRE2, which takes \R and \s for
// disjoint, but not the dot and \n.
function shareCharacter(item1, item2) {
  if (item1 === ANY || item2 === ANY) return true;
  if (item1.isEnd && item2.isEnd) return false;
  if (item1.isWide && item2.isWide) return true;

  // A literal's character doesn't have to be a sample
  if (!item1.isEnd && !item2.isEnd) {
    const [literal, other] =
      item1.chars === undefined ? [item2, item1] : [item1, item2];

    if (literal.chars !== undefined) {
      return literal.chars.some((codePoint) =>
        itemMatches(other.description, codePoint),
      );
    }
  }

  const [small, large] =
    item1.samples.size < item2.samples.size ? [item1, item2] : [item2, item1];

  for (const codePoint of small.samples) {
    if (large.samples.has(codePoint)) return true;
  }

  return false;
}

function shareStart(items1, items2) {
  for (let cell1 = items1; cell1 !== null; cell1 = cell1.rest) {
    for (let cell2 = items2; cell2 !== null; cell2 = cell2.rest) {
      if (shareCharacter(cell1.item, cell2.item)) return true;
    }
  }

  return false;
}

// Bisects between a length that isn't risky and one that is. It starts below 0, since even an empty
// text can be risky.
function shortestRiskyLength(cost) {
  let safeLength = -1;
  let riskyLength = MAX_LENGTH;

  while (riskyLength - safeLength > 1) {
    const length = Math.floor((safeLength + riskyLength) / 2);

    if (isRisky(cost, length)) riskyLength = length;
    else safeLength = length;
  }

  return riskyLength;
}

// Returns what the node and the rest after it can start with, where next is what the rest can.
function startsBefore({isEmpty, starts}, next) {
  return isEmpty ? prepend(starts, next) : starts;
}

// Returns true for an unlimited repeat that goes over the text again for each way to make the
// choices before it.
function walksAgain({isGroup, isLazy, max}, {isAfterChoice}) {
  return max === null && isAfterChoice && (isLazy || isGroup);
}
