/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {caseVariants} from "./regex_case_folding.mjs";
import {ERTS} from "./regex_deps.mjs";
import {NEWLINE_VERBS} from "./regex_newlines.mjs";

// What the ASCII option letters keep from ucp, as their second letters: the
// shorthands with D, S and W, the POSIX classes with P and the digit ones with T.
const ASCII_OPTION_KINDS = {a: "DPSTW", aP: "PT"};

// Returns a copy of the flags updated by an option setting's letters. The ones
// that the ASCII option letters keep from ucp are in ascii, which can be missing
// when there are none, and which (?^ doesn't reset. The x, J and n letters only
// affect parsing and are already handled by the parser.
export function applyOptionSetting(flags, node) {
  const next = {...flags};

  // (?^ resets i, m, n, s and x to their defaults
  if (node.reset) {
    next.caseless = false;
    next.dotall = false;
    next.multiline = false;
  }

  if (node.set.includes("i")) next.caseless = true;
  if (node.set.includes("m")) next.multiline = true;
  if (node.set.includes("s")) next.dotall = true;
  if (node.set.includes("U")) next.ungreedy = true;

  if (node.unset.includes("i")) next.caseless = false;
  if (node.unset.includes("m")) next.multiline = false;
  if (node.unset.includes("s")) next.dotall = false;
  if (node.unset.includes("U")) next.ungreedy = false;

  // This also runs during a match, so the letters are read only when there are any
  if (node.set.includes("a") || node.unset.includes("a")) {
    const set = asciiKinds(node.set);
    const unset = asciiKinds(node.unset);

    next.ascii = [...(flags.ascii ?? []), ...set].filter(
      (kind) => !unset.includes(kind),
    );
  }

  return next;
}

// Returns whether the server finds a match that starts at the given position. It
// misses one when the letter that putLaterCharacter() found doesn't come again
// after the start. PCRE2 looks for it only when fewer than 5,000 bytes are left
// in an anchored run, and 5,000,000 in any other.
//
// TODO: remove once an OTP release has the fix for
// https://github.com/PCRE2Project/pcre2/issues/1216.
export function isFoundByServer(
  {laterCharacter},
  subject,
  start,
  isAnchored,
  isUnicode,
) {
  if (laterCharacter === undefined) return true;

  const limit = isAnchored ? 5000 : 5000000;

  // A character takes at least as many bytes as it has UTF-16 units
  if (subject.length - start >= limit) return true;

  laterCharacter.lastIndex = start + 1;
  if (laterCharacter.test(subject)) return true;

  // Without unicode each character of the subject is one byte
  return (
    isUnicode && ERTS.utf8Encoder.encode(subject.slice(start)).length >= limit
  );
}

// Returns the first position at or after the given one with a character that every
// match needs, or null when there is none, so no match can start there or later.
// Without a known needed character it's Infinity.
//
// An anchored run tries only one start, so in a long text the search for the
// character could take longer than the match. PCRE2 has the same limit.
export function neededCharacterPosition(
  settings,
  subject,
  position,
  isAnchored,
) {
  const {neededCharacter} = settings;

  if (
    neededCharacter === undefined ||
    (isAnchored && subject.length - position >= 5000)
  ) {
    return Infinity;
  }

  neededCharacter.lastIndex = position;

  return neededCharacter.exec(subject)?.index ?? null;
}

function asciiKinds(letters) {
  return (letters.match(/a[DPSTW]?/g) ?? []).flatMap((option) => [
    ...(ASCII_OPTION_KINDS[option] ?? option[1]),
  ]);
}

// Returns a regexp that finds the character. For a caseless one it has the case
// variants that the interpreter knows, and the i flag for the ones that the
// browser knows, so that neither engine can match a character it doesn't find.
function characterRegexp(codePoint, isCaseless) {
  const codePoints = [
    codePoint,
    ...(isCaseless ? caseVariants(codePoint) : []),
  ];
  const items = codePoints.map((item) => `\\u{${item.toString(16)}}`);

  return new RegExp(`[${items.join("")}]`, isCaseless ? "giu" : "gu");
}

