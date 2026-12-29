/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {ERTS} from "./regex_deps.mjs";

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

// Groups a check of what follows a repeat can go into, by kind. Every other kind
// ends the check, since it can match without taking the next character.
const ENTERED_GROUP_KINDS = new Set(["atomic", "capture", "plain"]);

// Max number of comparisons in one pattern, matching PCRE2 behavior.
const MAX_COMPARISONS = 1000;

// PCRE2 rejects a pattern that compiles to more code units than this, and each
// step takes one at least, apart from the two steps of (?!). It keeps repeated
// groups, which are written out once for each repetition, from growing without end
// in a pattern the server rejects.
const MAX_STEPS = 65536;

const MAX_CODE_POINT = 0x10ffff;

// The property names with a set of their own in PCRE2, which has rules for them.
const SPECIAL_PROPERTIES = {
  LC: "cased",
  Xan: "alphanumeric",
  Xps: "space",
  Xsp: "space",
  Xuc: "universal",
  Xwd: "word",
};

// The categories checked against each special property: two general ones that
// hold its characters, then a general and a particular one that share some with it.
// The last is Po for the word characters, as in PCRE2, though the underscore is Pc.
// So PCRE2 makes the repeat in \p{Xwd}*\p{Pc} possessive, and "a_" doesn't match.
// That's a PCRE2 bug, copied on purpose to match the server.
const SPECIAL_PROPERTY_CATEGORIES = {
  alphanumeric: ["L", "N", "N", "Nl"],
  space: ["Z", "Z", "C", "Cc"],
  word: ["L", "N", "P", "Po"],
};

// A step that ends the check: nothing is known about what it matches.
const STOP = {};

// The types that share no character with each type, from the autoposstab table in
// pcre2_auto_possess.c. The types are named after their escapes, except:
// "." the dot without dotall, "a" any character, "$" the end of a line without
// multiline and "m" with it.
const TYPE_EXCLUSIONS = {
  ".": "Rz",
  D: "dz",
  H: "hz",
  R: "dsw.hz",
  S: "sRhvZz$m",
  V: "Rvz",
  W: "dwz",
  X: "z",
  a: "z",
  d: "DsWRhvZz$m",
  h: "dSwRHvz",
  s: "dSwz",
  v: "dSwhVz",
  w: "sWRhvZz$m",
};

// The characters of the POSIX classes with ucp, where PCRE2 reads them as Unicode
// properties: the ones with any of the properties in names or in the extra content of
// a JS u-mode class, or all the others when negated. The blank class is \h instead,
// and the ascii one stays as it is.
const UCP_POSIX_SETS = {
  alnum: {names: ["L", "N"]},
  alpha: {names: ["L"]},
  cntrl: {names: ["Cc"]},
  digit: {names: ["Nd"]},
  graph: {
    names: ["Z", "Cc", "Cn", "Co", "Cs"],
    extra: "\\u061c\\u180e\\u2066-\\u2069",
    negated: true,
  },
  lower: {names: ["Ll"]},
  print: {
    names: ["Zl", "Zp", "Cc", "Cn", "Co", "Cs"],
    extra: "\\u061c\\u2066-\\u2069",
    negated: true,
  },
  punct: {names: ["P"], extra: "$+<=>^`|~"},
  space: {names: ["space"], extra: "\\u180e"},
  upper: {names: ["Lu"]},
  word: {names: ["L", "N", "Mn", "Pc"]},
  xdigit: {
    names: [],
    extra: "0-9A-Fa-f\\uff10-\\uff19\\uff21-\\uff26\\uff41-\\uff46",
  },
};

// The POSIX classes with the same characters as the shorthands that ucp changes.
const UCP_SHORTHAND_CLASSES = {d: "digit", s: "space", w: "word"};

// The pairs in TYPE_EXCLUSIONS that do share a character: a dot matches a CR when the
// newline is LF, \R a CR like the dot and \s do, and \S matches spaces and newlines
// past ASCII, like U+00A0 and U+0085.
const MISJUDGED_TYPES = {".": "R", R: ".s", S: "Rhv", h: "S", v: "S"};

// What the ASCII option letters keep from ucp, as their second letters: the
// shorthands with D, S and W, the POSIX classes with P and the digit ones with T.
const ASCII_OPTION_KINDS = {a: "DPSTW", aP: "PT"};

