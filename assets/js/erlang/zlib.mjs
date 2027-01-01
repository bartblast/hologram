"use strict";

// The functions below, except _compress/5, _crc32/2, _decompress/4 and the public ones, are
// a translation of parts of zlib to JavaScript, so they are an altered version of it, not the
// original software. _crc32_combine/3 follows zlib 1.3.2, the others zlib 1.2.11. zlib's license
// notice:
//
// Copyright (C) 1995-2026 Jean-loup Gailly and Mark Adler
//
// This software is provided 'as-is', without any express or implied
// warranty.  In no event will the authors be held liable for any damages
// arising from the use of this software.
//
// Permission is granted to anyone to use this software for any purpose,
// including commercial applications, and to alter it and redistribute it
// freely, subject to the following restrictions:
//
// 1. The origin of this software must not be misrepresented; you must not
//    claim that you wrote the original software. If you use this software
//    in a product, an acknowledgment in the product documentation would be
//    appreciated but is not required.
// 2. Altered source versions must be plainly marked as such, and must not be
//    misrepresented as being the original software.
// 3. This notice may not be removed or altered from any source distribution.
//
// Jean-loup Gailly        Mark Adler
// jloup@gzip.org          madler@alumni.caltech.edu

import Bitstring from "../bitstring.mjs";
import Erlang from "./erlang.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Zlib = {
  // Returns the Adler-32 checksum of the bytes, as an unsigned 32-bit number. start is the checksum
  // of the bytes that come before them, or 1 when there are none.
  // Start _adler32/2
  "_adler32/2": (bytes, start) => {
    const BASE = 65521;

    // How many bytes can be summed before b no longer fits in a signed 32-bit integer.
    const MAX_CHUNK = 3800;

    let a = (start & 0xffff) % BASE;
    let b = (start >>> 16) % BASE;

    for (let offset = 0; offset < bytes.length; offset += MAX_CHUNK) {
      const end = Math.min(offset + MAX_CHUNK, bytes.length);

      for (let i = offset; i < end; i++) {
        a += bytes[i];
        b += a;
      }

      a %= BASE;
      b %= BASE;
    }

    return ((b << 16) | a) >>> 0;
  },
  // End _adler32/2
  // Deps: []

  // Returns the Adler-32 checksum of two joined pieces of data, as an unsigned 32-bit number, from
  // the checksum of each and the byte size of the second. Like zlib's adler32_combine_, it doesn't
  // fully reduce the result when a half of a checksum is 65521 or more, which no data gives.
  // Start _adler32_combine/3
  "_adler32_combine/3": (first, second, secondSize) => {
    const BASE = 65521;

    const rem = secondSize % BASE;
    const firstA = first & 0xffff;

    // The product below can be too large for the 32-bit operators.
    let a = firstA + (second & 0xffff) + BASE - 1;
    let b =
      ((rem * firstA) % BASE) + (first >>> 16) + (second >>> 16) + BASE - rem;

    if (a >= BASE) a -= BASE;
    if (a >= BASE) a -= BASE;
    if (b >= 2 * BASE) b -= 2 * BASE;
    if (b >= BASE) b -= BASE;

    // Both can still have a 17th bit. The one of a overlaps b, and the one of b is cut off.
    return ((b << 16) | a) >>> 0;
  },
  // End _adler32_combine/3
  // Deps: []

  // Compresses data at level 6 for the public function with the given name, and returns a binary with
  // the header, the blocks and the trailer. iovec is what :erlang.iolist_to_iovec/1 returns for data.
  // The public function calls it, so an error it raises has no frame of this one. header is an array
  // of bytes, and getTrailer(bytes) returns one, given the bytes of data. Only the low 8 bits of each
  // number in them are used. An output that can't be allocated, or its copy, is raised as
  // system_limit.
  // Start _compress/5
  "_compress/5": (functionName, data, iovec, header, getTrailer) => {
    // Wraps only what makes a buffer, since not every engine throws a RangeError for one it can't
    // allocate, see :binary.copy/2.
    const allocate = (build) => {
      try {
        return build();
      } catch {
        Interpreter.raiseBifError(
          "system_limit",
          "zlib",
          functionName,
          [data],
          null,
        );
      }
    };

    // There's no binary when the data is empty.
    const [binary = Type.bitstring("")] = Type.listToArray(iovec);
    const bytes = Bitstring.toBytes(binary);

    // The room _deflate_blocks/4 needs, and at most 18 bytes of a header and a trailer.
    const output = allocate(() => new Uint8Array(bytes.length * 1.001 + 32));

    output.set(header);

    const blocksEnd = Erlang_Zlib["_deflate_blocks/4"](
      bytes,
      6,
      output,
      header.length,
    );

    const trailer = getTrailer(bytes);
    output.set(trailer, blocksEnd);

    // A copy, so the room that's left isn't kept in memory.
    return Bitstring.fromBytes(
      allocate(() => output.slice(0, blocksEnd + trailer.length)),
    );
  },
  // End _compress/5
  // Deps: [:zlib._deflate_blocks/4]

  // Returns the CRC-32 checksum of the bytes, as an unsigned 32-bit number. start is the checksum of
  // the bytes that come before them, or 0 when there are none. This isn't zlib's code: it goes bit by
  // bit, since a lookup table would only make the bundle bigger.
  // Start _crc32/2
  "_crc32/2": (bytes, start) => {
    let crc = ~start;

    for (const byte of bytes) {
      crc ^= byte;

      for (let bit = 0; bit < 8; bit++) {
        crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0);
      }
    }

    return ~crc >>> 0;
  },
  // End _crc32/2
  // Deps: []

  // Returns the CRC-32 checksum of two joined pieces of data, as an unsigned 32-bit number, from the
  // checksum of each and the byte size of the second. Follows crc32_combine of zlib 1.3.2, without its
  // table of powers. A size of 0 isn't a special case, so the result is then the xor of the two
  // checksums. A BEAM linked against zlib 1.2.11 or older returns the first checksum instead.
  // Start _crc32_combine/3
  "_crc32_combine/3": (first, second, secondSize) => {
    // Multiplies two polynomials modulo the CRC polynomial. The highest bit is the coefficient of x^0.
    const multiply = (left, right) => {
      let product = 0;

      for (let mask = 0x80000000; mask !== 0; mask >>>= 1) {
        if (left & mask) product ^= right;

        right = (right >>> 1) ^ (right & 1 ? 0xedb88320 : 0);
      }

      return product;
    };

    // Appending a byte multiplies the first checksum by x^8, so by x^(8 * secondSize) in total.
    // power goes over x^8, x^16, x^32 and so on, one for each bit of the size.
    let power = 0x00800000;
    let shifted = first;

    for (let size = secondSize; size !== 0; size >>>= 1) {
      if (size & 1) shifted = multiply(power, shifted);

      power = multiply(power, power);
    }

    return (shifted ^ second) >>> 0;
  },
  // End _crc32_combine/3
  // Deps: []

  // Decompresses data for the public function with the given name, and returns the binary it holds.
  // iovec is what :erlang.iolist_to_iovec/1 returns for data. decode(bytes, output, grow) runs the
  // decoder of the format. It takes output and grow, and returns output and outputOffset, like
  // _inflate_blocks/5. A RangeError that it throws is raised as data_error, and an output whose
  // buffer can't be allocated as system_limit.
  // Start _decompress/4
  "_decompress/4": (functionName, data, iovec, decode) => {
    // As much as text usually grows, so most outputs don't have to be moved. There's no smaller
    // buffer to fall back to when this one can't be allocated.
    const INITIAL_RATIO = 4;

    // The BEAM's top frame is often of an internal function with a reference in its args, so all
    // errors have the public function's frame instead.
    const raise = (reason) =>
      Interpreter.raiseBifError(reason, "zlib", functionName, [data], null);

    let isTooLarge = false;

    // Not every engine throws a RangeError for a buffer it can't allocate, see :binary.copy/2. It's
    // raised in the catch below, since grow is called with the decoder's frame on the call stack.
    const allocate = (build) => {
      try {
        return build();
      } catch (error) {
        isTooLarge = true;
        throw error;
      }
    };

    // Always at least doubles, even when only the needed size could be allocated, since growing by
    // less would copy a large output too many times.
    const grow = (full, neededSize) => {
      const grown = allocate(
        () => new Uint8Array(Math.max(neededSize, full.length * 2)),
      );

      grown.set(full);

      return grown;
    };

    // There's no binary when the data is empty.
    const [binary = Type.bitstring("")] = Type.listToArray(iovec);
    const bytes = Bitstring.toBytes(binary);

    let content;

    try {
      const initial = allocate(
        () => new Uint8Array(bytes.length * INITIAL_RATIO),
      );

      const result = decode(bytes, initial, grow);

      // A copy, so the room that's left isn't kept in memory.
      content = allocate(() => result.output.slice(0, result.outputOffset));
    } catch (error) {
      if (isTooLarge) raise("system_limit");
      if (error instanceof RangeError) raise("data_error");

      throw error;
    }

    return Bitstring.fromBytes(content);
  },
  // End _decompress/4
  // Deps: []

  // Compresses the bytes into a zlib stream at a level from 1 to 9, and returns it as
  // a Uint8Array. Gives the same bytes as zlib's deflate with the default window, memory level and
  // strategy does when it gets all the input in one call.
  // Start _deflate/2
  "_deflate/2": (bytes, level) => {
    // The room _deflate_blocks/4 needs, the header and the checksum.
    const output = new Uint8Array(bytes.length * 1.001 + 32);
    const view = new DataView(output.buffer);

    // The header: deflate with a 32 KB window, then the class of the level and the check bits.
    view.setUint16(
      0,
      level === 1 ? 0x7801 : level < 6 ? 0x785e : level === 6 ? 0x789c : 0x78da,
    );

    const end = Erlang_Zlib["_deflate_blocks/4"](bytes, level, output, 2);
    view.setUint32(end, Erlang_Zlib["_adler32/2"](bytes, 1));

    return output.subarray(0, end + 4);
  },
  // End _deflate/2
  // Deps: [:zlib._adler32/2, :zlib._deflate_blocks/4]

  // Compresses the bytes at a level from 1 to 9 into the blocks of a deflate stream, without a header
  // or checksum. Writes them into the output from the offset on, and returns the offset after them.
  //
  // The output must have room for bytes.length * 1.001 + 14 more bytes, which isn't checked. That's
  // always enough: a block that can be stored takes at most 5 bytes more than its input, and all
  // blocks but the last hold 16,383 literals or matches. A block can't be stored when zlib dropped
  // a part of its input. Its input is then over 32,506 bytes in at most 16,383 literals or matches,
  // so it always gets smaller.
  // Start _deflate_blocks/4
  "_deflate_blocks/4": (bytes, level, output, offset) => {
    const MIN_MATCH = 3;
    const MAX_MATCH = 258;

    const HASH_SIZE = 32_768;
    const WINDOW_SIZE = 32_768;

    // zlib keeps this many bytes ahead of the current position, until the input ends.
    const MIN_LOOKAHEAD = MAX_MATCH + MIN_MATCH + 1;
    const MAX_DISTANCE = WINDOW_SIZE - MIN_LOOKAHEAD;

    // A match of 3 bytes from farther back usually takes more bits than 3 literals, so levels 4 to 9
    // skip it.
    const MAX_SHORT_MATCH_DISTANCE = 4096;

    // How many literals and matches a block can hold.
    const MAX_BLOCK_ITEMS = 16_383;

    // Indexed by the level - 1:
    // - the length of the previous match from which the search is 4 times shorter
    // - the length of the previous match from which there is no search. At levels 1 to 3, the longest
    //   match with all its positions added to the hash chains
    // - the match length that ends the search
    // - how many earlier positions are tried
    const [goodLength, maxLazyLength, niceLength, maxChainLength] = [
      [4, 4, 8, 4],
      [4, 5, 16, 8],
      [4, 6, 32, 32],
      [4, 4, 16, 16],
      [8, 16, 32, 32],
      [8, 16, 128, 128],
      [8, 32, 128, 256],
      [32, 128, 258, 1024],
      [32, 258, 258, 4096],
    ][level - 1];

    const inputSize = bytes.length;

    // The last position of each hash, and the position before each one with the same hash. zlib never
    // matches the first byte of its window, so 0 stands for no position.
    const heads = new Int32Array(HASH_SIZE);
    const previous = new Int32Array(WINDOW_SIZE);

    // A block's literals and matches. A literal has distance 0, and its byte in place of the length.
    // For a match it's the length - 3.
    const distances = new Uint16Array(MAX_BLOCK_ITEMS);
    const lengths = new Uint8Array(MAX_BLOCK_ITEMS);
    let itemCount = 0;

    const writer = Erlang_Zlib["_deflate_writer/2"](output, offset);

    let position = 0;
    let blockStart = 0;
    let matchStart = 0;

    // zlib copies the input into a buffer of two windows, and drops the first one when it gets near
    // the end. This is where the buffer starts. Nothing is copied here, but what zlib dropped can't
    // be matched or stored.
    let bufferStart = 0;

    const moveBuffer = () => {
      const offset = position - bufferStart;
      const threshold = 2 * WINDOW_SIZE - MIN_LOOKAHEAD;

      if (
        offset > threshold ||
        (offset === threshold && inputSize - position < MIN_LOOKAHEAD)
      ) {
        bufferStart += WINDOW_SIZE;
      }
    };

    // Returns the last position with the same hash, or 0 when there is none.
    const addPosition = (newPosition) => {
      const hash =
        ((bytes[newPosition] << 10) ^
          (bytes[newPosition + 1] << 5) ^
          bytes[newPosition + 2]) &
        (HASH_SIZE - 1);

      const head = heads[hash];
      previous[newPosition & (WINDOW_SIZE - 1)] = head;
      heads[hash] = newPosition;

      return head;
    };

    const addCurrentPosition = () =>
      inputSize - position >= MIN_MATCH ? addPosition(position) : 0;

    const canMatch = (candidate) =>
      candidate > bufferStart && position - candidate <= MAX_DISTANCE;

    // Looks for a match longer than the given length, from the given position back. Sets matchStart
    // and returns the new length when there is one, otherwise returns the given length.
    const findLongerMatch = (candidate, minLength) => {
      const maxLength = Math.min(MAX_MATCH, inputSize - position);
      if (minLength >= maxLength) return minLength;

      const enoughLength = Math.min(niceLength, maxLength);
      const limit = Math.max(position - MAX_DISTANCE, bufferStart);

      let chainLength =
        minLength >= goodLength ? maxChainLength >> 2 : maxChainLength;

      let bestLength = minLength;
      let lastByte = bytes[position + bestLength];

      do {
        // The byte that would make the match longer is the most likely one to differ.
        if (bytes[candidate + bestLength] === lastByte) {
          let length = 0;

          while (
            length < maxLength &&
            bytes[candidate + length] === bytes[position + length]
          ) {
            length++;
          }

          if (length > bestLength) {
            matchStart = candidate;
            bestLength = length;
            if (length >= enoughLength) break;
            lastByte = bytes[position + bestLength];
          }
        }

        candidate = previous[candidate & (WINDOW_SIZE - 1)];
      } while (candidate > limit && --chainLength !== 0);

      return bestLength;
    };

    const addLiteral = (byte) => {
      distances[itemCount] = 0;
      lengths[itemCount++] = byte;
    };

    const addMatch = (distance, length) => {
      distances[itemCount] = distance;
      lengths[itemCount++] = length - MIN_MATCH;
    };

    const writeBlock = (isLast) => {
      writer.writeBlock(
        distances.subarray(0, itemCount),
        lengths.subarray(0, itemCount),
        blockStart >= bufferStart ? bytes.subarray(blockStart, position) : null,
        isLast,
      );

      blockStart = position;
      itemCount = 0;
    };

    const writeFullBlock = () => {
      if (itemCount === MAX_BLOCK_ITEMS) writeBlock(false);
    };

    // Takes each match it finds.
    const deflateFast = () => {
      while (true) {
        moveBuffer();
        if (position === inputSize) break;

        const candidate = addCurrentPosition();

        const matchLength = canMatch(candidate)
          ? findLongerMatch(candidate, MIN_MATCH - 1)
          : 0;

        if (matchLength >= MIN_MATCH) {
          addMatch(position - matchStart, matchLength);

          const end = position + matchLength;

          if (matchLength <= maxLazyLength && inputSize - end >= MIN_MATCH) {
            while (++position < end) addPosition(position);
          }

          position = end;
        } else {
          addLiteral(bytes[position++]);
        }

        writeFullBlock();
      }
    };

    // Takes a match only when the next position has no longer one.
    const deflateSlow = () => {
      let matchLength = MIN_MATCH - 1;

      // Whether the byte before the current position isn't in a block yet.
      let hasPendingByte = false;

      while (true) {
        moveBuffer();
        if (position === inputSize) break;

        const candidate = addCurrentPosition();
        const previousLength = matchLength;
        const previousStart = matchStart;

        matchLength = MIN_MATCH - 1;

        if (previousLength < maxLazyLength && canMatch(candidate)) {
          matchLength = findLongerMatch(candidate, previousLength);

          if (
            matchLength === MIN_MATCH &&
            position - matchStart > MAX_SHORT_MATCH_DISTANCE
          ) {
            matchLength = MIN_MATCH - 1;
          }
        }

        if (previousLength >= MIN_MATCH && matchLength <= previousLength) {
          addMatch(position - 1 - previousStart, previousLength);

          const end = position - 1 + previousLength;
          while (++position < end) addCurrentPosition();

          hasPendingByte = false;
          matchLength = MIN_MATCH - 1;

          writeFullBlock();
        } else {
          if (hasPendingByte) {
            addLiteral(bytes[position - 1]);
            writeFullBlock();
          }

          hasPendingByte = true;
          position++;
        }
      }

      if (hasPendingByte) addLiteral(bytes[position - 1]);
    };

    if (level < 4) {
      deflateFast();
    } else {
      deflateSlow();
    }

    writeBlock(true);

    return writer.getOffset();
  },
  // End _deflate_blocks/4
  // Deps: [:zlib._deflate_writer/2]

  // Creates the part of _deflate_blocks/4 that encodes blocks and writes them into the output, from
  // the offset on. Returns an object with these functions:
  // - writeBlock(distances, lengths, input, isLast): writes a block in the shortest of the three
  //   encodings. The input is the bytes of the block, or null when it can't be stored
  // - getOffset(): returns the offset after the whole bytes written so far
  // Start _deflate_writer/2
  "_deflate_writer/2": (output, offset) => {
    const END_OF_BLOCK = 256;

    const LITERAL_SYMBOL_COUNT = 286;
    const DISTANCE_SYMBOL_COUNT = 30;

    const MAX_CODE_LENGTH = 15;
    const MAX_CODE_LENGTH_CODE_LENGTH = 7;

    const CODE_LENGTH_ORDER = [
      16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
    ];

    // The bits not written to the output yet, the first one lowest. Fewer than 8 between writes.
    let bitBuffer = 0;
    let bitCount = 0;

    // Writes up to 16 bits, the lowest one first.
    const writeBits = (value, count) => {
      bitBuffer |= value << bitCount;
      bitCount += count;

      while (bitCount >= 8) {
        output[offset++] = bitBuffer;
        bitBuffer >>>= 8;
        bitCount -= 8;
      }
    };

    const alignToByte = () => {
      if (bitCount > 0) writeBits(0, 8 - bitCount);
    };

    // Gives each symbol its code. Codes are written with their first bit lowest, so they are
    // reversed here.
    const buildCode = (codeLengths) => {
      const counts = new Uint16Array(MAX_CODE_LENGTH + 1);
      for (const codeLength of codeLengths) counts[codeLength]++;
      counts[0] = 0;

      const nextCodes = new Uint16Array(MAX_CODE_LENGTH + 1);

      for (let length = 1; length <= MAX_CODE_LENGTH; length++) {
        nextCodes[length] = (nextCodes[length - 1] + counts[length - 1]) << 1;
      }

      const codes = new Uint16Array(codeLengths.length);

      for (let symbol = 0; symbol < codeLengths.length; symbol++) {
        const codeLength = codeLengths[symbol];
        if (codeLength === 0) continue;

        const code = nextCodes[codeLength]++;

        for (let bit = 0; bit < codeLength; bit++) {
          codes[symbol] |= ((code >> bit) & 1) << (codeLength - 1 - bit);
        }
      }

      return {codes, codeLengths};
    };

    const buildOptimalCode = (frequencies, maxCodeLength) =>
      buildCode(
        Erlang_Zlib["_huffman_code_lengths/2"](frequencies, maxCodeLength),
      );

    const writeSymbol = ({codes, codeLengths}, symbol) =>
      writeBits(codes[symbol], codeLengths[symbol]);

    // How many bits the symbols take, with the extra bits that follow them.
    const countBits = (frequencies, {codeLengths}, extraBits) =>
      frequencies.reduce(
        (sum, frequency, symbol) =>
          sum + frequency * (codeLengths[symbol] + extraBits[symbol]),
        0,
      );

    // Indexed by the match length - 3.
    const lengthSymbols = new Uint16Array(256);

    // Indexed by the distance - 1 when it's below 256, and by 256 + its 8 highest bits otherwise.
    const distanceSymbols = new Uint8Array(512);

    // Indexed by the symbol. The bases are the lowest length - 3 and distance - 1.
    const literalExtraBits = new Uint8Array(LITERAL_SYMBOL_COUNT);
    const lengthBases = new Uint8Array(LITERAL_SYMBOL_COUNT);
    const distanceExtraBits = new Uint8Array(DISTANCE_SYMBOL_COUNT);
    const distanceBases = new Uint16Array(DISTANCE_SYMBOL_COUNT);

    for (let i = 0, base = 0; i < 28; i++) {
      const symbol = 257 + i;
      const extraBits = i < 8 ? 0 : (i >> 2) - 1;

      literalExtraBits[symbol] = extraBits;
      lengthBases[symbol] = base;
      lengthSymbols.fill(symbol, base, base + (1 << extraBits));
      base += 1 << extraBits;
    }

    // The longest match has its own symbol.
    lengthBases[285] = 255;
    lengthSymbols[255] = 285;

    for (let symbol = 0, base = 0; symbol < DISTANCE_SYMBOL_COUNT; symbol++) {
      const extraBits = symbol < 4 ? 0 : (symbol >> 1) - 1;
      const end = base + (1 << extraBits);

      distanceExtraBits[symbol] = extraBits;
      distanceBases[symbol] = base;

      if (base < 256) {
        distanceSymbols.fill(symbol, base, end);
      } else {
        distanceSymbols.fill(symbol, 256 + (base >> 7), 256 + (end >> 7));
      }

      base = end;
    }

    const getDistanceSymbol = (distance) =>
      distance <= 256
        ? distanceSymbols[distance - 1]
        : distanceSymbols[256 + ((distance - 1) >> 7)];

    const fixedLiteralLengths = new Uint8Array(288);
    fixedLiteralLengths.fill(8, 0, 144);
    fixedLiteralLengths.fill(9, 144, 256);
    fixedLiteralLengths.fill(7, 256, 280);
    fixedLiteralLengths.fill(8, 280, 288);

    const fixedLiteralCode = buildCode(fixedLiteralLengths);

    const fixedDistanceCode = buildCode(
      new Uint8Array(DISTANCE_SYMBOL_COUNT).fill(5),
    );

    // The code lengths of a code up to its last used symbol.
    const trimCodeLengths = ({codeLengths}) => {
      let count = codeLengths.length;
      while (codeLengths[count - 1] === 0) count--;

      return codeLengths.subarray(0, count);
    };

    // Appends the symbols that describe the code lengths to the list, each as [symbol, extra value].
    const addCodeLengthSymbols = (symbols, codeLengths) => {
      let previousLength = -1;
      let index = 0;

      while (index < codeLengths.length) {
        const codeLength = codeLengths[index];

        // A repeat needs the code length written before it, unless the code length is 0.
        const isWritten = codeLength === previousLength;
        const maxCount = codeLength === 0 ? 138 : isWritten ? 6 : 7;
        const minCount = codeLength === 0 || isWritten ? 3 : 4;

        let count = 1;

        while (count < maxCount && codeLengths[index + count] === codeLength) {
          count++;
        }

        if (count < minCount) {
          for (let i = 0; i < count; i++) symbols.push([codeLength, 0]);
        } else if (codeLength !== 0) {
          if (!isWritten) symbols.push([codeLength, 0]);
          symbols.push([16, count - minCount]);
        } else if (count <= 10) {
          symbols.push([17, count - 3]);
        } else {
          symbols.push([18, count - 11]);
        }

        previousLength = codeLength;
        index += count;
      }
    };

    const writeItems = (distances, lengths, literalCode, distanceCode) => {
      for (let i = 0; i < distances.length; i++) {
        const distance = distances[i];

        if (distance === 0) {
          writeSymbol(literalCode, lengths[i]);
          continue;
        }

        const lengthSymbol = lengthSymbols[lengths[i]];
        writeSymbol(literalCode, lengthSymbol);
        writeBits(
          lengths[i] - lengthBases[lengthSymbol],
          literalExtraBits[lengthSymbol],
        );

        const distanceSymbol = getDistanceSymbol(distance);
        writeSymbol(distanceCode, distanceSymbol);
        writeBits(
          distance - 1 - distanceBases[distanceSymbol],
          distanceExtraBits[distanceSymbol],
        );
      }

      writeSymbol(literalCode, END_OF_BLOCK);
    };

    const writeBlock = (distances, lengths, input, isLast) => {
      const literalFrequencies = new Array(LITERAL_SYMBOL_COUNT).fill(0);
      const distanceFrequencies = new Array(DISTANCE_SYMBOL_COUNT).fill(0);

      literalFrequencies[END_OF_BLOCK] = 1;

      for (let i = 0; i < distances.length; i++) {
        if (distances[i] === 0) {
          literalFrequencies[lengths[i]]++;
        } else {
          literalFrequencies[lengthSymbols[lengths[i]]]++;
          distanceFrequencies[getDistanceSymbol(distances[i])]++;
        }
      }

      const literalCode = buildOptimalCode(literalFrequencies, MAX_CODE_LENGTH);

      const distanceCode = buildOptimalCode(
        distanceFrequencies,
        MAX_CODE_LENGTH,
      );

      const literalLengths = trimCodeLengths(literalCode);
      const distanceLengths = trimCodeLengths(distanceCode);

      const codeLengthSymbols = [];
      addCodeLengthSymbols(codeLengthSymbols, literalLengths);
      addCodeLengthSymbols(codeLengthSymbols, distanceLengths);

      const codeLengthExtraBits = new Uint8Array(19);
      codeLengthExtraBits.set([2, 3, 7], 16);

      const codeLengthFrequencies = new Array(19).fill(0);
      for (const [symbol] of codeLengthSymbols) codeLengthFrequencies[symbol]++;

      const codeLengthCode = buildOptimalCode(
        codeLengthFrequencies,
        MAX_CODE_LENGTH_CODE_LENGTH,
      );

      let codeLengthCount = CODE_LENGTH_ORDER.length;

      while (
        codeLengthCount > 4 &&
        codeLengthCode.codeLengths[CODE_LENGTH_ORDER[codeLengthCount - 1]] === 0
      ) {
        codeLengthCount--;
      }

      // The size of a block in bytes, with its 3 bits of type.
      const countBytes = (bits) => (bits + 3 + 7) >> 3;

      const fixedSize = countBytes(
        countBits(literalFrequencies, fixedLiteralCode, literalExtraBits) +
          countBits(distanceFrequencies, fixedDistanceCode, distanceExtraBits),
      );

      const dynamicSize = countBytes(
        countBits(literalFrequencies, literalCode, literalExtraBits) +
          countBits(distanceFrequencies, distanceCode, distanceExtraBits) +
          countBits(
            codeLengthFrequencies,
            codeLengthCode,
            codeLengthExtraBits,
          ) +
          3 * codeLengthCount +
          14,
      );

      writeBits(isLast ? 1 : 0, 1);

      if (
        input !== null &&
        input.length + 4 <= Math.min(fixedSize, dynamicSize)
      ) {
        writeBits(0, 2);
        alignToByte();
        writeBits(input.length, 16);
        writeBits(input.length ^ 0xffff, 16);

        output.set(input, offset);
        offset += input.length;
      } else if (fixedSize <= dynamicSize) {
        writeBits(1, 2);
        writeItems(distances, lengths, fixedLiteralCode, fixedDistanceCode);
      } else {
        writeBits(2, 2);
        writeBits(literalLengths.length - 257, 5);
        writeBits(distanceLengths.length - 1, 5);
        writeBits(codeLengthCount - 4, 4);

        for (const symbol of CODE_LENGTH_ORDER.slice(0, codeLengthCount)) {
          writeBits(codeLengthCode.codeLengths[symbol], 3);
        }

        for (const [symbol, extraValue] of codeLengthSymbols) {
          writeSymbol(codeLengthCode, symbol);
          writeBits(extraValue, codeLengthExtraBits[symbol]);
        }

        writeItems(distances, lengths, literalCode, distanceCode);
      }

      if (isLast) alignToByte();
    };

    return {writeBlock, getOffset: () => offset};
  },
  // End _deflate_writer/2
  // Deps: [:zlib._huffman_code_lengths/2]

  // Returns the code length of each symbol in the Huffman code for the given symbol frequencies, with
  // no code longer than the given maximum. Symbols with frequency 0 get no code, but there are always
  // at least two codes. More than one code can be optimal, and this gives the one zlib picks.
  // Start _huffman_code_lengths/2
  "_huffman_code_lengths/2": (frequencies, maxLength) => {
    const symbolCount = frequencies.length;

    // The nodes of the tree: the symbols, then the nodes that join two others.
    const nodeFrequencies = new Uint32Array(symbolCount * 2);
    const depths = new Uint8Array(symbolCount * 2);
    const parents = new Uint16Array(symbolCount * 2);
    const codeLengths = new Uint8Array(symbolCount * 2);

    nodeFrequencies.set(frequencies);

    // A heap with the least frequent node at index 1. Index 0 isn't used.
    const heap = new Uint16Array(symbolCount + 1);
    let heapSize = 0;

    const isSmaller = (node1, node2) =>
      nodeFrequencies[node1] < nodeFrequencies[node2] ||
      (nodeFrequencies[node1] === nodeFrequencies[node2] &&
        depths[node1] <= depths[node2]);

    const moveDown = (index) => {
      const node = heap[index];
      let child = index * 2;

      while (child <= heapSize) {
        if (child < heapSize && isSmaller(heap[child + 1], heap[child])) {
          child++;
        }

        if (isSmaller(node, heap[child])) break;

        heap[index] = heap[child];
        index = child;
        child *= 2;
      }

      heap[index] = node;
    };

    let lastSymbol = -1;

    for (let symbol = 0; symbol < symbolCount; symbol++) {
      if (frequencies[symbol] !== 0) {
        heap[++heapSize] = symbol;
        lastSymbol = symbol;
      }
    }

    while (heapSize < 2) {
      const symbol = lastSymbol < 2 ? ++lastSymbol : 0;
      heap[++heapSize] = symbol;
      nodeFrequencies[symbol] = 1;
    }

    for (let index = heapSize >> 1; index >= 1; index--) moveDown(index);

    // The nodes in the order they are joined, so from the least frequent one to the root.
    const sortedNodes = [];
    let newNode = symbolCount;

    while (heapSize >= 2) {
      const node1 = heap[1];
      heap[1] = heap[heapSize--];
      moveDown(1);

      const node2 = heap[1];

      sortedNodes.push(node1, node2);
      nodeFrequencies[newNode] =
        nodeFrequencies[node1] + nodeFrequencies[node2];
      depths[newNode] = Math.max(depths[node1], depths[node2]) + 1;
      parents[node1] = newNode;
      parents[node2] = newNode;

      heap[1] = newNode++;
      moveDown(1);
    }

    // How many symbols have each code length.
    const counts = new Uint16Array(maxLength + 1);

    // How many nodes would be deeper than the maximum.
    let overflow = 0;

    // Parents come before their children here. The root, which isn't in the list, has length 0.
    for (let i = sortedNodes.length - 1; i >= 0; i--) {
      const node = sortedNodes[i];
      let codeLength = codeLengths[parents[node]] + 1;

      if (codeLength > maxLength) {
        codeLength = maxLength;
        overflow++;
      }

      codeLengths[node] = codeLength;
      if (node < symbolCount) counts[codeLength]++;
    }

    if (overflow > 0) {
      // Makes room by moving a symbol one level down, with one of the too deep ones next to it.
      for (; overflow > 0; overflow -= 2) {
        let codeLength = maxLength - 1;
        while (counts[codeLength] === 0) codeLength--;

        counts[codeLength]--;
        counts[codeLength + 1] += 2;
        counts[maxLength]--;
      }

      // Gives out the code lengths again, the longest ones to the least frequent symbols.
      const sortedSymbols = sortedNodes.filter((node) => node < symbolCount);
      let index = 0;

      for (let codeLength = maxLength; codeLength > 0; codeLength--) {
        for (let i = 0; i < counts[codeLength]; i++) {
          codeLengths[sortedSymbols[index++]] = codeLength;
        }
      }
    }

    return codeLengths.slice(0, symbolCount);
  },
  // End _huffman_code_lengths/2
  // Deps: []

  // Decompresses a zlib stream that holds exactly the given number of bytes. Returns them as a
  // Uint8Array in output, and the length of the stream with its header and checksum in bytesRead.
  // Throws a RangeError when the stream is malformed or truncated, or holds more or fewer bytes.
  // Bytes after the stream are ignored, and bytesRead doesn't count them.
  // Start _inflate/2
  "_inflate/2": (bytes, size) => {
    // The best a stream can do is 258 bytes in 2 bits.
    const MAX_RATIO = 1032;

    // As in OTP, a declared size up to this is allocated up front. A larger one is only trusted
    // as far as the stream really gets, so the output grows as the bytes come.
    const MAX_UPFRONT_SIZE = 32 * 1024 * 1024;

    const fail = Erlang_Zlib["_inflate_fail/1"];

    // Checked before the output is allocated, so a corrupted size or header can't ask for
    // gigabytes.
    if (size > bytes.length * MAX_RATIO || bytes.length < 2) {
      fail("truncated input");
    }

    const [method, flags] = bytes;

    if (((method << 8) | flags) % 31 !== 0) fail("invalid header");
    if ((method & 15) !== 8) fail("unknown compression method");
    if (method >> 4 > 7) fail("invalid window size");
    if (flags & 32) fail("preset dictionary");

    const {output, outputOffset, offset} = Erlang_Zlib["_inflate_blocks/5"](
      bytes,
      2,
      new Uint8Array(Math.min(size, MAX_UPFRONT_SIZE)),
      0,
      (full, neededSize) => {
        if (neededSize > size) fail("too much output");

        const grown = new Uint8Array(
          Math.min(size, Math.max(neededSize, full.length * 2)),
        );

        grown.set(full);

        return grown;
      },
    );

    if (outputOffset !== size) fail("too little output");
    if (bytes.length - offset < 4) fail("truncated input");

    const checksum = new DataView(
      bytes.buffer,
      bytes.byteOffset + offset,
    ).getUint32(0);

    if (checksum !== Erlang_Zlib["_adler32/2"](output, 1)) {
      fail("wrong checksum");
    }

    return {output, bytesRead: offset + 4};
  },
  // End _inflate/2
  // Deps: [:zlib._adler32/2, :zlib._inflate_blocks/5, :zlib._inflate_fail/1]

  // Decompresses the raw deflate stream that starts at the given offset of the bytes, which can't
  // be past their end, and writes what it holds into output, a Uint8Array, from outputOffset on. A
  // match can't reach the bytes that were in output before. When the next bytes don't fit,
  // grow(output, neededSize) is called, and it returns a copy that has room for at least neededSize
  // bytes, or throws. Returns the last output, which can have room left, with the offset after the
  // last byte written to it in outputOffset and the offset of the first byte after the stream in
  // offset. Throws a RangeError when the stream is malformed or truncated.
  // Start _inflate_blocks/5
  "_inflate_blocks/5": (bytes, offset, output, outputOffset, grow) => {
    const MAX_CODE_LENGTH = 15;
    const END_OF_BLOCK = 256;

    const CODE_LENGTH_ORDER = [
      16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
    ];

    const fail = Erlang_Zlib["_inflate_fail/1"];

    // The bits already taken from the input but not used yet, the next one lowest.
    let bitBuffer = 0;
    let bitCount = 0;

    const start = outputOffset;

    const reserve = (count) => {
      if (outputOffset + count > output.length) {
        output = grow(output, outputOffset + count);
      }
    };

    const readBits = (count) => {
      while (bitCount < count) {
        if (offset === bytes.length) fail("truncated input");
        bitBuffer |= bytes[offset++] << bitCount;
        bitCount += 8;
      }

      const value = bitBuffer & ((1 << count) - 1);
      bitBuffer >>>= count;
      bitCount -= count;

      return value;
    };

    // Drops the rest of the current byte, and gives back the whole bytes read ahead.
    const alignToByte = () => {
      offset -= bitCount >> 3;
      bitBuffer = 0;
      bitCount = 0;
    };

    // Builds the decoding table of a Huffman code from the code lengths of its symbols. The table
    // is indexed by as many input bits as the longest code has. An entry is the symbol << 4 plus
    // its code length, or 0 when no code starts with these bits.
    const buildTable = (codeLengths, canBeIncomplete = false) => {
      const counts = new Uint16Array(MAX_CODE_LENGTH + 1);
      for (const codeLength of codeLengths) counts[codeLength]++;

      let maxLength = MAX_CODE_LENGTH;
      while (maxLength > 0 && counts[maxLength] === 0) maxLength--;

      let unusedCodes = 1;

      for (let length = 1; length <= maxLength; length++) {
        unusedCodes = unusedCodes * 2 - counts[length];
        if (unusedCodes < 0) fail("over-subscribed code");
      }

      // zlib takes only two incomplete codes: one with no symbols and one with a single 1-bit code.
      if (unusedCodes > 0 && !(canBeIncomplete && maxLength <= 1)) {
        fail("incomplete code");
      }

      const table = new Uint16Array(1 << maxLength);

      // Codes are stored with their first bit lowest, so they are counted up from the highest bit.
      let code = 0;

      for (let length = 1; length <= maxLength; length++) {
        if (counts[length] === 0) continue;

        for (let symbol = 0; symbol < codeLengths.length; symbol++) {
          if (codeLengths[symbol] !== length) continue;

          for (let index = code; index < table.length; index += 1 << length) {
            table[index] = (symbol << 4) | length;
          }

          let bit = 1 << (length - 1);

          while (code & bit) {
            code ^= bit;
            bit >>= 1;
          }

          code |= bit;
        }
      }

      return table;
    };

    const readSymbol = (table) => {
      while (bitCount < MAX_CODE_LENGTH && offset < bytes.length) {
        bitBuffer |= bytes[offset++] << bitCount;
        bitCount += 8;
      }

      const entry = table[bitBuffer & (table.length - 1)];
      const codeLength = entry & 15;

      if (codeLength === 0) fail("invalid code");
      if (codeLength > bitCount) fail("truncated input");

      bitBuffer >>>= codeLength;
      bitCount -= codeLength;

      return entry >> 4;
    };

    // Reads the rest of a match length or distance, and returns it counted from the lowest one. The
    // symbols come in groups of 1 << groupBits. Each symbol of the first two groups stands for one
    // value, and the symbols of each later group have one more extra bit than those of the group
    // before.
    const readMatchValue = (symbol, groupBits) => {
      const extraBits = (symbol >> groupBits) - 1;
      if (extraBits < 1) return symbol;

      return (
        ((symbol - (extraBits << groupBits)) << extraBits) + readBits(extraBits)
      );
    };

    const inflateStoredBlock = () => {
      alignToByte();

      const length = readBits(16);
      if (readBits(16) !== (length ^ 0xffff)) fail("invalid stored length");

      if (length > bytes.length - offset) fail("truncated input");

      reserve(length);
      output.set(bytes.subarray(offset, offset + length), outputOffset);
      offset += length;
      outputOffset += length;
    };

    const buildFixedTables = () => {
      const codeLengths = new Uint8Array(288)
        .fill(8)
        .fill(9, 144, 256)
        .fill(7, 256, 280);

      return [buildTable(codeLengths), buildTable(new Uint8Array(32).fill(5))];
    };

    const readDynamicTables = () => {
      const literalCount = readBits(5) + 257;
      const distanceCount = readBits(5) + 1;
      const codeLengthCount = readBits(4) + 4;

      if (literalCount > 286 || distanceCount > 30) fail("too many symbols");

      const codeLengthLengths = new Uint8Array(19);

      for (let i = 0; i < codeLengthCount; i++) {
        codeLengthLengths[CODE_LENGTH_ORDER[i]] = readBits(3);
      }

      const codeLengthTable = buildTable(codeLengthLengths);

      // The lengths of both codes are one sequence, so a repeat can go from one into the other.
      const codeLengths = new Uint8Array(literalCount + distanceCount);
      let index = 0;

      while (index < codeLengths.length) {
        const symbol = readSymbol(codeLengthTable);

        if (symbol < 16) {
          codeLengths[index++] = symbol;
          continue;
        }

        let repeated = 0;
        let count;

        if (symbol === 16) {
          if (index === 0) fail("no code length to repeat");
          repeated = codeLengths[index - 1];
          count = 3 + readBits(2);
        } else if (symbol === 17) {
          count = 3 + readBits(3);
        } else {
          count = 11 + readBits(7);
        }

        if (count > codeLengths.length - index) fail("too many code lengths");

        codeLengths.fill(repeated, index, index + count);
        index += count;
      }

      if (codeLengths[END_OF_BLOCK] === 0) fail("no end-of-block code");

      return [
        buildTable(codeLengths.subarray(0, literalCount), true),
        buildTable(codeLengths.subarray(literalCount), true),
      ];
    };

    const inflateCompressedBlock = ([literalTable, distanceTable]) => {
      while (true) {
        const symbol = readSymbol(literalTable);

        if (symbol < END_OF_BLOCK) {
          reserve(1);
          output[outputOffset++] = symbol;
          continue;
        }

        if (symbol === END_OF_BLOCK) return;

        // The fixed codes have symbols that stand for nothing.
        const lengthIndex = symbol - 257;
        if (lengthIndex > 28) fail("invalid length");

        // The last length symbol stands for the longest match alone.
        const length =
          lengthIndex === 28 ? 258 : 3 + readMatchValue(lengthIndex, 2);

        const distanceSymbol = readSymbol(distanceTable);
        if (distanceSymbol > 29) fail("invalid distance");

        const distance = 1 + readMatchValue(distanceSymbol, 1);

        if (distance > outputOffset - start) fail("distance too far back");
        reserve(length);

        // Byte by byte, because a match can overlap the bytes it produces.
        for (const end = outputOffset + length; outputOffset < end;) {
          output[outputOffset] = output[outputOffset - distance];
          outputOffset++;
        }
      }
    };

    let fixedTables = null;
    let isLastBlock;

    do {
      isLastBlock = readBits(1) === 1;

      const type = readBits(2);
      if (type === 3) fail("invalid block type");

      if (type === 0) {
        inflateStoredBlock();
      } else {
        inflateCompressedBlock(
          type === 1
            ? (fixedTables ??= buildFixedTables())
            : readDynamicTables(),
        );
      }
    } while (!isLastBlock);

    alignToByte();

    return {output, outputOffset, offset};
  },
  // End _inflate_blocks/5
  // Deps: [:zlib._inflate_fail/1]

  // Throws the RangeError of a stream that can't be decompressed. It's a RangeError because a
  // DataView read past the end throws one too, so callers can handle both the same way.
  // Start _inflate_fail/1
  "_inflate_fail/1": (reason) => {
    throw new RangeError(`invalid zlib stream: ${reason}`);
  },
  // End _inflate_fail/1
  // Deps: []

  // Start compress/1
  "compress/1": (data) => {
    // Deflate with a 32 KB window, at the default level
    const header = [0x78, 0x9c];

    const iovec = Erlang["iolist_to_iovec/1"](data);

    return Erlang_Zlib["_compress/5"](
      "compress",
      data,
      iovec,
      header,
      (bytes) => {
        const checksum = Erlang_Zlib["_adler32/2"](bytes, 1);

        return [checksum >>> 24, checksum >>> 16, checksum >>> 8, checksum];
      },
    );
  },
  // End compress/1
  // Deps: [:erlang.iolist_to_iovec/1, :zlib._adler32/2, :zlib._compress/5]

  // The data can hold many gzip streams, one right after the other, and nothing else.
  // Start gunzip/1
  "gunzip/1": (data) => {
    const HEADER_CHECKSUM = 0x02;
    const EXTRA_FIELD = 0x04;
    const FILE_NAME = 0x08;
    const COMMENT = 0x10;
    const RESERVED = 0xe0;

    const fail = Erlang_Zlib["_inflate_fail/1"];

    const decode = (bytes, output, grow) => {
      // Reading past the end throws a RangeError, so most reads need no check for truncated data.
      const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.length);

      let offset = 0;
      let outputOffset = 0;

      do {
        const headerStart = offset;
        const outputStart = outputOffset;

        if (view.getUint16(offset) !== 0x1f8b) fail("invalid header");

        if (view.getUint8(offset + 2) !== 8) {
          fail("unknown compression method");
        }

        const flags = view.getUint8(offset + 3);
        if (flags & RESERVED) fail("unknown header flags");

        // The time, the compression level and the operating system aren't used.
        offset += 10;

        if (flags & EXTRA_FIELD) offset += 2 + view.getUint16(offset, true);

        // Both end with a zero byte.
        for (const flag of [FILE_NAME, COMMENT]) {
          if (flags & flag) {
            while (view.getUint8(offset) !== 0) offset++;
            offset++;
          }
        }

        if (flags & HEADER_CHECKSUM) {
          const header = bytes.subarray(headerStart, offset);
          const checksum = Erlang_Zlib["_crc32/2"](header, 0) & 0xffff;

          if (view.getUint16(offset, true) !== checksum) {
            fail("wrong header checksum");
          }

          offset += 2;
        }

        // _inflate_blocks/5 can't start past the end.
        if (offset > bytes.length) fail("truncated input");

        ({output, outputOffset, offset} = Erlang_Zlib["_inflate_blocks/5"](
          bytes,
          offset,
          output,
          outputOffset,
          grow,
        ));

        const content = output.subarray(outputStart, outputOffset);

        if (
          view.getUint32(offset, true) !== Erlang_Zlib["_crc32/2"](content, 0)
        ) {
          fail("wrong checksum");
        }

        // The stream has only the low 32 bits of the size.
        if (view.getUint32(offset + 4, true) !== content.length >>> 0) {
          fail("wrong size");
        }

        offset += 8;
      } while (offset < bytes.length);

      return {output, outputOffset};
    };

    return Erlang_Zlib["_decompress/4"](
      "gunzip",
      data,
      Erlang["iolist_to_iovec/1"](data),
      decode,
    );
  },
  // End gunzip/1
  // Deps: [:erlang.iolist_to_iovec/1, :zlib._crc32/2, :zlib._decompress/4, :zlib._inflate_blocks/5, :zlib._inflate_fail/1]

  // Start gzip/1
  "gzip/1": (data) => {
    // The magic bytes, deflate, no flags, no time, no extra flags, and Unix as the operating system
    const header = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3];

    const iovec = Erlang["iolist_to_iovec/1"](data);

    return Erlang_Zlib["_compress/5"]("gzip", data, iovec, header, (bytes) =>
      [Erlang_Zlib["_crc32/2"](bytes, 0), bytes.length].flatMap((value) => [
        value,
        value >>> 8,
        value >>> 16,
        value >>> 24,
      ]),
    );
  },
  // End gzip/1
  // Deps: [:erlang.iolist_to_iovec/1, :zlib._compress/5, :zlib._crc32/2]

  // Checks the header and the checksum itself, since sharing that code with _inflate/2 as a function
  // of its own makes the pages that only call :erlang.binary_to_term/1 bigger.
  // Start uncompress/1
  "uncompress/1": (data) => {
    // Checked first, as on the BEAM, so shorter data can't ask for a preset dictionary.
    const MIN_SIZE = 8;

    const fail = Erlang_Zlib["_inflate_fail/1"];

    const raise = (reason) =>
      Interpreter.raiseBifError(reason, "zlib", "uncompress", [data], null);

    let iovec;

    try {
      iovec = Erlang["iolist_to_iovec/1"](data);
    } catch (error) {
      // The BEAM raises it from this function, with no details.
      if (HologramBoxedError.isError(error)) raise("badarg");

      throw error;
    }

    const decode = (bytes, initial, grow) => {
      if (bytes.length < MIN_SIZE) fail("truncated input");

      const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.length);
      const [method, flags] = bytes;

      if (view.getUint16(0) % 31 !== 0) fail("invalid header");
      if ((method & 15) !== 8) fail("unknown compression method");
      if (method >> 4 > 7) fail("invalid window size");

      if (flags & 32) {
        raise(["need_dictionary", Type.integer(view.getUint32(2))]);
      }

      const result = Erlang_Zlib["_inflate_blocks/5"](
        bytes,
        2,
        initial,
        0,
        grow,
      );

      const content = result.output.subarray(0, result.outputOffset);

      // Reading the checksum throws a RangeError when the stream is truncated.
      if (
        view.getUint32(result.offset) !== Erlang_Zlib["_adler32/2"](content, 1)
      ) {
        fail("wrong checksum");
      }

      return result;
    };

    return Erlang_Zlib["_decompress/4"]("uncompress", data, iovec, decode);
  },
  // End uncompress/1
  // Deps: [:erlang.iolist_to_iovec/1, :zlib._adler32/2, :zlib._decompress/4, :zlib._inflate_blocks/5, :zlib._inflate_fail/1]

  // Start unzip/1
  "unzip/1": (data) => {
    return Erlang_Zlib["_decompress/4"](
      "unzip",
      data,
      Erlang["iolist_to_iovec/1"](data),
      (bytes, output, grow) =>
        Erlang_Zlib["_inflate_blocks/5"](bytes, 0, output, 0, grow),
    );
  },
  // End unzip/1
  // Deps: [:erlang.iolist_to_iovec/1, :zlib._decompress/4, :zlib._inflate_blocks/5]

  // Start zip/1
  "zip/1": (data) => {
    return Erlang_Zlib["_compress/5"](
      "zip",
      data,
      Erlang["iolist_to_iovec/1"](data),
      [],
      () => [],
    );
  },
  // End zip/1
  // Deps: [:erlang.iolist_to_iovec/1, :zlib._compress/5]
};

export default Erlang_Zlib;
