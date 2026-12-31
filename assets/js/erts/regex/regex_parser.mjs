/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {autoPossessify} from "./regex_auto_possessifier.mjs";
import {foldClassOperations} from "./regex_class_folding.mjs";
import {putCrlfStarts} from "./regex_crlf_starts.mjs";
import {ERTS} from "./regex_deps.mjs";
import {putLaterCharacter} from "./regex_later_character.mjs";
import {putLookbehindCaptures} from "./regex_lookbehind_captures.mjs";
import {putMinimumLength} from "./regex_minimum_length.mjs";
import {putNeededCharacter} from "./regex_needed_character.mjs";
import RegexParseError from "./regex_parse_error.mjs";
import {canonicalPropertyName} from "./regex_property_names.mjs";
import {putRiskyLength} from "./regex_risky_length.mjs";
import {putTornStarts} from "./regex_torn_starts.mjs";

// Alpha assertion names accepted in the (*name:...) form, each mapped to
// the AST node it produces (minus the content).
const ALPHA_ASSERTIONS = {
  asr: {type: "scriptRun", atomic: true},
  atomic: {type: "atomicGroup"},
  atomic_script_run: {type: "scriptRun", atomic: true},
  napla: {
    type: "lookaround",
    direction: "ahead",
    negated: false,
    atomic: false,
  },
  naplb: {
    type: "lookaround",
    direction: "behind",
    negated: false,
    atomic: false,
  },
  negative_lookahead: {
    type: "lookaround",
    direction: "ahead",
    negated: true,
    atomic: true,
  },
  negative_lookbehind: {
    type: "lookaround",
    direction: "behind",
    negated: true,
    atomic: true,
  },
  nla: {type: "lookaround", direction: "ahead", negated: true, atomic: true},
  nlb: {type: "lookaround", direction: "behind", negated: true, atomic: true},
  non_atomic_positive_lookahead: {
    type: "lookaround",
    direction: "ahead",
    negated: false,
    atomic: false,
  },
  non_atomic_positive_lookbehind: {
    type: "lookaround",
    direction: "behind",
    negated: false,
    atomic: false,
  },
  pla: {type: "lookaround", direction: "ahead", negated: false, atomic: true},
  plb: {type: "lookaround", direction: "behind", negated: false, atomic: true},
  positive_lookahead: {
    type: "lookaround",
    direction: "ahead",
    negated: false,
    atomic: true,
  },
  positive_lookbehind: {
    type: "lookaround",
    direction: "behind",
    negated: false,
    atomic: true,
  },
  script_run: {type: "scriptRun", atomic: false},
  sr: {type: "scriptRun", atomic: false},
};

