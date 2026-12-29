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

export default class RegexTranslator {
  // Translates a parsed pattern into JS RegExp source and flags with
  // matching semantics, plus the mapping from PCRE2 group numbers to JS group
  // numbers, which diverge when the translation adds synthetic groups.
  // Only patterns routed to the native engine are translatable.
  static translate(ast, opts = {}) {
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
      maxCodePoint: unicode ? 0x10ffff : 0xff,
      multiline: opts.multiline === true,
      newline: settings.newline ?? opts.newline ?? "lf",
      // Group numbering state, shared across derived contexts
      state: {groupMapping: new Map(), jsGroupCount: 0, unnamed: new Map()},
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
    };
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

  static #quantifierBounds(node) {
    if (node.min === 0 && node.max === null) return "*";
    if (node.min === 1 && node.max === null) return "+";
    if (node.min === 0 && node.max === 1) return "?";
    if (node.max === null) return `{${node.min},}`;
    if (node.min === node.max) return `{${node.min}}`;

    return `{${node.min},${node.max}}`;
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

  static #translateAnchor(node, context) {
    const variant = NEWLINE_VARIANTS[context.newline];

    switch (node.kind) {
      // PCRE2 multiline ^ recognizes only the configured newline convention,
      // while the JS m-flag ^ has its own line terminator set, so multiline
      // is always handled by rewriting instead of the m flag. A newline at the
      // end of the subject starts no line, so ^ doesn't match after it.
      case "lineStart":
        return context.multiline ? `(?:^|(?<=${variant.lineStart})(?!$))` : "^";

      // Without dollar_endonly, $ also matches before a final newline
      case "lineEnd":
        if (context.multiline) return variant.lineEndMultiline;

        return context.dollarEndonly ? "$" : variant.endBeforeFinal;

      case "nonWordBoundary":
        return "\\B";

      case "subjectEnd":
        return "$";

      case "subjectEndBeforeFinalNewline":
        return variant.endBeforeFinal;

      case "subjectStart":
        return "^";

      case "wordBoundary":
        return "\\b";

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
  // absorbed into its number.
  static #translateAtomic(innerNode, context, bounds = "") {
    const jsNumber = ++context.state.jsGroupCount;
    const source = $.#translateNode(innerNode, context);

    return `(?=(${source}${bounds}))(?:\\${jsNumber})`;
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
    }

    return result;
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
        return node.branches
          .map((branch) => $.#translateNode(branch, context))
          .join("|");

      case "anchor":
        return $.#translateAnchor(node, context);

      case "atomicGroup":
        return $.#translateAtomic(node.content, context);

      case "backreference":
        // Native routing guarantees backreferences point to already emitted
        // groups, so the renumbering is always known here. The group wrapped
        // around a numeric backreference keeps a following literal digit
        // from being absorbed into the number.
        if (node.number !== null) {
          return `(?:\\${context.state.groupMapping.get(node.number)})`;
        }

        return context.state.unnamed.has(node.name)
          ? `(?:\\${context.state.unnamed.get(node.name)})`
          : `\\k<${node.name}>`;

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

      case "group": {
        const jsNumber = ++context.state.jsGroupCount;

        context.state.groupMapping.set(node.number, jsNumber);

        // The browser can lack a letter the server takes in names, so a name with
        // letters past ASCII isn't given to it
        const isNamed = node.name !== null && /^\w+$/.test(node.name);

        if (node.name !== null && !isNamed) {
          context.state.unnamed.set(node.name, jsNumber);
        }

        const content = $.#translateNode(node.content, context);

        return isNamed ? `(?<${node.name}>${content})` : `(${content})`;
      }

      case "literal":
        return $.#translateLiteral(node.codePoint, context);

      case "lookaround": {
        const content = $.#translateNode(node.content, context);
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
        return `(?:${$.#translateNode(node.content, context)})`;

      // \N follows the newline convention like dot, but ignores dotall
      case "notNewline":
        return NEWLINE_VARIANTS[context.newline].dot;

      case "optionGroup":
        return `(?:${$.#translateNode(node.content, applyOptionSetting(context, node))})`;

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

  static #translateQuantifier(node, context) {
    // A possessive quantifier is an atomic group around the greedy
    // quantifier
    if (node.mode === "possessive") {
      return $.#translateAtomic(node.item, context, $.#quantifierBounds(node));
    }

    const itemSource = $.#translateNode(node.item, context);

    // The ungreedy option swaps the meaning of greedy and lazy
    const isLazy = (node.mode === "lazy") !== context.ungreedy;

    return `${itemSource}${$.#quantifierBounds(node)}${isLazy ? "?" : ""}`;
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
}

const $ = RegexTranslator;
