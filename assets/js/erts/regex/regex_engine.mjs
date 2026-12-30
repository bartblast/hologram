"use strict";

import RegexAnalyzer from "./regex_analyzer.mjs";
import RegexAstFormat from "./regex_ast_format.mjs";
import {caseVariants} from "./regex_case_folding.mjs";
import {posixSet, SHORTHAND_SETS} from "./regex_char_sets.mjs";
import {Bitstring, ERTS, provideDeps, Type} from "./regex_deps.mjs";
import RegexInterpreter from "./regex_interpreter.mjs";

import {
  isInsideCrlf,
  newlineLengthAt,
  NEWLINE_PAIR_CONVENTIONS,
  NEWLINE_SINGLES,
  NEWLINE_VERBS,
} from "./regex_newlines.mjs";

import {
  isEmptyNegativeLookahead,
  isMarkedEmptyRepeat,
  isNeverEntered,
  lastCopyContent,
  listBranches,
  listItems,
  looksBack,
  mustConsume,
  startLetters,
} from "./regex_node_rules.mjs";

import RegexOffsetMap from "./regex_offset_map.mjs";
import {
  applyOptionSetting,
  isFoundByServer,
  neededCharacterPosition,
  startOptionSettings,
} from "./regex_options.mjs";
import {inspectImplResult} from "./regex_printer.mjs";
import {runSteps} from "./regex_steps.mjs";
import {
  byteAt,
  isTorn,
  nextBytePosition,
  previousCharacterStart,
} from "./regex_torn_positions.mjs";
import RegexTranslator from "./regex_translator.mjs";
import {
  isReadWithUcp,
  UCP_POSIX_SETS,
  UCP_SHORTHAND_CLASSES,
} from "./regex_ucp_sets.mjs";
import {
  unicodePropertySource,
  unicodeSetSource,
} from "./regex_unicode_properties.mjs";

// Compile option atoms passed to the engine under the same name.
const ENGINE_OPT_ATOMS = new Set([
  "caseless",
  "dollar_endonly",
  "dotall",
  "dupnames",
  "extended",
  "multiline",
  "never_utf",
  "no_auto_capture",
  "no_start_optimize",
  "ucp",
  "ungreedy",
]);

const NEWLINE_TYPES = new Set(Object.values(NEWLINE_VERBS));

// Binaries below this byte size aren't cached: converting them costs less
// than the cache lookup and store. Measured in Node 24 and Chrome.
const CACHED_SUBJECT_MIN_BYTE_SIZE = 64;

// Facade over the regex machinery: compiles parsed PCRE2 patterns into
// matchable entries and matches them against JS strings, hiding the
// native/interpreted engine split. Also bridges boxed Erlang terms to engine
// inputs: char data conversion and :re compile option parsing. Patterns given
// as source strings are parsed by RegexCompiler, which has its own class so
// that the parser can be left out where nothing compiles a string.
export default class RegexEngine {
  // The compiler's encoder reads the node table here, so that the table isn't
  // bundled a second time with the compiler.
  static astFormat = RegexAstFormat;

  // The compiler's parser reads the newline rules here, for the same reason.
  static newlineLengthAt = newlineLengthAt;
  static newlineVerbs = NEWLINE_VERBS;

  // The compiler's walks over nested groups run here, for the same reason.
  static runSteps = runSteps;

  // The compiler's auto-possessifier and parser read the character sets, the
  // sources of the Unicode properties and the option letters here, for the same
  // reason.
  static applyOptionSetting = applyOptionSetting;
  static caseVariants = caseVariants;
  static isReadWithUcp = isReadWithUcp;
  static posixSet = posixSet;
  static SHORTHAND_SETS = SHORTHAND_SETS;
  static UCP_POSIX_SETS = UCP_POSIX_SETS;
  static UCP_SHORTHAND_CLASSES = UCP_SHORTHAND_CLASSES;
  static unicodePropertySource = unicodePropertySource;
  static unicodeSetSource = unicodeSetSource;

  // The rules about the tree's nodes that the compiler's files share with the
  // interpreter, for the same reason.
  static isEmptyNegativeLookahead = isEmptyNegativeLookahead;
  static isMarkedEmptyRepeat = isMarkedEmptyRepeat;
  static isNeverEntered = isNeverEntered;
  static lastCopyContent = lastCopyContent;
  static listBranches = listBranches;
  static listItems = listItems;
  static looksBack = looksBack;
  static mustConsume = mustConsume;
  static startLetters = startLetters;

  // Byte mode texts of binaries that aren't ASCII, by binary. An ASCII
  // binary holds the same text itself. Each text lives as long as its binary.
  static #latin1Texts = new WeakMap();

  // Prints a regex, see Inspect.Regex in assets/js/elixir/inspect/regex.mjs.
  static inspectImplResult = inspectImplResult;

  // Offset maps of the unicode mode texts of binary subjects, by binary.
  // Each map lives as long as its binary.
  static #subjectOffsetMaps = new WeakMap();

  // Unicode mode texts of binaries, by binary, null for one that isn't valid
  // UTF-8. Each is the string its binary holds, kept here so a later run
  // doesn't check again that it's well formed.
  static #utf8Texts = new WeakMap();

  // What the code of the client's form of an exported pattern starts with:
  // PCRE2's magic bytes and the version of the parsed pattern after them. The
  // compiler and :re.import/1 read it here.
  //
  // WARNING: must equal the prefix in Hologram.Regex.to_client_pattern/1.
  static CLIENT_CODE_PREFIX = `S2RP${RegexAstFormat.VERSION}`;

