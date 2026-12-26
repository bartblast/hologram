/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import RegexAnalyzer, {
  resolveGroupNumbers,
  walkAst,
} from "./regex_analyzer.mjs";

import {caseVariants} from "./regex_case_folding.mjs";

import {
  codePointInRanges,
  isWordCodePoint,
  POSIX_SETS,
  SHORTHAND_SETS,
} from "./regex_char_sets.mjs";

import {ERTS} from "./regex_deps.mjs";

import {
  newlineLengthAt,
  NEWLINE_PAIR_CONVENTIONS,
  NEWLINE_SEQUENCE_SINGLES,
  NEWLINE_SINGLES,
} from "./regex_newlines.mjs";

import {applyOptionSetting, startOptionSettings} from "./regex_options.mjs";

import {
  byteAt,
  characterEnd,
  isTorn,
  nextBytePosition,
  previousCharacterStart,
} from "./regex_torn_positions.mjs";

import {unicodePropertyAtoms} from "./regex_unicode_properties.mjs";

// The AST nodes that PCRE2 repeats without a group when a quantifier follows.
const SINGLE_CHARACTER_TYPES = new Set([
  "class",
  "dot",
  "graphemeCluster",
  "literal",
  "newlineSequence",
  "notNewline",
  "shorthand",
  "singleByte",
  "unicodeProperty",
]);

// Caches of Unicode property name → predicate over a char, one per caseless
// flag value.
const propertyMatchers = {caseless: new Map(), caseSensitive: new Map()};

// Signals thrown by backtracking control verbs. They unwind the normal
// backtracking and are caught at match, subroutine, lookaround or
// alternation boundaries.
class AcceptSignal {
  constructor(position) {
    this.position = position;
  }
}

class CommitSignal {}

// Thrown when a match limit is exceeded, with the limit's name as Erlang
// reports it. The whole match ends, reporting no match or the limit.
class LimitSignal {
  constructor(limit) {
    this.limit = limit;
  }
}

class PruneSignal {}

class SkipSignal {
  constructor(position) {
    this.position = position;
  }
}

class ThenSignal {}

export default class RegexInterpreter {
  // Builds the subroutine call table: group number → group node, with 0
  // mapping to the whole pattern. The first definition wins for numbers
  // repeated in branch reset groups.
  static buildSubroutineTable(ast) {
    const table = new Map([[0, ast]]);

    $.#collectSubroutines(ast, table);

    return table;
  }

  // Matches a parsed pattern against a subject string, scanning forward from
  // the start position. Returns {start, end, captures} of the first match,
  // or null. captures[n] holds {start, end} of group n, or null when the
  // group didn't participate (index 0 is unused).
  //
  // opts.maxStartPosition bounds the scan: positions past it are not
  // attempted. notbol and noteol make the subject boundaries not count as
  // line boundaries, and notempty/notemptyAtStart reject empty matches
  // (everywhere or at the start position only) during backtracking, so a
  // longer match at the same position can still be found.
  //
  // opts.subjectCache holds data derived from the subject alone, so calls on
  // the same subject can share it instead of each deriving it again. It is
  // {graphemeSegments: null} to start, filled in when first needed.
  //
  // opts.groupMap, opts.startOptionSettings and opts.subroutines hold data
  // derived from the pattern alone, built here when not given, so a caller
  // that matches one pattern many times can build them once.
  //
  // An exceeded match limit returns null, or {limitError} with the limit's
  // name ("match_limit" or "match_limit_recursion") when opts.reportErrors
  // is true. A recursion loop always returns null, as PCRE has a separate
  // error for it, which Erlang reports as no match.
  //
  // A match that starts before the start position or after its own end returns
  // {internalError: true}, as PCRE2 fails on it. A repeat after \C can give back
  // the start of the character it started inside of, which moves the end or a \K
  // back, and \K can run inside a lookaround through a group call.
  //
  // Matching uses continuation-passing style: each node matcher calls the
  // continuation with the position after itself, and returning false makes
  // the caller backtrack to its next alternative.
  static match(ast, subject, opts = {}) {
    const groupMap = opts.groupMap ?? RegexAnalyzer.buildGroupMap(ast);
    const groupCount = groupMap.count;

    const limitResult = (limit) =>
      opts.reportErrors === true && !$.#isInRecursionLoop(state)
        ? {limitError: limit}
        : null;

    const settings = opts.startOptionSettings ?? startOptionSettings(ast);
    const startPosition = opts.startPosition ?? 0;

    const maxStartPosition = Math.min(
      subject.length,
      opts.maxStartPosition ?? Infinity,
    );

    const state = {
      bsrAnycrlf: (settings.bsr_anycrlf ?? opts.bsr_anycrlf) === true,
      callStack: [],
      captures: [],
      caseless: opts.caseless === true,
      dollarEndonly: opts.dollar_endonly === true,
      dotall: opts.dotall === true,
      groupNames: groupMap.names,
      marks: [],
      matchLimit: $.#effectiveLimit(opts.matchLimit, settings.matchLimit),
      matchLimitRecursion: $.#effectiveLimit(
        opts.matchLimitRecursion,
        settings.matchLimitRecursion,
      ),
      multiline: opts.multiline === true,
      newline: settings.newline ?? opts.newline ?? "lf",
      notbol: opts.notbol === true,
      noteol: opts.noteol === true,
      openGroups: [],
      // The last start of each lookbehind branch, see #matchLookbehind()
      lookbehindStarts: new Map(),
      // Mutable scalars boxed to stay shared by reference when option
      // settings copy the state, like the capture and mark containers
      shared: {depth: 0, reportedStart: null, steps: 0},
      startOffset: startPosition,
      subject: subject,
      subjectCache: opts.subjectCache ?? {graphemeSegments: null},
      subroutines: opts.subroutines ?? $.buildSubroutineTable(ast),
      ucp: opts.ucp === true || settings.ucp === true,
      ungreedy: opts.ungreedy === true,
      unicode: opts.unicode === true || settings.unicode === true,
    };

