/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {describeItem} from "./regex_auto_possessifier.mjs";

import {
  dotStarRules,
  hasVerb,
  isAtomicRepeat,
  isPassedOver,
  isReferenced,
  startFlags,
  startsLines,
} from "./regex_crlf_starts.mjs";

import {ERTS} from "./regex_deps.mjs";

import {
  AFTER_REPEAT,
  CASELESS,
  knownCodeUnits,
} from "./regex_later_character.mjs";

// Returns the last character that every match of the pattern has, as
// {codePoint, isAfterRepeat, isCaseless, lastLong}, or null when there is none, or when
// looking for it could skip a match. isAfterRepeat tells whether it comes after a repeat
// that can vary in length, like a+, a? or a{1,9}. A call counts as such a repeat. lastLong
// is the last one above U+007F whose case matters, or null.
function findCharacter(ast, opts) {
  let hasRepeat = false;
  let isOff = opts.no_start_optimize === true;
  let found = null;

  // Returns the caseless flag in effect after the node. isRequired tells whether
  // every match goes through the node.
  const visit = (node, isCaseless, isRequired) => {
    switch (node.type) {
      case "alternation":
        // An option setting in a branch also applies to the branches after it
        node.branches.reduce(
          (flag, branch) => visit(branch, flag, false),
          isCaseless,
        );

        break;

      case "atomicGroup":
      case "group":
      case "nonCapturingGroup":
        visit(node.content, isCaseless, isRequired);
        break;

      case "branchResetGroup":
      case "lookaround":
      case "scriptRun":
        visit(node.content, isCaseless, false);
        break;

      // PCRE2 takes [a] for the character itself
      case "class":
        if (!node.negated && node.items.length === 1) {
          visit(node.items[0], isCaseless, isRequired);
        }

        break;

      case "concatenation":
        return node.items.reduce(
          (flag, item) => visit(item, flag, isRequired),
          isCaseless,
        );

      case "conditional":
        [node.condition.assertion, node.yes, node.no]
          .filter(Boolean)
          .forEach((part) => visit(part, isCaseless, false));

        break;

      case "literal":
        if (isRequired) {
          found = {
            codePoint: node.codePoint,
            isAfterRepeat: hasRepeat,
            isCaseless: isCaseless,
            lastLong:
              node.codePoint >= 0x80 && !isCaseless
                ? node.codePoint
                : (found?.lastLong ?? null),
          };
        }

        break;

      case "optionGroup":
      case "optionSetting": {
        const {caseless} = ERTS.regex.applyOptionSetting(
          {caseless: isCaseless},
          node,
        );

        if (node.type === "optionSetting") return caseless;

        visit(node.content, caseless, isRequired);
        break;
      }

      case "quantifier":
        visit(node.item, isCaseless, isRequired && node.min > 0);
        hasRepeat ||= node.max !== node.min;
        break;

      // After \C a literal can match one byte of a character
      case "singleByte":
        isOff = true;
        break;

      case "startOption":
        isOff ||= node.name === "NO_START_OPT";
        break;

      case "subroutine":
        hasRepeat = true;
        break;

      case "verb":
        isOff ||= node.verb === "accept";
        break;
    }

    return isCaseless;
  };

  visit(ast, opts.caseless === true, true);

  return isOff ? null : found;
}