  // Builds the pattern registry entry of a compiled pattern from the options
  // that parseCompileOption() accumulated.
  static buildEntry(parsedOptions, compiled) {
    return {
      anchored: parsedOptions.anchored,
      captureCount: compiled.groupMap.count,
      compiled: compiled,
      firstline: parsedOptions.firstline,
      unicode: compiled.opts.unicode === true,
      unicodeOption: parsedOptions.unicodeOption,
    };
  }

  // Converts char data (a binary or a possibly nested list of code points
  // and binaries, with an improper binary tail allowed) to a JS string,
  // decoding binaries from UTF-8. A character can be split between binaries
  // with no code point between them. Returns null on any failure, leaving the
  // raise (with the caller's own identity) to the caller.
  static charDataToText(charData) {
    if (Type.isBitstring(charData)) return Bitstring.wellFormedText(charData);
    if (Type.isList(charData)) return $.#textFromListCharData(charData);

    return null;
  }

  // Returns the position that a unicode mode match from the start position can't look
  // back past.
  //
  // PCRE2 bug, copied on purpose to match the server: before a match PCRE2 checks that
  // the subject is valid UTF-8, but only from a few characters before the start position,
  // and then takes the text to begin there. It goes back by the longest lookbehind of the
  // pattern and doesn't add up nested ones. So (?<=(?<=ab)c)d doesn't match "abcd" from 3:
  // the longest lookbehind has 2 characters, so the text begins at 1, and (?<=ab) at 2
  // would have to go back to 0. Lookbehinds, \b, \B and \X, which counts the flag halves
  // before it, are affected, while ^ and \A go by the subject's real start.
  static checkStart(compiled, subject, startPosition) {
    const {maxLookbehind} = $.#patternData(compiled);
    let position = startPosition;

    for (let count = 0; count < maxLookbehind && position > 0; count++) {
      position = previousCharacterStart(subject, position);
    }

    return position;
  }

  // Returns whether the boxed header of an exported pattern holds the checksum
  // of its boxed code. Only the checksum's bytes are read, since a header can be
  // longer than the known fields.
  static checksumMatches(header, code) {
    const bytes = Bitstring.toBytes(header);

    const checksum =
      (bytes[8] << 24) | (bytes[9] << 16) | (bytes[10] << 8) | bytes[11];

    return checksum === $.#crc32(Bitstring.toBytes(code));
  }

  // Compares two JS strings by the byte order of their UTF-8 encodings,
  // usable directly as an Array sort comparator. Differs from the default
  // JS string order, which compares UTF-16 units and sorts astral code
  // points before some BMP ones.
  static compareByUtf8Bytes(text1, text2) {
    const bytes1 = ERTS.utf8Encoder.encode(text1);
    const bytes2 = ERTS.utf8Encoder.encode(text2);
    const minLength = Math.min(bytes1.length, bytes2.length);

    for (let index = 0; index < minLength; index++) {
      if (bytes1[index] !== bytes2[index]) {
        return bytes1[index] - bytes2[index];
      }
    }

    return bytes1.length - bytes2.length;
  }

  // Builds the boxed header of the client's form of an exported pattern from
  // its boxed code, laid out like Erlang's: the magic bytes, the CRC32 of the
  // code and the version. The version is zero, which no server uses, so
  // a server compiles the source instead of reading the code.
  //
  // WARNING: must build the same header as
  // Hologram.Regex.to_client_pattern/1.
  static clientHeader(code) {
    const checksum = $.#crc32(Bitstring.toBytes(code));

    return Bitstring.fromBytes([
      ...Array.from("re-PCRE2", (char) => char.charCodeAt(0)),
      checksum >>> 24,
      (checksum >>> 16) & 0xff,
      (checksum >>> 8) & 0xff,
      checksum & 0xff,
      0,
      0,
    ]);
  }

