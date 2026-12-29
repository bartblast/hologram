"use strict";

import Bitstring from "../bitstring.mjs";
import Erlang from "./erlang.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Re = {
  // Start compile/1
  "compile/1": (pattern) => {
    try {
      return Erlang_Re["compile/2"](pattern, Type.list());
    } catch (error) {
      if (HologramBoxedError.isError(error)) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "re", "compile", [pattern]);
      }

      throw error;
    }
  },
  // End compile/1
  // Deps: [:re.compile/2]

  // Start compile/2
  "compile/2": (pattern, options) => {
    const buildErrorTuple = (message, position) =>
      Type.tuple([Type.atom("error"), ERTS.regex.errorPair(message, position)]);

    const parsedOptions = ERTS.regex.parseCompileOptions(options);

    if (parsedOptions === null) {
      Interpreter.raiseBifError(
        "badarg",
        "re",
        "compile",
        [pattern, options],
        "erl_stdlib_errors",
        "badopt",
      );
    }

    const engineOpts = parsedOptions.engineOpts;
    let result;

    // The pattern as a binary, which is what an exported pattern holds
    let source;

    if (parsedOptions.unicodeOption) {
      engineOpts.unicode = true;

      // Stays null for a binary pattern
      let patternText = null;

      if (Type.isBitstring(pattern)) {
        if (!Type.isBinary(pattern)) {
          Interpreter.raiseBifError("badarg", "re", "compile", [
            pattern,
            options,
          ]);
        }
      } else {
        patternText = ERTS.regex.charDataToText(pattern);

        // The server raise carries no error_info here - the frame comes
        // from OTP's ucompile wrapper, not from a BIF.
        if (patternText === null) {
          Interpreter.raiseBifError(
            "badarg",
            "re",
            "compile",
            [pattern, options],
            null,
          );
        }
      }

      if (patternText === null) {
        source = pattern;
        result = ERTS.regexCompiler.compileBinary(source, engineOpts);
      } else {
        source = Type.bitstring(patternText);
        result = ERTS.regexCompiler.compileText(patternText, engineOpts);
      }
    } else {
      try {
        source = Erlang["iolist_to_binary/1"](pattern);
      } catch (error) {
        if (HologramBoxedError.isError(error)) {
          // Re-raise with this function's own identity - the BEAM reports
          // the BIF's frame, not the conversion's.
          Interpreter.raiseBifError("badarg", "re", "compile", [
            pattern,
            options,
          ]);
        }

        throw error;
      }

      result = ERTS.regexCompiler.compileBinary(source, engineOpts);
    }

    if (result.error) {
      return buildErrorTuple(result.error.message, result.error.position);
    }

    if (parsedOptions.export) {
      return Type.tuple([
        Type.atom("ok"),
        ERTS.regexCompiler.exportedPatternTuple(source, options, result.ast),
      ]);
    }

    const entry = ERTS.regex.buildEntry(parsedOptions, result);
    const ref = Erlang["make_ref/0"]();

    ERTS.regexPatternRegistry.put(ref, entry);

    return Type.tuple([Type.atom("ok"), ERTS.regex.patternTuple(entry, ref)]);
  },
  // End compile/2
  // Deps: [:erlang.iolist_to_binary/1, :erlang.make_ref/0]

  // Start import/1
  "import/1": (exportedPattern) => {
    const raiseNotExported = () => {
      Interpreter.raiseBifError("badarg", "re", "import", [exportedPattern]);
    };

    const hasPrefix = (binary, prefix) => {
      if (!Type.isBinary(binary)) return false;

      const bytes = Bitstring.toBytes(binary);

      if (bytes.length < prefix.length) return false;

      return [...prefix].every(
        (char, index) => bytes[index] === char.charCodeAt(0),
      );
    };

    if (!Type.isRecordTuple(exportedPattern, "re_exported_pattern", 5)) {
      raiseNotExported();
    }

    const [_tag, header, source, options, code] =
      Type.tupleToArray(exportedPattern);

    // Both forms of an exported pattern have a header of this size that starts
    // with these magic bytes
    if (!hasPrefix(header, "re-PCRE2") || Bitstring.byteCount(header) < 14) {
      raiseNotExported();
    }

    if (!Type.isProperList(options)) raiseNotExported();

    // Registers the entry under a fresh ref, since the server imports a new
    // pattern on each call too.
    const registerEntry = (entry) => {
      const ref = Erlang["make_ref/0"]();

      ERTS.regexPatternRegistry.put(ref, entry);

      return ERTS.regex.patternTuple(entry, ref);
    };

    // An earlier import of the same pattern is reused. The key leaves out the
    // header and the code, and different terms can share a map key, so the
    // whole pattern is compared as well.
    const key = ERTS.regexPatternRegistry.importKey(source, options);
    const imported = ERTS.regexPatternRegistry.getImport(key);

    if (
      imported !== null &&
      Interpreter.isStrictlyEqual(imported.exportedPattern, exportedPattern)
    ) {
      return registerEntry(imported.entry);
    }

    const headerBytes = Bitstring.toBytes(header);

    // The client's own form. Byte 12 is the version of the header, which is never
    // zero on a server.
    const isClientForm = headerBytes[12] === 0 && headerBytes[13] === 0;

    // Every supported server writes this version
    const isServerForm = headerBytes[12] === 1;

    // The header holds a checksum of the code. With any other version neither is
    // looked at, as on the server.
    if (
      (isClientForm || isServerForm) &&
      (!Type.isBinary(code) || !ERTS.regex.checksumMatches(header, code))
    ) {
      raiseNotExported();
    }

    let entry;

    if (isClientForm && hasPrefix(code, ERTS.regex.CLIENT_CODE_PREFIX)) {
      // The code is the parsed pattern, in the format this client reads
      const codeText = Bitstring.wellFormedText(code);

      if (codeText === null) raiseNotExported();

      let parsed;

      try {
        parsed = JSON.parse(
          codeText.slice(ERTS.regex.CLIENT_CODE_PREFIX.length),
        );
      } catch {
        raiseNotExported();
      }

      entry = ERTS.regex.entryFromParsed(options, parsed);
    } else {
      // A server's form, whose code only PCRE2 can read, or the client's form
      // of another version, so the pattern is compiled from its source, as the
      // server does with a code it can't read. This calls the compiler itself,
      // not compile/2, so that importing a static regex doesn't make a page
      // load it.
      entry = ERTS.regex.entryFromSource(options, source);
    }

    // Only a tampered pattern fails here, since the exported one has already
    // compiled
    if (entry === null) raiseNotExported();

    ERTS.regexPatternRegistry.putImport(key, {entry, exportedPattern});

    return registerEntry(entry);
  },
  // End import/1
  // Deps: [:erlang.make_ref/0]

  // Start inspect/2
  "inspect/2": (compiledPattern, item) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "re", "inspect", [
        compiledPattern,
        item,
      ]);
    };

    const registryEntry =
      ERTS.regexPatternRegistry.lookupByTerm(compiledPattern);

    if (registryEntry === null) {
      raiseBadarg();
    }

    if (!Interpreter.isStrictlyEqual(item, Type.atom("namelist"))) {
      raiseBadarg();
    }

    // PCRE2 stores the name table sorted by the byte order of the names
    const names = [...registryEntry.compiled.groupMap.names.keys()].sort(
      ERTS.regex.compareByUtf8Bytes,
    );

    return Type.tuple([
      Type.atom("namelist"),
      Type.list(names.map((name) => Type.bitstring(name))),
    ]);
  },
  // End inspect/2
  // Deps: []

  // Start run/2
  "run/2": (subject, pattern) => {
    try {
      return Erlang_Re["run/3"](subject, pattern, Type.list());
    } catch (error) {
      // Errors with error_info re-raise with this function's own identity -
      // the BEAM reports the called BIF's frame with the caller's args.
      // Char data conversion failures without error_info pass through
      // unchanged: on the server they raise from OTP's urun wrapper, which
      // keeps the run/3 frame with the defaulted options.
      if (HologramBoxedError.isError(error) && error.stacktrace[0]?.errorInfo) {
        Interpreter.raiseBifError("badarg", "re", "run", [subject, pattern]);
      }

      throw error;
    }
  },
  // End run/2
  // Deps: [:re.run/3]

  // Start run/3
  "run/3": (subject, pattern, options) => {
    const CAPTURE_KIND_ATOMS = new Set([
      "all",
      "all_but_first",
      "all_names",
      "first",
      "none",
    ]);

    const CAPTURE_TYPE_ATOMS = new Set(["binary", "index", "list"]);

    // Limit tuple option tags mapped to engine run option names.
    const LIMIT_TUPLE_KEYS = {
      match_limit: "matchLimit",
      match_limit_recursion: "matchLimitRecursion",
    };

    // Group indices, offsets and match limits are limited to the positive
    // range of a 32-bit integer.
    const MAX_INT32 = 2_147_483_647n;

    // Scan flag option atoms mapped to engine run option names.
    const RUN_FLAG_KEYS = {
      notbol: "notbol",
      noteol: "noteol",
      notempty: "notempty",
      notempty_atstart: "notemptyAtStart",
    };

    const isBoundedInteger = (term) => {
      if (!Type.isInteger(term)) return false;

      const value = Type.integerToBigInt(term);

      return value >= 0n && value <= MAX_INT32;
    };

    const buildCompileErrorTuple = (message, position) =>
      Type.tuple([
        Type.atom("error"),
        Type.tuple([
          Type.atom("compile"),
          ERTS.regex.errorPair(message, position),
        ]),
      ]);

    // The server reads a group name as bytes, up to the first zero byte. Returns
    // null when the bytes aren't valid UTF-8, which can't match any group name.
    const groupNameFromBinary = (binary) => {
      const bytes = Bitstring.toBytes(binary);
      const zeroIndex = bytes.indexOf(0);

      return Bitstring.wellFormedText(
        zeroIndex === -1
          ? binary
          : Bitstring.fromBytes(bytes.slice(0, zeroIndex)),
      );
    };

    // The server reads a group name given as a list as iodata, not as char data
    const groupNameFromList = (list) => {
      if (Type.isEmptyList(list)) raiseArgumentError();

      let binary;

      try {
        binary = Erlang["iolist_to_binary/1"](list);
      } catch (error) {
        if (HologramBoxedError.isError(error)) raiseArgumentError();

        throw error;
      }

      return groupNameFromBinary(binary);
    };

    // Validates the capture option, except the elements of a capture list, and
    // returns the capture kind and type.
    const parseCaptureSpec = () => {
      let captureKind = "all";
      let captureType = "index";

      if (captureOption !== null) {
        if (Type.tupleSize(captureOption) === 3) {
          const typeTerm = Type.tupleGet(captureOption, 2);

          if (
            !Type.isAtom(typeTerm) ||
            !CAPTURE_TYPE_ATOMS.has(Type.atomToString(typeTerm))
          ) {
            raiseArgumentError();
          }

          captureType = Type.atomToString(typeTerm);
        } else if (isGlobal || usesUnicodeWrapper()) {
          // OTP's wrappers in re.erl keep the type an earlier capture option
          // gave, while the BIF looks at the last capture option alone. A bad
          // type kept this way counts as index.
          captureType =
            givenCaptureType !== null &&
            Type.isAtom(givenCaptureType) &&
            CAPTURE_TYPE_ATOMS.has(Type.atomToString(givenCaptureType))
              ? Type.atomToString(givenCaptureType)
              : "index";
        }

        const valueSpec = Type.tupleGet(captureOption, 1);

        if (
          Type.isAtom(valueSpec) &&
          CAPTURE_KIND_ATOMS.has(Type.atomToString(valueSpec))
        ) {
          captureKind = Type.atomToString(valueSpec);
        } else if (Type.isList(valueSpec)) {
          captureKind = "explicit";
        } else {
          raiseArgumentError();
        }
      }

      return {captureKind, captureType};
    };

    // Validates the elements of a capture list and returns the group each one
    // names.
    const parseCaptureTargets = () => {
      const valueSpec = Type.tupleGet(captureOption, 1);

      if (!Type.isProperList(valueSpec)) raiseArgumentError();

      return Array.from(Type.listItems(valueSpec), (element) => {
        if (Type.isInteger(element)) {
          const number = Type.integerToBigInt(element);

          if (number < 0n || number > MAX_INT32) {
            raiseArgumentError();
          }

          return {number: Type.integerToNumber(element)};
        }

        if (Type.isAtom(element)) {
          const binary = Type.bitstring(Type.atomToString(element));

          return {name: groupNameFromBinary(binary)};
        }

        if (Type.isBitstring(element)) {
          if (!Type.isBinary(element)) raiseArgumentError();

          // An invalid UTF-8 name can't match any group name, which makes
          // it an unset capture rather than an error
          return {name: groupNameFromBinary(element)};
        }

        if (Type.isList(element)) {
          return {name: groupNameFromList(element)};
        }

        raiseArgumentError();
      });
    };

    // Tells whether the last newline or bsr option given differs from what the
    // pattern was compiled with, where a verb beats the compile option.
    const newlineOrBsrChanged = (compiled) => {
      const {bsr_anycrlf: bsrAnycrlf, newline} = acc.engineOpts;

      const compiledBsrAnycrlf =
        compiled.startOptionSettings.bsr_anycrlf ??
        compiled.opts.bsr_anycrlf ??
        false;

      return (
        (newline !== undefined && newline !== compiled.newlineType) ||
        (bsrAnycrlf !== undefined && bsrAnycrlf !== compiledBsrAnycrlf)
      );
    };

    // Parses the :re.run options list. Later occurrences win for the capture,
    // offset and limit options. givenCaptureType is the type term of the last
    // capture option that has one. optionsValid turns false on the first invalid
    // option.
    const parseRunOptions = () => {
      const acc = {
        anchored: false,
        engineOpts: {},
        firstline: false,
        unicodeOption: false,
      };

      const runFlags = {
        notbol: false,
        noteol: false,
        notempty: false,
        notemptyAtStart: false,
      };

      let captureOption = null;
      let compileOnlyOptionUsed = false;
      let givenCaptureType = null;
      let isGlobal = false;

      const limitOptions = {
        matchLimit: undefined,
        matchLimitRecursion: undefined,
      };

      let offsetOption = null;
      let optionsValid = Type.isProperList(options);
      let reportErrors = false;

      if (optionsValid) {
        for (const option of Type.listItems(options)) {
          const atomName = Type.isAtom(option)
            ? Type.atomToString(option)
            : null;

          if (atomName === "global") {
            isGlobal = true;
            continue;
          }

          if (atomName !== null && Object.hasOwn(RUN_FLAG_KEYS, atomName)) {
            runFlags[RUN_FLAG_KEYS[atomName]] = true;
            continue;
          }

          const tupleSize = Type.isTuple(option)
            ? Type.tupleSize(option)
            : null;

          const isCapture =
            (tupleSize === 2 || tupleSize === 3) &&
            Interpreter.isStrictlyEqual(
              Type.tupleGet(option, 0),
              Type.atom("capture"),
            );

          // The last capture option wins
          if (isCapture) {
            captureOption = option;

            if (tupleSize === 3) givenCaptureType = Type.tupleGet(option, 2);

            continue;
          }

          const isOffset =
            tupleSize === 2 &&
            Interpreter.isStrictlyEqual(
              Type.tupleGet(option, 0),
              Type.atom("offset"),
            );

          if (isOffset) {
            const value = Type.tupleGet(option, 1);

            if (!isBoundedInteger(value)) {
              optionsValid = false;
              break;
            }

            // The last offset option wins
            offsetOption = Type.integerToNumber(value);
            continue;
          }

          const limitTag = tupleSize === 2 ? Type.tupleGet(option, 0) : null;

          const isLimit =
            limitTag !== null &&
            Type.isAtom(limitTag) &&
            Object.hasOwn(LIMIT_TUPLE_KEYS, Type.atomToString(limitTag));

          if (isLimit) {
            const value = Type.tupleGet(option, 1);

            if (!isBoundedInteger(value)) {
              optionsValid = false;
              break;
            }

            // The last limit option of each kind wins
            limitOptions[LIMIT_TUPLE_KEYS[Type.atomToString(limitTag)]] =
              Type.integerToNumber(value);

            continue;
          }

          if (atomName === "report_errors") {
            reportErrors = true;
            continue;
          }

          switch (ERTS.regex.parseCompileOption(option, acc)) {
            case "compile":
              compileOnlyOptionUsed = true;
              break;

            case "invalid":
              optionsValid = false;
              break;
          }

          if (!optionsValid) break;
        }
      }

      return {
        acc,
        captureOption,
        compileOnlyOptionUsed,
        givenCaptureType,
        isGlobal,
        limitOptions,
        offsetOption,
        optionsValid,
        reportErrors,
        runFlags,
      };
    };

    // Every raise goes through here. The formatter recomputes the per-argument
    // bullets from the frame args, like the server's must_be_iodata and
    // must_be_regexp probes do. A raise without error_info gets no bullets, so
    // its message is the plain "argument error".
    const raiseArgumentError = () => {
      Interpreter.raiseBifError(
        "badarg",
        "re",
        "run",
        [subject, pattern, options],
        raisesFromWrapper() ? null : "erl_stdlib_errors",
        optionsValid ? null : "badopt",
      );
    };

    // Tells whether the server raises from one of OTP's wrappers in re.erl,
    // which drop the error_info, and not from the BIF. The BIF checks the
    // options first. It hands the call over to urun before a raw pattern
    // compiles, and a global run to grun after that.
    const raisesFromWrapper = () => {
      if (!optionsValid) return false;

      // The BIF itself rejects compile options given with a compiled pattern.
      // It rejects a changed newline or bsr option only at the match, which a
      // global run does from the wrapper.
      if (
        registryEntry !== null &&
        (compileOnlyOptionUsed || acc.unicodeOption)
      ) {
        return false;
      }

      return usesUnicodeWrapper() || (isGlobal && entry !== null);
    };

    // Resolves the offset option to a JS string start position. The offset
    // is a byte offset into the subject. An offset inside a character
    // raises, and an offset beyond the subject raises in a non-global run
    // while a global run returns null, which reports no match found.
    const resolveStartPosition = () => {
      let offsetBeyondSubject = false;
      let startPosition = 0;

      if (offsetOption !== null) {
        if (entry.unicode) {
          const offsetMap = subjectOffsetMap();
          startPosition = offsetMap.toIndex(offsetOption);

          if (offsetMap.toByteOffset(startPosition) !== offsetOption) {
            if (offsetOption > offsetMap.byteLength()) {
              offsetBeyondSubject = true;
            } else {
              raiseArgumentError();
            }
          }
        } else {
          // In byte mode JS string indices are byte offsets already
          offsetBeyondSubject = offsetOption > subjectText.length;
          startPosition = offsetOption;
        }

        if (offsetBeyondSubject) {
          if (isGlobal) return null;

          raiseArgumentError();
        }
      }

      return startPosition;
    };

    // Returns the captures of a match result that the capture spec selects, each
    // {start, end} in JS string indices, or null when the group is unset or doesn't exist
    const selectCaptures = (matchResult) => {
      const groupMap = entry.compiled.groupMap;

      const captureForNumber = (number) => {
        if (number === 0) {
          return {start: matchResult.start, end: matchResult.end};
        }

        if (number > groupMap.count) return null;

        return matchResult.captures[number];
      };

      // With dupnames a name maps to multiple group numbers, of which the
      // first set one wins
      const captureForName = (name) => {
        const numbers = groupMap.names.get(name);

        if (numbers === undefined) return null;

        for (const number of numbers) {
          const capture = captureForNumber(number);
          if (capture !== null) return capture;
        }

        return null;
      };

      const captureForTarget = (target) =>
        "number" in target
          ? captureForNumber(target.number)
          : captureForName(target.name);

      switch (captureKind) {
        case "all":
        case "all_but_first": {
          const captures = [];

          for (
            let number = captureKind === "all" ? 0 : 1;
            number <= groupMap.count;
            number++
          ) {
            captures.push(captureForNumber(number));
          }

          // Trailing unset groups are not reported
          while (
            captures.length > 0 &&
            captures[captures.length - 1] === null
          ) {
            captures.pop();
          }

          return captures;
        }

        case "all_names":
          return sortedNames.map(captureForName);

        case "explicit":
          return captureTargets.map(captureForTarget);

        case "first":
          return [captureForNumber(0)];

        case "none":
          return [];
      }
    };

    // Shapes match results into the :re.run return term, applying the
    // capture spec.
    const shapeMatchResults = (matchResults) => {
      const groupMap = entry.compiled.groupMap;

      // The none spec, an empty capture list and all_names without named
      // groups yield a bare :match
      if (
        captureKind === "none" ||
        (captureKind === "explicit" && captureTargets.length === 0) ||
        (captureKind === "all_names" && groupMap.names.size === 0)
      ) {
        return Type.atom("match");
      }

      // In byte mode JS string indices are byte offsets already
      const toByteOffset = entry.unicode
        ? (index) => subjectOffsetMap().toByteOffset(index)
        : (index) => index;

      // In unicode mode \C can make a capture start or stop inside a
      // character, which gives the position a fraction
      const isTorn = (index) => index % 1 !== 0;

      // The text can't give a part of a character, or the bytes of a stand-in
      const needsBytes = (capture) =>
        hasStandIns || isTorn(capture.start) || isTorn(capture.end);

      const binaryBetween = (start, end) =>
        Bitstring.fromBytes(
          Bitstring.toBytes(subjectUtf8Binary()).slice(
            toByteOffset(start),
            toByteOffset(end),
          ),
        );

      const charsFromText = (text) =>
        Type.list([...text].map((char) => Type.integer(char.codePointAt(0))));

      // The server gives a list capture through :unicode.characters_to_list/1,
      // which returns a tuple with the rest when the bytes aren't valid UTF-8:
      // {:incomplete, chars, rest} when they only end too early, and
      // {:error, chars, rest} otherwise.
      const charsFromBinary = (binary) => {
        const [firstRun] = Bitstring.toUtf8Runs(binary);
        const validText = typeof firstRun === "string" ? firstRun : "";
        const chars = charsFromText(validText);

        const rest = Bitstring.toBytes(binary).slice(
          Bitstring.calculateTextByteCount(validText),
        );

        if (rest.length === 0) return chars;

        // The number of 1 bits a byte starts with is the length of the sequence it
        // leads. This function of the server takes C0, C1 and F5 to F7 as lead bytes
        // too, which Bitstring.getUtf8SequenceLength() doesn't.
        const sequenceLength = Math.clz32(~(rest[0] << 24));

        const isIncomplete =
          sequenceLength <= 4 &&
          rest.length < sequenceLength &&
          rest.subarray(1).every((byte) => (byte & 0xc0) === 0x80);

        return Type.tuple([
          Type.atom(isIncomplete ? "incomplete" : "error"),
          chars,
          Bitstring.fromBytes(rest),
        ]);
      };

      const buildValue = (capture) => {
        // After \C a group can end before its own start, like in PCRE2. The server
        // gives such a span, but fails to take the text of a negative length out of the subject.
        if (
          captureType !== "index" &&
          capture !== null &&
          capture.end < capture.start
        ) {
          // Without the unicode option the server reads a list capture with
          // binary_to_list/3, which raises badarg
          if (captureType === "list" && !entry.unicodeOption) {
            raiseArgumentError();
          }

          Interpreter.raiseMatchError(subjectUtf8Binary());
        }

        switch (captureType) {
          case "binary": {
            if (capture === null) return Type.bitstring("");

            if (needsBytes(capture)) {
              return binaryBetween(capture.start, capture.end);
            }

            if (entry.unicode) {
              return Type.bitstring(
                subjectText.slice(capture.start, capture.end),
              );
            }

            if (capture.start === 0 && capture.end === subjectText.length) {
              return subjectBinary;
            }

            // In byte mode a capture of a binary subject shares its bytes,
            // like a sub-binary. The binary built from an iolist subject
            // usually lives only for this run, so its captures get their own
            // copy.
            const bytes = Type.isBinary(subject)
              ? Bitstring.toBytes(subjectBinary).subarray(
                  capture.start,
                  capture.end,
                )
              : Bitstring.toBytes(subjectBinary).slice(
                  capture.start,
                  capture.end,
                );

            return Bitstring.fromBytes(bytes);
          }

          case "index": {
            if (capture === null) {
              return Type.tuple([Type.integer(-1), Type.integer(0)]);
            }

            const start = toByteOffset(capture.start);
            const length = toByteOffset(capture.end) - start;

            return Type.tuple([Type.integer(start), Type.integer(length)]);
          }

          case "list": {
            if (capture === null || capture.end === capture.start) {
              return Type.list();
            }

            // The server gives characters only with the unicode option, not
            // when a UTF verb alone turns unicode mode on
            if (entry.unicode && !entry.unicodeOption) {
              const bytes = Bitstring.toBytes(subjectUtf8Binary()).slice(
                toByteOffset(capture.start),
                toByteOffset(capture.end),
              );

              return Type.list(Array.from(bytes, (byte) => Type.integer(byte)));
            }

            return needsBytes(capture)
              ? charsFromBinary(binaryBetween(capture.start, capture.end))
              : charsFromText(subjectText.slice(capture.start, capture.end));
          }
        }
      };

      // Returns the boxed capture list of a single match result
      const shapeMatch = (matchResult) =>
        Type.list(selectCaptures(matchResult).map(buildValue));

      const captured = isGlobal
        ? Type.list(matchResults.map(shapeMatch))
        : shapeMatch(matchResults[0]);

      return Type.tuple([Type.atom("match"), captured]);
    };

    // Converts the subject char data to text, a binary subject through the
    // engine's kept texts.
    const subjectCharDataToText = () =>
      Type.isBinary(subject)
        ? ERTS.regex.textFromBinary(subject, true)
        : ERTS.regex.charDataToText(subject);

    // Tells whether the server runs the call through OTP's urun wrapper, which
    // converts the char data that isn't a bitstring, and returns the captures as
    // lists in a run that isn't global. A UTF verb in the pattern doesn't count
    // as unicode mode here.
    const usesUnicodeWrapper = () => {
      const capturesLists =
        captureOption !== null &&
        Type.tupleSize(captureOption) === 3 &&
        Interpreter.isStrictlyEqual(
          Type.tupleGet(captureOption, 2),
          Type.atom("list"),
        );

      const subjectNeedsWrapper =
        !Type.isBitstring(subject) || (capturesLists && !isGlobal);

      if (registryEntry !== null) {
        return registryEntry.unicodeOption && subjectNeedsWrapper;
      }

      return (
        acc.unicodeOption &&
        (Type.isList(pattern) ||
          (Type.isBitstring(pattern) && subjectNeedsWrapper))
      );
    };

    // The offset map of the subject's unicode mode text, made on first use
    let offsetMapOfSubject = null;

    const subjectOffsetMap = () => {
      if (offsetMapOfSubject === null) {
        offsetMapOfSubject = ERTS.regex.subjectOffsetMap(subject, subjectText);
      }

      return offsetMapOfSubject;
    };

    // The binary that the server matches, made on first use when the subject is char data.
    // It's not made from the text when there's a binary already, since a text with
    // stand-ins doesn't give the bytes back.
    let utf8BinaryOfSubject = null;

    const subjectUtf8Binary = () => {
      utf8BinaryOfSubject ??=
        subjectBinary ??
        (Type.isBinary(subject) ? subject : Type.bitstring(subjectText));

      return utf8BinaryOfSubject;
    };

    // --- Options ---

    const {
      acc,
      captureOption,
      compileOnlyOptionUsed,
      givenCaptureType,
      isGlobal,
      limitOptions,
      offsetOption,
      optionsValid,
      reportErrors,
      runFlags,
    } = parseRunOptions();

    // --- Pattern (validation phase) ---

    const registryEntry = ERTS.regexPatternRegistry.lookupByTerm(pattern);

    let entry = null;
    let patternInvalid = false;
    let patternRaisesArgumentError = false;

    if (registryEntry !== null) {
      entry = registryEntry;
    } else if (acc.unicodeOption) {
      // In unicode mode only the pattern term shape is validated here.
      // The pattern resolves later, as char data conversion failures raise
      // from the resolution phase instead of contributing a bullet.
      if (!Type.isBinary(pattern) && !Type.isList(pattern)) {
        patternInvalid = true;
      }
    } else {
      // In byte mode the pattern resolves during validation
      let patternBinary = null;

      try {
        patternBinary = Erlang["iolist_to_binary/1"](pattern);
      } catch {
        patternInvalid = true;
      }

      if (patternBinary !== null) {
        const result = ERTS.regexCompiler.compileBinary(
          patternBinary,
          acc.engineOpts,
        );

        if (result.error) {
          // The compile error beats the subject, capture spec and offset
          // errors, but not an invalid option
          if (reportErrors && optionsValid) {
            return buildCompileErrorTuple(
              result.error.message,
              result.error.position,
            );
          }

          if (
            result.error.message === "using UTF is disabled by the application"
          ) {
            patternRaisesArgumentError = true;
          } else {
            patternInvalid = true;
          }
        } else {
          entry = ERTS.regex.buildEntry(acc, result);
        }
      }
    }

    // --- Subject (validation phase) ---

    // The subject is iodata unless it is consumed as char data, which happens
    // with the unicode option, given here or when the pattern was compiled.
    // A UTF verb in the pattern doesn't count: the subject's bytes are then
    // decoded as UTF-8.
    const byteModeSubject =
      !acc.unicodeOption &&
      !(registryEntry !== null && registryEntry.unicodeOption);

    let subjectBinary = null;
    let subjectInvalid = false;

    if (byteModeSubject) {
      try {
        subjectBinary = Erlang["iolist_to_binary/1"](subject);
      } catch {
        subjectInvalid = true;
      }
    }

    // --- Combined validation errors ---

    if (subjectInvalid || patternInvalid || !optionsValid) raiseArgumentError();

    if (patternRaisesArgumentError) raiseArgumentError();

    // Compile options don't apply to an already compiled pattern. The newline
    // and bsr options are allowed when they don't change what the pattern was
    // compiled with, which a global run checks later, at the match.
    if (
      registryEntry !== null &&
      (compileOnlyOptionUsed ||
        acc.unicodeOption ||
        (!isGlobal && newlineOrBsrChanged(registryEntry.compiled)))
    ) {
      raiseArgumentError();
    }

    // --- Pattern (unicode resolution phase) ---

    let subjectText = null;

    if (entry === null) {
      acc.engineOpts.unicode = true;

      // The wrapper converts the subject before the pattern compiles. Without
      // the wrapper the pattern compiles first.
      if (usesUnicodeWrapper()) {
        subjectText = subjectCharDataToText();

        if (subjectText === null) raiseArgumentError();
      }

      let result;

      if (Type.isBinary(pattern)) {
        // Invalid UTF-8 in a binary pattern is a compile error, not a
        // conversion failure
        result = ERTS.regexCompiler.compileBinary(pattern, acc.engineOpts);
      } else {
        const patternText = ERTS.regex.charDataToText(pattern);

        if (patternText === null) raiseArgumentError();

        result = ERTS.regexCompiler.compileText(patternText, acc.engineOpts);
      }

      if (result.error) {
        if (reportErrors) {
          return buildCompileErrorTuple(
            result.error.message,
            result.error.position,
          );
        }

        raiseArgumentError();
      }

      entry = ERTS.regex.buildEntry(acc, result);
    }

    // --- Capture spec (validation phase) ---

    // The spec content is validated before matching, so an invalid spec
    // raises even when the subject wouldn't match. The server doesn't always
    // raise for an invalid capture type in a global run or in the urun wrapper.
    // The elements of a capture list are validated after the start position.
    const {captureKind, captureType} = parseCaptureSpec();

    // PCRE2 stores the name table sorted by the byte order of the names
    const sortedNames =
      captureKind === "all_names"
        ? [...entry.compiled.groupMap.names.keys()].sort(
            ERTS.regex.compareByUtf8Bytes,
          )
        : null;

    // --- Subject resolution ---

    // Whether the text has stand-ins for bytes that aren't valid UTF-8
    let hasStandIns = false;

    if (subjectText === null) {
      const binary = byteModeSubject ? subjectBinary : subject;

      // A global run doesn't look at the text of a subject that the offset is
      // beyond, so the text doesn't have to be valid UTF-8
      if (
        isGlobal &&
        offsetOption !== null &&
        Type.isBinary(binary) &&
        offsetOption > Bitstring.byteCount(binary)
      ) {
        return Type.atom("nomatch");
      }

      subjectText = byteModeSubject
        ? ERTS.regex.textFromBinary(subjectBinary, entry.unicode)
        : subjectCharDataToText();

      if (subjectText === null) {
        // With an offset the server doesn't check the whole subject, so bad bytes
        // before the part it checks are fine. The wrapper checks all of it.
        if (!offsetOption || !Type.isBinary(binary) || usesUnicodeWrapper()) {
          raiseArgumentError();
        }

        subjectText = ERTS.regex.textWithStandIns(binary);
        hasStandIns = true;
      }
    }

    // --- Start position ---

    const startPosition = resolveStartPosition();

    if (startPosition === null) return Type.atom("nomatch");

    // The server checks the subject only from where the first attempt can look back
    // to, see RegexEngine.checkStart()
    if (
      hasStandIns &&
      ERTS.regex.hasStandIn(
        subjectText,
        ERTS.regex.checkStart(entry.compiled, subjectText, startPosition),
      )
    ) {
      raiseArgumentError();
    }

    // The server looks at the elements of a capture list only when it runs the
    // match, which a global run doesn't do for an offset beyond the subject
    const captureTargets =
      captureKind === "explicit" ? parseCaptureTargets() : null;

    // A global run compiles a raw pattern first and then matches it with the same
    // options, so a newline or bsr option that a verb beats raises here too
    if (isGlobal && newlineOrBsrChanged(entry.compiled)) raiseArgumentError();

    // --- Match ---

    const engineRunOpts = {
      anchored: entry.anchored || acc.anchored,
      firstline: entry.firstline,
      matchLimit: limitOptions.matchLimit,
      matchLimitRecursion: limitOptions.matchLimitRecursion,
      notbol: runFlags.notbol,
      noteol: runFlags.noteol,
      notempty: runFlags.notempty,
      notemptyAtStart: runFlags.notemptyAtStart,
      reportErrors: reportErrors,
      selectCaptures: selectCaptures,
      startPosition: startPosition,
      // The server looks only at the unicode option here, not at a UTF verb
      stepsByByte: entry.unicode && !entry.unicodeOption,
    };

    const outcome = isGlobal
      ? ERTS.regex.matchGlobal(entry.compiled, subjectText, engineRunOpts)
      : ERTS.regex.match(entry.compiled, subjectText, engineRunOpts);

    if (outcome === null) return Type.atom("nomatch");

    if (outcome.limitError !== undefined) {
      return Type.tuple([Type.atom("error"), Type.atom(outcome.limitError)]);
    }

    // The server's process exits with internal_error here, which no code can
    // catch
    if (outcome.internalError === true) {
      Interpreter.raiseBifError(
        "internal_error",
        "re",
        "run",
        [subject, pattern, options],
        null,
      );
    }

    const matchResults = isGlobal ? outcome : [outcome];

    if (matchResults.length === 0) return Type.atom("nomatch");

    // --- Captures ---

    return shapeMatchResults(matchResults);
  },
  // End run/3
  // Deps: [:erlang.iolist_to_binary/1]

  // Start version/0
  "version/0": () => {
    return Type.bitstring(ERTS.pcre2Version);
  },
  // End version/0
  // Deps: []
};

export default Erlang_Re;
