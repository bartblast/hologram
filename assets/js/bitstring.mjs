"use strict";

import ERTS from "./erts.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import Interpreter from "./interpreter.mjs";
import Type from "./type.mjs";

// The BEAM's match context: a bitstring being matched and the position of the next bit to read.
// It is mutable and lives only in registers and in the args of local calls that resume the match,
// never in user code. Compiled code reads offset and bitCount directly, so the fields are public.
class MatchContext {
  constructor(bitstring) {
    // The source term, returned as is by a tail taken from position 0.
    this.bitstring = bitstring;
    // The source's bytes and the bit they start at, read in place and never aligned. The context
    // keeps its own reference, since toBytes() may later replace the source's bytes with an aligned
    // copy.
    Bitstring.maybeSetBytesFromText(bitstring);
    this.bytes = bitstring.bytes;
    this.bytesBitOffset = bitstring.bitOffset;
    this.bitCount = Bitstring.calculateBitCount(bitstring);
    this.offset = 0;
  }
}

// Maps an ArrayBuffer that build() allocated for an append to the bit position in it (counted
// from bit 0 of byte 0) after which no bitstring's bits reach. The bits past it were never written
// and are 0, so an append to the bitstring that ends there can write them in place. It counts
// bits, not bytes: a bitstring that ends mid-byte and a longer one that ends in the same byte
// mustn't both look like the end. Module-level, not a static private field, so esbuild's es2021
// target leaves it as is.
const WRITABLE_BUFFER_ENDS = new WeakMap();

// What build() throws in place of a construction error while buildInGuard() runs it. Not an
// Error, so throwing it captures no stack.
const GUARD_BUILD_FAILURE = Object.freeze({});

