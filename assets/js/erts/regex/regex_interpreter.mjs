/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import RegexAnalyzer, {
  resolveGroupNumbers,
  walkAst,
} from "./regex_analyzer.mjs";

import {
  isMarkedEmptyRepeat,
  isNeverEntered,
} from "./regex_auto_possessifier.mjs";

import {caseVariants} from "./regex_case_folding.mjs";

import {
  codePointInRanges,
  posixSet,
  SHORTHAND_SETS,
} from "./regex_char_sets.mjs";

import {
  isEmptyNegativeLookahead,
  lastCopyContent,
  looksBack,
  startLetters,
} from "./regex_crlf_starts.mjs";

import {ERTS, Interpreter} from "./regex_deps.mjs";

import {
  isInsideCrlf,
  newlineLengthAt,
  NEWLINE_SEQUENCE_SINGLES,
  NEWLINE_SINGLES,
} from "./regex_newlines.mjs";

import {
  applyOptionSetting,
  isFoundByServer,
  neededCharacterPosition,
  startOptionSettings,
} from "./regex_options.mjs";

import {
  byteAt,
  characterEnd,
  isTorn,
  lastPositionWithBytes,
  nextBytePosition,
  previousCharacterStart,
} from "./regex_torn_positions.mjs";

import {
  isReadWithUcp,
  UCP_POSIX_SETS,
  UCP_SHORTHAND_CLASSES,
} from "./regex_ucp_sets.mjs";

import {
  unicodePropertySource,
  unicodeSetSource,
} from "./regex_unicode_properties.mjs";

// The AST nodes of the groups whose content a possessive repeat matches directly. An
// atomic group is one of them, since the repeat drops the choices of each round anyway.
const GROUP_TYPES = new Set([
  "atomicGroup",
  "branchResetGroup",
  "group",
  "nonCapturingGroup",
  "optionGroup",
]);