// Makes repeats possessive that PCRE2 makes possessive on its own, because it finds
// that what follows can't match what they repeat, or nothing follows. Changes the
// given tree. A port of pcre2_auto_possess.c.
//
// In most patterns giving characters back to such a repeat never finds another
// match, so it stays as it is, which keeps it fast in a JS regex. It's changed only
// where the match can differ:
//
//   - PCRE2 takes some items for disjoint that do share a character. It makes the
//     repeat in \R*\s possessive, which then takes both newlines of "\n\n" and
//     leaves none for \s, so nothing matches. That's a PCRE2 bug, copied on purpose
//     to match the server.
//   - PCRE2 forgets that it entered a group when it checks a branch of it that isn't
//     the last, or what follows an optional group. At the end of an atomic group it
//     then takes the repeat for one inside the group, with nothing after it. It
//     makes a* in a*(?>b?|c)a possessive, though the group can match nothing and an
//     a follows, so "aa" doesn't match. That's a PCRE2 bug, copied on purpose too.
//   - With a subroutine call the match can go on elsewhere from what PCRE2 takes for
//     the end of the pattern. It makes a* in c(?R)a|a* possessive, though the call
//     goes on with an a. Copied on purpose too.
//   - After a \C in Unicode mode a repeat can start inside a character, and a
//     shorter one can end where the next item matches.
export function autoPossessify(ast, opts) {
  const steps = [];

  // The step of each node outside a group, which is the same in every copy of a
  // repeated group. Describing a class takes long.
  const itemSteps = new Map();

  let hasSingleByte = false;
  let hasSubroutine = false;

  // Item options in effect, which an option setting changes up to the end of its
  // group, the branches after it included.
  let flags = {...opts, ascii: []};

  // Writes the tree out as steps in pattern order, as PCRE2's compiled code is
  function write(node) {
    if (steps.length > MAX_STEPS) return;

    switch (node.type) {
      case "alternation":
        return writeGroup("plain", node);

      case "concatenation":
        return node.items.forEach(write);

      case "optionSetting":
        flags = applyOptionSetting(flags, node);
        return;

      case "quantifier":
        return writeQuantifier(node);

      case "startOption":
        return;

      case "singleByte":
        hasSingleByte = true;
        break;

      case "subroutine":
        hasSubroutine = true;
        break;
    }

    if (writeGroupNode(node)) return;

    if (!itemSteps.has(node)) {
      itemSteps.set(node, describeItem(node, flags) ?? STOP);
    }

    steps.push(itemSteps.get(node));
  }

  function writeGroup(kind, content, repeat) {
    const group = {kind, starts: [], ...repeat};
    const outerFlags = flags;

    const branches =
      content.type === "alternation" ? content.branches : [content];

    steps.push({group, position: "open"});

    if (group.setting !== undefined) {
      flags = applyOptionSetting(flags, group.setting);
    }

    if (group.condition?.kind === "assertion") write(group.condition.assertion);

    branches.forEach((branch, index) => {
      if (index > 0) steps.push({group, position: "alternative"});

      group.starts.push(steps.length);
      write(branch);
    });

    closeGroup(group);

    flags = outerFlags;
  }

  // Returns false when the node isn't a group
  function writeGroupNode(node, repeat = {}) {
    switch (node.type) {
      case "atomicGroup":
        // The loop is atomic already when it's possessive
        writeGroup(
          repeat.isPossessive ? "plain" : "atomic",
          node.content,
          repeat,
        );
        return true;

      case "conditional":
        writeGroup(
          "conditional",
          {
            type: "alternation",
            branches: node.no === null ? [node.yes] : [node.yes, node.no],
          },
          {...repeat, condition: node.condition},
        );
        return true;

      case "group":
        writeGroup("capture", node.content, repeat);
        return true;

      case "branchResetGroup":
      case "nonCapturingGroup":
        writeGroup("plain", node.content, repeat);
        return true;

      case "lookaround":
        writeGroup(
          node.direction === "ahead" && node.atomic
            ? "lookahead"
            : "lookaround",
          node.content,
        );
        return true;

      case "optionGroup":
        writeGroup("plain", node.content, {...repeat, setting: node});
        return true;

      case "scriptRun":
        writeGroup("scriptRun", node.content, repeat);
        return true;

      default:
        return false;
    }
  }

  function writeQuantifier(node) {
    const {item, max, min, mode} = node;

    if (item.content !== undefined || item.type === "conditional") {
      return writeRepeatedGroup(node);
    }

    // PCRE2 puts a repeated call in a group
    if (item.type === "subroutine") {
      return writeRepeatedGroup({
        ...node,
        item: {type: "nonCapturingGroup", content: item},
      });
    }

    // PCRE2 leaves out an item repeated zero times
    if (max === 0) return;

    write(item);

    const step = steps.at(-1);
    if (step === STOP) return;

    const isClass = step.isNarrow !== undefined;

    step.isGreedy = (mode === "greedy") !== flags.ungreedy;
    step.isOptional = min === 0;

    if (mode !== "possessive") {
      // PCRE2 checks a class with a fixed count too
      if (min !== max || (isClass && max > 1)) step.node = node;
    } else if (
      min === 1 &&
      max > 1 &&
      !isClass &&
      step.chars?.length !== 1 &&
      step.chars?.length !== 2
    ) {
      // PCRE2 takes a character with more than two case forms, like a caseless k,
      // for a property
      step.isCheckedAlone = true;
    }
  }

  // PCRE2 writes a group out once for each repetition it counts, and each copy adds
  // to the number of comparisons
  function writeRepeatedGroup({item, max, min, mode}) {
    const isPossessive = mode === "possessive";

    if (isNeverEntered(item)) {
      writeGroupNode(item);
    } else if (max === 0) {
      steps.push(STOP);
      writeGroupNode(item);
    } else if (max === null && item.type === "lookaround") {
      writeRepeatedGroup({item, max: min + 1, min, mode});
    } else if (isPossessive && (max !== null || min > 1)) {
      const group = openWrapper({kind: "atomic"});

      if (max === null) {
        writeCopies(item, min - 1);
        writeRepeatedGroup({item, max, min: 1, mode});
      } else {
        writeRepeatedGroup({item, max, min});
      }

      closeGroup(group);
    } else if (isPossessive) {
      writeGroupNode(item, {isClosed: true, isPossessive: true});
    } else if (max === null) {
      writeCopies(item, min - 1);

      // PCRE2 doesn't look into a loop that can go round without taking a character,
      // unless it repeats an atomic group
      writeGroupNode(item, {
        isClosed: item.type !== "atomicGroup" && !mustConsume(item),
        isLoop: true,
        isOptional: min === 0,
      });
    } else {
      writeCopies(item, min);
      writeOptionalCopies(item, max - min);
    }
  }

  function writeCopies(item, count) {
    for (let index = 0; index < count && steps.length <= MAX_STEPS; index++) {
      writeGroupNode(item);
    }
  }

  // Each optional copy but the last is in a group of its own with the copies after
  // it, like (?:a(?:a(?:a)?)?)? for (?:a){0,3}
  function writeOptionalCopies(item, count) {
    const wrappers = [];

    for (; count > 1 && steps.length <= MAX_STEPS; count--) {
      wrappers.push(openWrapper({kind: "plain", isOptional: true}));
      writeGroupNode(item);
    }

    if (count > 0) writeGroupNode(item, {isOptional: true});

    wrappers.reverse().forEach(closeGroup);
  }

  function openWrapper(group) {
    steps.push({group, position: "open"});
    group.starts = [steps.length];

    return group;
  }

  function closeGroup(group) {
    group.end = steps.length;
    steps.push({group, position: "close"});
  }

  let comparisonCount = 0;
  let hasMisjudgment = false;

  // Returns true when no way to go on from the given step can match a character of
  // the repeated item
  function isFollowedByOthers(base, baseIndex, index) {
    if (++comparisonCount >= MAX_COMPARISONS) return false;

    let hasEnteredGroup = false;

    while (index < steps.length) {
      const step = steps[index];
      const {group, position} = step;

      if (step === STOP) return false;

      if (position === "alternative") {
        index = group.end;
      } else if (position === "close") {
        if (!base.isGreedy || group.isLoop) return false;

        switch (group.kind) {
          case "atomic":
          case "lookahead":
            // The check started before the group, but PCRE2 forgot that it entered it
            hasMisjudgment ||= !hasEnteredGroup && group.starts[0] > baseIndex;
            return !hasEnteredGroup;

          // A subroutine call can go on elsewhere from the end of the group
          case "capture":
            if (hasSubroutine) return false;
            break;

          case "lookaround":
            return false;

          case "scriptRun":
            if (base.chars === undefined || base.negated) return false;
            break;
        }

        index++;
      } else if (position === "open") {
        if (!ENTERED_GROUP_KINDS.has(group.kind) || group.isClosed) {
          return false;
        }

        if (
          group.isOptional &&
          !isFollowedByOthers(base, baseIndex, group.end + 1)
        ) {
          return false;
        }

        for (const start of group.starts.slice(0, -1)) {
          if (!isFollowedByOthers(base, baseIndex, start)) return false;
        }

        hasEnteredGroup = true;
        index = group.starts.at(-1);
      } else {
        if (!areDisjoint(base, step)) return false;

        hasMisjudgment ||= isMisjudged(base, step, opts.newlineType);
        if (!step.isOptional) return true;

        index++;
      }
    }

    return base.isGreedy;
  }

  write(ast);

  if (steps.length > MAX_STEPS) return;

  const canAnyDiffer = hasSubroutine || (hasSingleByte && opts.unicode);

  // A repeat in a repeated group is there more than once, and the tree has one
  // node for all of them, so it has to hold for each. PCRE2 judges each on its own:
  // in (?:\R*){2}\s it makes only the second repeat possessive, so "\n\n" matches
  // here but not on the server.
  const verdicts = new Map();
  const differingNodes = new Set();

  steps.forEach((step, index) => {
    if (step.node !== undefined) {
      hasMisjudgment = false;

      verdicts.set(
        step.node,
        isFollowedByOthers(step, index, index + 1) &&
          (verdicts.get(step.node) ?? true),
      );

      if (canAnyDiffer || hasMisjudgment) differingNodes.add(step.node);
    } else if (step.isCheckedAlone) {
      // PCRE2 writes \d{1,3}+ or a caseless k{1,3}+ as (?>\d\d{0,2}), where the
      // check of the second repeat ends at once
      comparisonCount++;
    }
  });

  for (const [node, isPossessive] of verdicts) {
    if (isPossessive && differingNodes.has(node)) node.mode = "possessive";
  }
}