// A bitstring term is {type: "bitstring", text, bytes, bitOffset, leftoverBitCount, hex}:
//
//   text: the decoded string, false when the bytes aren't valid UTF-8, null when not decoded yet
//   bytes: null while only the text is set, otherwise a Uint8Array holding the bits, which start at
//     bit bitOffset of bytes[0] (0 is the most significant bit) and span exactly
//     ceil((bitOffset + bitCount) / 8) bytes. The array may be shared with other bitstrings, as a
//     subarray of their bytes. Its bits up to the bitstring's last bit never change, but the bits
//     after it in the last byte may: build() grows an appended bitstring in place, and an append
//     to a bitstring that ends mid-byte writes into that byte. So code reads the bytes through
//     toBytes(), which makes a clean copy when those bits are set, right before using them, or
//     masks the last byte.
//   bitOffset: 0 to 7. Always 0 while bytes is null and for a bitstring with no bits, whose bytes
//     is an empty array.
//   leftoverBitCount: the bit count modulo 8
//   hex: the hex form of the aligned bytes, null when not built yet
//
// The bytes are aligned when bitOffset is 0 and the bits after the last bit of the last byte are
// 0. Everything that reads the bytes by index reads them through toBytes(), which aligns them,
// except the match context's bit reader. The length readers never align.
//
// A bitstring keeps the form it was created in, text or bytes. The other form is made when it's
// first needed and then kept on the term too. A bitstring created from text doesn't get its bytes
// up front, since most such strings are only rendered, and encoding them all costs script time on
// every page. Some functions that cut a binary into parts, like :binary.split/3, decode the parts
// right away.
//
// The text is set by fromText(), fromWellFormedText(), fromSegmentWithStringValue() and
// fromSegmentWithIntegerValue(), with bytes null, and by maybeSetTextFromBytes(), which decodes
// toBytes(). So a bitstring whose text is a string has bitOffset 0 and null or aligned bytes.
//
// A text that is a string is always well-formed, so it says the same as the bytes. A JS string can
// hold a lone surrogate, half of a pair, which the encoder writes as U+FFFD. fromText() and
// fromSegmentWithStringValue() put U+FFFD in the text too, fromWellFormedText() and
// fromSegmentWithIntegerValue() are only given valid text and code points, and decoding never gives
// a lone surrogate.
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

  // Gives U+FFFD for each invalid sequence, as the browser does when it reads a page. Keeps a leading
  // byte order mark, which is data in a binary.
  static #displayDecoder = new TextDecoder("utf-8", {ignoreBOM: true});

  static #encoder = new TextEncoder("utf-8");

  // Set while buildInGuard() runs build().
  static #isBuildingInGuard = false;

  // The two hex digits of each byte value.
  static #hexByByte = Array.from({length: 256}, (_item, byte) =>
    byte.toString(16).padStart(2, "0"),
  );

  // The BEAM's integers hold magnitudes below 2^4194240.
  static #MAX_INTEGER_BIT_COUNT = 4194240;

  // The smallest code point a UTF-8 sequence of each byte count may encode; a smaller one is an
  // overlong encoding.
  static #utf8MinCodePoints = [null, 0, 0x80, 0x800, 0x10000];

  // Builds the bitstring a compiled binary construction gives, raising the error the BEAM raises
  // when a segment fails. Each segment is an array of [type, index, unit, little, value, size]:
  //
  //   type: "integer", "float", "binary", "string", "append", "utf8", "utf16" or "utf32"
  //   index: the segment's number in the error cause, counted from 1
  //   unit: the segment's unit, a number
  //   little: whether the segment is little-endian
  //   value: the term the segment holds
  //   size: the size term, or null for a binary or append segment taking the whole value and for
  //     a utf segment
  //
  // A string segment holds a binary constant, taken whole whatever its size. An append segment
  // holds the bitstring the others are appended to. Like the BEAM, build() grows it in place when
  // nothing has been appended past its end, so an accumulator loop takes linear time.
  //
  // The BEAM checks the segments in three passes and raises on the first failed check: the sizes,
  // whole binaries' types and utf8 and utf32 code points first, then the append segment, then the
  // rest.
  static build(segments) {
    for (const segment of segments) {
      if (segment[0] !== "append") {
        $.#checkBuildSegmentFirstPass(segment);
      }
    }

    for (const segment of segments) {
      if (segment[0] === "append") {
        $.#checkBuildAppendSegment(segment);
      }
    }

    // The BEAM allocates the result here, and crashes trying for anything near the BEAM's size
    // limits. No browser allocates more than 2^32 bytes, so a segment over that raises the BEAM's
    // system_limit, and the encoders never start on a size they couldn't finish.
    for (const segment of segments) {
      $.#checkBuildSegmentAllocation(segment);
    }

    for (const segment of segments) {
      $.#checkBuildSegmentSecondPass(segment);
    }

    if (segments[0]?.[0] === "append") {
      return $.#buildAppend(
        segments[0][4],
        segments.slice(1).map((segment) => $.#buildSegment(segment)),
      );
    }

    return $.concat(segments.map((segment) => $.#buildSegment(segment)));
  }

  // Like build(), but returns null where build() would raise, without building the error. A
  // compiled guard only needs to know that the construction failed, and building the error costs
  // far more than the construction. Any other JS error still propagates.
  static buildInGuard(segments) {
    $.#isBuildingInGuard = true;

    try {
      return $.build(segments);
    } catch (error) {
      if (error === GUARD_BUILD_FAILURE) return null;
      throw error;
    } finally {
      $.#isBuildingInGuard = false;
    }
  }

  // The number of bytes toBytes() returns: the bit count divided by 8, rounded up. Never aligns the
  // bytes.
  static byteCount(bitstring) {
    $.maybeSetBytesFromText(bitstring);

    if (bitstring.bitOffset === 0) {
      return bitstring.bytes.length;
    }

    return Math.ceil($.calculateBitCount(bitstring) / 8);
  }

  // The text if it is already decoded and valid UTF-8, null otherwise (not decoded yet, or not
  // valid UTF-8). Never decodes: callers that need to know about invalid UTF-8 use toText() or
  // isText().
  static cachedText(bitstring) {
    return typeof bitstring.text === "string" ? bitstring.text : null;
  }

  // Never aligns the bytes.
  static calculateBitCount(bitstring) {
    $.maybeSetBytesFromText(bitstring);

    const bitOffset = bitstring.bitOffset;
    const unusedBitCount =
      (8 - ((bitOffset + bitstring.leftoverBitCount) % 8)) % 8;

    return 8 * bitstring.bytes.length - bitOffset - unusedBitCount;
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

  // Turns text joined from toJoinableText() results into the text to show: the bytes the lone
  // surrogates of each run stand for are decoded together, with U+FFFD for each invalid sequence.
  static decodeJoinedText(text) {
    if (text.isWellFormed()) {
      return text;
    }

    return text.replace(/[\u{DC80}-\u{DCFF}]+/gu, (placeholders) =>
      $.#displayDecoder.decode(
        Uint8Array.from(placeholders, (char) => char.charCodeAt(0) - 0xdc00),
      ),
    );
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

    const bytes1 = $.toBytes(bitstring1);
    const bytes2 = $.toBytes(bitstring2);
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
    // (text is false once the bytes failed to decode, so only a string takes it, and the text of a
    // bitstring with leftover bits is decoded from a padded last byte, so it can't be joined)
    // Notice: this also covers the case when an empty array is given (an empty bitstring is returned)
    if (
      bitstrings.every(
        (bs) => bs.leftoverBitCount === 0 && typeof bs.text === "string",
      )
    ) {
      const text = bitstrings.map((bs) => bs.text).join("");
      return $.fromWellFormedText(text);
    }

    bitstrings.forEach((bs) => $.toBytes(bs));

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

      // Not >>> 3, which wraps past 2^32 bits (512 MiB)
      const byteOffset = Math.floor(bitOffset / 8);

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
      bitOffset: 0,
      leftoverBitCount: resultLeftoverBitCount,
      hex: null,
    };
  }

  // Gives null for a float chunk that is an infinity or NaN, and for an integer chunk whose value is
  // too big for the BEAM: neither matches.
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
        return $.matchIntegerChecked(
          $.startMatch(chunk),
          $.calculateBitCount(chunk),
          signedness === "signed",
          endianness === "little",
        );

      // The chunk holds exactly the sequence that utf8SegmentBitCount() measured and validated, so
      // the code point is read without validating it again.
      case "utf8": {
        const bytes = $.toBytes(chunk);

        return Type.integer($.decodeUtf8CodePoint(bytes, 0, bytes.length));
      }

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

  // The map key of a bitstring (see Type.encodeMapKey()). Text carries its length, so text holding
  // a comma or a parenthesis can't run into the next item of a list or tuple key and make two
  // different keys equal. A bitstring that isn't text keys by its hex form, which holds neither.
  static encodeMapKey(bitstring) {
    const text = $.wellFormedText(bitstring);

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
      if (
        !Type.isInteger(segment.size) ||
        Type.integerToBigInt(segment.size) < 0n
      ) {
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
        return Type.isInteger(segment.value)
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
      bitOffset: 0,
      leftoverBitCount,
      hex: null,
    };
  }

  // A leftoverBitCount above 0 says how many bits of the last byte are used, counted from its
  // most significant bit.
  static fromBytes(bytes, leftoverBitCount = 0) {
    const uint8Bytes =
      bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);

    return {
      type: "bitstring",
      text: null,
      bytes: uint8Bytes,
      bitOffset: 0,
      leftoverBitCount,
      hex: null,
    };
  }

  // Reads the hex digits of the bytes, two per byte. A binary that is not valid UTF-8 arrives in
  // lowercase hex, since a string literal can carry text and nothing else, and uppercase digits
  // read too. The hex cache is left empty: maybeResolveHex() owns it and derives it from the
  // bytes in one spelling, so a map key never depends on how a caller happened to write its hex.
  //
  // Each digit is decoded from its char code. The digits aren't validated: a character that is
  // not a hex digit gives an arbitrary byte. leftoverBitCount is the same as in fromBytes().
  static fromHex(hex, leftoverBitCount = 0) {
    const byteCount = hex.length >> 1;
    const bytes = new Uint8Array(byteCount);

    for (let i = 0, j = 0; j < byteCount; i += 2, j++) {
      bytes[j] = ($.#hexDigitValue(hex, i) << 4) | $.#hexDigitValue(hex, i + 1);
    }

    return $.fromBytes(bytes, leftoverBitCount);
  }

  // Like the BEAM, raises for a segment it can't build, naming its 1-based position.
  // #validateSegments() picks the segment the BEAM names when several fail.
  static fromSegments(segments) {
    $.#validateSegments(segments);

    const bitstrings = segments.map((segment) => {
      switch ($.#segmentValueType(segment)) {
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
    const value = Type.isFloat(segment.value)
      ? Type.floatToNumber(segment.value)
      : Type.integerToNumber(segment.value);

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
      bitOffset: 0,
      leftoverBitCount: 0,
      hex: null,
    };
  }

  // TODO: support utf16 and utf32 type modifiers
  static fromSegmentWithIntegerValue(segment) {
    const value = Type.integerToBigInt(segment.value);

    // Every caller has checked that the code point isn't a surrogate, so the text is well-formed
    if (segment.type === "utf8") {
      return {
        type: "bitstring",
        text: String.fromCodePoint(Number(value)),
        bytes: null,
        bitOffset: 0,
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
    const valueStr = segment.value.value.toWellFormed();

    // TODO: this won't work correctly for utf16 and utf32
    // Fast path: if no size specified, use the entire string
    if (segment.size === null) {
      return $.fromWellFormedText(valueStr);
    }

    // Calculate the bit count from size and unit (do this before encoding for potential early returns)
    const bitCount = $.calculateSegmentBitCount(segment);
    const completeBytes = Math.floor(bitCount / 8);
    const leftoverBits = bitCount % 8;

    const byteLength = $.calculateTextByteCount(valueStr);

    // If we know we need the complete string and no leftover bits, avoid encoding
    if (completeBytes === byteLength && leftoverBits === 0) {
      return $.fromWellFormedText(valueStr);
    }

    const sourceBytes = $.#encoder.encode(valueStr);

    // Fast path: if we need all complete bytes but no leftover bits
    if (leftoverBits === 0) {
      // We can use a subarray view of the original bytes to avoid copying
      return {
        type: "bitstring",
        text: null,
        bytes: sourceBytes.subarray(0, completeBytes),
        bitOffset: 0,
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
      bitOffset: 0,
      leftoverBitCount: leftoverBits,
      hex: null,
    };
  }

  // Builds a binary from a JS string. A lone surrogate becomes U+FFFD, as it does in the bytes.
  static fromText(text) {
    return $.fromWellFormedText(
      text.isWellFormed() ? text : text.toWellFormed(),
    );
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

  // Builds a binary from text known to hold no lone surrogate, like text joined from the texts of
  // bitstrings, without scanning it.
  static fromWellFormedText(text) {
    return {
      type: "bitstring",
      text,
      bytes: null,
      bitOffset: 0,
      leftoverBitCount: 0,
      hex: null,
    };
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
    const bytes = $.toBytes(bitstring);
    const patternBytes = $.toBytes(pattern);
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

  // A bitstring with no bits has empty bytes whatever part it was taken from, so this never needs
  // the bit count. The text is read only when there are no bytes.
  static isEmpty(bitstring) {
    return bitstring.bytes !== null
      ? bitstring.bytes.length === 0
      : bitstring.text === "";
  }

  // Whether the term is a match context, which byte_size/1 and bit_size/1 measure from its
  // position.
  static isMatchContext(term) {
    return term instanceof MatchContext;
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

  // The runs toUtf8Runs() gives, of a leading part of the binary that holds at least its first
  // characterCount characters, or the whole binary when it has fewer. An invalid byte counts as a
  // character. The rest of a large binary isn't read. The part can end in the middle of a character,
  // always one past the characters asked for.
  static leadingUtf8Runs(binary, characterCount) {
    const text = $.cachedText(binary);

    if (text !== null) {
      // A character takes at most 2 UTF-16 code units
      const leadingText = text.slice(0, 2 * characterCount);

      return leadingText === "" ? [] : [leadingText];
    }

    // A character takes at most 4 bytes
    const bitCount = Math.min(
      $.calculateBitCount(binary),
      8 * 4 * characterCount,
    );

    return $.toUtf8Runs($.takeChunk(binary, 0, bitCount));
  }

  // How many bits of the last byte are used, 0 when the bitstring is a binary.
  static leftoverBitCount(bitstring) {
    return bitstring.leftoverBitCount;
  }

  // Records that a binary isn't valid UTF-8, for a caller that already knows, so toText() doesn't
  // decode it to find out.
  static markNotText(bitstring) {
    bitstring.text = false;
  }

  // Reads the next bitCount bits of a match context as a bitstring term and moves past them.
  static matchBitstring(context, bitCount) {
    const offset = context.offset;
    context.offset = offset + bitCount;

    return $.takeChunk(context.bitstring, offset, bitCount);
  }

  // The remaining bits of a match context, as an integer term.
  static matchContextBitSize(context) {
    return Type.integer(context.bitCount - context.offset);
  }

  // The remaining bits of a match context divided by 8 rounded up, as an integer term.
  static matchContextByteSize(context) {
    return Type.integer(Math.ceil((context.bitCount - context.offset) / 8));
  }

  // Reads the next bitCount bits (at most 31) of a match context as an unsigned big-endian
  // number, moves past them and returns whether they equal the value, a JS number.
  static matchEquals(context, bitCount, value) {
    const offset = context.offset;
    context.offset = offset + bitCount;

    return (
      $.#readUnsignedBits(
        context.bytes,
        context.bytesBitOffset + offset,
        bitCount,
      ) === value
    );
  }

  // Reads the next bitCount bits of a match context as a float term and moves past them. 0 bits
  // give 0.0 and leave the position. Any size but 0, 16, 32 or 64 bits, or an infinity or NaN,
  // gives null and leaves the position, as the BEAM's float match fails on them. The caller has
  // already checked that the bits are there.
  static matchFloat(context, bitCount, isLittle) {
    if (bitCount === 0) {
      return Type.float(0);
    }

    if (bitCount !== 16 && bitCount !== 32 && bitCount !== 64) {
      return null;
    }

    const chunk = $.takeChunk(context.bitstring, context.offset, bitCount);
    const value = $.#decodeFloat($.toBytes(chunk), isLittle);

    if (!Number.isFinite(value)) {
      return null;
    }

    context.offset += bitCount;

    return Type.float(value);
  }

  // Reads the next bitCount bits of a match context as an integer term and moves past them.
  // Little-endian reads whose size isn't a multiple of 8 take the slow path, which follows the
  // BEAM's rules for the leftover bits.
  static matchInteger(context, bitCount, isSigned, isLittle) {
    const offset = context.offset;
    context.offset = offset + bitCount;

    if (bitCount > 32 || (isLittle && bitCount % 8 !== 0)) {
      return $.toInteger(
        $.takeChunk(context.bitstring, offset, bitCount),
        isSigned ? "signed" : "unsigned",
        isLittle ? "little" : "big",
      );
    }

    const bitOffset = context.bytesBitOffset + offset;
    let value;

    if (isLittle) {
      value = 0;

      for (let i = bitCount - 8; i >= 0; i -= 8) {
        value =
          value * 256 + $.#readUnsignedBits(context.bytes, bitOffset + i, 8);
      }
    } else {
      value = $.#readUnsignedBits(context.bytes, bitOffset, bitCount);
    }

    if (isSigned && bitCount > 0 && value >= 2 ** (bitCount - 1)) {
      value -= 2 ** bitCount;
    }

    return Type.integer(value);
  }

  // Like matchInteger, but returns null and leaves the position when the value is too big for the
  // BEAM, whose integers hold magnitudes below 2^4194240. Only a read of more bits than that can
  // give such a value. For one, the value fits only when every bit past the low 4194240 is the
  // fill bit (0, or the sign bit when signed), so those bits are checked first and only the low
  // ones are read: no BigInt past the limit is built, which also keeps reads past V8's 2^30-bit
  // BigInt limit from throwing. Big-endian puts the extra bits first, little-endian last.
  static matchIntegerChecked(context, bitCount, isSigned, isLittle) {
    const maxBitCount = $.#MAX_INTEGER_BIT_COUNT;

    if (bitCount <= maxBitCount) {
      return $.matchInteger(context, bitCount, isSigned, isLittle);
    }

    const offset = context.offset;
    const extraBitCount = bitCount - maxBitCount;
    const extraStart = isLittle ? offset + maxBitCount : offset;
    const lowStart = isLittle ? offset : offset + extraBitCount;

    const extraBitOffset = context.bytesBitOffset + extraStart;

    const fill = isSigned
      ? $.#readUnsignedBits(context.bytes, extraBitOffset, 1)
      : 0;

    if (!$.#bitsAllEqual(context.bytes, extraBitOffset, extraBitCount, fill)) {
      return null;
    }

    context.offset = lowStart;
    const low = Type.integerToBigInt(
      $.matchInteger(context, maxBitCount, false, isLittle),
    );

    // All fill bits set make the value low - 2^4194240, which is too big when low is 0.
    if (fill === 1 && low === 0n) {
      context.offset = offset;
      return null;
    }

    context.offset = offset + bitCount;

    return Type.integer(fill === 1 ? low - (1n << BigInt(maxBitCount)) : low);
  }

  // The bit count of a variable-size match segment, size times unit, as a JS number, or -1 when
  // the size isn't a non-negative integer term or the segment needs more bits than are left.
  // BigInt keeps a huge size like 2^70 exact until it is known to fit.
  static matchSize(context, size, unit) {
    if (!Type.isInteger(size)) {
      return -1;
    }

    const bitCount = Type.integerToBigInt(size) * BigInt(unit);

    if (bitCount < 0n || bitCount > BigInt(context.bitCount - context.offset)) {
      return -1;
    }

    return Number(bitCount);
  }

  // Whether the next bitCount bits of a match context equal the first bitCount bits of the binary
  // term string, moving past them only when they do. False when fewer than bitCount bits are
  // left. The leftover bitCount % 8 bits are compared against the top bits of the string's next
  // byte.
  static matchString(context, bitCount, string) {
    const offset = context.offset;

    if (context.bitCount - offset < bitCount) {
      return false;
    }

    const bytes = $.toBytes(string);
    const byteCount = Math.floor(bitCount / 8);
    const bitOffset = context.bytesBitOffset + offset;

    for (let i = 0; i < byteCount; i++) {
      if (
        $.#readUnsignedBits(context.bytes, bitOffset + i * 8, 8) !== bytes[i]
      ) {
        return false;
      }
    }

    const leftoverBitCount = bitCount % 8;

    if (
      leftoverBitCount > 0 &&
      $.#readUnsignedBits(
        context.bytes,
        bitOffset + byteCount * 8,
        leftoverBitCount,
      ) !==
        bytes[byteCount] >> (8 - leftoverBitCount)
    ) {
      return false;
    }

    context.offset = offset + bitCount;

    return true;
  }

  // The bits of a match context from its position to the end, leaving the position as is. From
  // position 0 that is the source bitstring itself.
  static matchTail(context) {
    const offset = context.offset;

    if (offset === 0) {
      return context.bitstring;
    }

    return $.takeChunk(context.bitstring, offset, context.bitCount - offset);
  }

  // Reads a UTF-16 code point from a match context as an integer term and moves past it: one
  // 16-bit unit, or a high surrogate unit followed by a low one. Gives null and leaves the
  // position when fewer bits are left or the units don't make a code point.
  static matchUtf16(context, isLittle) {
    const offset = context.offset;
    const bitsLeft = context.bitCount - offset;

    if (bitsLeft < 16) {
      return null;
    }

    const bitOffset = context.bytesBitOffset + offset;
    const high = $.#readUnsignedBytes(context.bytes, bitOffset, 2, isLittle);

    if (high < 0xd800 || high > 0xdfff) {
      context.offset = offset + 16;
      return Type.integer(high);
    }

    if (high > 0xdbff || bitsLeft < 32) {
      return null;
    }

    const low = $.#readUnsignedBytes(
      context.bytes,
      bitOffset + 16,
      2,
      isLittle,
    );

    if (low < 0xdc00 || low > 0xdfff) {
      return null;
    }

    context.offset = offset + 32;

    return Type.integer(0x10000 + (high - 0xd800) * 0x400 + (low - 0xdc00));
  }

  // Reads a UTF-32 code point from a match context as an integer term and moves past it. Gives
  // null and leaves the position when fewer than 32 bits are left or the value is a surrogate or
  // past 0x10FFFF.
  static matchUtf32(context, isLittle) {
    const offset = context.offset;

    if (context.bitCount - offset < 32) {
      return null;
    }

    const codePoint = $.#readUnsignedBytes(
      context.bytes,
      context.bytesBitOffset + offset,
      4,
      isLittle,
    );

    if ((codePoint >= 0xd800 && codePoint <= 0xdfff) || codePoint > 0x10ffff) {
      return null;
    }

    context.offset = offset + 32;

    return Type.integer(codePoint);
  }

  // Reads a UTF-8 code point from a match context as an integer term and moves past its bytes.
  // Gives null and leaves the position when the bytes from the position don't start a valid
  // sequence, including one cut short by the end.
  static matchUtf8(context) {
    const offset = context.offset;
    const bitsLeft = context.bitCount - offset;

    if (bitsLeft < 8) {
      return null;
    }

    const bitOffset = context.bytesBitOffset + offset;
    const firstByte = $.#readUnsignedBits(context.bytes, bitOffset, 8);

    // ASCII needs no copy.
    if (firstByte < 0x80) {
      context.offset = offset + 8;
      return Type.integer(firstByte);
    }

    const sequenceBytes = new Uint8Array(Math.min(4, Math.floor(bitsLeft / 8)));
    sequenceBytes[0] = firstByte;

    for (let i = 1; i < sequenceBytes.length; i++) {
      sequenceBytes[i] = $.#readUnsignedBits(
        context.bytes,
        bitOffset + i * 8,
        8,
      );
    }

    const byteCount = $.#utf8SequenceByteCount(sequenceBytes, 0);

    if (byteCount === 0) {
      return null;
    }

    context.offset = offset + byteCount * 8;

    return Type.integer($.decodeUtf8CodePoint(sequenceBytes, 0, byteCount));
  }

  static maybeResolveHex(bitstring) {
    if (bitstring.hex === null) {
      const bytes = $.toBytes(bitstring);
      const parts = new Array(bytes.length);

      for (let i = 0; i < bytes.length; i++) {
        parts[i] = $.#hexByByte[bytes[i]];
      }

      // Joined once rather than built with +=, which makes V8 keep a tree of small strings that
      // takes many times the memory of the flat string.
      bitstring.hex = parts.join("");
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
        bitstring.text = $.#decoder.decode($.toBytes(bitstring));
      } catch {
        bitstring.text = false;
      }
    }
  }

  // The number of bytes the bitstring keeps in memory: the size of the larger buffer it's a part of,
  // or its own size when there is none. The BEAM holds a bitstring of up to 512 bits on the heap and
  // counts only its whole bytes, a larger one counts the last partial byte too. Never aligns the
  // bytes, since that would replace the part by a copy and change the answer.
  static referencedByteCount(bitstring) {
    $.maybeSetBytesFromText(bitstring);

    const bufferByteCount = bitstring.bytes.buffer.byteLength;

    // Not bytes.length, since a part that starts mid-byte can span one byte more than it holds.
    if (bufferByteCount > $.byteCount(bitstring)) {
      return bufferByteCount;
    }

    const bitCount = $.calculateBitCount(bitstring);

    return bitCount <= 512 ? Math.floor(bitCount / 8) : Math.ceil(bitCount / 8);
  }

  // TODO: support utf8, utf16 and utf32 type modifiers
  static resolveSegmentSize(segment) {
    if (segment.size !== null) {
      return Type.integerToNumber(segment.size);
    }

    switch (segment.type) {
      case "binary":
        if (segment.value.type === "string") {
          return $.calculateTextByteCount(segment.value.value);
        }

        // bitstring
        return $.byteCount(segment.value);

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
    const text = $.wellFormedText(bitstring);

    return text === null ? $.#serializeAsHex(bitstring) : `s${text}`;
  }

  // Starts a binary match: the same match context with its position kept for a match context, a
  // new one at position 0 for a bitstring, null for any other term.
  static startMatch(term) {
    if (term instanceof MatchContext) {
      return term;
    }

    if (Type.isBitstring(term)) {
      return new MatchContext(term);
    }

    return null;
  }

  // A part of the bitstring, as a view on the same bytes: it shares them with the bitstring (and
  // with every other part taken from it) and starts at whatever bit the part starts at, so taking
  // a part copies nothing. toBytes aligns a part into its own copy the first time something needs
  // its bytes aligned. The bitstring itself isn't changed.
  static takeChunk(bitstring, chunkOffset, chunkSize) {
    const bitstringBitCount = $.calculateBitCount(bitstring);

    // Early return for taking the entire bitstring
    if (chunkOffset === 0 && chunkSize === bitstringBitCount) {
      return bitstring;
    }

    // A bitstring with no bits has empty bytes and starts at bit 0
    if (chunkSize === 0) {
      return {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array(0),
        bitOffset: 0,
        leftoverBitCount: 0,
        hex: null,
      };
    }

    // calculateBitCount above filled the bytes from the text when needed.
    // Math.floor/Math.ceil rather than bit shifts, since bit offsets can pass 2^31.
    const startBit = bitstring.bitOffset + chunkOffset;

    return {
      type: "bitstring",
      text: null,
      bytes: bitstring.bytes.subarray(
        Math.floor(startBit / 8),
        Math.ceil((startBit + chunkSize) / 8),
      ),
      bitOffset: startBit % 8,
      leftoverBitCount: chunkSize % 8,
      hex: null,
    };
  }

  // The aligned bytes: built from the text first if needed, and when the bits don't start at bit 0
  // or the bits after the last one aren't 0, replaced by an aligned copy cached on the term, so a
  // bitstring is copied at most once. Callers never change the array: it is the bitstring's own
  // storage and may be shared with other bitstrings.
  static toBytes(bitstring) {
    $.maybeSetBytesFromText(bitstring);

    const bytes = bitstring.bytes;
    const leftoverBitCount = bitstring.leftoverBitCount;

    if (
      bitstring.bitOffset !== 0 ||
      (leftoverBitCount !== 0 &&
        (bytes[bytes.length - 1] & (0xff >>> leftoverBitCount)) !== 0)
    ) {
      bitstring.bytes = $.#alignedBytes(bitstring);
      bitstring.bitOffset = 0;
    }

    return bitstring.bytes;
  }

  static toCodepoints(bitstring) {
    $.maybeSetTextFromBytes(bitstring);
    return Type.charlist(bitstring.text);
  }

  // The text to show for a binary: its text, with U+FFFD for each invalid sequence of a binary that
  // isn't valid UTF-8, as the browser shows the same bytes in a page. It isn't kept on the term, whose
  // text has to agree with its bytes.
  static toDisplayText(binary) {
    const text = $.toText(binary);

    return text === false ? $.#displayDecoder.decode($.toBytes(binary)) : text;
  }

  static toFloat(bitstring, endianness) {
    const bytes = $.toBytes(bitstring);

    if (bytes.length === 0) {
      return Type.float(0.0);
    }

    const result = $.#decodeFloat(bytes, endianness === "little");

    // The BEAM has no NaN or infinity floats, so bits that encode one
    // don't decode to a float.
    return Number.isFinite(result) ? Type.float(result) : null;
  }

  static toInteger(bitstring, signedness, endianness) {
    // The private helpers below read bitstring.bytes, aligned here.
    const bytes = $.toBytes(bitstring);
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

  // The text of a binary that is going to be joined with the text of others. A character can be split
  // between two binaries, so each byte that isn't a part of a valid sequence is kept as a lone
  // surrogate, U+DC00 plus the byte, which no valid text holds. The joined text has to go through
  // decodeJoinedText() before it's shown.
  static toJoinableText(binary) {
    const text = $.toText(binary);

    if (text !== false) {
      return text;
    }

    return $.toUtf8Runs(binary)
      .map((run) =>
        typeof run === "string"
          ? run
          : Array.from(run, (byte) => String.fromCharCode(0xdc00 + byte)).join(
              "",
            ),
      )
      .join("");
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
    const bytes = $.toBytes(bitstring);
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

    const sequenceByteCount = $.getUtf8SequenceLength(
      $.toBytes(leaderChunk)[0],
    );

    if (sequenceByteCount === false) {
      return null;
    }

    const sequenceBitCount = 8 * sequenceByteCount;

    if (bitOffset + sequenceBitCount > bitCount) {
      return null;
    }

    const sequenceChunk = $.takeChunk(bitstring, bitOffset, sequenceBitCount);

    try {
      // The decoder is fatal, so it rejects everything the leader byte alone
      // can't rule out.
      $.#decoder.decode($.toBytes(sequenceChunk));
    } catch {
      return null;
    }

    return sequenceBitCount;
  }

  static validateCodePoint(codePoint) {
    if (typeof codePoint === "bigint") {
      codePoint = Number(codePoint);
    }

    // The range String.fromCodePoint takes, checked without the RangeError it throws, which a
    // compiled guard would otherwise build on every failing utf segment. 0x10FFFF = 1114111
    return (
      Number.isInteger(codePoint) && codePoint >= 0 && codePoint <= 0x10ffff
    );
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

  // The text a bitstring's bytes hold, or null when they aren't valid UTF-8 or aren't whole bytes.
  static wellFormedText(bitstring) {
    return $.isText(bitstring) ? bitstring.text : null;
  }

  static #calculateSegmentValueBitCount(value) {
    return value.type === "string"
      ? 8 * $.calculateTextByteCount(value.value)
      : $.calculateBitCount(value);
  }

  // An aligned copy of the bitstring's bits: shifted to start at bit 0, with the bits after the
  // last one set to 0.
  static #alignedBytes(bitstring) {
    const bytes = bitstring.bytes; // Local reference to array performance optimization
    const bitOffset = bitstring.bitOffset;
    const leftoverBitCount = bitstring.leftoverBitCount;
    const resultByteCount = Math.ceil($.calculateBitCount(bitstring) / 8);

    let resultBytes;

    if (bitOffset === 0) {
      resultBytes = bytes.slice(0, resultByteCount);
    } else {
      const rightShift = 8 - bitOffset;
      resultBytes = new Uint8Array(resultByteCount);

      // Reading past the end gives undefined, which >>> treats as 0
      for (let i = 0; i < resultByteCount; i++) {
        resultBytes[i] =
          ((bytes[i] << bitOffset) | (bytes[i + 1] >>> rightShift)) & 0xff;
      }
    }

    if (leftoverBitCount > 0) {
      resultBytes[resultByteCount - 1] &= 0xff << (8 - leftoverBitCount);
    }

    return resultBytes;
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

  // Whether all bitCount bits from the offset equal the bit, 0 or 1, read 32 at a time.
  static #bitsAllEqual(bytes, offset, bitCount, bit) {
    for (let i = 0; i < bitCount; i += 32) {
      const width = Math.min(32, bitCount - i);
      const expected = bit === 1 ? 2 ** width - 1 : 0;

      if ($.#readUnsignedBits(bytes, offset + i, width) !== expected) {
        return false;
      }
    }

    return true;
  }

  // Appends the parts to the accumulator. When the accumulator ends where its buffer's written
  // bits end and the buffer has room, the parts are written right after it and the result is a
  // longer view on the same buffer, so every earlier view keeps its bits. Otherwise the
  // accumulator is copied into a new buffer, with room for as much again when it ended where its
  // buffer's written bits end (a loop that ran out of room), so growth is amortized.
  static #buildAppend(acc, parts) {
    // First, since a part may be the accumulator itself, and toBytes() may replace its bytes.
    let partBitCount = 0;

    for (const part of parts) {
      $.toBytes(part);
      partBitCount += $.calculateBitCount(part);
    }

    if (partBitCount === 0) {
      return acc;
    }

    $.maybeSetBytesFromText(acc);

    const accBitCount = $.calculateBitCount(acc);
    const resultBitCount = accBitCount + partBitCount;

    let buffer = acc.bytes.buffer;
    let byteOffset = acc.bytes.byteOffset;
    let bitOffset = acc.bitOffset;
    let endBit = 8 * byteOffset + bitOffset + accBitCount;

    const isAtWrittenEnd = WRITABLE_BUFFER_ENDS.get(buffer) === endBit;

    if (!isAtWrittenEnd || 8 * buffer.byteLength < endBit + partBitCount) {
      const accBytes = $.toBytes(acc);
      const neededByteCount = Math.ceil(resultBitCount / 8);

      buffer = null;

      // When doubling doesn't fit, a smaller reserve still keeps the next appends in place,
      // which an exact-size buffer wouldn't. The error isn't checked, since Firefox throws the
      // plain string "out of memory" instead of a RangeError for a buffer it can't allocate.
      if (isAtWrittenEnd) {
        for (const factor of [2, 1.25]) {
          try {
            buffer = new ArrayBuffer(Math.ceil(factor * neededByteCount));
            break;
          } catch {
            // Goes on to the smaller reserve
          }
        }
      }

      buffer ??= new ArrayBuffer(neededByteCount);
      new Uint8Array(buffer).set(accBytes);

      byteOffset = 0;
      bitOffset = 0;
      endBit = accBitCount;
    }

    const newEndBit = endBit + partBitCount;
    const resultBytes = new Uint8Array(buffer, 0, Math.ceil(newEndBit / 8));

    let position = endBit;

    for (const part of parts) {
      const bitCount = $.calculateBitCount(part);

      if (bitCount === 0) continue;

      // Not >>> 3, which wraps past 2^32 bits (512 MiB)
      const positionByte = Math.floor(position / 8);

      if (position % 8 === 0) {
        $.#appendBitstringAtByteBoundary(resultBytes, positionByte, part);
      } else {
        // ORs into the byte it starts in, whose bits past position are 0
        $.#appendBitstringNotAtByteBoundary(
          resultBytes,
          positionByte,
          position,
          part,
        );
      }

      position += bitCount;
    }

    WRITABLE_BUFFER_ENDS.set(buffer, newEndBit);

    return {
      type: "bitstring",
      text: null,
      bytes: resultBytes.subarray(byteOffset),
      bitOffset,
      leftoverBitCount: resultBitCount % 8,
      hex: null,
    };
  }

  static #buildCodeUnits(codeUnits, byteCountPerUnit, isLittleEndian) {
    const bytes = new Uint8Array(codeUnits.length * byteCountPerUnit);
    const dataView = new DataView(bytes.buffer);

    codeUnits.forEach((codeUnit, i) => {
      if (byteCountPerUnit === 2) {
        dataView.setUint16(2 * i, codeUnit, isLittleEndian);
      } else {
        dataView.setUint32(4 * i, codeUnit, isLittleEndian);
      }
    });

    return $.fromBytes(bytes);
  }

  static #buildSegment([type, , unit, little, value, size]) {
    switch (type) {
      case "append":
      case "string":
        return value;

      case "binary":
        return size === null
          ? value
          : $.takeChunk(value, 0, Number($.#buildSegmentBitCount(unit, size)));

      case "float":
        return $.fromSegmentWithFloatValue(
          $.#buildSegmentForEncoder(type, unit, little, value, size),
        );

      case "integer":
        return $.fromSegmentWithIntegerValue(
          $.#buildSegmentForEncoder(type, unit, little, value, size),
        );

      case "utf8":
        return $.fromText(
          String.fromCodePoint(Number(Type.integerToBigInt(value))),
        );

      case "utf16": {
        const codePoint = Number(Type.integerToBigInt(value));

        const codeUnits =
          codePoint < 0x10000
            ? [codePoint]
            : [
                0xd800 + ((codePoint - 0x10000) >> 10),
                0xdc00 + ((codePoint - 0x10000) & 0x3ff),
              ];

        return $.#buildCodeUnits(codeUnits, 2, little);
      }

      case "utf32":
        return $.#buildCodeUnits(
          [Number(Type.integerToBigInt(value))],
          4,
          little,
        );
    }
  }

  // The segment's size times its unit, as a BigInt.
  static #buildSegmentBitCount(unit, size) {
    return Type.integerToBigInt(size) * BigInt(unit);
  }

  static #buildSegmentForEncoder(type, unit, little, value, size) {
    return Type.bitstringSegment(value, {
      type,
      size,
      unit,
      endianness: little ? "little" : "big",
    });
  }

  // The first byteCount bytes as an unsigned BigInt, through one hex string, so the work stays
  // linear in the byte count where shifting byte by byte would be quadratic.
  // Leading zero bytes are skipped first, so an all-zero or mostly-zero input allocates no digits
  // for them.
  static #bytesToBigInt(bytes, byteCount, isLittleEndian) {
    // Position i in most-significant-first order.
    const byteAt = (i) => bytes[isLittleEndian ? byteCount - 1 - i : i];

    let start = 0;

    while (start < byteCount && byteAt(start) === 0) {
      start++;
    }

    if (start === byteCount) {
      return 0n;
    }

    const digits = new Array(byteCount - start);

    for (let i = start; i < byteCount; i++) {
      digits[i - start] = byteAt(i).toString(16).padStart(2, "0");
    }

    return BigInt("0x" + digits.join(""));
  }

  static #checkBuildAppendSegment([, index, unit, , value]) {
    if (!Type.isBitstring(value)) {
      $.#raiseBuildError(index, "binary", "type", value);
    }

    if ($.calculateBitCount(value) % unit !== 0) {
      $.#raiseBuildError(index, "binary", "unit", value);
    }
  }

  static #checkBuildSegmentAllocation([type, index, unit, , , size]) {
    if (
      type !== "append" &&
      size !== null &&
      $.#buildSegmentBitCount(unit, size) > 2n ** 35n
    ) {
      $.#raiseBuildError(index, type, "size", size, "system_limit");
    }
  }

  static #checkBuildSegmentFirstPass([type, index, unit, , value, size]) {
    if (size !== null) {
      if (!Type.isInteger(size) || Type.integerToBigInt(size) < 0n) {
        $.#raiseBuildError(index, type, "size", size);
      }

      // The BEAM raises system_limit here for a size of 2^59 or more, and with a unit above 1 for a
      // size of 2^52 or more on ARM, or one whose bit count overflows 64 bits on x86. This follows
      // x86, which CI runs on. The browser's own limit is checked after this pass, see build().
      if (
        Type.integerToBigInt(size) >= 2n ** 59n ||
        $.#buildSegmentBitCount(unit, size) >= 2n ** 64n
      ) {
        $.#raiseBuildError(index, type, "size", size, "system_limit");
      }
    } else if (type === "binary" && !Type.isBitstring(value)) {
      $.#raiseBuildError(index, type, "type", value);
    }

    if ((type === "utf8" || type === "utf32") && !$.#isBuildCodePoint(value)) {
      $.#raiseBuildError(index, type, "type", value);
    }
  }

  static #checkBuildSegmentSecondPass([type, index, unit, , value, size]) {
    switch (type) {
      case "binary":
        if (size === null) {
          if ($.calculateBitCount(value) % unit !== 0) {
            $.#raiseBuildError(index, type, "unit", value);
          }
        } else if (!Type.isBitstring(value)) {
          $.#raiseBuildError(index, type, "type", value);
        } else if (
          BigInt($.calculateBitCount(value)) <
          $.#buildSegmentBitCount(unit, size)
        ) {
          $.#raiseBuildError(index, type, "short", value);
        }

        break;

      case "float": {
        const bitCount = $.#buildSegmentBitCount(unit, size);

        if (bitCount !== 16n && bitCount !== 32n && bitCount !== 64n) {
          $.#raiseBuildError(index, type, "invalid", Type.integer(bitCount));
        }

        if (!Type.isNumber(value)) {
          $.#raiseBuildError(index, type, "type", value);
        }

        if (
          Type.isInteger(value) &&
          !Number.isFinite(Type.integerToNumber(value))
        ) {
          $.#raiseBuildError(index, type, "no_float", value);
        }

        break;
      }

      case "integer":
        if (!Type.isInteger(value)) {
          $.#raiseBuildError(index, type, "type", value);
        }

        break;

      case "utf16":
        if (!$.#isBuildCodePoint(value)) {
          $.#raiseBuildError(index, type, "type", value);
        }

        break;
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
      bitOffset: 0,
      leftoverBitCount: 0,
      hex: null,
    };
  }

  // Decodes 8, 4 or 2 bytes as a float, a JS number.
  static #decodeFloat(bytes, isLittleEndian) {
    const byteCount = bytes.length;

    if (byteCount === 8) {
      const buffer = new ArrayBuffer(8);
      new Uint8Array(buffer).set(bytes);
      return new DataView(buffer).getFloat64(0, isLittleEndian);
    }

    if (byteCount === 4) {
      const buffer = new ArrayBuffer(4);
      new Uint8Array(buffer).set(bytes);
      return new DataView(buffer).getFloat32(0, isLittleEndian);
    }

    // JavaScript has no native 16-bit float, so it is decoded by hand.
    return $.#decodeFloat16(bytes, isLittleEndian);
  }

  static #decodeFloat16(bytes, isLittleEndian) {
    const byte1 = isLittleEndian ? bytes[1] : bytes[0];
    const byte2 = isLittleEndian ? bytes[0] : bytes[1];

    const sign = byte1 & 0x80 ? -1 : 1;
    const exponent = (byte1 & 0x7c) >> 2;
    const fraction = ((byte1 & 0x03) << 8) | byte2;

    // Handle special cases
    if (exponent === 31) {
      return fraction === 0 ? sign * Infinity : NaN;
    }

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

    const segmentBitCount = Type.integerToNumber(segment.size) * unit;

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

    if (Type.isFloat(value)) {
      return null;
    }

    if (!Type.isInteger(value)) {
      return $.#segmentFailure("float", "type", value);
    }

    // Like the BEAM, fail only for an integer too big for a double. An integer that fits a
    // double but not a narrower segment gives infinity's bytes, the same as a float does.
    return Number.isFinite(Type.integerToNumber(value))
      ? null
      : $.#segmentFailure("float", "no_float", value);
  }

  // A string literal is encoded at compile time on the BEAM, so it always fits a utf segment.
  static #findUtfSegmentFailure(segment) {
    const value = segment.value;

    if (value.type === "string" || $.#isBuildCodePoint(value)) {
      return null;
    }

    return $.#segmentFailure(segment.type, "type", value);
  }

  // Expects a segment of 32 bits or less with a safe integer value.
  // Bitwise ops convert the value to 32 bits, keeping its low 32 bits,
  // and only the low bitCount bits end up in the segment, so the result is exact.
  static #fromSegmentWithIntegerValueUpTo32Bits(segment) {
    const numberValue = Type.integerToNumber(segment.value);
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
        bitOffset: 0,
        leftoverBitCount: leftoverBits,
        hex: null,
      };
    } else if (bitCount === 16 && completeBytes === 2) {
      dataView.setUint16(0, numberValue & 0xffff, isLittleEndian);

      return {
        type: "bitstring",
        text: null,
        bytes: bytesArray,
        bitOffset: 0,
        leftoverBitCount: leftoverBits,
        hex: null,
      };
    } else if (bitCount === 32 && completeBytes === 4) {
      dataView.setUint32(0, numberValue & 0xffffffff, isLittleEndian);

      return {
        type: "bitstring",
        text: null,
        bytes: bytesArray,
        bitOffset: 0,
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
      bitOffset: 0,
      leftoverBitCount: leftoverBits,
      hex: null,
    };
  }

  static #fromSegmentWithIntegerValueAsBigInt(segment) {
    const value = Type.integerToBigInt(segment.value);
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
        bitOffset: 0,
        leftoverBitCount: leftoverBits,
        hex: null,
      };
    }

    // The leftover bits are the value's lowest bits in big endian, and its highest ones in little
    // endian. They go to the most significant bits of the last byte.
    const leftoverBitCount = BigInt(leftoverBits);
    const leftoverMask = (1n << leftoverBitCount) - 1n;

    let leftoverValue = value;

    if (isLittleEndian) {
      leftoverValue = $.#writeIntegerBytes(
        bytesArray,
        value,
        completeBytes,
        true,
      );
    } else {
      $.#writeIntegerBytes(
        bytesArray,
        value >> leftoverBitCount,
        completeBytes,
        false,
      );
    }

    if (leftoverBits > 0) {
      bytesArray[completeBytes] = Number(
        (leftoverValue & leftoverMask) << (8n - leftoverBitCount),
      );
    }

    return {
      type: "bitstring",
      text: null,
      bytes: bytesArray,
      bitOffset: 0,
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

  // Whether the term is an integer that is a Unicode scalar value, which a utf segment takes.
  static #isBuildCodePoint(term) {
    return (
      Type.isInteger(term) && $.isUnicodeScalarValue(Type.integerToBigInt(term))
    );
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

    return Type.integerToBigInt(segment.size) >= limit;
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

  // Rounds to the nearest 16-bit float, ties to even, the way the BEAM writes one: a value past
  // the largest finite one becomes infinity and a value below the smallest normal one a subnormal.
  static #setFloat16(dataView, value, isLittleEndian) {
    let bits;

    if (Number.isNaN(value)) {
      bits = 0x7e00;
    } else {
      const sign = value < 0 || Object.is(value, -0) ? 0x8000 : 0;
      const absValue = Math.abs(value);

      if (absValue < 2 ** -14) {
        // Subnormal (or zero): a count of 2^-24 steps, where 0x400 is the smallest normal number
        bits = sign | $.#roundHalfToEven(absValue * 2 ** 24);
      } else {
        let exp = Math.floor(Math.log2(absValue));

        // Math.log2() can be off by one next to a power of two
        if (2 ** exp > absValue) {
          exp--;
        } else if (2 ** (exp + 1) <= absValue) {
          exp++;
        }

        // Both steps are exact: scaling by a power of two and taking 1 off a value in [1, 2)
        let fraction = $.#roundHalfToEven((absValue / 2 ** exp - 1) * 0x400);

        // Rounding up the largest fraction carries into the exponent
        if (fraction === 0x400) {
          fraction = 0;
          exp++;
        }

        const biasedExp = exp + 15;

        bits =
          biasedExp >= 0x1f
            ? sign | 0x7c00
            : sign | (biasedExp << 10) | fraction;
      }
    }

    dataView.setUint16(0, bits, isLittleEndian);
  }

  // Every construction error build() raises goes through here, so buildInGuard() can skip
  // building it.
  static #raiseBuildError(index, segmentType, errorTag, value, reason) {
    if ($.#isBuildingInGuard) throw GUARD_BUILD_FAILURE;

    Interpreter.raiseBitstringConstructionError(
      index,
      segmentType,
      errorTag,
      value,
      reason,
    );
  }

  // Reads bitCount bits (at most 32) from the bit offset as an unsigned big-endian number. The
  // bits can span 5 bytes, past what JS bitwise operators hold, so it multiplies and divides
  // instead, exact below 2^53.
  static #readUnsignedBits(bytes, offset, bitCount) {
    const endOffset = offset + bitCount;
    const startByteIndex = Math.floor(offset / 8);
    const endByteIndex = Math.ceil(endOffset / 8);

    let value = 0;

    for (let i = startByteIndex; i < endByteIndex; i++) {
      value = value * 256 + bytes[i];
    }

    value = Math.floor(value / 2 ** (endByteIndex * 8 - endOffset));

    return value % 2 ** bitCount;
  }

  // Reads byteCount * 8 bits (at most 32) from the bit offset as an unsigned number, in 8-bit
  // groups, the first group the most significant unless isLittle.
  static #readUnsignedBytes(bytes, offset, byteCount, isLittle) {
    if (!isLittle) {
      return $.#readUnsignedBits(bytes, offset, byteCount * 8);
    }

    let value = 0;

    for (let i = byteCount - 1; i >= 0; i--) {
      value = value * 256 + $.#readUnsignedBits(bytes, offset + i * 8, 8);
    }

    return value;
  }

  static #roundHalfToEven(value) {
    const floor = Math.floor(value);
    const rest = value - floor;

    if (rest > 0.5 || (rest === 0.5 && floor % 2 === 1)) {
      return floor + 1;
    }

    return floor;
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

    // Process complete bytes first
    let result = $.#bytesToBigInt(bytes, byteCount - 1, isLittleEndian);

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
        result = $.#bytesToBigInt(bytes, byteCount, isLittleEndian);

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

  // The type of a segment's value: a term type, or the node type of a string or pattern value.
  static #segmentValueType(segment) {
    return Type.typeOf(segment.value) ?? segment.value.type;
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

  // Writes the lowest byteCount bytes of the BigInt to the start of the zeroed bytes, and returns what
  // is left of the value above them. Once only the sign is left, it fills the other bytes at once,
  // since a small value in a very wide segment would otherwise take a BigInt operation per byte.
  static #writeIntegerBytes(bytes, value, byteCount, isLittleEndian) {
    let written = 0;

    while (written < byteCount && value !== 0n && value !== -1n) {
      const index = isLittleEndian ? written : byteCount - 1 - written;
      bytes[index] = Number(value & 0xffn);
      value >>= 8n;
      written++;
    }

    if (value === -1n) {
      if (isLittleEndian) {
        bytes.fill(0xff, written, byteCount);
      } else {
        bytes.fill(0xff, 0, byteCount - written);
      }
    }

    return value;
  }
}

const $ = Bitstring;