// The AST nodes that match one character, or one cluster or newline sequence, always
// in the same way. PCRE2 repeats them without a group.
const SINGLE_CHARACTER_TYPES = new Set([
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

// Caches of regexes that match one char: by Unicode property name, one cache per
// caseless flag value, and by the name of a POSIX class read with ucp.
const unicodeMatchers = {
  caseless: new Map(),
  caseSensitive: new Map(),
  ucpClasses: new Map(),
};

// The Unicode data the cached regexes were built from.
let unicodeMatchersData = null;

// The item whose characters are the word characters of \b and \B.
const WORD_SHORTHAND = {letter: "w", negated: false, type: "shorthand"};

// The signals of the backtracking control verbs that make a match fail. The call is the
// innermost one open at the verb, or null.
class VerbSignal {
  constructor(call, position) {
    this.call = call;
    this.position = position;
  }
}

class CommitSignal extends VerbSignal {}

// Thrown when a match limit is exceeded, with the limit's name as Erlang
// reports it. The whole match ends, reporting no match or the limit.
class LimitSignal {
  constructor(limit) {
    this.limit = limit;
  }
}

class PruneSignal extends VerbSignal {}

// Thrown when a subroutine call would repeat itself forever
class RecursionLoopSignal {}

// The signal of a named (*SKIP) until it reaches the mark with its name
class SkipArgSignal extends VerbSignal {
  constructor(call, name) {
    super(call);
    this.name = name;
  }
}

class SkipSignal extends VerbSignal {}

// The address tells which branches the (*THEN) is in, see #numberNodes()
class ThenSignal extends VerbSignal {
  constructor(call, address) {
    super(call);
    this.address = address;
  }
}

// The Regional Indicators, two of which make a flag
const isFlagHalf = (codePoint) => codePoint >= 0x1f1e6 && codePoint <= 0x1f1ff;

// Returns the state inside a group.
const applyGroupOptions = (state, node) =>
  node.type === "optionGroup" ? applyOptionSetting(state, node) : state;

// The branches of an assertion end every (*THEN), wherever it is, see #matchBranches()
const catchAnyThen = () => isThen;

// Returns how many groups PCRE2 enters at most to find what the node can start with. A group
// repeated up to n times is compiled as n copies, with each optional one but the last in one
// more group, and a possessive repeat can add a group around them all. PCRE2 doesn't enter
// a conditional, except for some optional ones, see optionalConditionContent().
const countGroups = (node) => {
  const {branches, content, item, items, max, min, mode} = node;
  const conditionContent = optionalConditionContent(node);

  const child =
    content ?? (conditionContent === null ? item : {content: conditionContent});

  const children = branches ?? items ?? (child === undefined ? [] : [child]);
  const count = children.reduce((sum, node) => sum + countGroups(node), 0);

  if (content !== undefined) return count + 1;

  if (item === undefined || count === 0) return count;

  const copyCount = max ?? Math.max(min, 1);
  const wrapperCount = Math.max(copyCount - min - 1, 0);

  return count * copyCount + wrapperCount + (mode === "possessive" ? 1 : 0);
};

// Returns the items of all the classes in an extended class.
const listOperandItems = ({items, operands}) =>
  items ?? operands.flatMap(listOperandItems);

// Returns true when the predicate holds for the node or for one inside it.
const hasNode = (node, predicate) => {
  let isFound = false;

  walkAst(node, (child) => {
    isFound ||= predicate(child);
  });

  return isFound;
};

// Tells the signals that decide a negative assertion or a condition at once. The one of
// a named (*SKIP) goes on, since its mark can be outside.
const isDeciding = (signal) => !(signal instanceof SkipArgSignal);

const isPositiveLookahead = ({direction, negated, type}) =>
  type === "lookaround" && direction === "ahead" && !negated;

// PCRE2 compares the names of verbs as C strings, which end at a NUL
const isSameVerbName = (name1, name2) =>
  name1.split("\0", 1)[0] === name2.split("\0", 1)[0];

// Returns true for an (a|b){0}, or one with a condition in place of the group.
const isSkippedAlternation = ({item, max}) =>
  max === 0 && (item.content?.type === "alternation" || !!item.no);

const isThen = (signal) => signal instanceof ThenSignal;

const isWordBoundary = ({kind}) =>
  kind === "wordBoundary" || kind === "nonWordBoundary";

const listItems = (node) =>
  node.type === "concatenation" ? node.items : [node];

// Returns the content of a conditional that PCRE2 looks into to find what a match can start with,
// or null for any other node. It does that only for one repeated with ? or *, whose condition is
// an assertion.
const optionalConditionContent = (node) => {
  const {item, max, min} = node;

  return item?.type === "conditional" &&
    min === 0 &&
    (max === 1 || max === null)
    ? lastCopyContent(node)
    : null;
};

export default class RegexInterpreter {
  // Builds what matching needs to know about the whole pattern: whether it has
  // a subroutine call, a (*THEN) or any verb, how far it looks back, and the subroutine call
  // table, group number → {flags, node}, with 0 mapping to the whole pattern. The first
  // definition wins for numbers repeated in branch reset groups.
  //
  // The flags are the i, m, s and U options and the ASCII option letters in effect
  // where the group is written. A call matches with them, not with the ones in effect
  // at the call: the call in (a)(?i:(?1)) matches "a" only.
  //
  // maxLookbehind is what PCRE2 works out under that name: the most characters that
  // a branch of any lookbehind goes back, also in a part of the pattern that never runs,
  // and at least 1 with a \b, \B or \A. looksBehindInLookbehind tells whether
  // a lookbehind has another one, a \b or a \B inside, so that together they can look
  // back further than that. See RegexEngine.checkStart().
  //
  // addresses is null without a (*THEN), see #numberNodes(). assertionAccepts has the
  // (*ACCEPT) nodes written inside an assertion, see #acceptAssertion().
  static buildPatternData(ast, opts = {}) {
    const patternFlags = {
      ascii: [],
      caseless: opts.caseless === true,
      dotall: opts.dotall === true,
      multiline: opts.multiline === true,
      ungreedy: opts.ungreedy === true,
    };

    const subroutines = new Map([[0, {flags: patternFlags, node: ast}]]);
    const assertionAccepts = new Set();
    let hasSubroutine = false;
    let hasThen = false;
    let hasVerb = false;
    let isInAssertion = false;
    let isInLookbehind = false;
    let looksBehindInLookbehind = false;
    let maxLookbehind = 0;

    // Returns the flags in effect after the node. An option setting changes them up
    // to the end of its group, the branches after it included.
    const visit = (flags, node) => {
      switch (node.type) {
        case "alternation":
          return node.branches.reduce(visit, flags);

        case "anchor":
          if (node.kind === "wordBoundary" || node.kind === "nonWordBoundary") {
            looksBehindInLookbehind ||= isInLookbehind;
            maxLookbehind = Math.max(maxLookbehind, 1);
          } else if (node.kind === "subjectStart") {
            maxLookbehind = Math.max(maxLookbehind, 1);
          }

          return flags;

        case "concatenation":
          return node.items.reduce(visit, flags);

        case "conditional": {
          const {condition, no, yes} = node;

          if (condition.kind === "assertion") visit(flags, condition.assertion);

          const flagsAfterYes = visit(flags, yes);
          if (no !== null) visit(flagsAfterYes, no);

          return flags;
        }

        case "group":
          if (!subroutines.has(node.number)) {
            subroutines.set(node.number, {flags, node});
          }
          break;

        case "lookaround": {
          const wasInAssertion = isInAssertion;
          const wasInLookbehind = isInLookbehind;

          isInAssertion = true;

          if (node.direction === "behind") {
            looksBehindInLookbehind ||= isInLookbehind;
            isInLookbehind = true;

            // A lookbehind that PCRE2 doesn't measure has no lengths, see
            // #matchLookbehind()
            for (const length of node.lengths ?? []) {
              const max = Array.isArray(length) ? length[1] : length;
              maxLookbehind = Math.max(maxLookbehind, max);
            }
          }

          visit(flags, node.content);
          isInAssertion = wasInAssertion;
          isInLookbehind = wasInLookbehind;

          return flags;
        }

        case "optionGroup":
          visit(applyOptionSetting(flags, node), node.content);
          return flags;

        case "optionSetting":
          return applyOptionSetting(flags, node);

        case "quantifier":
          visit(flags, node.item);
          return flags;

        case "subroutine":
          hasSubroutine = true;
          return flags;

        case "verb":
          hasThen ||= node.verb === "then";
          hasVerb = true;

          if (node.verb === "accept" && isInAssertion) {
            assertionAccepts.add(node);
          }

          return flags;
      }

      if (node.content !== undefined) visit(flags, node.content);

      return flags;
    };

    visit(patternFlags, ast);

    return {
      addresses: hasThen ? $.#numberNodes(ast) : null,
      assertionAccepts,
      hasSubroutine,
      hasThen,
      hasVerb,
      // What #findKnownStarts() gives, filled in when first needed
      knownStarts: null,
      letters: startLetters(opts),
      looksBehindInLookbehind,
      maxLookbehind,
      subroutines,
    };
  }

  // Matches a parsed pattern against a subject string, scanning forward from
  // the start position. Returns {start, end, captures} of the first match,
  // or null. captures[n] holds {start, end} of group n, or null when the
  // group didn't participate (index 0 is unused).
  //
  // opts.firstline ends the scan at the first newline, which is still
  // attempted. notbol and noteol make the subject boundaries not count as
  // line boundaries, and notempty/notemptyAtStart reject empty matches
  // (everywhere or at the start position only) during backtracking, so a
  // longer match at the same position can still be found.
  //
  // opts.checkStart is the position that lookbehinds, \b, \B and \X can't look back
  // past, 0 when not given, see RegexEngine.checkStart(). ^ and \A still go by the
  // subject's real start.
  //
  // opts.subjectCache holds data derived from the subject alone, so calls on
  // the same subject can share it instead of each deriving it again. It is
  // {graphemeSegments: null} to start, filled in when first needed. A match with
  // a check start doesn't use it, as its segments begin there.
  //
  // opts.groupMap, opts.patternData and opts.startOptionSettings hold data
  // derived from the pattern alone, built here when not given, so a caller
  // that matches one pattern many times can build them once.
  //
  // An exceeded match limit returns null, or {limitError} with the limit's
  // name ("match_limit" or "match_limit_recursion") when opts.reportErrors
  // is true. A recursion loop always returns null, as PCRE has a separate
  // error for it, which Erlang reports as no match.
  //
  // An (*ACCEPT) written in an assertion that runs when no assertion can end returns
  // {internalError: true}, as PCRE2 fails on it. So does a match that starts before the
  // start position or after its own end. A repeat after \C can give back the start of the
  // character it started inside of, which moves the end or a \K back, and \K can run inside
  // a lookaround through a group call.
  //
  // Each node matcher gets a continuation to run at the position after itself. It
  // doesn't call it, but returns it as the next step for the loop below to run, and
  // when it fails, it returns the last choice to go back to. So a long match doesn't
  // take more of the JS stack than a short one.
  static match(ast, subject, opts = {}) {
    const groupMap = opts.groupMap ?? RegexAnalyzer.buildGroupMap(ast);
    const groupCount = groupMap.count;

    const limitResult = (limit) =>
      opts.reportErrors === true ? {limitError: limit} : null;

    const patternData = opts.patternData ?? $.buildPatternData(ast, opts);
    const settings = opts.startOptionSettings ?? startOptionSettings(ast);
    const startPosition = opts.startPosition ?? 0;
    const checkStart = opts.checkStart ?? 0;

    let matchEnd = null;
    let start = startPosition;

    const notempty = opts.notempty === true || settings.notempty === true;

    const notemptyAtStart =
      opts.notemptyAtStart === true || settings.notemptyAtStart === true;

    // An empty match is one whose reported region has zero length. The start
    // that notemptyAtStart looks at is the reported one too, so with \K an
    // attempt from the start position can still match empty further on.
    const isRejected = (position) => {
      const reportedStart = shared.reportedStart ?? start;

      return (
        position === reportedStart &&
        (notempty || (notemptyAtStart && reportedStart === startPosition))
      );
    };

    const finish = (position) => {
      if (isRejected(position)) return $.#failAt(state, position);

      matchEnd = position;

      return null;
    };

    // What changes during a match, shared by reference when option settings copy the
    // state
    const shared = {
      captures: null,
      choices: [],
      depth: 0,
      furthestPosition: 0,
      // How many of the first named (*SKIP) verbs that run do nothing
      ignoredSkipArgCount: 0,
      // Whether an (*ACCEPT) had no assertion to end, see #acceptAssertion()
      isAcceptUncaught: false,
      openGroups: null,
      position: 0,
      reportedStart: null,
      signal: null,
      // How many named (*SKIP) verbs have run at this start
      skipArgCount: 0,
      steps: 0,
    };

    const state = {
      // Runs at an (*ACCEPT) written outside of assertions, set by the innermost open call
      accept: finish,
      // Where each node is in PCRE2's compiled pattern, see #numberNodes()
      addresses: patternData.addresses,
      // How far the copies of repeated items that run now are from the first ones
      addressShift: 0,
      // What the ASCII option letters keep from ucp, see applyOptionSetting()
      ascii: [],
      assertionAccepts: patternData.assertionAccepts,
      bsrAnycrlf: (settings.bsr_anycrlf ?? opts.bsr_anycrlf) === true,
      caseless: opts.caseless === true,
      checkStart: checkStart,
      dollarEndonly: opts.dollar_endonly === true,
      dotall: opts.dotall === true,
      groupNames: groupMap.names,
      hasThen: patternData.hasThen,
      matchLimit: $.#effectiveLimit(opts.matchLimit, settings.matchLimit),
      matchLimitRecursion: $.#effectiveLimit(
        opts.matchLimitRecursion,
        settings.matchLimitRecursion,
      ),
      multiline: opts.multiline === true,
      newline: settings.newline ?? opts.newline ?? "lf",
      notbol: opts.notbol === true,
      noteol: opts.noteol === true,
      // The last start of each lookbehind branch, see #matchLookbehind()
      lookbehindStarts: new Map(),
      // The innermost open subroutine call, linked to the ones around it
      openCall: null,
      shared: shared,
      startOffset: startPosition,
      subject: subject,
      subjectCache:
        checkStart === 0 && opts.subjectCache
          ? opts.subjectCache
          : {graphemeSegments: null},
      subroutines: patternData.subroutines,
      ucp: opts.ucp === true || settings.ucp === true,
      ungreedy: opts.ungreedy === true,
      unicode: opts.unicode === true || settings.unicode === true,
    };

    // A pattern that is anchored by itself can match only at the first start too
    const isAnchored = opts.anchored === true || settings.anchored === true;

    const hasLimit =
      (opts.matchLimit ??
        opts.matchLimitRecursion ??
        settings.matchLimit ??
        settings.matchLimitRecursion) !== undefined;

    // PCRE2 passes over the starts where no match can begin before it counts any step or
    // runs any call. That shows only when a limit is given, when a match can reach the default
    // one, see putRiskyLength(), when a call at such a start would end the search with
    // a recursion loop, like the one of (?=(a|(?1)c))a on "ba", or when a verb there would,
    // like the one of (*COMMIT)a. With firstline it does that only up to the first newline,
    // which is always tried.
    const skipsStarts =
      (hasLimit ||
        patternData.hasSubroutine ||
        patternData.hasVerb ||
        subject.length >= settings.riskyLength) &&
      opts.no_start_optimize !== true &&
      settings.noStartOptimize !== true;

    // Returns true at a newline with firstline, which is the last start then. Anchored
    // matching ignores the option. A (*SKIP) can go past a newline without a start at it,
    // and then the next one counts.
    const isLastInLine = (position) =>
      opts.firstline === true && !isAnchored && $.#isAtNewline(state, position);

    // Looking for the starts needs the letters of the options in effect, see startLetters(). They
    // aren't in the state of the match, since keeping them up to date there would slow it down.
    const lookupState = skipsStarts
      ? {...state, letters: patternData.letters}
      : null;

    // It depends only on the pattern and its compile options, so all its matches share it
    if (skipsStarts) {
      patternData.knownStarts ??= $.#findKnownStarts(
        ast,
        lookupState,
        settings,
        patternData.hasVerb,
      );
    }

    const {knownStarts} = patternData;

    const noCaptures = new Array(groupCount + 1).fill(null);

    // The last start with enough bytes left for a match, worked out when first needed
    let lastStart = null;

    let neededPosition = -1;

    while (start <= subject.length) {
      // A start is inside a character when the last match ended there, when a global run stepped
      // there by a byte after an empty match, or after a (*SKIP) to there. PCRE2 skips it when
      // it knows what a match can start with, see putTornStarts().
      if (settings.skipsTornStart && isTorn(start)) {
        if (isAnchored) return null;

        if (!isLastInLine(start)) start = characterEnd(subject, start);
      }

      // PCRE2 compares the least number of characters with the number of bytes left, see
      // putMinimumLength(). Without unicode each character of the subject is one byte.
      if (
        subject.length - start < settings.minLength &&
        (!state.unicode ||
          start >
            (lastStart ??= lastPositionWithBytes(subject, settings.minLength)))
      ) {
        return null;
      }

      if (neededPosition < start) {
        neededPosition = neededCharacterPosition(settings, subject, start, {
          hasLimit,
          isAnchored,
          isUnicode: state.unicode,
        });

        if (neededPosition === null) return null;
      }

      shared.captures = noCaptures;
      shared.choices.length = 0;
      shared.depth = 0;
      shared.furthestPosition = start;
      shared.openGroups = null;
      shared.reportedStart = null;
      shared.signal = null;
      shared.skipArgCount = 0;
      // PCRE2 applies match_limit to each start position on its own
      shared.steps = 0;

      const isSkipped =
        skipsStarts &&
        !isLastInLine(start) &&
        !$.#canStart(ast, lookupState, start, knownStarts);

      try {
        if (!isSkipped) {
          $.#enterFrame(state);

          let next = $.#matchGroupContent(ast, state, start, finish);

          while (next !== null) next = next(shared.position);
        }
      } catch (signal) {
        // A recursion loop abandons the whole match
        if (signal instanceof RecursionLoopSignal) return null;
        if (signal instanceof LimitSignal) return limitResult(signal.limit);

        throw signal;
      }

      if (shared.isAcceptUncaught) return {internalError: true};

      if (matchEnd !== null) {
        if (
          !isFoundByServer(settings, subject, start, isAnchored, state.unicode)
        ) {
          return null;
        }

        const reportedStart = shared.reportedStart ?? start;

        if (reportedStart < startPosition || reportedStart > matchEnd) {
          return {internalError: true};
        }

        return {
          start: reportedStart,
          end: matchEnd,
          captures: shared.captures,
        };
      }

      const {signal} = shared;

      // (*COMMIT) abandons the whole match, the other verbs only this start
      if (signal instanceof CommitSignal) return null;

      // Anchored matching attempts only the start position, and firstline none after
      // a newline
      if (isAnchored || isLastInLine(start)) return null;

      let skipsLf = settings.skipsStartInsideCrlf;

      if (signal instanceof SkipArgSignal) {
        // Without a mark that has its name, a named (*SKIP) does nothing. PCRE2 finds that
        // out only here, so it tries the same start again without the ones run so far.
        shared.ignoredSkipArgCount = shared.skipArgCount;
        skipsLf ||= settings.skipsLfAfterSkip;
      } else if (signal instanceof SkipSignal && signal.position > start) {
        // PCRE2 goes on ignoring as many named (*SKIP) verbs at the new start
        start = signal.position;
        skipsLf ||= settings.skipsLfAfterSkip;
      } else {
        // A start that PCRE2 passes over leaves the count as it is
        if (!isSkipped) shared.ignoredSkipArgCount = 0;

        start =
          state.unicode && start < subject.length
            ? characterEnd(subject, start)
            : start + 1;
      }

      // The first start can be there, also when it's tried again
      if (skipsLf && start > startPosition && isInsideCrlf(subject, start)) {
        start++;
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

  // Ends an assertion at an (*ACCEPT) written in one. PCRE2 decides that when it compiles the
  // pattern, so in a group called from elsewhere the verb doesn't end the call, but goes
  // back to the last choice of an assertion. That can be an assertion that has finished
  // already, which then ends once more. Without any the whole match fails with an error.
  static #acceptAssertion(state, position) {
    const {shared} = state;
    const {captures, choices} = shared;

    $.#lookAt(state, position);

    while (choices.length > 0) {
      const choice = choices.pop();

      if (choice.accept !== null) {
        $.#resume(state, choice);
        // The assertion keeps the captures, also the ones set in the call
        shared.captures = captures;

        return choice.accept();
      }
    }

    shared.isAcceptUncaught = true;

    return null;
  }

  // Returns true when multiline ^ matches at the position because of a newline
  // before it. A newline that ends the subject starts no line. Between the CR
  // and LF of a CRLF pair the CR counts as a newline of its own, unless the
  // convention is crlf.
  static #afterNewline(state, position) {
    if (position === state.subject.length) return false;

    // Inside a character, it's the whole character that counts
    const previous = state.subject.charCodeAt(Math.ceil(position) - 1);

    if (state.newline === "crlf") {
      return isInsideCrlf(state.subject, Math.ceil(position) - 1);
    }

    return NEWLINE_SINGLES[state.newline].includes(previous);
  }

  // Returns true when no cluster ends between the characters at the two positions,
  // judged by the two alone.
  static #areJoined(subject, position, nextPosition) {
    // Of the characters below U+0300 only CR and LF join
    if (
      subject.charCodeAt(position) < 0x300 &&
      subject.charCodeAt(nextPosition) < 0x300
    ) {
      return isInsideCrlf(subject, nextPosition);
    }

    // PCRE2 always joins a ZWJ with an emoji, the segmenter only after another
    // emoji, so one is put in front
    const text = "\u231a" + subject.slice(position, nextPosition + 2);
    const index = nextPosition - position + 1;

    return ERTS.graphemeSegmenter.segment(text).containing(index).index < index;
  }

  // Returns the first byte that a lookahead at the start of every branch asks for, in the form
  // that firstByte() gives, or null when there's none. A port of find_firstassertedcu().
  static #assertedByte(node, state, isInLookahead) {
    switch (node.type) {
      case "alternation": {
        const [first, ...rest] = $.#mapBranches(
          node,
          state,
          (branch, flags) => {
            const next = $.#firstSignificantItem(branch, flags);

            return {
              byte: $.#assertedByte(branch, flags, isInLookahead),
              isCharacter:
                next !== null &&
                ["class", "literal"].includes(
                  (next.item.item ?? next.item).type,
                ),
            };
          },
        );

        // For a character PCRE2 doesn't compare whether the case matters, so (?=a|(?i)a)\d
        // asks for an "a"
        return first.byte !== null &&
          rest.every(
            ({byte, isCharacter}) =>
              byte === first.byte ||
              (isCharacter && byte !== null && byte >> 1 === first.byte >> 1),
          )
          ? first.byte
          : null;
      }

      case "class":
      case "literal": {
        const byte = isInLookahead ? $.#firstByte(node, state) : null;

        // PCRE2 passes on a caseless byte only when it's an ASCII one, also without unicode
        return (byte & 1) === 1 && byte >> 1 > 0x7f ? null : byte;
      }

      case "concatenation": {
        const next = $.#firstSignificantItem(node, state);

        return next === null
          ? null
          : $.#assertedByte(next.item, next.state, isInLookahead);
      }

      case "lookaround":
        return isPositiveLookahead(node)
          ? $.#assertedByte(node.content, state, true)
          : null;

      case "quantifier":
        return node.min === 0 || isMarkedEmptyRepeat(node)
          ? null
          : $.#assertedByte(node.item, state, isInLookahead);

      default:
        return GROUP_TYPES.has(node.type) || node.type === "scriptRun"
          ? $.#assertedByte(
              node.content,
              applyGroupOptions(state, node),
              isInLookahead,
            )
          : null;
    }
  }

  // Goes back to the last choice and returns what to run from there, or null when
  // there is none left.
  static #backtrack(state) {
    const choice = state.shared.choices.pop();

    return choice === undefined ? null : $.#resume(state, choice);
  }

  // Returns the byte, or its two cases, that the first byte of a match has to be, as
  // firstByte() and assertedByte() give it.
  static #byteCases(knownByte, state) {
    const byte = knownByte >> 1;

    return knownByte & 1
      ? [
          byte,
          ...$.#caseVariantsOf(byte, state).map((variant) => variant & 0xff),
        ]
      : [byte];
  }

  // Returns false when PCRE2 passes over the start at the position, because no match of the
  // whole pattern can begin there. A start that it tries is never passed over here, but
  // some that it passes over are tried. That shows only with a very low limit, or when
  // a verb or a recursion loop at such a start ends the search.
  static #canStart(ast, state, position, knownStarts) {
    const {bytes, isAnchored, isComplete, isLineStart, isUnclear} = knownStarts;

    // PCRE2 also tries the end of the text, and checks nothing else about these starts
    if (isLineStart) {
      return (
        position === state.startOffset ||
        position === state.subject.length ||
        $.#afterNewline(state, position)
      );
    }

    // PCRE2 tries only the first start then, without checking that the anchor holds
    // there: ^b on "ab" from offset 1 exceeds a limit of 0
    if (isAnchored && position !== state.startOffset) return false;

    if (bytes.includes($.#firstByteAt(state, position))) return true;

    return (
      !isComplete &&
      (isUnclear || $.#startState(ast, state, position) !== "cannot")
    );
  }

  // Returns true when PCRE2 knows that no match can start with the node at the position. It
  // knows that for most of the nodes that match one character, and in unicode mode it compares
  // only the first byte.
  static #cannotStartWith(node, state, position) {
    const {caseless, ucp, unicode} = state;
    const byte = $.#firstByteAt(state, position);
    const characters = $.#charactersOf(node, state);

    if (characters !== null) {
      return !characters.some(
        (codePoint) =>
          byte ===
          (characters.length > 2 && !unicode
            ? Math.min(codePoint, 0xff)
            : $.#firstByteOf(codePoint, state)),
      );
    }

    const isWide = unicode && byte > 0x7f;

    if (node.type === "newlineSequence") {
      // The wide newlines are U+0085, U+2028 and U+2029. PCRE2 doesn't look at bsr_anycrlf here.
      return isWide
        ? byte !== 0xc2 && byte !== 0xe2
        : !(byte >= 0x0a && byte <= 0x0d) && byte !== 0x85;
    }

    // PCRE2 compiles an extended class without properties to a table of the first 256 characters
    if (node.type === "classOperation") {
      const isTable =
        !isWide &&
        listOperandItems(node).every(
          (item) =>
            item.type !== "unicodeProperty" && !$.#isUcpProperty(item, state),
        );

      if (!isTable) return false;

      return byte === null
        ? !Array.from({length: 256}).every((_item, codePoint) =>
            $.#classOperationMatches(node, codePoint, state),
          )
        : $.#characterMatchEnd(node, state, position) === null;
    }

    if (node.type !== "class" && node.type !== "shorthand") return false;

    const isClass = node.type === "class";

    // PCRE2 compiles the blank class to \h with ucp
    const items = (isClass ? node.items : [node]).map((item) =>
      ucp && item.name === "blank" && isReadWithUcp(item, state)
        ? {letter: "h", negated: item.negated, type: "shorthand"}
        : item,
    );

    // PCRE2 gives up at a class that takes every character, like [\s\S], or every one up to
    // U+00FF, like [^łń]. That matters only at the end of the text.
    if (
      isClass &&
      byte === null &&
      (node.negated
        ? items.every((item) => (item.codePoint ?? item.from) > 0xff)
        : Array.from({length: 256}).every((_item, codePoint) =>
            $.#classMatches(node, codePoint, state),
          ))
    ) {
      return false;
    }

    // PCRE2 gives up at properties, which most shorthands and POSIX classes are with ucp, at a
    // negated class of one character, and at \H and \V
    const isKnown =
      items.every(
        (item) =>
          item.type !== "unicodeProperty" && !$.#isUcpProperty(item, state),
      ) &&
      (isClass
        ? !(node.negated && $.#hasOneCharacter(node))
        : !(node.negated && ["h", "v"].includes(node.letter)));

    if (!isKnown) return false;
    if (!isWide) return $.#characterMatchEnd(node, state, position) === null;

    // A class like [^\S\n] leaves out all the characters above U+007F
    if (node.negated) {
      return (
        isClass &&
        items.some((item) => item.negated && !["h", "v"].includes(item.letter))
      );
    }

    if (isClass && caseless) {
      // These are the only characters above U+007F with an ASCII case variant
      const isVariantTaken = [0x17f, 0x212a].some(
        (codePoint) =>
          $.#firstByteOf(codePoint, state) === byte &&
          $.#classMatches(node, codePoint, state),
      );

      if (
        isVariantTaken ||
        items.some((item) => (item.codePoint ?? item.to ?? 0) > 0x7f)
      ) {
        return false;
      }
    }

    return items.every(
      (item) =>
        !item.negated &&
        !$.#rangesOf(item, state).some(
          ([from, to]) =>
            $.#firstByteOf(from, state) <= byte &&
            byte <= $.#firstByteOf(to, state),
        ),
    );
  }

  // Returns the case variants that the character has for PCRE2, without the character itself.
  // Without unicode and ucp only ASCII letters have them.
  static #caseVariantsOf(codePoint, {ucp, unicode}) {
    const variants = caseVariants(codePoint);

    return unicode || ucp
      ? variants
      : variants.filter((variant) => Math.max(variant, codePoint) <= 0x7f);
  }

  // Returns the characters of a node that PCRE2 compiles to a single one, along with its case
  // variants when the case doesn't matter, or null for any other node.
  static #charactersOf(node, state) {
    if ($.#isLetterWithCases(node, state)) {
      return node.items.map((item) => item.codePoint ?? item.from);
    }

    const codePoint = $.#onlyCodePoint(node);
    if (codePoint === null) return null;

    return state.caseless
      ? [codePoint, ...$.#caseVariantsOf(codePoint, state)]
      : [codePoint];
  }

  // Returns the position after one match of a SINGLE_CHARACTER_TYPES node, or null
  // when it doesn't match. Inside a character most nodes match one byte with its
  // own value, and some the rest of the character.
  static #characterMatchEnd(node, state, position) {
    const {subject} = state;
    const codePoint = $.#subjectCodePointAt(state, position);

    if (codePoint === null) return null;

    let matches;

    switch (node.type) {
      case "class":
        matches =
          $.#classMatches(node, codePoint, state) !== node.negated &&
          (state.caseless ||
            !isTorn(position) ||
            !$.#isOneCharacterClass(node));
        break;

      case "classOperation":
        matches = $.#classOperationMatches(node, codePoint, state);
        break;

      case "dot":
        matches = state.dotall || !$.#isAtNewline(state, position);
        break;

      // \X matches one extended grapheme cluster, in byte mode too,
      // where a CRLF pair still forms a single cluster
      case "graphemeCluster": {
        if (isTorn(position)) return $.#tornClusterEnd(subject, position);

        const {checkStart} = state;

        const segment = $.#graphemeSegments(state).containing(
          position - checkStart,
        );

        const segmentStart = checkStart + segment.index;

        // Inside a cluster PCRE2 reads on from the position, without looking at what's
        // before it: after the woman in a woman scientist emoji \X matches only the
        // joiner. Only for a flag half it counts the halves before it.
        if (segmentStart !== position && !isFlagHalf(codePoint)) {
          return $.#clusterEnd(subject, position);
        }

        return segmentStart + segment.segment.length;
      }

      case "literal":
        matches =
          $.#codePointsEqual(node.codePoint, codePoint, state) &&
          (state.caseless || !isTorn(position));
        break;

      // \R matches CRLF as a pair or a single vertical whitespace char,
      // atomically: a matched pair is never given back, matching PCRE2
      // behavior
      case "newlineSequence":
        if (isInsideCrlf(subject, position + 1)) return position + 2;

        matches =
          NEWLINE_SEQUENCE_SINGLES[
            state.bsrAnycrlf ? "anycrlf" : "unicode"
          ].includes(codePoint);
        break;

      // \N follows the newline convention like dot, but ignores dotall
      case "notNewline":
        matches = !$.#isAtNewline(state, position);
        break;

      case "shorthand":
        matches = $.#shorthandHas(node, codePoint, state) !== node.negated;
        break;

      // \C matches one byte, which is a part of a character in unicode mode
      case "singleByte":
        return state.unicode
          ? nextBytePosition(subject, position)
          : position + 1;

      case "unicodeProperty":
        matches =
          $.#unicodePropertyMatches(node.name, codePoint, state.caseless) !==
          node.negated;
        break;
    }

    if (!matches) return null;

    return isTorn(position) && $.#takesRestOfCharacter(node, state)
      ? characterEnd(subject, position)
      : $.#nextPosition(state, position);
  }

  static #classItemsMatch(items, codePoint, state) {
    for (const item of items) {
      switch (item.type) {
        case "literal":
          if (codePoint === item.codePoint) return true;
          break;

        case "posixClass":
          if ($.#posixClassHas(item, codePoint, state) !== item.negated) {
            return true;
          }
          break;

        case "range":
          if (codePoint >= item.from && codePoint <= item.to) return true;
          break;

        case "shorthand":
          if ($.#shorthandHas(item, codePoint, state) !== item.negated) {
            return true;
          }
          break;

        case "unicodeProperty":
          if (
            $.#unicodePropertyMatches(item.name, codePoint, state.caseless) !==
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
    if ($.#classItemsMatch(node.items, codePoint, state)) return true;

    if (state.caseless) {
      // PCRE2 caseless classes fold literal and range members, while
      // shorthand, POSIX and property members stay fold-free type checks
      const foldableItems = node.items.filter(
        (item) => item.type === "literal" || item.type === "range",
      );

      for (const variant of caseVariants(codePoint)) {
        if ($.#classItemsMatch(foldableItems, variant, state)) {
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
        item.type !== "unicodeProperty" && !$.#isUcpProperty(item, state),
    );

    const ranges = listed.flatMap((item) => {
      const set = $.#rangesOf(item, state);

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

  // Returns whether an operand of an extended class, a class or another operation, matches
  // the code point. Each class applies its own negation and case folding, then the
  // operators combine the results.
  static #classOperandMatches(node, codePoint, state) {
    return node.type === "class"
      ? $.#classMatches(node, codePoint, state) !== node.negated
      : $.#classOperationMatches(node, codePoint, state);
  }

  static #classOperationMatches({operands, operator}, codePoint, state) {
    const matches = (operand) =>
      $.#classOperandMatches(operand, codePoint, state);

    const [first, second] = operands;

    switch (operator) {
      case "and":
        return operands.every(matches);

      case "not":
        return !matches(first);

      // An "or" can have a single operand
      case "or":
        return operands.some(matches);

      case "subtract":
        return matches(first) && !matches(second);

      case "xor":
        return matches(first) !== matches(second);
    }
  }

  // Returns the end of the extended grapheme cluster that starts at the position,
  // or with the given character put in front of the text there.
  static #clusterEnd(subject, position, firstChar = "") {
    // Only the start of the rest is read, since a global run can come here for
    // each character. The last two units can be cut from what follows them.
    for (let length = 32; ; length *= 2) {
      const text = firstChar + subject.slice(position, position + length);

      const clusterLength = ERTS.graphemeSegmenter.segment(text).containing(0)
        .segment.length;

      if (
        clusterLength < text.length - 2 ||
        position + length >= subject.length
      ) {
        return position + clusterLength - firstChar.length;
      }
    }
  }

  // Caseless equality follows Unicode simple case folding, which matches
  // both the PCRE2 caseless sets and the native JS /iu path, for literals
  // and backreferences alike.
  static #codePointsEqual(expected, actual, state) {
    if (expected === actual) return true;

    if (!state.caseless) return false;

    return caseVariants(actual).includes(expected);
  }

  // Returns true when the condition holds. An assertion is not handled here, since
  // it has to run as a part of the match.
  static #conditionHolds(condition, state) {
    switch (condition.kind) {
      // A DEFINE condition is never true, its content is only callable
      case "define":
        return false;

      case "group": {
        const numbers = resolveGroupNumbers(condition, state.groupNames);

        return numbers.some((number) => state.shared.captures[number] !== null);
      }

      case "recursion": {
        if (condition.number === null && condition.name === null) {
          return state.openCall !== null;
        }

        return resolveGroupNumbers(condition, state.groupNames).includes(
          state.openCall?.number,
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

  // Has the continuation run next, at the position. The loop in match() runs it, so
  // that a long match nests no JS calls.
  static #continueAt(state, position, continuation) {
    state.shared.position = position;

    return continuation;
  }

  // Has the continuation run next, at the position and in a new match frame.
  static #continueInFrame(state, position, continuation) {
    $.#enterFrame(state);

    return $.#continueAt(state, position, continuation);
  }

  // Returns how many copies of the item PCRE2 writes out for a repeat. Without a maximum
  // the last one loops. One that never runs is still there, since it can be called.
  static #copyCount({item, max, min}) {
    if (max !== null) return Math.max(max, 1);

    return item.type === "lookaround" ? min + 1 : Math.max(min, 1);
  }

  // Returns the state for the copy of a repeated item that a round runs, from the number
  // of rounds before it.
  static #copyState(node, state, count) {
    if (!state.hasThen) return state;

    const index = Math.min(count, $.#copyCount(node) - 1);
    if (index === 0) return state;

    const {end, start} = state.addresses.get(node.item);

    return {
      ...state,
      addressShift: state.addressShift + index * (end - start),
    };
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

    // PCRE2 takes the byte 0x85 inside a character for a newline of two bytes,
    // the length of U+0085. With the newline set to any, \C$ matches the C4 in
    // "ąa", the bytes C4 85 61, since the 85 and the 61 pass for a final newline.
    // That's a PCRE2 bug, copied on purpose to match the server.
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

  // Starts a new match frame, where PCRE2 does (RMATCH in its source).
  // match_limit bounds how many of them one start position takes, and
  // match_limit_recursion how many of them are inside each other.
  static #enterFrame(state) {
    const {shared} = state;

    if (++shared.steps > state.matchLimit) {
      throw new LimitSignal("match_limit");
    }

    if (shared.depth >= state.matchLimitRecursion) {
      throw new LimitSignal("match_limit_recursion");
    }

    shared.depth++;
  }

  // Fails at the position, which counts as looked at.
  static #failAt(state, position) {
    const {shared} = state;

    if (position > shared.furthestPosition) shared.furthestPosition = position;

    return $.#backtrack(state);
  }

  // Fails at a character that the item doesn't match, or at the end of the subject.
  // See #mismatchPosition() for what counts as looked at then.
  static #failAtCharacter(item, state, position, kind, start) {
    return $.#failAt(
      state,
      $.#mismatchPosition(item, state, position, kind, start),
    );
  }

  // Returns what PCRE2 knows about the starts of a match without looking at the text: bytes are
  // the ones that a match can start with, isAnchored tells whether only the first start is tried,
  // isComplete whether there are no other bytes, and isUnclear whether every start has to be tried.
  // With isLineStart, given alone, only the first start and the ones after a newline are tried.
  static #findKnownStarts(
    ast,
    state,
    {laterCharacter, neededCharacter, requiredByte = 0, skipsStartInsideLine},
    hasVerb,
  ) {
    if (skipsStartInsideLine) return {isLineStart: true};

    const isAnchored = $.#startsWithAnchor(ast, state);

    const firstByte = $.#firstByte(ast, state) ?? null;
    const knownByte = firstByte ?? $.#assertedByte(ast, state, false);
    const bytes = knownByte === null ? [] : $.#byteCases(knownByte, state);

    // With a later character PCRE2 always uses the byte, see putLaterCharacter()
    let isComplete = firstByte !== null || laterCharacter !== undefined;

    // PCRE2 doesn't use the byte that a lookahead asks for when it's also the last one that every
    // match has. The parsers give that one for a pattern with a verb. In any other pattern it's known
    // only when there's a needed character, and without unicode only when it's below U+0080.
    if (!isComplete && knownByte !== null) {
      if (hasVerb) {
        isComplete = bytes[0] !== requiredByte;
      } else if (
        neededCharacter !== undefined &&
        (state.unicode || bytes[0] <= 0x7f)
      ) {
        neededCharacter.lastIndex = 0;
        isComplete = !neededCharacter.test(String.fromCodePoint(bytes[0]));
      }
    }

    // When it uses no such byte, PCRE2 looks for the first characters of a match. It gives up on
    // them after entering 1000 groups, the copies that it makes of a repeated group included, and
    // it passes over only the first branch of an (a|b){0}.
    const isUnclear =
      !isComplete &&
      (countGroups(ast) >= 1000 || hasNode(ast, isSkippedAlternation));

    return {bytes, isAnchored, isComplete, isUnclear};
  }

  // Returns the first byte that PCRE2 knows every match to start with, twice its value and one
  // more when its case doesn't matter. Returns null when PCRE2 knows of none, and undefined for
  // a node that leaves the first byte to what comes after it. A port of the part of
  // compile_branch() that finds the first code unit.
  static #firstByte(node, state) {
    switch (node.type) {
      case "alternation": {
        const [first, ...rest] = $.#mapBranches(node, state, $.#firstByte);

        return rest.every((byte) => byte === first) ? first : null;
      }

      case "anchor":
        return node.kind === "lineStart" && state.multiline ? null : undefined;

      case "class":
      case "literal": {
        const characters = $.#charactersOf(node, state);
        if (characters === null || characters.length > 2) return null;

        const isCaseless = state.caseless || characters.length > 1;

        return isCaseless && state.unicode && characters[0] > 0x7f
          ? null
          : $.#firstByteOf(characters[0], state) * 2 + isCaseless;
      }

      case "concatenation": {
        let first;

        // PCRE2 goes back to the first byte from before an item that can be left out. Some
        // items don't save it, so it forgets the byte there: after \Ka\1? it knows of none.
        // Copied on purpose to match the server.
        let saved;

        for (const item of node.items) {
          if (item.type === "optionSetting") {
            state = applyOptionSetting(state, item);
            continue;
          }

          const isRepeat = item.type === "quantifier";
          const content = isRepeat ? item.item : item;

          const byte =
            first === undefined ? $.#firstByte(content, state) : undefined;

          if (byte !== undefined) {
            first = byte;

            if (
              content.type !== "verb" &&
              !$.#isDuplicateReference(content, state)
            ) {
              saved = null;
            }
          } else if (
            !isEmptyNegativeLookahead(item, state) &&
            !$.#keepsSavedByte(content, state)
          ) {
            saved = first;
          }

          if (isRepeat && item.min === 0) first = saved;
        }

        return first;
      }

      case "conditional": {
        const {condition, no, yes} = node;
        if (condition.kind === "define") return undefined;

        return no === null
          ? null
          : $.#firstByte({type: "alternation", branches: [yes, no]}, state);
      }

      case "lookaround":
      case "matchStartReset":
      case "optionSetting":
      case "startOption":
        return undefined;

      case "quantifier":
        return $.#firstByte({type: "concatenation", items: [node]}, state);

      case "verb":
        return node.verb === "accept" ? null : undefined;

      default:
        return node.content === undefined
          ? null
          : $.#firstByte(node.content, applyGroupOptions(state, node));
    }
  }

  // Returns the byte that a start at the position begins with, or null at the end of the text.
  static #firstByteAt({subject, unicode}, position) {
    if (position >= subject.length) return null;

    return unicode ? byteAt(subject, position) : subject.charCodeAt(position);
  }

  // Returns the first byte of the character. Without unicode PCRE2 keeps the low byte of a
  // case variant above U+00FF.
  static #firstByteOf(codePoint, {unicode}) {
    return unicode
      ? byteAt(String.fromCodePoint(codePoint), 0)
      : codePoint & 0xff;
  }

  // Returns the first item of a branch that find_firstassertedcu() looks at, with the state there,
  // or null when there's none. A port of first_significant_code().
  static #firstSignificantItem(branch, state) {
    for (const item of listItems(branch)) {
      if (item.type === "optionSetting") {
        state = applyOptionSetting(state, item);
        continue;
      }

      // The repeat of a condition that never holds is left out, and so is the condition
      if (isNeverEntered(item.item ?? item) || item.type === "startOption") {
        continue;
      }

      if (item.max === 0) {
        if (isSkippedAlternation(item)) return {item, state};
        continue;
      }

      // A possessive repeat of a lookaround is an atomic group
      const node =
        item.type === "quantifier" &&
        item.min === item.max &&
        item.mode !== "possessive"
          ? item.item
          : item;

      const isPassedOver =
        isWordBoundary(node) ||
        (node.type === "lookaround" &&
          !isPositiveLookahead(node) &&
          !isEmptyNegativeLookahead(item, state)) ||
        (node.type === "verb" &&
          node.name !== null &&
          !["accept", "fail"].includes(node.verb));

      if (!isPassedOver) return {item, state};
    }

    return null;
  }

  // Returns the grapheme segments of the subject from the check start on, kept per
  // subject, since finding the segment at a position in a fresh split walks the
  // subject from the start.
  static #graphemeSegments(state) {
    state.subjectCache.graphemeSegments ??= ERTS.graphemeSegmenter.segment(
      state.subject.slice(state.checkStart),
    );

    return state.subjectCache.graphemeSegments;
  }

  // Returns true for a class with one character in it, negated or not.
  static #hasOneCharacter({items}) {
    const [item] = items;

    return (
      items.length === 1 &&
      (item.type === "literal" ||
        (item.type === "range" && item.from === item.to))
    );
  }

  // Returns true when a newline sequence starts at the position. Inside a
  // character it's the byte's value that counts.
  static #isAtNewline(state, position) {
    return isTorn(position)
      ? NEWLINE_SINGLES[state.newline].includes(byteAt(state.subject, position))
      : newlineLengthAt(state.newline, state.subject, position) > 0;
  }

  // Returns true for a character that PCRE2 compiles to a property, because it has more
  // than one other case, like "k" or "s".
  static #isCaseSet(node, state) {
    if (!state.caseless || !(state.ucp || state.unicode)) return false;

    const codePoint = $.#onlyCodePoint(node);

    return codePoint !== null && caseVariants(codePoint).length > 1;
  }

  // Returns true for a backreference by a name that several groups have.
  static #isDuplicateReference(node, {groupNames}) {
    return (
      node.type === "backreference" &&
      resolveGroupNumbers(node, groupNames).length > 1
    );
  }

  // Returns true for a class with the two cases of one letter, like [Aa], which PCRE2 compiles
  // to a caseless character.
  static #isLetterWithCases({items, negated, type}, state) {
    if (type !== "class" || negated || items.length !== 2) return false;

    const [first, second] = items.map(
      ({codePoint, from, to}) => codePoint ?? (from === to ? from : undefined),
    );

    if (first === undefined || second === undefined) return false;

    // Also without unicode PCRE2 leaves [Kk] a class, since "k" has a third case variant
    return (
      caseVariants(first).length === 1 &&
      $.#caseVariantsOf(first, state)[0] === second
    );
  }

  // Returns true for a class that PCRE2 compiles like the one character in it.
  static #isOneCharacterClass(node) {
    return !node.negated && $.#hasOneCharacter(node);
  }

  // Returns true when a repeat can't stop at the position, because the literal that has to
  // follow it isn't there. The literal is always below U+0080, so reading one code unit is
  // enough, also inside a character, where it's the unit that the character starts with.
  static #isPassedOver(nextLiteral, {subject}, position) {
    return (
      nextLiteral !== null &&
      subject.charCodeAt(position) !== nextLiteral.codePoint
    );
  }

  // Returns true for an item that doesn't make PCRE2 save the first byte, see firstByte().
  static #keepsSavedByte(node, state) {
    switch (node.type) {
      case "anchor":
        return node.kind === "lineStart" || node.kind === "lineEnd";

      case "backreference":
      case "startOption":
      case "verb":
        return true;

      case "conditional":
        return node.condition.kind === "define";

      default:
        return $.#isCaseSet(node, state);
    }
  }

  // Returns true for a shorthand or a POSIX class that PCRE2 compiles to a property,
  // because ucp gives it other characters than the ones in the tables. \h, \v and the
  // ascii and blank classes never are.
  static #isUcpProperty(item, state) {
    const {letter, name, type} = item;

    const isChanged =
      type === "shorthand"
        ? UCP_SHORTHAND_CLASSES[letter] !== undefined
        : type === "posixClass" && UCP_POSIX_SETS[name] !== undefined;

    return isChanged && isReadWithUcp(item, state);
  }

  // Leaves an atomic group, an assertion or a call for good: drops the choices made
  // since it was entered, and what else ends with it. The depth stays, since
  // PCRE2 keeps the frames.
  static #leave(state, entry) {
    const {shared} = state;

    shared.choices.length = entry.height;
    shared.openGroups = entry.openGroups;
  }

  // Returns the position after the first UTF-8 byte that differs from the
  // character's bytes, or the given position when there are fewer bytes left than
  // the character has.
  static #literalMismatchEnd(character, subject, position) {
    const text = String.fromCodePoint(character);
    let mismatchEnd = null;
    let subjectPosition = position;

    for (
      let textPosition = 0;
      textPosition < text.length;
      textPosition = nextBytePosition(text, textPosition)
    ) {
      if (subjectPosition >= subject.length) return position;

      const nextPosition = nextBytePosition(subject, subjectPosition);

      if (byteAt(text, textPosition) !== byteAt(subject, subjectPosition)) {
        mismatchEnd ??= nextPosition;
      }

      subjectPosition = nextPosition;
    }

    return mismatchEnd;
  }

  // Counts the position as looked at.
  static #lookAt({shared}, position) {
    if (position > shared.furthestPosition) shared.furthestPosition = position;
  }

  // Returns what the function gives for each branch. An option setting in a branch also applies
  // to the branches after it.
  static #mapBranches({branches}, state, callback) {
    return branches.map((branch) => {
      const result = callback(branch, state);
      state = $.#stateAfterBranchOptions(branch, state);

      return result;
    });
  }

  // Returns what #leave() needs to go back to.
  static #markEntry({shared}) {
    return {
      height: shared.choices.length,
      openGroups: shared.openGroups,
    };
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
          position > state.checkStart &&
          $.#shorthandHas(
            WORD_SHORTHAND,
            $.#subjectCodePointAt(state, $.#previousStart(state, position)),
            state,
          );

        const atCodePoint = $.#subjectCodePointAt(state, position);

        const atIsWord =
          atCodePoint !== null &&
          $.#shorthandHas(WORD_SHORTHAND, atCodePoint, state);

        // PCRE2 looks at the character after the position, if there is one
        if (atCodePoint !== null) {
          $.#lookAt(state, $.#mismatchPosition(node, state, position));
        }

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

    return holds
      ? $.#continueAt(state, position, continuation)
      : $.#failAt(state, position);
  }

  // Runs a matcher once and locks its first match in: the match is never
  // backtracked into. The matcher receives the continuation to call with its end
  // position. PCRE2 keeps the frames of the match, so the continuation runs as
  // deep as the match ended.
  static #matchAtomically(matcher, state, continuation) {
    const entry = $.#markEntry(state);

    return matcher((endPosition) => {
      $.#leave(state, entry);

      return $.#continueAt(state, endPosition, continuation);
    });
  }

  // Tries the branches of an alternation in order. The matcher receives a branch,
  // the state it runs with and its index. The catcher returns the function that tells
  // which signals of a (*THEN) end at the branch it receives.
  static #matchBranches(branches, state, position, catcher, matcher) {
    let branchState = state;
    let index = -1;

    const matchNext = () => {
      // Option settings leak lexically into subsequent branches, matching PCRE2
      // behavior
      if (index >= 0) {
        branchState = $.#stateAfterBranchOptions(branches[index], branchState);
      }

      index++;

      const branch = branches[index];

      // (*THEN) skips to the next branch of the innermost alternation it's in
      if (index < branches.length - 1) {
        $.#pushChoice(state, position, matchNext, catcher(branch));
      } else if (state.hasThen) {
        // After the last branch the alternation fails
        $.#pushChoice(
          state,
          position,
          () => $.#backtrack(state),
          catcher(branch),
        );
      }

      return matcher(branch, branchState, index);
    };

    return matchNext();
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

  // Matches a repeat of a single-character item. The rounds run in a loop, with one
  // choice at a time for the whole repeat.
  //
  // Where a round starts inside a character or can stop inside one, PCRE2 doesn't
  // give back what it took: a greedy repeat gives back whole characters, also the
  // one that it started inside of, and a lazy one takes one byte at a time, except
  // for a lazy \C at the start of a character, which takes all of it.
  //
  // The next literal is the one that has to follow the repeat, caseful and below U+0080,
  // or null when there's none. The repeat passes over the positions without it in a loop,
  // which counts the same steps as trying to go on from each of them, but is faster.
  static #matchCharacterRepeat(
    node,
    state,
    position,
    continuation,
    nextLiteral = null,
  ) {
    const {item, max, min, mode} = node;
    const isPossessive = mode === "possessive";

    // The ungreedy option swaps the meaning of greedy and lazy
    const isLazy = !isPossessive && (mode === "lazy") !== state.ungreedy;

    const repeatStart = position;
    let count = 0;

    for (; count < min; count++) {
      // PCRE2 compiles the first repeat of {1,n} like an item without a
      // quantifier
      const kind = min === 1 && max !== null ? "single" : "required";
      const end = $.#repeatEnd(item, state, position, kind);

      if (end === null) {
        return $.#failAtCharacter(item, state, position, kind, repeatStart);
      }

      position = end;
    }

    if (min === max) return $.#continueAt(state, position, continuation);

    if (isLazy) {
      const takeOne = (from) => {
        const end = $.#repeatEnd(item, state, from, "lazy");

        if (end === null) return $.#failAtCharacter(item, state, from, "lazy");

        count++;

        return stopAt(end);
      };

      const stopAt = (end) => {
        while (
          (max === null || count < max) &&
          $.#isPassedOver(nextLiteral, state, end)
        ) {
          $.#passOver(state, end);

          const nextEnd = $.#repeatEnd(item, state, end, "lazy");

          if (nextEnd === null) {
            return $.#failAtCharacter(item, state, end, "lazy");
          }

          count++;
          end = nextEnd;
        }

        if (max === null || count < max) $.#pushChoice(state, end, takeOne);

        return $.#continueInFrame(state, end, continuation);
      };

      return stopAt(position);
    }

    const start = position;

    for (; max === null || count < max; count++) {
      const end = $.#repeatEnd(item, state, position, "greedy");

      if (end === null) break;

      position = end;
    }

    if (isPossessive) return $.#continueAt(state, position, continuation);

    const giveBack = (from) =>
      stopAt($.#previousPosition(item, state, from, start));

    const stopAt = (end) => {
      while (end > start && $.#isPassedOver(nextLiteral, state, end)) {
        $.#passOver(state, end);
        end = $.#previousPosition(item, state, end, start);
      }

      if (end > start) {
        $.#pushChoice(state, end, giveBack);

        return $.#continueInFrame(state, end, continuation);
      }

      // At its first position a greedy repeat goes on in the same frame, unless it
      // repeats a class
      return item.type === "classOperation" ||
        (item.type === "class" && !$.#hasOneCharacter(item))
        ? $.#continueInFrame(state, end, continuation)
        : $.#continueAt(state, end, continuation);
    };

    return stopAt(position);
  }

  static #matchConditional(node, state, position, continuation) {
    const {shared} = state;
    const {condition, no, yes} = node;

    const matchBranch = (holds) => {
      const branch = holds ? yes : no;

      if (branch === null) return $.#continueAt(state, position, continuation);

      // Option settings leak lexically from the yes branch into the no
      // branch, matching PCRE2 behavior
      const branchState = holds
        ? state
        : $.#stateAfterBranchOptions(yes, state);

      return $.#matchNode(branch, branchState, position, continuation);
    };

    if (condition.kind !== "assertion") {
      return matchBranch($.#conditionHolds(condition, state));
    }

    // PCRE2 runs a negated assertion like a positive one here, so a match keeps its
    // captures, and only the branches swap
    const {negated} = condition.assertion;
    const assertion = {...condition.assertion, negated: false};
    const {depth, reportedStart} = shared;
    const entry = $.#markEntry(state);

    // The choice is below the ones of the assertion, whose branches (*THEN) tries first
    $.#pushChoice(state, position, () => matchBranch(negated), isDeciding);

    return $.#matchNode(assertion, state, position, () => {
      $.#leave(state, entry);

      // An assertion condition retains its captures, but no \K start
      shared.depth = depth;
      shared.reportedStart = reportedStart;

      return matchBranch(!negated);
    });
  }

  // Matches the content of a group, a subroutine call or the whole pattern. PCRE2
  // starts a frame for each branch, but without a (*THEN) in the pattern the last
  // branch of a non-capturing group runs in the frame around it. See #matchBranches()
  // for the catcher.
  static #matchGroupContent(
    content,
    state,
    position,
    continuation,
    isLastFramed = true,
    catcher = (branch) => $.#thenCatcher(content, branch, state),
  ) {
    if (content.type !== "alternation") {
      // After start options the branches of the pattern are an item of their own
      if (isLastFramed && content.items?.at(-1)?.type !== "alternation") {
        $.#enterFrame(state);
      }

      return $.#matchNode(content, state, position, continuation);
    }

    const {branches} = content;

    return $.#matchBranches(
      branches,
      state,
      position,
      catcher,
      (branch, branchState, index) => {
        if (isLastFramed || index < branches.length - 1) $.#enterFrame(state);

        return $.#matchNode(branch, branchState, position, continuation);
      },
    );
  }

  // Matches a lookaround assertion. All lookarounds are zero-width: the
  // continuation runs at the original position. Atomic lookarounds lock the
  // first internal match in, non-atomic ones retry internal alternatives
  // when the continuation fails.
  static #matchLookaround(node, state, position, continuation) {
    const {shared} = state;
    const {depth, openGroups, reportedStart} = shared;
    const entry = $.#markEntry(state);
    const fail = () => $.#failAt(state, position);

    const proceed = () => {
      shared.openGroups = openGroups;

      return $.#continueAt(state, position, continuation);
    };

    // Runs when an (*ACCEPT) ends the assertion, which keeps its captures, but no \K start
    const accept = () => {
      if (node.negated) return fail();

      shared.depth = depth;
      shared.reportedStart = reportedStart;

      return proceed();
    };

    // In PCRE2 only (*THEN) ends at a positive assertion, which then fails. The other verbs
    // go on through it. A negative one succeeds with any verb but a named (*SKIP), also when
    // it comes from an assertion in the negative one.
    $.#pushChoice(
      state,
      position,
      node.negated ? proceed : fail,
      node.negated ? isDeciding : isThen,
      {accept},
    );

    // An (*ACCEPT) in the assertion captures only the groups opened in it
    shared.openGroups = null;

    const succeed = (endPosition) => {
      $.#lookAt(state, endPosition);

      if (node.negated || node.atomic) $.#leave(state, entry);

      if (node.negated) return fail();

      // A later (*THEN) or (*ACCEPT) still ends at an atomic assertion, unless (*ACCEPT)
      // ended it. In a non-atomic one the choices that catch them are still there.
      if (node.atomic && (state.hasThen || state.assertionAccepts.size > 0)) {
        $.#pushChoice(state, position, () => $.#backtrack(state), isThen, {
          accept,
        });
      }

      return proceed();
    };

    return node.direction === "ahead"
      ? $.#matchGroupContent(
          node.content,
          state,
          position,
          succeed,
          true,
          catchAnyThen,
        )
      : $.#matchLookbehind(node, state, position, succeed);
  }

  // Matches the content of a lookbehind. Each of its top-level branches goes
  // back by its own number of whole characters, and one of variable length tries
  // the longest first. A branch that would go back past the check start fails, see
  // RegexEngine.checkStart().
  static #matchLookbehind(node, state, position, continuation) {
    const {checkStart, subject, unicode} = state;

    const branches =
      node.content.type === "alternation"
        ? node.content.branches
        : [node.content];

    const matchBranch = (branch, branchState, index) => {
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

      if (unicode && max > 0 && position > checkStart) {
        const last = state.lookbehindStarts.get(branch);

        from = previousCharacterStart(subject, position);
        count = 1;

        // One character further than the last time, the start is known. Going
        // back all the way at every position is slow for a long lookbehind.
        if (last?.position === from) {
          count = Math.min(last.count + 1, max);
          from =
            last.count < max ? checkStart : characterEnd(subject, last.from);
        }

        while (count < max && from > checkStart) {
          from = previousCharacterStart(subject, from);
          count++;
        }

        state.lookbehindStarts.set(branch, {count, from, position});
      }

      if (count < min) return $.#backtrack(state);

      if (!isVariable) {
        return $.#matchNode(branch, branchState, from, continuation);
      }

      // PCRE2 checks where the content ends only when its length varies.
      //
      // PCRE2 bug, copied on purpose to match the server: the starts move by
      // whole characters, so when \C stopped inside a character, a branch of
      // variable length never ends at the position. On "é" in unicode mode
      // \C(?<=é?) doesn't match, though é? can be empty and \C(?<=é) matches.
      const finishBranch = (endPosition) =>
        endPosition === position
          ? continuation(endPosition)
          : $.#failAt(state, endPosition);

      const matchFrom = (branchStart) => {
        if (count > min) $.#pushChoice(state, branchStart, matchShorter);

        $.#enterFrame(state);

        return $.#matchNode(branch, branchState, branchStart, finishBranch);
      };

      const matchShorter = (branchStart) => {
        count--;

        return matchFrom(
          unicode ? characterEnd(subject, branchStart) : branchStart + 1,
        );
      };

      return matchFrom(from);
    };

    return $.#matchBranches(
      branches,
      state,
      position,
      catchAnyThen,
      (branch, branchState, index) => {
        $.#enterFrame(state);

        return matchBranch(branch, branchState, index);
      },
    );
  }

  // Matches a node and returns what to run next, or null when the match is over. A
  // match goes on with the continuation, a failure with the last choice.
  static #matchNode(node, state, position, continuation) {
    switch (node.type) {
      // Only the branches of a pattern with start options get here
      case "alternation":
        return $.#matchGroupContent(node, state, position, continuation);

      case "anchor":
        return $.#matchAnchor(node, state, position, continuation);

      case "atomicGroup":
        return $.#matchAtomically(
          (matcherContinuation) =>
            $.#matchGroupContent(
              node.content,
              state,
              position,
              matcherContinuation,
            ),
          state,
          (endPosition) => {
            const {content} = node;

            // The end of the last branch still catches a (*THEN) after the group has ended.
            // That matters in a repeat, where an earlier part of the pattern can run later.
            if (state.hasThen && content.type === "alternation") {
              $.#pushChoice(
                state,
                endPosition,
                () => $.#backtrack(state),
                $.#thenCatcher(content, content.branches.at(-1), state),
              );
            }

            return $.#continueAt(state, endPosition, continuation);
          },
        );

      case "backreference": {
        const capture = $.#referencedCapture(node, state);

        // A reference to a group that didn't participate fails,
        // unlike in JS, where it matches empty
        if (capture === undefined) return $.#failAt(state, position);

        const endPosition = $.#matchCapturedText(state, capture, position);

        return endPosition === null
          ? $.#failAt(state, position)
          : $.#continueAt(state, endPosition, continuation);
      }

      case "concatenation":
        return $.#matchSequence(node.items, 0, state, position, continuation);

      case "conditional":
        return $.#matchConditional(node, state, position, continuation);

      case "group": {
        const {shared} = state;
        const {openGroups} = shared;
        const {number} = node;

        // Track the open group so (*ACCEPT) can capture it mid-content
        shared.openGroups = {number, outer: openGroups, start: position};

        return $.#matchGroupContent(
          node.content,
          state,
          position,
          (endPosition) => {
            $.#setCapture(state, number, position, endPosition);
            shared.openGroups = openGroups;

            return $.#continueAt(state, endPosition, continuation);
          },
        );
      }

      case "lookaround":
        return $.#matchLookaround(node, state, position, continuation);

      // \K resets the reported match start to the current position
      case "matchStartReset":
        state.shared.reportedStart = position;

        return $.#continueAt(state, position, continuation);

      case "branchResetGroup":
      case "nonCapturingGroup":
      case "optionGroup":
        return $.#matchGroupContent(
          node.content,
          node.type === "optionGroup" ? applyOptionSetting(state, node) : state,
          position,
          continuation,
          state.hasThen,
        );

      // A standalone option setting has nothing left in its scope, and start
      // options are compile metadata that match nothing
      case "optionSetting":
      case "startOption":
        return $.#continueAt(state, position, continuation);

      case "quantifier":
        return $.#matchQuantifier(node, state, position, continuation);

      case "subroutine":
        return $.#matchSubroutine(node, state, position, continuation);

      case "verb":
        return $.#matchVerb(node, state, position, continuation);

      default: {
        if (!SINGLE_CHARACTER_TYPES.has(node.type)) {
          // TODO: shrink as remaining interpreter features are implemented
          Interpreter.raiseNotYetPortedError(
            "re",
            "run",
            3,
            `the ${node.type} part of a pattern`,
          );
        }

        const end = $.#characterMatchEnd(node, state, position);

        return end === null
          ? $.#failAtCharacter(node, state, position)
          : $.#continueAt(state, end, continuation);
      }
    }
  }

  // Matches a possessive repeat of anything longer than one character, which never
  // gives back a round. Like in PCRE2, it's an atomic group around the greedy repeat,
  // but without a maximum the rounds past the required ones run in a loop, which
  // needs no atomic group of its own. A lookaround never runs in a loop.
  static #matchPossessiveRepeat(node, state, position, continuation) {
    const {item, max, min} = node;
    const isLookaround = item.type === "lookaround";
    const isLoop = max === null && !isLookaround;

    // PCRE2 ignores a quantifier on a group that's never entered, since its condition
    // is always false and it has no other branch
    if (
      item.type === "conditional" &&
      item.no === null &&
      ["define", "version"].includes(item.condition.kind) &&
      !$.#conditionHolds(item.condition, state)
    ) {
      return $.#continueAt(state, position, continuation);
    }

    const matchRounds = (requiredCount, canStop, roundsContinuation) =>
      $.#matchRepetitions(
        {...node, max: requiredCount, min: requiredCount},
        state,
        position,
        0,
        false,
        (loopStart) =>
          $.#matchPossessiveRounds(
            node,
            state,
            loopStart,
            canStop,
            roundsContinuation,
          ),
      );

    if (isLoop && min <= 1) return matchRounds(0, min === 0, continuation);

    // PCRE2 writes out the required calls in front of the loop, without an atomic
    // group, so they can still match in another way
    if (isLoop && item.type === "subroutine") {
      return matchRounds(min, true, continuation);
    }

    return $.#matchAtomically(
      (matcherContinuation) => {
        // PCRE2 has a frame for the atomic group, unless the maximum is 0. It has
        // one around a lookaround too, which isn't counted here.
        if (!isLookaround && max !== 0) $.#enterFrame(state);

        // The last required round is the first one of the loop
        return isLoop
          ? matchRounds(min - 1, false, matcherContinuation)
          : $.#matchRepetitions(
              node,
              state,
              position,
              0,
              false,
              matcherContinuation,
            );
      },
      state,
      continuation,
    );
  }

  // Matches as many rounds of a possessive repeat as it can. Each round starts from
  // the frame around the repeat, and nothing of it but its captures is kept when it
  // ends, so the repeat takes no more memory or depth for more rounds.
  static #matchPossessiveRounds(node, state, position, canStop, continuation) {
    const {shared} = state;
    const {item} = node;
    const {depth} = shared;
    const entry = $.#markEntry(state);
    const itemState = $.#copyState(node, state, Infinity);

    const roundState =
      item.type === "optionGroup"
        ? applyOptionSetting(itemState, item)
        : itemState;

    const matchRound = (start, canStopAtStart) => {
      if (canStopAtStart) $.#pushChoice(state, start, continuation);

      const endRound = (end) => {
        if (item.type === "group") {
          $.#setCapture(state, item.number, start, end);
        }

        $.#leave(state, entry);
        shared.depth = depth;

        // An empty round would repeat forever, so it ends the repeat, but it counts
        // and keeps its captures
        return end === start
          ? $.#continueAt(state, end, continuation)
          : matchRound(end, true);
      };

      if (!GROUP_TYPES.has(item.type)) {
        $.#enterFrame(state);

        return $.#matchNode(item, itemState, start, endRound);
      }

      // Track the open group so (*ACCEPT) can capture it mid-content
      if (item.type === "group") {
        shared.openGroups = {
          number: item.number,
          outer: entry.openGroups,
          start,
        };
      }

      return $.#matchGroupContent(item.content, roundState, start, endRound);
    };

    return matchRound(position, canStop);
  }

  static #matchQuantifier(node, state, position, continuation) {
    if (SINGLE_CHARACTER_TYPES.has(node.item.type)) {
      return $.#matchCharacterRepeat(node, state, position, continuation);
    }

    if (node.item.type === "backreference") {
      return $.#matchReferenceRepeat(node, state, position, continuation);
    }

    if (node.mode === "possessive") {
      return $.#matchPossessiveRepeat(node, state, position, continuation);
    }

    // The ungreedy option swaps the meaning of greedy and lazy
    const isLazy = (node.mode === "lazy") !== state.ungreedy;

    return $.#matchRepetitions(node, state, position, 0, isLazy, continuation);
  }

  // Matches a repeat of a backreference in a loop, like #matchCharacterRepeat().
  // PCRE2 starts a frame for what follows the repeat at every position it tries.
  static #matchReferenceRepeat(node, state, position, continuation) {
    const {item, max, min, mode} = node;
    const isPossessive = mode === "possessive";
    const isLazy = !isPossessive && (mode === "lazy") !== state.ungreedy;
    const capture = $.#referencedCapture(item, state);

    if (capture === undefined) {
      return min === 0
        ? $.#continueAt(state, position, continuation)
        : $.#failAt(state, position);
    }

    // An empty text matches any number of times
    if (capture.start === capture.end) {
      return $.#continueAt(state, position, continuation);
    }

    let count = 0;

    for (; count < min; count++) {
      const end = $.#matchCapturedText(state, capture, position);

      if (end === null) return $.#failAt(state, position);

      position = end;
    }

    if (min === max) return $.#continueAt(state, position, continuation);

    if (isLazy) {
      const takeOne = (from) => {
        const end = $.#matchCapturedText(state, capture, from);

        if (end === null) return $.#failAt(state, from);

        // A group that a \C ended before its start can match without moving on,
        // which would repeat forever
        if (end === from) return $.#backtrack(state);

        count++;

        return stopAt(end);
      };

      const stopAt = (end) => {
        if (max === null || count < max) $.#pushChoice(state, end, takeOne);

        return $.#continueInFrame(state, end, continuation);
      };

      return stopAt(position);
    }

    // The positions that the repeat can go back to
    const ends = [position];

    for (; max === null || count < max; count++) {
      const end = $.#matchCapturedText(state, capture, position);

      if (end === null || end === position) break;

      ends.push(end);
      position = end;
    }

    if (isPossessive) return $.#continueAt(state, position, continuation);

    const stopAtLast = () => {
      const end = ends.pop();

      if (ends.length > 0) $.#pushChoice(state, end, stopAtLast);

      return $.#continueInFrame(state, end, continuation);
    };

    return stopAtLast();
  }

  // Matches the rounds of a greedy or lazy repeat, from the one after the given count on.
  static #matchRepetitions(node, state, position, count, isLazy, continuation) {
    const {item, min} = node;

    // A lookaround always matches nothing, so PCRE2 runs it at most once more than
    // required when there's no maximum
    const max =
      node.max === null && item.type === "lookaround" ? min + 1 : node.max;

    const canStop = count >= min;
    const canContinue = max === null || count < max;

    if (!canContinue) return $.#continueAt(state, position, continuation);

    const matchItem = () => {
      const itemState = $.#copyState(node, state, count);

      return $.#matchNode(item, itemState, position, (nextPosition) => {
        // Without a maximum PCRE2 loops over the last required round, or over an optional
        // one when none is required. An empty round would repeat forever there, so it ends
        // the repeat, but it counts and keeps its captures. With a maximum an empty round
        // is like any other.
        if (max === null && nextPosition === position && count + 1 >= min) {
          return $.#continueAt(state, position, continuation);
        }

        return $.#matchRepetitions(
          node,
          state,
          nextPosition,
          count + 1,
          isLazy,
          continuation,
        );
      });
    };

    if (!canStop) return matchItem();

    // Where the repeat can both stop and go on, PCRE2 starts a frame for what it
    // tries first
    if (isLazy) {
      $.#pushChoice(state, position, matchItem);

      return $.#continueInFrame(state, position, continuation);
    }

    $.#pushChoice(state, position, continuation);
    $.#enterFrame(state);

    return matchItem();
  }

  static #matchSequence(items, itemIndex, state, position, continuation) {
    for (; itemIndex < items.length; itemIndex++) {
      const item = items[itemIndex];

      if (item.type === "optionSetting") {
        // An inline option setting applies to the rest of the enclosing group
        state = applyOptionSetting(state, item);
      } else if (SINGLE_CHARACTER_TYPES.has(item.type)) {
        const end = $.#characterMatchEnd(item, state, position);

        if (end === null) return $.#failAtCharacter(item, state, position);

        position = end;
      } else if (itemIndex === items.length - 1) {
        return $.#matchNode(item, state, position, continuation);
      } else {
        const matchRest = (nextPosition) =>
          $.#matchSequence(
            items,
            itemIndex + 1,
            state,
            nextPosition,
            continuation,
          );

        if (
          item.type === "quantifier" &&
          SINGLE_CHARACTER_TYPES.has(item.item.type)
        ) {
          const nextItem = items[itemIndex + 1];

          const isKnownNext =
            nextItem.type === "literal" &&
            nextItem.codePoint < 0x80 &&
            !state.caseless;

          return $.#matchCharacterRepeat(
            item,
            state,
            position,
            matchRest,
            isKnownNext ? nextItem : null,
          );
        }

        return $.#matchNode(item, state, position, matchRest);
      }
    }

    return $.#continueAt(state, position, continuation);
  }

  static #matchSubroutine(node, state, position, continuation) {
    const {shared} = state;
    const number = resolveGroupNumbers(node, state.groupNames)[0];
    const {flags, node: target} = state.subroutines.get(number);
    const {captures, depth, furthestPosition} = shared;

    // Without this check a group that calls itself at the same position never
    // ends. PCRE2 gives up on the whole match then, also with report_errors,
    // unless it looked further ahead in the text since the last such call.
    // That's why (a|(?1)c)$ still matches "acc": each call gets to one more c.
    let lastCall = state.openCall;

    while (lastCall !== null && lastCall.number !== number) {
      lastCall = lastCall.outerCall;
    }

    if (
      lastCall?.position === position &&
      lastCall.furthestPosition === furthestPosition
    ) {
      throw new RecursionLoopSignal();
    }

    const entry = $.#markEntry(state);

    // Captures set inside a call are restored when it ends
    const finishCall = (endPosition) => {
      shared.captures = captures;

      return $.#continueAt(state, endPosition, continuation);
    };

    let {content} = target;

    if (number === 0) {
      // After start options the branches of the pattern are an item of their own
      const lastItem = target.items?.at(-1);
      content = lastItem?.type === "alternation" ? lastItem : target;
    }

    const callState = {
      ...state,
      ...flags,
      // (*ACCEPT) ends the call successfully at its position, unless it's written in an
      // assertion
      accept: (endPosition) => {
        $.#leave(state, entry);
        shared.depth = depth;

        return finishCall(endPosition);
      },
      // PCRE2 calls the first copy of a repeated group
      addressShift: 0,
      openCall: {
        content: content,
        furthestPosition: furthestPosition,
        number: number,
        outerCall: state.openCall,
        position: position,
      },
    };

    // The other verbs make the call fail. A verb that runs after the call ended
    // isn't the call's, but PCRE2 only compares the number of the called group, so
    // one in an outer call of the same group makes this call fail too. Copied on
    // purpose to match the server.
    $.#pushChoice(
      state,
      position,
      () => $.#backtrack(state),
      (signal) => signal.call?.number === number,
    );

    return $.#continueAt(state, position, () =>
      number === 0
        ? $.#matchGroupContent(target, callState, position, finishCall)
        : $.#matchNode(target, callState, position, finishCall),
    );
  }

  // Matches a backtracking control verb. FAIL and MARK act locally, the
  // other verbs send a signal when backtracked into, which goes to their
  // handling boundary.
  static #matchVerb(node, state, position, continuation) {
    const {shared} = state;

    const matchRest = (onFailure) => {
      if (onFailure !== undefined) {
        $.#pushChoice(state, position, onFailure);
      }

      return $.#continueInFrame(state, position, continuation);
    };

    const signalWith = (SignalClass, argument) =>
      $.#unwind(state, new SignalClass(state.openCall, argument));

    switch (node.verb) {
      case "accept":
        // Groups still open at this point are captured up to here, but not in a call, which
        // doesn't pass its captures out
        for (
          let openGroup = state.openCall === null ? shared.openGroups : null;
          openGroup !== null;
          openGroup = openGroup.outer
        ) {
          $.#setCapture(state, openGroup.number, openGroup.start, position);
        }

        return state.assertionAccepts.has(node)
          ? $.#acceptAssertion(state, position)
          : state.accept(position);

      case "commit":
        return matchRest(() => signalWith(CommitSignal));

      case "fail":
        return $.#failAt(state, position);

      case "mark":
        // Like the frame PCRE2 has for the mark, the choice is gone once an atomic group
        // or lookaround around it has ended, or a verb signal has passed it
        $.#pushChoice(state, position, () => $.#backtrack(state), null, {
          markName: node.name,
        });

        return matchRest();

      case "prune":
        return matchRest(() => signalWith(PruneSignal));

      case "skip":
        if (node.name === null) {
          return matchRest(() => signalWith(SkipSignal, position));
        }

        if (++shared.skipArgCount <= shared.ignoredSkipArgCount) {
          return $.#continueAt(state, position, continuation);
        }

        return matchRest(() => signalWith(SkipArgSignal, node.name));

      case "then":
        return matchRest(() =>
          signalWith(
            ThenSignal,
            state.addresses.get(node).start + state.addressShift,
          ),
        );

      default:
        throw new Error(`unsupported verb for interpretation: ${node.verb}`);
    }
  }

  // Returns the position that counts as looked at when the item doesn't match.
  // What counts as looked at is where PCRE2 has moved to by then. That's usually
  // past the character, but some items compare it before they move, and which ones
  // do differs between a single item and the rounds of a repeat. The kind is the
  // round's one, like in #repeatEnd(), and the start is where the repeat began.
  static #mismatchPosition(
    item,
    state,
    position,
    kind = "single",
    start = position,
  ) {
    const {caseless, subject, ucp, unicode} = state;

    if (position === subject.length) {
      // PCRE2 checks at once that there's enough text for all the required rounds
      // of an item that matches anything
      const isCheckedAtOnce =
        kind === "required" &&
        (item.type === "singleByte" ||
          (!unicode &&
            (item.type === "dot"
              ? state.dotall
              : item.type !== "notNewline" &&
                $.#takesRestOfCharacter(item, state))));

      return isCheckedAtOnce ? start : position;
    }

    const isRepeated = kind !== "single";
    const nextPosition = $.#nextPosition(state, position);

    switch (item.type) {
      case "class":
      case "literal": {
        if (item.type === "class" && !$.#hasOneCharacter(item)) break;

        const {codePoint, from} = item.items?.[0] ?? item;
        const character = codePoint ?? from;

        // PCRE2 compiles a character with more than one other case, like "k" or
        // "s", to a property
        if (
          caseless &&
          (ucp || unicode) &&
          caseVariants(character).length > 1
        ) {
          break;
        }

        if (item.negated) {
          return isRepeated && caseless && !unicode ? position : nextPosition;
        }

        const isMultibyte = unicode && character > 0x7f;

        if (isMultibyte ? isRepeated : caseless) {
          return position;
        }

        if (unicode && !caseless) {
          return $.#literalMismatchEnd(character, subject, position);
        }

        break;
      }

      // Only a newline fails these
      case "dot":
      case "notNewline":
        return position;

      case "shorthand":
        if (
          kind === "required" &&
          ["d", "s", "w"].includes(item.letter) &&
          !$.#isUcpProperty(item, state) &&
          !(item.letter === "d" && item.negated && unicode)
        ) {
          return position;
        }
        break;
    }

    return nextPosition;
  }

  // Returns the next item of a sequence from the index on that matters to where a match can
  // start, with its index and the state there, or null when there's none. It passes over option
  // settings, word boundaries and lookarounds. A possessive repeat of a lookaround is an atomic
  // group.
  static #nextItem(items, index, state) {
    for (; index < items.length; index++) {
      const item = items[index];
      const node =
        item.type === "quantifier" && item.min === item.max ? item.item : item;

      if (item.type === "optionSetting") {
        state = applyOptionSetting(state, item);
        continue;
      }

      if (item.type === "startOption") continue;

      if (item.max === 0) {
        // PCRE2 leaves out a{0}, but it keeps (a){0}, since a call can need the group
        if (
          SINGLE_CHARACTER_TYPES.has(node.type) ||
          node.type === "backreference"
        ) {
          continue;
        }

        return {index, item, state};
      }

      if (
        !isWordBoundary(node) &&
        (node.type !== "lookaround" ||
          item.mode === "possessive" ||
          isEmptyNegativeLookahead(item, state))
      ) {
        return {index, item, state};
      }
    }

    return null;
  }

  // Returns the position after the code point at the position, or after the byte
  // when the position is inside a character.
  static #nextPosition(state, position) {
    if (!state.unicode) return position + 1;

    return isTorn(position)
      ? nextBytePosition(state.subject, position)
      : characterEnd(state.subject, position);
  }

  // Returns a map with a start and an end for each node, which say where it is in PCRE2's
  // compiled pattern: they are in the same order there, but they aren't PCRE2's offsets. A
  // repeated item has room for all its copies, and what's in it holds the numbers of the
  // first one, see #copyState().
  static #numberNodes(ast) {
    const addresses = new Map();
    let next = 0;

    const visit = (node) => {
      const start = next++;

      switch (node.type) {
        case "alternation":
          node.branches.forEach(visit);
          break;

        case "concatenation":
          node.items.forEach(visit);
          break;

        case "conditional":
          if (node.condition.kind === "assertion") {
            visit(node.condition.assertion);
          }

          visit(node.yes);
          if (node.no !== null) visit(node.no);
          break;

        case "quantifier": {
          const itemStart = next;

          visit(node.item);
          next = itemStart + (next - itemStart) * $.#copyCount(node);
          break;
        }

        default:
          if (node.content !== undefined) visit(node.content);
      }

      addresses.set(node, {end: next, start});
    };

    visit(ast);

    return addresses;
  }

  // Counts what trying the next literal of a repeat counts at a position without it: one
  // step and what was looked at. The depth doesn't change, since the frame ends.
  static #passOver(state, position) {
    const {shared, subject, unicode} = state;

    $.#enterFrame(state);
    shared.depth--;

    // Most positions of a greedy repeat were looked at already
    if (position < shared.furthestPosition) return;

    // The same as #mismatchPosition() gives for a caseful literal of one byte, but faster
    if (position === subject.length) {
      $.#lookAt(state, position);
    } else {
      $.#lookAt(
        state,
        unicode ? nextBytePosition(subject, position) : position + 1,
      );
    }
  }

  // Returns true when a POSIX class has the character, before any negation.
  static #posixClassHas(item, codePoint, state) {
    return codePoint > 0x7f && state.ucp && $.#isUcpProperty(item, state)
      ? $.#ucpClassMatches(item.name, codePoint)
      : codePointInRanges($.#posixRanges(item, state), codePoint);
  }

  // Returns the ranges of a POSIX class. For one that ucp makes a property they have
  // only its ASCII characters.
  static #posixRanges(item, state) {
    // Only for speed
    if (!state.ucp) return posixSet(item.name, state.caseless);

    if (item.name === "blank" && isReadWithUcp(item, state)) {
      return SHORTHAND_SETS.h;
    }

    return posixSet(item.name, state.caseless && !isReadWithUcp(item, state));
  }

  // Returns the position that a greedy repeat of the item goes back to from the
  // given one: the start of the character, cluster or CRLF pair before it.
  static #previousPosition(item, state, position, start) {
    const {subject} = state;
    let index = $.#previousStart(state, position);

    if (
      item.type === "newlineSequence" &&
      index > start &&
      isInsideCrlf(subject, index)
    ) {
      index--;
    }

    if (item.type === "graphemeCluster") {
      // Going back, PCRE2 joins characters by looking at two of them at a time, so
      // it can stop elsewhere than between clusters. That's copied on purpose:
      // \X*\X on two flags matches only the first one, as all four characters of
      // the flags join.
      while (index > start) {
        const before = $.#previousStart(state, index);

        if (!$.#areJoined(subject, before, index)) break;

        index = before;
      }
    }

    return index;
  }

  // Returns the start of the character before the position, or of the one that the
  // position is inside of.
  static #previousStart({subject, unicode}, position) {
    return unicode ? previousCharacterStart(subject, position) : position - 1;
  }

  // Keeps a choice to go back to when what's tried first fails: the function to run
  // then and all that a match changes on its way. The catches function tells which
  // verb signals end at the choice. The mark name is the one of a (*MARK), and accept is what
  // an assertion runs when an (*ACCEPT) ends it.
  static #pushChoice(
    {shared},
    position,
    resume,
    catches = null,
    {accept = null, markName = null} = {},
  ) {
    shared.choices.push({
      accept,
      captures: shared.captures,
      catches,
      depth: shared.depth,
      markName,
      openGroups: shared.openGroups,
      position,
      reportedStart: shared.reportedStart,
      resume,
    });
  }

  // Returns the code point ranges that a class member lists, without looking at its negation.
  static #rangesOf(item, state) {
    const {codePoint, from, letter, to, type} = item;

    switch (type) {
      case "literal":
        return [[codePoint, codePoint]];

      case "range":
        return [[from, to]];

      case "shorthand":
        return SHORTHAND_SETS[letter];

      default:
        return $.#posixRanges(item, state);
    }
  }

  // Returns the capture that a backreference refers to, or undefined when the
  // group didn't participate. A duplicate name refers to the first group that did.
  static #referencedCapture(node, state) {
    return resolveGroupNumbers(node, state.groupNames)
      .map((number) => state.shared.captures[number])
      .find((capture) => capture);
  }

  // Returns the end of one repeat of a single-character item, or null when it
  // doesn't match. The kind is "single", "required", "greedy" or "lazy". It
  // matters only in unicode mode, where the repeat can be inside a character.
  static #repeatEnd(item, state, position, kind) {
    const end = $.#characterMatchEnd(item, state, position);

    if (end === null || kind === "single" || !state.unicode) return end;

    const isLiteral =
      item.type === "literal" ||
      (item.type === "class" && $.#isOneCharacterClass(item));

    // PCRE2 compares a repeated caseless literal with whole characters, unless
    // it has more than one other case, as the micro sign does
    if (
      isTorn(position) &&
      isLiteral &&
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
      !$.#isUcpProperty(item, state);

    return takesRest ? characterEnd(state.subject, position) : end;
  }

  // Restores what the choice holds and returns the function to run from there.
  static #resume({shared}, choice) {
    shared.captures = choice.captures;
    shared.depth = choice.depth;
    shared.openGroups = choice.openGroups;
    shared.position = choice.position;
    shared.reportedStart = choice.reportedStart;

    return choice.resume;
  }

  // Captures are copied when one changes, so that a choice can hold on to the
  // earlier ones.
  static #setCapture({shared}, number, start, end) {
    shared.captures = shared.captures.slice();
    shared.captures[number] = {start, end};
  }

  // Returns true when a shorthand has the character, before any negation.
  static #shorthandHas(item, codePoint, state) {
    // The tables are right for ASCII characters with ucp too, and faster
    return codePoint > 0x7f && state.ucp && $.#isUcpProperty(item, state)
      ? $.#ucpClassMatches(UCP_SHORTHAND_CLASSES[item.letter], codePoint)
      : codePointInRanges(SHORTHAND_SETS[item.letter], codePoint);
  }

  // Returns the character of a literal, or of a class that PCRE2 compiles like one, or
  // null for any other node.
  static #onlyCodePoint(node) {
    if (node.type === "literal") return node.codePoint;
    if (node.type !== "class" || !$.#isOneCharacterClass(node)) return null;

    return node.items[0].codePoint ?? node.items[0].from;
  }

  // Returns "can" when a match may start with the node at the position, "cannot" when
  // PCRE2 knows that it can't, and "empty" when the node may take no character, so what
  // follows it decides. Where PCRE2 gives up, it's "can". A port of set_start_bits() in
  // pcre2_study.c.
  static #startState(node, state, position) {
    switch (node.type) {
      case "alternation": {
        let result = "cannot";

        // This runs at every start, so it stops at the first branch that can start there
        for (const branch of node.branches) {
          const branchResult = $.#startState(branch, state, position);
          if (branchResult === "can") return "can";
          if (branchResult === "empty") result = "empty";

          state = $.#stateAfterBranchOptions(branch, state);
        }

        return result;
      }

      case "anchor":
        return isWordBoundary(node) ||
          (node.kind === "lineStart" && !state.multiline)
          ? "empty"
          : "can";

      case "concatenation": {
        // The item after a lookahead, kept for the lookaheads up to it, since searching for it
        // again for each one would make the time quadratic
        let next;

        for (const [index, item] of node.items.entries()) {
          // PCRE2 compiles a fixed number of copies to lookaheads in a row, but it puts a
          // possessive repeat in an atomic group
          const copy =
            item.type === "quantifier" &&
            item.min === item.max &&
            item.max > 0 &&
            item.mode !== "possessive"
              ? item.item
              : item;

          let result;

          if (isPositiveLookahead(copy)) {
            if (next === undefined || next?.index <= index) {
              next = $.#nextItem(node.items, index + 1, state);
            }

            result = $.#startStateOfLookahead(copy, next, state, position);
          } else {
            result = $.#startState(item, state, position);
          }

          if (result !== "empty") return result;

          if (item.type === "optionSetting") {
            state = applyOptionSetting(state, item);
          }
        }

        return "empty";
      }

      case "lookaround":
        if (isPositiveLookahead(node)) {
          return $.#startState(node.content, state, position);
        }

        return isEmptyNegativeLookahead(node, state) ? "can" : "empty";

      case "optionSetting":
      case "startOption":
        return "empty";

      case "quantifier": {
        const {item, max, min} = node;

        // PCRE2 ignores the repeat
        if (isNeverEntered(item)) return "can";

        if (max === 0) return "empty";

        if (item.type === "lookaround") {
          return $.#startStateOfRepeatedLookaround(node, state, position);
        }

        if (min === 0 && $.#isCaseSet(item, state)) return "can";

        const result = $.#startState(
          optionalConditionContent(node) ?? item,
          state,
          position,
        );

        return result === "cannot" && min === 0 ? "empty" : result;
      }

      default:
        if (GROUP_TYPES.has(node.type)) {
          return $.#startState(
            node.content,
            applyGroupOptions(state, node),
            position,
          );
        }

        return $.#cannotStartWith(node, state, position) ? "cannot" : "can";
    }
  }

  // Returns the start state of a positive lookahead, where next is what #nextItem() gives for the
  // items after it. PCRE2 doesn't look into one before an item that it knows takes a character.
  // It doesn't know that of a class or of a repeat like \s+, so (?=a)\s can start with a space,
  // but (?=a)\s+ only with an "a".
  static #startStateOfLookahead({content}, next, state, position) {
    const isPassedOver =
      next === null ? false : $.#takesCharacter(next.item, next.state);

    if (!isPassedOver) {
      return isPassedOver === null
        ? "can"
        : $.#startState(content, state, position);
    }

    // With a multiline ^ in the lookahead PCRE2 can try all the starts after a newline
    const hasMultilineStart =
      hasNode(content, ({kind}) => kind === "lineStart") &&
      (state.multiline || hasNode(content, ({set}) => set?.includes("m")));

    return hasMultilineStart ? "can" : "empty";
  }

  // Returns the start state of a repeated lookaround. PCRE2 passes over the copies of a negated
  // lookaround or a lookbehind that have to match, and looks into an optional copy like into an
  // optional group, where it gives up on a lookbehind.
  static #startStateOfRepeatedLookaround({item, max, min}, state, position) {
    const isAhead = isPositiveLookahead(item);

    if (min === max && !isAhead) return "empty";
    if (looksBack(item)) return "can";

    const result = $.#startState(item.content, state, position);

    return result === "cannot" && !(isAhead && min > 0) ? "empty" : result;
  }

  // Returns true when the pattern begins with an anchor that makes PCRE2 try only the first start.
  static #startsWithAnchor(ast, state) {
    for (const item of listItems(ast)) {
      if (item.type === "optionSetting") {
        state = applyOptionSetting(state, item);
      } else if (item.type !== "startOption") {
        return (
          ["matchStart", "subjectStart"].includes(item.kind) ||
          (item.kind === "lineStart" && !state.multiline)
        );
      }
    }

    return false;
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

  // Returns whether PCRE2 knows that the item takes a character, when the item comes after a
  // lookahead. It's null when that isn't clear from the tree.
  static #takesCharacter(node, state) {
    const {item, max, min, mode} =
      node.type === "quantifier" ? node : {item: node, max: 1, min: 1};

    if (min === 0) return false;

    const characters = $.#charactersOf(item, state);
    if (characters !== null && characters.length < 3) return true;

    if (
      min > 1 ||
      max === null ||
      (characters === null &&
        !["newlineSequence", "shorthand"].includes(item.type))
    ) {
      return false;
    }

    // PCRE2 puts \d{1,3}+ in an atomic group, but only when the pattern has the + in it
    if (max > 1 && mode === "possessive") return null;

    return !$.#isUcpProperty(item, state);
  }

  // Returns true for a node that matches the rest of a character from inside it.
  static #takesRestOfCharacter(node, state) {
    switch (node.type) {
      case "class":
        return $.#classMatchesEverything(node, state);

      case "dot":
      case "notNewline":
        return true;

      default:
        return node.name === "Any";
    }
  }

  // Returns the function that tells which signals of a (*THEN) end at a branch of the
  // content of a group. PCRE2 only looks whether the verb is in front of the branch's end.
  // At the branches of a called group the verb also has to be in a call of that group.
  static #thenCatcher(content, branch, state) {
    if (!state.hasThen) return isThen;

    const {addresses, addressShift, openCall} = state;
    const end = addresses.get(branch).end + addressShift;
    const isCalled = openCall?.content === content;

    return (signal) =>
      isThen(signal) &&
      signal.address < end &&
      (!isCalled || signal.call?.number === openCall.number);
  }

  // Returns the end of the extended grapheme cluster that starts inside a
  // character, where the byte's value stands for the character.
  static #tornClusterEnd(subject, position) {
    const end = nextBytePosition(subject, position);

    // The next byte's value never extends a cluster
    if (isTorn(end)) return end;

    const char = String.fromCharCode(byteAt(subject, position));

    return $.#clusterEnd(subject, end, char);
  }

  // Returns true when a POSIX class that ucp makes a property has the character.
  static #ucpClassMatches(name, codePoint) {
    const {ucpClasses} = $.#unicodeMatchers();
    let matcher = ucpClasses.get(name);

    if (matcher === undefined) {
      const {names, extra = "", negated = false} = UCP_POSIX_SETS[name];

      matcher = new RegExp(unicodeSetSource(names, extra, negated), "u");
      ucpClasses.set(name, matcher);
    }

    return matcher.test(String.fromCodePoint(codePoint));
  }

  // Returns the caches of regexes, emptied when the Unicode data has changed.
  static #unicodeMatchers() {
    const data = ERTS.loadedRegexUnicode;

    // Another script with data can load after the first match
    if (data !== unicodeMatchersData) {
      for (const matchers of Object.values(unicodeMatchers)) matchers.clear();

      unicodeMatchersData = data;
    }

    return unicodeMatchers;
  }

  static #unicodePropertyMatches(name, codePoint, caseless) {
    const matchers =
      $.#unicodeMatchers()[caseless ? "caseless" : "caseSensitive"];

    let matcher = matchers.get(name);

    if (matcher === undefined) {
      matcher = new RegExp(unicodePropertySource(name, false, caseless), "u");
      matchers.set(name, matcher);
    }

    return matcher.test(String.fromCodePoint(codePoint));
  }

  // Goes back to the last choice that the verb signal ends at. Without one the
  // signal is the outcome of this start position. A mark on the way with the name of
  // a named (*SKIP) turns its signal into the one of a (*SKIP) at the mark.
  static #unwind(state, signal) {
    const {choices} = state.shared;

    while (choices.length > 0) {
      const choice = choices.pop();

      if (
        signal instanceof SkipArgSignal &&
        choice.markName !== null &&
        isSameVerbName(choice.markName, signal.name)
      ) {
        signal = new SkipSignal(signal.call, choice.position);
      }

      if (choice.catches?.(signal)) return $.#resume(state, choice);
    }

    state.shared.signal = signal;

    return null;
  }
}

const $ = RegexInterpreter;