// Tracks the ASCII option letters too, which elsewhere only affect parsing
export function applyOptionSetting(flags, node) {
  const [set, unset] = [node.set, node.unset].map((letters) =>
    (letters.match(/a[DPSTW]?/g) ?? []).flatMap((option) => [
      ...(ASCII_OPTION_KINDS[option] ?? option[1]),
    ]),
  );

  return {
    ...ERTS.regex.applyOptionSetting(flags, node),
    ascii: [...flags.ascii, ...set].filter((kind) => !unset.includes(kind)),
  };
}

// Returns true when PCRE2 finds that no character matches both items. False
// doesn't mean that there is one, only that PCRE2 has no rule for the pair.
function areDisjoint(base, next) {
  for (const [item, other] of [
    [base, next],
    [next, base],
  ]) {
    if (item.chars !== undefined && !item.negated) {
      return item.chars.every((codePoint) => !itemMatches(other, codePoint));
    }
  }

  if (base.isNarrow || next.isNarrow) {
    const other = base.isNarrow ? next : base;

    // PCRE2 keeps no low characters for a class that lists only higher ones, so
    // it doesn't see that a negated one matches them all
    if (other.listsOnlyHigh) return next.isOptional || !other.negated;

    const isLowComparable =
      other.low !== undefined || "DSWdsw".includes(other.type ?? "none");

    return (
      isLowComparable &&
      !lowCodePoints().some(
        (codePoint) =>
          itemMatches(base, codePoint) && itemMatches(next, codePoint),
      )
    );
  }

  if (base.property !== undefined) {
    return (
      next.type === "z" ||
      (next.property !== undefined && arePropertiesDisjoint(base, next))
    );
  }

  return (
    next.type !== undefined &&
    (TYPE_EXCLUSIONS[base.type] ?? "").includes(next.type)
  );
}

