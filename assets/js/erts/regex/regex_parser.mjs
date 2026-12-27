/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {ERTS} from "./regex_deps.mjs";
import RegexParseError from "./regex_parse_error.mjs";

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

// Simple single-character escapes valid in all contexts.
const CHAR_ESCAPE_CODE_POINTS = {
  a: 7,
  e: 27,
  f: 12,
  n: 10,
  r: 13,
  t: 9,
};

// Anchor and simple assertion escapes outside character classes.
const ESCAPE_ANCHOR_KINDS = {
  A: "subjectStart",
  B: "nonWordBoundary",
  G: "matchStart",
  Z: "subjectEndBeforeFinalNewline",
  b: "wordBoundary",
  z: "subjectEnd",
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

// Unicode general category names and PCRE2 special property names,
// used to validate one- and two-letter property names.
const GENERAL_CATEGORIES = new Set([
  "Any",
  "C",
  "Cc",
  "Cf",
  "Cn",
  "Co",
  "Cs",
  "L",
  "LC",
  "Ll",
  "Lm",
  "Lo",
  "Lt",
  "Lu",
  "M",
  "Mc",
  "Me",
  "Mn",
  "N",
  "Nd",
  "Nl",
  "No",
  "P",
  "Pc",
  "Pd",
  "Pe",
  "Pf",
  "Pi",
  "Po",
  "S",
  "Sc",
  "Sk",
  "Sm",
  "So",
  "Xan",
  "Xps",
  "Xsp",
  "Xuc",
  "Xwd",
  "Z",
  "Zl",
  "Zp",
  "Zs",
]);

// Escape letters valid only outside character classes that PCRE2 rejects in
// a class with a shared message. \N has its own one.
const INVALID_CLASS_ESCAPES = new Set([..."ABCGKRXZz"]);

// The maximum repetition count allowed in a {} quantifier by PCRE2.
const MAX_QUANTIFIER_BOUND = 65535;

// The maximum major or minor number allowed in a VERSION condition by PCRE2.
const MAX_VERSION_NUMBER = 1000;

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

// Scans the (*VERB) option settings at the start of a pattern without a
// full parse, yielding {name, value, endPosition} for each valid one and
// stopping at the first construct that isn't a valid start option.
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

      const digitsStart = scanPosition;

      while (source[scanPosition] >= "0" && source[scanPosition] <= "9") {
        scanPosition++;
      }

      if (scanPosition === digitsStart) return;

      value = Number(source.slice(digitsStart, scanPosition));
    }

    if (source[scanPosition] !== ")") return;

    // The LIMIT_ verbs require a value, the other verbs don't take one
    if (word.startsWith("LIMIT_") !== (value !== null)) return;

    position = scanPosition + 1;

    yield {name: word, value: value, endPosition: position};
  }
}

export default class RegexParser {
  #allGroupNames = null;
  #deferredReferenceErrors = [];
  #dupnames;
  #extended;
  #extendedMore = false;
  #groupContents = new Map();
  #groupCount = 0;
  #groupNames = new Set();
  #hasBranchReset = false;
  #kViolationPosition = null;
  #lookbehinds = [];
  #namedGroupContents = new Map();
  #neverUtf;
  #newlineType;
  #noAutoCapture;
  #position = 0;
  #source;
  #totalGroups = null;
  #ucp;
  #unicode;

  // Parsing is done in two passes, because PCRE2 allows forward references:
  // whether \12 is a backreference or an octal escape depends on the total
  // number of capture groups in the whole pattern. The first (lenient) pass
  // only collects the group count and names, the second pass builds the AST.
  static parse(source, opts = {}) {
    const prescanner = new RegexParser(source, opts);
    prescanner.#parsePattern();

    const parser = new RegexParser(source, opts);
    parser.#allGroupNames = prescanner.#groupNames;
    parser.#totalGroups = prescanner.#groupCount;

    const ast = parser.#parsePattern();
    parser.#reportDeferredErrors();

    return ast;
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

  #atEnd() {
    return this.#position >= this.#source.length;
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

  #buildShorthand(letter) {
    const isNegated = letter >= "A" && letter <= "Z";

    return {
      type: "shorthand",
      letter: letter.toLowerCase(),
      negated: isNegated,
    };
  }