  // Compiles a parsed PCRE2 pattern into a matchable entry, routed to the
  // native JS RegExp engine when every construct translates with identical
  // semantics, and to the interpreter otherwise. Safari's engine gets a source
  // that avoids its bugs, see RegexTranslator.translate(). In UTF mode
  // opts.unicode has to be set, also when a start option verb in the pattern
  // enables it.
  static compileAst(ast, opts = {}) {
    const groupMap = RegexAnalyzer.buildGroupMap(ast);
    const settings = startOptionSettings(ast);
    const strategy = RegexAnalyzer.route(ast, groupMap, opts);

    const compiled = {
      ast: ast,
      earlierCopies: null,
      groupMap: groupMap,
      groupMapping: null,
      newlineType: settings.newline ?? opts.newline ?? "lf",
      opts: opts,
      patternData: null,
      regexp: null,
      regexpCheck: null,
      regexpStart: null,
      regexpSticky: null,
      startOptionSettings: settings,
      strategy: strategy,
    };

    if (strategy === "native") {
      const translated = RegexTranslator.translate(ast, opts, $.#isSafari());

      if (translated === null) {
        compiled.strategy = "interpreted";
        return compiled;
      }

      // The d flag provides match indices, the g flag makes lastIndex control
      // the match start position
      compiled.earlierCopies = translated.earlierCopies;
      compiled.groupMapping = translated.groupMapping;
      compiled.regexp = new RegExp(translated.source, `${translated.flags}dg`);
    }

    return compiled;
  }

  // Builds the pattern registry entry of a parsed pattern, given as the JSON
  // value RegexAstFormat reads, and its boxed :re compile options, where
  // :export is ignored. The entry keeps the JSON value, for the serializer.
  // Returns null when the options are not a proper list of valid compile
  // options, when they hold never_utf for a pattern in UTF mode, or when the
  // value is not a parsed pattern.
  static entryFromParsed(options, parsed) {
    const parsedOptions = $.parseCompileOptions(options);

    if (parsedOptions === null) return null;

    let ast;

    // Only around the decoding, so that a failure to compile a parsed pattern
    // isn't taken for a bad value
    try {
      ast = RegexAstFormat.decode(parsed);
    } catch {
      return null;
    }

    const opts = parsedOptions.engineOpts;

    if (parsedOptions.unicodeOption || startOptionSettings(ast).unicode) {
      // :re.compile/2 refuses never_utf with either of them
      if (opts.never_utf) return null;

      opts.unicode = true;
    }

    return {
      ...$.buildEntry(parsedOptions, $.compileAst(ast, opts)),
      parsed: parsed,
    };
  }

  // Builds the pattern registry entry of a pattern given as its boxed source
  // and :re compile options, where :export is ignored. Raises when the regex
  // compiler is not loaded. Returns null when :re.compile/2 would refuse the
  // source or the options.
  static entryFromSource(options, source) {
    const parsedOptions = $.parseCompileOptions(options);

    if (parsedOptions === null || !Type.isBinary(source)) return null;

    const opts = parsedOptions.engineOpts;

    if (parsedOptions.unicodeOption) {
      // :re.compile/2 refuses the two options together
      if (opts.never_utf) return null;

      opts.unicode = true;
    }

    const compiled = ERTS.regexCompiler.compileBinary(source, opts);

    return compiled.error ? null : $.buildEntry(parsedOptions, compiled);
  }

  // Builds the boxed {message, position} tuple of a compile error.
  static errorPair(message, position) {
    return Type.tuple([Type.charlist(message), Type.integer(position)]);
  }

  // Returns whether a text from textWithStandIns() has a stand-in at or after the start of
  // a character. Goes by code point, since the low half of a surrogate pair can have the
  // same value: U+1F480 is D83D DC80.
  static hasStandIn(text, position) {
    return /[\u{DC80}-\u{DCFF}]/u.test(text.slice(position));
  }

  // Matches a compiled entry against a subject string, scanning forward from
  // the start position, or only at the start position when anchored.
  // Returns {start, end, captures} with PCRE2 group numbering, or null.
  // Positions are JS string indices.
  //
  // Supported scan flags in runOpts: firstline restricts where a match
  // attempt may start (at or before the first newline that follows the
  // start position), notbol and noteol make the subject boundaries not
  // count as line boundaries, and notempty/notemptyAtStart reject empty
  // matches (everywhere or at the start position only). matchLimit and
  // matchLimitRecursion bound the matching work - a limit verb in the
  // pattern wins when lower. An exceeded limit returns null, or {limitError}
  // with the limit's name when reportErrors is true. Without them the default
  // match limit of PCRE2 applies. The native route doesn't count towards the
  // limits, so a subject long enough for the pattern to exceed the default one
  // takes the interpreter route, see putRiskyLength(). The whole subject counts,
  // not only the part after the start position, since a lookbehind can walk the
  // text before it. A match that JS engines give up on also goes on to the
  // interpreter. V8 and SpiderMonkey throw when they give up, while Safari's
  // engine returns null, see #mayHaveGivenUp(). A match that PCRE2 fails on
  // returns {internalError: true}, see RegexInterpreter.match().
  //
  // runOpts.firstNewlinePosition, when given with firstline, is the first
  // newline position at or after the start position (Infinity when there is
  // none), already looked up by matchGlobal() so its attempts don't each
  // scan for it again. Only the native route needs it, the interpreter finds
  // newlines itself. runOpts.subjectCache goes to the interpreter, which
  // keeps data derived from the subject in it, so matchGlobal() passes one
  // cache to all its attempts.
  //
  // runOpts.skipsUtfCheck is set for the attempts that Erlang runs without the UTF-8
  // check, which can look back to the subject's start, see checkStart().
  static match(compiled, subject, runOpts = {}) {
    const anchored = $.#isAnchored(compiled, runOpts);
    const startPosition = runOpts.startPosition ?? 0;

    const checkStart = $.#effectiveCheckStart(compiled, subject, runOpts);

    // The scan flags and limits need match-time decisions a JS regexp can't
    // express, so runs with them take the interpreter route. A JS regexp also
    // can't be kept from looking back past a position. Without a risky length the
    // comparison is false.
    const needsInterpreter =
      checkStart > 0 ||
      subject.length >= compiled.startOptionSettings.riskyLength ||
      runOpts.matchLimit !== undefined ||
      runOpts.matchLimitRecursion !== undefined ||
      runOpts.notbol === true ||
      runOpts.noteol === true ||
      runOpts.notempty === true ||
      runOpts.notemptyAtStart === true;

    // A JS regexp can't start inside a character: lastIndex drops the fraction
    if (
      compiled.strategy === "native" &&
      !needsInterpreter &&
      !isTorn(startPosition)
    ) {
      const settings = compiled.startOptionSettings;

      if (
        neededCharacterPosition(settings, subject, startPosition, {
          hasLimit: false,
          isAnchored: anchored,
          isUnicode: compiled.opts.unicode === true,
        }) === null
      ) {
        return null;
      }

      const maxStartPosition =
        runOpts.firstline === true
          ? (runOpts.firstNewlinePosition ??
            $.#firstNewlinePosition(
              compiled.newlineType,
              subject,
              startPosition,
            ))
          : Infinity;

      const regexp = anchored ? $.#stickyRegexp(compiled) : compiled.regexp;

      let searchPosition = startPosition;

      regexp.lastIndex = searchPosition;

      let jsMatch = $.#execNative(regexp, subject);

      // Without \K on the native route the reported match start is also the
      // attempt start. A match found at a start that PCRE2 skips doesn't count,
      // so the search goes on after it.
      while (
        jsMatch &&
        $.#isSkippedStart(compiled, subject, startPosition, jsMatch.index)
      ) {
        searchPosition = jsMatch.index + 1;
        regexp.lastIndex = searchPosition;
        jsMatch = $.#execNative(regexp, subject);
      }

      if (jsMatch === null) {
        return $.#mayHaveGivenUp(compiled, subject, searchPosition, anchored)
          ? $.#matchByStart(
              compiled,
              subject,
              searchPosition,
              maxStartPosition,
              runOpts,
            )
          : null;
      }

      if (jsMatch !== undefined) {
        return jsMatch.index > maxStartPosition ||
          !$.#isFoundByServer(compiled, subject, jsMatch.index, anchored)
          ? null
          : $.#nativeResult(compiled, jsMatch);
      }
    }