// Returns true when PCRE2 tries a match only at the start of the text, since every branch
// starts with \A, \G, a ^ that isn't multiline or a .* with dotall. The .* doesn't count in
// an atomic group, an assertion or a group that a backreference points to. A port of
// is_anchored() in pcre2_compile.c. The flags also have what dotStarRules() returns.
function isAnchored(node, flags) {
  const withoutDotStar = {...flags, dotStarCounts: false};

  switch (node.type) {
    case "alternation":
      return node.branches.every((branch) => {
        const isBranchAnchored = isAnchored(branch, flags);

        flags = nextBranchFlags(branch, flags);

        return isBranchAnchored;
      });

    case "anchor":
      return node.kind === "lineStart"
        ? !flags.multiline
        : ["matchStart", "subjectStart"].includes(node.kind);

    case "atomicGroup":
      return isAnchored(node.content, withoutDotStar);

    case "branchResetGroup":
    case "nonCapturingGroup":
      return isAnchored(node.content, flags);

    case "concatenation":
      for (const item of node.items) {
        if (item.type === "optionSetting") {
          flags = ERTS.regex.applyOptionSetting(flags, item);
        } else if (!isPassedOver(item)) {
          return isAnchored(item, flags);
        }
      }

      return false;

    // PCRE2 judges a condition that's a lookaround in place of what comes after it
    case "conditional":
      return (
        node.no !== null &&
        isAnchored(node.condition.assertion ?? node.yes, flags) &&
        isAnchored(node.no, nextBranchFlags(node.yes, flags))
      );

    case "group":
      return isAnchored(
        node.content,
        isReferenced(node, flags.referencedBits) ? withoutDotStar : flags,
      );

    case "lookaround":
      return (
        node.direction === "ahead" &&
        !node.negated &&
        isAnchored(node.content, withoutDotStar)
      );

    case "optionGroup":
      return isAnchored(
        node.content,
        ERTS.regex.applyOptionSetting(flags, node),
      );

    case "quantifier": {
      const {item, max, min, mode} = node;

      if (min > 0) {
        if (isAtomicRepeat(node)) return isAnchored(item, withoutDotStar);

        // PCRE2 makes (?>x)++ an ordinary possessive group
        return isAnchored(
          item.type === "atomicGroup" && mode === "possessive"
            ? item.content
            : item,
          flags,
        );
      }

      if (max !== 0) {
        return max === null && flags.dotStarCounts && matchesAny(item, flags);
      }

      // PCRE2 passes only over the first branch of a group repeated 0 times, and judges by
      // the second. Copied on purpose to match the server.
      const [first, second] = ERTS.regex.listBranches(item);

      const groupFlags =
        item.type === "optionGroup"
          ? ERTS.regex.applyOptionSetting(flags, item)
          : flags;

      return (
        second !== undefined &&
        isAnchored(second, nextBranchFlags(first, groupFlags))
      );
    }

    default:
      return false;
  }
}

// Returns true for a code unit that is a whole character.
function isSingleByte(codeUnit, {unicode}) {
  return codeUnit !== null && (codeUnit >> 2 < 0x80 || !unicode);
}

// Returns the character that PCRE2 looks for in a text before it tries a match, or null when
// there's none or only a part of one is known.
function keptCharacter(required, isPatternAnchored, settings, found) {
  if (required === null || (isPatternAnchored && !(required & AFTER_REPEAT))) {
    return null;
  }

  const byte = required >> 2;

  if (isSingleByte(required, settings)) {
    return {codePoint: byte, isCaseless: (required & CASELESS) !== 0};
  }

  // It's the last byte of a character that takes more than one. PCRE2 has none for a
  // caseless one.
  const lastLong = found?.lastLong ?? null;

  return lastLong !== null &&
    ERTS.utf8Encoder.encode(String.fromCodePoint(lastLong)).at(-1) === byte
    ? {codePoint: lastLong, isCaseless: false}
    : null;
}

// Returns true for an item that PCRE2 compiles like a dot with dotall. One is \C without
// unicode.
function matchesAny(item, flags) {
  return item.type === "singleByte"
    ? !flags.unicode
    : describeItem(item, flags)?.type === "a";
}

// Returns the flags in effect after the branch, since an option setting in a branch also
// applies to the branches after it.
function nextBranchFlags(branch, flags) {
  return ERTS.regex
    .listItems(branch)
    .filter(({type}) => type === "optionSetting")
    .reduce(ERTS.regex.applyOptionSetting, flags);
}

