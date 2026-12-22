"use strict";

import ERTS from "./erts.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import Interpreter from "./interpreter.mjs";
import Type from "./type.mjs";

export default class Bitstring {
  // Lazy for the same reason ERTS.INIT_PID is: bitstring and erts import one another, so reading
  // ERTS here at class-initializer time reads it before it exists whenever a bundle's import
  // order reaches bitstring first. Deferring to first use puts the read after every module in
  // the cycle has finished evaluating, whatever order they went in.
  static #decoderValue = null;

  static get #decoder() {
    if (!$.#decoderValue) {
      $.#decoderValue = ERTS.utf8Decoder;
    }

    return $.#decoderValue;
  }

  static #encoder = new TextEncoder("utf-8");

  // The smallest code point a UTF-8 sequence of each byte count may encode; a smaller one is an
  // overlong encoding.
  static #utf8MinCodePoints = [null, 0, 0x80, 0x800, 0x10000];

  static calculateBitCount(bitstring) {
    if (bitstring.bytes !== null) {
      const completeByteCount =
        bitstring.leftoverBitCount === 0
          ? bitstring.bytes.length
          : bitstring.bytes.length - 1;

      return 8 * completeByteCount + bitstring.leftoverBitCount;
    }

    return 8 * $.calculateTextByteCount(bitstring.text);
  }

  static calculateSegmentBitCount(segment) {
    const size = $.resolveSegmentSize(segment);
    if (size === null) return null;

    const unit = $.resolveSegmentUnit(segment);
    if (unit === null) return null;

    return size * unit;
  }

  static calculateTextByteCount(text) {
    return $.#encoder.encode(text).length;
  }

  // Performs structural comparison of two bitstrings consistent with Elixir's behavior.
  // See: https://hexdocs.pm/elixir/main/Kernel.html#module-structural-comparison
  // "Bitstrings are compared byte by byte, incomplete bytes are compared bit by bit."
  // Returns -1 if bitstring1 < bitstring2, 0 if equal, 1 if bitstring1 > bitstring2
  static compare(bitstring1, bitstring2) {
    // Fast path: text-based comparison for identical text representations.
    // Text is false once the bytes failed to decode, so only a string takes it.
    if (
      typeof bitstring1.text === "string" &&
      typeof bitstring2.text === "string"
    ) {
      if (
        bitstring1.text === bitstring2.text &&
        bitstring1.leftoverBitCount === bitstring2.leftoverBitCount
      ) {
        return 0;
      }
      // If both are text-based but different, fall through to byte comparison
    }

    // Ensure both bitstrings have bytes representation
    $.maybeSetBytesFromText(bitstring1);
    $.maybeSetBytesFromText(bitstring2);

    const bytes1 = bitstring1.bytes;
    const bytes2 = bitstring2.bytes;
    const leftover1 = bitstring1.leftoverBitCount;
    const leftover2 = bitstring2.leftoverBitCount;

    // Fast path: if both have no leftover bits, use optimized byte array comparison
    if (leftover1 === 0 && leftover2 === 0) {
      const len1 = bytes1.length;
      const len2 = bytes2.length;
      const minLen = Math.min(len1, len2);

      // Compare bytes in chunks for better performance
      let i = 0;

      // Process 4 bytes at a time when possible (unrolled loop)
      const end4 = minLen - (minLen % 4);
      for (; i < end4; i += 4) {
        if (bytes1[i] !== bytes2[i]) return bytes1[i] < bytes2[i] ? -1 : 1;
        if (bytes1[i + 1] !== bytes2[i + 1])
          return bytes1[i + 1] < bytes2[i + 1] ? -1 : 1;
        if (bytes1[i + 2] !== bytes2[i + 2])
          return bytes1[i + 2] < bytes2[i + 2] ? -1 : 1;
        if (bytes1[i + 3] !== bytes2[i + 3])
          return bytes1[i + 3] < bytes2[i + 3] ? -1 : 1;
      }

      // Handle remaining bytes
      for (; i < minLen; i++) {
        if (bytes1[i] !== bytes2[i]) {
          return bytes1[i] < bytes2[i] ? -1 : 1;
        }
      }

      // All common bytes are equal, compare lengths
      return len1 === len2 ? 0 : len1 < len2 ? -1 : 1;
    }

    // Complex case: handle leftover bits
    const completeBytes1 = leftover1 === 0 ? bytes1.length : bytes1.length - 1;
    const completeBytes2 = leftover2 === 0 ? bytes2.length : bytes2.length - 1;
    const minCompleteBytes = Math.min(completeBytes1, completeBytes2);

    // Compare complete bytes first
    for (let i = 0; i < minCompleteBytes; i++) {
      if (bytes1[i] !== bytes2[i]) {
        return bytes1[i] < bytes2[i] ? -1 : 1;
      }
    }

    // Handle case where one bitstring has more complete bytes
    if (completeBytes1 !== completeBytes2) {
      const isFirstLonger = completeBytes1 > completeBytes2;
      const longerBytes = isFirstLonger ? bytes1 : bytes2;
      const shorterLeftover = isFirstLonger ? leftover2 : leftover1;
      const nextByte = longerBytes[minCompleteBytes];

      if (shorterLeftover === 0) {
        // Shorter bitstring has no more bits
        return isFirstLonger ? 1 : -1;
      }

      // Compare next byte from longer with leftover bits from shorter
      const shorterBytes = isFirstLonger ? bytes2 : bytes1;
      const shorterLastByte = shorterBytes[shorterBytes.length - 1];
      const mask = 0xff << (8 - shorterLeftover);
      const shorterMasked = shorterLastByte & mask;

      if (nextByte !== shorterMasked) {
        const result = nextByte < shorterMasked ? -1 : 1;
        return isFirstLonger ? result : -result;
      }

      // Equal up to leftover bits, longer one wins
      return isFirstLonger ? 1 : -1;
    }

    // Both have same number of complete bytes, compare leftover bits
    if (leftover1 === 0) {
      return leftover2 === 0 ? 0 : -1;
    }
    if (leftover2 === 0) {
      return 1;
    }

    // Both have leftover bits
    const lastByte1 = bytes1[bytes1.length - 1];
    const lastByte2 = bytes2[bytes2.length - 1];
    const minLeftover = Math.min(leftover1, leftover2);
    const mask = 0xff << (8 - minLeftover);
    const masked1 = lastByte1 & mask;
    const masked2 = lastByte2 & mask;

    if (masked1 !== masked2) {
      return masked1 < masked2 ? -1 : 1;
    }

    // Common bits equal, more leftover bits wins
    return leftover1 === leftover2 ? 0 : leftover1 < leftover2 ? -1 : 1;
  }

  static concat(bitstrings) {
    // Fast path: if a single bitstring is given return it as is
    if (bitstrings.length === 1) {
      return bitstrings[0];
    }

    // Fast path: if all bitstrings hold decoded text join them
    // (text is false once the bytes failed to decode, so only a string takes it)
    // Notice: this also covers the case when an empty array is given (an empty bitstring is returned)
    if (bitstrings.every((bs) => typeof bs.text === "string")) {
      const text = bitstrings.map((bs) => bs.text).join("");
      return $.fromText(text);
    }

    bitstrings.forEach((bs) => $.maybeSetBytesFromText(bs));

    // Fast path: no bitstrings with leftover bits
    if (bitstrings.every((bs) => bs.leftoverBitCount === 0)) {
      return $.#concatBitstringsWithoutLeftoverBits(bitstrings);
    }

    // Complex case: handle leftover bits

    const totalBitCount = bitstrings.reduce(
      (acc, bs) => acc + $.calculateBitCount(bs),
      0,
    );

    const resultByteCount = Math.ceil(totalBitCount / 8);
    const resultLeftoverBitCount = totalBitCount % 8;
    const resultBytes = new Uint8Array(resultByteCount);

    let bitOffset = 0;

    for (let i = 0; i < bitstrings.length; i++) {
      const bs = bitstrings[i];
      const bsBitCount = $.calculateBitCount(bs);

      if (bsBitCount === 0) continue;

      const byteOffset = bitOffset >>> 3; // Integer division by 8

      if (bitOffset % 8 === 0) {
        // If we're at a byte boundary, we can use a fast path
        $.#appendBitstringAtByteBoundary(resultBytes, byteOffset, bs);
      } else {
        // We're not at a byte boundary - need to shift bits
        $.#appendBitstringNotAtByteBoundary(
          resultBytes,
          byteOffset,
          bitOffset,
          bs,
        );
      }

      bitOffset += bsBitCount;
    }

    return {
      type: "bitstring",
      text: null,
      bytes: resultBytes,
      leftoverBitCount: resultLeftoverBitCount,
      hex: null,
    };
  }

  // TODO: support utf8, utf16, utf32 modifiers
  static decodeSegmentChunk(segment, chunk) {
    let endianness, signedness;

    switch (segment.type) {
      case "binary":
      case "bitstring":
        return chunk;

      case "float":
        endianness = segment.endianness || "big";
        return $.toFloat(chunk, endianness);

      case "integer":
        signedness = segment.signedness || "unsigned";
        endianness = segment.endianness || "big";
        return $.toInteger(chunk, signedness, endianness);

      // The chunk holds exactly the sequence measured by utf8SegmentBitCount(),
      // so it decodes to the one code point the segment matched.
      case "utf8":
        $.maybeSetBytesFromText(chunk);

        return Type.integer($.#decoder.decode(chunk.bytes).codePointAt(0));

      default:
        throw new HologramInterpreterError(
          `${segment.type} segment type modifier is not yet implemented in Hologram`,
        );
    }
  }

  // Decodes a UTF-8 sequence starting at the given position.
  // Returns the decoded Unicode code point value.
  // bytes: Uint8Array containing the UTF-8 encoded data
  // start: byte index where the sequence begins
  // length: number of bytes in the UTF-8 sequence (1-4)
  static decodeUtf8CodePoint(bytes, start, length) {
    if (length === 1) return bytes[start];

    // First byte masks: 2-byte=0x1f, 3-byte=0x0f, 4-byte=0x07
    const firstByteMasks = {2: 0x1f, 3: 0x0f, 4: 0x07};

    let codePoint = bytes[start] & firstByteMasks[length];

    // Process continuation bytes (all use 0x3f mask, shift by 6 each)
    for (let i = 1; i < length; i++) {
      codePoint = (codePoint << 6) | (bytes[start + i] & 0x3f);
    }

    return codePoint;
  }

  // The map key of a bitstring (see Type.encodeMapKey()). Text keys by its length and content, and
  // a bitstring that isn't text by its hex form. The length isn't what keeps the items of a list or
  // tuple key apart, since those keys write each item with its own length. The format stays, because
  // saved answer slots hold it (see DataLayer).
  static encodeMapKey(bitstring) {
    const text = $.#serializableText(bitstring);

    return text === null
      ? $.#serializeAsHex(bitstring)
      : `s${text.length}:${text}`;
  }

  // Returns null when the BEAM can build the segment, otherwise the parts of the error the BEAM
  // raises: {reason, segmentType, tag, value}, where reason is "badarg" or "system_limit" and the
  // rest is the cause. Checks run in the BEAM's order: the size first, then the value against
  // the segment's type. Never throws, whatever the size term holds.
  static findSegmentFailure(segment) {
    // The BEAM names a bitstring segment binary in its errors.
    const segmentType = segment.type === "bitstring" ? "binary" : segment.type;

    if (segment.size !== null) {
      if (segment.size.type !== "integer" || segment.size.value < 0n) {
        return $.#segmentFailure(segmentType, "size", segment.size);
      }

      if ($.#isSegmentSizeTooLarge(segment)) {
        return $.#segmentFailure(
          segmentType,
          "size",
          segment.size,
          "system_limit",
        );
      }
    }

    switch (segment.type) {
      case "binary":
      case "bitstring":
        return $.#findBinarySegmentFailure(segment, segmentType);

      case "float":
        return $.#findFloatSegmentFailure(segment);

      case "integer":
        return segment.value.type === "integer"
          ? null
          : $.#segmentFailure(segmentType, "type", segment.value);

      case "utf8":
      case "utf16":
      case "utf32":
        return $.#findUtfSegmentFailure(segment);
    }

    return null;
  }

  static fromBits(bits) {
    const bitCount = bits.length;
    const byteCount = Math.ceil(bitCount / 8);
    const leftoverBitCount = bitCount % 8;
    const bytes = new Uint8Array(byteCount);

    // Process 8 bytes at a time when possible
    let byteIndex = 0;
    let bitIndex = 0;

    // Fast path for byte-aligned chunks
    while (bitIndex + 8 <= bitCount) {
      bytes[byteIndex++] =
        (bits[bitIndex] << 7) |
        (bits[bitIndex + 1] << 6) |
        (bits[bitIndex + 2] << 5) |
        (bits[bitIndex + 3] << 4) |
        (bits[bitIndex + 4] << 3) |
        (bits[bitIndex + 5] << 2) |
        (bits[bitIndex + 6] << 1) |
        bits[bitIndex + 7];
      bitIndex += 8;
    }

    // Handle remaining bits if any
    if (bitIndex < bitCount) {
      let lastByte = 0;

      for (let j = 0; j < leftoverBitCount; j++) {
        if (bits[bitIndex + j]) {
          lastByte |= 1 << (7 - j);
        }
      }
      bytes[byteIndex] = lastByte;
    }

    return {
      type: "bitstring",
      text: null,
      bytes,
      leftoverBitCount,
      hex: null,
    };
  }

  static fromBytes(bytes) {
    const uint8Bytes =
      bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);

    return {
      type: "bitstring",
      text: null,
      bytes: uint8Bytes,
      leftoverBitCount: 0,
      hex: null,
    };
  }

  // Reads the hex digits of the bytes, two per byte. A binary that is not valid UTF-8 arrives in
  // lowercase hex, since a string literal can carry text and nothing else, and uppercase digits
  // read too. The hex cache is left empty: maybeResolveHex() owns it and derives it from the
  // bytes in one spelling, so a map key never depends on how a caller happened to write its hex.
  //
  // Each digit is decoded from its char code. The digits aren't validated: a character that is
  // not a hex digit gives an arbitrary byte.
  static fromHex(hex) {
    const byteCount = hex.length >> 1;
    const bytes = new Uint8Array(byteCount);

    for (let i = 0, j = 0; j < byteCount; i += 2, j++) {
      bytes[j] = ($.#hexDigitValue(hex, i) << 4) | $.#hexDigitValue(hex, i + 1);
    }

    return $.fromBytes(bytes);
  }

  // Like the BEAM, raises for a segment it can't build, naming its 1-based position.
  // #validateSegments() picks the segment the BEAM names when several fail.
  static fromSegments(segments) {
    $.#validateSegments(segments);

    const bitstrings = segments.map((segment) => {
      switch (segment.value.type) {
        case "bitstring":
          return $.fromSegmentWithBitstringValue(segment);

        case "float":
          return $.fromSegmentWithFloatValue(segment);

        case "integer":
          return segment.type === "float"
            ? $.fromSegmentWithFloatValue(segment)
            : $.fromSegmentWithIntegerValue(segment);

        case "string":
          return $.fromSegmentWithStringValue(segment);
      }
    });

    return $.concat(bitstrings);
  }

  static fromSegmentWithBitstringValue(segment) {
    // Fast path: if no size specified, use the entire bitstring
    if (segment.size === null) {
      return segment.value;
    }

    return $.takeChunk(segment.value, 0, $.calculateSegmentBitCount(segment));
  }

  // Expects a segment that findSegmentFailure() accepts. An integer value too big for a double
  // fails there, so every value reaching this converts to a finite number.
  static fromSegmentWithFloatValue(segment) {
    const value =
      segment.value.type === "float"
        ? segment.value.value
        : Number(segment.value.value);

    const isLittleEndian = $.#isLittleEndian(segment);

    const bitCount = $.calculateSegmentBitCount(segment);
    const byteCount = bitCount / 8;
    const buffer = new ArrayBuffer(byteCount);
    const dataView = new DataView(buffer);

    if (bitCount === 64) {
      dataView.setFloat64(0, value, isLittleEndian);
    } else if (bitCount === 32) {
      dataView.setFloat32(0, value, isLittleEndian);
    } else {
      // DataView.setFloat16() has limited availability in browsers
      $.#setFloat16(dataView, value, isLittleEndian);
    }

    return {
      type: "bitstring",
      text: null,
      bytes: new Uint8Array(buffer),
      leftoverBitCount: 0,
      hex: null,
    };
  }

  // TODO: support utf16 and utf32 type modifiers
  static fromSegmentWithIntegerValue(segment) {
    const value = segment.value.value;

    if (segment.type === "utf8") {
      return {
        type: "bitstring",
        text: String.fromCodePoint(Number(value)),
        bytes: null,
        leftoverBitCount: 0,
        hex: null,
      };
    }

    // The Number builder uses 32-bit bitwise ops, which keep only the low 32 bits
    // of the value, so it's exact only for segments of 32 bits or less.
    // Wider segments and values outside the safe integer range go to the BigInt builder.
    if (
      $.calculateSegmentBitCount(segment) <= 32 &&
      value >= BigInt(Number.MIN_SAFE_INTEGER) &&
      value <= BigInt(Number.MAX_SAFE_INTEGER)
    ) {
      return $.#fromSegmentWithIntegerValueUpTo32Bits(segment);
    }

    return $.#fromSegmentWithIntegerValueAsBigInt(segment);
  }

  static fromSegmentWithStringValue(segment) {
    const valueStr = segment.value.value;

    // TODO: this won't work correctly for utf16 and utf32
    // Fast path: if no size specified, use the entire string
    if (segment.size === null) {
      return {
        type: "bitstring",
        text: valueStr,
        bytes: null,
        leftoverBitCount: 0,
        hex: null,
      };
    }

    // Calculate the bit count from size and unit (do this before encoding for potential early returns)
    const bitCount = $.calculateSegmentBitCount(segment);
    const completeBytes = Math.floor(bitCount / 8);
    const leftoverBits = bitCount % 8;

    const byteLength = $.calculateTextByteCount(valueStr);

    // If we know we need the complete string and no leftover bits, avoid encoding
    if (completeBytes === byteLength && leftoverBits === 0) {
      return {
        type: "bitstring",
        text: valueStr,
        bytes: null,
        leftoverBitCount: 0,
        hex: null,
      };
    }

    const sourceBytes = $.#encoder.encode(valueStr);

    // Fast path: if we need all complete bytes but no leftover bits
    if (leftoverBits === 0) {
      // We can use a subarray view of the original bytes to avoid copying
      return {
        type: "bitstring",
        text: null,
        bytes: sourceBytes.subarray(0, completeBytes),
        leftoverBitCount: 0,
        hex: null,
      };
    }

    const totalBytes = completeBytes + 1;
    const bytes = new Uint8Array(totalBytes);

    // Micro-optimization: If we only need a few bytes, avoid the set() operation overhead
    if (completeBytes <= 4) {
      // Manual copy for small arrays - can be faster than set() due to function call overhead
      for (let i = 0; i < completeBytes; i++) {
        bytes[i] = sourceBytes[i];
      }
    } else {
      // Use set() for larger arrays - more efficient for bulk operations
      bytes.set(sourceBytes.subarray(0, completeBytes));
    }

    // We take the leftmost (most significant bits) as the leftover bits
    const mask = 0xff << (8 - leftoverBits);
    bytes[completeBytes] = sourceBytes[completeBytes] & mask;

    return {
      type: "bitstring",
      text: null,
      bytes,
      leftoverBitCount: leftoverBits,
      hex: null,
    };
  }

  static fromText(text) {
    return {
      type: "bitstring",
      text,
      bytes: null,
      leftoverBitCount: 0,
      hex: null,
    };
  }

  // Builds a binary from runs given by toUtf8Runs(): a string is encoded as UTF-8, a Uint8Array is
  // taken byte for byte. No runs give an empty binary.
  static fromUtf8Runs(runs) {
    return $.concat(
      runs.map((run) =>
        typeof run === "string" ? $.fromText(run) : $.fromBytes(run),
      ),
    );
  }

  // Determines the expected UTF-8 sequence length from the leader byte.
  // Returns false for invalid leader bytes (e.g., 0xC0, 0xC1, 0xF5+).
  static getUtf8SequenceLength(leaderByte) {
    // 0xxxxxxx: ASCII
    if ((leaderByte & 0x80) === 0) return 1;

    // Invalid: overlong encoding
    if (leaderByte === 0xc0 || leaderByte === 0xc1) return false;

    // 110xxxxx: 2-byte
    if ((leaderByte & 0xe0) === 0xc0) return 2;

    // 1110xxxx: 3-byte
    if ((leaderByte & 0xf0) === 0xe0) return 3;

    // Invalid: > U+10FFFF
    if (leaderByte >= 0xf5) return false;

    // 11110xxx: 4-byte
    if ((leaderByte & 0xf8) === 0xf0) return 4;

    // Invalid leader byte
    return false;
  }

  // Returns the first byte index at or after fromByte where the pattern's bytes occur in the
  // bitstring's bytes, or -1 when they don't. Both are binaries and the pattern isn't empty.
  static indexOfBytes(bitstring, pattern, fromByte) {
    $.maybeSetBytesFromText(bitstring);
    $.maybeSetBytesFromText(pattern);

    const bytes = bitstring.bytes;
    const patternBytes = pattern.bytes;
    const lastStart = bytes.length - patternBytes.length;

    for (let i = fromByte; i <= lastStart; i++) {
      let j = 0;

      while (j < patternBytes.length && bytes[i + j] === patternBytes[j]) {
        j++;
      }

      if (j === patternBytes.length) {
        return i;
      }
    }

    return -1;
  }

  static isEmpty(bitstring) {
    return bitstring.text === "" || bitstring.bytes?.length === 0;
  }

  // See: String.printable?/2
  // https://github.com/elixir-lang/elixir/blob/6bfb95ab884f11475de6da3f99c6528938e025a8/lib/elixir/lib/string.ex#L322
  static isPrintableCodePoint(codePoint) {
    // 0x20 = 32, 0x7E = 126
    if (codePoint >= 32 && codePoint <= 126) {
      return true;
    }

    // ?\n = 10
    // ?\r = 13
    // ?\t = 9
    // ?\v = 11
    // ?\b = 8
    // ?\f = 12
    // ?\e = 27
    // ?\d = 127
    // ?\a = 7
    if (
      codePoint === 10 ||
      codePoint === 13 ||
      codePoint === 9 ||
      codePoint === 11 ||
      codePoint === 8 ||
      codePoint === 12 ||
      codePoint === 27 ||
      codePoint === 127 ||
      codePoint === 7
    ) {
      return true;
    }

    // 0xA0 = 160, 0xD7FF = 55295
    if (codePoint >= 160 && codePoint <= 55295) {
      return true;
    }

    // 0xE000 = 57344, 0xFFFD = 65533
    if (codePoint >= 57344 && codePoint <= 65533) {
      return true;
    }

    // 0x10000 = 65536, 0x10FFFF = 1114111
    if (codePoint >= 65536 && codePoint <= 1114111) {
      return true;
    }

    return false;
  }

  static isPrintableText(bitstring) {
    if (bitstring.leftoverBitCount !== 0) {
      return false;
    }

    $.maybeSetTextFromBytes(bitstring);

    if (bitstring.text === false) {
      return false;
    }

    for (const char of bitstring.text) {
      if (!$.isPrintableCodePoint(char.codePointAt(0))) {
        return false;
      }
    }

    return true;
  }

  static isText(bitstring) {
    if (!Type.isBinary(bitstring)) {
      return false;
    }

    $.maybeSetTextFromBytes(bitstring);
    return bitstring.text !== false;
  }

  // A Unicode scalar value is any code point other than a UTF-16 surrogate,
  // which is what UTF-8 can encode. String.fromCodePoint takes lone surrogates,
  // so validateCodePoint alone lets them through.
  static isUnicodeScalarValue(codePoint) {
    const value = typeof codePoint === "bigint" ? Number(codePoint) : codePoint;

    // 0xD800 = 55296, 0xDFFF = 57343
    if (value >= 0xd800 && value <= 0xdfff) {
      return false;
    }

    return $.validateCodePoint(value);
  }

  static maybeResolveHex(bitstring) {
    if (bitstring.hex === null) {
      $.maybeSetBytesFromText(bitstring);

      let hex = "";
      const bytes = bitstring.bytes;

      for (let i = 0; i < bytes.length; i++) {
        hex += bytes[i].toString(16).padStart(2, "0");
      }

      bitstring.hex = hex;
    }
  }

  static maybeSetBytesFromText(bitstring) {
    if (bitstring.bytes === null) {
      bitstring.bytes = $.#encoder.encode(bitstring.text);
    }
  }

  static maybeSetTextFromBytes(bitstring) {
    if (bitstring.text === null) {
      try {
        bitstring.text = $.#decoder.decode(bitstring.bytes);
      } catch {
        bitstring.text = false;
      }
    }
  }

  // TODO: support utf8, utf16 and utf32 type modifiers
  static resolveSegmentSize(segment) {
    if (segment.size !== null) {
      return Number(segment.size.value);
    }

    switch (segment.type) {
      case "binary":
        if (segment.value.type === "string") {
          return $.calculateTextByteCount(segment.value.value);
        }

        // bitstring
        // Text is false once the bytes failed to decode, so only a string takes it.
        if (typeof segment.value.text === "string") {
          return $.calculateTextByteCount(segment.value.text);
        }

        // bitstring
        return segment.value.bytes.length;

      case "float":
        return 64;

      case "integer":
        return 8;

      default:
        return null;
    }
  }

  static resolveSegmentUnit(segment) {
    if (segment.unit !== null) {
      return Number(segment.unit);
    }

    return segment.type === "binary" ? 8 : 1;
  }

  // A bitstring that is a valid string travels as the string itself, any other one as hex.
  static serialize(bitstring) {
    const text = $.#serializableText(bitstring);

    return text === null ? $.#serializeAsHex(bitstring) : `s${text}`;
  }

  static takeChunk(bitstring, chunkOffset, chunkSize) {
    const bitstringBitCount = $.calculateBitCount(bitstring);

    // Early return for taking the entire bitstring
    if (chunkOffset === 0 && chunkSize === bitstringBitCount) {
      return bitstring;
    }

    $.maybeSetBytesFromText(bitstring);

    const startByteIndex = Math.floor(chunkOffset / 8);
    const startBitOffset = chunkOffset % 8;
    const resultByteCount = Math.ceil(chunkSize / 8);
    const resultLeftoverBits = chunkSize % 8;

    // Fast path: if byte-aligned and no leftover bits
    if (startBitOffset === 0 && resultLeftoverBits === 0) {
      return {
        type: "bitstring",
        text: null,
        bytes: bitstring.bytes.subarray(
          startByteIndex,
          startByteIndex + resultByteCount,
        ),
        leftoverBitCount: 0,
        hex: null,
      };
    }

    const resultBytes = new Uint8Array(resultByteCount);

    if (startBitOffset === 0) {
      // Byte-aligned with leftover bits

      resultBytes.set(
        bitstring.bytes.subarray(
          startByteIndex,
          startByteIndex + resultByteCount,
        ),
      );

      resultBytes[resultByteCount - 1] &= 0xff << (8 - resultLeftoverBits);
    } else {
      // Non-byte-aligned

      const rightShift = 8 - startBitOffset;
      const leftShift = startBitOffset;
      const bytes = bitstring.bytes; // Local reference to array performance optimization

      for (let i = 0; i < resultByteCount; i++) {
        const firstByte = bytes[startByteIndex + i];
        const secondByte = bytes[startByteIndex + i + 1];

        resultBytes[i] =
          ((firstByte << leftShift) | (secondByte >>> rightShift)) & 0xff;
      }

      // Mask out extra bits in the last byte if we have leftover bits
      if (resultLeftoverBits > 0) {
        resultBytes[resultByteCount - 1] &= 0xff << (8 - resultLeftoverBits);
      }
    }

    return {
      type: "bitstring",
      text: null,
      bytes: resultBytes,
      leftoverBitCount: resultLeftoverBits,
      hex: null,
    };
  }

  static toCodepoints(bitstring) {
    $.maybeSetTextFromBytes(bitstring);
    return Type.charlist(bitstring.text);
  }

  static toFloat(bitstring, endianness) {
    $.maybeSetBytesFromText(bitstring);

    const bytes = bitstring.bytes;
    const byteCount = bytes.length;
    const isLittleEndian = endianness === "little";

    let result;

    if (byteCount === 0) {
      return Type.float(0.0);
    } else if (byteCount === 8) {
      // 64-bit float
      const buffer = new ArrayBuffer(8);
      const view = new Uint8Array(buffer);
      view.set(bytes);
      result = new DataView(buffer).getFloat64(0, isLittleEndian);
    } else if (byteCount === 4) {
      // 32-bit float
      const buffer = new ArrayBuffer(4);
      const view = new Uint8Array(buffer);
      view.set(bytes);
      result = new DataView(buffer).getFloat32(0, isLittleEndian);
    } else {
      // 16-bit float - needs manual conversion as JavaScript doesn't natively support Float16
      result = $.#decodeFloat16(bytes, isLittleEndian);
    }

    // The BEAM has no NaN or infinity floats, so bits that encode one
    // don't decode to a float.
    if (!Number.isFinite(result)) {
      return null;
    }

    return Type.float(result);
  }

  static toInteger(bitstring, signedness, endianness) {
    $.maybeSetBytesFromText(bitstring);

    const bytes = bitstring.bytes;
    const byteCount = bytes.length;

    if (byteCount === 0) {
      return Type.integer(0n);
    }

    const leftoverBitCount = bitstring.leftoverBitCount;
    const isSigned = signedness === "signed";

    // Fast path for single byte with no leftover bits
    if (byteCount === 1 && leftoverBitCount === 0) {
      const value = bytes[0];

      return Type.integer(
        isSigned && value & 0x80 ? BigInt(value - 256) : BigInt(value),
      );
    }

    const isLittleEndian = endianness === "little";

    if (leftoverBitCount === 0) {
      return $.#toIntegerFromBitstringWithoutLeftoverBits(
        bitstring,
        isSigned,
        isLittleEndian,
      );
    }

    return $.#toIntegerFromBitstringWithLeftoverBits(
      bitstring,
      isSigned,
      isLittleEndian,
    );
  }

  static toText(bitstring) {
    $.maybeSetTextFromBytes(bitstring);

    return bitstring.text;
  }

  // Splits a binary into runs, in order: a string for each maximal run of valid UTF-8 characters
  // and a Uint8Array for each maximal run of bytes where no valid sequence starts. Invalid bytes are
  // skipped one at a time, the way the BEAM's String functions walk a binary, so the text is
  // built from code points: the shared decoder is fatal and rejects the whole input at the first
  // invalid byte.
  //
  // swallowPrefixes is an optional Set of lowercase hex strings of 1-3 bytes. At an invalid
  // position, a prefix from the set followed by at least one more byte goes into the byte run
  // together with that byte, the way Elixir's casing tables pass such pairs through.
  static toUtf8Runs(bitstring, swallowPrefixes = null) {
    $.maybeSetBytesFromText(bitstring);

    const bytes = bitstring.bytes;
    const runs = [];

    let text = "";
    let invalidBytes = [];
    let i = 0;

    const flushText = () => {
      if (text !== "") {
        runs.push(text);
        text = "";
      }
    };

    const flushInvalidBytes = () => {
      if (invalidBytes.length > 0) {
        runs.push(new Uint8Array(invalidBytes));
        invalidBytes = [];
      }
    };

    while (i < bytes.length) {
      const byteCount = $.#utf8SequenceByteCount(bytes, i);

      if (byteCount > 0) {
        flushInvalidBytes();
        text += String.fromCodePoint(
          $.decodeUtf8CodePoint(bytes, i, byteCount),
        );
        i += byteCount;
      } else {
        flushText();

        const skipCount = $.#invalidUtf8SkipCount(bytes, i, swallowPrefixes);

        for (let j = i; j < i + skipCount; j++) {
          invalidBytes.push(bytes[j]);
        }

        i += skipCount;
      }
    }

    flushText();
    flushInvalidBytes();

    return runs;
  }

  // Returns how many bits the UTF-8 sequence starting at the given bit offset
  // occupies, or null when no valid sequence starts there - too few bits left,
  // a byte that leads no sequence, a broken continuation, an overlong encoding,
  // a surrogate, or a code point beyond Unicode. A sequence needs no byte
  // alignment, the same way the BEAM matches one.
  static utf8SegmentBitCount(bitstring, bitOffset) {
    const bitCount = $.calculateBitCount(bitstring);

    if (bitOffset + 8 > bitCount) {
      return null;
    }

    const leaderChunk = $.takeChunk(bitstring, bitOffset, 8);
    $.maybeSetBytesFromText(leaderChunk);

    const sequenceByteCount = $.getUtf8SequenceLength(leaderChunk.bytes[0]);

    if (sequenceByteCount === false) {
      return null;
    }

    const sequenceBitCount = 8 * sequenceByteCount;

    if (bitOffset + sequenceBitCount > bitCount) {
      return null;
    }

    const sequenceChunk = $.takeChunk(bitstring, bitOffset, sequenceBitCount);
    $.maybeSetBytesFromText(sequenceChunk);

    try {
      // The decoder is fatal, so it rejects everything the leader byte alone
      // can't rule out.
      $.#decoder.decode(sequenceChunk.bytes);
    } catch {
      return null;
    }

    return sequenceBitCount;
  }

  static validateCodePoint(codePoint) {
    if (typeof codePoint === "bigint") {
      codePoint = Number(codePoint);
    }

    try {
      String.fromCodePoint(codePoint);
      return true;
    } catch (error) {
      if (error instanceof RangeError) {
        return false;
      } else {
        throw error;
      }
    }
  }

  // Raises the BEAM's construction error for a segment it can't build, otherwise returns true.
  // The index is the segment's 1-based position in the bitstring, which the error names.
  static validateSegment(segment, index) {
    const failure = $.findSegmentFailure(segment);

    if (failure !== null) {
      Interpreter.raiseBitstringConstructionError(
        index,
        failure.segmentType,
        failure.tag,
        failure.value,
        failure.reason,
      );
    }

    return true;
  }

  static #calculateSegmentValueBitCount(value) {
    return value.type === "string"
      ? 8 * $.calculateTextByteCount(value.value)
      : $.calculateBitCount(value);
  }

  static #appendBitstringAtByteBoundary(resultBytes, byteOffset, bitstring) {
    const bytes = bitstring.bytes;
    const leftoverBitCount = bitstring.leftoverBitCount;

    if (leftoverBitCount === 0) {
      // If no leftover bits in this bitstring, copy directly
      resultBytes.set(bytes, byteOffset);
    } else {
      const totalByteCount = bytes.length;
      const completeByteCount = totalByteCount - 1;

      if (completeByteCount > 0) {
        resultBytes.set(bytes.subarray(0, completeByteCount), byteOffset);
      }

      // Apply a mask to only include the leftover bits in the last byte
      const lastByte = bytes[totalByteCount - 1];
      const lastByteOffset = byteOffset + completeByteCount;
      const leftoverBitsMask = 0xff << (8 - leftoverBitCount);
      const maskedLastByte = lastByte & leftoverBitsMask;

      // Place leftover bits in the correct position
      resultBytes[lastByteOffset] = maskedLastByte;
    }
  }

  static #appendBitstringNotAtByteBoundary(
    resultBytes,
    byteOffset,
    bitOffset,
    bitstring,
  ) {
    const bytes = bitstring.bytes;
    const leftoverBitCount = bitstring.leftoverBitCount;
    const bitPositionInByte = bitOffset & 7; // Modulo 8 (position within byte)
    const bitsToShiftRight = bitPositionInByte; // How many bits to shift right when adding to current byte
    const bitsToShiftLeft = 8 - bitsToShiftRight; // How many bits to shift left when adding to next byte

    // Calculate how many complete bytes we have in the source bitstring
    const completeByteCount =
      leftoverBitCount === 0 ? bytes.length : bytes.length - 1;

    // Process all complete bytes in the source bitstring
    for (let i = 0; i < completeByteCount; i++) {
      const currentByte = bytes[i];

      // Add high bits to current byte (may already have bits)
      resultBytes[byteOffset + i] |= currentByte >>> bitsToShiftRight;

      // Add low bits to next byte (if we're not byte-aligned)
      if (bitsToShiftRight > 0) {
        resultBytes[byteOffset + i + 1] =
          (currentByte << bitsToShiftLeft) & 0xff;
      }
    }

    // Handle last byte with leftover bits if any
    if (leftoverBitCount > 0) {
      const lastByte = bytes[completeByteCount];

      // Create a mask to extract only the valid leftover bits from the most significant bits
      const leftoverBitsMask = 0xff << (8 - leftoverBitCount);
      const maskedLastByte = lastByte & leftoverBitsMask;

      // Add high bits of the last byte to current position
      resultBytes[byteOffset + completeByteCount] |=
        maskedLastByte >>> bitsToShiftRight;

      // Add low bits of the last byte to next position if we're not byte-aligned
      if (bitsToShiftRight > 0) {
        resultBytes[byteOffset + completeByteCount + 1] |=
          (maskedLastByte << bitsToShiftLeft) & 0xff;
      }
    }
  }

  static #concatBitstringsWithoutLeftoverBits(bitstrings) {
    const totalByteCount = bitstrings.reduce((acc, bs) => {
      return acc + bs.bytes.length;
    }, 0);

    const resultBytes = new Uint8Array(totalByteCount);
    let offset = 0;

    for (let i = 0; i < bitstrings.length; i++) {
      const bs = bitstrings[i];
      resultBytes.set(bs.bytes, offset);
      offset += bs.bytes.length;
    }

    return {
      type: "bitstring",
      text: null,
      bytes: resultBytes,
      leftoverBitCount: 0,
      hex: null,
    };
  }

  static #decodeFloat16(bytes, isLittleEndian) {
    const byte1 = isLittleEndian ? bytes[1] : bytes[0];
    const byte2 = isLittleEndian ? bytes[0] : bytes[1];

    const sign = byte1 & 0x80 ? -1 : 1;
    const exponent = (byte1 & 0x7c) >> 2;
    const fraction = ((byte1 & 0x03) << 8) | byte2;

    // Handle special cases
    if (exponent === 0) {
      if (fraction === 0) {
        return sign * 0; // Signed zero
      }

      // Denormalized number
      return sign * Math.pow(2, -14) * (fraction / 1024);
    }

    if (exponent === 31) {
      return fraction === 0 ? sign * Infinity : NaN;
    }

    // Normalized number
    return sign * Math.pow(2, exponent - 15) * (1 + fraction / 1024);
  }

  static #findBinarySegmentFailure(segment, segmentType) {
    const value = segment.value;

    if (value.type !== "bitstring" && value.type !== "string") {
      return $.#segmentFailure(segmentType, "type", value);
    }

    const unit = $.resolveSegmentUnit(segment);

    // A text-backed value is whole bytes, so its bit count is a multiple of any
    // unit that divides 8. Checking that without encoding the text keeps large
    // text values from being encoded just to be measured.
    const text = $.#segmentValueText(value);

    if (segment.size === null) {
      if (unit === 1 || (text !== null && 8 % unit === 0)) {
        return null;
      }

      return $.#calculateSegmentValueBitCount(value) % unit === 0
        ? null
        : $.#segmentFailure(segmentType, "unit", value);
    }

    const segmentBitCount = Number(segment.size.value) * unit;

    // Each UTF-16 code unit takes at least one byte in UTF-8, so text with
    // enough code units is long enough without being encoded.
    if (text !== null && 8 * text.length >= segmentBitCount) {
      return null;
    }

    // A value longer than the segment is fine, the segment takes its leading bits.
    return $.#calculateSegmentValueBitCount(value) < segmentBitCount
      ? $.#segmentFailure(segmentType, "short", value)
      : null;
  }

  // The BEAM checks the size before the value, so an unsupported size wins over a wrong value.
  static #findFloatSegmentFailure(segment) {
    const bitCount = $.calculateSegmentBitCount(segment);

    if (bitCount !== 16 && bitCount !== 32 && bitCount !== 64) {
      return $.#segmentFailure("float", "invalid", Type.integer(bitCount));
    }

    const value = segment.value;

    if (value.type === "float") {
      return null;
    }

    if (value.type !== "integer") {
      return $.#segmentFailure("float", "type", value);
    }

    // Like the BEAM, fail only for an integer too big for a double. An integer that fits a
    // double but not a narrower segment gives infinity's bytes, the same as a float does.
    return Number.isFinite(Number(value.value))
      ? null
      : $.#segmentFailure("float", "no_float", value);
  }

  // A string literal is encoded at compile time on the BEAM, so it always fits a utf segment.
  static #findUtfSegmentFailure(segment) {
    const value = segment.value;

    if (
      value.type === "string" ||
      (value.type === "integer" && $.isUnicodeScalarValue(value.value))
    ) {
      return null;
    }

    return $.#segmentFailure(segment.type, "type", value);
  }

  // Expects a segment of 32 bits or less with a safe integer value.
  // Bitwise ops convert the value to 32 bits, keeping its low 32 bits,
  // and only the low bitCount bits end up in the segment, so the result is exact.
  static #fromSegmentWithIntegerValueUpTo32Bits(segment) {
    const numberValue = Number(segment.value.value);
    const isLittleEndian = $.#isLittleEndian(segment);

    const bitCount = $.calculateSegmentBitCount(segment);
    const completeBytes = Math.floor(bitCount / 8);
    const leftoverBits = bitCount % 8;
    const totalBytes = completeBytes + (leftoverBits > 0 ? 1 : 0);

    const buffer = new ArrayBuffer(totalBytes);
    const bytesArray = new Uint8Array(buffer);
    const dataView = new DataView(buffer);

    // Fast path for standard bit counts
    if (bitCount === 8) {
      dataView.setUint8(0, numberValue & 0xff);

      return {
        type: "bitstring",
        text: null,
        bytes: bytesArray,
        leftoverBitCount: leftoverBits,
        hex: null,
      };
    } else if (bitCount === 16 && completeBytes === 2) {
      dataView.setUint16(0, numberValue & 0xffff, isLittleEndian);

      return {
        type: "bitstring",
        text: null,
        bytes: bytesArray,
        leftoverBitCount: leftoverBits,
        hex: null,
      };
    } else if (bitCount === 32 && completeBytes === 4) {
      dataView.setUint32(0, numberValue & 0xffffffff, isLittleEndian);

      return {
        type: "bitstring",
        text: null,
        bytes: bytesArray,
        leftoverBitCount: leftoverBits,
        hex: null,
      };
    }

    if (isLittleEndian) {
      // Little endian: LSB first

      let remainingValue = numberValue;

      for (let i = 0; i < completeBytes; i++) {
        bytesArray[i] = remainingValue & 0xff;
        remainingValue = remainingValue >>> 8;
      }

      // Handle leftover bits
      if (leftoverBits > 0) {
        const shiftAmount = 8 - leftoverBits;

        bytesArray[completeBytes] =
          (remainingValue & ((1 << leftoverBits) - 1)) << shiftAmount;
      }
    } else {
      // Big endian: MSB first

      const totalBitsInInteger = 32;

      // Shift the segment's bits to the top of the 32-bit integer
      const initialShift = totalBitsInInteger - bitCount;

      let shiftedValue = numberValue << initialShift;

      // For complete bytes
      for (let i = 0; i < completeBytes; i++) {
        bytesArray[i] = (shiftedValue >>> (totalBitsInInteger - 8)) & 0xff;
        shiftedValue = shiftedValue << 8;
      }

      // Handle leftover bits
      if (leftoverBits > 0) {
        bytesArray[completeBytes] =
          (shiftedValue >>> (totalBitsInInteger - 8)) & 0xff;
      }
    }

    return {
      type: "bitstring",
      text: null,
      bytes: bytesArray,
      leftoverBitCount: leftoverBits,
      hex: null,
    };
  }

  static #fromSegmentWithIntegerValueAsBigInt(segment) {
    const value = segment.value.value;
    const isLittleEndian = $.#isLittleEndian(segment);

    const bitCount = $.calculateSegmentBitCount(segment);
    const completeBytes = Math.floor(bitCount / 8);
    const leftoverBits = bitCount % 8;
    const totalBytes = completeBytes + (leftoverBits > 0 ? 1 : 0);

    const buffer = new ArrayBuffer(totalBytes);
    const bytesArray = new Uint8Array(buffer);

    // Special fast path for 64-bit BigInts (common case)
    if (bitCount === 64 && completeBytes === 8 && leftoverBits === 0) {
      const byteMask = 0xffn;

      if (isLittleEndian) {
        // Little endian: LSB first
        for (let i = 0; i < 8; i++) {
          bytesArray[i] = Number((value >> BigInt(i * 8)) & byteMask);
        }
      } else {
        // Big endian: MSB first
        for (let i = 0; i < 8; i++) {
          bytesArray[i] = Number((value >> BigInt(56 - i * 8)) & byteMask);
        }
      }

      return {
        type: "bitstring",
        text: null,
        bytes: bytesArray,
        leftoverBitCount: leftoverBits,
        hex: null,
      };
    }

    // Fast path for byte-aligned BigInts (no leftover bits)
    if (leftoverBits === 0) {
      const byteMask = 0xffn;

      if (isLittleEndian) {
        // Little endian: LSB first

        let remainingValue = value;

        for (let i = 0; i < completeBytes; i++) {
          bytesArray[i] = Number(remainingValue & byteMask);
          remainingValue = remainingValue >> 8n;
        }
      } else {
        // Big endian: MSB first

        const totalBits = BigInt(completeBytes * 8);

        for (let i = 0; i < completeBytes; i++) {
          const shift = totalBits - BigInt((i + 1) * 8);
          bytesArray[i] = Number((value >> shift) & byteMask);
        }
      }

      return {
        type: "bitstring",
        text: null,
        bytes: bytesArray,
        leftoverBitCount: leftoverBits,
        hex: null,
      };
    }

    // Handle cases with leftover bits (not byte-aligned)
    const byteMask = 0xffn;

    if (isLittleEndian) {
      // Little endian: LSB first

      let remainingValue = value;

      // Process complete bytes
      for (let i = 0; i < completeBytes; i++) {
        bytesArray[i] = Number(remainingValue & byteMask);
        remainingValue = remainingValue >> 8n;
      }

      // Handle leftover bits - shift to the most significant bits of the byte
      if (leftoverBits > 0) {
        const leftoverMask = (1n << BigInt(leftoverBits)) - 1n;
        const shiftAmount = BigInt(8 - leftoverBits);

        bytesArray[completeBytes] = Number(
          (remainingValue & leftoverMask) << shiftAmount,
        );
      }
    } else {
      // Big endian: MSB first

      // Calculate total bits needed
      const totalBits = BigInt(completeBytes * 8 + leftoverBits);

      let remainingValue = value;

      // Process complete bytes
      for (let i = 0; i < completeBytes; i++) {
        // Calculate how many bits we still need to shift right to get the current byte
        const shift = totalBits - BigInt((i + 1) * 8);

        bytesArray[i] = Number((remainingValue >> shift) & byteMask);
      }

      // Handle leftover bits
      if (leftoverBits > 0) {
        // For leftover bits, we need to:
        // 1. Get the remaining value (last bits)
        // 2. Shift it left to align with MSB of the last byte

        const remainingBits =
          remainingValue & ((1n << BigInt(leftoverBits)) - 1n);

        bytesArray[completeBytes] = Number(
          remainingBits << BigInt(8 - leftoverBits),
        );
      }
    }

    return {
      type: "bitstring",
      text: null,
      bytes: bytesArray,
      leftoverBitCount: leftoverBits,
      hex: null,
    };
  }

  // Returns the value of the hex digit at the index: 0-9 by their code, a-f and A-F by their code
  // with the lowercase bit set.
  static #hexDigitValue(hex, index) {
    const code = hex.charCodeAt(index);

    return code <= 0x39 ? code - 0x30 : (code | 0x20) - 0x57;
  }

  // How many bytes to skip at a position where no valid UTF-8 sequence starts: a prefix from
  // swallowPrefixes (see toUtf8Runs()) plus the byte after it, or else one byte.
  static #invalidUtf8SkipCount(bytes, start, swallowPrefixes) {
    if (swallowPrefixes !== null) {
      let hex = "";

      for (
        let length = 1;
        length <= 3 && start + length < bytes.length;
        length++
      ) {
        hex += bytes[start + length - 1].toString(16).padStart(2, "0");

        if (swallowPrefixes.has(hex)) {
          return length + 1;
        }
      }
    }

    return 1;
  }

  static #isLittleEndian(segment) {
    return segment.endianness === "little";
  }

  // The 64-bit BEAM takes a unit 1 size up to its largest small integer, 2^59 - 1, and
  // multiplies a size by any other unit only below 2^52, so the product can't overflow. A bigger
  // size raises system_limit before any other check, even when the value is of the wrong type.
  // Measured on OTP 29: 2^52 holds for every unit from 2 to 256.
  static #isSegmentSizeTooLarge(segment) {
    const limit = $.resolveSegmentUnit(segment) === 1 ? 1n << 59n : 1n << 52n;

    return segment.size.value >= limit;
  }

  // A failure the BEAM finds while it works out the binary's size, before it writes any segment.
  // Measured on OTP 29, that covers every size, the value of a utf8 or utf32 segment (not utf16),
  // and the value type of a binary or bitstring segment without a size. The first segment is the
  // exception: the BEAM appends the rest to an unsized first binary, so it checks that one's type
  // when writing it.
  static #isSizingFailure(segment, failure, offset) {
    if (failure.tag === "size") {
      return true;
    }

    switch (segment.type) {
      case "binary":
      case "bitstring":
        return segment.size === null && failure.tag === "type" && offset > 0;

      case "utf8":
      case "utf32":
        return true;

      default:
        return false;
    }
  }

  // A string literal segment value is a raw JS string, which the error shows as the binary it is.
  static #segmentFailure(segmentType, tag, value, reason = "badarg") {
    if (value.type === "string") {
      value = Type.bitstring(value.value);
    }

    return {reason, segmentType, tag, value};
  }

  // The text of a text-backed segment value: a string literal or a bitstring held as text.
  static #segmentValueText(value) {
    if (value.type === "string") {
      return value.value;
    }

    return value.bytes === null ? value.text : null;
  }

  static #setFloat16(dataView, value, isLittleEndian) {
    // Handle zeros
    if (value === 0) {
      const highByte = Object.is(value, -0) ? 0x80 : 0;
      const lowByte = 0;

      if (isLittleEndian) {
        dataView.setUint8(0, lowByte);
        dataView.setUint8(1, highByte);
      } else {
        dataView.setUint8(0, highByte);
        dataView.setUint8(1, lowByte);
      }

      return;
    }

    // Extract sign and absolute value
    const absValue = Math.abs(value);
    const signByte = value < 0 ? 0x80 : 0;

    // Calculate exponent
    let exp = Math.floor(Math.log2(absValue));

    // Calculate normalized fraction (remove hidden bit and scale to 10 bits)
    // Use precise multiplication to avoid rounding errors
    const significand = absValue * Math.pow(2, -exp);
    let fraction = Math.round((significand - 1) * 0x400);

    // Rounding up can carry into the exponent, like 65520 rounding to 65536
    if (fraction === 0x400) {
      exp += 1;
      fraction = 0;
    }

    const biasedExp = exp + 15;

    let highByte;
    let lowByte;

    if (biasedExp >= 0x1f) {
      // Too big for 16 bits: write infinity, like the BEAM does
      highByte = signByte | 0x7c;
      lowByte = 0;
    } else {
      // Combine high byte: sign + 5 bits of exponent + top 2 bits of fraction
      highByte =
        signByte | ((biasedExp & 0x1f) << 2) | ((fraction >> 8) & 0x03);

      // Low byte: bottom 8 bits of fraction
      lowByte = fraction & 0xff;
    }

    // Set bytes in proper order
    if (isLittleEndian) {
      dataView.setUint8(0, lowByte);
      dataView.setUint8(1, highByte);
    } else {
      dataView.setUint8(0, highByte);
      dataView.setUint8(1, lowByte);
    }
  }

  // The text a bitstring is written as, or null when it is written as hex.
  //
  // A string holding a lone surrogate, half of a pair, is not valid text in any encoding: JSON
  // escapes it and the server refuses it. Its bytes are valid, since the encoder writes U+FFFD for
  // the surrogate, so the text is taken from the bytes again, which also makes the bitstring equal
  // to one built from those bytes.
  static #serializableText(bitstring) {
    if (!$.isText(bitstring)) {
      return null;
    }

    if (!bitstring.text.isWellFormed()) {
      $.maybeSetBytesFromText(bitstring);
      bitstring.text = $.#decoder.decode(bitstring.bytes);
    }

    return bitstring.text;
  }

  static #serializeAsHex(bitstring) {
    $.maybeResolveHex(bitstring);

    return `b${bitstring.leftoverBitCount}${bitstring.hex}`;
  }

  static #toIntegerFromBitstringWithLeftoverBits(
    bitstring,
    isSigned,
    isLittleEndian,
  ) {
    const bytes = bitstring.bytes;
    const byteCount = bytes.length;
    const leftoverBitCount = bitstring.leftoverBitCount;

    let result = 0n;

    // Little endian: LSB first
    // Big endian: MSB first

    // Process complete bytes first
    if (isLittleEndian) {
      for (let i = 0; i < byteCount - 1; i++) {
        result |= BigInt(bytes[i]) << BigInt(i * 8);
      }
    } else {
      for (let i = 0; i < byteCount - 1; i++) {
        result = (result << 8n) | BigInt(bytes[i]);
      }
    }

    // Handle the last byte with leftover bits
    const lastByte = bytes[byteCount - 1];
    const mask = 0xff << (8 - leftoverBitCount);
    const leftoverValue = lastByte & mask;

    // Right-shift the leftover bits to align them properly
    const shiftedValue = leftoverValue >>> (8 - leftoverBitCount);

    // Place leftover bits in the correct position
    if (isLittleEndian) {
      result |= BigInt(shiftedValue) << BigInt((byteCount - 1) * 8);
    } else {
      result = (result << BigInt(leftoverBitCount)) | BigInt(shiftedValue);
    }

    if (isSigned) {
      const bitCount = $.calculateBitCount(bitstring);
      const signBit = 1n << BigInt(bitCount - 1);

      if ((result & signBit) !== 0n) {
        result = result - (1n << BigInt(bitCount));
      }
    }

    return Type.integer(result);
  }

  static #toIntegerFromBitstringWithoutLeftoverBits(
    bitstring,
    isSigned,
    isLittleEndian,
  ) {
    const bytes = bitstring.bytes;
    const byteCount = bytes.length;

    // Use DataView for standard sizes (1, 2, 4 bytes)
    let buffer, dataView, result;

    switch (byteCount) {
      case 1:
        result = BigInt(bytes[0]);
        break;

      case 2:
        buffer = new ArrayBuffer(2);
        dataView = new DataView(buffer);

        dataView.setUint8(0, bytes[0]);
        dataView.setUint8(1, bytes[1]);

        result = isSigned
          ? BigInt(dataView.getInt16(0, isLittleEndian))
          : BigInt(dataView.getUint16(0, isLittleEndian));

        break;

      case 4:
        buffer = new ArrayBuffer(4);
        dataView = new DataView(buffer);

        dataView.setUint8(0, bytes[0]);
        dataView.setUint8(1, bytes[1]);
        dataView.setUint8(2, bytes[2]);
        dataView.setUint8(3, bytes[3]);

        result = isSigned
          ? BigInt(dataView.getInt32(0, isLittleEndian))
          : BigInt(dataView.getUint32(0, isLittleEndian));

        break;

      default:
        result = 0n;

        if (isLittleEndian) {
          for (let i = 0; i < byteCount; i++) {
            result |= BigInt(bytes[i]) << BigInt(i * 8);
          }
        } else {
          for (let i = 0; i < byteCount; i++) {
            result = (result << 8n) | BigInt(bytes[i]);
          }
        }

        if (isSigned) {
          const bitCount = $.calculateBitCount(bitstring);
          const signBit = 1n << BigInt(bitCount - 1);

          if ((result & signBit) !== 0n) {
            result = result - (1n << BigInt(bitCount));
          }
        }
    }

    return Type.integer(result);
  }

  // Returns how many bytes (1-4) the valid UTF-8 sequence starting at the given byte index
  // occupies, or 0 when no valid sequence starts there - too few bytes left, a byte that leads no
  // sequence, a broken continuation, an overlong encoding, a surrogate, or a code point beyond
  // Unicode.
  static #utf8SequenceByteCount(bytes, start) {
    const byteCount = $.getUtf8SequenceLength(bytes[start]);

    if (byteCount === false || start + byteCount > bytes.length) {
      return 0;
    }

    for (let i = start + 1; i < start + byteCount; i++) {
      if ((bytes[i] & 0xc0) !== 0x80) {
        return 0;
      }
    }

    const codePoint = $.decodeUtf8CodePoint(bytes, start, byteCount);
    if (
      codePoint < $.#utf8MinCodePoints[byteCount] ||
      (codePoint >= 0xd800 && codePoint <= 0xdfff) ||
      codePoint > 0x10ffff
    ) {
      return 0;
    }

    return byteCount;
  }

  // The BEAM builds a binary in two passes, so with several failing segments it doesn't always
  // name the first one. The first pass works out the size and stops at the first failure
  // #isSizingFailure() accepts, in segment order. The second pass writes the segments and stops at
  // the first failure left. Measured on OTP 29.
  static #validateSegments(segments) {
    const failures = segments.map((segment) => $.findSegmentFailure(segment));

    let offset = failures.findIndex(
      (failure, failureOffset) =>
        failure !== null &&
        $.#isSizingFailure(segments[failureOffset], failure, failureOffset),
    );

    if (offset === -1) {
      offset = failures.findIndex((failure) => failure !== null);
    }

    if (offset !== -1) {
      $.validateSegment(segments[offset], offset + 1);
    }
  }
}

const $ = Bitstring;