    return $.#interpret(compiled, subject, runOpts, checkStart);
  }

  // Matches a compiled entry repeatedly with PCRE global scan semantics:
  // each attempt continues at the previous match end, and after an empty
  // match the same position is retried anchored with another empty match
  // rejected - a successful retry counts as an additional match, a failed
  // one advances the scan by one character (a CRLF pair when the newline
  // convention treats it as one newline, a surrogate pair in unicode mode).
  // With runOpts.stepsByByte it advances by one UTF-8 byte in unicode mode, so
  // the next attempt can start inside a character. Erlang does that when only a
  // UTF verb turns unicode mode on, without the unicode option. Copied on
  // purpose to match the server.
  // An empty match past the attempt's position is searched for again from its
  // own start first, and counts once when the same match comes back. Erlang compares
  // only the captures that the capture option selects, which runOpts.selectCaptures
  // returns for a match result. Without it all of them are compared.
  // Only the first attempt can't look back past the check start, see checkStart().
  // Returns an array of match results, empty when there is no match, or
  // {limitError} or {internalError} when an attempt returns one. An attempt can
  // exceed the default match limit too, see match().
  // Scan flags in runOpts apply to every attempt.
  static matchGlobal(compiled, subject, runOpts = {}) {
    const results = [];
    let isFirstAttempt = true;
    let position = runOpts.startPosition ?? 0;

    // With firstline, the first newline at or after an attempt position is
    // kept and looked up again only once an attempt starts past it. A kept
    // newline at or after the new position is still the first one, since
    // the earlier lookup found no newline before it.
    let firstNewlinePosition = -1;

    // One subject cache for all attempts, so the interpreter derives data
    // from the subject once per run instead of once per attempt
    const subjectCache = {graphemeSegments: null};

    const attemptOpts = (startPosition, extraOpts = {}) => {
      const opts = {
        ...runOpts,
        ...extraOpts,
        skipsUtfCheck: !isFirstAttempt,
        startPosition: startPosition,
        subjectCache: subjectCache,
      };

      if (runOpts.firstline === true) {
        if (firstNewlinePosition < startPosition) {
          firstNewlinePosition = $.#firstNewlinePosition(
            compiled.newlineType,
            subject,
            Math.ceil(startPosition),
          );
        }

        // Inside a character it's the byte's value that counts
        opts.firstNewlinePosition =
          isTorn(startPosition) &&
          NEWLINE_SINGLES[compiled.newlineType].includes(
            byteAt(subject, startPosition),
          )
            ? startPosition
            : firstNewlinePosition;
      }

      return opts;
    };

    // Without \K, \G and notemptyAtStart a search from the start of an empty
    // match finds the same match again. A native pattern has no \K, \G or
    // (*NOTEMPTY_ATSTART).
    const findsSameMatchAgain =
      compiled.strategy === "native" && runOpts.notemptyAtStart !== true;

    const selectCaptures =
      runOpts.selectCaptures ?? ((result) => result.captures);

    // The empty match that is searched for again from its own start
    let revisited = null;

    while (position <= subject.length) {
      const result = $.match(compiled, subject, attemptOpts(position));

      const isLimited =
        isFirstAttempt &&
        $.#effectiveCheckStart(compiled, subject, runOpts) > 0;

      isFirstAttempt = false;

      if (result === null) break;
      if ($.#isError(result)) return result;

      if (
        revisited === null ||
        !$.#isSameResult(result, revisited, selectCaptures)
      ) {
        results.push(result);
      }

      revisited = null;

      if (result.end > result.start) {
        position = result.end;
        continue;
      }

      // Erlang runs the anchored retry at the attempt's position, not at the start of
      // the empty match. When the two differ, the retry finds nothing new, as the attempt
      // had no match there either. But it can after an attempt that couldn't look back as
      // far as the retry can: (?<=(?<=ab)c)d|$ on "abcd" from 3 matches at 4 first, and
      // then the "d" at 3.
      if (result.start !== position && isLimited) {
        const retry = $.match(
          compiled,
          subject,
          attemptOpts(position, {anchored: true, notemptyAtStart: true}),
        );

        if (retry !== null) {
          if ($.#isError(retry)) return retry;

          if (!$.#isSameResult(retry, result, selectCaptures)) {
            results.push(retry);

            if (retry.end > retry.start) {
              position = $.#positionAfterRetry(
                compiled,
                subject,
                result.start,
                retry,
              );
            } else {
              if (result.start === subject.length) break;
              position = result.start;
            }

            continue;
          }
        }
      }

      if (result.start !== position && (isLimited || !findsSameMatchAgain)) {
        if (result.start === subject.length) break;

        position = result.start;
        revisited = result;
        continue;
      }

      // A limit exceeded in the retry is reported like any other, while
      // Erlang/OTP 29.2 crashes on it with a case clause error.
      const retry = $.match(
        compiled,
        subject,
        attemptOpts(result.start, {anchored: true, notemptyAtStart: true}),
      );

      if (retry !== null) {
        if ($.#isError(retry)) return retry;
        results.push(retry);
      }

      // With \K the retry can match empty past the start position
      position =
        retry === null || retry.end === retry.start
          ? result.start +
            $.#scanAdvance(
              compiled,
              subject,
              result.start,
              runOpts.stepsByByte === true,
            )
          : $.#positionAfterRetry(compiled, subject, result.start, retry);
    }

    return results;
  }

  // Applies a :re compile option to the accumulator and returns the option
  // kind: "anchored", "compile" (compile-only), "dual" (also a run option),
  // or "invalid".
  static parseCompileOption(option, acc) {
    if (Type.isAtom(option)) {
      const name = Type.atomToString(option);

      if (ENGINE_OPT_ATOMS.has(name)) {
        acc.engineOpts[name] = true;
        return "compile";
      }

      switch (name) {
        case "anchored":
          acc.anchored = true;

          // The compiler reads it too, and match() takes the run option instead
          acc.engineOpts.anchored = true;

          return "anchored";

        case "bsr_anycrlf":
          acc.engineOpts.bsr_anycrlf = true;
          return "dual";

        case "bsr_unicode":
          acc.engineOpts.bsr_anycrlf = false;
          return "dual";

        case "firstline":
          acc.firstline = true;
          return "compile";

        case "unicode":
          acc.unicodeOption = true;
          return "compile";

        default:
          return "invalid";
      }
    }

    if (
      Type.isTuple(option) &&
      Type.tupleSize(option) === 2 &&
      Type.isAtom(Type.tupleGet(option, 0)) &&
      Type.atomToString(Type.tupleGet(option, 0)) === "newline" &&
      Type.isAtom(Type.tupleGet(option, 1))
    ) {
      const newline = Type.atomToString(Type.tupleGet(option, 1));

      if (NEWLINE_TYPES.has(newline)) {
        acc.engineOpts.newline = newline;
        return "dual";
      }
    }

    return "invalid";
  }

  // Parses a boxed list of :re compile options into the accumulator that
  // parseCompileOption() fills, with export telling whether :export is one of
  // them. Returns null when it's not a proper list of valid compile options.
  static parseCompileOptions(options) {
    if (!Type.isProperList(options)) return null;

    const acc = {
      anchored: false,
      engineOpts: {},
      export: false,
      firstline: false,
      unicodeOption: false,
    };

    for (const option of Type.listItems(options)) {
      // Not in parseCompileOption(), since :re.run/3 takes the other compile
      // options but not this one
      if (Type.isAtom(option) && Type.atomToString(option) === "export") {
        acc.export = true;
        continue;
      }

      if ($.parseCompileOption(option, acc) === "invalid") return null;
    }

    return acc;
  }

  // Builds the boxed {:re_pattern, _, _, _, ref} tuple of a pattern registry
  // entry.
  static patternTuple(entry, ref) {
    const useCrlf = $.usesCrlf(entry.compiled.newlineType);

    return Type.tuple([
      Type.atom("re_pattern"),
      Type.integer(entry.captureCount),
      Type.integer(entry.unicodeOption ? 1 : 0),
      Type.integer(useCrlf ? 1 : 0),
      ref,
    ]);
  }

  // Hands the engine the runtime's classes its modules use, before its first use.
  static provideDeps(deps) {
    provideDeps(deps);
  }

  // Returns the offset map of a subject's unicode mode text. A binary subject
  // of CACHED_SUBJECT_MIN_BYTE_SIZE bytes and more keeps its map, so later
  // runs on it reuse the checkpoints laid down so far.
  static subjectOffsetMap(subject, text) {
    if (!Type.isBinary(subject)) return $.textOffsetMap(text);

    const byteLength = Bitstring.toBytes(subject).length;

    if (byteLength < CACHED_SUBJECT_MIN_BYTE_SIZE) {
      return new RegexOffsetMap(text, byteLength);
    }

    let offsetMap = $.#subjectOffsetMaps.get(subject);

    if (offsetMap === undefined) {
      offsetMap = new RegexOffsetMap(text, byteLength);
      $.#subjectOffsetMaps.set(subject, offsetMap);
    }

    return offsetMap;
  }

  // Returns the text a binary is matched or compiled as: decoded from UTF-8
  // in unicode mode, or null when it isn't valid UTF-8, and one char per byte
  // otherwise. The unicode mode text, and the byte mode text of an ASCII
  // binary, is the one the binary holds, so it's decoded at most once.
  // Binaries of CACHED_SUBJECT_MIN_BYTE_SIZE bytes and more also keep the
  // texts that would take another pass over the binary to get again.
  static textFromBinary(binary, unicode) {
    return unicode
      ? $.#utf8TextFromBinary(binary)
      : $.#latin1TextFromBinary(binary);
  }

  // Maps every byte to one JS char, so JS string indices are byte offsets
  // and matching is byte-faithful even for non-UTF-8 binaries.
  static textFromLatin1Bytes(bytes) {
    // ASCII bytes decode to the same chars, so the part before the first
    // byte above 0x7f decodes natively. There's no native Latin-1 decoder:
    // "latin1" in TextDecoder is windows-1252, which remaps 0x80-0x9f.
    const asciiLength = $.#asciiPrefixLength(bytes);
    let text = ERTS.utf8Decoder.decode(bytes.subarray(0, asciiLength));

    // Chunked to stay within the argument count limit of fromCharCode()
    for (let start = asciiLength; start < bytes.length; start += 4096) {
      text += String.fromCharCode.apply(
        null,
        bytes.subarray(start, start + 4096),
      );
    }

    return text;
  }

  // Returns the offset map of a text that isn't kept anywhere.
  static textOffsetMap(text) {
    return new RegexOffsetMap(text, null);
  }

  // Returns the text of a binary that isn't valid UTF-8, for a unicode mode run in
  // which the server doesn't check the whole subject, see checkStart(). Each valid
  // sequence is its character, and each other byte a stand-in: a lone low surrogate,
  // U+DC00 plus the byte, which no valid UTF-8 decodes to. A stand-in is a character of
  // its own that ., [^x] and \W match and no literal equals.
  //
  // Some results stay different from the server's, where a match looks back at the bad
  // bytes. The server decodes those without a check: it steps back over stray
  // continuation bytes as a part of the character before them, and trusts the length that
  // a lead byte gives, so it can read on into the valid text or past the subject's end:
  //
  // - In any attempt, the first one included, a multiline ^ with the any or anycrlf newline
  //   type can take the bad bytes before it for a newline. From 1, ^J on <<0xC0, ?J>>
  //   matches on the server and not here, and so does ^b on <<?\n, 0x80, ?b>> from 2.
  //
  // - In the later attempts of a global run, a lookbehind can see other characters. For
  //   (?<=(?<=(.))a)b| on <<?x, 0x80, "ab">> from 3, group 1 is {0, 2} on the server and
  //   {1, 1} here. A capture past the subject's end can't be copied, and the rest depends
  //   on what the group matches: with (\w) it's {0, 1} there.
  static textWithStandIns(binary) {
    return Bitstring.toJoinableText(binary);
  }

  // Returns true when the newline convention treats CR LF as one newline.
  static usesCrlf(newlineType) {
    return NEWLINE_PAIR_CONVENTIONS.has(newlineType);
  }

  // Returns how many bytes at the start are below 0x80.
  static #asciiPrefixLength(bytes) {
    for (let index = 0; index < bytes.length; index++) {
      if (bytes[index] > 0x7f) return index;
    }

    return bytes.length;
  }

  // Matches like the regexp, but where the pattern has no match at all, it matches
  // the end of the text and the last group takes part. So null can only mean that
  // the engine gave up. The group comes last to keep the numbers of the others.
  // It isn't used for every search, since it turns off the fast search for
  // a match start in JS engines. The outer group is there because a ^ is risky in
  // Safari next to a top-level alternation, see RegexTranslator.translate().
  static #checkRegexp(compiled) {
    compiled.regexpCheck ??= new RegExp(
      `(?:${compiled.regexp.source}|(?![^])())`,
      compiled.regexp.flags,
    );

    return compiled.regexpCheck;
  }

  // The CRC32 of :erlang.crc32/1, computed bit by bit, since a lookup table
  // would only make the bundle bigger.
  static #crc32(bytes) {
    let crc = -1;

    for (const byte of bytes) {
      crc ^= byte;

      for (let bit = 0; bit < 8; bit++) {
        crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0);
      }
    }

    return ~crc;
  }

  // Returns the check start of a match with the run options, or 0 when it can look back
  // to the subject's start or when the pattern can't look back past the check start
  // anyway. On the native route only a pattern that looks behind inside a lookbehind can:
  // a lookbehind outside of others starts at or after the start position and goes back by
  // the longest lookbehind at most.
  static #effectiveCheckStart(compiled, subject, runOpts) {
    const startPosition = runOpts.startPosition ?? 0;

    if (
      compiled.opts.unicode !== true ||
      startPosition === 0 ||
      runOpts.skipsUtfCheck === true ||
      (compiled.strategy === "native" &&
        !$.#patternData(compiled).looksBehindInLookbehind)
    ) {
      return 0;
    }

    return $.checkStart(compiled, subject, startPosition);
  }

  // Runs a JS regexp, returning undefined when the engine throws. V8 runs out of
  // stack on a repeated group in a text of millions of characters. The error is
  // not checked, since engines may name it differently. Safari's engine doesn't
  // throw but returns null, see #mayHaveGivenUp().
  static #execNative(regexp, subject) {
    try {
      return regexp.exec(subject);
    } catch {
      return undefined;
    }
  }

  // Returns the position where the first newline sequence at or after the
  // given position starts, or Infinity when there is none.
  static #firstNewlinePosition(newlineType, subject, fromPosition) {
    for (let position = fromPosition; position < subject.length; position++) {
      if (newlineLengthAt(newlineType, subject, position) > 0) return position;
    }

    return Infinity;
  }

  static #interpret(compiled, subject, runOpts, checkStart = 0) {
    return RegexInterpreter.match(compiled.ast, subject, {
      ...compiled.opts,
      anchored: runOpts.anchored === true,
      checkStart: checkStart,
      firstline: runOpts.firstline === true,
      groupMap: compiled.groupMap,
      matchLimit: runOpts.matchLimit,
      matchLimitRecursion: runOpts.matchLimitRecursion,
      notbol: runOpts.notbol === true,
      notempty: runOpts.notempty === true,
      notemptyAtStart: runOpts.notemptyAtStart === true,
      noteol: runOpts.noteol === true,
      patternData: $.#patternData(compiled),
      reportErrors: runOpts.reportErrors === true,
      startOptionSettings: compiled.startOptionSettings,
      startPosition: runOpts.startPosition ?? 0,
      subjectCache: runOpts.subjectCache,
    });
  }

  // A pattern that is anchored by itself can match only at the first start too, but the
  // native engine doesn't know it for one like (?:x|^){0}a(?:a|a)*b. Only a risky
  // pattern with a needed character and one with a verb have the mark, see
  // putNeededCharacter().
  static #isAnchored(compiled, runOpts) {
    return (
      runOpts.anchored === true ||
      compiled.startOptionSettings.anchored === true
    );
  }

  static #isError(result) {
    return result.limitError !== undefined || result.internalError === true;
  }

  // Returns true when the two match results and their selected captures have the
  // same spans.
  static #isSameResult(result1, result2, selectCaptures) {
    return (
      result1.start === result2.start &&
      result1.end === result2.end &&
      JSON.stringify(selectCaptures(result1)) ===
        JSON.stringify(selectCaptures(result2))
    );
  }

  static #isFoundByServer(compiled, subject, start, anchored) {
    return isFoundByServer(
      compiled.startOptionSettings,
      subject,
      start,
      anchored,
      compiled.opts.unicode === true,
    );
  }

  // Returns true in the browsers that run on Safari's engine, by the vendor name
  // it reports.
  static #isSafari() {
    return globalThis.navigator?.vendor === "Apple Computer, Inc.";
  }

  // Returns true when PCRE2 doesn't try the position in a search from the start
  // position.
  //
  // PCRE2 never starts inside a surrogate pair, but JS engines do when the
  // match can be empty there: /(?<!b)/gu on "b😀" also matches at 2, between
  // the two halves of the emoji.
  static #isSkippedStart(compiled, subject, startPosition, position) {
    return (
      position > startPosition &&
      (subject.codePointAt(position - 1) > 0xffff ||
        (compiled.startOptionSettings.skipsStartInsideCrlf &&
          isInsideCrlf(subject, position)))
    );
  }

  // One char per byte. An ASCII binary's text is the same in both modes, so
  // it's the one the binary holds.
  static #latin1TextFromBinary(binary) {
    const bytes = Bitstring.toBytes(binary);
    const heldText = Bitstring.cachedText(binary);

    // Every UTF-16 unit above ASCII takes more than one UTF-8 byte, so equal
    // lengths mean ASCII
    if (heldText !== null && heldText.length === bytes.length) return heldText;

    const isCached = bytes.length >= CACHED_SUBJECT_MIN_BYTE_SIZE;

    if (isCached) {
      const cachedText = $.#latin1Texts.get(binary);
      if (cachedText !== undefined) return cachedText;
    }

    if ($.#asciiPrefixLength(bytes) === bytes.length) {
      return Bitstring.toText(binary);
    }

    const text = $.textFromLatin1Bytes(bytes);
    if (isCached) $.#latin1Texts.set(binary, text);

    return text;
  }

  // Goes on with a search that the native engine gave up on, from the given
  // position. The engine's limits count the work over all starts of a search, so
  // each start is tried natively on its own, and only the ones that the engine
  // gives up on again take the interpreter. Running the whole search there could
  // take minutes. The interpreter gets no check start here, since a match with one
  // never runs natively.
  static #matchByStart(
    compiled,
    subject,
    fromPosition,
    maxStartPosition,
    runOpts,
  ) {
    const anchored = $.#isAnchored(compiled, runOpts);
    const regexp = $.#startRegexp(compiled);
    const startPosition = runOpts.startPosition ?? 0;

    const lastPosition = anchored
      ? fromPosition
      : Math.min(subject.length, maxStartPosition);

    for (let position = fromPosition; position <= lastPosition; position++) {
      if ($.#isSkippedStart(compiled, subject, startPosition, position)) {
        continue;
      }

      regexp.lastIndex = position;

      const jsMatch = $.#execNative(regexp, subject);

      if (jsMatch) {
        // The last group takes part only when the pattern has no match here
        if (jsMatch.at(-1) !== undefined) continue;

        return $.#isFoundByServer(compiled, subject, position, anchored)
          ? $.#nativeResult(compiled, jsMatch)
          : null;
      }

      const result = $.#interpret(compiled, subject, {
        ...runOpts,
        anchored: true,
        reportErrors: true,
        startPosition: position,
      });

      // PCRE2 stops the search at a start that exceeds a limit
      if (result?.limitError !== undefined && runOpts.reportErrors !== true) {
        return null;
      }

      if (result === null) continue;

      // The interpreter checked it as an anchored run, which has a lower limit
      return $.#isError(result) ||
        $.#isFoundByServer(compiled, subject, position, anchored)
        ? result
        : null;
    }

    return null;
  }

  // Returns true when the null of a native search from the position may mean that
  // the engine gave up instead of finding no match. Safari's engine, which all iOS
  // browsers use, does that when the search runs over its internal limits. Only
  // patterns with a repeated group do. The translated source is checked, not the
  // pattern, since the translator adds groups of its own, like the dot under the
  // crlf newline. An escaped parenthesis before a quantifier only costs a needless
  // check.
  //
  // An anchored search needs no check here: it has a single start, where
  // #matchByStart() tells the two apart.
  static #mayHaveGivenUp(compiled, subject, position, anchored) {
    if (!$.#isSafari() || !/\)[*+{]/.test(compiled.regexp.source)) return false;

    if (anchored) return true;

    const regexp = $.#checkRegexp(compiled);
    regexp.lastIndex = position;

    const jsMatch = $.#execNative(regexp, subject);

    return !jsMatch || jsMatch.at(-1) === undefined;
  }

  // Builds the match result, with PCRE2 group numbering, from a JS match. The
  // capture of a group with several copies is the one of the latest copy that
  // took part, see RegexTranslator.translate().
  static #nativeResult(compiled, jsMatch) {
    const captures = [null];

    for (let number = 1; number <= compiled.groupMap.count; number++) {
      let indices = jsMatch.indices[compiled.groupMapping.get(number)];

      for (const jsNumber of compiled.earlierCopies.get(number) ?? []) {
        indices ??= jsMatch.indices[jsNumber];
      }

      captures.push(
        indices === undefined ? null : {start: indices[0], end: indices[1]},
      );
    }

    return {
      start: jsMatch.indices[0][0],
      end: jsMatch.indices[0][1],
      captures: captures,
    };
  }

  // What the interpreter needs to know about the whole pattern, built on first
  // use. On the native route that's when a match reaches the interpreter, or starts
  // past the subject's start in unicode mode.
  static #patternData(compiled) {
    compiled.patternData ??= RegexInterpreter.buildPatternData(
      compiled.ast,
      compiled.opts,
    );

    return compiled.patternData;
  }

  // Returns the position where the global scan goes on after a non-empty retry
  // at the start of an empty match.
  //
  // Erlang adds the retry's length in bytes to the start of the empty match,
  // though with \K the retry can start later: |a\Kb on "ab" matches at 0, then
  // "b" at 1, and goes on from 1 instead of 2. Copied on purpose to match the
  // server.
  static #positionAfterRetry(compiled, subject, position, retry) {
    if (retry.start === position) return retry.end;

    const nextPosition = (current) =>
      compiled.opts.unicode === true
        ? nextBytePosition(subject, current)
        : current + 1;

    for (
      let current = retry.start;
      current < retry.end;
      current = nextPosition(current)
    ) {
      position = nextPosition(position);
    }

    return position;
  }

  // Returns how many UTF-16 units the global scan advances over the
  // character at the position, or over the byte inside a character. With
  // stepsByByte it's one byte in unicode mode also at the start of a character,
  // see matchGlobal().
  static #scanAdvance(compiled, subject, position, stepsByByte) {
    if (isTorn(position)) return nextBytePosition(subject, position) - position;

    const newlineLength = newlineLengthAt(
      compiled.newlineType,
      subject,
      position,
    );

    if (newlineLength === 2) return 2;

    // The end of the subject has no byte to step over
    if (compiled.opts.unicode !== true || position === subject.length) return 1;

    if (stepsByByte) return nextBytePosition(subject, position) - position;

    return subject.codePointAt(position) > 0xffff ? 2 : 1;
  }

  // Tries the pattern only at lastIndex. Where it has no match, the last group
  // takes part instead, so null can only mean that the engine gave up.
  static #startRegexp(compiled) {
    compiled.regexpStart ??= new RegExp(
      `${compiled.regexp.source}|()`,
      compiled.regexp.flags.replace("g", "y"),
    );

    return compiled.regexpStart;
  }

  // The y flag makes the match start exactly at lastIndex instead of
  // scanning forward from it. Built lazily, as most patterns are never
  // matched anchored.
  static #stickyRegexp(compiled) {
    if (compiled.regexpSticky === null) {
      compiled.regexpSticky = new RegExp(
        compiled.regexp.source,
        compiled.regexp.flags.replace("g", "y"),
      );
    }

    return compiled.regexpSticky;
  }

  static #textFromListCharData(list) {
    // What's left of the lists that are still open, the innermost last. The walk
    // doesn't recurse, as char data can nest deeper than the JS stack allows.
    const pending = [list];

    // The binaries since the first one that isn't valid UTF-8 on its own, as a
    // character can be split between binaries. They're joined only once, when an
    // integer or the end of the data comes after them.
    let splitBinaries = [];

    let text = "";

    // Returns false when the bitstring isn't a binary.
    const addBitstring = (bitstring) => {
      if (!Type.isBinary(bitstring)) return false;

      const bitstringText =
        splitBinaries.length === 0 ? Bitstring.wellFormedText(bitstring) : null;

      if (bitstringText === null) {
        splitBinaries.push(bitstring);
      } else {
        text += bitstringText;
      }

      return true;
    };

    // Returns false when the joined binaries aren't valid UTF-8.
    const joinSplitBinaries = () => {
      if (splitBinaries.length === 0) return true;

      const joinedText = Bitstring.wellFormedText(
        Bitstring.concat(splitBinaries),
      );

      if (joinedText === null) return false;

      splitBinaries = [];
      text += joinedText;

      return true;
    };

    while (pending.length > 0) {
      let rest = pending.pop();

      while (Type.isList(rest) && !Type.isEmptyList(rest)) {
        const item = Type.listHead(rest);
        rest = Type.listTail(rest);

        if (Type.isInteger(item)) {
          const codePoint = Type.integerToNumber(item);

          if (
            codePoint < 0 ||
            codePoint > 0x10ffff ||
            (codePoint >= 0xd800 && codePoint <= 0xdfff) ||
            !joinSplitBinaries()
          ) {
            return null;
          }

          text += String.fromCodePoint(codePoint);
        } else if (Type.isBitstring(item)) {
          if (!addBitstring(item)) return null;
        } else if (Type.isList(item)) {
          pending.push(rest);
          rest = item;
        } else {
          return null;
        }
      }

      // An improper list's tail is never a list, so only a binary is allowed there.
      if (!Type.isList(rest) && !addBitstring(rest)) return null;
    }

    return joinSplitBinaries() ? text : null;
  }

  // Decoded from UTF-8, or null when the binary isn't valid UTF-8.
  static #utf8TextFromBinary(binary) {
    if (Bitstring.toBytes(binary).length < CACHED_SUBJECT_MIN_BYTE_SIZE) {
      return Bitstring.wellFormedText(binary);
    }

    const cachedText = $.#utf8Texts.get(binary);

    // A text is a string or null, so undefined means none is cached yet
    if (cachedText !== undefined) return cachedText;

    const text = Bitstring.wellFormedText(binary);
    $.#utf8Texts.set(binary, text);

    return text;
  }
}

const $ = RegexEngine;