// What a pattern has to contain, without ucp and the NUL newline, for the repeats that
// PCRE2 makes possessive on its own to change a match: a \C, \R, \S, a Unicode
// property, a subroutine call or a character above U+00FF, as itself or as an escape
// like \x{100} or \400. An atomic group counts too, but the parser notes that one
// itself (see #hasAtomicGroup). Most patterns have none and skip the check.
const AUTO_POSSESSIFIED_SOURCE =
  /\\[CNPRSgopx0-7]|\(\?(?:[&R\d]|[+-]\d|P>)|[\u0100-\uffff]/;

// Simple single-character escapes valid in all contexts.
const CHAR_ESCAPE_CODE_POINTS = {
  a: 7,
  e: 27,
  f: 12,
  n: 10,
  r: 13,
  t: 9,
};

// The bytes that a group which just closed takes in PCRE2's workspace: an empty
// group is left there in its place. A quantifier can make it bigger, so with one
// PCRE2 refuses a few patterns that the client takes.
const CLOSED_GROUP_SIZE = 6;

// Anchor and simple assertion escapes outside character classes.
const ESCAPE_ANCHOR_KINDS = {
  A: "subjectStart",
  B: "nonWordBoundary",
  G: "matchStart",
  Z: "subjectEndBeforeFinalNewline",
  b: "wordBoundary",
  z: "subjectEnd",
};

// The binary operators of extended character classes, without & (intersection), which
// binds tighter than these.
const EXTENDED_CLASS_OPERATORS = {
  "+": "or",
  "-": "subtract",
  "^": "xor",
  "|": "or",
};

// Whitespace chars ignored in extended mode outside character classes, which
// are the ones with the Unicode Pattern_White_Space property.
const EXTENDED_WHITESPACE = new Set([
  " ",
  "\t",
  "\n",
  "\v",
  "\f",
  "\r",
  "\u0085",
  "\u200e",
  "\u200f",
  "\u2028",
  "\u2029",
]);

// Escape letters valid only outside character classes that PCRE2 rejects in
// a class with a shared message. \N has its own one.
const INVALID_CLASS_ESCAPES = new Set([..."ABCGKRXZz"]);

// How deep an extended character class can nest, itself included, matching PCRE2
// behavior.
const MAX_EXTENDED_CLASS_DEPTH = 15;

// Max number of a capture group, matching PCRE2 behavior.
const MAX_GROUP_NUMBER = 65535;

// Max number of branches measured in the lookbehinds of a pattern, matching PCRE2
// behavior.
const MAX_LOOKBEHIND_BRANCHES = 2001;

// Max length of a lookbehind branch, matching PCRE2 behavior.
const MAX_LOOKBEHIND_LENGTH = 65535;

// Max number of named groups (see #namedGroupCount), matching PCRE2 behavior.
const MAX_NAMED_GROUPS = 10000;

// Max number of groups open at the same time, matching PCRE2 behavior.
const MAX_NESTING_DEPTH = 10000;

// Max number of option blocks open at the same time (see #openOptionBlock()),
// matching PCRE2 behavior.
const MAX_OPTION_BLOCKS = 375;

// Max number of characters in a braced property name, without the skipped ones and
// a leading ^, matching PCRE2 behavior.
const MAX_PROPERTY_NAME_LENGTH = 48;

// The maximum repetition count allowed in a {} quantifier by PCRE2.
const MAX_QUANTIFIER_BOUND = 65535;

// How deep groups can nest before the space they take in PCRE2's workspace has to
// be counted. No level takes more than 8 bytes of it.
const MAX_UNCOUNTED_NESTING_DEPTH = 700;

// Max length of a branch in a lookbehind with a variable-length branch, matching
// PCRE2 behavior.
const MAX_VARIABLE_LOOKBEHIND_LENGTH = 255;

// The maximum major or minor number allowed in a VERSION condition by PCRE2.
const MAX_VERSION_NUMBER = 1000;

// The bytes that PCRE2 has in its workspace for the groups open at the same time.
const MAX_WORKSPACE_SIZE = 5900;

// The class names recognized by PCRE2 in [:name:] POSIX class elements.
const POSIX_CLASS_NAMES = new Set([
  "alnum",
  "alpha",
  "ascii",
  "blank",
  "cntrl",
  "digit",
  "graph",
  "lower",
  "print",
  "punct",
  "space",
  "upper",
  "word",
  "xdigit",
]);

// Names of the (*scs:...) groups, which the client doesn't have.
const SCAN_SUBSTRING_NAMES = new Set(["scan_substring", "scs"]);

// Shorthand character class escape letters, in both cases
// (uppercase means negated).
const SHORTHAND_CLASS_LETTERS = new Set([..."DHSVWdhsvw"]);

// Option verbs recognized at the start of a pattern.
// The LIMIT_ verbs take an =number value.
export const START_OPTION_VERBS = new Set([
  "ANY",
  "ANYCRLF",
  "BSR_ANYCRLF",
  "BSR_UNICODE",
  "CR",
  "CRLF",
  "LF",
  "LIMIT_DEPTH",
  "LIMIT_HEAP",
  "LIMIT_MATCH",
  "LIMIT_RECURSION",
  "NO_AUTO_POSSESS",
  "NO_DOTSTAR_ANCHOR",
  "NO_JIT",
  "NO_START_OPT",
  "NOTEMPTY",
  "NOTEMPTY_ATSTART",
  "NUL",
  "UCP",
  "UTF",
  "UTF8",
]);

// PCRE2 reads the value of a LIMIT_ verb into 32 bits, and stops before a digit
// when the number so far is greater than this.
const MAX_LIMIT_PREFIX = 429_496_728;

// Escape letters PCRE2 rejects with a dedicated message.
const UNSUPPORTED_BY_PCRE2_ESCAPES = new Set(["F", "L", "U", "l", "u"]);

// Backtracking control verb words and the verb kinds they map to.
const VERB_KINDS = {
  ACCEPT: "accept",
  COMMIT: "commit",
  F: "fail",
  FAIL: "fail",
  MARK: "mark",
  PRUNE: "prune",
  SKIP: "skip",
  THEN: "then",
};

// The most code units that PCRE2 takes for the name of a verb, which are bytes on the BEAM.
const MAX_VERB_NAME_LENGTH = 255;

// Scans the (*VERB) option settings at the start of a pattern without a
// full parse, yielding {name, value, endPosition} for each valid one and
// stopping at the first construct that isn't a valid start option.
// A LIMIT_ verb with a wrong value is an error on its own in PCRE2, before it
// looks at the rest of the pattern. It's yielded last, as {name, errorPosition}.
export function* scanStartOptions(source) {
  const isWordChar = (char) =>
    (char >= "a" && char <= "z") ||
    (char >= "A" && char <= "Z") ||
    (char >= "0" && char <= "9") ||
    char === "_";

  let position = 0;

  while (source[position] === "(" && source[position + 1] === "*") {
    const wordStart = position + 2;
    let scanPosition = wordStart;

    while (isWordChar(source[scanPosition])) scanPosition++;

    const word = source.slice(wordStart, scanPosition);

    if (!START_OPTION_VERBS.has(word)) return;

    let value = null;

    if (source[scanPosition] === "=") {
      scanPosition++;

      // The other verbs don't take a value
      if (!word.startsWith("LIMIT_")) return;

      const digitsStart = scanPosition;
      value = 0;

      while (
        source[scanPosition] >= "0" &&
        source[scanPosition] <= "9" &&
        value <= MAX_LIMIT_PREFIX
      ) {
        value = value * 10 + Number(source[scanPosition]);
        scanPosition++;
      }

      if (scanPosition === digitsStart || source[scanPosition] !== ")") {
        yield {name: word, errorPosition: scanPosition};
        return;
      }
    } else if (word.startsWith("LIMIT_")) {
      return;
    }

    if (source[scanPosition] !== ")") return;

    position = scanPosition + 1;

    yield {name: word, value: value, endPosition: position};
  }
}

export default class RegexParser {
  #activeGroups = new Set();
  // The first error for a conditional group with too many branches
  #branchCountError = null;
  // Where PCRE2 reports a conditional group with too many branches: the position of the
  // last item with one in the branch that's being parsed, or 0 without any
  #branchOffset = 0;
  #dupnames;
  #extended;
  #extendedMore = false;
  #groupCount = 0;
  #groups = new Map();
  // Also true with a possessive repeat of a group, which PCRE2 makes atomic
  #hasAtomicGroup = false;
  #hasBranchReset = false;
  // Whether the group that's being parsed has an option block
  #hasOptionBlock = false;
  #hasSingleByte = false;
  #hasUtfVerb = false;
  #isDeeplyNested = false;
  // The first \K in a lookaround
  #kViolation = null;
  #lookaroundDepth = 0;
  #lookbehindBranchCount = 0;
  #lookbehindPositions = new Map();
  #nameCharRegex = null;
  #nameDigitRegex = null;
  // A name counts once for each number it has
  #namedGroupCount = 0;
  // Each name's numbers in definition order, with the index of its first named group
  #namedGroups = new Map();
  #nestingDepth = 0;
  #neverUtf;
  #newlineType;
  #noAutoCapture;
  // The index of the first named group with each number
  #numberIndexes = new Map();
  #optionBlockCount = 0;
  #position = 0;
  // The [condition, word] pairs of the bare R and R<digits> conditions
  #recursionWords = [];
  #references = new Map();
  #smallBackreferencePositions = new Map();
  #source;
  #ucp;
  #unicode;

  static parse(source, opts = {}) {
    const parser = new RegexParser(source, opts);
    const parsedAst = ERTS.regex.runSteps(parser.#parsePattern());
    parser.#resolveRecursionWords();
    parser.#reportDeferredErrors(parsedAst);

    const settings = {
      newlineType: parser.#newlineType,
      ucp: parser.#ucp,
      unicode: parser.#unicode,
    };

    const hasTornStarts = parser.#hasSingleByte && parser.#unicode;

    const hasReference = [...parser.#references.keys()].some(({type}) =>
      ["backreference", "subroutine"].includes(type),
    );

    // These three have to come first: PCRE2 compiles a repeat that's possessive in the
    // pattern in another way than one that it makes possessive itself
    const crlfAst = putCrlfStarts(parsedAst, opts, settings);

    const measuredAst =
      hasTornStarts || hasReference
        ? putMinimumLength(crlfAst, opts, {
            hasTornStarts,
            isRisky: false,
            unicode: parser.#unicode,
          })
        : crlfAst;

    // With a UTF verb a global run can step into a character also without \C, see
    // RegexEngine.matchGlobal(). The parser can't tell whether the unicode option is given too,
    // when no step does that, and then the setting has no effect.
    const tornAst =
      hasTornStarts || parser.#hasUtfVerb
        ? putTornStarts(measuredAst, opts, settings)
        : measuredAst;

    // Comes after putCrlfStarts(), which reads the newlines in an extended class
    const ast = source.includes("(?[")
      ? foldClassOperations(tornAst, opts, settings)
      : tornAst;

    parser.#autoPossessify(ast, opts);

    // This one and putRiskyLength() come after autoPossessify(), since a possessive repeat
    // counts there
    const markedAst =
      parser.#lookbehindPositions.size > 0
        ? putLookbehindCaptures(ast, opts)
        : ast;

    const riskyAst = putRiskyLength(markedAst, opts, settings);

    // autoPossessify() changes only the modes of repeats that the minimum length doesn't
    // depend on, so it can be worked out after it too
    const boundedAst =
      riskyAst !== markedAst &&
      !riskyAst.items.some(
        ({name, type}) => type === "startOption" && name === "minLength",
      )
        ? putMinimumLength(riskyAst, opts, {
            hasTornStarts,
            isRisky: true,
            unicode: parser.#unicode,
          })
        : riskyAst;

    return putLaterCharacter(
      putNeededCharacter(boundedAst, opts, settings),
      opts,
      settings,
    );
  }

  constructor(source, opts = {}) {
    this.#dupnames = opts.dupnames === true;
    this.#extended = opts.extended === true;
    this.#neverUtf = opts.never_utf === true;
    this.#newlineType = opts.newline ?? "lf";
    this.#noAutoCapture = opts.no_auto_capture === true;
    this.#source = source;
    this.#ucp = opts.ucp === true;
    this.#unicode = opts.unicode === true;
  }

  // Applies parse-affecting inline option letters to the parser state.
  // The i, m, s and U options only affect matching and are handled by the
  // engines from the AST.
  #applyOptionLetters(reset, set, unset) {
    // (?^ resets i, m, n, s and x to their defaults (J is unaffected)
    if (reset) {
      this.#extended = false;
      this.#extendedMore = false;
      this.#noAutoCapture = false;
    }

    if (set.includes("J")) this.#dupnames = true;
    if (set.includes("n")) this.#noAutoCapture = true;

    if (set.includes("x")) {
      this.#extended = true;
      this.#extendedMore = set.includes("xx");
    }

    if (unset.includes("J")) this.#dupnames = false;
    if (unset.includes("n")) this.#noAutoCapture = false;

    if (unset.includes("x")) {
      this.#extended = false;
      this.#extendedMore = false;
    }
  }

  // Makes the repeats possessive that PCRE2 makes possessive on its own, where that
  // can change the match, unless a start option verb turns that off.
  #autoPossessify(ast, opts) {
    if (
      !this.#ucp &&
      this.#newlineType !== "nul" &&
      !this.#hasAtomicGroup &&
      !AUTO_POSSESSIFIED_SOURCE.test(this.#source)
    ) {
      return;
    }

    const isOff =
      ast.type === "concatenation" &&
      ast.items.some(
        (item) =>
          item.type === "startOption" && item.name === "NO_AUTO_POSSESS",
      );

    if (!isOff) {
      autoPossessify(ast, {
        caseless: opts.caseless === true,
        dotall: opts.dotall === true,
        multiline: opts.multiline === true,
        newlineType: this.#newlineType,
        ucp: this.#ucp,
        ungreedy: opts.ungreedy === true,
        unicode: this.#unicode,
      });
    }
  }

  #atEnd() {
    return this.#position >= this.#source.length;
  }

  // Builds the node of a numbered \g backreference, with the position past it.
  // PCRE2 rejects 0 right away, not after the whole pattern has been parsed.
  #buildGBackreference(number) {
    if (number === 0) this.#raiseMissingGroup(this.#position);

    return this.#recordReference(
      {type: "backreference", number: number, name: null},
      this.#position,
    );
  }

  // Builds the node of the [:name:] or [:^name:] element that starts at the given
  // position and ends at the current one. [.name.] and [=name=] are never valid.
  #buildPosixClass(elementStart) {
    if (this.#source[elementStart + 1] !== ":") {
      throw new RegexParseError(
        "POSIX collating elements are not supported",
        this.#position,
      );
    }

    const negated = this.#source[elementStart + 2] === "^";

    const name = this.#source.slice(
      elementStart + (negated ? 3 : 2),
      this.#position - 2,
    );

    if (!POSIX_CLASS_NAMES.has(name)) {
      throw new RegexParseError("unknown POSIX class name", this.#position);
    }

    return {type: "posixClass", name: name, negated: negated};
  }

  // Builds the condition for the bare word R or R<digits>, which starts at the given
  // position. It's a recursion test, unless the pattern has a group with that name
  // (see #resolveRecursionWords()).
  #buildRecursionWord(word, wordStart) {
    const number = Number(word.slice(1));

    // Like in PCRE2, zero stands for any recursion
    const condition = {kind: "recursion", number: number || null, name: null};

    this.#recursionWords.push([condition, word]);

    if (number === 0) return condition;

    let errorPosition = wordStart;

    // PCRE2 reports a too big number at the digit that makes it too big
    if (number > MAX_GROUP_NUMBER) {
      let value = 0;

      while (value <= MAX_GROUP_NUMBER) {
        errorPosition++;
        value = value * 10 + Number(this.#source[errorPosition]);
      }
    }

    return this.#recordReference(condition, errorPosition);
  }

  #buildShorthand(letter) {
    const isNegated = letter >= "A" && letter <= "Z";

    return {
      type: "shorthand",
      letter: letter.toLowerCase(),
      negated: isNegated,
    };
  }

  // Returns the length range that covers all the given branches.
  *#calculateBranchesLengthRange(branches, position) {
    const range = {min: Infinity, max: 0};

    for (const branch of branches) {
      const {min, max} = yield this.#calculateBranchLengthRange(
        branch,
        position,
      );

      range.min = Math.min(range.min, min);
      range.max = Math.max(range.max, max);
    }

    return range;
  }

  // Returns the {min, max} number of characters a branch of a lookbehind, or of
  // a group in one, can match. Like PCRE2, it raises at the first problem, at
  // the given position of the innermost lookbehind.
  *#calculateBranchLengthRange(branch, position) {
    if (++this.#lookbehindBranchCount > MAX_LOOKBEHIND_BRANCHES) {
      throw new RegexParseError("lookbehind is too complicated", position);
    }

    const range = {min: 0, max: 0};

    for (const node of this.#listItems(branch)) {
      // Nothing after these verbs can be reached
      if (
        node.type === "verb" &&
        (node.verb === "accept" || node.verb === "fail")
      ) {
        break;
      }

      const isQuantifier = node.type === "quantifier";
      const item = isQuantifier ? node.item : node;
      const itemRange = yield this.#calculateItemLengthRange(item, position);

      // The item counts once before its quantifier is looked at, also when it's
      // repeated zero times
      this.#extendLengthRange(range, itemRange, 1, 1, position);

      // PCRE2 ignores a quantifier after a lookahead
      if (
        !isQuantifier ||
        (item.type === "lookaround" && item.direction === "ahead")
      ) {
        continue;
      }

      if (node.max === null) this.#raiseUnlimitedLookbehind(position);

      this.#extendLengthRange(
        range,
        itemRange,
        node.min - 1,
        node.max - 1,
        position,
      );
    }

    return range;
  }

  // Returns the length range of a capturing group in a lookbehind. Like in
  // PCRE2, each group is measured only once, unless the pattern uses (?|, which
  // can give several groups the same number.
  *#calculateCapturingGroupLengthRange(group, content, position) {
    if (group.lengthRange !== null) return group.lengthRange;

    const range = yield this.#calculateBranchesLengthRange(
      this.#listBranches(content),
      position,
    );

    if (!this.#hasBranchReset) group.lengthRange = range;

    return range;
  }

  // Returns the length range of a single item in a lookbehind, without its
  // quantifier.
  *#calculateItemLengthRange(node, position) {
    switch (node.type) {
      case "anchor":
      case "matchStartReset":
      case "optionSetting":
      case "verb":
        return {min: 0, max: 0};

      case "atomicGroup":
      case "branchResetGroup":
      case "nonCapturingGroup":
      case "optionGroup":
      case "scriptRun":
        return yield this.#calculateBranchesLengthRange(
          this.#listBranches(node.content),
          position,
        );

      case "backreference":
      case "subroutine": {
        const group = this.#resolveMeasuredGroup(node, position);
        this.#activeGroups.add(group);

        const range = yield this.#calculateCapturingGroupLengthRange(
          group,
          group.content,
          position,
        );

        this.#activeGroups.delete(group);

        return range;
      }

      case "conditional":
        // A DEFINE group is never executed
        if (node.condition.kind === "define") return {min: 0, max: 0};

        return yield this.#calculateBranchesLengthRange(
          this.#listConditionalBranches(node),
          position,
        );

      case "graphemeCluster":
        return this.#raiseUnlimitedLookbehind(position);

      case "group":
        return yield this.#calculateCapturingGroupLengthRange(
          this.#groups.get(node.number),
          node.content,
          position,
        );

      // A lookaround has no length, but the lookbehinds in it are checked when
      // the scan gets to it
      case "lookaround":
        yield this.#checkLookbehinds(node);
        return {min: 0, max: 0};

      case "newlineSequence":
        return {min: 1, max: 2};

      case "singleByte":
        if (this.#unicode) {
          throw new RegexParseError(
            "\\C is not allowed in a lookbehind assertion in UTF-8 mode",
            position,
          );
        }

        return {min: 1, max: 1};

      default:
        return {min: 1, max: 1};
    }
  }

  // Enforces PCRE2 lookbehind length limits. A lookbehind with a variable-length
  // branch caps every branch at 255 chars, an all-fixed one at 65535.
  //
  // Sets the lengths field, which tells the interpreter how many characters each
  // branch goes back: a number, or [min, max] when it varies. Like in PCRE2, the
  // branches of a variable-length lookbehind all have the min of the shortest.
  *#checkLookbehind(node) {
    const position = this.#lookbehindPositions.get(node);
    const maxLengths = [];
    let isVariable = false;
    let minLength = Infinity;

    for (const branch of this.#listBranches(node.content)) {
      const {min, max} = yield this.#calculateBranchLengthRange(
        branch,
        position,
      );

      if (min !== max) isVariable = true;
      minLength = Math.min(minLength, min);
      maxLengths.push(max);
    }

    if (
      isVariable &&
      maxLengths.some((length) => length > MAX_VARIABLE_LOOKBEHIND_LENGTH)
    ) {
      throw new RegexParseError(
        "branch too long in variable-length lookbehind assertion",
        position,
      );
    }

    node.lengths = maxLengths.map((length) =>
      isVariable && length > minLength ? [minLength, length] : length,
    );

    // PCRE2 bug, copied on purpose to match the server: PCRE2 keeps the measured
    // length in the memory that holds the lookbehind's position, over its high 32
    // bits. A call to a group measures the lookbehinds in the group again, and an
    // error raised then has the damaged position. With a fixed length, a lookbehind
    // at 3 gets 3 + 65535 * 2 ** 32, far past the pattern's end. Only the
    // "lookbehind is too complicated" error can come then.
    this.#lookbehindPositions.set(
      node,
      (position % 2 ** 32) +
        (isVariable ? minLength : MAX_LOOKBEHIND_LENGTH) * 2 ** 32,
    );
  }

  // Checks the lookbehinds in the given node in source order, an outer one
  // before the ones inside it, matching PCRE2 behavior.
  *#checkLookbehinds(node) {
    switch (node.type) {
      case "alternation":
        for (const branch of node.branches) {
          yield this.#checkLookbehinds(branch);
        }
        break;

      case "concatenation":
        for (const item of node.items) yield this.#checkLookbehinds(item);
        break;

      case "conditional":
        if (node.condition.kind === "assertion") {
          yield this.#checkLookbehinds(node.condition.assertion);
        }

        yield this.#checkLookbehinds(node.yes);
        if (node.no !== null) yield this.#checkLookbehinds(node.no);
        break;

      case "lookaround":
        yield node.direction === "behind"
          ? this.#checkLookbehind(node)
          : this.#checkLookbehinds(node.content);
        break;

      case "atomicGroup":
      case "branchResetGroup":
      case "group":
      case "nonCapturingGroup":
      case "optionGroup":
      case "scriptRun":
        yield this.#checkLookbehinds(node.content);
        break;

      case "quantifier":
        yield this.#checkLookbehinds(node.item);
        break;
    }
  }

  // Raises when a name has more than 128 code units. PCRE2 counts them in its own
  // encoding, which is UTF-8 bytes on the BEAM. Non-unicode names are ASCII-only,
  // so their UTF-8 byte count equals their char count.
  #checkNameLength(name) {
    if (ERTS.utf8Encoder.encode(name).length > 128) {
      throw new RegexParseError(
        "subpattern name is too long (maximum 128 code units)",
        this.#position,
      );
    }
  }

  // Raises when the groups in the given node, which stands in groups that take the
  // given number of bytes, need more than PCRE2 has in its workspace. A group takes
  // its bytes while it's open. Other items take some too, which aren't counted, so
  // the client takes a few patterns near the limit that PCRE2 refuses, but never
  // refuses one that PCRE2 takes.
  *#checkWorkspace(node, size, isQuantified = false) {
    // PCRE2 finds these two in the same pass, so the first problem wins
    if (
      node === this.#kViolation?.node ||
      this.#isMissingReference(node.condition ?? node)
    ) {
      this.#raiseReferenceErrors();
    }

    switch (node.type) {
      case "alternation":
        for (const branch of node.branches) {
          yield this.#checkWorkspace(branch, size);
        }
        return;

      case "concatenation":
        for (const item of node.items) yield this.#checkWorkspace(item, size);
        return;

      case "quantifier":
        yield this.#checkWorkspace(node.item, size, true);
        return;
    }

    const groupSize = this.#groupSize(node, isQuantified);

    if (groupSize === 0) return;

    const branches =
      node.type === "conditional"
        ? this.#listConditionalBranches(node)
        : this.#listBranches(node.content);

    for (const [index, branch] of branches.entries()) {
      const length = node.lengths?.[index] ?? 0;

      // PCRE2 puts how far a lookbehind goes back at the start of each branch
      const lengthSize = Array.isArray(length) ? 5 : length > 0 ? 3 : 0;
      const branchSize = size + groupSize + lengthSize;

      this.#requireWorkspace(branchSize);
      yield this.#checkWorkspace(branch, branchSize);
    }

    // An atomic script run is two groups, and the inner one closes first
    this.#requireWorkspace(
      size + CLOSED_GROUP_SIZE + (this.#isAtomicScriptRun(node) ? 3 : 0),
    );
  }

  // Returns how many code units PCRE2 has for the text of the pattern: its UTF-8 bytes in
  // unicode mode, and otherwise one for each char.
  #codeUnitCount(text) {
    return this.#unicode ? ERTS.utf8Encoder.encode(text).length : text.length;
  }

  // Adds the length range of an item repeated the given number of times to the
  // length range of its branch. The numbers are -1 to take the item back.
  #extendLengthRange(range, itemRange, minCount, maxCount, position) {
    range.min += itemRange.min * minCount;
    range.max += itemRange.max * maxCount;

    if (range.max > MAX_LOOKBEHIND_LENGTH) {
      throw new RegexParseError("lookbehind assertion is too long", position);
    }
  }

  // Finds the end of a [:name:], [.name.] or [=name=] element, given the
  // position of the char after its [. Returns the position after its closing ],
  // or null when the syntax doesn't form an element, in which case [ is
  // a literal, matching PCRE2 behavior. A plain ] or a nested opener with the
  // same terminator means there's no element. Anything else is a part of the
  // name, also quote markers, ignored chars and the \] and \\ pairs.
  #findPosixSyntaxEnd(terminatorPosition) {
    const source = this.#source;
    const terminator = source[terminatorPosition];

    if (terminator !== ":" && terminator !== "." && terminator !== "=") {
      return null;
    }

    for (let i = terminatorPosition + 1; i < source.length - 1; i++) {
      const char = source[i];
      const nextChar = source[i + 1];

      if (char === "\\" && (nextChar === "]" || nextChar === "\\")) {
        i++;
      } else if (char === "]" || (char === "[" && nextChar === terminator)) {
        return null;
      } else if (char === terminator && nextChar === "]") {
        return i + 2;
      }
    }

    return null;
  }

  // Returns the number of bytes that a group takes in PCRE2's workspace while it's
  // open, or 0 when the node isn't a group.
  #groupSize(node, isQuantified) {
    switch (node.type) {
      case "atomicGroup":
      case "branchResetGroup":
      case "nonCapturingGroup":
      case "optionGroup":
        return 3;

      case "conditional": {
        const {kind, name} = node.condition;

        if (kind === "assertion") return 3;
        if (kind === "define" || kind === "version") return 4;

        // A duplicated name takes two numbers instead of one
        return this.#namedGroups.get(name)?.numbers.length > 1 ? 8 : 6;
      }

      case "group":
        return 5;

      // PCRE2 turns (?!) without a quantifier into (*FAIL). An option setting inside
      // stops that only when it changes an option, which the node doesn't tell, so a
      // (?!) with nothing but settings never counts.
      case "lookaround":
        return !isQuantified &&
          node.negated &&
          node.direction === "ahead" &&
          this.#listItems(node.content).every(
            (item) => item.type === "optionSetting",
          )
          ? 0
          : 3;

      case "scriptRun":
        return this.#isAtomicScriptRun(node) ? 6 : 3;

      default:
        return 0;
    }
  }

  #isAlphanumeric(char) {
    return (
      (char >= "a" && char <= "z") ||
      (char >= "A" && char <= "Z") ||
      this.#isDigit(char)
    );
  }

  #isAtomicScriptRun(node) {
    return node.type === "scriptRun" && node.atomic;
  }

  #isDigit(char) {
    return char >= "0" && char <= "9";
  }

  #isHexDigit(char) {
    return (
      this.#isDigit(char) ||
      (char >= "a" && char <= "f") ||
      (char >= "A" && char <= "F")
    );
  }

  // Tells whether the node is a reference to a group that doesn't exist.
  #isMissingReference(node) {
    if (!this.#references.has(node)) return false;

    return node.name === null
      ? node.number > this.#groupCount
      : !this.#namedGroups.has(node.name);
  }

  // In UTF mode PCRE2 extends subpattern name syntax beyond ASCII word chars
  // to all Unicode letters and decimal digits.
  #isNameCharCodePoint(codePoint) {
    const char = String.fromCodePoint(codePoint);

    if (this.#isWordChar(char)) return true;

    if (!this.#unicode) return false;

    this.#nameCharRegex ??= new RegExp(
      ERTS.regex.unicodeSetSource(["L", "Nd"], "", false),
      "u",
    );

    return this.#nameCharRegex.test(char);
  }

  #isNameDigitCodePoint(codePoint) {
    const char = String.fromCodePoint(codePoint);

    if (this.#isDigit(char)) return true;

    if (!this.#unicode) return false;

    this.#nameDigitRegex ??= new RegExp(
      ERTS.regex.unicodeSetSource(["Nd"], "", false),
      "u",
    );

    return this.#nameDigitRegex.test(char);
  }

  #isOctalDigit(char) {
    return char >= "0" && char <= "7";
  }

  // Tells whether a quantifier can follow the item, which is undefined when
  // there is none. (*ACCEPT) is the only verb that can be quantified.
  #isRepeatable(item) {
    switch (item?.type) {
      case undefined:
      case "anchor":
      case "matchStartReset":
      case "optionSetting":
      case "quantifier":
        return false;

      case "verb":
        return item.verb === "accept";

      default:
        return true;
    }
  }

  #isWordChar(char) {
    return this.#isAlphanumeric(char) || char === "_";
  }

  #listBranches(content) {
    return content.type === "alternation" ? content.branches : [content];
  }

  // Returns the branches of a conditional group, incl. the ones past the second,
  // which it can have until that error is raised. Like in PCRE2, an assertion
  // condition is the first item of the first branch.
  //
  // PCRE2 bug, copied on purpose to match the server: a missing second branch
  // should count as an empty one, but PCRE2 leaves it out. So the lookbehind in
  // (z)?(?<=(?(1)ab))c always goes back 2 characters, and doesn't match on "qc",
  // where there's only one. (z)?(?<=(?(1)ab|))c matches.
  #listConditionalBranches({condition, yes, no}) {
    const firstBranch =
      condition.kind === "assertion"
        ? {
            type: "concatenation",
            items: [condition.assertion, ...this.#listItems(yes)],
          }
        : yes;

    return no === null
      ? [firstBranch]
      : [firstBranch, ...this.#listBranches(no)];
  }

  #listItems(branch) {
    return branch.type === "concatenation" ? branch.items : [branch];
  }

  // Counts a group as open, with the position where PCRE2 goes on after the group's
  // opening. PCRE2 checks the depth only when something follows there.
  #openGroup() {
    this.#nestingDepth++;

    if (this.#nestingDepth > MAX_UNCOUNTED_NESTING_DEPTH) {
      this.#isDeeplyNested = true;
    }

    if (this.#nestingDepth > MAX_NESTING_DEPTH && !this.#atEnd()) {
      throw new RegexParseError(
        "parentheses are too deeply nested",
        this.#position,
      );
    }
  }

  // Opens the block in which PCRE2 keeps the options to restore at the end of the
  // group that's being parsed. Only some kinds of groups have one.
  #openOptionBlock() {
    if (this.#optionBlockCount === MAX_OPTION_BLOCKS) {
      throw new RegexParseError(
        "(?| and/or (?J: or (?x: parentheses are too deeply nested",
        this.#position,
      );
    }

    this.#optionBlockCount++;
    this.#hasOptionBlock = true;
  }

  // Parses the rest of a (*name:...) alpha assertion, with the position just past
  // the name. It can be the assertion that is the condition of a conditional group.
  *#parseAlphaAssertion(word, isCondition) {
    if (this.#atEnd()) {
      throw new RegexParseError("missing closing parenthesis", this.#position);
    }

    if (this.#peek() !== ":") {
      // The error is reported after the offending char
      this.#takeCodePoint();
      this.#raiseUnknownAlphaAssertion();
    }

    const isKnown = Object.hasOwn(ALPHA_ASSERTIONS, word);

    // The client doesn't have scan substring groups, but PCRE2 knows their names
    if (!isKnown && !(isCondition && SCAN_SUBSTRING_NAMES.has(word))) {
      this.#raiseUnknownAlphaAssertion();
    }

    const assertion = isKnown ? ALPHA_ASSERTIONS[word] : null;

    if (
      isCondition &&
      !(assertion?.type === "lookaround" && assertion.atomic)
    ) {
      this.#raiseAssertionExpected();
    }

    // Where PCRE2 reports a lookbehind, which is the start of the word only when
    // the word has three letters
    const lookbehindStart = this.#position - 3;

    this.#position++;

    if (assertion.type === "lookaround") {
      if (isCondition) this.#openOptionBlock();

      return yield this.#parseLookaround(
        assertion.direction,
        assertion.negated,
        assertion.atomic,
        lookbehindStart,
      );
    }

    if (this.#isAtomicScriptRun(assertion)) this.#openOptionBlock();

    this.#hasAtomicGroup ||= assertion.type === "atomicGroup";

    return {...assertion, content: yield this.#parseDelimitedContent()};
  }

  *#parseAlternation() {
    const branches = [yield this.#parseConcatenation()];

    while (this.#peek() === "|") {
      this.#position++;
      branches.push(yield this.#parseConcatenation());
    }

    return branches.length === 1
      ? branches[0]
      : {type: "alternation", branches: branches};
  }

  // Parses an atom other than a group, which #parseGroup() parses.
  #parseAtom() {
    const char = this.#peek();

    if (char === "[") return this.#parseCharacterClass();

    if (char === "\\") return this.#parseEscape();

    if (char === ".") {
      this.#position++;
      return {type: "dot"};
    }

    if (char === "^") {
      this.#position++;
      return {type: "anchor", kind: "lineStart"};
    }

    if (char === "$") {
      this.#position++;
      return {type: "anchor", kind: "lineEnd"};
    }

    return {type: "literal", codePoint: this.#takeCodePoint()};
  }

  // Parses the digits of a braced escape and the closing brace, with the
  // position at the first digit, and returns the code point. Like PCRE2, it
  // checks the value before the closing brace, and reads no digits followed by
  // a space or tab as 0, which only \N{U+ } can have.
  #parseBracedDigits(isDigit, radix, invalidDigitMessage) {
    if (this.#atEnd() || this.#peek() === "}") {
      throw new RegexParseError(
        "digits missing after \\x or in \\x{} or \\o{} or \\N{U+}",
        this.#position,
      );
    }

    const maxCodePoint = this.#unicode ? 0x10ffff : 0xff;
    let value = 0;

    while (value <= maxCodePoint && isDigit(this.#peek())) {
      value = value * radix + parseInt(this.#peek(), radix);
      this.#position++;
    }

    this.#skipSpacesAndTabs();

    if (value > maxCodePoint) {
      while (isDigit(this.#peek())) this.#position++;

      throw new RegexParseError(
        "character code point value in \\x{} or \\o{} is too large",
        this.#position,
      );
    }

    if (this.#unicode && value >= 0xd800 && value <= 0xdfff) {
      throw new RegexParseError(
        "disallowed Unicode code point (>= 0xd800 && <= 0xdfff)",
        this.#position,
      );
    }

    if (this.#peek() !== "}") {
      // The error is reported after the offending char
      if (!this.#atEnd()) this.#takeCodePoint();

      throw new RegexParseError(invalidDigitMessage, this.#position);
    }

    this.#position++;

    return value;
  }

  #parseBracedHexDigits() {
    return this.#parseBracedDigits(
      (char) => this.#isHexDigit(char),
      16,
      "non-hex character in \\x{} (closing brace missing?)",
    );
  }

  // Parses a (?|...) branch reset group, with the position at the |.
  // Each top-level branch restarts group numbering from the same base, matching
  // PCRE2 behavior.
  *#parseBranchReset() {
    this.#position++;
    this.#openGroup();

    this.#hasBranchReset = true;

    const baseGroupCount = this.#groupCount;
    const branches = [];
    let maxGroupCount = baseGroupCount;

    while (true) {
      this.#groupCount = baseGroupCount;

      branches.push(yield this.#parseConcatenation());

      if (this.#groupCount > maxGroupCount) maxGroupCount = this.#groupCount;

      if (this.#peek() !== "|") break;

      this.#position++;
    }

    this.#groupCount = maxGroupCount;
    this.#requireGroupClose();
    this.#nestingDepth--;

    const content =
      branches.length === 1
        ? branches[0]
        : {type: "alternation", branches: branches};

    return {type: "branchResetGroup", content: content};
  }

  // Parses a capturing group, with the position just past its opening.
  *#parseCapturingGroup(name) {
    // PCRE2 looks for the end of the pattern before it numbers an unnamed group
    if (name === null && !this.#atEnd()) this.#raiseIfTooManyGroups();

    // Groups are numbered by opening parenthesis order
    const number = ++this.#groupCount;
    const start = this.#position;

    const content = yield this.#parseDelimitedContent();

    // Lookbehind length checks resolve references through a duplicated
    // number to the first group that received it
    if (!this.#groups.has(number)) {
      this.#groups.set(number, {
        content: content,
        start: start,
        end: this.#position - 1,
        lengthRange: null,
      });
    }

    return {type: "group", number: number, name: name, content: content};
  }

  #parseCharacterClass() {
    this.#position++;

    this.#raiseIfPosixSyntaxOutsideClass();

    const negated = this.#parseClassStart();
    const items = this.#parseClassItems();

    return {type: "class", negated: negated, items: items};
  }

  // Parses the class members up to the closing ], one char or set (a shorthand,
  // a property or a POSIX class) at a time. Like in PCRE2, the range state
  // tells what a - or a char means after what was read so far:
  // - none: at the class start or after a finished range, a - is a plain char
  // - char: after a char that can start a range
  // - started: after a char and a -, the next char ends the range
  // - set: after a set
  // - setDash: after a set and a -, where only the closing ] is valid
  // Quote markers and ignored chars don't change it. The - is added as
  // a literal, which it stays when the class ends right after it.
  #parseClassItems() {
    const items = [];
    let dashEnd = null;
    let inQuote = false;
    let rangeState = "none";

    const raiseInvalidRange = (position) => {
      throw new RegexParseError("invalid range in character class", position);
    };

    const addChar = (codePoint) => {
      if (rangeState === "setDash") raiseInvalidRange(dashEnd);

      if (rangeState !== "started") {
        items.push({type: "literal", codePoint: codePoint});
        rangeState = "char";
        return;
      }

      const from = items.at(-2).codePoint;

      if (codePoint < from) {
        throw new RegexParseError(
          "range out of order in character class",
          this.#position,
        );
      }

      // The range replaces its start and the -
      items.splice(-2, 2, {type: "range", from: from, to: codePoint});
      rangeState = "none";
    };

    const raiseIfSetInRange = () => {
      if (rangeState === "started") raiseInvalidRange(this.#position);
      if (rangeState === "setDash") raiseInvalidRange(dashEnd);
    };

    const addSet = (set) => {
      raiseIfSetInRange();

      items.push(set);
      rangeState = "set";
    };

    // ] is a literal member when it's the first item, matching PCRE2 behavior
    if (this.#peek() === "]") addChar(this.#takeCodePoint());

    while (true) {
      if (this.#atEnd()) {
        throw new RegexParseError(
          "missing terminating ] for character class",
          this.#position,
        );
      }

      const char = this.#peek();
      const nextChar = this.#source[this.#position + 1];

      if (char === "\\" && nextChar === "E") {
        this.#position += 2;
        inQuote = false;
        continue;
      }

      if (inQuote) {
        addChar(this.#takeCodePoint());
        continue;
      }

      if (char === "\\" && nextChar === "Q") {
        this.#position += 2;
        inQuote = true;
        continue;
      }

      // Extended-more mode ignores unescaped spaces and tabs in classes
      if (this.#extendedMore && (char === " " || char === "\t")) {
        this.#position++;
        continue;
      }

      if (char === "]") {
        this.#position++;
        return items;
      }

      if (char === "-" && (rangeState === "char" || rangeState === "set")) {
        this.#position++;
        items.push({type: "literal", codePoint: 45});
        dashEnd = this.#position;
        rangeState = rangeState === "char" ? "started" : "setDash";
        continue;
      }

      const set = this.#tryParseClassSetEscape();

      if (set !== null) {
        addSet(set);
        continue;
      }

      if (char === "[") {
        const elementStart = this.#position;
        const elementEnd = this.#findPosixSyntaxEnd(elementStart + 1);

        if (elementEnd !== null) {
          this.#position = elementEnd;

          // PCRE2 reports a range error before an error in the element
          raiseIfSetInRange();
          addSet(this.#buildPosixClass(elementStart));
          continue;
        }
      }

      addChar(this.#parseClassSingleCodePoint());
    }
  }

  // Parses a single unquoted class member char, either plain or produced by
  // an escape.
  #parseClassSingleCodePoint() {
    if (this.#peek() !== "\\") return this.#takeCodePoint();

    this.#position++;

    if (this.#atEnd()) {
      throw new RegexParseError("\\ at end of pattern", this.#position);
    }

    const char = this.#peek();

    if (char === "N") {
      this.#position++;

      const codePoint = this.#tryParseNamedCodePoint();

      if (codePoint !== null) return codePoint;

      if (this.#peek() === "{") this.#raiseNamedCharError();

      throw new RegexParseError(
        "\\N is not supported in a class",
        this.#position,
      );
    }

    if (INVALID_CLASS_ESCAPES.has(char)) {
      this.#position++;
      throw new RegexParseError(
        "escape sequence is invalid in character class",
        this.#position,
      );
    }

    const codePoint = this.#tryParseCharEscapeCodePoint(true);

    if (codePoint !== null) return codePoint;

    this.#raiseEscapeError();
  }

  // Consumes the chars before the first class member and returns whether the
  // class is negated. The ^ can come after chars that are ignored, matching
  // PCRE2 behavior. A second ^ is the first member, and so is the content of
  // a non-empty quote.
  #parseClassStart() {
    let negated = false;

    while (true) {
      const char = this.#peek();

      if (this.#source.startsWith("\\E", this.#position)) {
        this.#position += 2;
      } else if (this.#source.startsWith("\\Q\\E", this.#position)) {
        this.#position += 4;
      } else if (this.#extendedMore && (char === " " || char === "\t")) {
        this.#position++;
      } else if (char === "^" && !negated) {
        negated = true;
        this.#position++;
      } else {
        return negated;
      }
    }
  }

  *#parseConcatenation() {
    const outerBranchOffset = this.#branchOffset;
    const items = [];

    this.#branchOffset = 0;

    while (true) {
      // A quantifier after ignored chars applies to the item before them,
      // matching PCRE2 behavior
      this.#skipIgnored();

      if (this.#atEnd() || this.#peek() === "|" || this.#peek() === ")") break;

      // \Q...\E quoting: quoted chars are literal atoms, so a quantifier
      // after \E applies to the last quoted char, matching PCRE2 behavior
      if (this.#peek() === "\\" && this.#source[this.#position + 1] === "Q") {
        this.#position += 2;

        while (!this.#atEnd()) {
          if (
            this.#peek() === "\\" &&
            this.#source[this.#position + 1] === "E"
          ) {
            this.#position += 2;
            break;
          }

          items.push({type: "literal", codePoint: this.#takeCodePoint()});
        }

        continue;
      }

      const wordEdgeItems = this.#tryParseWordEdgeClass();

      if (wordEdgeItems !== null) {
        items.push(...wordEdgeItems);
        continue;
      }

      const bounds = this.#tryParseQuantifierBounds();

      if (bounds === null) {
        items.push(
          this.#peek() === "(" ? yield this.#parseGroup() : this.#parseAtom(),
        );

        continue;
      }

      const lastItem = items.at(-1);

      // PCRE2 checks the item right after the bounds, before it looks for the
      // quantifier's mode
      if (!this.#isRepeatable(lastItem)) {
        throw new RegexParseError(
          "quantifier does not follow a repeatable item",
          this.#position,
        );
      }

      const mode = this.#parseQuantifierMode();

      this.#hasAtomicGroup ||=
        mode === "possessive" && lastItem.content !== undefined;

      items[items.length - 1] = {
        type: "quantifier",
        min: bounds.min,
        max: bounds.max,
        mode: mode,
        // PCRE2 wraps a quantified (*ACCEPT) in a non-capturing group
        item:
          lastItem.type === "verb"
            ? {type: "nonCapturingGroup", content: lastItem}
            : lastItem,
      };
    }

    this.#branchOffset = outerBranchOffset;

    return items.length === 1
      ? items[0]
      : {type: "concatenation", items: items};
  }

  // Parses the condition of a conditional group, with the position just past
  // the condition's opening parenthesis.
  *#parseCondition(conditionOpenPosition) {
    if (this.#atEnd()) {
      throw new RegexParseError("missing closing parenthesis", this.#position);
    }

    const char = this.#peek();

    // Assertion condition: the condition parentheses are the assertion's own
    if (char === "?" || char === "*") {
      // PCRE2 goes on at the condition's parenthesis
      this.#position = conditionOpenPosition;
      this.#openGroup();

      const assertion = yield this.#parseConditionAssertion();

      this.#nestingDepth--;

      return {kind: "assertion", assertion: assertion};
    }

    // Numeric condition, absolute or relative
    const number = this.#tryParseGroupNumber();

    if (number !== null) {
      const numberEnd = this.#position;

      if (number === 0) this.#raiseMissingGroup(numberEnd);

      this.#requireConditionClose();

      // PCRE2 keeps the position two chars before the end of the number
      return this.#recordReference(
        {kind: "group", number: number, name: null},
        numberEnd - 2,
      );
    }

    if (this.#startsVersionCondition()) return this.#parseVersionCondition();

    if (this.#source.startsWith("R&", this.#position)) {
      this.#position += 2;

      const {name, nameStart} = this.#parseSubpatternName(")");

      return this.#recordReference(
        {kind: "recursion", number: null, name: name},
        nameStart,
      );
    }

    // Delimited name condition, which is always a group's name
    if (char === "<" || char === "'") {
      const terminator = char === "<" ? ">" : "'";

      this.#position++;

      const {name, nameStart} = this.#parseSubpatternName(terminator);

      this.#requireConditionClose();

      return this.#recordReference(
        {kind: "group", number: null, name: name},
        nameStart,
      );
    }

    // Bare word: DEFINE, R with an optional number, or a group name
    const {name: word, nameStart: wordStart} = this.#parseSubpatternName(")");

    if (word === "DEFINE") return {kind: "define"};

    if (/^R\d*$/.test(word)) return this.#buildRecursionWord(word, wordStart);

    return this.#recordReference(
      {kind: "group", number: null, name: word},
      wordStart,
    );
  }

  // Parses a conditional group (?(condition)yes|no), with the position
  // at the condition's opening parenthesis.
  *#parseConditional() {
    const conditionOpenPosition = this.#position;

    this.#position++;

    const condition = yield this.#parseCondition(conditionOpenPosition);

    // Like in PCRE2, the other conditions leave the offset as it is
    if (condition.kind === "define") {
      this.#branchOffset = conditionOpenPosition + 1;
    } else if (condition.kind === "group" && condition.number !== null) {
      this.#branchOffset = this.#references.get(condition).errorPosition - 2;
    }

    const content = yield this.#parseDelimitedContent();

    const [yes, ...noBranches] = this.#listBranches(content);

    // PCRE2 raises these two after all the other errors
    if (condition.kind === "define") {
      if (noBranches.length > 0) {
        this.#branchCountError ??= new RegexParseError(
          "DEFINE subpattern contains more than one branch",
          this.#branchOffset,
        );
      }
    } else if (noBranches.length > 1) {
      this.#branchCountError ??= new RegexParseError(
        "conditional subpattern contains more than two branches",
        this.#branchOffset,
      );
    }

    let no = null;

    if (noBranches.length === 1) no = noBranches[0];
    // The other checks still have to see all the branches
    else if (noBranches.length > 1) {
      no = {type: "alternation", branches: noBranches};
    }

    return {type: "conditional", condition: condition, yes: yes, no: no};
  }

  // Parses the assertion that is the condition of a conditional group, with the
  // position at the condition's opening parenthesis. When that starts a comment, the
  // assertion comes later, after everything PCRE2 ignores between items.
  *#parseConditionAssertion() {
    this.#skipIgnored();

    if (this.#atEnd()) {
      throw new RegexParseError("missing closing parenthesis", this.#position);
    }

    // PCRE2 checks what the condition is before it parses it, and wants at least
    // three chars after the parenthesis. It takes a callout too, which the client
    // doesn't have.
    if (
      !/^\((?:\*[a-z].|\?(?:[=!C].|<[=!]))/s.test(
        this.#source.slice(this.#position, this.#position + 4),
      )
    ) {
      // The error is reported after the offending char, but before a \Q
      if (!this.#source.startsWith("\\Q", this.#position)) {
        this.#takeCodePoint();
      }

      this.#raiseAssertionExpected();
    }

    return yield this.#parseGroup(true);
  }

  // Parses a \cx control escape, with the position just past the c.
  #parseControlEscape() {
    if (this.#atEnd()) {
      throw new RegexParseError("\\c at end of pattern", this.#position);
    }

    const codePoint = this.#takeCodePoint();

    if (codePoint < 32 || codePoint > 126) {
      throw new RegexParseError(
        "\\c must be followed by a printable ASCII character",
        this.#position,
      );
    }

    const upperCased =
      codePoint >= 97 && codePoint <= 122 ? codePoint - 32 : codePoint;

    return upperCased ^ 0x40;
  }

  // Parses an alternation and consumes the required closing parenthesis.
  *#parseDelimitedContent() {
    this.#openGroup();

    const content = yield this.#parseAlternation();

    this.#requireGroupClose();
    this.#nestingDepth--;

    return content;
  }

  // Parses a \ddd escape starting with a non-zero digit, with the position at
  // the first digit. Like in PCRE2, it's a backreference when it has a single
  // digit, starts with 8 or 9, or that many groups are already open. Otherwise
  // it's an octal character escape, and the digits past it are literals.
  #parseDigitEscape() {
    const digitsStart = this.#position;

    while (this.#isDigit(this.#peek())) this.#position++;

    const digits = this.#source.slice(digitsStart, this.#position);
    const number = Number(digits);

    if (digits.length > 1 && digits[0] <= "7" && number > this.#groupCount) {
      this.#position = digitsStart;
      return {type: "literal", codePoint: this.#parseOctalEscape()};
    }

    if (number > MAX_GROUP_NUMBER) {
      throw new RegexParseError("subpattern number is too big", this.#position);
    }

    return this.#recordReference(
      {type: "backreference", number: number, name: null},
      this.#position,
    );
  }

  #parseEscape() {
    this.#position++;

    if (this.#atEnd()) {
      throw new RegexParseError("\\ at end of pattern", this.#position);
    }

    const char = this.#peek();
    const anchorKind = ESCAPE_ANCHOR_KINDS[char];

    if (anchorKind !== undefined) {
      this.#position++;
      return {type: "anchor", kind: anchorKind};
    }

    if (char === "N") return this.#parseNotNewlineEscape();

    if (SHORTHAND_CLASS_LETTERS.has(char)) {
      this.#position++;
      return this.#buildShorthand(char);
    }

    if (char === "R") {
      this.#position++;
      return {type: "newlineSequence"};
    }

    if (char === "X") {
      this.#position++;
      return {type: "graphemeCluster"};
    }

    if (char === "C") {
      this.#hasSingleByte = true;
      this.#position++;
      return {type: "singleByte"};
    }

    if (this.#isDigit(char) && char !== "0") return this.#parseDigitEscape();

    if (char === "g") return this.#parseGReference();

    if (char === "k") return this.#parseKReference();

    if (char === "K") {
      const node = {type: "matchStartReset"};

      if (this.#lookaroundDepth > 0) {
        this.#kViolation ??= {node: node, position: this.#position};
      }

      this.#position++;
      return node;
    }

    if (char === "p" || char === "P") return this.#parseUnicodeProperty(char);

    const codePoint = this.#tryParseCharEscapeCodePoint(false);

    if (codePoint !== null) return {type: "literal", codePoint: codePoint};

    this.#raiseEscapeError();
  }

  // Parses an extended character class (?[...]), with the position at the [. It's an
  // ordinary class when it's a single operand without brackets, like (?[ \d ]), and
  // otherwise a classOperation node, also for (?[ [a] ]), which PCRE2 never compiles
  // as the character itself.
  //
  // The functions in it recurse without yielding, since brackets nest at most
  // MAX_EXTENDED_CLASS_DEPTH deep.
  #parseExtendedClass() {
    let hasBrackets = false;

    const raise = (message, position = this.#position) => {
      throw new RegexParseError(message, position);
    };

    const raiseAfterChar = (message) => {
      this.#takeCodePoint();
      raise(message);
    };

    const raiseUnexpectedCharacter = () =>
      raiseAfterChar(
        "unexpected character in (?[...]) extended character class",
      );

    // Returns the next char that isn't ignored, without consuming it
    const nextChar = () => {
      while (true) {
        this.#skipSpacesAndTabs();

        if (this.#atEnd()) {
          raise("missing terminating ] for character class");
        }

        if (this.#source.startsWith("\\E", this.#position)) {
          this.#position += 2;
        } else if (this.#source.startsWith("\\Q", this.#position)) {
          this.#position += 2;

          // Only an empty quote is valid
          if (
            !this.#atEnd() &&
            !this.#source.startsWith("\\E", this.#position)
          ) {
            raiseUnexpectedCharacter();
          }
        } else {
          return this.#peek();
        }
      }
    };

    // Raises when the ] or ) at the position isn't the one that closes the given depth
    const checkCloser = (closer, depth) => {
      if (closer === "]" && depth > 1) raise("missing closing parenthesis");

      if (closer === ")" && depth === 1) {
        raiseAfterChar("unmatched closing parenthesis");
      }
    };

    // PCRE2 reports an operand without an operator before it only when it has read the
    // [ or (, or the whole POSIX class or escape
    const raiseIfAfterOperand = (isAfterOperand) => {
      if (isAfterOperand) {
        raise(
          "unexpected expression in extended character class (no preceding operator)",
        );
      }
    };

    const parseOperand = (char, depth, isAfterOperand) => {
      if (char === "\\") {
        const item = this.#tryParseClassSetEscape() ?? {
          type: "literal",
          codePoint: this.#parseClassSingleCodePoint(),
        };

        raiseIfAfterOperand(isAfterOperand);

        return {type: "class", negated: false, items: [item]};
      }

      if (char !== "[" && char !== "(") raiseUnexpectedCharacter();

      const start = this.#position;
      const posixEnd =
        char === "[" ? this.#findPosixSyntaxEnd(start + 1) : null;

      this.#position = posixEnd ?? start + 1;
      raiseIfAfterOperand(isAfterOperand);

      if (posixEnd !== null) {
        const item = this.#buildPosixClass(start);

        return {type: "class", negated: false, items: [item]};
      }

      if (depth === MAX_EXTENDED_CLASS_DEPTH) {
        raise("extended character class nesting is too deep", start);
      }

      hasBrackets = true;

      if (char === "[") {
        this.#position = start;
        return this.#parseCharacterClass();
      }

      if (this.#atEnd()) raise("missing closing parenthesis");

      return parseExpression(depth + 1);
    };

    // Parses an operand with the ! operators before it
    const parseNegatable = (depth, isAfterOperator) => {
      let char = nextChar();
      let notCount = 0;

      while (char === "!") {
        this.#position++;
        notCount++;
        char = nextChar();
      }

      if (char === "&" || Object.hasOwn(EXTENDED_CLASS_OPERATORS, char)) {
        raiseAfterChar(
          "unexpected operator in extended character class (no preceding operand)",
        );
      }

      if (char === "]" || char === ")") {
        checkCloser(char, depth);

        raiseAfterChar(
          isAfterOperator || notCount > 0
            ? "expected operand after operator in extended character class"
            : "empty expression in extended character class",
        );
      }

      let node = parseOperand(char, depth, false);

      // Pairs of ! cancel out, so one or two are enough, and a long run would nest
      // too deep
      const keptNotCount = Math.min(notCount, 2 - (notCount % 2));

      for (let i = 0; i < keptNotCount; i++) {
        node = {type: "classOperation", operator: "not", operands: [node]};
      }

      return node;
    };

    const parseIntersection = (depth, isAfterOperator) => {
      let node = parseNegatable(depth, isAfterOperator);

      while (nextChar() === "&") {
        this.#position++;

        node = {
          type: "classOperation",
          operator: "and",
          operands: [node, parseNegatable(depth, true)],
        };
      }

      return node;
    };

    // Parses what's in the brackets of the given depth, and the closing one
    const parseExpression = (depth) => {
      let node = parseIntersection(depth, false);

      while (true) {
        const char = nextChar();

        if (Object.hasOwn(EXTENDED_CLASS_OPERATORS, char)) {
          this.#position++;

          node = {
            type: "classOperation",
            operator: EXTENDED_CLASS_OPERATORS[char],
            operands: [node, parseIntersection(depth, true)],
          };
        } else if (char === "]" || char === ")") {
          checkCloser(char, depth);
          this.#position++;

          return node;
        } else if (char === "!") {
          this.#position++;
          raiseIfAfterOperand(true);
        } else {
          parseOperand(char, depth, true);
        }
      }
    };

    // The bracketed classes in it ignore spaces and tabs whatever the options are.
    // #parseInOptionScope() restores the option.
    this.#extendedMore = true;
    this.#position++;

    const node = parseExpression(1);

    if (this.#peek() !== ")") {
      raise("terminating ] with no following closing parenthesis in (?[...]");
    }

    this.#position++;

    return node.type === "class" && hasBrackets
      ? {type: "classOperation", operator: "or", operands: [node]}
      : node;
  }

  // Parses a \g reference, with the position at the g: a backreference (\gn,
  // \g{n} or \g{name}) or a subroutine call (\g<n>, \g'n', \g<name> or
  // \g'name'). A number can have a + or - sign, which makes it relative.
  #parseGReference() {
    this.#position++;

    const delimiter = this.#peek();

    if (delimiter === "{") return this.#parseGReferenceInBraces();

    if (delimiter === "<" || delimiter === "'") {
      const terminator = delimiter === "<" ? ">" : "'";
      const delimiterPosition = this.#position;

      this.#position++;

      const number = this.#tryParseGroupNumber(delimiterPosition);

      if (number === null) {
        return this.#parseNamedReference("subroutine", terminator);
      }

      this.#requireNumberTerminator(terminator);

      return this.#recordReference(
        {type: "subroutine", number: number, name: null},
        this.#position,
      );
    }

    const number = this.#tryParseGroupNumber();

    if (number === null) {
      throw new RegexParseError(
        "\\g is not followed by a braced, angle-bracketed, or quoted name/number or by a plain number",
        this.#position,
      );
    }

    return this.#buildGBackreference(number);
  }

  // Parses the \g{n} and \g{name} forms, with the position at the {.
  #parseGReferenceInBraces() {
    const bracePosition = this.#position;

    this.#position++;
    this.#skipSpacesAndTabs();

    const number = this.#tryParseGroupNumber(bracePosition);

    if (number === null) {
      return this.#parseNamedReference("backreference", "}");
    }

    this.#skipSpacesAndTabs();
    this.#requireNumberTerminator("}");

    return this.#buildGBackreference(number);
  }

  // Parses a parenthesized item, with the position at its opening parenthesis. It can
  // be the assertion that is the condition of a conditional group.
  *#parseGroup(isCondition = false) {
    this.#position++;

    const char = this.#peek();
    let parsing;

    if (char === "*") parsing = this.#parseVerb(isCondition);
    else if (char === "?") parsing = this.#parseGroupExtension(isCondition);
    else if (this.#noAutoCapture) parsing = this.#parseNonCapturingGroup();
    else parsing = this.#parseCapturingGroup(null);

    return yield this.#parseInOptionScope(parsing);
  }

  // Parses a group form starting with (?, with the position at the ?. It can be the
  // assertion that is the condition of a conditional group.
  *#parseGroupExtension(isCondition) {
    this.#position++;

    const char = this.#peek();

    if (char === ":") {
      this.#openOptionBlock();
      this.#position++;
      return yield this.#parseNonCapturingGroup();
    }

    if (char === ">") {
      this.#position++;
      this.#hasAtomicGroup = true;

      const content = yield this.#parseDelimitedContent();

      return {type: "atomicGroup", content: content};
    }

    if (char === "=" || char === "!") {
      this.#position++;
      if (isCondition) this.#openOptionBlock();

      return yield this.#parseLookaround("ahead", char === "!", true, null);
    }

    // (?* is a non-atomic positive lookahead
    if (char === "*") {
      this.#position++;
      return yield this.#parseLookaround("ahead", false, false, null);
    }

    if (char === "<") {
      const nextChar = this.#source[this.#position + 1];

      // (?<* is a non-atomic positive lookbehind
      if (nextChar === "=" || nextChar === "!" || nextChar === "*") {
        const lookbehindStart = this.#position - 2;

        this.#position += 2;
        if (isCondition) this.#openOptionBlock();

        return yield this.#parseLookaround(
          "behind",
          nextChar === "!",
          nextChar !== "*",
          lookbehindStart,
        );
      }

      this.#position++;
      return yield this.#parseNamedGroup(">");
    }

    if (char === "'") {
      this.#position++;
      return yield this.#parseNamedGroup("'");
    }

    if (char === "P") {
      const nextChar = this.#source[this.#position + 1];

      if (nextChar === "<") {
        this.#position += 2;
        return yield this.#parseNamedGroup(">");
      }

      if (nextChar === "=") {
        this.#position += 2;

        return this.#parseNamedReference("backreference", ")");
      }

      if (nextChar === ">") {
        this.#position += 2;

        return this.#parseNamedCall();
      }

      this.#position += 2;
      throw new RegexParseError(
        "unrecognized character after (?P",
        this.#position,
      );
    }

    if (char === "R") {
      this.#position++;

      if (this.#peek() !== ")") {
        throw new RegexParseError(
          "(?R (recursive pattern call) must be followed by a closing parenthesis",
          this.#position,
        );
      }

      this.#position++;

      // PCRE2 keeps the position of the closing parenthesis
      return this.#recordReference(
        {type: "subroutine", number: 0, name: null},
        this.#position - 1,
      );
    }

    const number = this.#tryParseGroupNumber();

    if (number !== null) {
      const numberEnd = this.#position;

      this.#requireGroupClose();

      return this.#recordReference(
        {type: "subroutine", number: number, name: null},
        numberEnd,
      );
    }

    // Unlike (?-, which can be an option setting, (?+ is always a call
    if (char === "+") {
      this.#position++;

      if (this.#atEnd()) {
        throw new RegexParseError(
          "missing closing parenthesis",
          this.#position,
        );
      }

      // The error is reported after the offending char
      this.#takeCodePoint();

      throw new RegexParseError("digit expected after (?+", this.#position);
    }

    if (char === "&") {
      this.#position++;

      return this.#parseNamedCall();
    }

    if (char === "(") return yield this.#parseConditional();

    if (char === "[") return this.#parseExtendedClass();

    // PCRE2 takes anything else for an option setting before it reads the letters,
    // except for (?C callouts, which the client doesn't have
    if (char !== undefined && char !== "C") {
      this.#openOptionBlock();
    }

    // (?) is an option setting without letters
    if ("iJmnsUxa^-)".includes(char)) return yield this.#parseOptionSetting();

    if (char === "|") return yield this.#parseBranchReset();

    this.#position++;
    throw new RegexParseError(
      "unrecognized character after (? or (?-",
      this.#position,
    );
  }

  // Parses a \xhh or \x{hhh...} hex escape, with the position just past the x.
  #parseHexEscape() {
    if (this.#peek() === "{") {
      this.#position++;
      this.#skipSpacesAndTabs();

      return this.#parseBracedHexDigits();
    }

    const digitsStart = this.#position;

    while (this.#position - digitsStart < 2 && this.#isHexDigit(this.#peek())) {
      this.#position++;
    }

    if (this.#position === digitsStart) {
      throw new RegexParseError(
        "digits missing after \\x or in \\x{} or \\o{} or \\N{U+}",
        this.#position,
      );
    }

    return parseInt(this.#source.slice(digitsStart, this.#position), 16);
  }

  // Runs the given generator, which parses a parenthesized item, and restores
  // the parse options its content changed, matching PCRE2 behavior. It also closes
  // the item's option block.
  *#parseInOptionScope(parsing) {
    const savedDupnames = this.#dupnames;
    const savedExtended = this.#extended;
    const savedExtendedMore = this.#extendedMore;
    const savedHasOptionBlock = this.#hasOptionBlock;
    const savedNoAutoCapture = this.#noAutoCapture;
    const savedOptionBlockCount = this.#optionBlockCount;

    this.#hasOptionBlock = false;

    const node = yield parsing;

    // Inline option settings persist to the end of the enclosing group
    if (node.type !== "optionSetting") {
      this.#dupnames = savedDupnames;
      this.#extended = savedExtended;
      this.#extendedMore = savedExtendedMore;
      this.#noAutoCapture = savedNoAutoCapture;
    }

    // The block of an option setting stays open as the block of the enclosing group,
    // unless that has one already
    if (node.type !== "optionSetting" || savedHasOptionBlock) {
      this.#hasOptionBlock = savedHasOptionBlock;
      this.#optionBlockCount = savedOptionBlockCount;
    }

    return node;
  }

  // Parses a \k named reference (\k<name>, \k'name' or \k{name}),
  // with the position at the k.
  #parseKReference() {
    this.#position++;

    const delimiter = this.#peek();
    let terminator = null;

    if (delimiter === "<") terminator = ">";
    else if (delimiter === "'") terminator = "'";
    else if (delimiter === "{") terminator = "}";

    if (terminator === null) {
      throw new RegexParseError(
        "\\k is not followed by a braced, angle-bracketed, or quoted name",
        this.#position,
      );
    }

    this.#position++;

    return this.#parseNamedReference("backreference", terminator);
  }

  // Parses lookaround content up to the closing parenthesis and builds the
  // node, recording where a lookbehind starts for the length checks, which run
  // only after the whole pattern has been parsed.
  *#parseLookaround(direction, negated, atomic, start) {
    this.#lookaroundDepth++;
    const content = yield this.#parseDelimitedContent();
    this.#lookaroundDepth--;

    const node = {
      type: "lookaround",
      direction: direction,
      negated: negated,
      atomic: atomic,
      content: content,
      lengths: null,
    };

    if (direction === "behind") this.#lookbehindPositions.set(node, start);

    return node;
  }

  // Parses the name and the closing parenthesis of a (?&name) or (?P>name)
  // call, with the position at the name start.
  #parseNamedCall() {
    const node = this.#parseNamedReference("subroutine", null);

    this.#requireGroupClose();

    return node;
  }

  // Parses a named capturing group, with the position at the name start.
  *#parseNamedGroup(terminator) {
    const {name} = this.#parseSubpatternName(terminator);

    this.#raiseIfTooManyGroups();

    // PCRE2 checks this before it looks the name up, so also for a repeated name
    if (this.#namedGroupCount >= MAX_NAMED_GROUPS) {
      throw new RegexParseError(
        `too many named subpatterns (maximum ${MAX_NAMED_GROUPS})`,
        this.#position,
      );
    }

    this.#recordNamedGroup(name, this.#groupCount + 1);

    return yield this.#parseCapturingGroup(name);
  }

  // Parses a subpattern name followed by the given terminator, if any, into
  // a reference node of the given type, with the position where the name, or
  // the spaces and tabs before a name in braces, start.
  #parseNamedReference(type, terminator) {
    const {name, nameStart} = this.#parseSubpatternName(terminator);

    return this.#recordReference(
      {type: type, number: null, name: name},
      nameStart,
    );
  }

  // Parses the content of a non-capturing group, with the position at its start.
  *#parseNonCapturingGroup() {
    const content = yield this.#parseDelimitedContent();

    return {type: "nonCapturingGroup", content: content};
  }

  // Parses \N (not-newline), which a quantifier can follow, or the \N{U+hhhh}
  // code point form, with the position at the N.
  #parseNotNewlineEscape() {
    this.#position++;

    const codePoint = this.#tryParseNamedCodePoint();

    if (codePoint !== null) return {type: "literal", codePoint: codePoint};

    if (this.#peek() === "{") {
      const escapeEnd = this.#position;

      // Only checked here, the quantifier is parsed after the atom
      if (this.#tryParseBraceBounds(escapeEnd) === null) {
        this.#raiseNamedCharError();
      }

      this.#position = escapeEnd;
    }

    return {type: "notNewline"};
  }

  // Parses a \o{ddd...} octal escape, with the position just past the o.
  #parseOctalBraceEscape() {
    if (this.#peek() !== "{") {
      throw new RegexParseError(
        "missing opening brace after \\o",
        this.#position,
      );
    }

    this.#position++;
    this.#skipSpacesAndTabs();

    return this.#parseBracedDigits(
      (char) => this.#isOctalDigit(char),
      8,
      "non-octal character in \\o{} (closing brace missing?)",
    );
  }

  // Parses an octal escape of up to 3 octal digits, with the position
  // at the first digit.
  #parseOctalEscape() {
    const digitsStart = this.#position;

    while (
      this.#position - digitsStart < 3 &&
      this.#isOctalDigit(this.#peek())
    ) {
      this.#position++;
    }

    const value = parseInt(this.#source.slice(digitsStart, this.#position), 8);

    if (!this.#unicode && value > 0xff) {
      throw new RegexParseError(
        "octal value is greater than \\377 in 8-bit non-UTF-8 mode",
        this.#position,
      );
    }

    return value;
  }

  // Parses an inline option setting (?imsx-imsx) or option group
  // (?imsx-imsx:...), incl. the (?^...) reset forms, with the position
  // at the first option char.
  *#parseOptionSetting() {
    let reset = false;

    if (this.#peek() === "^") {
      reset = true;
      this.#position++;
    }

    const set = this.#scanOptionLetters();
    let unset = "";

    if (this.#peek() === "-") {
      this.#position++;

      if (reset) {
        throw new RegexParseError(
          "invalid hyphen in option setting",
          this.#position,
        );
      }

      unset = this.#scanOptionLetters();
    }

    if (this.#peek() === ":") {
      this.#position++;
      this.#applyOptionLetters(reset, set, unset);

      const content = yield this.#parseDelimitedContent();

      return {
        type: "optionGroup",
        reset: reset,
        set: set,
        unset: unset,
        content: content,
      };
    }

    if (this.#peek() === ")") {
      this.#position++;
      this.#applyOptionLetters(reset, set, unset);

      return {type: "optionSetting", reset: reset, set: set, unset: unset};
    }

    if (this.#atEnd()) {
      throw new RegexParseError("missing closing parenthesis", this.#position);
    }

    this.#position++;
    throw new RegexParseError(
      "unrecognized character after (? or (?-",
      this.#position,
    );
  }

  *#parsePattern() {
    const startOptions = this.#parseStartOptions();
    const node = yield this.#parseAlternation();

    // Only an unmatched ) can stop the top-level alternation before the end
    if (!this.#atEnd()) {
      this.#position++;
      throw new RegexParseError(
        "unmatched closing parenthesis",
        this.#position,
      );
    }

    if (startOptions.length === 0) return node;

    return {
      type: "concatenation",
      items: [...startOptions, ...this.#listItems(node)],
    };
  }

  // Parses the ? or + that makes a quantifier lazy or possessive, with the
  // position past the bounds. Ignored chars can stand before it.
  #parseQuantifierMode() {
    this.#skipIgnored();

    if (this.#peek() === "?") {
      this.#position++;
      return "lazy";
    }

    if (this.#peek() === "+") {
      this.#position++;
      return "possessive";
    }

    return "greedy";
  }

  // Parses (*VERB) option settings at the start of the pattern.
  // A (* sequence that doesn't form a valid start option is left for the
  // regular verb parsing, which raises the error PCRE2 produces, except for a
  // LIMIT_ verb with a wrong value.
  // PCRE2 reads all the settings before it rejects UTF mode, so that error
  // points past the last one, whether a verb or an option enabled the mode.
  #parseStartOptions() {
    const options = [];

    for (const {name, value, endPosition, errorPosition} of scanStartOptions(
      this.#source,
    )) {
      if (errorPosition !== undefined) {
        throw new RegexParseError(
          "(*VERB) not recognized or malformed",
          errorPosition,
        );
      }

      this.#position = endPosition;

      if (name === "UTF" || name === "UTF8") {
        this.#hasUtfVerb = true;
        this.#unicode = true;
      }

      if (name === "UCP") this.#ucp = true;

      // The last newline verb wins, also over the compile option
      this.#newlineType = ERTS.regex.newlineVerbs[name] ?? this.#newlineType;

      options.push({type: "startOption", name: name, value: value});
    }

    if (this.#neverUtf && this.#unicode) {
      throw new RegexParseError(
        "using UTF is disabled by the application",
        this.#position,
      );
    }

    return options;
  }

  // Parses a subpattern name followed by the given terminator, or by anything
  // when it's null. Like in PCRE2, spaces and tabs can stand around a name in
  // braces, and the position is at the first of them, or at the name start.
  #parseSubpatternName(terminator) {
    const isBraced = terminator === "}";

    if (isBraced) this.#skipSpacesAndTabs();

    const nameStart = this.#position;
    const firstCodePoint = this.#source.codePointAt(this.#position);

    if (
      firstCodePoint !== undefined &&
      this.#isNameDigitCodePoint(firstCodePoint)
    ) {
      this.#takeCodePoint();
      throw new RegexParseError(
        "subpattern name must start with a non-digit",
        this.#position,
      );
    }

    while (!this.#atEnd()) {
      const codePoint = this.#source.codePointAt(this.#position);

      if (!this.#isNameCharCodePoint(codePoint)) break;

      this.#takeCodePoint();
    }

    const name = this.#source.slice(nameStart, this.#position);

    if (name.length === 0) {
      throw new RegexParseError("subpattern name expected", this.#position);
    }

    this.#checkNameLength(name);

    if (isBraced) this.#skipSpacesAndTabs();

    if (terminator !== null) {
      if (this.#peek() !== terminator) {
        throw new RegexParseError(
          "syntax error in subpattern name (missing terminator?)",
          this.#position,
        );
      }

      this.#position++;
    }

    return {name: name, nameStart: nameStart};
  }

  // Parses a \p{name}, \P{name}, \p{^name} or single-letter \pX Unicode
  // property escape, with the position at the p or P.
  #parseUnicodeProperty(letter) {
    this.#position++;

    const {isCaretNegated, spelling} =
      this.#peek() === "{"
        ? this.#scanBracedPropertyName()
        : {isCaretNegated: false, spelling: this.#scanPropertyLetter()};

    const name = canonicalPropertyName(spelling);

    if (name === null) {
      throw new RegexParseError(
        "unknown property after \\P or \\p",
        this.#position,
      );
    }

    return {
      type: "unicodeProperty",
      name: name,
      negated: (letter === "P") !== isCaretNegated,
    };
  }

  // Parses a (*VERB) or (*VERB:name) backtracking control verb or a (*name:...)
  // alpha assertion, with the position at the *.
  *#parseVerb(isCondition) {
    const asteriskPosition = this.#position;

    this.#position++;

    const wordStart = this.#position;

    while (this.#isWordChar(this.#peek())) this.#position++;

    const word = this.#source.slice(wordStart, this.#position);

    // (*) is parsed as a group with a misplaced quantifier, matching PCRE2
    if (word === "" && this.#peek() !== ":") {
      throw new RegexParseError(
        "quantifier does not follow a repeatable item",
        asteriskPosition + 1,
      );
    }

    this.#checkNameLength(word);

    // PCRE2 tells the two apart by the first char
    if (/^[a-z]/.test(word)) {
      return yield this.#parseAlphaAssertion(word, isCondition);
    }

    let kind;

    if (word === "") {
      kind = "mark";
    } else if (Object.hasOwn(VERB_KINDS, word)) {
      kind = VERB_KINDS[word];
    } else {
      throw new RegexParseError(
        "(*VERB) not recognized or malformed",
        this.#position,
      );
    }

    let name = null;

    if (this.#peek() === ":") {
      this.#position++;

      const nameStart = this.#position;

      while (!this.#atEnd() && this.#peek() !== ")") this.#position++;

      name = this.#source.slice(nameStart, this.#position);

      if (!this.#atEnd() && this.#codeUnitCount(name) > MAX_VERB_NAME_LENGTH) {
        throw new RegexParseError(
          "name is too long in (*MARK), (*PRUNE), (*SKIP), or (*THEN)",
          this.#position,
        );
      }
    }

    if (kind === "mark" && (name === null || name === "")) {
      throw new RegexParseError(
        "(*MARK) must have an argument",
        this.#position,
      );
    }

    if (this.#peek() !== ")") {
      throw new RegexParseError(
        "(*VERB) not recognized or malformed",
        this.#position,
      );
    }

    this.#position++;

    return {type: "verb", verb: kind, name: name === "" ? null : name};
  }

  // Parses a (?(VERSION>=n.m) or (?(VERSION=n.m) condition,
  // with the position at the V.
  #parseVersionCondition() {
    const raiseSyntaxError = () => {
      throw new RegexParseError(
        "syntax error or number too big in (?(VERSION condition",
        this.#position,
      );
    };

    // PCRE2 reports some of the errors after the offending char
    const raiseSyntaxErrorAfterChar = () => {
      if (!this.#atEnd()) this.#takeCodePoint();

      raiseSyntaxError();
    };

    const scanNumber = () => {
      const digitsStart = this.#position;

      while (this.#isDigit(this.#peek())) this.#position++;

      const number = Number(this.#source.slice(digitsStart, this.#position));

      if (number > MAX_VERSION_NUMBER) raiseSyntaxError();

      return number;
    };

    this.#position += "VERSION".length;

    const gte = this.#peek() === ">";
    const raiseOperatorError = gte
      ? raiseSyntaxError
      : raiseSyntaxErrorAfterChar;

    if (gte) this.#position++;

    if (this.#peek() !== "=") raiseOperatorError();

    this.#position++;

    if (!this.#isDigit(this.#peek())) raiseOperatorError();

    const major = scanNumber();
    let minor = 0;

    if (this.#peek() === ".") {
      this.#position++;

      if (!this.#isDigit(this.#peek())) raiseSyntaxErrorAfterChar();

      minor = scanNumber();
    }

    if (this.#peek() !== ")") raiseSyntaxErrorAfterChar();

    this.#position++;

    return {kind: "version", gte: gte, major: major, minor: minor};
  }

  #peek() {
    return this.#source[this.#position];
  }

  #raiseAssertionExpected() {
    throw new RegexParseError(
      "atomic assertion expected after (?( or (?(?C)",
      this.#position,
    );
  }

  // Raises the error PCRE2 produces for an escape with no valid meaning,
  // with the position at the escape char.
  #raiseEscapeError() {
    const char = this.#peek();

    if (UNSUPPORTED_BY_PCRE2_ESCAPES.has(char)) {
      this.#position++;
      throw new RegexParseError(
        "PCRE2 does not support \\F, \\L, \\l, \\N{name}, \\U, or \\u",
        this.#position,
      );
    }

    this.#position++;
    throw new RegexParseError(
      "unrecognized character follows \\",
      this.#position,
    );
  }

  // Detects the common mistake of using [:name:] as a whole class,
  // e.g. [:alpha:] instead of [[:alpha:]], and the unsupported [.name.] and
  // [=name=], matching PCRE2 behavior.
  #raiseIfPosixSyntaxOutsideClass() {
    const end = this.#findPosixSyntaxEnd(this.#position);

    if (end === null) return;

    throw new RegexParseError(
      this.#peek() === ":"
        ? "POSIX named classes are supported only within a class"
        : "POSIX collating elements are not supported",
      end,
    );
  }

  #raiseIfTooManyGroups() {
    if (this.#groupCount >= MAX_GROUP_NUMBER) {
      throw new RegexParseError(
        `too many capturing groups (maximum ${MAX_GROUP_NUMBER})`,
        this.#position,
      );
    }
  }

  #raiseMissingGroup(position) {
    throw new RegexParseError("reference to non-existent subpattern", position);
  }

  // Raises on the \N{name} form, with the position at the {.
  #raiseNamedCharError() {
    throw new RegexParseError(
      "PCRE2 does not support \\F, \\L, \\l, \\N{name}, \\U, or \\u",
      this.#position + 1,
    );
  }

  // Raises the first \K-in-lookaround, missing-reference or too big recursion number
  // error in source order, if there's one. PCRE2 reports the \K error at the end of
  // the pattern.
  #raiseReferenceErrors() {
    let missingPosition = null;
    let isTooBig = false;

    for (const [reference, {errorPosition}] of this.#references) {
      if (this.#isMissingReference(reference)) {
        missingPosition = errorPosition;
        // The other too big numbers are refused as soon as they're read
        isTooBig = reference.number > MAX_GROUP_NUMBER;
        break;
      }
    }

    if (
      this.#kViolation !== null &&
      (missingPosition === null || this.#kViolation.position < missingPosition)
    ) {
      throw new RegexParseError(
        "\\K is not allowed in lookarounds (but see PCRE2_EXTRA_ALLOW_LOOKAROUND_BSK)",
        this.#source.length,
      );
    }

    if (isTooBig) {
      throw new RegexParseError(
        "subpattern number is too big",
        missingPosition,
      );
    }

    if (missingPosition !== null) {
      this.#raiseMissingGroup(missingPosition);
    }
  }

  #raiseUnknownAlphaAssertion() {
    throw new RegexParseError(
      "(*alpha_assertion) not recognized",
      this.#position,
    );
  }

  #raiseUnlimitedLookbehind(position) {
    throw new RegexParseError(
      "length of lookbehind assertion is not limited",
      position,
    );
  }

  // Records a named group, with the position past the terminator of its name. In
  // a (?|...) a name can repeat with the number it already has, which PCRE2 doesn't
  // count as another named group. Like PCRE2, which looks for the first named group
  // with the same name or number, it takes another name for a number when the name
  // was there before the number.
  #recordNamedGroup(name, number) {
    const group = this.#namedGroups.get(name);
    const numberIndex = this.#numberIndexes.get(number);

    if (numberIndex < (group?.index ?? Infinity)) {
      throw new RegexParseError(
        "different names for subpatterns of the same number are not allowed",
        this.#position,
      );
    }

    if (group === undefined) {
      this.#namedGroups.set(name, {
        index: this.#namedGroupCount,
        numbers: [number],
      });
    } else {
      if (group.numbers[0] === number) return;

      if (!this.#dupnames) {
        throw new RegexParseError(
          "two named subpatterns have the same name (PCRE2_DUPNAMES not set)",
          this.#position,
        );
      }

      if (group.numbers.includes(number)) return;

      group.numbers.push(number);
    }

    if (numberIndex === undefined) {
      this.#numberIndexes.set(number, this.#namedGroupCount);
    }

    this.#namedGroupCount++;
  }

  // Records where the given reference node ends, and the position to report when
  // it turns out that its group doesn't exist, and returns the node. Forward
  // references are allowed, so that's known only after the whole pattern has
  // been parsed.
  // Like PCRE2, a numbered backreference below 10 is reported at the first
  // backreference to that number. Calls and conditions keep their own position.
  #recordReference(node, position) {
    if (
      node.type === "backreference" &&
      node.name === null &&
      node.number < 10
    ) {
      const positions = this.#smallBackreferencePositions;

      if (!positions.has(node.number)) positions.set(node.number, position);

      position = positions.get(node.number);
    }

    this.#references.set(node, {errorPosition: position, end: this.#position});

    // Conditions have a kind, not a type, and #parseConditional() handles them
    if (node.type !== undefined) this.#branchOffset = position;

    return node;
  }

  // Raises the checks PCRE2 runs only after the whole pattern has been
  // parsed: lookbehind length checks first, then the too complicated,
  // \K-in-lookaround, missing-reference and too big recursion number errors in
  // source order, then too many branches in a conditional group.
  #reportDeferredErrors(ast) {
    if (this.#lookbehindPositions.size > 0) {
      ERTS.regex.runSteps(this.#checkLookbehinds(ast));
    }

    // PCRE2 puts the whole pattern in a group, which takes 3 bytes
    if (this.#isDeeplyNested) {
      ERTS.regex.runSteps(this.#checkWorkspace(ast, 3));
    }

    this.#raiseReferenceErrors();

    if (this.#branchCountError !== null) throw this.#branchCountError;
  }

  // Consumes the closing parenthesis of a condition, raising when absent.
  #requireConditionClose() {
    if (this.#peek() !== ")") {
      throw new RegexParseError(
        "missing closing parenthesis for condition",
        this.#position,
      );
    }

    this.#position++;
  }

  #requireGroupClose() {
    if (this.#peek() !== ")") {
      throw new RegexParseError("missing closing parenthesis", this.#position);
    }

    this.#position++;
  }

  // Consumes the terminator of a delimited group number, raising when absent.
  #requireNumberTerminator(terminator) {
    if (this.#peek() !== terminator) {
      throw new RegexParseError(
        "syntax error in subpattern number (missing terminator?)",
        this.#position,
      );
    }

    this.#position++;
  }

  // Raises when the given number of bytes doesn't fit in PCRE2's workspace.
  #requireWorkspace(size) {
    if (size > MAX_WORKSPACE_SIZE) {
      throw new RegexParseError("regular expression is too complicated", 0);
    }
  }

  // Returns the group that a backreference or a subroutine call in a lookbehind
  // refers to. PCRE2 treats these as unlimited: a backreference when the pattern
  // uses (?| or the name is duplicated, a reference to a group it stands in, and
  // a cyclic one. A duplicated number or name stands for the first group that
  // has it.
  #resolveMeasuredGroup(node, position) {
    const {errorPosition, end} = this.#references.get(node);
    const isBackreference = node.type === "backreference";
    let number = node.number;

    if (number === null) {
      const namedGroup = this.#namedGroups.get(node.name);

      // A missing name wins over the unlimited length
      if (namedGroup === undefined) this.#raiseMissingGroup(errorPosition);

      if (isBackreference && namedGroup.numbers.length > 1) {
        this.#raiseUnlimitedLookbehind(position);
      }

      number = namedGroup.numbers[0];
    }

    if (number === 0 || (isBackreference && this.#hasBranchReset)) {
      this.#raiseUnlimitedLookbehind(position);
    }

    const group = this.#groups.get(number);

    if (group === undefined) this.#raiseMissingGroup(errorPosition);

    if (
      (end > group.start && end <= group.end) ||
      this.#activeGroups.has(group)
    ) {
      this.#raiseUnlimitedLookbehind(position);
    }

    return group;
  }

  // Turns each R or R<digits> condition into a test of the group with that name, when
  // the pattern has one. The group can come later, so that's known only after the
  // whole pattern has been parsed.
  #resolveRecursionWords() {
    for (const [condition, word] of this.#recursionWords) {
      if (this.#namedGroups.has(word)) {
        condition.kind = "group";
        condition.number = null;
        condition.name = word;
      }
    }
  }

  // Scans the {name} or {^name} of a Unicode property escape, with the position at
  // the {. The spelling comes without the characters that PCRE2 skips, also before
  // the ^. The error positions follow PCRE2 10.47 and later: 10.46 (OTP 28.1) gives the
  // position right after the first byte of a non-ASCII character, not after its last.
  #scanBracedPropertyName() {
    this.#position++;

    let isCaretNegated = false;
    let spelling = "";

    while (!this.#atEnd()) {
      const codePoint = this.#takeCodePoint();
      const char = String.fromCodePoint(codePoint);

      if (/[ \t\n\v\f\r_-]/.test(char)) continue;

      if (char === "}") return {isCaretNegated, spelling};

      // PCRE2 takes only the ASCII characters from & to z in a name, and finds out
      // later that the ones that aren't letters or digits are in no name
      if (codePoint < 0x26 || codePoint > 0x7a) break;

      if (char === "^" && spelling === "" && !isCaretNegated) {
        isCaretNegated = true;
        continue;
      }

      if (spelling.length === MAX_PROPERTY_NAME_LENGTH) break;

      spelling += char;
    }

    throw new RegexParseError("malformed \\P or \\p sequence", this.#position);
  }

  #scanOptionLetters() {
    const start = this.#position;

    while (true) {
      const char = this.#peek();

      // ASCII option letters: a alone or the aD, aP, aS, aT, aW pairs
      if (char === "a") {
        this.#position++;
        if ("DPSTW".includes(this.#peek())) this.#position++;
        continue;
      }

      if (char !== undefined && "iJmnsUx".includes(char)) {
        this.#position++;
        continue;
      }

      break;
    }

    return this.#source.slice(start, this.#position);
  }

  // Scans the single letter of a \pX Unicode property escape.
  #scanPropertyLetter() {
    if (!this.#atEnd()) {
      const char = String.fromCodePoint(this.#takeCodePoint());

      if (/^[A-Za-z]$/.test(char)) return char;
    }

    throw new RegexParseError("malformed \\P or \\p sequence", this.#position);
  }

  // Skips a (?#...) comment, with the position at the (.
  #skipComment() {
    this.#position += 3;

    while (!this.#atEnd() && this.#peek() !== ")") this.#position++;

    if (this.#atEnd()) {
      throw new RegexParseError("missing ) after (?# comment", this.#position);
    }

    this.#position++;
  }

  // Skips whitespace and # comments in extended mode, outside character
  // classes. A comment ends after the pattern's newline.
  #skipExtendedWhitespace() {
    while (!this.#atEnd()) {
      const char = this.#peek();

      if (EXTENDED_WHITESPACE.has(char)) {
        this.#position++;
        continue;
      }

      if (char === "#") {
        this.#skipLineComment();
        continue;
      }

      break;
    }
  }

  // Skips everything PCRE2 ignores between items: \E without a preceding \Q,
  // empty \Q\E quotes, (?#...) comments, and whitespace and # comments in
  // extended mode.
  #skipIgnored() {
    while (true) {
      if (this.#extended) this.#skipExtendedWhitespace();

      if (this.#source.startsWith("\\E", this.#position)) {
        this.#position += 2;
      } else if (this.#source.startsWith("\\Q\\E", this.#position)) {
        this.#position += 4;
      } else if (this.#source.startsWith("(?#", this.#position)) {
        this.#skipComment();
      } else {
        break;
      }
    }
  }

  // Skips a # comment with the newline that ends it, with the position at
  // the #. Without a newline the comment runs to the end of the pattern.
  #skipLineComment() {
    while (!this.#atEnd()) {
      const newlineLength = ERTS.regex.newlineLengthAt(
        this.#newlineType,
        this.#source,
        this.#position,
      );

      if (newlineLength > 0) {
        this.#position += newlineLength;
        return;
      }

      this.#position++;
    }
  }

  #skipSpacesAndTabs() {
    while (this.#peek() === " " || this.#peek() === "\t") this.#position++;
  }

  // Tells whether a condition that starts at the position is a VERSION one. Like in
  // PCRE2, any other char than a closing parenthesis can follow the word, but the
  // pattern must have at least 10 code units left, which are bytes in UTF mode.
  // Otherwise the word is a name.
  #startsVersionCondition() {
    if (
      !/^VERSION[^)]/.test(
        this.#source.slice(this.#position, this.#position + 8),
      )
    ) {
      return false;
    }

    const rest = this.#source.slice(this.#position, this.#position + 10);

    return this.#codeUnitCount(rest) >= 10;
  }

  // Reads the code point at the position and advances past it.
  #takeCodePoint() {
    const codePoint = this.#source.codePointAt(this.#position);
    this.#position += codePoint > 0xffff ? 2 : 1;

    return codePoint;
  }

  // Scans a {n}, {n,}, {n,m} or {,m} bounds spec. Spaces and tabs around the
  // numbers are allowed, matching PCRE2 behavior.
  // Returns null (without consuming) when the braces don't form a valid spec,
  // in which case { is a literal, matching PCRE2 behavior.
  // Errors are reported at the given position, or by default where the scan
  // found them.
  #tryParseBraceBounds(errorPosition = null) {
    const source = this.#source;
    const start = this.#position;

    this.#position++;
    this.#skipSpacesAndTabs();

    const minStart = this.#position;
    while (this.#isDigit(this.#peek())) this.#position++;
    const minDigitCount = this.#position - minStart;

    this.#skipSpacesAndTabs();

    let hasComma = false;
    if (this.#peek() === ",") {
      hasComma = true;
      this.#position++;
      this.#skipSpacesAndTabs();
    }

    const maxStart = this.#position;
    while (hasComma && this.#isDigit(this.#peek())) this.#position++;
    const maxDigitCount = this.#position - maxStart;

    this.#skipSpacesAndTabs();

    if (this.#peek() !== "}" || (minDigitCount === 0 && maxDigitCount === 0)) {
      this.#position = start;
      return null;
    }

    const min =
      minDigitCount > 0
        ? Number(source.slice(minStart, minStart + minDigitCount))
        : 0;

    if (min > MAX_QUANTIFIER_BOUND) {
      throw new RegexParseError(
        "number too big in {} quantifier",
        errorPosition ?? minStart + minDigitCount,
      );
    }

    let max;

    if (!hasComma) {
      max = min;
    } else if (maxDigitCount === 0) {
      max = null;
    } else {
      max = Number(source.slice(maxStart, this.#position));

      if (max > MAX_QUANTIFIER_BOUND) {
        throw new RegexParseError(
          "number too big in {} quantifier",
          errorPosition ?? this.#position,
        );
      }

      if (min > max) {
        throw new RegexParseError(
          "numbers out of order in {} quantifier",
          errorPosition ?? this.#position,
        );
      }
    }

    this.#position++;

    return {min: min, max: max};
  }

  // Parses an escape that produces a single code point, with the position
  // at the escape char. Returns null (without consuming) for escapes with
  // other meanings.
  #tryParseCharEscapeCodePoint(inClass) {
    const char = this.#peek();
    const simpleCodePoint = CHAR_ESCAPE_CODE_POINTS[char];

    if (simpleCodePoint !== undefined) {
      this.#position++;
      return simpleCodePoint;
    }

    if (char === "x") {
      this.#position++;
      return this.#parseHexEscape();
    }

    if (char === "o") {
      this.#position++;
      return this.#parseOctalBraceEscape();
    }

    if (char === "c") {
      this.#position++;
      return this.#parseControlEscape();
    }

    if (inClass) {
      // \b is a backspace inside a class
      if (char === "b") {
        this.#position++;
        return 8;
      }

      // \8 and \9 are literal digits inside a class
      if (char === "8" || char === "9") {
        this.#position++;
        return char.codePointAt(0);
      }

      // \g and \k are literal letters inside a class
      if (char === "g" || char === "k") {
        this.#position++;
        return char.codePointAt(0);
      }

      if (this.#isOctalDigit(char)) return this.#parseOctalEscape();
    } else if (char === "0") {
      return this.#parseOctalEscape();
    }

    if (!this.#isAlphanumeric(char)) return this.#takeCodePoint();

    return null;
  }

  // Parses a shorthand or property escape of a character class. Returns null (without
  // consuming) when there's none at the position.
  #tryParseClassSetEscape() {
    if (this.#peek() !== "\\") return null;

    const letter = this.#source[this.#position + 1];

    if (SHORTHAND_CLASS_LETTERS.has(letter)) {
      this.#position += 2;
      return this.#buildShorthand(letter);
    }

    if (letter === "p" || letter === "P") {
      this.#position++;
      return this.#parseUnicodeProperty(letter);
    }

    return null;
  }

  // Parses a group number with an optional + or - sign, which makes it relative
  // to the groups opened so far, with the position at the sign or first digit.
  // Returns null (without consuming) when there's no number. Errors are
  // reported at the given position, or by default after the digits.
  #tryParseGroupNumber(errorPosition = null) {
    const start = this.#position;
    const char = this.#peek();
    const sign = char === "+" || char === "-" ? char : null;

    if (sign !== null) this.#position++;

    const digitsStart = this.#position;

    while (this.#isDigit(this.#peek())) this.#position++;

    if (this.#position === digitsStart) {
      this.#position = start;
      return null;
    }

    const value = Number(this.#source.slice(digitsStart, this.#position));
    const base = sign === "+" ? this.#groupCount : 0;

    errorPosition ??= this.#position;

    if (base + value > MAX_GROUP_NUMBER) {
      throw new RegexParseError("subpattern number is too big", errorPosition);
    }

    if (sign !== null && value === 0) {
      throw new RegexParseError(
        "a relative value of zero is not allowed",
        errorPosition,
      );
    }

    if (sign !== "-") return base + value;

    if (value > this.#groupCount) this.#raiseMissingGroup(errorPosition);

    return this.#groupCount + 1 - value;
  }

  // Parses the \N{U+hhh...} form of \N and returns its code point, with the
  // position just past the N. Returns null (without consuming) for the other
  // forms.
  #tryParseNamedCodePoint() {
    if (this.#peek() !== "{") return null;

    const start = this.#position;

    this.#position++;
    this.#skipSpacesAndTabs();

    if (!this.#source.startsWith("U+", this.#position)) {
      this.#position = start;
      return null;
    }

    this.#position += 2;

    if (this.#unicode) return this.#parseBracedHexDigits();

    // PCRE2 reports the error past the whole escape, whatever the digits are
    while (this.#isHexDigit(this.#peek())) this.#position++;
    this.#skipSpacesAndTabs();
    if (this.#peek() === "}") this.#position++;

    throw new RegexParseError(
      "\\N{U+dddd} is supported only in Unicode (UTF) mode",
      this.#position,
    );
  }

  // Parses the *, +, ? or {} of a quantifier, without its mode.
  // Returns null (without consuming) when there is none.
  #tryParseQuantifierBounds() {
    switch (this.#peek()) {
      case "*":
        this.#position++;
        return {min: 0, max: null};

      case "+":
        this.#position++;
        return {min: 1, max: null};

      case "?":
        this.#position++;
        return {min: 0, max: 1};

      case "{":
        return this.#tryParseBraceBounds();

      default:
        return null;
    }
  }

  // Parses [[:<:]] (word start) or [[:>:]] (word end) and returns the items it
  // stands for, or null when there's none at the position. Like in PCRE2, they
  // are a \b and a lookaround for one word char, and a quantifier after them
  // applies to the lookaround only. The word char is a property with ucp,
  // because the options that limit \w to ASCII don't limit it.
  #tryParseWordEdgeClass() {
    const isStart = this.#source.startsWith("[[:<:]]", this.#position);

    if (!isStart && !this.#source.startsWith("[[:>:]]", this.#position)) {
      return null;
    }

    this.#position += 7;

    const lookaround = {
      type: "lookaround",
      direction: isStart ? "ahead" : "behind",
      negated: false,
      atomic: true,
      content: this.#ucp
        ? {type: "unicodeProperty", name: "Xwd", negated: false}
        : this.#buildShorthand("w"),
      lengths: null,
    };

    // PCRE2 reports a problem with this lookbehind at the start of the pattern
    if (!isStart) this.#lookbehindPositions.set(lookaround, 0);

    return [{type: "anchor", kind: "wordBoundary"}, lookaround];
  }
}