// Follows the propposstab table in pcre2_auto_possess.c
function arePropertiesDisjoint(left, right) {
  const haveSameSign = left.negated === right.negated;
  const kinds = [left.property, right.property];
  const areBoth = (kind) => kinds.every((other) => other === kind);

  if (areBoth("other")) return false;

  if (areBoth("script")) return (left.value === right.value) !== haveSameSign;

  if (areBoth("category")) {
    if (left.value.length === right.value.length) {
      return (left.value === right.value) !== haveSameSign;
    }

    const [general, particular] =
      left.value.length === 1 ? [left, right] : [right, left];

    return (
      !particular.negated &&
      (particular.value[0] !== general.value) === haveSameSign
    );
  }

  if (
    kinds[0] === kinds[1] ||
    (kinds.includes("cased") && kinds.includes("alphanumeric"))
  ) {
    return !haveSameSign;
  }

  if (kinds.includes("category")) {
    const [special, {negated, value}] =
      kinds[1] === "category" ? [left, right] : [right, left];

    const categories = SPECIAL_PROPERTY_CATEGORIES[special.property];

    if (categories === undefined || negated) return false;

    const [first, second, general, particular] = categories;
    const shared = value.length === 1 ? general : particular;

    return (
      (value[0] !== first &&
        value[0] !== second &&
        (value !== shared || special.negated)) === !special.negated
    );
  }

  return (
    kinds.includes("space") &&
    kinds.some((kind) => ["alphanumeric", "cased", "word"].includes(kind)) &&
    !left.negated &&
    !right.negated
  );
}