// Returns what a parsed pattern's start-of-pattern option verbs set, each
// field left out when no verb sets it: newline and bsr_anycrlf hold the last
// verb's value and beat the matching compile option, unicode is true when a
// UTF verb is present, ucp is true when a UCP verb is, skipsStartInsideCrlf is
// true when the parser put it there and so is skipsLfAfterSkip, which matters only
// to the interpreter (see putCrlfStarts() for both), laterCharacter is a
// regexp for what has to come after the first character of a match (see
// putLaterCharacter()), skipsTornStart is true when the parser found that PCRE2
// skips the starts inside a character (see putTornStarts()), minLength is the
// least number of characters that PCRE2 finds a match to have (see
// putMinimumLength()), neededCharacter is a regexp for the character that the
// parser found in every match (see putNeededCharacter()), noStartOptimize is true
// when a NO_START_OPT verb is present, and matchLimit and
// matchLimitRecursion hold the lowest value among their verbs. The limits matter
// only to the interpreter, which takes the lower of a limit verb and the run
// limit, and uses a limit verb in place of the default when no run limit is given.
export function startOptionSettings(ast) {
  const settings = {};

  for (const item of startOptions(ast)) {
    if (NEWLINE_VERBS[item.name] !== undefined) {
      settings.newline = NEWLINE_VERBS[item.name];
    } else if (item.name === "BSR_ANYCRLF") {
      settings.bsr_anycrlf = true;
    } else if (item.name === "BSR_UNICODE") {
      settings.bsr_anycrlf = false;
    } else if (item.name === "laterAnyCharacter") {
      settings.laterCharacter = /[^]/g;
    } else if (item.name === "laterCaselessCharacter") {
      settings.laterCharacter = characterRegexp(item.value, true);
    } else if (item.name === "laterCharacter") {
      settings.laterCharacter = characterRegexp(item.value, false);
    } else if (item.name === "LIMIT_DEPTH" || item.name === "LIMIT_RECURSION") {
      // LIMIT_RECURSION is the obsolete PCRE2 synonym of LIMIT_DEPTH
      settings.matchLimitRecursion = Math.min(
        settings.matchLimitRecursion ?? Infinity,
        item.value,
      );
    } else if (item.name === "LIMIT_MATCH") {
      settings.matchLimit = Math.min(
        settings.matchLimit ?? Infinity,
        item.value,
      );
    } else if (item.name === "minLength") {
      settings.minLength = item.value;
    } else if (item.name === "neededCaselessCharacter") {
      settings.neededCharacter = characterRegexp(item.value, true);
    } else if (item.name === "neededCharacter") {
      settings.neededCharacter = characterRegexp(item.value, false);
    } else if (item.name === "NO_START_OPT") {
      settings.noStartOptimize = true;
    } else if (item.name === "NOTEMPTY") {
      settings.notempty = true;
    } else if (item.name === "NOTEMPTY_ATSTART") {
      settings.notemptyAtStart = true;
    } else if (item.name === "skipsLfAfterSkip") {
      settings.skipsLfAfterSkip = true;
    } else if (item.name === "skipsStartInsideCrlf") {
      settings.skipsStartInsideCrlf = true;
    } else if (item.name === "skipsTornStart") {
      settings.skipsTornStart = true;
    } else if (item.name === "UCP") {
      settings.ucp = true;
    } else if (item.name === "UTF" || item.name === "UTF8") {
      settings.unicode = true;
    }
  }

  return settings;
}

// Yields the leading start-option items of a parsed pattern.
export function* startOptions(ast) {
  if (ast.type !== "concatenation") return;

  for (const item of ast.items) {
    if (item.type !== "startOption") return;

    yield item;
  }
}
