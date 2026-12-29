/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {patternCaseless} from "./regex_analyzer.mjs";
import {casedCodePoints, caseVariants} from "./regex_case_folding.mjs";
import {posixSet, SHORTHAND_SETS} from "./regex_char_sets.mjs";
import {applyOptionSetting, startOptionSettings} from "./regex_options.mjs";
import {
  unicodePropertyClassContent,
  unicodePropertySource,
} from "./regex_unicode_properties.mjs";

// Chars that must be escaped inside a character class.
const CLASS_METACHARS = new Set([..."\\]^-"]);

// Chars that must be escaped outside character classes.
const METACHARS = new Set([..."$()*+.?[\\]^{|}"]);

// Newline-convention-dependent translations. The dot excludes the chars that
// alone form a complete newline. There are none under crlf, where the dot
// matches a CR unless an LF comes after it. The lineStart sources are what
// multiline ^ matches after. Under the anycrlf and any conventions both ^ and $
// match between the CR and LF of a CRLF pair, but a match can't always start
// there, see putCrlfStarts().
const NEWLINE_VARIANTS = {
  any: {
    dot: "[^\\x0a-\\x0d\\u0085\\u2028-\\u2029]",
    endBeforeFinal: "(?=(?:\\r\\n|[\\x0a-\\x0d\\u0085\\u2028-\\u2029])?$)",
    lineEndMultiline: "(?=[\\x0a-\\x0d\\u0085\\u2028-\\u2029]|$)",
    lineStart: "[\\x0a-\\x0d\\u0085\\u2028-\\u2029]",
  },
  anycrlf: {
    dot: "[^\\r\\n]",
    endBeforeFinal: "(?=(?:\\r\\n|\\r|\\n)?$)",
    lineEndMultiline: "(?=\\r|\\n|$)",
    lineStart: "[\\r\\n]",
  },
  cr: {
    dot: "[^\\r]",
    endBeforeFinal: "(?=\\r?$)",
    lineEndMultiline: "(?=\\r|$)",
    lineStart: "\\r",
  },
  crlf: {
    dot: "(?:(?!\\r\\n)[\\s\\S])",
    endBeforeFinal: "(?=(?:\\r\\n)?$)",
    lineEndMultiline: "(?=\\r\\n|$)",
    lineStart: "\\r\\n",
  },
  lf: {
    dot: "[^\\n]",
    endBeforeFinal: "(?=\\n?$)",
    lineEndMultiline: "(?=\\n|$)",
    lineStart: "\\n",
  },
  nul: {
    dot: "[^\\x00]",
    endBeforeFinal: "(?=\\x00?$)",
    lineEndMultiline: "(?=\\x00|$)",
    lineStart: "\\x00",
  },
};

// How deep split repeats can be nested, see RegexTranslator.translate(). Each
// level doubles the source.
const MAX_SPLIT_DEPTH = 4;

export default class RegexTranslator {
  // Translates a parsed pattern into JS RegExp source and flags with
  // matching semantics, plus the mapping from PCRE2 group numbers to JS group
  // numbers, which diverge when the translation adds synthetic groups.
  // Only patterns routed to the native engine are translatable.
  //
  // With isForSafari, the source also avoids bugs of Safari's engine, which has a
  // JIT compiler and a bytecode interpreter. The interpreter backtracks wrong
  // into groups repeated a varying number of times, but at least once, when the
  // pattern has more than one of them. So each is split in two, from X+ to XX*,
  // which copies the capture groups in it. groupMapping then has the copy that
  // runs last, and earlierCopies the JS numbers of the others, the latest first.
  // When the last copy has no capture, the server's answer is the one of the
  // latest copy that has it.
  //
  // The JIT compiler matches some other constructs wrong, see isRiskyInSafari in
  // #translatePattern(). They only need the interpreter and a rewritten ^. The
  // interpreter in turn gets \b and \B wrong next to a character above U+FFFF, so
  // with the u flag they are rewritten too.
  //
  // Returns null when a pattern can't be split, so it has to be matched by
  // RegexInterpreter.
  static translate(ast, opts = {}, isForSafari = false) {
    const {state, ...translated} = $.#translatePattern(ast, opts);
    const splitsRepeats = state.variableRepeats > 1;

    if (!isForSafari || (!splitsRepeats && !state.isRiskyInSafari)) {
      return translated;
    }

    if (state.repeatDepth > MAX_SPLIT_DEPTH) return null;

    const {state: safeState, ...safeTranslated} = $.#translatePattern(
      ast,
      opts,
      {isSafe: true, splitsRepeats: splitsRepeats},
    );