// Outside Unicode mode only ASCII letters have case variants, unless ucp is on
function caseVariants(codePoint, {ucp, unicode}) {
  const variants = ERTS.regex.caseVariants(codePoint);

  return unicode || ucp
    ? variants
    : variants.filter((variant) => Math.max(variant, codePoint) < 128);
}

// Describes a class without the rules for one character and for a pair of case variants,
// which PCRE2 doesn't use in an extended class. Returns the same as foldClassOperand().
function classExtent({items, negated}, flags) {
  const {caseless, unicode} = flags;

  const members = items.map((item) => describeClassMember(item, flags));

  const isListed = (codePoint, listed = members) =>
    listed.some(
      ({isFoldable, matches}) =>
        matches(codePoint) ||
        (caseless &&
          isFoldable &&
          caseVariants(codePoint, flags).some(matches)),
    );

  const ranges = members.flatMap((member) => member.ranges ?? []);

  const low = lowCodePoints().map(
    (codePoint) => isListed(codePoint) !== negated,
  );

  // A property on its own doesn't make PCRE2 keep the low characters, and neither does a
  // class that matches everything
  const isLowKept = (kind) => {
    if (kind !== "listed") return low.includes(kind === "none");

    const others = members.filter((member) => member.ranges !== undefined);

    return lowCodePoints().some((codePoint) => isListed(codePoint, others));
  };

  // Outside Unicode mode there's nothing past the low characters, apart from case
  // variants with ucp. In a class with properties PCRE2 checks those against them only.
  if (!unicode) {
    const properties = members.filter((member) => member.ranges === undefined);
    const hasProperty = properties.length > 0;
    const listsWide = members.some((member) => member.isNegatedSet);

    const matchesWide = negated !== listsWide || low.every(Boolean);
    const plainKind = matchesWide ? "any" : "none";
    const kind = hasProperty ? "listed" : plainKind;

    return {
      hasProperty,
      isLowKept: isLowKept(kind),
      kind,
      low,
      matches: (codePoint) =>
        low[codePoint] ??
        (hasProperty
          ? properties.some(({matches}) => matches(codePoint)) !== negated
          : matchesWide),
      negated,
    };
  }

  // The lowest code point from which on everything is listed without properties
  let wideStart = MAX_CODE_POINT + 1;

  while (wideStart > 256) {
    const last = wideStart - 1;
    const range = ranges.find(([from, to]) => from <= last && last <= to);

    if (range !== undefined) {
      wideStart = range[0];
    } else if (
      caseless &&
      ERTS.regex
        .caseVariants(last)
        .some((variant) =>
          members.some(
            ({isFoldable, matches}) => isFoldable && matches(variant),
          ),
        )
    ) {
      wideStart = last;
    } else {
      break;
    }
  }

  const coversWide = wideStart <= 256;

  const listsWide =
    ranges.some(([, to]) => to > 255) ||
    (caseless &&
      lowCodePoints().some(
        (codePoint) =>
          members.some(
            ({isFoldable, matches}) => isFoldable && matches(codePoint),
          ) &&
          ERTS.regex.caseVariants(codePoint).some((variant) => variant > 255),
      ));

  // Properties don't matter when everything past the low characters is listed
  const hasProperty =
    !coversWide && members.some((member) => member.ranges === undefined);

  const isListedKind = hasProperty || (listsWide && !coversWide);
  const plainKind = negated === coversWide ? "none" : "any";
  const kind = isListedKind ? "listed" : plainKind;

  return {
    hasProperty,
    isLowKept: isLowKept(kind),
    kind,
    low,
    matches: (codePoint) => isListed(codePoint) !== negated,
    negated,
  };
}

