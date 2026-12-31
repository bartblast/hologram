/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {caseVariants} from "./regex_case_folding.mjs";
import {ERTS} from "./regex_deps.mjs";
import {NEWLINE_VERBS} from "./regex_newlines.mjs";

// What the ASCII option letters keep from ucp, as their second letters: the
// shorthands with D, S and W, the POSIX classes with P and the digit ones with T.
const ASCII_OPTION_KINDS = {a: "DPSTW", aP: "PT"};

// The options that an option letter stands for, when it's not only the one with its name.
const OPTIONS_OF_LETTERS = {
  a: ["aD", "aP", "aS", "aT", "aW"],
  aP: ["aP", "aT"],
  xx: ["x", "xx"],
};

// Returns a copy of the flags updated by an option setting's letters. The ones
// that the ASCII option letters keep from ucp are in ascii, which can be missing
// when there are none, and which (?^ doesn't reset. The x, J and n letters only
// affect parsing and are already handled by the parser. Only flags with letters, see
// startLetters(), keep the letters of all the options in effect.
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

  if (flags.letters !== undefined) {
    next.letters = applyOptionLetters(flags.letters, node);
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

  return hasBytes(subject, start, limit, isUnicode);
}

// Returns the last start up to which every match has a needed character after it, or
// null when there's no such character at or after the given position, so no match can
// start there or later. Without a known needed character it's Infinity.
//
// PCRE2 looks for the character only after the first byte of a match when it knows that
// one, see putNeededCharacter().
//
// In a long text the search for the character could take longer than the match, so PCRE2
// skips it when at least 5,000 bytes are left in an anchored run, and 5,000,000 in any
// other. The second limit counts only when the match limit can end the run. Without that
// a pattern like \w+@ could take hours.
//
// Of a longer character PCRE2 looks only for the last UTF-8 byte, which other characters can
// have too. So when the match limit can end the run, where the server can then give a limit
// error, a character with that byte is enough.
//
// hasLimit tells whether a match limit is given. The short needed character, which PCRE2
// doesn't look for, counts only without one and in a text too short to reach the default
// limit, since otherwise the server can give a limit error. A pattern without a risky length
// can't reach it.
export function neededCharacterPosition(
  settings,
  subject,
  position,
  {hasLimit, isAnchored, isUnicode},
) {
  const {
    neededAfterStart,
    neededByte,
    neededCharacter,
    riskyLength,
    shortNeededCharacter,
  } = settings;

  const canReachLimit = hasLimit || riskyLength !== undefined;
  let byteLimit = Infinity;

  if (isAnchored) byteLimit = 5000;
  else if (canReachLimit) byteLimit = 5000000;

  if (subject.length - position >= byteLimit) return Infinity;

  const isShort = !hasLimit && !(subject.length >= riskyLength);

  let lastStart = Infinity;

  for (const [regexp, skippedLength] of [
    [neededCharacter, neededAfterStart ? 1 : 0],
    [isShort ? shortNeededCharacter : undefined, 0],
  ]) {
    if (regexp === undefined) continue;

    regexp.lastIndex = position + skippedLength;

    const match = regexp.exec(subject);

    // The bytes are counted only here, since that takes longer than the search
    if (match === null) {
      if (hasBytes(subject, position, byteLimit, isUnicode)) return Infinity;

      // The short needed character isn't used here, so this is the only one
      return isUnicode && !isShort && canReachLimit && neededByte !== undefined
        ? lastStartBeforeByte(subject, position, neededByte, neededAfterStart)
        : null;
    }

    lastStart = Math.min(lastStart, match.index - skippedLength);
  }

  return lastStart;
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

// Returns true when the text has at least the given number of bytes from the position on.
// A UTF-16 unit takes 1 to 3 bytes. Without unicode each character is one byte. The position
// can be inside a character, see regex_torn_positions.mjs.
function hasBytes(subject, position, count, isUnicode) {
  const characterStart = Math.floor(position);
  const takenByteCount = (position - characterStart) * 4;
  const wholeCount = count + takenByteCount;
  const length = subject.length - characterStart;

  return (
    length >= wholeCount ||
    (isUnicode &&
      length * 3 >= wholeCount &&
      ERTS.utf8Encoder.encode(subject.slice(characterStart)).length >=
        wholeCount)
  );
}

// Returns the last start that has the given UTF-8 continuation byte after it, or null when the
// byte isn't there at or after the given position. When isAfterStart is true, the byte that a
// match starts with doesn't count. It searches from the end, so that a run needs it at most twice.
// Positions inside a character are described in regex_torn_positions.mjs.
function lastStartBeforeByte(subject, position, byte, isAfterStart) {
  const skippedLength = isAfterStart ? 0.25 : 0;

  for (let index = subject.length - 1; index >= Math.floor(position); index--) {
    let codePoint = subject.charCodeAt(index);

    if (codePoint < 0x80) continue;

    // The low half of a surrogate pair
    if (codePoint >= 0xdc00 && codePoint <= 0xdfff && index > 0) {
      index--;
      codePoint = subject.codePointAt(index);
    }

    let byteIndex = 1;
    if (codePoint >= 0x800) byteIndex = 2;
    if (codePoint >= 0x10000) byteIndex = 3;

    for (let rest = codePoint; byteIndex > 0; byteIndex--, rest >>= 6) {
      const start = index + byteIndex * 0.25 - skippedLength;

      if ((0x80 | (rest & 0x3f)) === byte && start >= position) return start;
    }
  }

  return null;
}

// Returns what a parsed pattern's start-of-pattern option verbs set, each
// field left out when no verb sets it: anchored is true when a pattern can match only at
// the start of the text (see putNeededCharacter()), newline and bsr_anycrlf hold the last
// verb's value and beat the matching compile option, unicode is true when a
// UTF verb is present, ucp is true when a UCP verb is, skipsStartInsideCrlf is
// true when the parser put it there and so is skipsLfAfterSkip, which matters only
// to the interpreter (see putCrlfStarts() for both), laterCharacter is a
// regexp for what has to come after the first character of a match (see
// putLaterCharacter()), skipsTornStart is true when the parser found that PCRE2
// skips the starts inside a character (see putTornStarts()), skipsStartInsideLine is true
// when PCRE2 tries only the first start and the ones after a newline, which matters only to
// the interpreter (see putNeededCharacter()), minLength is the
// least number of characters that PCRE2 finds a match to have (see
// putMinimumLength()), neededAfterStart is true when PCRE2 looks for the needed character
// only after the first one of a match, neededByte is the last UTF-8 byte of the needed
// character when that takes more than one and its case matters, neededCharacter is a regexp
// for the character that the parser found in every match (see putNeededCharacter()),
// noStartOptimize is true
// when a NO_START_OPT verb is present, requiredByte is the byte that PCRE2 compares with the
// one that a lookahead at the start asks for, given only for a pattern with a verb (see
// knownCodeUnits()), riskyLength is the length of the shortest
// text on which a match could exceed the default match limit (see putRiskyLength()),
// shortNeededCharacter is like neededCharacter, but only for texts below that length, if any,
// and matchLimit and matchLimitRecursion hold the lowest value among their verbs.
// The limits matter only to the interpreter, which takes the lower of a limit verb
// and the run limit, and uses a limit verb in place of the default when no run
// limit is given.
export function startOptionSettings(ast) {
  const settings = {};

  for (const item of startOptions(ast)) {
    if (NEWLINE_VERBS[item.name] !== undefined) {
      settings.newline = NEWLINE_VERBS[item.name];
    } else if (item.name === "anchored") {
      settings.anchored = true;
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
    } else if (item.name === "neededAfterStart") {
      settings.neededAfterStart = true;
    } else if (item.name === "neededCaselessCharacter") {
      settings.neededCharacter = characterRegexp(item.value, true);
    } else if (item.name === "neededCharacter") {
      settings.neededCharacter = characterRegexp(item.value, false);

      if (item.value >= 0x80) settings.neededByte = 0x80 | (item.value & 0x3f);
    } else if (item.name === "NO_START_OPT") {
      settings.noStartOptimize = true;
    } else if (item.name === "NOTEMPTY") {
      settings.notempty = true;
    } else if (item.name === "NOTEMPTY_ATSTART") {
      settings.notemptyAtStart = true;
    } else if (item.name === "requiredByte") {
      settings.requiredByte = item.value;
    } else if (item.name === "riskyLength") {
      settings.riskyLength = item.value;
    } else if (item.name === "shortNeededCaselessCharacter") {
      settings.shortNeededCharacter = characterRegexp(item.value, true);
    } else if (item.name === "shortNeededCharacter") {
      settings.shortNeededCharacter = characterRegexp(item.value, false);
    } else if (item.name === "skipsLfAfterSkip") {
      settings.skipsLfAfterSkip = true;
    } else if (item.name === "skipsStartInsideCrlf") {
      settings.skipsStartInsideCrlf = true;
    } else if (item.name === "skipsStartInsideLine") {
      settings.skipsStartInsideLine = true;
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
