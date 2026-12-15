"use strict";

import Bitstring from "../bitstring.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Unicode = {
  // Converts chardata to a UTF-8 binary the way characters_to_binary/3 does
  // for utf8 encodings, but signals invalid chardata by returning JS null
  // instead of raising. This lets each public arity raise with its own
  // identity - the BEAM reports the called function's frame, not the
  // internal conversion's.
  // Start _chardata_to_utf8_binary/1
  "_chardata_to_utf8_binary/1": (input) => {
    if (Type.isBinary(input)) {
      return input;
    }

    if (!Type.isList(input)) {
      return null;
    }

    const flatInput = Erlang_Unicode["_flatten_chardata/1"](input);

    if (flatInput === null) {
      return null;
    }

    const chunks = [];

    let i = 0;

    for (const elem of Type.listItems(flatInput)) {
      if (Type.isBinary(elem)) {
        chunks.push(elem);
      } else if (Type.isInteger(elem)) {
        if (Bitstring.isUnicodeScalarValue(Type.integerToBigInt(elem))) {
          const segment = Type.bitstringSegment(elem, {type: "utf8"});
          chunks.push(Bitstring.fromSegments([segment]));
        } else {
          return Type.tuple([
            Type.atom("error"),
            Bitstring.concat(chunks),
            Type.listDrop(flatInput, i),
          ]);
        }
      } else {
        return null;
      }

      ++i;
    }

    return Bitstring.concat(chunks);
  },
  // End _chardata_to_utf8_binary/1
  // Deps: [:unicode._flatten_chardata/1]

  // Collects the elements of chardata into a flat list, answering JS null where
  // the structure isn't chardata at all. Chardata admits a binary as the tail of
  // an improper list, which is why lists:flatten/1 can't do this - it turns down
  // every improper list, including the ones the BEAM reads happily.
  // Start _flatten_chardata/1
  "_flatten_chardata/1": (chardata) => {
    const elems = [];

    const collect = (list) => {
      let last;

      for (const elem of Type.listItems(list)) {
        last = elem;

        if (Type.isList(elem)) {
          if (!collect(elem)) {
            return false;
          }
        } else {
          elems.push(elem);
        }
      }

      // The tail of an improper list is its last element, so it has already
      // been collected by the time its type is what decides the answer.
      return Type.isProperList(list) || Type.isBinary(last);
    };

    return collect(chardata) ? Type.list(elems) : null;
  },
  // End _flatten_chardata/1
  // Deps: []

  // Start characters_to_binary/1
  "characters_to_binary/1": (input) => {
    const result = Erlang_Unicode["_chardata_to_utf8_binary/1"](input);

    if (result === null) {
      Interpreter.raiseBifError("badarg", "unicode", "characters_to_binary", [
        input,
      ]);
    }

    // Bytes that don't decode aren't characters. The server answers a tuple
    // naming what it read before the break and what was left over, rather than
    // handing back the bytes it couldn't read - which is what this used to do.
    if (Bitstring.toText(result) !== false) {
      return result;
    }

    // characters_to_list/1 walks the same chardata and breaks in the same
    // place, so what it read and what it left are what this answers too - as a
    // binary rather than as code points.
    const [tag, codePoints, rest] = Type.tupleToArray(
      Erlang_Unicode["characters_to_list/1"](input),
    );

    const text = Array.from(Type.listItems(codePoints), (codePoint) =>
      String.fromCodePoint(Type.integerToNumber(codePoint)),
    ).join("");

    // A rest holding nothing but the bytes that broke is answered as those
    // bytes, where a longer one keeps its list form.
    const unwrapsRest =
      Type.isList(rest) &&
      Type.listLength(rest) === 1 &&
      Type.isBinary(Type.listHead(rest));

    return Type.tuple([
      tag,
      Bitstring.fromText(text),
      unwrapsRest ? Type.listHead(rest) : rest,
    ]);
  },
  // End characters_to_binary/1
  // Deps: [:unicode._chardata_to_utf8_binary/1, :unicode.characters_to_list/1]

  // Start characters_to_binary/3
  "characters_to_binary/3": (input, inputEncoding, outputEncoding) => {
    // TODO: implement inputEncoding and outputEncoding arguments validation

    // TODO: implement other encodings for inputEncoding param
    if (!Interpreter.isStrictlyEqual(inputEncoding, Type.atom("utf8"))) {
      throw new HologramInterpreterError(
        "encodings other than utf8 are not yet implemented in Hologram",
      );
    }

    // TODO: implement other encodings for outputEncoding param
    if (!Interpreter.isStrictlyEqual(outputEncoding, Type.atom("utf8"))) {
      throw new HologramInterpreterError(
        "encodings other than utf8 are not yet implemented in Hologram",
      );
    }

    const result = Erlang_Unicode["_chardata_to_utf8_binary/1"](input);

    if (result === null) {
      Interpreter.raiseBifError("badarg", "unicode", "characters_to_binary", [
        input,
        inputEncoding,
        outputEncoding,
      ]);
    }

    // Bytes that don't decode aren't characters. The server answers a tuple
    // naming what it read before the break and what was left over, rather than
    // handing back the bytes it couldn't read - which is what this used to do.
    if (Bitstring.toText(result) !== false) {
      return result;
    }

    // characters_to_list/1 walks the same chardata and breaks in the same
    // place, so what it read and what it left are what this answers too - as a
    // binary rather than as code points.
    const [tag, codePoints, rest] = Type.tupleToArray(
      Erlang_Unicode["characters_to_list/1"](input),
    );

    const text = Array.from(Type.listItems(codePoints), (codePoint) =>
      String.fromCodePoint(Type.integerToNumber(codePoint)),
    ).join("");

    // A rest holding nothing but the bytes that broke is answered as those
    // bytes, where a longer one keeps its list form.
    const unwrapsRest =
      Type.isList(rest) &&
      Type.listLength(rest) === 1 &&
      Type.isBinary(Type.listHead(rest));

    return Type.tuple([
      tag,
      Bitstring.fromText(text),
      unwrapsRest ? Type.listHead(rest) : rest,
    ]);
  },
  // End characters_to_binary/3
  // Deps: [:unicode._chardata_to_utf8_binary/1, :unicode.characters_to_list/1]

  // Start characters_to_list/1
  "characters_to_list/1": (data) => {
    // Helpers

    // Scans forward once to find the longest valid UTF-8 prefix.
    // Validates UTF-8 by checking byte structure, decoding code points,
    // and rejecting overlong encodings, surrogates, and out-of-range values.
    // Time complexity: O(n) where n is the number of bytes.
    const findValidUtf8Length = (bytes) => {
      // Checks if a byte is a valid UTF-8 continuation byte (10xxxxxx).
      const isValidContinuation = (byte) => (byte & 0xc0) === 0x80;

      // Validates that a code point is within UTF-8 rules:
      // - Not an overlong encoding (using more bytes than necessary)
      // - Not a UTF-16 surrogate (U+D800–U+DFFF)
      // - Not above maximum Unicode (U+10FFFF)
      const isValidCodePoint = (codePoint, encodingLength) => {
        // Check for overlong encodings (security issue)
        const minValueForLength = [0, 0, 0x80, 0x800, 0x10000];
        if (codePoint < minValueForLength[encodingLength]) return false;

        // Reject UTF-16 surrogates (U+D800–U+DFFF)
        if (codePoint >= 0xd800 && codePoint <= 0xdfff) return false;

        // Reject code points beyond Unicode range (> U+10FFFF)
        if (codePoint > 0x10ffff) return false;

        return true;
      };

      // Validates a complete UTF-8 sequence at the given position.
      // Checks: sufficient bytes, valid continuations, and valid code point.
      const isValidSequence = (start, length) => {
        // Check if we have enough bytes
        if (start + length > bytes.length) return false;

        // Verify all continuation bytes have correct pattern (10xxxxxx)
        for (let i = 1; i < length; i++) {
          if (!isValidContinuation(bytes[start + i])) return false;
        }

        // Decode and validate the code point value
        const codePoint = Bitstring.decodeUtf8CodePoint(bytes, start, length);

        return isValidCodePoint(codePoint, length);
      };

      // Checks if there's a truncated (incomplete) sequence at position.
      // Returns true if bytes could be a valid prefix of a UTF-8 sequence.
      const isTruncatedSequence = (start) => {
        const leaderByte = bytes[start];
        const expectedLength = Bitstring.getUtf8SequenceLength(leaderByte);

        if (expectedLength === false) return false;

        const availableBytes = bytes.length - start;
        if (availableBytes >= expectedLength) return false;

        // Check all available continuation bytes
        for (let i = 1; i < availableBytes; i++) {
          if (!isValidContinuation(bytes[start + i])) return false;
        }

        return true;
      };

      // Main loop: scan forward, validating each sequence
      let pos = 0;

      while (pos < bytes.length) {
        const seqLength = Bitstring.getUtf8SequenceLength(bytes[pos]);
        if (seqLength === false || !isValidSequence(pos, seqLength)) break;
        pos += seqLength;
      }

      return {validLength: pos, isTruncated: isTruncatedSequence(pos)};
    };

    // Converts a binary to a list of codepoints.
    const convertBinaryToCodepoints = (binary, preDecodedText = null) => {
      const text =
        preDecodedText !== null ? preDecodedText : Bitstring.toText(binary);

      return Array.from(text).map((char) => Type.integer(char.codePointAt(0)));
    };

    // Converts a single codepoint integer to a UTF-8 encoded binary.
    const convertCodepointToBinary = (codepoint) => {
      const segment = Type.bitstringSegment(codepoint, {type: "utf8"});
      return Bitstring.fromSegments([segment]);
    };

    // Creates an error tuple: {:error, converted_so_far, rest}
    const createErrorTuple = (codepoints, rest) => {
      return Type.tuple([Type.atom("error"), Type.list(codepoints), rest]);
    };

    // Creates an incomplete tuple: {:incomplete, converted_so_far, rest}
    const createIncompleteTuple = (codepoints, rest) => {
      return Type.tuple([Type.atom("incomplete"), Type.list(codepoints), rest]);
    };

    // Handles invalid UTF-8 errors from binary input (not wrapped in list).
    // Returns error or incomplete tuple with binary rest.
    const handleInvalidUtf8FromBinary = (invalidBinary) => {
      const bytes = Bitstring.toBytes(invalidBinary);
      const {validLength, isTruncated} = findValidUtf8Length(bytes);

      const validPrefix = Bitstring.fromBytes(bytes.slice(0, validLength));
      const invalidRest = Bitstring.fromBytes(bytes.slice(validLength));

      const codepoints =
        validLength > 0 ? convertBinaryToCodepoints(validPrefix) : [];

      if (isTruncated) {
        return createIncompleteTuple(codepoints, invalidRest);
      }

      return createErrorTuple(codepoints, invalidRest);
    };

    // Handles invalid UTF-8 errors from list input. Returns error or incomplete tuple.
    // For error tuples, the rest is wrapped in a list. For incomplete tuples, it's the binary directly.
    const handleInvalidUtf8FromList = (
      chunks,
      invalidBinary,
      remainingElems,
    ) => {
      const bytes = Bitstring.toBytes(invalidBinary);
      const {validLength, isTruncated} = findValidUtf8Length(bytes);

      // The element breaks partway through, so the bytes before the break were
      // read and belong with the elements before it rather than with the rest.
      const readChunks =
        validLength > 0
          ? [...chunks, Bitstring.fromBytes(bytes.slice(0, validLength))]
          : chunks;

      const codepoints =
        readChunks.length > 0
          ? convertBinaryToCodepoints(Bitstring.concat(readChunks))
          : [];

      // Nothing was read from the element, so the whole of it is what was left.
      const invalidRest =
        validLength === 0
          ? invalidBinary
          : Bitstring.fromBytes(bytes.slice(validLength));

      if (isTruncated) {
        // Incomplete: rest is the binary directly (not wrapped in list)
        return createIncompleteTuple(codepoints, invalidRest);
      }

      // Error: the rest is what was left to read - the bytes that broke and
      // everything after them, the way an invalid code point's rest is built.
      const restList = Type.list([invalidRest, ...remainingElems]);

      return createErrorTuple(codepoints, restList);
    };

    // Handles invalid code points from list input. Returns error tuple.
    // The invalid code point and any remaining data is wrapped in a list.
    const handleInvalidCodepoint = (
      chunks,
      invalidCodepoint,
      remainingElems,
    ) => {
      const codepoints =
        chunks.length > 0
          ? convertBinaryToCodepoints(Bitstring.concat(chunks))
          : [];

      // Build the rest list with invalid code point and remaining elements
      const restElems = [invalidCodepoint, ...remainingElems];
      const restList = Type.list(restElems);

      return createErrorTuple(codepoints, restList);
    };

    // Processes a single list element, validating and accumulating it.
    // Returns { type, data } object: type is 'valid', 'utf8error', 'codepointerror', or 'invalid'.
    const processElement = (elem, chunks, remainingElems) => {
      // Guard: reject invalid types
      if (!Type.isBinary(elem) && !Type.isInteger(elem)) {
        return {type: "invalid"};
      }

      // Process binary elements
      if (Type.isBinary(elem)) {
        const text = Bitstring.toText(elem);

        return text === false
          ? {
              type: "utf8error",
              data: handleInvalidUtf8FromList(chunks, elem, remainingElems),
            }
          : {type: "valid", data: elem};
      }

      // Process integer elements (guaranteed integer at this point)
      const isValidCodepoint = Bitstring.isUnicodeScalarValue(
        Type.integerToBigInt(elem),
      );
      if (!isValidCodepoint) {
        return {
          type: "codepointerror",
          data: handleInvalidCodepoint(chunks, elem, remainingElems),
        };
      }

      return {type: "valid", data: convertCodepointToBinary(elem)};
    };

    const raiseInvalidChardataError = () => {
      Interpreter.raiseBifError("badarg", "unicode", "characters_to_list", [
        data,
      ]);
    };

    // Main logic

    // Guard: reject non-list, non-binary input early
    const isBinary = Type.isBinary(data);
    const isList = Type.isList(data);

    if (!isBinary && !isList) {
      raiseInvalidChardataError();
    }

    // Fast path for binary input
    if (isBinary) {
      const text = Bitstring.toText(data);

      if (text === false) {
        return handleInvalidUtf8FromBinary(data);
      }

      const codepoints = convertBinaryToCodepoints(data, text);

      return Type.list(codepoints);
    }

    // List path (guaranteed to be list at this point)
    const flatInput = Erlang_Unicode["_flatten_chardata/1"](data);

    if (flatInput === null) {
      raiseInvalidChardataError();
    }

    const flatData = Type.listToArray(flatInput);
    const chunks = [];

    // Process elements: concatenate all valid data first, then convert to codepoints.
    for (let i = 0; i < flatData.length; ++i) {
      const remainingElems = flatData.slice(i + 1);
      const result = processElement(flatData[i], chunks, remainingElems);

      if (
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        result.type === "utf8error" ||
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        result.type === "codepointerror"
      ) {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        return result.data;
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      if (result.type === "invalid") {
        raiseInvalidChardataError();
      }

      // result.type === "valid" - accumulate
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      chunks.push(result.data);
    }

    // All elements valid - concatenate and convert to codepoints
    if (chunks.length === 0) {
      return Type.list([]);
    }

    const binary = Bitstring.concat(chunks);
    const codepoints = convertBinaryToCodepoints(binary);

    return Type.list(codepoints);
  },
  // End characters_to_list/1
  // Deps: [:unicode._flatten_chardata/1]

  // Start characters_to_nfc_binary/1
  "characters_to_nfc_binary/1": (data) => {
    // Helpers

    // Scans forward once to find the longest valid UTF-8 prefix.
    // Validates UTF-8 by checking byte structure, decoding code points,
    // and rejecting overlong encodings, surrogates, and out-of-range values.
    // Time complexity: O(n) where n is the number of bytes.
    const findValidUtf8Length = (bytes) => {
      // Checks if a byte is a valid UTF-8 continuation byte (10xxxxxx).
      const isValidContinuation = (byte) => (byte & 0xc0) === 0x80;

      // Validates that a code point is within UTF-8 rules:
      // - Not an overlong encoding (using more bytes than necessary)
      // - Not a UTF-16 surrogate (U+D800–U+DFFF)
      // - Not above maximum Unicode (U+10FFFF)
      const isValidCodePoint = (codePoint, encodingLength) => {
        // Check for overlong encodings (security issue)
        const minValueForLength = [0, 0, 0x80, 0x800, 0x10000];
        if (codePoint < minValueForLength[encodingLength]) return false;

        // Reject UTF-16 surrogates (U+D800–U+DFFF)
        if (codePoint >= 0xd800 && codePoint <= 0xdfff) return false;

        // Reject code points beyond Unicode range (> U+10FFFF)
        if (codePoint > 0x10ffff) return false;

        return true;
      };

      // Validates a complete UTF-8 sequence at the given position.
      // Checks: sufficient bytes, valid continuations, and valid code point.
      const isValidSequence = (start, length) => {
        // Check if we have enough bytes
        if (start + length > bytes.length) return false;

        // Verify all continuation bytes have correct pattern (10xxxxxx)
        for (let i = 1; i < length; i++) {
          if (!isValidContinuation(bytes[start + i])) return false;
        }

        // Decode and validate the code point value
        const codePoint = Bitstring.decodeUtf8CodePoint(bytes, start, length);

        return isValidCodePoint(codePoint, length);
      };

      // Main loop: scan forward, validating each sequence
      let pos = 0;

      while (pos < bytes.length) {
        const seqLength = Bitstring.getUtf8SequenceLength(bytes[pos]);
        if (seqLength === false || !isValidSequence(pos, seqLength)) break;
        pos += seqLength;
      }

      return pos;
    };

    // Validates that rest is a list containing a binary (from invalid UTF-8).
    // Raises ArgumentError if it's a list of invalid codepoints instead.
    const validateListRest = (rest) => {
      if (Type.isEmptyList(rest) || !Type.isBinary(Type.listHead(rest))) {
        Interpreter.raiseBifError(
          "badarg",
          "unicode",
          "characters_to_nfc_binary",
          [data],
        );
      }
    };

    // Handles error tuples from the chardata conversion.
    // Distinguishes between invalid codepoints (raises ArgumentError) and
    // invalid UTF-8 (returns error tuple with normalized prefix).
    const handleConversionError = (tag, prefix, rest) => {
      const textPrefix = Bitstring.toText(prefix);

      const normalizedPrefix =
        textPrefix === false
          ? prefix
          : Type.bitstring(textPrefix.normalize("NFC"));

      if (Type.isList(rest)) {
        validateListRest(rest);

        // The head of rest is the binary with invalid UTF-8
        return Type.tuple([tag, normalizedPrefix, Type.listHead(rest)]);
      }

      return Type.tuple([tag, normalizedPrefix, rest]);
    };

    // Handles valid binary input with invalid UTF-8 bytes.
    // Finds the UTF-8 validity boundary, normalizes the valid prefix,
    // and returns error tuple with normalized prefix and invalid remainder.
    const handleInvalidUtf8 = (bytes) => {
      const validLength = findValidUtf8Length(bytes);
      const validPrefix = Bitstring.fromBytes(bytes.slice(0, validLength));
      const invalidRest = Bitstring.fromBytes(bytes.slice(validLength));
      const validText = Bitstring.toText(validPrefix);
      const normalizedPrefix = Type.bitstring(validText.normalize("NFC"));

      return Type.tuple([Type.atom("error"), normalizedPrefix, invalidRest]);
    };

    // Main logic

    const converted = Erlang_Unicode["_chardata_to_utf8_binary/1"](data);

    if (converted === null) {
      Interpreter.raiseBifError(
        "badarg",
        "unicode",
        "characters_to_nfc_binary",
        [data],
      );
    }

    // The conversion returns either a binary (success) or an error tuple
    if (Type.isTuple(converted)) {
      return handleConversionError(
        Type.tupleGet(converted, 0),
        Type.tupleGet(converted, 1),
        Type.tupleGet(converted, 2),
      );
    }

    // Valid binary - check for UTF-8 validity then normalize
    const text = Bitstring.toText(converted);

    if (text === false) {
      const bytes = Bitstring.toBytes(converted);
      return handleInvalidUtf8(bytes);
    }

    const normalized = text.normalize("NFC");

    return Type.bitstring(normalized);
  },
  // End characters_to_nfc_binary/1
  // Deps: [:unicode._chardata_to_utf8_binary/1]

  // Start characters_to_nfc_list/1
  "characters_to_nfc_list/1": (chardata) => {
    // Helpers

    // Converts a binary to NFC-normalized list of codepoints.
    // Uses JavaScript's String.normalize('NFC') for canonical composition.
    // Pass preDecodedText for performance - avoids redundant UTF-8 decoding.
    const convertBinaryToNormalizedCodepoints = (
      binary,
      preDecodedText = null,
    ) => {
      const text =
        preDecodedText !== null ? preDecodedText : Bitstring.toText(binary);

      const normalized = text.normalize("NFC");

      return Array.from(normalized).map((char) =>
        Type.integer(char.codePointAt(0)),
      );
    };

    // Converts a single codepoint integer to a UTF-8 encoded binary.
    const convertCodepointToBinary = (codepoint) => {
      const segment = Type.bitstringSegment(codepoint, {type: "utf8"});
      return Bitstring.fromSegments([segment]);
    };

    // Creates an error tuple: {:error, normalized_so_far, rest}
    const createErrorTuple = (normalizedCodepoints, rest) => {
      return Type.tuple([
        Type.atom("error"),
        Type.list(normalizedCodepoints),
        rest,
      ]);
    };

    // Handles invalid UTF-8 errors. Always returns error tuple (invalid UTF-8
    // in binaries returns tuples, not exceptions), even if no valid data exists.
    const handleInvalidUtf8 = (chunks, invalidBinary) => {
      // Early return for no valid prefix
      if (chunks.length === 0) {
        return createErrorTuple([], invalidBinary);
      }

      // Normalize valid prefix and return error tuple
      const validBinary = Bitstring.concat(chunks);
      const codepoints = convertBinaryToNormalizedCodepoints(validBinary);

      return createErrorTuple(codepoints, invalidBinary);
    };

    // Processes a single list element, validating and accumulating it.
    // Returns { type, data } object: type is 'valid', 'error', or 'invalid'.
    const processElement = (elem, chunks) => {
      // Guard: reject invalid types
      if (!Type.isBinary(elem) && !Type.isInteger(elem)) {
        return {type: "invalid"};
      }

      // Process binary elements (no nested ifs - use ternary for early exit)
      if (Type.isBinary(elem)) {
        const text = Bitstring.toText(elem);

        return text === false
          ? {type: "error", data: handleInvalidUtf8(chunks, elem)}
          : {type: "valid", data: elem};
      }

      // Process integer elements (guaranteed integer at this point)
      const isValidCodepoint = Bitstring.validateCodePoint(
        Type.integerToBigInt(elem),
      );
      if (!isValidCodepoint) {
        raiseInvalidChardataError();
      }

      return {type: "valid", data: convertCodepointToBinary(elem)};
    };

    const raiseInvalidChardataError = () => {
      Interpreter.raiseBifError("badarg", "unicode", "characters_to_nfc_list", [
        chardata,
      ]);
    };

    // Main logic

    // Guard: reject non-list, non-binary input early
    const isBinary = Type.isBinary(chardata);
    const isList = Type.isList(chardata);

    if (!isBinary && !isList) {
      raiseInvalidChardataError();
    }

    // Fast path for binary input
    if (isBinary) {
      const result = Erlang_Unicode["characters_to_nfc_binary/1"](chardata);

      if (Type.isTuple(result)) {
        const prefixBin = Type.tupleGet(result, 1);
        const rest = Type.tupleGet(result, 2);
        const prefixText = Bitstring.toText(prefixBin);

        const prefixCodepoints =
          prefixText === false
            ? []
            : convertBinaryToNormalizedCodepoints(prefixBin, prefixText);

        return createErrorTuple(prefixCodepoints, rest);
      }

      const codepoints = convertBinaryToNormalizedCodepoints(result);

      return Type.list(codepoints);
    }

    // List path (guaranteed to be list at this point)
    const flatInput = Erlang_Unicode["_flatten_chardata/1"](chardata);

    if (flatInput === null) {
      raiseInvalidChardataError();
    }

    const chunks = [];

    // Process elements: concatenate all valid data first (combining characters
    // may span multiple elements), then normalize. O(n) single pass.
    for (const elem of Type.listItems(flatInput)) {
      const result = processElement(elem, chunks);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      if (result.type === "error") {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        return result.data;
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      if (result.type === "invalid") {
        raiseInvalidChardataError();
      }

      // result.type === "valid" - accumulate
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      chunks.push(result.data);
    }

    // All elements valid - concatenate, normalize, and return
    const binary = Bitstring.concat(chunks);
    const codepoints = convertBinaryToNormalizedCodepoints(binary);

    return Type.list(codepoints);
  },
  // End characters_to_nfc_list/1
  // Deps: [:unicode._flatten_chardata/1, :unicode.characters_to_nfc_binary/1]

  // Start characters_to_nfd_binary/1
  "characters_to_nfd_binary/1": (data) => {
    // Helpers

    // Scans forward once to find the longest valid UTF-8 prefix.
    // Validates UTF-8 by checking byte structure, decoding code points,
    // and rejecting overlong encodings, surrogates, and out-of-range values.
    // Time complexity: O(n) where n is the number of bytes.
    const findValidUtf8Length = (bytes) => {
      // Checks if a byte is a valid UTF-8 continuation byte (10xxxxxx).
      const isValidContinuation = (byte) => (byte & 0xc0) === 0x80;

      // Validates that a code point is within UTF-8 rules:
      // - Not an overlong encoding (using more bytes than necessary)
      // - Not a UTF-16 surrogate (U+D800–U+DFFF)
      // - Not above maximum Unicode (U+10FFFF)
      const isValidCodePoint = (codePoint, encodingLength) => {
        // Check for overlong encodings (security issue)
        const minValueForLength = [0, 0, 0x80, 0x800, 0x10000];
        if (codePoint < minValueForLength[encodingLength]) return false;

        // Reject UTF-16 surrogates (U+D800–U+DFFF)
        if (codePoint >= 0xd800 && codePoint <= 0xdfff) return false;

        // Reject code points beyond Unicode range (> U+10FFFF)
        if (codePoint > 0x10ffff) return false;

        return true;
      };

      // Validates a complete UTF-8 sequence at the given position.
      // Checks: sufficient bytes, valid continuations, and valid code point.
      const isValidSequence = (start, length) => {
        // Check if we have enough bytes
        if (start + length > bytes.length) return false;

        // Verify all continuation bytes have correct pattern (10xxxxxx)
        for (let i = 1; i < length; i++) {
          if (!isValidContinuation(bytes[start + i])) return false;
        }

        // Decode and validate the code point value
        const codePoint = Bitstring.decodeUtf8CodePoint(bytes, start, length);

        return isValidCodePoint(codePoint, length);
      };

      // Main loop: scan forward, validating each sequence
      let pos = 0;
      while (pos < bytes.length) {
        const seqLength = Bitstring.getUtf8SequenceLength(bytes[pos]);
        if (seqLength === false || !isValidSequence(pos, seqLength)) break;
        pos += seqLength;
      }

      return pos;
    };

    // Validates that rest is a list containing a binary (from invalid UTF-8).
    // Raises ArgumentError if it's a list of invalid codepoints instead.
    const validateListRest = (rest) => {
      if (Type.isEmptyList(rest) || !Type.isBinary(Type.listHead(rest))) {
        Interpreter.raiseBifError(
          "badarg",
          "unicode",
          "characters_to_nfd_binary",
          [data],
        );
      }
    };

    // Handles error tuples from the chardata conversion.
    // Distinguishes between invalid codepoints (raises ArgumentError) and
    // invalid UTF-8 (returns error tuple with normalized prefix).
    const handleConversionError = (tag, prefix, rest) => {
      const textPrefix = Bitstring.toText(prefix);

      const normalizedPrefix =
        textPrefix === false
          ? prefix
          : Type.bitstring(textPrefix.normalize("NFD"));

      if (Type.isList(rest)) {
        validateListRest(rest);

        // The head of rest is the binary with invalid UTF-8
        return Type.tuple([tag, normalizedPrefix, Type.listHead(rest)]);
      }

      return Type.tuple([tag, normalizedPrefix, rest]);
    };

    // Handles valid binary input with invalid UTF-8 bytes.
    // Finds the UTF-8 validity boundary, normalizes the valid prefix,
    // and returns error tuple with normalized prefix and invalid remainder.
    const handleInvalidUtf8 = (bytes) => {
      const validLength = findValidUtf8Length(bytes);
      const validPrefix = Bitstring.fromBytes(bytes.slice(0, validLength));
      const invalidRest = Bitstring.fromBytes(bytes.slice(validLength));
      const validText = Bitstring.toText(validPrefix);

      const normalizedPrefix = Type.bitstring(validText.normalize("NFD"));

      return Type.tuple([Type.atom("error"), normalizedPrefix, invalidRest]);
    };

    // Main logic

    const converted = Erlang_Unicode["_chardata_to_utf8_binary/1"](data);

    if (converted === null) {
      Interpreter.raiseBifError(
        "badarg",
        "unicode",
        "characters_to_nfd_binary",
        [data],
      );
    }

    // The conversion returns either a binary (success) or an error tuple
    if (Type.isTuple(converted)) {
      return handleConversionError(
        Type.tupleGet(converted, 0),
        Type.tupleGet(converted, 1),
        Type.tupleGet(converted, 2),
      );
    }

    // Valid binary - check for UTF-8 validity then normalize
    const text = Bitstring.toText(converted);

    if (text === false) {
      const bytes = Bitstring.toBytes(converted);
      return handleInvalidUtf8(bytes);
    }

    const normalized = text.normalize("NFD");

    return Type.bitstring(normalized);
  },
  // End characters_to_nfd_binary/1
  // Deps: [:unicode._chardata_to_utf8_binary/1]

  // Start characters_to_nfkc_binary/1
  "characters_to_nfkc_binary/1": (data) => {
    // Helpers

    // Scans forward once to find the longest valid UTF-8 prefix.
    // Validates UTF-8 by checking byte structure, decoding code points,
    // and rejecting overlong encodings, surrogates, and out-of-range values.
    // Time complexity: O(n) where n is the number of bytes.
    const findValidUtf8Length = (bytes) => {
      // Checks if a byte is a valid UTF-8 continuation byte (10xxxxxx).
      const isValidContinuation = (byte) => (byte & 0xc0) === 0x80;

      // Validates that a code point is within UTF-8 rules:
      // - Not an overlong encoding (using more bytes than necessary)
      // - Not a UTF-16 surrogate (U+D800–U+DFFF)
      // - Not above maximum Unicode (U+10FFFF)
      const isValidCodePoint = (codePoint, encodingLength) => {
        // Check for overlong encodings (security issue)
        const minValueForLength = [0, 0, 0x80, 0x800, 0x10000];
        if (codePoint < minValueForLength[encodingLength]) return false;

        // Reject UTF-16 surrogates (U+D800–U+DFFF)
        if (codePoint >= 0xd800 && codePoint <= 0xdfff) return false;

        // Reject code points beyond Unicode range (> U+10FFFF)
        if (codePoint > 0x10ffff) return false;

        return true;
      };

      // Validates a complete UTF-8 sequence at the given position.
      // Checks: sufficient bytes, valid continuations, and valid code point.
      const isValidSequence = (start, length) => {
        // Check if we have enough bytes
        if (start + length > bytes.length) return false;

        // Verify all continuation bytes have correct pattern (10xxxxxx)
        for (let i = 1; i < length; i++) {
          if (!isValidContinuation(bytes[start + i])) return false;
        }

        // Decode and validate the code point value
        const codePoint = Bitstring.decodeUtf8CodePoint(bytes, start, length);
        return isValidCodePoint(codePoint, length);
      };

      // Main loop: scan forward, validating each sequence
      let pos = 0;
      while (pos < bytes.length) {
        const seqLength = Bitstring.getUtf8SequenceLength(bytes[pos]);
        if (seqLength === false || !isValidSequence(pos, seqLength)) break;
        pos += seqLength;
      }

      return pos;
    };

    // Validates that rest is a list containing a binary (from invalid UTF-8).
    // Raises ArgumentError if it's a list of invalid codepoints instead.
    const validateListRest = (rest) => {
      if (Type.isEmptyList(rest) || !Type.isBinary(Type.listHead(rest))) {
        Interpreter.raiseBifError(
          "badarg",
          "unicode",
          "characters_to_nfkc_binary",
          [data],
        );
      }
    };

    // Handles error tuples from the chardata conversion.
    // Distinguishes between invalid codepoints (raises ArgumentError) and
    // invalid UTF-8 (returns error tuple with normalized prefix).
    const handleConversionError = (tag, prefix, rest) => {
      const textPrefix = Bitstring.toText(prefix);

      const normalizedPrefix =
        textPrefix === false
          ? prefix
          : Type.bitstring(textPrefix.normalize("NFKC"));

      if (Type.isList(rest)) {
        validateListRest(rest);

        // The head of rest is the binary with invalid UTF-8
        return Type.tuple([tag, normalizedPrefix, Type.listHead(rest)]);
      }

      return Type.tuple([tag, normalizedPrefix, rest]);
    };

    // Handles valid binary input with invalid UTF-8 bytes.
    // Finds the UTF-8 validity boundary, normalizes the valid prefix,
    // and returns error tuple with normalized prefix and invalid remainder.
    const handleInvalidUtf8 = (bytes) => {
      const validLength = findValidUtf8Length(bytes);
      const validPrefix = Bitstring.fromBytes(bytes.slice(0, validLength));
      const invalidRest = Bitstring.fromBytes(bytes.slice(validLength));
      const validText = Bitstring.toText(validPrefix);
      const normalizedPrefix = Type.bitstring(validText.normalize("NFKC"));

      return Type.tuple([Type.atom("error"), normalizedPrefix, invalidRest]);
    };

    // Main logic

    const converted = Erlang_Unicode["_chardata_to_utf8_binary/1"](data);

    if (converted === null) {
      Interpreter.raiseBifError(
        "badarg",
        "unicode",
        "characters_to_nfkc_binary",
        [data],
      );
    }

    // The conversion returns either a binary (success) or an error tuple
    if (Type.isTuple(converted)) {
      return handleConversionError(
        Type.tupleGet(converted, 0),
        Type.tupleGet(converted, 1),
        Type.tupleGet(converted, 2),
      );
    }

    const text = Bitstring.toText(converted);

    // Valid binary - check for UTF-8 validity then normalize
    if (text === false) {
      const bytes = Bitstring.toBytes(converted);
      return handleInvalidUtf8(bytes);
    }

    const normalized = text.normalize("NFKC");

    return Type.bitstring(normalized);
  },
  // End characters_to_nfkc_binary/1
  // Deps: [:unicode._chardata_to_utf8_binary/1]

  // Start characters_to_nfkd_binary/1
  "characters_to_nfkd_binary/1": (data) => {
    // Helpers

    // Scans forward once to find the longest valid UTF-8 prefix.
    // Validates UTF-8 by checking byte structure, decoding code points,
    // and rejecting overlong encodings, surrogates, and out-of-range values.
    // Time complexity: O(n) where n is the number of bytes.
    const findValidUtf8Length = (bytes) => {
      // Checks if a byte is a valid UTF-8 continuation byte (10xxxxxx).
      const isValidContinuation = (byte) => (byte & 0xc0) === 0x80;

      // Validates that a code point is within UTF-8 rules:
      // - Not an overlong encoding (using more bytes than necessary)
      // - Not a UTF-16 surrogate (U+D800–U+DFFF)
      // - Not above maximum Unicode (U+10FFFF)
      const isValidCodePoint = (codePoint, encodingLength) => {
        // Check for overlong encodings (security issue)
        const minValueForLength = [0, 0, 0x80, 0x800, 0x10000];
        if (codePoint < minValueForLength[encodingLength]) return false;

        // Reject UTF-16 surrogates (U+D800–U+DFFF)
        if (codePoint >= 0xd800 && codePoint <= 0xdfff) return false;

        // Reject code points beyond Unicode range (> U+10FFFF)
        if (codePoint > 0x10ffff) return false;

        return true;
      };

      // Validates a complete UTF-8 sequence at the given position.
      // Checks: sufficient bytes, valid continuations, and valid code point.
      const isValidSequence = (start, length) => {
        // Check if we have enough bytes
        if (start + length > bytes.length) return false;

        // Verify all continuation bytes have correct pattern (10xxxxxx)
        for (let i = 1; i < length; i++) {
          if (!isValidContinuation(bytes[start + i])) {
            return false;
          }
        }

        // Decode and validate the code point value
        const codePoint = Bitstring.decodeUtf8CodePoint(bytes, start, length);

        return isValidCodePoint(codePoint, length);
      };

      // Main loop: scan forward, validating each sequence
      let pos = 0;
      while (pos < bytes.length) {
        const seqLength = Bitstring.getUtf8SequenceLength(bytes[pos]);
        if (seqLength === false || !isValidSequence(pos, seqLength)) break;
        pos += seqLength;
      }

      return pos;
    };

    // Validates that rest is a list containing a binary (from invalid UTF-8).
    // Raises ArgumentError if it's a list of invalid codepoints instead.
    const validateListRest = (rest) => {
      if (Type.isEmptyList(rest) || !Type.isBinary(Type.listHead(rest))) {
        Interpreter.raiseBifError(
          "badarg",
          "unicode",
          "characters_to_nfkd_binary",
          [data],
        );
      }
    };

    // Handles error tuples from the chardata conversion.
    // Distinguishes between invalid codepoints (raises ArgumentError) and
    // invalid UTF-8 (returns error tuple with normalized prefix).
    const handleConversionError = (tag, prefix, rest) => {
      const textPrefix = Bitstring.toText(prefix);

      const normalizedPrefix =
        textPrefix === false
          ? prefix
          : Type.bitstring(textPrefix.normalize("NFKD"));

      if (Type.isList(rest)) {
        validateListRest(rest);

        // The head of rest is the binary with invalid UTF-8
        return Type.tuple([tag, normalizedPrefix, Type.listHead(rest)]);
      }

      return Type.tuple([tag, normalizedPrefix, rest]);
    };

    // Handles valid binary input with invalid UTF-8 bytes.
    // Finds the UTF-8 validity boundary, normalizes the valid prefix,
    // and returns error tuple with normalized prefix and invalid remainder.
    const handleInvalidUtf8 = (bytes) => {
      const validLength = findValidUtf8Length(bytes);
      const validPrefix = Bitstring.fromBytes(bytes.slice(0, validLength));
      const invalidRest = Bitstring.fromBytes(bytes.slice(validLength));
      const validText = Bitstring.toText(validPrefix);
      const normalizedPrefix = Type.bitstring(validText.normalize("NFKD"));

      return Type.tuple([Type.atom("error"), normalizedPrefix, invalidRest]);
    };

    // Main logic

    const converted = Erlang_Unicode["_chardata_to_utf8_binary/1"](data);

    if (converted === null) {
      Interpreter.raiseBifError(
        "badarg",
        "unicode",
        "characters_to_nfkd_binary",
        [data],
      );
    }

    // The conversion returns either a binary (success) or an error tuple
    if (Type.isTuple(converted)) {
      return handleConversionError(
        Type.tupleGet(converted, 0),
        Type.tupleGet(converted, 1),
        Type.tupleGet(converted, 2),
      );
    }

    // Valid binary - check for UTF-8 validity then normalize
    const text = Bitstring.toText(converted);
    if (text === false) {
      const bytes = Bitstring.toBytes(converted);
      return handleInvalidUtf8(bytes);
    }

    const normalized = text.normalize("NFKD");

    return Type.bitstring(normalized);
  },
  // End characters_to_nfkd_binary/1
  // Deps: [:unicode._chardata_to_utf8_binary/1]
};

export default Erlang_Unicode;