// Combines two operands of an extended class, see foldClassOperand(). PCRE2 combines the
// low characters also when it drops one of the operands.
function combineExtents(operator, left, right) {
  const combine = {
    and: (first, second) => first && second,
    or: (first, second) => first || second,
    xor: (first, second) => first !== second,
  }[operator];

  return {
    ...remainingExtent(operator, left, right),
    isLowKept: left.isLowKept || right.isLowKept,
    low: left.low.map((matched, codePoint) =>
      combine(matched, right.low[codePoint]),
    ),
    matches: (codePoint) =>
      combine(left.matches(codePoint), right.matches(codePoint)),
  };
}

function complement(ranges) {
  return [...ranges, [MAX_CODE_POINT + 1]].map(([from], index) => [
    index === 0 ? 0 : ranges[index - 1][1] + 1,
    from - 1,
  ]);
}

// Describes a class the way PCRE2 compiles it
function describeClass(node, flags) {
  const {items, negated} = node;

  const literals = items.map((item) =>
    item.type === "range" && item.from === item.to ? item.from : item.codePoint,
  );

  const variants = caseVariants(literals[0] ?? 0, flags);

  if (items.length === 1 && literals[0] !== undefined) {
    return describeLiteral(literals[0], negated, flags);
  }

  // Two characters that are each other's only case variant are a caseless literal. For
  // [kK] and [sS] PCRE2 counts the Unicode variants, like the Kelvin sign, also outside
  // Unicode mode.
  if (
    items.length === 2 &&
    !negated &&
    variants.length === 1 &&
    ERTS.regex.caseVariants(literals[0]).length === 1 &&
    variants[0] === literals[1]
  ) {
    return {chars: literals, negated: false};
  }

  return describeExtent(classExtent(node, flags), flags);
}

// The ranges are the ones PCRE2 keeps for a member past the low characters, left
// out for a property. A negated set, like \D or [:^alpha:], makes PCRE2 take all the
// characters past the low ones for listed also outside Unicode mode.
function describeClassMember(item, flags) {
  const {posixSet, SHORTHAND_SETS} = ERTS.regex;
  const {negated} = item;

  if (item.type === "literal" || item.type === "range") {
    const {from = item.codePoint, to = item.codePoint} = item;

    return {
      isFoldable: true,
      matches: (codePoint) => from <= codePoint && codePoint <= to,
      ranges: [[from, to]],
    };
  }

  if (item.type === "unicodeProperty") {
    if (item.name === "Any") {
      return {
        matches: () => !negated,
        ranges: negated ? [] : [[0, MAX_CODE_POINT]],
      };
    }

    return {matches: propertyMatcher(item.name, negated, flags.caseless)};
  }

  const {name} = item;
  let {letter} = item;

  if (isReadWithUcp(item, flags)) {
    const set = UCP_POSIX_SETS[name ?? UCP_SHORTHAND_CLASSES[letter]];

    if (set !== undefined) {
      const matches = setMatcher(set);

      return {matches: (codePoint) => matches(codePoint) !== negated};
    }

    if (name === "blank") letter = "h";
  }

  const set =
    letter === undefined
      ? posixSet(name, flags.caseless)
      : SHORTHAND_SETS[letter];

  const ranges = negated ? complement(set) : set;

  return {
    isNegatedSet: negated && letter !== "h" && letter !== "v",
    matches: (codePoint) => isInRanges(ranges, codePoint),
    ranges,
  };
}

// Describes an ordinary class, or an extended one the way PCRE2 folds it
function describeExtent(extent, flags) {
  const {hasProperty, isLowKept, kind, low, matches, negated} = extent;

  // PCRE2 has a rule for a compound class only next to a character
  if (kind === "compound") return {isNarrow: false, matches};

  if (kind === "any" && low.every(Boolean)) return {type: "a"};

  return {
    isNarrow: kind === "none" || (kind === "any" && !flags.unicode),
    listsOnlyHigh: kind === "listed" && !hasProperty && !isLowKept,
    low: hasProperty ? undefined : low,
    matches,
    negated,
  };
}