    let start = startPosition;

    while (start <= maxStartPosition) {
      state.captures = [];
      state.marks = [];
      state.openGroups = [];
      state.shared.reportedStart = null;

      // An empty match is one whose reported region has zero length. The start
      // that notemptyAtStart looks at is the reported one too, so with \K an
      // attempt from the start position can still match empty further on.
      const isRejected = (position) => {
        const reportedStart = state.shared.reportedStart ?? start;

        return (
          position === reportedStart &&
          (opts.notempty === true ||
            (opts.notemptyAtStart === true && reportedStart === startPosition))
        );
      };

      let matched = false;
      let matchEnd = null;
      let skipTo = null;

      try {
        matched = $.#matchNode(ast, state, start, (position) => {
          if (isRejected(position)) return false;

          matchEnd = position;
          return true;
        });
      } catch (signal) {
        if (signal instanceof AcceptSignal) {
          if (!isRejected(signal.position)) {
            matched = true;
            matchEnd = signal.position;
          }
        } else if (signal instanceof CommitSignal) {
          // (*COMMIT) abandons the whole match
          return null;
        } else if (signal instanceof SkipSignal) {
          skipTo = signal.position;
        } else if (
          signal instanceof PruneSignal ||
          signal instanceof ThenSignal
        ) {
          // The attempt at this start position is abandoned
        } else if (signal instanceof LimitSignal) {
          return limitResult(signal.limit);
        } else if (signal instanceof RangeError) {
          // The continuation-passing depth exceeded the JS stack, which is
          // treated as an exceeded match limit
          return limitResult("match_limit");
        } else {
          throw signal;
        }
      }

      if (matched) {
        const captures = [null];

        for (let number = 1; number <= groupCount; number++) {
          captures.push(state.captures[number] ?? null);
        }

        const reportedStart = state.shared.reportedStart ?? start;

        if (reportedStart < startPosition || reportedStart > matchEnd) {
          return {internalError: true};
        }

        return {
          start: reportedStart,
          end: matchEnd,
          captures: captures,
        };
      }

      // Anchored matching attempts only the start position
      if (opts.anchored === true) return null;

      if (skipTo !== null && skipTo > start) {
        start = skipTo;
      } else {
        start =
          state.unicode && start < subject.length
            ? characterEnd(subject, start)
            : start + 1;
      }
    }

    return null;
  }

  // Returns true when the server's PCRE2 version meets a VERSION condition
  static versionHolds(condition) {
    // The server's version, like "10.48 2026-08-31".
    const [major, minor] = ERTS.pcre2Version
      .split(".", 2)
      .map((part) => parseInt(part, 10));

    if (condition.gte) {
      return (
        major > condition.major ||
        (major === condition.major && minor >= condition.minor)
      );
    }

    return major === condition.major && minor === condition.minor;
  }

  // Returns true when a newline sequence ends right before the position,
  // never matching between the CR and LF of a CRLF pair.
  static #afterNewline(state, position) {
    if (position === 0) return false;

    // Inside a character, it's the whole character that counts
    const previous = state.subject.charCodeAt(Math.ceil(position) - 1);

    if (state.newline === "crlf") {
      return (
        position >= 2 &&
        previous === 0x0a &&
        state.subject.charCodeAt(position - 2) === 0x0d
      );
    }

    if (!NEWLINE_SINGLES[state.newline].includes(previous)) return false;

    // A CR directly followed by LF is the start of a pair, so the position
    // after it is inside the newline
    if (
      previous === 0x0d &&
      NEWLINE_PAIR_CONVENTIONS.has(state.newline) &&
      state.subject.charCodeAt(position) === 0x0a
    ) {
      return false;
    }

    return true;
  }

  static #classItemsMatch(items, codePoint, caseless) {
    for (const item of items) {
      switch (item.type) {
        case "literal":
          if (codePoint === item.codePoint) return true;
          break;

        case "posixClass":
          if (
            codePointInRanges(POSIX_SETS[item.name], codePoint) !== item.negated
          ) {
            return true;
          }
          break;

        case "range":
          if (codePoint >= item.from && codePoint <= item.to) return true;
          break;

        case "shorthand":
          if (
            codePointInRanges(SHORTHAND_SETS[item.letter], codePoint) !==
            item.negated
          ) {
            return true;
          }
          break;

        case "unicodeProperty":
          if (
            $.#unicodePropertyMatches(item.name, codePoint, caseless) !==
            item.negated
          ) {
            return true;
          }
          break;

        default:
          throw new Error(
            `unsupported class member for interpretation: ${item.type}`,
          );
      }
    }

    return false;
  }

  static #classMatches(node, codePoint, state) {
    if ($.#classItemsMatch(node.items, codePoint, state.caseless)) return true;

    if (state.caseless) {
      // PCRE2 caseless classes fold literal and range members, while
      // shorthand, POSIX and property members stay fold-free type checks
      const foldableItems = node.items.filter(
        (item) => item.type === "literal" || item.type === "range",
      );

      for (const variant of caseVariants(codePoint)) {
        if ($.#classItemsMatch(foldableItems, variant, state.caseless)) {
          return true;
        }
      }
    }

    return false;
  }

  // Returns true when PCRE2 compiles the class like (?s). because it matches
  // every character. Above U+00FF only Any counts among the properties, and with
  // ucp most shorthands and POSIX classes are properties too.
  static #classMatchesEverything(node, state) {
    const {items, negated} = node;

    const isAny = (item) =>
      item.type === "unicodeProperty" && item.name === "Any";

    if (negated) return items.every((item) => isAny(item) && item.negated);

    if (items.some((item) => isAny(item) && !item.negated)) return true;

    for (let codePoint = 0; codePoint <= 0xff; codePoint++) {
      if (!$.#classMatches(node, codePoint, state)) return false;
    }

    const listed = items.filter(
      (item) =>
        item.type !== "unicodeProperty" &&
        !(
          state.ucp &&
          (["d", "s", "w"].includes(item.letter) ||
            (item.type === "posixClass" &&
              item.name !== "ascii" &&
              item.name !== "blank"))
        ),
    );

    const ranges = listed.flatMap((item) => {
      if (item.type === "literal") return [[item.codePoint, item.codePoint]];
      if (item.type === "range") return [[item.from, item.to]];

      const set =
        item.type === "shorthand"
          ? SHORTHAND_SETS[item.letter]
          : POSIX_SETS[item.name];

      // A negated set covers what is before, between and after its ranges
      return item.negated
        ? [...set, [Infinity]].map(([from], index) => [
            index === 0 ? 0 : set[index - 1][1] + 1,
            from - 1,
          ])
        : set;
    });

    for (let codePoint = 0x100; codePoint <= 0x10ffff; codePoint++) {
      const range = ranges.find(
        ([from, to]) => from <= codePoint && codePoint <= to,
      );

      if (range !== undefined) {
        codePoint = range[1];
      } else if (!$.#classMatches({items: listed}, codePoint, state)) {
        // A caseless class can also match what its ranges leave out
        return false;
      }
    }

    return true;
  }

  // Caseless equality follows Unicode simple case folding, which matches
  // both the PCRE2 caseless sets and the native JS /iu path, for literals
  // and backreferences alike.
  static #codePointsEqual(expected, actual, state) {
    if (expected === actual) return true;

    if (!state.caseless) return false;

    return caseVariants(actual).includes(expected);
  }

  static #collectSubroutines(node, table) {
    walkAst(node, (visited) => {
      if (visited.type === "group" && !table.has(visited.number)) {
        table.set(visited.number, visited);
      }
    });
  }

  // Evaluates a conditional's condition at the given position.
  static #conditionHolds(condition, state, position) {
    switch (condition.kind) {
      case "assertion":
        return $.#matchNode(condition.assertion, state, position, () => true);

      // A DEFINE condition is never true, its content is only callable
      case "define":
        return false;

      case "group": {
        const numbers = resolveGroupNumbers(condition, state.groupNames);

        return numbers.some(
          (number) =>
            state.captures[number] !== undefined &&
            state.captures[number] !== null,
        );
      }

      case "recursion": {
        if (condition.number === null && condition.name === null) {
          return state.callStack.length > 0;
        }

        return resolveGroupNumbers(condition, state.groupNames).includes(
          state.callStack.at(-1)?.number,
        );
      }

      case "version":
        return $.versionHolds(condition);

      default:
        throw new Error(
          `unsupported condition for interpretation: ${condition.kind}`,
        );
    }
  }

  // Returns the lower of a run limit and a start limit verb's value, either
  // possibly undefined, or the default limit when neither is set.
  static #effectiveLimit(runLimit, verbLimit) {
    if (runLimit === undefined && verbLimit === undefined) return 10_000_000;

    return Math.min(runLimit ?? Infinity, verbLimit ?? Infinity);
  }

  // Returns true at the subject end, or right before a newline sequence that
  // ends the subject.
  static #endsBeforeFinalNewline(state, position) {
    if (position === state.subject.length) return true;

    // PCRE2 takes the byte 0x85 inside a character for a two-byte newline
    if (isTorn(position)) {
      const nextPosition = nextBytePosition(state.subject, position);

      return (
        $.#isAtNewline(state, position) &&
        nextPosition < state.subject.length &&
        nextBytePosition(state.subject, nextPosition) === state.subject.length
      );
    }

    const newlineLength = newlineLengthAt(
      state.newline,
      state.subject,
      position,
    );

    return (
      newlineLength > 0 && position + newlineLength === state.subject.length
    );
  }

  // Returns the grapheme segments of the subject, kept per subject, since
  // finding the segment at a position in a fresh split walks the subject from
  // the start.
  static #graphemeSegments(state) {
    state.subjectCache.graphemeSegments ??= ERTS.graphemeSegmenter.segment(
      state.subject,
    );

    return state.subjectCache.graphemeSegments;
  }

  // Returns true when a newline sequence starts at the position. Inside a
  // character it's the byte's value that counts.
  static #isAtNewline(state, position) {
    return isTorn(position)
      ? NEWLINE_SINGLES[state.newline].includes(byteAt(state.subject, position))
      : newlineLengthAt(state.newline, state.subject, position) > 0;
  }

  // Returns true for verb signals that a lookaround or subroutine boundary
  // confines: the attempt inside the boundary just fails.
  static #isConfinableVerbSignal(signal) {
    return (
      signal instanceof CommitSignal ||
      signal instanceof PruneSignal ||
      signal instanceof SkipSignal ||
      signal instanceof ThenSignal
    );
  }

  // Returns true when an open subroutine call repeats the closest open call
  // to the same group without moving the position, which never ends.
  static #isInRecursionLoop(state) {
    const lastPositions = new Map();

    for (const {number, position} of state.callStack) {
      if (lastPositions.get(number) === position) return true;

      lastPositions.set(number, position);
    }

    return false;
  }

  // Returns true for a class that PCRE2 compiles like the one character in it.
  static #isOneCharacterClass(node) {
    const [item] = node.items;

    return (
      node.items.length === 1 &&
      !node.negated &&
      (item.type === "literal" ||
        (item.type === "range" && item.from === item.to))
    );
  }

  static #matchAnchor(node, state, position, continuation) {
    let holds;

    switch (node.kind) {
      case "lineStart":
        holds =
          (position === 0 && !state.notbol) ||
          (state.multiline && $.#afterNewline(state, position));
        break;

      case "lineEnd":
        if (state.multiline) {
          holds =
            (position === state.subject.length && !state.noteol) ||
            $.#isAtNewline(state, position);
        } else if (state.dollarEndonly) {
          holds = position === state.subject.length && !state.noteol;
        } else {
          holds = !state.noteol && $.#endsBeforeFinalNewline(state, position);
        }
        break;

      case "matchStart":
        holds = position === state.startOffset;
        break;

      case "nonWordBoundary":
      case "wordBoundary": {
        const beforeIsWord =
          position > 0 &&
          isWordCodePoint(state.subject.charCodeAt(Math.ceil(position) - 1));

        const atCodePoint = $.#subjectCodePointAt(state, position);
        const atIsWord = atCodePoint !== null && isWordCodePoint(atCodePoint);

        holds = (beforeIsWord !== atIsWord) === (node.kind === "wordBoundary");
        break;
      }

      case "subjectEnd":
        holds = position === state.subject.length;
        break;

      case "subjectEndBeforeFinalNewline":
        holds = $.#endsBeforeFinalNewline(state, position);
        break;

      case "subjectStart":
        holds = position === 0;
        break;

      default:
        throw new Error(`unsupported anchor for interpretation: ${node.kind}`);
    }

    return holds && continuation(position);
  }

  // Runs a matcher once and locks its first match in: the match is never
  // backtracked into, and captures and a \K start set inside are rolled back
  // when the continuation fails. The matcher receives the continuation to call
  // with its end position.
  static #matchAtomically(matcher, state, continuation) {
    const savedCaptures = $.#saveCaptures(state);
    const savedReportedStart = state.shared.reportedStart;
    let lockedPosition = null;

    const found = matcher((endPosition) => {
      lockedPosition = endPosition;
      return true;
    });

    if (!found) return false;

    if (continuation(lockedPosition)) return true;

    $.#restoreCaptures(state, savedCaptures);
    state.shared.reportedStart = savedReportedStart;

    return false;
  }

  // Tries the branches of an alternation in order. The matcher receives a branch,
  // the state it runs with and its index.
  static #matchBranches(branches, state, matcher) {
    let branchState = state;

    for (const [index, branch] of branches.entries()) {
      try {
        if (matcher(branch, branchState, index)) return true;
      } catch (signal) {
        // (*THEN) skips to the next branch of the innermost alternation
        if (!(signal instanceof ThenSignal)) throw signal;
      }

      // Option settings leak lexically into subsequent branches, matching PCRE2
      // behavior
      branchState = $.#stateAfterBranchOptions(branch, branchState);
    }

    return false;
  }

  // Matches the UTF-8 bytes of a capture at the given position. Returns the end
  // position, or null without a match.
  static #matchCapturedBytes(state, capture, position) {
    const subject = state.subject;
    let capturePosition = capture.start;
    let subjectPosition = position;

    // A repeat that gives back a character that its start is inside of can end
    // a group before the group's start
    if (capture.end < capture.start) return null;

    while (capturePosition < capture.end) {
      if (
        subjectPosition >= subject.length ||
        byteAt(subject, capturePosition) !== byteAt(subject, subjectPosition)
      ) {
        return null;
      }

      capturePosition = nextBytePosition(subject, capturePosition);
      subjectPosition = nextBytePosition(subject, subjectPosition);
    }

    return subjectPosition;
  }

  // Matches the text of a capture at the given position, honoring caseless
  // matching. Returns the end position, or null without a match.
  static #matchCapturedText(state, capture, position) {
    let capturePosition = capture.start;
    let subjectPosition = position;

    if (
      !state.caseless &&
      (isTorn(capture.start) || isTorn(capture.end) || isTorn(position))
    ) {
      return $.#matchCapturedBytes(state, capture, position);
    }

    while (capturePosition < capture.end) {
      const capturedCodePoint = $.#subjectCodePointAt(state, capturePosition);
      const subjectCodePoint = $.#subjectCodePointAt(state, subjectPosition);

      if (subjectCodePoint === null) return null;

      if (!$.#codePointsEqual(capturedCodePoint, subjectCodePoint, state)) {
        return null;
      }

      capturePosition = $.#nextPosition(state, capturePosition);
      subjectPosition = $.#nextPosition(state, subjectPosition);
    }

    return subjectPosition;
  }

  // Matches a lookaround assertion. All lookarounds are zero-width: the
  // continuation runs at the original position. Atomic lookarounds lock the
  // first internal match in, non-atomic ones retry internal alternatives
  // when the continuation fails.
  static #matchLookaround(node, state, position, continuation) {
    const assertionMatcher = (innerContinuation) => {
      if (node.direction === "ahead") {
        return $.#matchNode(node.content, state, position, innerContinuation);
      }

      return $.#matchLookbehind(node, state, position, innerContinuation);
    };

    // Verb signals act only within the assertion: (*ACCEPT) makes it
    // succeed, the other verbs make it fail
    const runConfined = (matcher) => {
      try {
        return {found: matcher()};
      } catch (signal) {
        if (signal instanceof AcceptSignal)
          return {accepted: true, found: true};

        if ($.#isConfinableVerbSignal(signal)) return {found: false};

        throw signal;
      }
    };

    const savedReportedStart = state.shared.reportedStart;

    if (node.negated) {
      // A negative assertion retains no captures and no \K start from its
      // content
      const savedCaptures = $.#saveCaptures(state);
      const {found} = runConfined(() => assertionMatcher(() => true));

      $.#restoreCaptures(state, savedCaptures);
      state.shared.reportedStart = savedReportedStart;

      return !found && continuation(position);
    }

    if (node.atomic) {
      const savedCaptures = $.#saveCaptures(state);

      const {accepted, found} = runConfined(() => assertionMatcher(() => true));

      // An assertion that (*ACCEPT) ends keeps its captures, but no \K start
      if (!found || accepted) state.shared.reportedStart = savedReportedStart;

      if (!found) return false;

      if (continuation(position)) return true;

      $.#restoreCaptures(state, savedCaptures);
      state.shared.reportedStart = savedReportedStart;

      return false;
    }

    // The rest of the pattern runs inside the assertion here, but its verbs
    // aren't the assertion's, so their signals pass through. Only (*THEN) makes
    // the assertion try its next branch or fail, matching PCRE2 behavior.
    let outerSignal = null;

    const result = runConfined(() =>
      assertionMatcher(() => {
        try {
          return continuation(position);
        } catch (signal) {
          if (!(signal instanceof ThenSignal)) outerSignal = signal;

          throw signal;
        }
      }),
    );

    if (outerSignal !== null) throw outerSignal;

    if (!result.found || result.accepted) {
      state.shared.reportedStart = savedReportedStart;
    }

    return result.accepted === true ? continuation(position) : result.found;
  }

  // Matches the content of a lookbehind. Each of its top-level branches goes
  // back by its own number of whole characters, and one of variable length tries
  // the longest first.
  static #matchLookbehind(node, state, position, continuation) {
    const {subject, unicode} = state;

    const branches =
      node.content.type === "alternation"
        ? node.content.branches
        : [node.content];

    return $.#matchBranches(branches, state, (branch, branchState, index) => {
      // PCRE2 bug, copied on purpose to match the server: it doesn't measure a
      // lookbehind after (*ACCEPT) or in a DEFINE group that is inside another
      // lookbehind. When a subroutine runs it, it goes back by nothing and
      // matches the text after the position. So (?<=(*ACCEPT)(?<n>(?<=a)))(?&n)a
      // matches the "a" of "xa", which has no "a" before it.
      const length = node.lengths?.[index] ?? 0;
      const isVariable = Array.isArray(length);
      const [min, max] = isVariable ? length : [length, length];

      // Outside of unicode mode each character is one unit
      let count = unicode ? 0 : Math.min(max, position);
      let from = position - count;

      if (unicode && max > 0 && position > 0) {
        const last = state.lookbehindStarts.get(branch);

        from = previousCharacterStart(subject, position);
        count = 1;

        // One character further than the last time, the start is known. Going
        // back all the way at every position is slow for a long lookbehind.
        if (last?.position === from) {
          count = Math.min(last.count + 1, max);
          from = last.count < max ? 0 : characterEnd(subject, last.from);
        }

        while (count < max && from > 0) {
          from = previousCharacterStart(subject, from);
          count++;
        }

        state.lookbehindStarts.set(branch, {count, from, position});
      }

      for (; count >= min; count--) {
        // PCRE2 checks where the content ends only when its length varies.
        //
        // PCRE2 bug, copied on purpose to match the server: the starts move by
        // whole characters, so when \C stopped inside a character, a branch of
        // variable length never ends at the position. On "é" in unicode mode
        // \C(?<=é?) doesn't match, though é? can be empty and \C(?<=é) matches.
        const matched = $.#matchNode(
          branch,
          branchState,
          from,
          (endPosition) =>
            (!isVariable || endPosition === position) &&
            continuation(endPosition),
        );

        if (matched) return true;

        from = unicode ? characterEnd(subject, from) : from + 1;
      }

      return false;
    });
  }

  static #matchNode(node, state, position, continuation) {
    if (++state.shared.steps > state.matchLimit) {
      throw new LimitSignal("match_limit");
    }

    if (state.shared.depth >= state.matchLimitRecursion) {
      throw new LimitSignal("match_limit_recursion");
    }

    state.shared.depth++;

    try {
      return $.#matchNodeDispatch(node, state, position, continuation);
    } finally {
      state.shared.depth--;
    }
  }

  static #matchNodeDispatch(node, state, position, continuation) {
    switch (node.type) {
      case "alternation":
        return $.#matchBranches(node.branches, state, (branch, branchState) =>
          $.#matchNode(branch, branchState, position, continuation),
        );

      case "anchor":
        return $.#matchAnchor(node, state, position, continuation);

      case "atomicGroup":
        return $.#matchAtomically(
          (matcherContinuation) =>
            $.#matchNode(node.content, state, position, matcherContinuation),
          state,
          continuation,
        );

      case "backreference": {
        const numbers = resolveGroupNumbers(node, state.groupNames);

        // A reference by a duplicate name uses the first participating group
        for (const number of numbers) {
          const capture = state.captures[number];

          if (capture === undefined || capture === null) continue;

          const endPosition = $.#matchCapturedText(state, capture, position);

          return endPosition === null ? false : continuation(endPosition);
        }

        // A reference to a group that didn't participate fails,
        // unlike in JS, where it matches empty
        return false;
      }

      case "branchResetGroup":
        return $.#matchNode(node.content, state, position, continuation);

      case "class":
        return $.#matchOneCodePoint(
          state,
          position,
          continuation,
          (codePoint) =>
            $.#classMatches(node, codePoint, state) !== node.negated &&
            (state.caseless ||
              !isTorn(position) ||
              !$.#isOneCharacterClass(node)),
          () => $.#classMatchesEverything(node, state),
        );

      case "concatenation":
        return $.#matchSequence(node.items, 0, state, position, continuation);

      case "conditional": {
        const savedCaptures = $.#saveCaptures(state);
        const savedReportedStart = state.shared.reportedStart;
        const holds = $.#conditionHolds(node.condition, state, position);

        // An assertion condition retains its captures, but no \K start
        state.shared.reportedStart = savedReportedStart;

        const branch = holds ? node.yes : node.no;

        // Option settings leak lexically from the yes branch into the no
        // branch, matching PCRE2 behavior
        const branchState = holds
          ? state
          : $.#stateAfterBranchOptions(node.yes, state);

        const matched =
          branch === null
            ? continuation(position)
            : $.#matchNode(branch, branchState, position, continuation);

        // Roll back captures set by an assertion condition on failure
        if (!matched) {
          $.#restoreCaptures(state, savedCaptures);
        }

        return matched;
      }

      case "dot":
        return $.#matchOneCodePoint(
          state,
          position,
          continuation,
          (codePoint) =>
            state.dotall || !NEWLINE_SINGLES[state.newline].includes(codePoint),
          () => true,
        );

      // \X matches one extended grapheme cluster, in byte mode too,
      // where a CRLF pair still forms a single cluster
      case "graphemeCluster": {
        if (position >= state.subject.length) return false;

        if (isTorn(position)) {
          return continuation($.#tornClusterEnd(state.subject, position));
        }

        const segment = $.#graphemeSegments(state).containing(position);

        return continuation(segment.index + segment.segment.length);
      }

      case "group": {
        const previous = state.captures[node.number];

        // Track the open group so (*ACCEPT) can capture it mid-content
        state.openGroups.push({number: node.number, start: position});

        const matched = $.#matchNode(
          node.content,
          state,
          position,
          (endPosition) => {
            state.captures[node.number] = {start: position, end: endPosition};

            if (continuation(endPosition)) return true;

            state.captures[node.number] = previous;

            return false;
          },
        );

        state.openGroups.pop();

        if (!matched) state.captures[node.number] = previous;

        return matched;
      }

      case "literal":
        return $.#matchOneCodePoint(
          state,
          position,
          continuation,
          (codePoint) =>
            $.#codePointsEqual(node.codePoint, codePoint, state) &&
            (state.caseless || !isTorn(position)),
        );

      case "lookaround":
        return $.#matchLookaround(node, state, position, continuation);

      // \K resets the reported match start to the current position
      case "matchStartReset": {
        const savedReportedStart = state.shared.reportedStart;

        state.shared.reportedStart = position;

        if (continuation(position)) return true;

        state.shared.reportedStart = savedReportedStart;

        return false;
      }

      // \R matches CRLF as a pair or a single vertical whitespace char,
      // atomically: a matched pair is never given back, matching PCRE2
      // behavior
      case "newlineSequence": {
        if (
          state.subject.charCodeAt(position) === 0x0d &&
          state.subject.charCodeAt(position + 1) === 0x0a
        ) {
          return continuation(position + 2);
        }

        const codePoint = $.#subjectCodePointAt(state, position);
        const singles =
          NEWLINE_SEQUENCE_SINGLES[state.bsrAnycrlf ? "anycrlf" : "unicode"];

        if (codePoint !== null && singles.includes(codePoint)) {
          return continuation($.#nextPosition(state, position));
        }

        return false;
      }

      case "nonCapturingGroup":
        return $.#matchNode(node.content, state, position, continuation);

      // \N follows the newline convention like dot, but ignores dotall
      case "notNewline":
        return $.#matchOneCodePoint(
          state,
          position,
          continuation,
          (codePoint) => !NEWLINE_SINGLES[state.newline].includes(codePoint),
          () => true,
        );

      case "optionGroup":
        return $.#matchNode(
          node.content,
          applyOptionSetting(state, node),
          position,
          continuation,
        );

      // A standalone option setting has nothing left in its scope
      case "optionSetting":
        return continuation(position);

      case "quantifier":
        return $.#matchQuantifier(node, state, position, continuation);

      case "shorthand":
        return $.#matchOneCodePoint(
          state,
          position,
          continuation,
          (codePoint) =>
            codePointInRanges(SHORTHAND_SETS[node.letter], codePoint) !==
            node.negated,
        );

      // \C matches one byte, which is a part of a character in unicode mode
      case "singleByte":
        if (position >= state.subject.length) return false;

        return continuation(
          state.unicode
            ? nextBytePosition(state.subject, position)
            : position + 1,
        );

      // Start options are compile metadata and match nothing
      case "startOption":
        return continuation(position);

      case "subroutine": {
        const number = resolveGroupNumbers(node, state.groupNames)[0];
        const target = state.subroutines.get(number);
        const savedCaptures = $.#saveCaptures(state);
        const savedReportedStart = state.shared.reportedStart;
        const call = {number: number, position: position};

        state.callStack.push(call);

        const callContinuation = (endPosition) => {
          // Captures set inside a completed call are restored on exit,
          // and the call is no longer active during the continuation
          const callCaptures = $.#saveCaptures(state);

          $.#restoreCaptures(state, savedCaptures);
          state.callStack.pop();

          if (continuation(endPosition)) return true;

          // Calls are not atomic: restore the call state to backtrack into it
          $.#restoreCaptures(state, callCaptures);
          state.callStack.push(call);

          return false;
        };

        let matched;

        try {
          matched = $.#matchNode(target, state, position, callContinuation);
        } catch (signal) {
          // Verb signals act only within the call: (*ACCEPT) ends it
          // successfully at its position, the other verbs make it fail
          if (signal instanceof AcceptSignal) {
            matched = callContinuation(signal.position);
          } else if ($.#isConfinableVerbSignal(signal)) {
            matched = false;
          } else {
            throw signal;
          }
        }

        if (!matched) {
          state.callStack.pop();

          // A verb signal that ends the call skips the restores inside it
          $.#restoreCaptures(state, savedCaptures);
          state.shared.reportedStart = savedReportedStart;
        }

        return matched;
      }

      case "verb":
        return $.#matchVerb(node, state, position, continuation);

      case "unicodeProperty":
        return $.#matchOneCodePoint(
          state,
          position,
          continuation,
          (codePoint) =>
            $.#unicodePropertyMatches(node.name, codePoint, state.caseless) !==
            node.negated,
          () => node.name === "Any",
        );

      default:
        // TODO: shrink as remaining interpreter features are implemented
        throw new Error(
          `unsupported AST node for interpretation: ${node.type}`,
        );
    }
  }

  // Consumes one code point when the accepts predicate holds for it, then
  // continues after it. Inside a character it's one byte with its own value,
  // or the rest of the character when takesRest holds.
  static #matchOneCodePoint(
    state,
    position,
    continuation,
    accepts,
    takesRest = () => false,
  ) {
    const codePoint = $.#subjectCodePointAt(state, position);

    if (codePoint === null) return false;

    if (!accepts(codePoint)) return false;

    return continuation(
      isTorn(position) && takesRest()
        ? characterEnd(state.subject, position)
        : $.#nextPosition(state, position),
    );
  }

  static #matchQuantifier(node, state, position, continuation) {
    const matchRepetitions =
      SINGLE_CHARACTER_TYPES.has(node.item.type) &&
      (isTorn(position) || (state.unicode && node.item.type === "singleByte"))
        ? $.#matchTornRepetitions
        : $.#matchRepetitions;

    // A possessive quantifier is an atomic group around the greedy quantifier
    if (node.mode === "possessive") {
      return $.#matchAtomically(
        (matcherContinuation) =>
          matchRepetitions(
            node,
            state,
            position,
            0,
            false,
            matcherContinuation,
          ),
        state,
        continuation,
      );
    }

    // The ungreedy option swaps the meaning of greedy and lazy
    const isLazy = (node.mode === "lazy") !== state.ungreedy;

    return matchRepetitions(node, state, position, 0, isLazy, continuation);
  }

  static #matchRepetitions(node, state, position, count, isLazy, continuation) {
    const canStop = count >= node.min;
    const canContinue = node.max === null || count < node.max;

    const tryMore = () =>
      canContinue &&
      $.#matchNode(node.item, state, position, (nextPosition) => {
        // An empty iteration beyond the required minimum would repeat
        // forever, so it stops the repetition, matching PCRE2 behavior
        if (nextPosition === position && count >= node.min) return false;

        return $.#matchRepetitions(
          node,
          state,
          nextPosition,
          count + 1,
          isLazy,
          continuation,
        );
      });

    if (isLazy) {
      if (canStop && continuation(position)) return true;

      return tryMore();
    }

    if (tryMore()) return true;

    return canStop && continuation(position);
  }

  static #matchSequence(items, itemIndex, state, position, continuation) {
    if (itemIndex === items.length) return continuation(position);

    const item = items[itemIndex];

    // An inline option setting applies to the rest of the enclosing group
    if (item.type === "optionSetting") {
      return $.#matchSequence(
        items,
        itemIndex + 1,
        applyOptionSetting(state, item),
        position,
        continuation,
      );
    }

    return $.#matchNode(item, state, position, (nextPosition) =>
      $.#matchSequence(items, itemIndex + 1, state, nextPosition, continuation),
    );
  }

  // Matches the repeats of a single-character item that starts inside a
  // character or can stop inside one. There PCRE2 doesn't give back what it
  // took: a greedy repeat gives back whole characters, also the one that it
  // started inside of, and a lazy one takes one byte at a time, except for a
  // lazy \C at the start of a character, which takes all of it.
  static #matchTornRepetitions(
    node,
    state,
    position,
    count,
    isLazy,
    continuation,
  ) {
    const {item, max, min} = node;

    for (; count < min; count++) {
      // PCRE2 compiles the first repeat of {1,n} like an item without a
      // quantifier
      position = $.#tornRepeatEnd(
        item,
        state,
        position,
        min === 1 && max !== null ? "single" : "required",
      );

      if (position === null) return false;
    }

    const start = position;

    for (; max === null || count < max; count++) {
      if (isLazy && continuation(position)) return true;

      const end = $.#tornRepeatEnd(
        item,
        state,
        position,
        isLazy ? "lazy" : "greedy",
      );

      if (end === null) {
        if (isLazy) return false;
        break;
      }

      position = end;
    }

    while (!continuation(position)) {
      if (isLazy || position <= start) return false;

      position = $.#previousPosition(item, state, position, start);
    }

    return true;
  }

  // Matches a backtracking control verb. FAIL and MARK act locally, the
  // other verbs throw signals when backtracked into, unwinding to their
  // handling boundary.
  static #matchVerb(node, state, position, continuation) {
    switch (node.verb) {
      case "accept": {
        // Groups still open at this point are captured up to here
        for (const openGroup of state.openGroups) {
          if (
            state.captures[openGroup.number] === undefined ||
            state.captures[openGroup.number] === null
          ) {
            state.captures[openGroup.number] = {
              start: openGroup.start,
              end: position,
            };
          }
        }

        throw new AcceptSignal(position);
      }

      case "commit":
        if (continuation(position)) return true;

        throw new CommitSignal();

      case "fail":
        return false;

      case "mark": {
        state.marks.push({name: node.name, position: position});

        if (continuation(position)) return true;

        state.marks.pop();

        return false;
      }

      case "prune":
        if (continuation(position)) return true;

        throw new PruneSignal();

      case "skip": {
        if (continuation(position)) return true;

        if (node.name !== null) {
          const mark = state.marks.findLast(
            (candidate) => candidate.name === node.name,
          );

          // Without a matching mark, a named (*SKIP) is ignored
          if (mark === undefined) return false;

          throw new SkipSignal(mark.position);
        }

        throw new SkipSignal(position);
      }

      case "then":
        if (continuation(position)) return true;

        throw new ThenSignal();

      default:
        throw new Error(`unsupported verb for interpretation: ${node.verb}`);
    }
  }

  // Returns the position after the code point at the position, or after the byte
  // when the position is inside a character.
  static #nextPosition(state, position) {
    if (!state.unicode) return position + 1;

    return isTorn(position)
      ? nextBytePosition(state.subject, position)
      : characterEnd(state.subject, position);
  }

  // Returns the position that a greedy repeat of the item goes back to from the
  // given one: the start of the character, cluster or CRLF pair before it.
  static #previousPosition(item, state, position, start) {
    const subject = state.subject;
    const index = Math.ceil(position) - 1;

    if (item.type === "graphemeCluster") {
      return Math.max(
        $.#graphemeSegments(state).containing(index).index,
        Math.floor(start),
      );
    }

    if (item.type === "newlineSequence") {
      const isPair = index > start && subject.startsWith("\r\n", index - 1);

      return isPair ? index - 1 : index;
    }

    return previousCharacterStart(subject, position);
  }

  // Restores a capture snapshot in place, because the captures array is
  // shared by reference across continuations.
  static #restoreCaptures(state, saved) {
    state.captures.splice(0, state.captures.length, ...saved);
  }

  // Snapshots the capture list for a later rollback.
  static #saveCaptures(state) {
    return [...state.captures];
  }

  // Returns the state as updated by option settings lexically contained in
  // an alternation branch, at its top concatenation level.
  static #stateAfterBranchOptions(branch, state) {
    if (branch.type === "optionSetting")
      return applyOptionSetting(state, branch);

    if (branch.type === "concatenation") {
      let currentState = state;

      for (const item of branch.items) {
        currentState = $.#stateAfterBranchOptions(item, currentState);
      }

      return currentState;
    }

    return state;
  }

  static #subjectCodePointAt(state, position) {
    if (position >= state.subject.length) return null;

    if (isTorn(position)) return byteAt(state.subject, position);

    return state.unicode
      ? state.subject.codePointAt(position)
      : state.subject.charCodeAt(position);
  }

  // Returns the end of the extended grapheme cluster that starts inside a
  // character, where the byte's value stands for the character.
  static #tornClusterEnd(subject, position) {
    const end = nextBytePosition(subject, position);

    // The next byte's value never extends a cluster
    if (isTorn(end)) return end;

    // Only the start of the rest is read, since a global run can come here for
    // each character. The last two units can be cut from what follows them.
    for (let length = 32; ; length *= 2) {
      const text =
        String.fromCharCode(byteAt(subject, position)) +
        subject.slice(end, end + length);

      const clusterLength = ERTS.graphemeSegmenter.segment(text).containing(0)
        .segment.length;

      if (clusterLength < text.length - 2 || end + length >= subject.length) {
        return end + clusterLength - 1;
      }
    }
  }

  // Returns the end of one repeat of a single-character item, or null when it
  // doesn't match. The kind is "single", "required", "greedy" or "lazy".
  static #tornRepeatEnd(item, state, position, kind) {
    let end = null;

    $.#matchNode(item, state, position, (endPosition) => {
      end = endPosition;
      return true;
    });

    if (end === null || kind === "single") return end;

    const isLiteral =
      item.type === "literal" ||
      (item.type === "class" && $.#isOneCharacterClass(item));

    // PCRE2 compares a repeated caseless literal with whole characters, unless
    // it has more than one other case, as the micro sign does
    if (
      isLiteral &&
      isTorn(position) &&
      byteAt(state.subject, position) !== 0xb5
    ) {
      return null;
    }

    if (
      kind === "lazy" &&
      item.type !== "graphemeCluster" &&
      item.type !== "newlineSequence"
    ) {
      return $.#nextPosition(state, position);
    }

    const takesRest =
      kind === "required" &&
      item.type === "shorthand" &&
      item.negated &&
      (item.letter === "s" || item.letter === "w") &&
      !state.ucp;

    return takesRest ? characterEnd(state.subject, position) : end;
  }

  static #unicodePropertyMatches(name, codePoint, caseless) {
    const matchers = caseless
      ? propertyMatchers.caseless
      : propertyMatchers.caseSensitive;

    if (!matchers.has(name)) {
      const content = unicodePropertyAtoms(name, caseless).join("");
      const regex = new RegExp(`[${content}]`, "u");

      matchers.set(name, (char) => regex.test(char));
    }

    return matchers.get(name)(String.fromCodePoint(codePoint));
  }
}

const $ = RegexInterpreter;
