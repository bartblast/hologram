"use strict";

import RegexAstEncoder from "./regex_ast_encoder.mjs";
import {Bitstring, ERTS, provideDeps, Type} from "./regex_deps.mjs";
import RegexParseError from "./regex_parse_error.mjs";
import RegexParser, {scanStartOptions} from "./regex_parser.mjs";
import {providePropertyNames} from "./regex_property_names.mjs";

// Compiles PCRE2 patterns given as source strings: parses them, reports their
// errors the way PCRE2 does, and hands the parsed patterns to the engine.
// Reaches the engine through ERTS.regex instead of importing its modules,
// because a script of the compiler's own would bundle them a second time.
export default class RegexCompiler {
  // Compiles a PCRE2 pattern source into a matchable entry, the engine's
  // compiled pattern with the source it was compiled from.
  // Returns {error: {message, position}} when the pattern is not valid
  // PCRE2 syntax.
  static compile(source, opts = {}) {
    try {
      return $.#compileValid(source, opts);
    } catch (error) {
      if (error instanceof RegexParseError) {
        return {error: {message: error.message, position: error.position}};
      }

      throw error;
    }
  }

  // Compiles a PCRE2 pattern from a binary: UTF-8 when opts.unicode is set
  // and latin-1 otherwise, switching to UTF-8 when the pattern enables UTF
  // mode with a start option verb. With UTF disabled it's always latin-1,
  // because parsing raises the disabled error before it reads any character
  // past the verbs, and that error beats invalid UTF-8. Error positions are
  // byte offsets.
  static compileBinary(binary, opts) {
    let effectiveOpts = opts;

    let source = ERTS.regex.textFromBinary(
      binary,
      opts.unicode === true && opts.never_utf !== true,
    );

    if (
      opts.unicode !== true &&
      opts.never_utf !== true &&
      $.hasUtfStartOption(source)
    ) {
      effectiveOpts = {...opts, unicode: true};
      source = ERTS.regex.textFromBinary(binary, true);
    }

    // Not valid UTF-8, so this returns PCRE2's error and its position. The
    // error of a LIMIT_ verb with a wrong value beats it.
    if (source === null) {
      const latin1Source = ERTS.regex.textFromBinary(binary, false);

      return $.#hasWrongLimit(latin1Source)
        ? $.compile(latin1Source, effectiveOpts)
        : $.decodeUtf8(Bitstring.toBytes(binary));
    }

    // In latin-1 source the JS string indices are byte offsets already
    return effectiveOpts.unicode === true
      ? $.compileText(source, effectiveOpts)
      : $.compile(source, effectiveOpts);
  }

  // Compiles a PCRE2 pattern from a JS string, converting error positions
  // from UTF-16 indices to UTF-8 byte offsets. Each unit of a position past
  // the end of the pattern counts as one byte. The part of a position above 32
  // bits isn't an index, see RegexParser's #checkLookbehind(), so it's kept.
  static compileText(text, opts) {
    const compiled = $.compile(text, opts);

    if (compiled.error) {
      const offsetMap = ERTS.regex.textOffsetMap(text);
      const position = compiled.error.position % 2 ** 32;
      const highPart = compiled.error.position - position;

      const byteOffset =
        position > text.length
          ? offsetMap.byteLength() + position - text.length
          : offsetMap.toByteOffset(position);

      return {
        error: {
          message: compiled.error.message,
          position: highPart + byteOffset,
        },
      };
    }

    return compiled;
  }

  // Decodes UTF-8 bytes to a JS string, validating with PCRE2 semantics.
  // Returns {text} on success and {error: {message, position}} on invalid
  // input, with the position at the first byte of the invalid character
  // and the message matching PCRE2's UTF-8 error texts.
  static decodeUtf8(bytes) {
    try {
      return {text: ERTS.utf8Decoder.decode(bytes)};
    } catch {
      // The native decoder rejects exactly what PCRE2 rejects, but reports
      // neither PCRE2's message nor the position
      return $.#utf8ErrorOf(bytes);
    }
  }

  // Writes a parsed pattern as the text RegexAstFormat reads.
  static encodeAst(ast) {
    return RegexAstEncoder.encode(ast);
  }

  // Builds the boxed {:re_exported_pattern, _, _, _, _} tuple of a compiled
  // pattern, with its parsed form as the code.
  //
  // WARNING: must build the same tuple as Hologram.Regex.to_client_pattern/1.
  static exportedPatternTuple(source, options, ast) {
    const code = Bitstring.fromText(
      `${ERTS.regex.CLIENT_CODE_PREFIX}${$.encodeAst(ast)}`,
    );

    return Type.tuple([
      Type.atom("re_exported_pattern"),
      ERTS.regex.clientHeader(code),
      source,
      options,
      code,
    ]);
  }