    if (safeState.hasSplitBackreference) return null;

    // The JIT compiler refuses patterns with a lookbehind, so the empty one makes
    // the interpreter run the pattern. Split repeats need that too, since
    // splitting leaves lazy and {0,n} repeats behind.
    //
    // WARNING: relies on Safari's JIT compiler not supporting lookbehinds.
    return {...safeTranslated, source: `(?<=)${safeTranslated.source}`};
  }

  // Returns the case variants of the range's code points that are outside the
  // range, as class content. It's empty where the i flag covers them or the
  // pattern isn't caseless.
  static #caseVariantsClassContent(from, to, context) {
    if (!context.expandsCase || !context.caseless) return "";

    const variants = new Set();

    for (const codePoint of casedCodePoints(from, to)) {
      for (const variant of caseVariants(codePoint)) {
        if (
          variant <= context.maxCodePoint &&
          (variant < from || variant > to)
        ) {
          variants.add(variant);
        }
      }
    }

    const ranges = [];

    for (const variant of [...variants].sort((a, b) => a - b)) {
      const lastRange = ranges.at(-1);

      if (lastRange?.[1] === variant - 1) {
        lastRange[1] = variant;
      } else {
        ranges.push([variant, variant]);
      }
    }

    return $.#rangesToClassContent(ranges);
  }

  // Returns the ranges of all code points up to maxCodePoint that are not
  // covered by the given sorted ranges.
  static #complementRanges(ranges, maxCodePoint) {
    const complement = [];
    let nextCodePoint = 0;

    for (const [from, to] of ranges) {
      if (from > nextCodePoint) complement.push([nextCodePoint, from - 1]);
      nextCodePoint = to + 1;
    }

    if (nextCodePoint <= maxCodePoint) {
      complement.push([nextCodePoint, maxCodePoint]);
    }

    return complement;
  }

  static #escapeChar(codePoint) {
    const char = String.fromCodePoint(codePoint);

    if (METACHARS.has(char)) return `\\${char}`;

    return $.#escapeCharCommon(codePoint, char);
  }

  static #escapeCharCommon(codePoint, char) {
    if (codePoint < 32 || codePoint === 127) {
      return `\\x${codePoint.toString(16).padStart(2, "0")}`;
    }

    if (codePoint > 0xffff) return `\\u{${codePoint.toString(16)}}`;

    return char;
  }

  static #escapeClassChar(codePoint) {
    const char = String.fromCodePoint(codePoint);

    if (CLASS_METACHARS.has(char)) return `\\${char}`;

    return $.#escapeCharCommon(codePoint, char);
  }

  // The browser can lack a letter the server takes in names, so a name with
  // letters past ASCII isn't given to it.
  static #isJsGroupName(name) {
    return /^\w+$/.test(name);
  }

  static #quantifierBounds({min, max}) {
    if (min === 0 && max === null) return "*";
    if (min === 1 && max === null) return "+";
    if (min === 0 && max === 1) return "?";
    if (max === null) return `{${min},}`;
    if (min === max) return `{${min}}`;

    return `{${min},${max}}`;
  }

  static #rangesToClassContent(ranges) {
    return ranges
      .map(([from, to]) =>
        from === to
          ? $.#escapeClassChar(from)
          : `${$.#escapeClassChar(from)}-${$.#escapeClassChar(to)}`,
      )
      .join("");
  }

  // Emits a set as class content, complementing it for negated set members,
  // because JS classes can't nest negation.
  static #setToClassContent(ranges, negated, context) {
    const effectiveRanges = negated
      ? $.#complementRanges(ranges, context.maxCodePoint)
      : ranges;

    return $.#rangesToClassContent(effectiveRanges);
  }

  // Splits a repeat into the rounds it always takes and the ones it may take,
  // see translate(). JS reads a lookbehind backward, so there the rounds it
  // always takes come last. A capture in a repeat there is never seen: the
  // parser sends such patterns to RegexInterpreter, unless the lookbehind is
  // negated.
  static #splitQuantifier(node, firstSource, lazySuffix, context) {
    const {groupMapping, splitGroups} = context.state;
    const jsGroupCount = context.state.jsGroupCount;
    const secondSource = $.#translateRepeatedItem(node.item, context);

    // The groups in the item are the ones that just got new JS numbers
    for (const [number, jsNumber] of groupMapping) {
      if (jsNumber > jsGroupCount) splitGroups.add(number);
    }

    const requiredBounds =
      node.min === 1 ? "" : $.#quantifierBounds({min: node.min, max: node.min});

    const optionalBounds =
      $.#quantifierBounds({
        min: 0,
        max: node.max === null ? null : node.max - node.min,
      }) + lazySuffix;

    return context.isBackward
      ? `${firstSource}${optionalBounds}${secondSource}${requiredBounds}`
      : `${firstSource}${requiredBounds}${secondSource}${optionalBounds}`;
  }

  // Safari's engine drops match starts of patterns with a ^ in some places, so
  // the safe source has a lookbehind that means the same.
  static #subjectStart(context) {
    if (context.isSafe) return "(?<![^])";

    if (context.isRiskyStart) context.state.isRiskyInSafari = true;

    return "^";
  }

  static #translateAnchor(node, context) {
    const variant = NEWLINE_VARIANTS[context.newline];

    switch (node.kind) {
      // PCRE2 multiline ^ recognizes only the configured newline convention,
      // while the JS m-flag ^ has its own line terminator set, so multiline
      // is always handled by rewriting instead of the m flag. A newline at the
      // end of the subject starts no line, so ^ doesn't match after it.
      case "lineStart":
        return context.multiline
          ? `(?:${$.#subjectStart($.#withTopAlternationRisk(context))}|(?<=${variant.lineStart})(?!$))`
          : $.#subjectStart(context);

      // Without dollar_endonly, $ also matches before a final newline
      case "lineEnd":
        if (context.multiline) return variant.lineEndMultiline;

        return context.dollarEndonly ? "$" : variant.endBeforeFinal;

      case "nonWordBoundary":
        return $.#wordBoundary(true, context);

      case "subjectEnd":
        return "$";

      case "subjectEndBeforeFinalNewline":
        return variant.endBeforeFinal;

      case "subjectStart":
        return $.#subjectStart(context);

      case "wordBoundary":
        return $.#wordBoundary(false, context);

      default:
        throw new Error(
          `unsupported anchor for native translation: ${node.kind}`,
        );
    }
  }

  // Emulates atomic matching with a capturing lookahead plus a
  // backreference: JS lookaheads are atomic, and the backreference locks in
  // the captured text. The synthetic group is numbered before the content
  // is translated, because its parenthesis opens first. The group wrapped
  // around the backreference keeps a following literal digit from being
  // absorbed into its number. Native routing guarantees that JS doesn't read
  // it backward, where it would check the backreference first.
  static #translateAtomic(context, translateContent) {
    const jsNumber = ++context.state.jsGroupCount;

    const source = translateContent({
      ...context,
      isInLookahead: true,
      isRiskyStart: true,
    });

    return `(?=(${source}))(?:\\${jsNumber})`;
  }

  // Native routing guarantees backreferences point to already emitted groups,
  // and that a name has one group number, so the renumbering is always known
  // here. The group wrapped around a backreference keeps a following literal
  // digit from being absorbed into its number. It also avoids a bug of Safari's
  // JIT compiler, which matches a lazy repeat of a bare backreference wrong or
  // never finishes.
  static #translateBackreference(node, context) {
    const {groupMapping, groupNumbers, splitGroups} = context.state;

    if (
      node.number === null &&
      !context.isSafe &&
      $.#isJsGroupName(node.name)
    ) {
      return `(?:\\k<${node.name}>)`;
    }

    const number = node.number ?? groupNumbers.get(node.name);

    // Either copy of the group may hold the capture, and a JS backreference to
    // the one that doesn't matches empty
    if (splitGroups.has(number)) context.state.hasSplitBackreference = true;

    return `(?:\\${groupMapping.get(number)})`;
  }

  // A property that isn't class content is matched by a source of its own, next to
  // the class of the other members.
  static #translateClass(node, context) {
    const alternatives = [];
    let members = "";

    for (const item of node.items) {
      switch (item.type) {
        case "literal":
          members += $.#translateClassRange(
            item.codePoint,
            item.codePoint,
            context,
          );
          break;

        case "posixClass":
          members += $.#setToClassContent(
            posixSet(item.name, context.caseless),
            item.negated,
            context,
          );
          break;

        case "range":
          members += $.#translateClassRange(item.from, item.to, context);
          break;

        case "shorthand":
          members += $.#setToClassContent(
            SHORTHAND_SETS[item.letter],
            item.negated,
            context,
          );
          break;

        // Native routing guarantees the u flag and no caseless scope
        case "unicodeProperty": {
          const content = unicodePropertyClassContent(item.name, item.negated);

          if (content === null) {
            alternatives.push(
              unicodePropertySource(item.name, item.negated, false),
            );
          } else {
            members += content;
          }
          break;
        }

        default:
          // TODO: shrink as remaining translator rewrites are implemented
          throw new Error(
            `unsupported class member for native translation: ${item.type}`,
          );
      }
    }

    if (alternatives.length === 0) {
      return `[${node.negated ? "^" : ""}${members}]`;
    }

    if (members !== "") alternatives.unshift(`[${members}]`);

    if (alternatives.length === 1 && !node.negated) return alternatives[0];

    // A character can be in more than one alternative. A repeat must not try each of
    // them, which takes exponential time, so they're in a lookahead, where JS doesn't
    // go back to the others.
    return `(?:(?${node.negated ? "!" : "="}${alternatives.join("|")})[^])`;
  }

  static #translateClassRange(from, to, context) {
    return (
      $.#rangesToClassContent([[from, to]]) +
      $.#caseVariantsClassContent(from, to, context)
    );
  }

  static #translateConcatenation(node, context) {
    let itemContext = context;
    let result = "";

    for (const item of node.items) {
      // An inline option setting applies to the rest of the enclosing group,
      // so the remaining items are translated with the updated context
      if (item.type === "optionSetting") {
        itemContext = applyOptionSetting(itemContext, item);
        continue;
      }

      const source = $.#translateNode(item, itemContext);

      result += item.type === "alternation" ? `(?:${source})` : source;

      // Start options match nothing, so a ^ after them still opens the pattern
      if (item.type !== "startOption" && !itemContext.isRiskyStart) {
        itemContext = {...itemContext, isRiskyStart: true};
      }
    }

    return result;
  }

  static #translateGroup(node, context) {
    const {earlierCopies, groupMapping, groupNumbers, splitGroups} =
      context.state;

    if (context.isInLookahead) context.state.isRiskyInSafari = true;

    const jsNumber = ++context.state.jsGroupCount;

    if (groupMapping.has(node.number)) {
      earlierCopies.set(node.number, [
        groupMapping.get(node.number),
        ...(earlierCopies.get(node.number) ?? []),
      ]);
    }

    groupMapping.set(node.number, jsNumber);
    splitGroups.delete(node.number);

    if (node.name !== null) groupNumbers.set(node.name, node.number);

    const content = $.#translateNode(
      node.content,
      $.#withTopAlternationRisk(context),
    );

    // A copied group can't have a name, since JS allows a name only once
    return node.name !== null && !context.isSafe && $.#isJsGroupName(node.name)
      ? `(?<${node.name}>${content})`
      : `(${content})`;
  }

  static #translateLiteral(codePoint, context) {
    const variants = $.#caseVariantsClassContent(codePoint, codePoint, context);

    return variants === ""
      ? $.#escapeChar(codePoint)
      : `[${$.#escapeClassChar(codePoint)}${variants}]`;
  }

  static #translateNode(node, context) {
    switch (node.type) {
      case "alternation":
        // With three or more top-level branches, Safari's engine can skip a
        // branch when a ^ opens any but the first
        return node.branches
          .map((branch, index) =>
            $.#translateNode(
              branch,
              index > 0 && node.branches.length > 2
                ? $.#withTopAlternationRisk(context)
                : context,
            ),
          )
          .join("|");

      case "anchor":
        return $.#translateAnchor(node, context);

      case "atomicGroup":
        return $.#translateAtomic(context, (innerContext) =>
          $.#translateNode(node.content, innerContext),
        );

      case "backreference":
        return $.#translateBackreference(node, context);

      case "class":
        return $.#translateClass(node, context);

      case "concatenation":
        return $.#translateConcatenation(node, context);

      // PCRE2 dot exclusions follow the newline convention, while JS dot has
      // its own line terminator set, so dot is always translated to an
      // explicit class
      case "dot":
        return context.dotall
          ? "[\\s\\S]"
          : NEWLINE_VARIANTS[context.newline].dot;

      case "group":
        return $.#translateGroup(node, context);

      case "literal":
        return $.#translateLiteral(node.codePoint, context);

      case "lookaround": {
        const content = $.#translateNode(node.content, {
          ...context,
          isBackward: node.direction === "behind",
          isInLookahead: context.isInLookahead || node.direction === "ahead",
          isRiskyStart: true,
        });

        const negation = node.negated ? "!" : "=";

        return node.direction === "ahead"
          ? `(?${negation}${content})`
          : `(?<${negation}${content})`;
      }

      // \R matches CRLF as a pair or a single vertical whitespace char,
      // restricted to CR and LF with the bsr_anycrlf option. PCRE2 never gives
      // back the LF of a pair, so the single char can't be a CR before an LF.
      case "newlineSequence": {
        const singles = context.bsrAnycrlf
          ? "\\r\\n"
          : $.#rangesToClassContent(SHORTHAND_SETS.v);

        return `(?:\\r\\n|(?!\\r\\n)[${singles}])`;
      }

      case "nonCapturingGroup":
        return `(?:${$.#translateNode(node.content, $.#withTopAlternationRisk(context))})`;

      // \N follows the newline convention like dot, but ignores dotall
      case "notNewline":
        return NEWLINE_VARIANTS[context.newline].dot;

      case "optionGroup":
        return `(?:${$.#translateNode(node.content, applyOptionSetting($.#withTopAlternationRisk(context), node))})`;

      // A standalone option setting has nothing left in its scope
      case "optionSetting":
        return "";

      case "quantifier":
        return $.#translateQuantifier(node, context);

      case "shorthand":
        return $.#translateShorthand(node);

      // Start options are compile metadata and match nothing
      case "startOption":
        return "";

      case "unicodeProperty":
        // Native routing guarantees the u flag and no caseless scope
        return unicodePropertySource(node.name, node.negated, false);

      default:
        // TODO: shrink as remaining translator rewrites are implemented
        throw new Error(
          `unsupported AST node for native translation: ${node.type}`,
        );
    }
  }

  // Translates the whole pattern, see translate(). With isSafe it gives the
  // source for Safari, without the lookbehind in front, and with splitsRepeats
  // the repeats in it are split. The result also has the state that the
  // translation ends with.
  static #translatePattern(
    ast,
    opts,
    {isSafe = false, splitsRepeats = false} = {},
  ) {
    const settings = startOptionSettings(ast);
    const unicode = opts.unicode === true || settings.unicode === true;

    const caseless = patternCaseless(ast, opts);

    const context = {
      bsrAnycrlf: (settings.bsr_anycrlf ?? opts.bsr_anycrlf) === true,
      caseless: opts.caseless === true,
      dollarEndonly: opts.dollar_endonly === true,
      dotall: opts.dotall === true,
      // The i flag applies to the whole regexp, and JS engines match modifier
      // groups like (?i:a|b) wrong or don't have them. So when the case mode
      // changes inside the pattern, the caseless parts are written out.
      expandsCase: caseless === null,
      // Start options come in one concatenation with the alternation
      hasTopAlternation:
        ast.type === "alternation" ||
        (ast.type === "concatenation" &&
          ast.items.some((item) => item.type === "alternation")),
      // Whether JS reads the node backward, as in a lookbehind
      isBackward: false,
      // Atomic groups and possessive repeats count, as they become lookaheads
      isInLookahead: false,
      // Whether Safari's engine can match wrong because of a ^ here. It's right
      // about one that opens the pattern, its first top-level branch, or either
      // of just two.
      isRiskyStart: false,
      isSafe: isSafe,
      maxCodePoint: unicode ? 0x10ffff : 0xff,
      multiline: opts.multiline === true,
      newline: settings.newline ?? opts.newline ?? "lf",
      // Group numbering and repeat state, shared across derived contexts
      state: {
        earlierCopies: new Map(),
        groupMapping: new Map(),
        // Numbers of the named groups, by name
        groupNumbers: new Map(),
        hasSplitBackreference: false,
        // Whether Safari's engine can match the plain source wrong because of a
        // repeat of a group that is lazy or has several optional rounds, like
        // {0,2} or {2,4}, a capture in a lookahead, or a ^ in a risky place
        isRiskyInSafari: false,
        jsGroupCount: 0,
        // How deep the repeats counted in variableRepeats are nested
        repeatDepth: 0,
        // Numbers of the groups in the repeats split so far. A group leaves it
        // when another copy of it is translated
        splitGroups: new Set(),
        // How many groups are repeated a varying number of times, but at least
        // once
        variableRepeats: 0,
      },
      splitsRepeats: splitsRepeats,
      ungreedy: opts.ungreedy === true,
      unicode: unicode,
    };

    let flags = "";

    if (caseless) flags += "i";
    if (unicode) flags += "u";

    return {
      source: $.#translateNode(ast, context),
      flags: flags,
      groupMapping: context.state.groupMapping,
      earlierCopies: context.state.earlierCopies,
      state: context.state,
    };
  }

  static #translateQuantifier(node, context) {
    // A possessive quantifier is an atomic group around the greedy
    // quantifier
    if (node.mode === "possessive") {
      return $.#translateAtomic(context, (innerContext) =>
        $.#translateRepeat(node, false, innerContext),
      );
    }

    // The ungreedy option swaps the meaning of greedy and lazy
    const isLazy = (node.mode === "lazy") !== context.ungreedy;

    return $.#translateRepeat(node, isLazy, context);
  }

  // Translates a quantifier as if it was a greedy or a lazy one.
  static #translateRepeat(node, isLazy, context) {
    const {state} = context;
    const lazySuffix = isLazy ? "?" : "";
    const outerDepth = state.repeatDepth;

    state.repeatDepth = 0;

    const itemContext = {...context, isRiskyStart: true};
    const itemSource = $.#translateRepeatedItem(node.item, itemContext);

    // The translated item is checked, since the translator adds groups of its
    // own, like the dot under the crlf newline
    const isGroup = itemSource.startsWith("(");

    const isVariableRepeat = isGroup && node.min >= 1 && node.min !== node.max;

    // The engine itself splits X{n,m} into X{n}X{0,m-n}
    const optionalRounds = (node.max ?? Infinity) - node.min;

    if (
      isGroup &&
      (isLazy
        ? node.max !== 1 && optionalRounds > 0
        : node.max !== null && optionalRounds > 1)
    ) {
      state.isRiskyInSafari = true;
    }

    if (isVariableRepeat) {
      state.repeatDepth++;
      state.variableRepeats++;
    }

    state.repeatDepth = Math.max(state.repeatDepth, outerDepth);

    return isVariableRepeat && context.splitsRepeats
      ? $.#splitQuantifier(node, itemSource, lazySuffix, itemContext)
      : `${itemSource}${$.#quantifierBounds(node)}${lazySuffix}`;
  }

  // The translation of an atomic group is two items in JS, and a quantifier has to
  // cover both.
  static #translateRepeatedItem(item, context) {
    const source = $.#translateNode(item, context);

    return item.type === "atomicGroup" ? `(?:${source})` : source;
  }

  static #translateShorthand(node) {
    // \d and \w match their JS counterparts exactly
    if (node.letter === "d" || node.letter === "w") {
      const escape = node.negated ? node.letter.toUpperCase() : node.letter;

      return `\\${escape}`;
    }

    const content = $.#rangesToClassContent(SHORTHAND_SETS[node.letter]);

    return node.negated ? `[^${content}]` : `[${content}]`;
  }

  // Returns the context for a place where a ^ is risky in Safari only when the
  // pattern has a top-level alternation, see isRiskyStart in #translatePattern().
  static #withTopAlternationRisk(context) {
    return context.hasTopAlternation && !context.isRiskyStart
      ? {...context, isRiskyStart: true}
      : context;
  }

  // The interpreter of Safari's engine matches \b and \B wrong, or never
  // finishes, next to a character above U+FFFF. The text has such characters only
  // with the u flag, so there the safe source has lookarounds that mean the same.
  static #wordBoundary(negated, context) {
    if (!context.isSafe || !context.unicode) return negated ? "\\B" : "\\b";

    return negated
      ? "(?:(?<=\\w)(?=\\w)|(?<!\\w)(?!\\w))"
      : "(?:(?<=\\w)(?!\\w)|(?<!\\w)(?=\\w))";
  }
}

const $ = RegexTranslator;