// Returns the given tree, with a start option in front that holds the last character
// that every match has, when knowing it can save work or change the answer. The engine
// then doesn't search a text that has no such character, which for \w+@ would take time
// quadratic to the text's length.
//
// Only a character after a repeat that can vary in length counts, since without one a
// search that finds nothing usually ends soon anyway. A risky pattern doesn't need the
// repeat, unless it's anchored, where PCRE2 wants one too.
//
// It's like PCRE2's required code unit, one of its start optimizations. But PCRE2 keeps
// none for a caseless character above U+007F in UTF mode, or a caseless k or s in UTF
// mode or with :ucp. In a text without one it can go on until the match limit. So a risky
// pattern, see putRiskyLength(), gets the character that PCRE2 keeps, to give the server's
// answer. The other one goes in under a name of its own, for the texts too short to reach
// the limit.
//
// When PCRE2 also knows the first byte of every match, it looks for the character only after
// that byte, so "(?:[^"]+)*" can't match in a text with one quote. Of a longer first
// character it passes over only one byte, and then finds the character itself. And in a
// pattern that can match only at the start of the text it doesn't look for the character when
// the text has 5,000 bytes or more. A risky pattern gets a start option for each of the two.
//
// A pattern with a verb is handled like a risky one, since a (*COMMIT) at a start that
// PCRE2 passes over would end the search. It's marked as one that can match only at the start of
// the text also without a needed character: after a verb gives up a start, a later one could match.
// When every branch starts with ^ or .*, and PCRE2 knows no first byte, it tries only the
// first start and the ones after a newline, so .*?(*THEN)b doesn't match in "ab". Such a pattern
// gets the skipsStartInsideLine option. When PCRE2 knows no first byte and the pattern has a
// positive lookahead, the requiredByte option has the byte that it compares with the one that the
// lookahead asks for, see knownCodeUnits(). It uses that one only when the two differ.
//
// Any other pattern gets none of this, so when it's run with a match limit, the
// client can find no match where the server gives a limit error, or the other way round.
//
// It's worked out here so that the engine, which more pages download, only reads it.
// The option's name tells whether the case variants count too. The engine adds them,
// since they depend on the browser's Unicode version. No verb has these names. The
// settings are the ones in effect, after the pattern's start options.
//
// WARNING: must give the same tree as Hologram.Regex.NeededCharacter.put/3.
export function putNeededCharacter(ast, opts, settings) {
  const items = ERTS.regex.listItems(ast);
  const found = findCharacter(ast, opts);

  const hasAnyVerb = hasVerb(ast);

  // Tells whether the character has to be the one that PCRE2 keeps
  const isExact =
    hasAnyVerb ||
    items.some(
      ({name, type}) => type === "startOption" && name === "riskyLength",
    );

  const foundAfterRepeat = found?.isAfterRepeat ? found : null;
  const startOptions = [];

  const addOption = (name, value) =>
    startOptions.push({type: "startOption", name, value});

  let kept = foundAfterRepeat;

  if (isExact) {
    const {first, required, requiredByte} = knownCodeUnits(ast, opts, settings);

    const isAnchoredByItself = isAnchored(ast, {
      ...startFlags(opts, settings),
      ...dotStarRules(ast),
      dotall: opts.dotall === true,
    });

    kept = keptCharacter(
      required,
      isAnchoredByItself || opts.anchored === true,
      settings,
      found,
    );

    if (
      hasAnyVerb &&
      !isAnchoredByItself &&
      first === null &&
      startsLines(ast, opts)
    ) {
      addOption("skipsStartInsideLine", null);
    }

    if (hasAnyVerb && first === null && requiredByte > 0) {
      addOption("requiredByte", requiredByte);
    }

    if ((kept !== null || hasAnyVerb) && isAnchoredByItself) {
      addOption("anchored", null);
    }

    if (kept !== null && isSingleByte(first, settings)) {
      addOption("neededAfterStart", null);
    }
  }

  if (kept !== null) {
    // Without unicode and ucp only ASCII letters have case variants on the server
    const isCaseless =
      kept.isCaseless &&
      (!isExact || kept.codePoint < 0x80 || settings.unicode || settings.ucp);

    addOption(
      isCaseless ? "neededCaselessCharacter" : "neededCharacter",
      kept.codePoint,
    );
  }

  if (
    foundAfterRepeat !== null &&
    (foundAfterRepeat.codePoint !== kept?.codePoint ||
      foundAfterRepeat.isCaseless !== kept.isCaseless)
  ) {
    addOption(
      foundAfterRepeat.isCaseless
        ? "shortNeededCaselessCharacter"
        : "shortNeededCharacter",
      foundAfterRepeat.codePoint,
    );
  }

  return startOptions.length === 0
    ? ast
    : {type: "concatenation", items: [...startOptions, ...items]};
}
