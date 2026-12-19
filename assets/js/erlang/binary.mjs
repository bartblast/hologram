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

const Erlang_Binary = {
  // Start _aho_corasick_search/3
  "_aho_corasick_search/3": (subject, rootNode, startIndex) => {
    const bytes = Bitstring.toBytes(subject);

    let candidateNode = rootNode;
    let bestMatch = null;

    for (let index = startIndex; index < bytes.length; index++) {
      const byte = bytes[index];

      // Follow failure links until we find a matching transition
      while (candidateNode !== null && !candidateNode.children.has(byte)) {
        candidateNode = candidateNode.failure;
      }

      // Transition to next state or reset to root
      candidateNode = candidateNode
        ? candidateNode.children.get(byte) || rootNode
        : rootNode;

      // Check if current state has any pattern matches
      if (candidateNode.output.length > 0) {
        // Check all matches at this position and keep the longest one
        for (const matchedPattern of candidateNode.output) {
          const matchedPatternLength = matchedPattern.length;
          const matchIndex = index - matchedPatternLength + 1;

          // Update best match if this is first match or a longer match at same/earlier position
          if (
            bestMatch === null ||
            matchIndex < bestMatch.index ||
            (matchIndex === bestMatch.index &&
              matchedPatternLength > bestMatch.length)
          ) {
            bestMatch = {index: matchIndex, length: matchedPatternLength};
          }
        }
      }

      // Check if we should return the current best match
      // Return when we have a match AND we're past the match end AND we're not matching any pattern
      // (candidateNode == rootNode means we're not in the middle of matching)
      if (
        bestMatch !== null &&
        index >= bestMatch.index + bestMatch.length &&
        candidateNode === rootNode
      ) {
        return bestMatch;
      }
    }

    return bestMatch;
  },
  // End _aho_corasick_search/3
  // Deps: []

  // Start _boyer_moore_search/4
  "_boyer_moore_search/4": (subject, patternBytes, badShift, startIndex) => {
    const subjectBytes = Bitstring.toBytes(subject);

    const patternLength = patternBytes.length;
    const patternMaxIndex = patternLength - 1;
    const searchLimit = subjectBytes.length - patternLength;

    for (let index = startIndex; index <= searchLimit; index++) {
      // Compare pattern from right to left
      let patternIndex = patternMaxIndex;

      while (
        patternIndex >= 0 &&
        patternBytes[patternIndex] === subjectBytes[index + patternIndex]
      ) {
        // Full match found
        if (patternIndex === 0) {
          return {index, length: patternLength};
        }

        patternIndex--;
      }

      // No match - use bad character shift to skip ahead
      const currentByte = subjectBytes[index + patternMaxIndex];
      const shiftValue = badShift[currentByte];
      const shift = shiftValue >= 0 ? shiftValue : patternLength;

      if (shift > 0) {
        index += shift - 1; // -1 because loop will increment
      }
    }

    return null;
  },
  // End _boyer_moore_search/4
  // Deps: []

  // Reports whether the term is a valid search pattern: a non-empty binary,
  // a non-empty list of non-empty binaries, or a compiled pattern whose
  // registry entry is present. Non-raising on purpose - the error formatter
  // probes pattern validity while deriving a message, where a raise would
  // derive its own message and recurse.
  // Start _is_valid_pattern/1
  "_is_valid_pattern/1": (pattern) => {
    if (Type.isCompiledPattern(pattern)) {
      const patternType = Type.atomToString(Type.tupleGet(pattern, 0));

      const compiledData = ERTS.binaryPatternRegistry.get(
        Type.tupleGet(pattern, 1),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      if (!compiledData || compiledData.type !== patternType) {
        return false;
      }

      return patternType !== "bm" || Boolean(compiledData.patternBytes);
    }

    const isNonEmptyBinary = (term) => {
      if (!Type.isBinary(term)) {
        return false;
      }

      return !Bitstring.isEmpty(term);
    };

    if (Type.isBinary(pattern)) {
      return isNonEmptyBinary(pattern);
    }

    if (!Type.isProperList(pattern) || Type.isEmptyList(pattern)) {
      return false;
    }

    for (const item of Type.listItems(pattern)) {
      if (!isNonEmptyBinary(item)) {
        return false;
      }
    }

    return true;
  },
  // End _is_valid_pattern/1
  // Deps: []

  // Parses the search options that match/3, matches/3, and split/3 accept,
  // returning JS null when the options are invalid. Signaling instead of
  // raising lets each public function raise with its own identity.
  // Start _parse_search_opts/1
  "_parse_search_opts/1": (opts) => {
    if (!Type.isList(opts) || Type.isImproperList(opts)) {
      return null;
    }

    let global = false;
    let trim = false;
    let trimAll = false;
    let scopeStart = 0;
    let scopeLength = null; // null means "until end"

    for (const option of Type.listItems(opts)) {
      if (Type.isAtom(option)) {
        const optionName = Type.atomToString(option);

        if (optionName === "global") {
          global = true;
          continue;
        }

        if (optionName === "trim") {
          trim = true;
          continue;
        }

        if (optionName === "trim_all") {
          trimAll = true;
          continue;
        }

        return null;
      }

      const isScopeTuple =
        Type.isTuple(option) &&
        Type.tupleSize(option) === 2 &&
        Type.isAtom(Type.tupleGet(option, 0)) &&
        Type.atomToString(Type.tupleGet(option, 0)) === "scope";

      if (!isScopeTuple) {
        return null;
      }

      const scopeData = Type.tupleGet(option, 1);

      const isValidScope =
        Type.isTuple(scopeData) &&
        Type.tupleSize(scopeData) === 2 &&
        Type.isInteger(Type.tupleGet(scopeData, 0)) &&
        Type.isInteger(Type.tupleGet(scopeData, 1));

      if (!isValidScope) {
        return null;
      }

      scopeStart = Type.integerToNumber(Type.tupleGet(scopeData, 0));
      scopeLength = Type.integerToNumber(Type.tupleGet(scopeData, 1));
    }

    return {global, trim, trimAll, scopeStart, scopeLength};
  },
  // End _parse_search_opts/1
  // Deps: []

  // Start at/2
  "at/2": (subject, pos) => {
    if (
      !Type.isBinary(subject) ||
      !Type.isInteger(pos) ||
      Type.integerToBigInt(pos) < 0n
    ) {
      Interpreter.raiseBifError("badarg", "binary", "at", [subject, pos]);
    }

    const bytes = Bitstring.toBytes(subject);
    const index = Type.integerToNumber(pos);

    if (index >= bytes.length) {
      Interpreter.raiseBifError("badarg", "binary", "at", [subject, pos]);
    }

    return Type.integer(bytes[index]);
  },
  // End at/2
  // Deps: []

  // Start compile_pattern/1
  "compile_pattern/1": (pattern) => {
    const raiseInvalidPattern = () => {
      Interpreter.raiseBifError("badarg", "binary", "compile_pattern", [
        pattern,
      ]);
    };

    const compileBoyerMoorePattern = (singlePattern) => {
      const patternBytes = Bitstring.toBytes(singlePattern);

      if (patternBytes.length == 0) {
        raiseInvalidPattern();
      }

      const badShift = {};
      const length = patternBytes.length - 1;

      // Seed the badShift object with an initial value of -1 for each byte
      for (let i = 0; i < 256; i++) {
        badShift[i] = -1;
      }

      // Overwrite with the actual value for each byte in the pattern
      patternBytes.forEach((byte, index) => {
        badShift[byte] = length - index;
      });

      const ref = Erlang["make_ref/0"]();
      const compiledPatternData = {type: "bm", badShift, patternBytes};
      ERTS.binaryPatternRegistry.put(ref, compiledPatternData);

      return Type.tuple([Type.atom("bm"), ref]);
    };

    const compileAhoCorasickPattern = (patterns) => {
      const rootNode = {
        children: new Map(),
        output: [],
        failure: null,
      };

      // Build tries for each pattern
      for (const p of Type.listItems(patterns)) {
        const bytes = Bitstring.toBytes(p);

        if (bytes.length === 0) {
          raiseInvalidPattern();
        }

        let node = rootNode;

        bytes.forEach((byte) => {
          if (!node.children.has(byte)) {
            node.children.set(byte, {
              children: new Map(),
              output: [],
              failure: null,
            });
          }

          node = node.children.get(byte);
        });

        node.output.push(bytes);
      }

      // Build failure links (where to fall back when a match fails)
      const queue = [];

      for (const [_byte, childNode] of rootNode.children) {
        childNode.failure = rootNode;
        queue.push(childNode);
      }

      while (queue.length > 0) {
        const node = queue.shift();

        for (const [byte, childNode] of node.children) {
          queue.push(childNode);

          let failureNode = node.failure;

          while (failureNode !== null && !failureNode.children.has(byte)) {
            failureNode = failureNode.failure;
          }

          childNode.failure =
            failureNode === null ? rootNode : failureNode.children.get(byte);

          childNode.output = childNode.output.concat(childNode.failure.output);
        }
      }

      const ref = Erlang["make_ref/0"]();
      const compiledPatternData = {type: "ac", rootNode};
      ERTS.binaryPatternRegistry.put(ref, compiledPatternData);

      return Type.tuple([Type.atom("ac"), ref]);
    };

    if (Type.isBinary(pattern)) {
      return compileBoyerMoorePattern(pattern);
    } else if (Type.isProperList(pattern) && !Type.isEmptyList(pattern)) {
      for (const item of Type.listItems(pattern)) {
        if (!Type.isBinary(item)) {
          raiseInvalidPattern();
        }
      }

      return Type.listLength(pattern) === 1
        ? compileBoyerMoorePattern(Type.listHead(pattern))
        : compileAhoCorasickPattern(pattern);
    }

    raiseInvalidPattern();
  },
  // End compile_pattern/1
  // Deps: [:erlang.make_ref/0]

  // Start copy/1
  "copy/1": (subject) => {
    if (!Type.isBinary(subject)) {
      Interpreter.raiseBifError("badarg", "binary", "copy", [subject]);
    }

    let bytes;

    // Only a buffer the engine can't allocate fails here, see copy/2.
    try {
      // A copy must not keep the larger binary the subject may be a part of in memory.
      bytes = Bitstring.toBytes(subject).slice();
    } catch {
      Interpreter.raiseBifError("system_limit", "binary", "copy", [subject]);
    }

    return Bitstring.fromBytes(bytes);
  },
  // End copy/1
  // Deps: []

  // Start copy/2
  "copy/2": (subject, count) => {
    if (
      !Type.isBinary(subject) ||
      !Type.isInteger(count) ||
      Type.integerToBigInt(count) < 0n
    ) {
      Interpreter.raiseBifError("badarg", "binary", "copy", [subject, count]);
    }

    const countValue = Type.integerToBigInt(count);

    // The BEAM reads the count as an unsigned 64-bit integer.
    if (countValue >= 2n ** 64n) {
      Interpreter.raiseBifError("badarg", "binary", "copy", [subject, count]);
    }

    if (countValue === 0n || Bitstring.isEmpty(subject)) {
      return Bitstring.fromText("");
    }

    // Wraps only what makes the string or the buffer, so any error means that it can't be
    // made that large. Most are a RangeError, but Firefox throws the plain string "out of memory"
    // for a buffer it can't allocate.
    const buildOrRaiseSystemLimit = (build) => {
      try {
        return build();
      } catch {
        Interpreter.raiseBifError("system_limit", "binary", "copy", [
          subject,
          count,
        ]);
      }
    };

    // A copy must not keep the larger binary the subject may be a part of in memory. It's made from
    // the bytes, since the engine may return the same string for a text repeated once.
    if (countValue === 1n) {
      return Bitstring.fromBytes(
        buildOrRaiseSystemLimit(() => Bitstring.toBytes(subject).slice()),
      );
    }

    const countNumber = Number(countValue);
    const text = Bitstring.cachedText(subject);

    if (text !== null) {
      return Bitstring.fromWellFormedText(
        buildOrRaiseSystemLimit(() => text.repeat(countNumber)),
      );
    }

    const sourceBytes = Bitstring.toBytes(subject);
    const sourceLength = sourceBytes.length;
    const totalLength = sourceLength * countNumber;

    const resultBytes = buildOrRaiseSystemLimit(
      () => new Uint8Array(totalLength),
    );

    for (let i = 0; i < countNumber; i++) {
      resultBytes.set(sourceBytes, i * sourceLength);
    }

    return Bitstring.fromBytes(resultBytes);
  },
  // End copy/2
  // Deps: []

  // Start decode_unsigned/1
  "decode_unsigned/1": (subject) => {
    if (!Type.isBinary(subject)) {
      Interpreter.raiseBifError("badarg", "binary", "decode_unsigned", [
        subject,
      ]);
    }

    return Erlang_Binary["decode_unsigned/2"](subject, Type.atom("big"));
  },
  // End decode_unsigned/1
  // Deps: [:binary.decode_unsigned/2]

  // Start decode_unsigned/2
  "decode_unsigned/2": (subject, endianness) => {
    const endiannessText = Type.isAtom(endianness)
      ? Type.atomToString(endianness)
      : null;

    if (
      !Type.isBinary(subject) ||
      (endiannessText !== "big" && endiannessText !== "little")
    ) {
      Interpreter.raiseBifError("badarg", "binary", "decode_unsigned", [
        subject,
        endianness,
      ]);
    }

    return Bitstring.toInteger(subject, "unsigned", endiannessText);
  },
  // End decode_unsigned/2
  // Deps: []

  // Start encode_unsigned/1
  "encode_unsigned/1": (value) => {
    if (!Type.isInteger(value) || Type.integerToBigInt(value) < 0n) {
      Interpreter.raiseBifError("badarg", "binary", "encode_unsigned", [value]);
    }

    return Erlang_Binary["encode_unsigned/2"](value, Type.atom("big"));
  },
  // End encode_unsigned/1
  // Deps: [:binary.encode_unsigned/2]

  // Start encode_unsigned/2
  "encode_unsigned/2": (value, endianness) => {
    const endiannessText = Type.isAtom(endianness)
      ? Type.atomToString(endianness)
      : null;

    if (
      !Type.isInteger(value) ||
      Type.integerToBigInt(value) < 0n ||
      (endiannessText !== "big" && endiannessText !== "little")
    ) {
      Interpreter.raiseBifError("badarg", "binary", "encode_unsigned", [
        value,
        endianness,
      ]);
    }

    // Going through hex digits is linear, shifting the integer byte by byte is quadratic.
    const digits = Type.integerToBigInt(value).toString(16);
    const hex = digits.length % 2 === 0 ? digits : `0${digits}`;
    const bigEndian = Bitstring.fromHex(hex);

    return endiannessText === "big"
      ? bigEndian
      : Bitstring.fromBytes(Bitstring.toBytes(bigEndian).slice().reverse());
  },
  // End encode_unsigned/2
  // Deps: []

  // Start first/1
  "first/1": (subject) => {
    if (!Type.isBinary(subject) || Bitstring.isEmpty(subject)) {
      Interpreter.raiseBifError("badarg", "binary", "first", [subject]);
    }

    return Type.integer(Bitstring.toBytes(subject)[0]);
  },
  // End first/1
  // Deps: []

  // Start last/1
  "last/1": (subject) => {
    if (!Type.isBinary(subject) || Bitstring.isEmpty(subject)) {
      Interpreter.raiseBifError("badarg", "binary", "last", [subject]);
    }

    const bytes = Bitstring.toBytes(subject);

    return Type.integer(bytes[bytes.length - 1]);
  },
  // End last/1
  // Deps: []

  // Start list_to_bin/1
  "list_to_bin/1": (ioList) => {
    try {
      return Erlang["list_to_binary/1"](ioList);
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "binary", "list_to_bin", [ioList]);
      }

      throw error;
    }
  },
  // End list_to_bin/1
  // Deps: [:erlang.list_to_binary/1]

  // Start longest_common_prefix/1
  "longest_common_prefix/1": (binaries) => {
    const items = Type.isProperList(binaries) ? Type.listToArray(binaries) : [];

    if (items.length === 0 || !items.every(Type.isBinary)) {
      Interpreter.raiseBifError("badarg", "binary", "longest_common_prefix", [
        binaries,
      ]);
    }

    const firstBytes = Bitstring.toBytes(items[0]);
    let commonCount = firstBytes.length;

    for (let i = 1; i < items.length && commonCount > 0; i++) {
      const bytes = Bitstring.toBytes(items[i]);
      const maxCount = Math.min(commonCount, bytes.length);
      let matchCount = 0;

      while (
        matchCount < maxCount &&
        bytes[matchCount] === firstBytes[matchCount]
      ) {
        matchCount++;
      }

      commonCount = matchCount;
    }

    return Type.integer(commonCount);
  },
  // End longest_common_prefix/1
  // Deps: []

  // Start longest_common_suffix/1
  "longest_common_suffix/1": (binaries) => {
    const items = Type.isProperList(binaries) ? Type.listToArray(binaries) : [];

    if (items.length === 0 || !items.every(Type.isBinary)) {
      Interpreter.raiseBifError("badarg", "binary", "longest_common_suffix", [
        binaries,
      ]);
    }

    const firstBytes = Bitstring.toBytes(items[0]);
    let commonCount = firstBytes.length;

    for (let i = 1; i < items.length && commonCount > 0; i++) {
      const bytes = Bitstring.toBytes(items[i]);
      const maxCount = Math.min(commonCount, bytes.length);
      let matchCount = 0;

      while (
        matchCount < maxCount &&
        bytes[bytes.length - 1 - matchCount] ===
          firstBytes[firstBytes.length - 1 - matchCount]
      ) {
        matchCount++;
      }

      commonCount = matchCount;
    }

    return Type.integer(commonCount);
  },
  // End longest_common_suffix/1
  // Deps: []

  // Start match/2
  "match/2": (subject, pattern) => {
    try {
      return Erlang_Binary["match/3"](subject, pattern, Type.list());
    } catch (error) {
      // Re-raise with this arity's own identity - the BEAM reports the
      // called function's frame, not the delegate's.
      if (error.struct) {
        Interpreter.raiseBifError("badarg", "binary", "match", [
          subject,
          pattern,
        ]);
      }

      throw error;
    }
  },
  // End match/2
  // Deps: [:binary.match/3]

  // Start match/3
  "match/3": (subject, pattern, options) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "binary", "match", [
        subject,
        pattern,
        options,
      ]);
    };

    if (!Type.isBinary(subject)) {
      raiseBadarg();
    }

    const subjectBytes = Bitstring.toBytes(subject);

    const parsedOpts = Erlang_Binary["_parse_search_opts/1"](options);

    if (parsedOpts === null) {
      raiseBadarg();
    }

    const {global, trim, trimAll, scopeStart, scopeLength} = parsedOpts;

    // match/3 only supports :scope; reject :global, :trim, and :trim_all
    if (global || trim || trimAll) {
      raiseBadarg();
    }

    // Validate scope start is within subject bounds
    if (scopeStart < 0 || scopeStart > subjectBytes.length) {
      raiseBadarg();
    }

    // Validate that if scopeLength is specified, scopeStart + scopeLength >= 0
    if (scopeLength !== null && scopeStart + scopeLength < 0) {
      raiseBadarg();
    }

    const effectiveLength =
      scopeLength === null ? subjectBytes.length - scopeStart : scopeLength;

    // Validate scope doesn't extend beyond subject
    if (scopeStart + effectiveLength > subjectBytes.length) {
      raiseBadarg();
    }

    const scopeEnd = scopeStart + effectiveLength;

    // For negative scopeLength, ensure slice bounds are in correct order
    const actualStart = Math.min(scopeStart, scopeEnd);
    const actualEnd = Math.max(scopeStart, scopeEnd);

    // Validate pattern before checking scope length - pattern errors take priority
    const isCompiledPattern = Type.isCompiledPattern(pattern);

    let compiledPattern;

    try {
      compiledPattern = isCompiledPattern
        ? pattern
        : Erlang_Binary["compile_pattern/1"](pattern);
    } catch (error) {
      // Re-raise pattern compilation errors with this function's identity
      if (error.struct) {
        raiseBadarg();
      }

      throw error;
    }

    const patternType = Type.atomToString(Type.tupleGet(compiledPattern, 0));
    const patternRef = Type.tupleGet(compiledPattern, 1);
    const compiledData = ERTS.binaryPatternRegistry.get(patternRef);

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    if (!compiledData || compiledData.type !== patternType) {
      raiseBadarg();
    }

    // After pattern validation passes, check if search range is available
    if (scopeLength === 0) {
      return Type.atom("nomatch");
    }

    const scopedBytes = subjectBytes.slice(actualStart, actualEnd);
    const scopedSubject = Bitstring.fromBytes(scopedBytes);

    // Find first pattern match based on algorithm type
    let match = null;

    if (patternType === "bm") {
      const patternBytes = compiledData.patternBytes;

      if (!patternBytes) {
        raiseBadarg();
      }

      match = Erlang_Binary["_boyer_moore_search/4"](
        scopedSubject,
        patternBytes,
        compiledData.badShift,
        0,
      );
    } else {
      match = Erlang_Binary["_aho_corasick_search/3"](
        scopedSubject,
        compiledData.rootNode,
        0,
      );
    }

    if (match === null) {
      return Type.atom("nomatch");
    }

    // Convert match position from scoped to absolute
    const absolutePos = actualStart + match.index;

    return Type.tuple([Type.integer(absolutePos), Type.integer(match.length)]);
  },
  // End match/3
  // Deps: [:binary._aho_corasick_search/3, :binary._boyer_moore_search/4, :binary._parse_search_opts/1, :binary.compile_pattern/1]

  // Start matches/2
  "matches/2": (subject, pattern) => {
    try {
      return Erlang_Binary["matches/3"](subject, pattern, Type.list());
    } catch (error) {
      // Re-raise with this arity's own identity - the BEAM reports the
      // called function's frame, not the delegate's.
      if (error.struct) {
        Interpreter.raiseBifError("badarg", "binary", "matches", [
          subject,
          pattern,
        ]);
      }

      throw error;
    }
  },
  // End matches/2
  // Deps: [:binary.matches/3]

  // Start matches/3
  "matches/3": (subject, pattern, options) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "binary", "matches", [
        subject,
        pattern,
        options,
      ]);
    };

    if (!Type.isBinary(subject)) {
      raiseBadarg();
    }

    const subjectLength = Bitstring.toBytes(subject).length;

    const parsedOpts = Erlang_Binary["_parse_search_opts/1"](options);

    if (parsedOpts === null) {
      raiseBadarg();
    }

    const {global, trim, trimAll, scopeStart, scopeLength} = parsedOpts;

    if (global || trim || trimAll) {
      raiseBadarg();
    }

    if (scopeStart < 0 || scopeStart > subjectLength) {
      raiseBadarg();
    }

    if (scopeLength !== null && scopeStart + scopeLength < 0) {
      raiseBadarg();
    }

    const isCompiledPattern = Type.isCompiledPattern(pattern);

    let compiledPattern;

    try {
      compiledPattern = isCompiledPattern
        ? pattern
        : Erlang_Binary["compile_pattern/1"](pattern);
    } catch (error) {
      // Re-raise pattern compilation errors with this function's identity
      if (error.struct) {
        raiseBadarg();
      }

      throw error;
    }

    const patternType = Type.atomToString(Type.tupleGet(compiledPattern, 0));
    const patternRef = Type.tupleGet(compiledPattern, 1);
    const compiledData = ERTS.binaryPatternRegistry.get(patternRef);

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    if (!compiledData || compiledData.type !== patternType) {
      raiseBadarg();
    }

    const effectiveLength =
      scopeLength === null ? subjectLength - scopeStart : scopeLength;

    if (scopeStart + effectiveLength > subjectLength) {
      raiseBadarg();
    }

    const scopeEnd = scopeStart + effectiveLength;
    const searchStart = Math.min(scopeStart, scopeEnd);
    const searchEnd = Math.max(scopeStart, scopeEnd);

    if (scopeLength === 0 || searchStart >= subjectLength) {
      return Type.list();
    }

    const results = [];
    let currentStart = searchStart;

    while (currentStart < searchEnd) {
      const remainingLength = searchEnd - currentStart;

      const matchOptions = Type.list([
        Type.tuple([
          Type.atom("scope"),
          Type.tuple([
            Type.integer(currentStart),
            Type.integer(remainingLength),
          ]),
        ]),
      ]);

      const matchResult = Erlang_Binary["match/3"](
        subject,
        compiledPattern,
        matchOptions,
      );

      if (
        Type.isAtom(matchResult) &&
        Type.atomToString(matchResult) === "nomatch"
      ) {
        break;
      }

      results.push(matchResult);

      const matchPos = Type.integerToNumber(Type.tupleGet(matchResult, 0));
      const matchLength = Type.integerToNumber(Type.tupleGet(matchResult, 1));

      currentStart = matchPos + matchLength;
    }

    return Type.list(results);
  },
  // End matches/3
  // Deps: [:binary._parse_search_opts/1, :binary.compile_pattern/1, :binary.match/3]

  // Start part/2
  "part/2": (subject, posLen) => {
    if (!Type.isTuple(posLen) || Type.tupleSize(posLen) !== 2) {
      Interpreter.raiseBifError("badarg", "binary", "part", [subject, posLen]);
    }

    try {
      return Erlang["binary_part/3"](
        subject,
        Type.tupleGet(posLen, 0),
        Type.tupleGet(posLen, 1),
      );
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "binary", "part", [
          subject,
          posLen,
        ]);
      }

      throw error;
    }
  },
  // End part/2
  // Deps: [:erlang.binary_part/3]

  // Start part/3
  "part/3": (subject, pos, len) => {
    try {
      return Erlang["binary_part/3"](subject, pos, len);
    } catch (error) {
      if (error.struct) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "binary", "part", [
          subject,
          pos,
          len,
        ]);
      }

      throw error;
    }
  },
  // End part/3
  // Deps: [:erlang.binary_part/3]

  // Returns what the binary really keeps in memory on the client, so the number differs from the
  // BEAM's in three cases:
  //   1. A part of up to 64 bytes gives the larger binary's size. The BEAM copies such a part when
  //      it makes it, so there it gives the part's own size.
  //   2. A binary built by appending gives its buffer's size with the spare room. The BEAM counts
  //      the spare room too, but reserves other amounts.
  //   3. A part that starts or ends mid-byte can give its own size once something has read its
  //      bytes, since the client then keeps an aligned copy of them instead of the part.
  // Start referenced_byte_size/1
  "referenced_byte_size/1": (subject) => {
    if (!Type.isBitstring(subject)) {
      Interpreter.raiseBifError("badarg", "binary", "referenced_byte_size", [
        subject,
      ]);
    }

    return Type.integer(Bitstring.referencedByteCount(subject));
  },
  // End referenced_byte_size/1
  // Deps: []

  // Start replace/3
  "replace/3": (subject, pattern, replacement) => {
    try {
      return Erlang_Binary["replace/4"](
        subject,
        pattern,
        replacement,
        Type.list(),
      );
    } catch (error) {
      // Re-raise a badarg with this arity's own identity - the BEAM reports
      // the called function's frame, not the delegate's. Every error OTP's
      // replace/4 raises is a badarg, so any other one is Hologram's own, like
      // the error for a callback that can't be waited for, and is carried out
      // unchanged.
      if (error.struct && Type.isStruct(error.struct, "ArgumentError")) {
        Interpreter.raiseBifError("badarg", "binary", "replace", [
          subject,
          pattern,
          replacement,
        ]);
      }

      throw error;
    }
  },
  // End replace/3
  // Deps: [:binary.replace/4]

  // Start async replace/3
  "replace@async/3": async (subject, pattern, replacement) => {
    try {
      return await Erlang_Binary["replace@async/4"](
        subject,
        pattern,
        replacement,
        Type.list(),
      );
    } catch (error) {
      // As in the sync version, only a badarg gets this arity's identity.
      if (error.struct && Type.isStruct(error.struct, "ArgumentError")) {
        Interpreter.raiseBifError("badarg", "binary", "replace", [
          subject,
          pattern,
          replacement,
        ]);
      }

      throw error;
    }
  },
  // End async replace/3

  // Start replace/4
  "replace/4": (subject, pattern, replacement, options) => {
    // Helpers (alphabetical)

    const compilePatternOrRaise = (pat) => {
      const isCompiled = Type.isCompiledPattern(pat);

      try {
        return isCompiled ? pat : Erlang_Binary["compile_pattern/1"](pat);
      } catch (error) {
        // Re-raise pattern compilation errors with this function's identity
        if (error.struct) {
          raiseBadarg();
        }

        throw error;
      }
    };

    const computeScopeBounds = (subjectBin, start, length) => {
      const subjectLength = Bitstring.toBytes(subjectBin).length;

      if (start > subjectLength) {
        raiseBadarg();
      }

      if (length !== null && start + length < 0) {
        raiseBadarg();
      }

      const effectiveLength = length === null ? subjectLength - start : length;

      if (start + effectiveLength > subjectLength) {
        raiseBadarg();
      }

      const scopeEnd = start + effectiveLength;

      return {
        actualStart: Math.min(start, scopeEnd),
        actualEnd: Math.max(start, scopeEnd),
        effectiveLength,
      };
    };

    const getCompiledData = (compiledPat) => {
      const type = Type.atomToString(Type.tupleGet(compiledPat, 0));
      const ref = Type.tupleGet(compiledPat, 1);
      const data = ERTS.binaryPatternRegistry.get(ref);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      if (!data || data.type !== type) {
        raiseBadarg();
      }

      return {type, data};
    };

    // Returns the insert positions as JS numbers, highest first, or null when
    // there's nothing to insert. As in OTP, a fun replacement ignores the
    // option, whatever its value is.
    const getInsertPositions = (insertReplaced) => {
      if (isReplacementFunction) {
        return null;
      }

      const isPositionList = Type.isProperList(insertReplaced);

      if (!isPositionList && !Type.isInteger(insertReplaced)) {
        raiseBadarg();
      }

      const terms = isPositionList
        ? Array.from(Type.listItems(insertReplaced))
        : [insertReplaced];

      if (
        !terms.every(
          (term) => Type.isInteger(term) && Type.integerToBigInt(term) >= 0n,
        )
      ) {
        raiseBadarg();
      }

      if (terms.length === 0) {
        return null;
      }

      const positions = terms.map((term) => Type.integerToNumber(term));
      const replacementSize = Bitstring.byteCount(replacement);

      if (positions.some((position) => position > replacementSize)) {
        raiseBadarg();
      }

      return positions.sort((a, b) => b - a);
    };

    const insertReplacedAtPositions = (
      replacementBin,
      matchedBytes,
      insertPositions,
    ) => {
      const resultBytes = [...Bitstring.toBytes(replacementBin)];

      for (const position of insertPositions) {
        resultBytes.splice(position, 0, ...matchedBytes);
      }

      return Bitstring.fromBytes(resultBytes);
    };

    const interleaveReplacement = (partsList, replacementBin) => {
      const items = [];

      for (const part of Type.listItems(partsList)) {
        if (items.length > 0) items.push(replacementBin);
        items.push(part);
      }

      return Erlang["iolist_to_binary/1"](Type.list(items));
    };

    const isOptionTuple = (option, name) =>
      Type.isTuple(option) &&
      Type.tupleSize(option) === 2 &&
      Type.isAtom(Type.tupleGet(option, 0)) &&
      Type.atomToString(Type.tupleGet(option, 0)) === name;

    // Parses the replace options. Option structure errors (a non-list, an
    // unknown option, a scope value that is not a 2-tuple) raise with the
    // badopt cause. The values inside the options are returned unchecked, since
    // OTP looks only at the last value of a repeated option, and only after
    // the whole list is parsed.
    const parseReplaceOpts = (opts) => {
      if (!Type.isProperList(opts)) {
        raiseBadopt();
      }

      let global = false;
      let scope = null; // null means the whole subject
      let insertReplaced = Type.list();

      for (const option of Type.listItems(opts)) {
        if (Type.isAtom(option) && Type.atomToString(option) === "global") {
          global = true;
          continue;
        }

        if (isOptionTuple(option, "scope")) {
          scope = Type.tupleGet(option, 1);

          if (!Type.isTuple(scope) || Type.tupleSize(scope) !== 2) {
            raiseBadopt();
          }

          continue;
        }

        if (isOptionTuple(option, "insert_replaced")) {
          insertReplaced = Type.tupleGet(option, 1);
          continue;
        }

        raiseBadopt();
      }

      return {global, scope, insertReplaced};
    };

    // Returns the scope's start and length as JS numbers. A null length means
    // "until end".
    const parseScope = (scope) => {
      if (scope === null) {
        return {scopeStart: 0, scopeLength: null};
      }

      const startTerm = Type.tupleGet(scope, 0);
      const lengthTerm = Type.tupleGet(scope, 1);

      if (
        !Type.isInteger(startTerm) ||
        !Type.isInteger(lengthTerm) ||
        Type.integerToBigInt(startTerm) < 0n
      ) {
        raiseBadarg();
      }

      return {
        scopeStart: Type.integerToNumber(startTerm),
        scopeLength: Type.integerToNumber(lengthTerm),
      };
    };

    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "binary", "replace", [
        subject,
        pattern,
        replacement,
        options,
      ]);
    };

    const raiseBadopt = () => {
      Interpreter.raiseBifError(
        "badarg",
        "binary",
        "replace",
        [subject, pattern, replacement, options],
        "erl_stdlib_errors",
        "badopt",
      );
    };

    // Returns what the matched part is replaced with as a term: a binary, or
    // whatever the replacement fun returns, which is checked only when the
    // parts are joined.
    const buildReplacementTerm = (matchedBytes, insertPositions) => {
      if (isReplacementFunction) {
        try {
          return Interpreter.callAnonymousFunctionSync(replacement, [
            Bitstring.fromBytes(matchedBytes),
          ]);
        } catch (error) {
          // OTP's replace/4 ends its body with a catch-all over every kind, so
          // whatever the replacement fun raises, throws or exits with leaves
          // this function as badarg instead, with the badopt cause for a thrown
          // :badopt, which OTP takes for its own options error. A fault in the
          // runtime itself is not one of those and is carried out unchanged,
          // and neither is Hologram's own misuse error, like the one for a fun
          // that awaits a task or for a callback inside the fun that can't be
          // waited for, which nothing raises on the BEAM.
          if (
            error instanceof HologramBoxedError &&
            !(
              error.struct &&
              Type.isStruct(error.struct, "Hologram.MisuseError")
            )
          ) {
            if (
              Interpreter.isStrictlyEqual(error.kind, Type.atom("throw")) &&
              // eslint-disable-next-line hologram/no-term-field-access -- not a term
              Interpreter.isStrictlyEqual(error.value, Type.atom("badopt"))
            ) {
              raiseBadopt();
            }

            raiseBadarg();
          }

          throw error;
        }
      }

      return insertReplacedAtPositions(
        replacement,
        matchedBytes,
        insertPositions,
      );
    };

    // Validate replacement is either binary or function
    const isReplacementBinary = Type.isBinary(replacement);

    // OTP's replace/4 opens its body with is_binary(R) orelse is_function(R, 1),
    // so a fun of any other arity is rejected before the subject is searched -
    // it raises even when the pattern has no match at all.
    const isReplacementFunction =
      Type.isAnonymousFunction(replacement) && replacement.arity === 1;

    if (!isReplacementBinary && !isReplacementFunction) {
      raiseBadarg();
    }

    // The options come before the subject, as in OTP, so an unknown option keeps
    // its badopt cause when the subject is bad too.
    const {global, scope, insertReplaced} = parseReplaceOpts(options);

    // Validate subject is a binary
    if (!Type.isBinary(subject)) {
      raiseBadarg();
    }

    const subjectBytes = Bitstring.toBytes(subject);

    const {scopeStart, scopeLength} = parseScope(scope);

    const {actualStart, actualEnd, effectiveLength} = computeScopeBounds(
      subject,
      scopeStart,
      scopeLength,
    );

    // Validate pattern before checking scope length - pattern errors take priority
    const compiledPattern = compilePatternOrRaise(pattern);

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const {type: patternType, data: compiledData} =
      getCompiledData(compiledPattern);

    // Checked before the search, since OTP raises even when nothing matches
    const insertPositions = getInsertPositions(insertReplaced);

    // After pattern validation passes, check if search range is available
    if (scopeLength === 0) {
      return subject;
    }

    // Fast-path: static binary replacement without insert_replaced
    if (!isReplacementFunction && insertPositions === null) {
      const splitOpts = [];

      if (global) splitOpts.push(Type.atom("global"));

      if (effectiveLength !== subjectBytes.length || scopeStart !== 0) {
        splitOpts.push(
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([
              Type.integer(actualStart),
              Type.integer(actualEnd - actualStart),
            ]),
          ]),
        );
      }

      const parts = Erlang_Binary["split/3"](
        subject,
        compiledPattern,
        Type.list(splitOpts),
      );

      return interleaveReplacement(parts, replacement);
    }

    // The parts of the result as terms, joined at the end, so that the
    // replacement fun is called for every match before a bad result raises.
    // The parts around the matches are added even when they're empty, as in
    // OTP, so there's always more than one part to join and the result is a new
    // binary, never the one the fun returned.
    const resultParts = [];

    // Add the part before the scope (if any)
    if (actualStart > 0) {
      resultParts.push(
        Bitstring.fromBytes(subjectBytes.subarray(0, actualStart)),
      );
    }

    const scopedBytes = subjectBytes.subarray(actualStart, actualEnd);
    const scopedSubject = Bitstring.fromBytes(scopedBytes);

    let cursor = 0; // position within scoped bytes
    let foundAny = false;

    while (cursor < scopedBytes.length) {
      let match;

      if (patternType === "bm") {
        match = Erlang_Binary["_boyer_moore_search/4"](
          scopedSubject,
          compiledData.patternBytes,
          compiledData.badShift,
          cursor,
        );
      } else {
        match = Erlang_Binary["_aho_corasick_search/3"](
          scopedSubject,
          compiledData.rootNode,
          cursor,
        );
      }

      if (match === null) {
        break;
      }

      const matchStartScoped = match.index;
      const matchLength = match.length;
      const absMatchStart = actualStart + matchStartScoped;

      foundAny = true;

      resultParts.push(
        Bitstring.fromBytes(
          subjectBytes.subarray(actualStart + cursor, absMatchStart),
        ),
      );

      const matchedBytes = subjectBytes.subarray(
        absMatchStart,
        absMatchStart + matchLength,
      );

      resultParts.push(buildReplacementTerm(matchedBytes, insertPositions));

      cursor = matchStartScoped + matchLength;

      if (!global) {
        break;
      }
    }

    if (!foundAny) {
      return subject;
    }

    // Add the part after the last match, the rest of the subject past the scope
    // included
    resultParts.push(
      Bitstring.fromBytes(subjectBytes.subarray(actualStart + cursor)),
    );

    try {
      return Erlang["iolist_to_binary/1"](Type.list(resultParts));
    } catch (error) {
      // Only a result of the replacement fun can be anything but iodata
      if (error instanceof HologramBoxedError) {
        raiseBadarg();
      }

      throw error;
    }
  },
  // End replace/4
  // Deps: [:erlang.iolist_to_binary/1, :binary.compile_pattern/1, :binary.match/3, :binary.split/3]

  // Start async replace/4
  "replace@async/4": async (subject, pattern, replacement, options) => {
    if (!Type.isAnonymousFunction(replacement) || replacement.arity !== 1) {
      return Erlang_Binary["replace/4"](subject, pattern, replacement, options);
    }

    // A first run of the sync version, with a stand-in for the replacement
    // fun that records each match, lists the matches in the order the sync
    // version calls the fun. The stand-in is a plain fun of arity 1 in the
    // fun's context, so it runs its own clause even when the fun is compiled.
    // Whatever the first run raises comes from checking the args, before any
    // call of the fun, so a run with the fun itself raises it too, with the
    // fun in the error frame. A second run puts the awaited results in.
    const standIn = (body) =>
      Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("matched")],
            guards: [],
            body: (context) => body(context.vars.matched),
          },
        ],
        replacement.context,
      );

    const matches = [];

    try {
      Erlang_Binary["replace/4"](
        subject,
        pattern,
        standIn((matched) => {
          matches.push(matched);
          return matched;
        }),
        options,
      );
    } catch (error) {
      if (error instanceof HologramBoxedError) {
        Erlang_Binary["replace/4"](subject, pattern, replacement, options);
      }

      throw error;
    }

    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "binary", "replace", [
        subject,
        pattern,
        replacement,
        options,
      ]);
    };

    const raiseBadopt = () => {
      Interpreter.raiseBifError(
        "badarg",
        "binary",
        "replace",
        [subject, pattern, replacement, options],
        "erl_stdlib_errors",
        "badopt",
      );
    };

    const results = [];

    for (const matched of matches) {
      let result;

      try {
        result = await Interpreter.asyncCallAnonymousFunction(replacement, [
          matched,
        ]);
      } catch (error) {
        // Whatever the fun raises, throws or exits with leaves as badarg, with
        // the badopt cause for a thrown :badopt, but Hologram's own misuse
        // error, as in the sync version.
        if (
          error instanceof HologramBoxedError &&
          !(error.struct && Type.isStruct(error.struct, "Hologram.MisuseError"))
        ) {
          if (
            Interpreter.isStrictlyEqual(error.kind, Type.atom("throw")) &&
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            Interpreter.isStrictlyEqual(error.value, Type.atom("badopt"))
          ) {
            raiseBadopt();
          }

          raiseBadarg();
        }

        throw error;
      }

      results.push(result);
    }

    let index = 0;

    try {
      return Erlang_Binary["replace/4"](
        subject,
        pattern,
        standIn((_matched) => results[index++]),
        options,
      );
    } catch (error) {
      // The args passed the first run, so only a result that isn't iodata
      // raises here, with the stand-in in the error frame
      if (error instanceof HologramBoxedError) {
        raiseBadarg();
      }

      throw error;
    }
  },
  // End async replace/4

  // Start split/2
  "split/2": (subject, pattern) => {
    try {
      return Erlang_Binary["split/3"](subject, pattern, Type.list());
    } catch (error) {
      // Re-raise with this arity's own identity - the BEAM reports the
      // called function's frame, not the delegate's.
      if (error.struct) {
        Interpreter.raiseBifError("badarg", "binary", "split", [
          subject,
          pattern,
        ]);
      }

      throw error;
    }
  },
  // End split/2
  // Deps: [:binary.split/3]

  // Start split/3
  "split/3": (subject, pattern, options) => {
    // Helper: Apply trimming options to the split parts
    const applyTrim = (parts) => {
      if (parts.length === 0) {
        return parts;
      }

      if (trimAll) {
        return parts.filter((part) => !Bitstring.isEmpty(part));
      }

      if (!trim) {
        return parts;
      }

      let end = parts.length;
      while (end > 0 && Bitstring.isEmpty(parts[end - 1])) {
        end--;
      }

      return parts.slice(0, end);
    };

    // Helper: Convert byte slice to bitstring (text-based if valid UTF-8)
    const bytesToBitstring = (bytes) => {
      try {
        const text = ERTS.utf8Decoder.decode(bytes);
        return Bitstring.fromText(text);
      } catch {
        return Bitstring.fromBytes(bytes);
      }
    };

    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "binary", "split", [
        subject,
        pattern,
        options,
      ]);
    };

    // Validate subject is a binary
    if (!Type.isBinary(subject)) {
      raiseBadarg();
    }

    const subjectBytes = Bitstring.toBytes(subject);

    const parsedOpts = Erlang_Binary["_parse_search_opts/1"](options);

    if (parsedOpts === null) {
      raiseBadarg();
    }

    const {global, trim, trimAll, scopeStart, scopeLength} = parsedOpts;

    // Validate scope start is within subject bounds
    if (scopeStart < 0 || scopeStart > subjectBytes.length) {
      raiseBadarg();
    }

    // Validate that if scopeLength is specified, scopeStart + scopeLength >= 0
    if (scopeLength !== null && scopeStart + scopeLength < 0) {
      raiseBadarg();
    }

    if (!Erlang_Binary["_is_valid_pattern/1"](pattern)) {
      raiseBadarg();
    }

    // Pre-compile pattern once before loop to avoid recompilation on each match
    const compiledPattern = Type.isCompiledPattern(pattern)
      ? pattern
      : Erlang_Binary["compile_pattern/1"](pattern);

    const effectiveLength =
      scopeLength === null ? subjectBytes.length - scopeStart : scopeLength;

    // Validate scope doesn't extend beyond subject
    if (scopeStart + effectiveLength > subjectBytes.length) {
      raiseBadarg();
    }

    const scopeEnd = scopeStart + effectiveLength;

    // For negative scopeLength, ensure slice bounds are in correct order
    const actualStart = Math.min(scopeStart, scopeEnd);
    const actualEnd = Math.max(scopeStart, scopeEnd);

    // Main split logic using match/3

    const results = [];
    let cursor = 0; // position in full subject where next segment starts
    let searchPos = actualStart; // current search position

    while (searchPos < actualEnd) {
      const remainingLength = actualEnd - searchPos;

      const matchOptions = Type.list([
        Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(searchPos), Type.integer(remainingLength)]),
        ]),
      ]);

      // Use match/3 to find next occurrence with pre-compiled pattern
      const matchResult = Erlang_Binary["match/3"](
        subject,
        compiledPattern,
        matchOptions,
      );

      // No more matches found
      if (
        Type.isAtom(matchResult) &&
        Type.atomToString(matchResult) === "nomatch"
      ) {
        break;
      }

      // Extract match position and length
      const matchStart = Type.integerToNumber(Type.tupleGet(matchResult, 0));
      const matchLength = Type.integerToNumber(Type.tupleGet(matchResult, 1));

      // Add part before match (if any)
      if (matchStart > cursor) {
        const beforeMatch = bytesToBitstring(
          subjectBytes.slice(cursor, matchStart),
        );

        results.push(beforeMatch);
      } else if (matchStart === cursor) {
        // Empty part before match
        results.push(Bitstring.fromText(""));
      }

      // Update cursor to position after match
      cursor = matchStart + matchLength;
      searchPos = cursor;

      if (!global) {
        break;
      }
    }

    // The part after the last match, empty when that match ends the subject. When nothing matched or
    // there was no range to search it's the subject itself, so its text isn't decoded again.
    const remaining =
      cursor === 0 ? subject : bytesToBitstring(subjectBytes.slice(cursor));

    results.push(remaining);

    const trimmedResults = applyTrim(results);

    return Type.list(trimmedResults);
  },
  // End split/3
  // Deps: [:binary._is_valid_pattern/1, :binary._parse_search_opts/1, :binary.compile_pattern/1, :binary.match/3]
};

export default Erlang_Binary;