// Describes what an item outside a class matches. Returns null for one that PCRE2
// has no rules for.
export function describeItem(node, flags) {
  switch (node.type) {
    case "anchor":
      switch (node.kind) {
        case "lineEnd":
          return {type: flags.multiline ? "m" : "$"};

        case "subjectEnd":
          return {type: "z"};

        case "subjectEndBeforeFinalNewline":
          return {type: "Z"};

        default:
          return null;
      }

    case "class":
      return describeClass(node, flags);

    case "classOperation":
      return describeExtent(foldClassOperand(node, flags), flags);

    case "dot":
      return {type: flags.dotall ? "a" : "."};

    case "graphemeCluster":
      return {type: "X"};

    case "literal":
      return describeLiteral(node.codePoint, false, flags);

    case "newlineSequence":
      return {type: "R"};

    case "notNewline":
      return {type: "."};

    case "shorthand": {
      const {letter, negated} = node;

      if (
        UCP_SHORTHAND_CLASSES[letter] !== undefined &&
        isReadWithUcp(node, flags)
      ) {
        return describeProperty(
          {d: "Nd", s: "Xsp", w: "Xwd"}[letter],
          negated,
          false,
        );
      }

      return {type: negated ? letter.toUpperCase() : letter};
    }

    case "unicodeProperty":
      return describeProperty(node.name, node.negated, flags.caseless);

    default:
      return null;
  }
}

function describeLiteral(codePoint, negated, flags) {
  return {
    chars: [
      codePoint,
      ...(flags.caseless ? caseVariants(codePoint, flags) : []),
    ],
    negated,
  };
}

function describeProperty(name, negated, caseless) {
  // PCRE2 compiles \p{Any} like (?s). and \P{Any} like an empty class
  if (name === "Any") {
    return negated
      ? {isNarrow: true, low: [], matches: () => false}
      : {type: "a"};
  }

  const property = propertyKind(name, caseless);
  let matches;

  // PCRE2's check has no rules for the characters of other properties, and only
  // knows the underscore among the word characters that aren't alphanumeric
  if (property === "other" || property === "universal") {
    matches = () => !negated;
  } else if (property === "word") {
    matches = setMatcher({names: ["L", "N"], extra: "_"});
  } else {
    matches = propertyMatcher(name, false, caseless);
  }

  return {
    matches: (codePoint) => matches(codePoint) !== negated,
    negated,
    property,
    // PCRE2 compares scripts by their value only, so it takes sc=Grek and scx=Grek
    // for one property, though the second one has more characters
    value: name.replace(/^scx?=/, ""),
  };
}

// Folds an operand of an extended class, a class or another operation, the way PCRE2
// does: it moves a negation down into the classes and drops the operands that change
// nothing. A port of fold_negation(), fold_binary() and the functions that call them in
// pcre2_compile_class.c. Returns what PCRE2 knows of the operand:
//
// - kind: what it knows of the characters past the low ones: "any" when all of them
//   match, "none" when none do, "listed" for a class that lists them or has a property,
//   and "compound" when PCRE2 is left with more than one class.
// - low: whether each of the characters up to U+00FF matches.
// - isLowKept: whether PCRE2 keeps the low characters. The classes in an operand share
//   this, so a dropped one counts too.
// - matches: a function that tells whether a code point matches.
// - negated, hasProperty: whether the class that is left is negated and has a property.
export function foldClassOperand(node, flags, isNegated = false) {
  if (node.type === "class") {
    return classExtent(
      {items: node.items, negated: node.negated !== isNegated},
      flags,
    );
  }

  const {operands, operator} = node;

  if (operator === "not") {
    return foldClassOperand(operands[0], flags, !isNegated);
  }

  const left = foldClassOperand(operands[0], flags, isNegated);
  if (operands.length === 1) return left;

  const right = foldClassOperand(
    operands[1],
    flags,
    isNegated !== (operator === "subtract"),
  );

  // PCRE2 negates both operands of a negated xor, and then the result
  if (operator === "xor") {
    const extent = combineExtents("xor", left, right);

    return isNegated ? negateExtent(extent) : extent;
  }

  return combineExtents(
    (operator === "or") !== isNegated ? "or" : "and",
    left,
    right,
  );
}

function isInRanges(ranges, codePoint) {
  return ranges.some(([from, to]) => from <= codePoint && codePoint <= to);
}