  // Returns the {min, max} number of characters a node can match,
  // with a null max when the length is unbounded.
  #calculateBranchLengthRange(node, activeGroups) {
    switch (node.type) {
      case "alternation": {
        let min = null;
        let max = 0;

        for (const branch of node.branches) {
          const range = this.#calculateBranchLengthRange(branch, activeGroups);

          if (min === null || range.min < min) min = range.min;

          if (max !== null) {
            max = range.max === null ? null : Math.max(max, range.max);
          }
        }

        return {min: min, max: max};
      }

      case "anchor":
      case "lookaround":
      case "matchStartReset":
      case "optionSetting":
      case "verb":
        return {min: 0, max: 0};

      case "atomicGroup":
      case "branchResetGroup":
      case "group":
      case "nonCapturingGroup":
      case "optionGroup":
      case "scriptRun":
        return this.#calculateBranchLengthRange(node.content, activeGroups);

      case "backreference":
      case "subroutine":
        return this.#calculateReferencedGroupRange(node, activeGroups);

      case "concatenation": {
        let min = 0;
        let max = 0;

        for (const item of node.items) {
          const range = this.#calculateBranchLengthRange(item, activeGroups);

          min += range.min;

          if (max !== null) {
            max = range.max === null ? null : max + range.max;
          }
        }

        return {min: min, max: max};
      }

      case "conditional": {
        // A DEFINE group is never executed
        if (node.condition.kind === "define") return {min: 0, max: 0};

        const yes = this.#calculateBranchLengthRange(node.yes, activeGroups);

        if (node.no === null) return yes;

        const no = this.#calculateBranchLengthRange(node.no, activeGroups);

        return {
          min: Math.min(yes.min, no.min),
          max:
            yes.max === null || no.max === null
              ? null
              : Math.max(yes.max, no.max),
        };
      }

      case "graphemeCluster":
        return {min: 1, max: null};

      case "newlineSequence":
        return {min: 1, max: 2};

      case "quantifier": {
        const item = this.#calculateBranchLengthRange(node.item, activeGroups);
        const min = item.min * node.min;

        if (item.max === 0 || node.max === 0) return {min: min, max: 0};
        if (item.max === null || node.max === null)
          return {min: min, max: null};

        return {min: min, max: item.max * node.max};
      }

      default:
        return {min: 1, max: 1};
    }
  }

  // Resolves the length range of the group a backreference or subroutine
  // call refers to. PCRE2 treats backreferences as unbounded when the
  // pattern uses (?| or the referenced name is duplicated, resolves calls
  // through a duplicated number or name to its first group, and treats
  // whole-pattern and cyclic calls as unbounded.
  #calculateReferencedGroupRange(node, activeGroups) {
    const unbounded = {min: 0, max: null};

    if (node.type === "backreference") {
      if (this.#hasBranchReset) return unbounded;
    } else if (node.number === 0) {
      return unbounded;
    }

    let content;

    if (node.number !== null) {
      content = this.#groupContents.get(node.number);
    } else {
      const contents = this.#namedGroupContents.get(node.name);

      if (node.type === "backreference" && contents?.length > 1) {
        return unbounded;
      }

      content = contents?.[0];
    }

    if (content === undefined) {
      const reference = this.#deferredReferenceErrors.find(
        (error) => error.number === node.number && error.name === node.name,
      );

      throw new RegexParseError(
        "reference to non-existent subpattern",
        reference.position,
      );
    }

    if (activeGroups.has(content)) return unbounded;

    activeGroups.add(content);

    const range = this.#calculateBranchLengthRange(content, activeGroups);

    activeGroups.delete(content);

    return range;
  }

  // Validates a code point produced by a \x{}, \o{} or \N{U+} escape,
  // raising at the current position (just past the digits).
  #checkCodePointValue(value) {
    const maxCodePoint = this.#unicode ? 0x10ffff : 0xff;

    if (value > maxCodePoint) {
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
  }

  // Enforces PCRE2 lookbehind length limits, raising at the position of the
  // lookbehind's opening parenthesis. A lookbehind with a variable-length
  // branch caps every branch at 255 chars, an all-fixed one at 65535.
  #checkLookbehindLength(content, position) {
    const branches =
      content.type === "alternation" ? content.branches : [content];

    const ranges = branches.map((branch) =>
      this.#calculateBranchLengthRange(branch, new Set()),
    );

    if (ranges.some((range) => range.max === null)) {
      throw new RegexParseError(
        "length of lookbehind assertion is not limited",
        position,
      );
    }

    if (ranges.some((range) => range.min !== range.max)) {
      if (ranges.some((range) => range.max > 255)) {
        throw new RegexParseError(
          "branch too long in variable-length lookbehind assertion",
          position,
        );
      }
    } else if (ranges.some((range) => range.max > 65535)) {
      throw new RegexParseError("lookbehind assertion is too long", position);
    }
  }

  #containsMatchStartReset(node) {
    switch (node.type) {
      case "alternation":
        return node.branches.some((branch) =>
          this.#containsMatchStartReset(branch),
        );

      case "atomicGroup":
      case "branchResetGroup":
      case "group":
      case "nonCapturingGroup":
      case "optionGroup":
      case "scriptRun":
        return this.#containsMatchStartReset(node.content);

      case "concatenation":
        return node.items.some((item) => this.#containsMatchStartReset(item));

      case "conditional":
        return (
          this.#containsMatchStartReset(node.yes) ||
          (node.no !== null && this.#containsMatchStartReset(node.no))
        );

      case "matchStartReset":
        return true;

      case "quantifier":
        return this.#containsMatchStartReset(node.item);

      default:
        return false;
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

  #isAlphanumeric(char) {
    return (
      (char >= "a" && char <= "z") ||
      (char >= "A" && char <= "Z") ||
      this.#isDigit(char)
    );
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

  // In UTF mode PCRE2 extends subpattern name syntax beyond ASCII word chars
  // to all Unicode letters and decimal digits.
  #isNameCharCodePoint(codePoint) {
    const char = String.fromCodePoint(codePoint);

    if (this.#isWordChar(char)) return true;

    return this.#unicode && /[\p{L}\p{Nd}]/u.test(char);
  }

  #isNameDigitCodePoint(codePoint) {
    const char = String.fromCodePoint(codePoint);

    if (this.#isDigit(char)) return true;

    return this.#unicode && /\p{Nd}/u.test(char);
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

  // Parses the content of a (*name:...) alpha assertion, with the position
  // at the colon.
  #parseAlphaAssertion(word, wordStart) {
    this.#position++;

    const assertion = ALPHA_ASSERTIONS[word];

    if (assertion.type === "lookaround") {
      return this.#parseLookaround(
        assertion.direction,
        assertion.negated,
        assertion.atomic,
        wordStart,
      );
    }

    return {...assertion, content: this.#parseDelimitedContent()};
  }

  #parseAlternation() {
    const branches = [this.#parseConcatenation()];

    while (this.#peek() === "|") {
      this.#position++;
      branches.push(this.#parseConcatenation());
    }

    return branches.length === 1
      ? branches[0]
      : {type: "alternation", branches: branches};
  }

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

    if (char === "(") return this.#parseGroup();

    return {type: "literal", codePoint: this.#takeCodePoint()};
  }

  // Parses the digit run of a braced escape and returns its value, with
  // the position left at the closing brace. A missing closing brace is
  // reported after the offending character, or at the pattern end when the
  // digits run to it.
  #parseBracedDigits(isDigit, radix, unterminatedMessage) {
    const digitsStart = this.#position;

    while (isDigit(this.#peek())) this.#position++;

    if (this.#peek() !== "}") {
      throw new RegexParseError(
        unterminatedMessage,
        Math.min(this.#position + 1, this.#source.length),
      );
    }

    if (this.#position === digitsStart) {
      throw new RegexParseError(
        "digits missing after \\x or in \\x{} or \\o{} or \\N{U+}",
        this.#position,
      );
    }

    return parseInt(this.#source.slice(digitsStart, this.#position), radix);
  }

  // Parses a (?|...) branch reset group, with the position at the |.
  // Each top-level branch restarts group numbering from the same base, and
  // duplicate names are allowed across branches, matching PCRE2 behavior.
  #parseBranchReset() {
    this.#position++;

    this.#hasBranchReset = true;

    const baseGroupCount = this.#groupCount;
    const outerNames = this.#groupNames;
    const collectedNames = new Set(outerNames);
    const branches = [];
    let maxGroupCount = baseGroupCount;

    while (true) {
      this.#groupCount = baseGroupCount;
      this.#groupNames = new Set(outerNames);

      branches.push(this.#parseConcatenation());

      if (this.#groupCount > maxGroupCount) maxGroupCount = this.#groupCount;

      for (const name of this.#groupNames) collectedNames.add(name);

      if (this.#peek() !== "|") break;

      this.#position++;
    }

    this.#groupCount = maxGroupCount;
    this.#groupNames = collectedNames;
    this.#requireGroupClose();

    const content =
      branches.length === 1
        ? branches[0]
        : {type: "alternation", branches: branches};

    return {type: "branchResetGroup", content: content};
  }

  #parseCapturingGroup(name) {
    // Groups are numbered by opening parenthesis order
    const number = ++this.#groupCount;
    const content = this.#parseDelimitedContent();

    // Lookbehind length checks resolve references through a duplicated
    // number to the first group that received it
    if (!this.#groupContents.has(number)) {
      this.#groupContents.set(number, content);
    }

    if (name !== null) {
      const contents = this.#namedGroupContents.get(name);

      if (contents === undefined) {
        this.#namedGroupContents.set(name, [content]);
      } else {
        contents.push(content);
      }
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

      if (char === "\\" && SHORTHAND_CLASS_LETTERS.has(nextChar)) {
        this.#position += 2;
        addSet(this.#buildShorthand(nextChar));
        continue;
      }

      if (char === "\\" && (nextChar === "p" || nextChar === "P")) {
        this.#position++;
        addSet(this.#parseUnicodeProperty(nextChar));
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
      this.#raiseIfNamedChar();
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

  #parseConcatenation() {
    const items = [];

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
        items.push(this.#parseAtom());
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

      items[items.length - 1] = {
        type: "quantifier",
        min: bounds.min,
        max: bounds.max,
        mode: this.#parseQuantifierMode(),
        // PCRE2 wraps a quantified (*ACCEPT) in a non-capturing group
        item:
          lastItem.type === "verb"
            ? {type: "nonCapturingGroup", content: lastItem}
            : lastItem,
      };
    }

    return items.length === 1
      ? items[0]
      : {type: "concatenation", items: items};
  }

  // Parses the condition of a conditional group, with the position just past
  // the condition's opening parenthesis.
  #parseCondition(conditionOpenPosition) {
    if (this.#atEnd()) {
      throw new RegexParseError("missing closing parenthesis", this.#position);
    }

    const char = this.#peek();

    // Assertion condition: the condition parentheses are the assertion's own
    if (char === "?") {
      const assertion = this.#parseInOptionScope(() =>
        this.#parseGroupExtension(),
      );

      if (assertion.type !== "lookaround") {
        throw new RegexParseError(
          "assertion expected after (?( or (?(?C)",
          conditionOpenPosition,
        );
      }

      return {kind: "assertion", assertion: assertion};
    }

    // Numeric condition, absolute or relative
    if (
      this.#isDigit(char) ||
      ((char === "+" || char === "-") &&
        this.#isDigit(this.#source[this.#position + 1]))
    ) {
      const isRelative = !this.#isDigit(char);
      const signPosition = this.#position;
      const number = this.#parseSubroutineNumber();

      this.#requireConditionClose();

      if (isRelative && number <= 0) {
        throw new RegexParseError(
          "reference to non-existent subpattern",
          signPosition,
        );
      }

      this.#validateNumericReference(
        number,
        isRelative ? signPosition : conditionOpenPosition,
      );

      return {kind: "group", number: number, name: null};
    }

    // Delimited name condition
    if (char === "<" || char === "'") {
      const terminator = char === "<" ? ">" : "'";

      this.#position++;

      const {name, nameStart} = this.#parseSubpatternName(terminator);

      this.#requireConditionClose();
      this.#validateNamedReference(name, nameStart);

      return {kind: "group", number: null, name: name};
    }

    // Bare word: DEFINE, an R recursion form, or a plain group name
    const wordStart = this.#position;

    while (this.#isWordChar(this.#peek())) this.#position++;

    const word = this.#source.slice(wordStart, this.#position);

    if (word === "DEFINE" && this.#peek() === ")") {
      this.#position++;
      return {kind: "define"};
    }

    if (word === "R" && this.#peek() === ")") {
      this.#position++;
      return {kind: "recursion", number: null, name: null};
    }

    if (word === "R" && this.#peek() === "&") {
      this.#position++;

      const name = this.#parseValidatedName(")");

      return {kind: "recursion", number: null, name: name};
    }

    if (/^R\d+$/.test(word) && this.#peek() === ")") {
      const number = Number(word.slice(1));

      this.#position++;
      this.#validateNumericReference(number, wordStart);

      return {kind: "recursion", number: number, name: null};
    }

    if (word === "VERSION" && (this.#peek() === ">" || this.#peek() === "=")) {
      return this.#parseVersionCondition();
    }

    if (word.length === 0) {
      throw new RegexParseError(
        "assertion expected after (?( or (?(?C)",
        conditionOpenPosition,
      );
    }

    if (this.#peek() !== ")") {
      throw new RegexParseError(
        "syntax error in subpattern name (missing terminator?)",
        this.#position,
      );
    }

    this.#position++;
    this.#validateNamedReference(word, wordStart);

    return {kind: "group", number: null, name: word};
  }

  // Parses a conditional group (?(condition)yes|no), with the position
  // at the condition's opening parenthesis.
  #parseConditional() {
    const conditionalStart = this.#position - 2;
    const conditionOpenPosition = this.#position;

    this.#position++;

    const condition = this.#parseCondition(conditionOpenPosition);
    const content = this.#parseDelimitedContent();

    const branches =
      content.type === "alternation" ? content.branches : [content];

    if (condition.kind === "define") {
      if (branches.length > 1) {
        throw new RegexParseError(
          "DEFINE subpattern contains more than one branch",
          conditionOpenPosition + 1,
        );
      }
    } else if (branches.length > 2) {
      throw new RegexParseError(
        "conditional subpattern contains more than two branches",
        conditionalStart,
      );
    }

    return {
      type: "conditional",
      condition: condition,
      yes: branches[0],
      no: branches.length > 1 ? branches[1] : null,
    };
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
  #parseDelimitedContent() {
    const content = this.#parseAlternation();

    this.#requireGroupClose();

    return content;
  }

  // Parses a \ddd escape starting with a non-zero digit, with the position at
  // the first digit. Such an escape is a backreference when the group exists,
  // an octal character escape as a fallback, matching PCRE2 behavior.
  #parseDigitEscape() {
    const digitsStart = this.#position;

    while (this.#isDigit(this.#peek())) this.#position++;

    const digits = this.#source.slice(digitsStart, this.#position);
    const number = Number(digits);

    // Lenient prescan pass: the total group count isn't known yet
    if (this.#totalGroups === null) {
      return {type: "backreference", number: number, name: null};
    }

    if (number <= this.#totalGroups) {
      return {type: "backreference", number: number, name: null};
    }

    // A single-digit escape is always a backreference
    if (digits.length === 1) {
      this.#deferredReferenceErrors.push({
        number: number,
        name: null,
        position: this.#position,
      });

      return {type: "backreference", number: number, name: null};
    }

    // Octal fallback: re-read as an octal escape plus literal digits
    if (digits[0] <= "7") {
      this.#position = digitsStart;
      return {type: "literal", codePoint: this.#parseOctalEscape()};
    }

    this.#deferredReferenceErrors.push({
      number: number,
      name: null,
      position: this.#position,
    });

    return {type: "backreference", number: number, name: null};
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
      this.#position++;
      return {type: "singleByte"};
    }

    if (this.#isDigit(char) && char !== "0") return this.#parseDigitEscape();

    if (char === "g") return this.#parseGReference();

    if (char === "k") return this.#parseKReference();

    if (char === "K") {
      this.#position++;
      return {type: "matchStartReset"};
    }

    if (char === "p" || char === "P") return this.#parseUnicodeProperty(char);

    const codePoint = this.#tryParseCharEscapeCodePoint(false);

    if (codePoint !== null) return {type: "literal", codePoint: codePoint};

    this.#raiseEscapeError();
  }

  // Parses a \g reference (\gn, \g{n}, \g{-n}, \g{+n} or \g{name}),
  // with the position at the g.
  #parseGReference() {
    this.#position++;

    const afterG = this.#position;

    if (this.#isDigit(this.#peek())) {
      const digitsStart = this.#position;

      while (this.#isDigit(this.#peek())) this.#position++;

      const number = Number(this.#source.slice(digitsStart, this.#position));
      this.#validateNumericReference(number, this.#position);

      return {type: "backreference", number: number, name: null};
    }

    if (this.#peek() === "{") {
      this.#position++;

      const sign = this.#peek();

      if (sign === "-" || sign === "+") {
        this.#position++;

        const digitsStart = this.#position;

        while (this.#isDigit(this.#peek())) this.#position++;

        if (this.#position === digitsStart) {
          throw new RegexParseError("subpattern name expected", this.#position);
        }

        const offset = Number(this.#source.slice(digitsStart, this.#position));

        // Relative references resolve against the groups opened so far
        const number =
          sign === "-"
            ? this.#groupCount + 1 - offset
            : this.#groupCount + offset;

        if (this.#peek() !== "}") {
          throw new RegexParseError(
            "syntax error in subpattern name (missing terminator?)",
            this.#position,
          );
        }

        this.#position++;

        if (number <= 0) {
          throw new RegexParseError(
            "reference to non-existent subpattern",
            afterG,
          );
        }

        this.#validateNumericReference(number, this.#position);

        return {type: "backreference", number: number, name: null};
      }

      if (this.#isDigit(sign)) {
        const digitsStart = this.#position;

        while (this.#isDigit(this.#peek())) this.#position++;

        const number = Number(this.#source.slice(digitsStart, this.#position));

        if (this.#peek() !== "}") {
          throw new RegexParseError(
            "syntax error in subpattern name (missing terminator?)",
            this.#position,
          );
        }

        this.#position++;
        this.#validateNumericReference(number, this.#position);

        return {type: "backreference", number: number, name: null};
      }

      const name = this.#parseValidatedName("}");

      return {type: "backreference", number: null, name: name};
    }

    if (this.#peek() === "<" || this.#peek() === "'") {
      const terminator = this.#peek() === "<" ? ">" : "'";

      this.#position++;

      const next = this.#peek();

      if (
        this.#isDigit(next) ||
        ((next === "+" || next === "-") &&
          this.#isDigit(this.#source[this.#position + 1]))
      ) {
        const isRelative = !this.#isDigit(next);
        const number = this.#parseSubroutineNumber();

        if (this.#peek() !== terminator) {
          throw new RegexParseError(
            "syntax error in subpattern number (missing terminator?)",
            this.#position,
          );
        }

        this.#position++;

        if (isRelative && number <= 0) {
          throw new RegexParseError(
            "reference to non-existent subpattern",
            this.#position,
          );
        }

        if (number > 0) this.#validateNumericReference(number, this.#position);

        return {type: "subroutine", number: number, name: null};
      }

      const name = this.#parseValidatedName(terminator);

      return {type: "subroutine", number: null, name: name};
    }

    throw new RegexParseError(
      "\\g is not followed by a braced, angle-bracketed, or quoted name/number or by a plain number",
      afterG,
    );
  }

  #parseGroup() {
    this.#position++;

    return this.#parseInOptionScope(() => {
      if (this.#peek() === "*") return this.#parseVerb();

      if (this.#peek() === "?") return this.#parseGroupExtension();

      if (this.#noAutoCapture) {
        const content = this.#parseDelimitedContent();

        return {type: "nonCapturingGroup", content: content};
      }

      return this.#parseCapturingGroup(null);
    });
  }

  // Parses a group form starting with (?, with the position at the ?.
  #parseGroupExtension() {
    this.#position++;

    const char = this.#peek();

    if (char === ":") {
      this.#position++;

      const content = this.#parseDelimitedContent();

      return {type: "nonCapturingGroup", content: content};
    }

    if (char === ">") {
      this.#position++;

      const content = this.#parseDelimitedContent();

      return {type: "atomicGroup", content: content};
    }

    if (char === "=" || char === "!") {
      this.#position++;
      return this.#parseLookaround("ahead", char === "!", true, null);
    }

    // (?* is a non-atomic positive lookahead
    if (char === "*") {
      this.#position++;
      return this.#parseLookaround("ahead", false, false, null);
    }

    if (char === "<") {
      const nextChar = this.#source[this.#position + 1];

      // (?<* is a non-atomic positive lookbehind
      if (nextChar === "=" || nextChar === "!" || nextChar === "*") {
        const lookbehindStart = this.#position - 2;

        this.#position += 2;

        return this.#parseLookaround(
          "behind",
          nextChar === "!",
          nextChar !== "*",
          lookbehindStart,
        );
      }

      this.#position++;
      return this.#parseNamedGroup(">");
    }

    if (char === "'") {
      this.#position++;
      return this.#parseNamedGroup("'");
    }

    if (char === "P") {
      const nextChar = this.#source[this.#position + 1];

      if (nextChar === "<") {
        this.#position += 2;
        return this.#parseNamedGroup(">");
      }

      if (nextChar === "=") {
        this.#position += 2;

        const name = this.#parseValidatedName(")");

        return {type: "backreference", number: null, name: name};
      }

      if (nextChar === ">") {
        this.#position += 2;

        const name = this.#parseValidatedName(")");

        return {type: "subroutine", number: null, name: name};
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

      return {type: "subroutine", number: 0, name: null};
    }

    if (
      this.#isDigit(char) ||
      ((char === "+" || char === "-") &&
        this.#isDigit(this.#source[this.#position + 1]))
    ) {
      const isRelative = !this.#isDigit(char);
      const number = this.#parseSubroutineNumber();

      if (this.#peek() !== ")") {
        throw new RegexParseError(
          "missing closing parenthesis",
          this.#position,
        );
      }

      if (isRelative && number <= 0) {
        throw new RegexParseError(
          "reference to non-existent subpattern",
          this.#position,
        );
      }

      if (number > 0) this.#validateNumericReference(number, this.#position);

      this.#position++;

      return {type: "subroutine", number: number, name: null};
    }

    if (char === "&") {
      this.#position++;

      const name = this.#parseValidatedName(")");

      return {type: "subroutine", number: null, name: name};
    }

    if (char === "(") return this.#parseConditional();

    // (?) is an option setting without letters
    if ("iJmnsUxa^-)".includes(char)) return this.#parseOptionSetting();

    if (char === "|") return this.#parseBranchReset();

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

      const value = this.#parseBracedDigits(
        (char) => this.#isHexDigit(char),
        16,
        "non-hex character in \\x{} (closing brace missing?)",
      );

      this.#checkCodePointValue(value);
      this.#position++;

      return value;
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

  // Runs the given function, which parses a parenthesized item, and restores
  // the parse options its content changed, matching PCRE2 behavior.
  #parseInOptionScope(parseItem) {
    const savedDupnames = this.#dupnames;
    const savedExtended = this.#extended;
    const savedExtendedMore = this.#extendedMore;
    const savedNoAutoCapture = this.#noAutoCapture;

    const node = parseItem();

    // Inline option settings persist to the end of the enclosing group
    if (node.type !== "optionSetting") {
      this.#dupnames = savedDupnames;
      this.#extended = savedExtended;
      this.#extendedMore = savedExtendedMore;
      this.#noAutoCapture = savedNoAutoCapture;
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

    const name = this.#parseValidatedName(terminator);

    return {type: "backreference", number: null, name: name};
  }

  // Parses lookaround content up to the closing parenthesis and builds the
  // node, recording deferred \K and lookbehind length checks, which PCRE2
  // runs only after the whole pattern has been parsed.
  #parseLookaround(direction, negated, atomic, start) {
    const content = this.#parseDelimitedContent();

    if (
      this.#kViolationPosition === null &&
      this.#containsMatchStartReset(content)
    ) {
      this.#kViolationPosition = this.#position;
    }

    if (direction === "behind") {
      this.#lookbehinds.push({content: content, position: start});
    }

    return {
      type: "lookaround",
      direction: direction,
      negated: negated,
      atomic: atomic,
      content: content,
    };
  }

  // Parses a named capturing group, with the position at the name start.
  #parseNamedGroup(terminator) {
    const {name} = this.#parseSubpatternName(terminator);

    if (!this.#dupnames && this.#groupNames.has(name)) {
      throw new RegexParseError(
        "two named subpatterns have the same name (PCRE2_DUPNAMES not set)",
        this.#position,
      );
    }

    this.#groupNames.add(name);

    return this.#parseCapturingGroup(name);
  }

  // Parses \N (not-newline) or the \N{U+hhhh} code point form,
  // with the position at the N.
  #parseNotNewlineEscape() {
    this.#position++;

    if (this.#peek() !== "{") return {type: "notNewline"};

    this.#raiseIfNamedChar();

    this.#position += 3;

    const value = this.#parseBracedDigits(
      (char) => this.#isHexDigit(char),
      16,
      "non-hex character in \\x{} (closing brace missing?)",
    );

    if (this.#unicode) this.#checkCodePointValue(value);

    this.#position++;

    if (!this.#unicode) {
      throw new RegexParseError(
        "\\N{U+dddd} is supported only in Unicode (UTF) mode",
        this.#position,
      );
    }

    return {type: "literal", codePoint: value};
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

    const value = this.#parseBracedDigits(
      (char) => this.#isOctalDigit(char),
      8,
      "non-octal character in \\o{} (closing brace missing?)",
    );

    this.#checkCodePointValue(value);
    this.#position++;

    return value;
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
  #parseOptionSetting() {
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

      const content = this.#parseDelimitedContent();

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

  #parsePattern() {
    const startOptions = this.#parseStartOptions();
    const node = this.#parseAlternation();

    // Only an unmatched ) can stop the top-level alternation before the end
    if (!this.#atEnd()) {
      this.#position++;
      throw new RegexParseError(
        "unmatched closing parenthesis",
        this.#position,
      );
    }

    if (startOptions.length === 0) return node;

    const items = node.type === "concatenation" ? node.items : [node];

    return {type: "concatenation", items: [...startOptions, ...items]};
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
  // regular verb parsing, which raises the error PCRE2 produces.
  // PCRE2 reads all the settings before it rejects UTF mode, so that error
  // points past the last one, whether a verb or an option enabled the mode.
  #parseStartOptions() {
    const options = [];

    for (const {name, value, endPosition} of scanStartOptions(this.#source)) {
      this.#position = endPosition;

      if (name === "UTF" || name === "UTF8") this.#unicode = true;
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

  // Parses a subpattern name followed by the given terminator,
  // with the position at the name start.
  #parseSubpatternName(terminator) {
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

    // PCRE2 counts the limit in code units of its own encoding, which is
    // UTF-8 bytes on the BEAM. Non-unicode names are ASCII-only, so their
    // UTF-8 byte count equals their char count.
    if (ERTS.utf8Encoder.encode(name).length > 128) {
      throw new RegexParseError(
        "subpattern name is too long (maximum 128 code units)",
        this.#position,
      );
    }

    if (this.#peek() !== terminator) {
      throw new RegexParseError(
        "syntax error in subpattern name (missing terminator?)",
        this.#position,
      );
    }

    this.#position++;

    return {name: name, nameStart: nameStart};
  }

  // Scans an optional +/- sign and digits, resolving relative numbers
  // against the groups opened so far, with the position at the sign or
  // first digit.
  #parseSubroutineNumber() {
    const char = this.#peek();
    const sign = char === "+" || char === "-" ? char : null;

    if (sign !== null) this.#position++;

    const digitsStart = this.#position;

    while (this.#isDigit(this.#peek())) this.#position++;

    const value = Number(this.#source.slice(digitsStart, this.#position));

    if (sign === "-") return this.#groupCount + 1 - value;
    if (sign === "+") return this.#groupCount + value;

    return value;
  }

  // Parses a \p{name}, \P{name}, \p{^name} or single-letter \pX Unicode
  // property escape, with the position at the p or P.
  #parseUnicodeProperty(letter) {
    this.#position++;

    let negated = letter === "P";

    if (this.#peek() !== "{") {
      if (this.#atEnd()) {
        throw new RegexParseError(
          "malformed \\P or \\p sequence",
          this.#position,
        );
      }

      const name = String.fromCodePoint(this.#takeCodePoint());

      if (!/^[A-Za-z]$/.test(name)) {
        throw new RegexParseError(
          "malformed \\P or \\p sequence",
          this.#position,
        );
      }

      if (!GENERAL_CATEGORIES.has(name)) {
        throw new RegexParseError(
          "unknown property after \\P or \\p",
          this.#position,
        );
      }

      return {type: "unicodeProperty", name: name, negated: negated};
    }

    this.#position++;

    if (this.#peek() === "^") {
      negated = !negated;
      this.#position++;
    }

    const nameStart = this.#position;

    while (!this.#atEnd() && this.#peek() !== "}") this.#position++;

    if (this.#atEnd()) {
      throw new RegexParseError(
        "malformed \\P or \\p sequence",
        this.#position,
      );
    }

    const name = this.#source.slice(nameStart, this.#position);
    this.#position++;

    // TODO: validate longer property names (scripts, name=value pairs)
    // against Unicode tables
    if (name === "" || (name.length <= 2 && !GENERAL_CATEGORIES.has(name))) {
      throw new RegexParseError(
        "unknown property after \\P or \\p",
        this.#position,
      );
    }

    return {type: "unicodeProperty", name: name, negated: negated};
  }

  // Parses a subpattern name followed by the given terminator and validates
  // that it references an existing group.
  #parseValidatedName(terminator) {
    const {name, nameStart} = this.#parseSubpatternName(terminator);
    this.#validateNamedReference(name, nameStart);

    return name;
  }

  // Parses a (*VERB) or (*VERB:name) backtracking control verb,
  // with the position at the *.
  #parseVerb() {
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

    const kind = word === "" ? "mark" : VERB_KINDS[word];

    if (kind === undefined) {
      if (Object.hasOwn(ALPHA_ASSERTIONS, word) && this.#peek() === ":") {
        return this.#parseAlphaAssertion(word, wordStart);
      }

      if (/[a-z]/.test(word)) {
        throw new RegexParseError(
          "(*alpha_assertion) not recognized",
          this.#peek() === ":" ? this.#position : this.#position + 1,
        );
      }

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
  // with the position at the > or =.
  #parseVersionCondition() {
    const raiseSyntaxError = () => {
      throw new RegexParseError(
        "syntax error or number too big in (?(VERSION condition",
        this.#position,
      );
    };

    const scanNumber = () => {
      const digitsStart = this.#position;

      while (this.#isDigit(this.#peek())) this.#position++;

      if (this.#position === digitsStart) raiseSyntaxError();

      const number = Number(this.#source.slice(digitsStart, this.#position));

      if (number > MAX_VERSION_NUMBER) raiseSyntaxError();

      return number;
    };

    let gte = false;

    if (this.#peek() === ">") {
      this.#position++;

      if (this.#peek() !== "=") raiseSyntaxError();

      gte = true;
    }

    this.#position++;

    const major = scanNumber();
    let minor = 0;

    if (this.#peek() === ".") {
      this.#position++;
      minor = scanNumber();
    }

    if (this.#peek() !== ")") raiseSyntaxError();

    this.#position++;

    return {kind: "version", gte: gte, major: major, minor: minor};
  }

  #peek() {
    return this.#source[this.#position];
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

  // Raises on the \N{name} form, with the position past the N. The \N{U+hhhh}
  // form is left to the caller.
  #raiseIfNamedChar() {
    if (
      this.#peek() === "{" &&
      !this.#source.startsWith("{U+", this.#position)
    ) {
      throw new RegexParseError(
        "PCRE2 does not support \\F, \\L, \\l, \\N{name}, \\U, or \\u",
        this.#position + 1,
      );
    }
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

  // Raises the checks PCRE2 runs only after the whole pattern has been
  // parsed: lookbehind length checks first, then the \K-in-lookaround and
  // missing-reference errors in source order. PCRE2 reports the \K error
  // at the end of the pattern.
  #reportDeferredErrors() {
    for (const lookbehind of this.#lookbehinds) {
      this.#checkLookbehindLength(lookbehind.content, lookbehind.position);
    }

    const reference = this.#deferredReferenceErrors[0];

    if (
      this.#kViolationPosition !== null &&
      (reference === undefined || this.#kViolationPosition < reference.position)
    ) {
      throw new RegexParseError(
        "\\K is not allowed in lookarounds (but see PCRE2_EXTRA_ALLOW_LOOKAROUND_BSK)",
        this.#source.length,
      );
    }

    if (reference !== undefined) {
      throw new RegexParseError(
        "reference to non-existent subpattern",
        reference.position,
      );
    }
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
  #tryParseBraceBounds() {
    const source = this.#source;
    let scanPosition = this.#position + 1;

    const skipSpacesAndTabs = () => {
      while (source[scanPosition] === " " || source[scanPosition] === "\t") {
        scanPosition++;
      }
    };

    skipSpacesAndTabs();

    const minStart = scanPosition;
    while (this.#isDigit(source[scanPosition])) scanPosition++;
    const minDigitCount = scanPosition - minStart;

    skipSpacesAndTabs();

    let hasComma = false;
    if (source[scanPosition] === ",") {
      hasComma = true;
      scanPosition++;
      skipSpacesAndTabs();
    }

    const maxStart = scanPosition;
    while (this.#isDigit(source[scanPosition])) scanPosition++;
    const maxDigitCount = scanPosition - maxStart;

    skipSpacesAndTabs();

    if (source[scanPosition] !== "}") return null;

    if (minDigitCount === 0 && !(hasComma && maxDigitCount > 0)) return null;

    const min =
      minDigitCount > 0
        ? Number(source.slice(minStart, minStart + minDigitCount))
        : 0;

    if (min > MAX_QUANTIFIER_BOUND) {
      throw new RegexParseError(
        "number too big in {} quantifier",
        minStart + minDigitCount,
      );
    }

    let max;

    if (!hasComma) {
      max = min;
    } else if (maxDigitCount === 0) {
      max = null;
    } else {
      max = Number(source.slice(maxStart, scanPosition));

      if (max > MAX_QUANTIFIER_BOUND) {
        throw new RegexParseError(
          "number too big in {} quantifier",
          scanPosition,
        );
      }

      if (min > max) {
        throw new RegexParseError(
          "numbers out of order in {} quantifier",
          scanPosition,
        );
      }
    }

    this.#position = scanPosition + 1;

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

  // Validates a named reference, recording a deferred error pinned to the
  // name start position when the name doesn't exist.
  // Skipped in the lenient prescan pass, when names aren't yet collected.
  #validateNamedReference(name, nameStart) {
    if (this.#allGroupNames !== null && !this.#allGroupNames.has(name)) {
      this.#deferredReferenceErrors.push({
        number: null,
        name: name,
        position: nameStart,
      });
    }
  }

  // Validates a numeric reference, recording a deferred error pinned to the
  // given position when the group doesn't exist.
  // Skipped in the lenient prescan pass, when the group count isn't known yet.
  #validateNumericReference(number, errorPosition) {
    if (this.#totalGroups !== null && number > this.#totalGroups) {
      this.#deferredReferenceErrors.push({
        number: number,
        name: null,
        position: errorPosition,
      });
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

    return [
      {type: "anchor", kind: "wordBoundary"},
      {
        type: "lookaround",
        direction: isStart ? "ahead" : "behind",
        negated: false,
        atomic: true,
        content: this.#ucp
          ? {type: "unicodeProperty", name: "Xwd", negated: false}
          : this.#buildShorthand("w"),
      },
    ];
  }
}