  // Reports whether the pattern source enables UTF mode with a (*UTF) or
  // (*UTF8) verb within the start-of-pattern option settings. Scans without
  // a full parse, because byte input must be rerouted to UTF-8 decoding
  // before the pattern is parsed. A LIMIT_ verb with a wrong value makes it
  // false, because PCRE2 reports that error before it validates the UTF-8.
  static hasUtfStartOption(source) {
    let hasUtf = false;

    for (const {name, errorPosition} of scanStartOptions(source)) {
      if (errorPosition !== undefined) return false;
      if (name === "UTF" || name === "UTF8") hasUtf = true;
    }

    return hasUtf;
  }

  // Hands the compiler the runtime's classes its modules use, before its first
  // use.
  static provideDeps(deps) {
    provideDeps(deps);
  }

  // Hands the compiler the names of the server's Unicode properties, before its
  // first use.
  static providePropertyNames(names) {
    providePropertyNames(names);
  }

  static #compileValid(source, opts) {
    const ast = RegexParser.parse(source, opts);

    return {...ERTS.regex.compileAst(ast, opts), source: source};
  }

  // Reports whether the start options have a LIMIT_ verb with a wrong value.
  static #hasWrongLimit(source) {
    for (const {errorPosition} of scanStartOptions(source)) {
      if (errorPosition !== undefined) return true;
    }

    return false;
  }

  static #utf8Error(detail, position) {
    return {error: {message: `UTF-8 error: ${detail}`, position: position}};
  }

  // Returns the PCRE2 UTF-8 error of bytes that aren't valid UTF-8, as
  // decodeUtf8() reports it.
  static #utf8ErrorOf(bytes) {
    const length = bytes.length;
    let index = 0;

    while (index < length) {
      const first = bytes[index];

      if (first < 0x80) {
        index++;
        continue;
      }

      if (first < 0xc0) {
        return $.#utf8Error("isolated byte with 0x80 bit set", index);
      }

      if (first >= 0xfe) {
        return $.#utf8Error("illegal byte (0xfe or 0xff)", index);
      }

      let additionalByteCount;

      if (first < 0xe0) additionalByteCount = 1;
      else if (first < 0xf0) additionalByteCount = 2;
      else if (first < 0xf8) additionalByteCount = 3;
      else if (first < 0xfc) additionalByteCount = 4;
      else additionalByteCount = 5;

      const remaining = length - index - 1;

      if (remaining < additionalByteCount) {
        const missing = additionalByteCount - remaining;
        const noun = missing === 1 ? "byte" : "bytes";
        return $.#utf8Error(`${missing} ${noun} missing at end`, index);
      }

      for (let offset = 1; offset <= additionalByteCount; offset++) {
        if ((bytes[index + offset] & 0xc0) !== 0x80) {
          return $.#utf8Error(`byte ${offset + 1} top bits not 0x80`, index);
        }
      }

      const second = bytes[index + 1];

      switch (additionalByteCount) {
        case 1:
          if ((first & 0x3e) === 0) {
            return $.#utf8Error("overlong 2-byte sequence", index);
          }
          break;

        case 2:
          if (first === 0xe0 && (second & 0x20) === 0) {
            return $.#utf8Error("overlong 3-byte sequence", index);
          }

          if (first === 0xed && second >= 0xa0) {
            return $.#utf8Error(
              "code points 0xd800-0xdfff are not defined",
              index,
            );
          }
          break;

        case 3:
          if (first === 0xf0 && (second & 0x30) === 0) {
            return $.#utf8Error("overlong 4-byte sequence", index);
          }

          if (first > 0xf4 || (first === 0xf4 && second > 0x8f)) {
            return $.#utf8Error(
              "code points greater than 0x10ffff are not defined",
              index,
            );
          }
          break;

        case 4:
          if (first === 0xf8 && (second & 0x38) === 0) {
            return $.#utf8Error("overlong 5-byte sequence", index);
          }
          return $.#utf8Error(
            "5-byte character is not allowed (RFC 3629)",
            index,
          );

        case 5:
          if (first === 0xfc && (second & 0x3c) === 0) {
            return $.#utf8Error("overlong 6-byte sequence", index);
          }
          return $.#utf8Error(
            "6-byte character is not allowed (RFC 3629)",
            index,
          );
      }

      index += additionalByteCount + 1;
    }

    // Unreachable as long as the native decoder rejects only what this scan
    // rejects
    throw new Error("UTF-8 bytes rejected by the native decoder are valid");
  }
}

const $ = RegexCompiler;