// Returns true when two items that PCRE2 takes for disjoint can share a character.
// Also true for some pairs of properties that share none, which are rare or on the
// interpreter anyway.
function isMisjudged(base, next, newlineType) {
  if (base.property !== undefined && next.property !== undefined) {
    // PCRE2 takes \P{L} and \P{N} for disjoint, and scripts that share characters
    return (
      [base, next].some(({property}) => property !== "category") ||
      (base.negated && next.negated)
    );
  }

  // The check of a character leaves out the marks among the word characters
  if (
    [base, next].some(({negated, property}) => property === "word" && !negated)
  ) {
    return next.type !== "z";
  }

  // PCRE2 doesn't check whether the newline option makes $ match before a NUL, or
  // before a newline that \S matches
  if (next.type === "$" || next.type === "Z" || next.type === "m") {
    return base.type === "S"
      ? newlineType === "any" || newlineType === "nul"
      : newlineType === "nul" && base.chars?.includes(0) === true;
  }

  // PCRE2 takes [ab] and an optional [^\x{100}\x{200}] for disjoint, since it keeps no
  // low characters for a class that lists only higher ones
  if (base.isNarrow || next.isNarrow) {
    return [base, next].some((item) => item.listsOnlyHigh && item.negated);
  }

  return MISJUDGED_TYPES[base.type]?.includes(next.type) === true;
}

function isReadWithUcp({letter, name}, {ascii, ucp}) {
  let kinds = letter?.toUpperCase() ?? "P";
  if (name === "digit" || name === "xdigit") kinds = "PT";

  return ucp && !ascii.some((kind) => kinds.includes(kind));
}

// True also when PCRE2 can't tell
function itemMatches(item, codePoint) {
  const {chars, matches, negated, type} = item;

  if (chars !== undefined) return chars.includes(codePoint) !== negated;
  if (matches !== undefined) return matches(codePoint);

  if (type === "z") return false;

  const {SHORTHAND_SETS} = ERTS.regex;

  // The end of a line comes before any newline here, whatever the newline option
  if ("$RZ".includes(type)) return isInRanges(SHORTHAND_SETS.v, codePoint);

  const set = SHORTHAND_SETS[type.toLowerCase()];

  return (
    set === undefined ||
    isInRanges(set, codePoint) === (type === type.toLowerCase())
  );
}

function lowCodePoints() {
  return Array.from({length: 256}, (_item, codePoint) => codePoint);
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

// Returns true for a group whose repeat PCRE2 ignores, since its condition is always
// false and it has no other branch.
export function isNeverEntered({condition, no, type}) {
  return (
    type === "conditional" &&
    no === null &&
    (condition.kind === "define" ||
      (condition.kind === "version" && !ERTS.regex.versionHolds(condition)))
  );
}

function negateExtent(extent) {
  const {kind, low, matches, negated} = extent;

  return {
    ...extent,
    kind: {any: "none", none: "any"}[kind] ?? kind,
    low: low.map((matched) => !matched),
    matches: (codePoint) => !matches(codePoint),
    negated: !negated,
  };
}

function propertyMatcher(name, negated, caseless) {
  return sourceMatcher(
    ERTS.regex.unicodePropertySource(name, negated, caseless),
  );
}

// Reads the kind from the name that stands for the property, as the parser gives it
function propertyKind(name, caseless) {
  if (Object.hasOwn(SPECIAL_PROPERTIES, name)) return SPECIAL_PROPERTIES[name];
  if (caseless && /^L[ltu]$/.test(name)) return "cased";
  if (/^scx?=/.test(name)) return "script";

  return /^[CLMNPSZ][a-z]?$/.test(name) ? "category" : "other";
}

// Returns the operand of an extended class that PCRE2 is left with
function remainingExtent(operator, left, right) {
  const [identity, absorber] =
    operator === "and" ? ["any", "none"] : ["none", "any"];

  if (right.kind === identity) return left;
  if (left.kind === identity) return right;

  if (left.kind !== absorber && right.kind !== absorber) {
    return {...left, kind: "compound"};
  }

  const [absorbing, other] =
    left.kind === absorber ? [left, right] : [right, left];

  return operator === "xor" ? negateExtent(other) : absorbing;
}

// Returns a function that tells whether a set in the form of UCP_POSIX_SETS has a
// code point
function setMatcher({names, extra = "", negated = false}) {
  return sourceMatcher(ERTS.regex.unicodeSetSource(names, extra, negated));
}

// Returns a function that tells whether a JS u-mode regex for one character matches a
// code point
function sourceMatcher(source) {
  const regex = new RegExp(source, "u");

  return (codePoint) => regex.test(String.fromCodePoint(codePoint));
}
