"use strict";

// The functions below are a translation of parts of zlib 1.2.11 to JavaScript, so they are an
// altered version of it, not the original software. zlib's license notice:
//
// Copyright (C) 1995-2017 Jean-loup Gailly and Mark Adler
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

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Zlib = {
  // Returns the Adler-32 checksum of the bytes, as an unsigned 32-bit number.
  // Start _adler32/1
  "_adler32/1": (bytes) => {
    const BASE = 65521;

    // How many bytes can be summed before b no longer fits in a signed 32-bit integer.
    const MAX_CHUNK = 3800;

    let a = 1;
    let b = 0;

    for (let start = 0; start < bytes.length; start += MAX_CHUNK) {
      const end = Math.min(start + MAX_CHUNK, bytes.length);

      for (let i = start; i < end; i++) {
        a += bytes[i];
        b += a;
      }

      a %= BASE;
      b %= BASE;
    }

    return ((b << 16) | a) >>> 0;
  },
  // End _adler32/1
  // Deps: []

  // Decompresses a zlib stream that holds exactly the given number of bytes, and returns them as
  // a Uint8Array. Throws a RangeError, like a DataView read past the end does, when the stream is
  // malformed or truncated, or holds more or fewer bytes. Bytes after the stream are ignored.
  // Start _inflate/2
  "_inflate/2": (bytes, size) => {
    const MAX_CODE_LENGTH = 15;
    const END_OF_BLOCK = 256;

    // The best a stream can do is 258 bytes in 2 bits.
    const MAX_RATIO = 1032;

    const CODE_LENGTH_ORDER = [
      16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
    ];

    // Indexed by the length symbol - 257.
    const LENGTH_BASES = [
      3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59,
      67, 83, 99, 115, 131, 163, 195, 227, 258,
    ];

    const LENGTH_EXTRA_BITS = [
      0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5,
      5, 5, 5, 0,
    ];

    // Indexed by the distance symbol.
    const DISTANCE_BASES = [
      1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513,
      769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
    ];

    const DISTANCE_EXTRA_BITS = [
      0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10,
      11, 11, 12, 12, 13, 13,
    ];

    const fail = (reason) => {
      throw new RangeError(`invalid zlib stream: ${reason}`);
    };

    // Checked before the output is allocated, so a corrupted size can't ask for gigabytes.
    if (size > bytes.length * MAX_RATIO) fail("truncated input");

    const output = new Uint8Array(size);
    let outputOffset = 0;

    // The bits already taken from the input but not used yet, the next one lowest.
    let bitBuffer = 0;
    let bitCount = 0;
    let offset = 0;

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
    const buildTable = (codeLengths, canBeIncomplete) => {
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
          while (code & bit) bit >>= 1;
          code = bit === 0 ? 0 : (code & (bit - 1)) | bit;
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

    const inflateStoredBlock = () => {
      alignToByte();

      const length = readBits(16);
      if (readBits(16) !== (length ^ 0xffff)) fail("invalid stored length");

      if (length > bytes.length - offset) fail("truncated input");
      if (length > size - outputOffset) fail("too much output");

      output.set(bytes.subarray(offset, offset + length), outputOffset);
      offset += length;
      outputOffset += length;
    };

    const buildFixedTables = () => {
      const codeLengths = new Uint8Array(288);
      codeLengths.fill(8, 0, 144);
      codeLengths.fill(9, 144, 256);
      codeLengths.fill(7, 256, 280);
      codeLengths.fill(8, 280, 288);

      return [
        buildTable(codeLengths, false),
        buildTable(new Uint8Array(32).fill(5), false),
      ];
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

      const codeLengthTable = buildTable(codeLengthLengths, false);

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
          if (outputOffset === size) fail("too much output");
          output[outputOffset++] = symbol;
          continue;
        }

        if (symbol === END_OF_BLOCK) return;

        // The fixed codes have symbols that stand for nothing.
        const lengthIndex = symbol - 257;
        if (lengthIndex >= LENGTH_BASES.length) fail("invalid length");

        const length =
          LENGTH_BASES[lengthIndex] + readBits(LENGTH_EXTRA_BITS[lengthIndex]);

        const distanceSymbol = readSymbol(distanceTable);
        if (distanceSymbol >= DISTANCE_BASES.length) fail("invalid distance");

        const distance =
          DISTANCE_BASES[distanceSymbol] +
          readBits(DISTANCE_EXTRA_BITS[distanceSymbol]);

        if (distance > outputOffset) fail("distance too far back");
        if (length > size - outputOffset) fail("too much output");

        // Byte by byte, because a match can overlap the bytes it produces.
        for (const end = outputOffset + length; outputOffset < end;) {
          output[outputOffset] = output[outputOffset - distance];
          outputOffset++;
        }
      }
    };

    const method = readBits(8);
    const flags = readBits(8);

    if (((method << 8) | flags) % 31 !== 0) fail("invalid header");
    if ((method & 15) !== 8) fail("unknown compression method");
    if (method >> 4 > 7) fail("invalid window size");
    if (flags & 32) fail("preset dictionary");

    let fixedTables = null;
    let isLastBlock = false;

    while (!isLastBlock) {
      isLastBlock = readBits(1) === 1;

      switch (readBits(2)) {
        case 0:
          inflateStoredBlock();
          break;

        case 1:
          fixedTables ??= buildFixedTables();
          inflateCompressedBlock(fixedTables);
          break;

        case 2:
          inflateCompressedBlock(readDynamicTables());
          break;

        default:
          fail("invalid block type");
      }
    }

    if (outputOffset !== size) fail("too little output");

    alignToByte();

    const checksum =
      ((readBits(8) << 24) |
        (readBits(8) << 16) |
        (readBits(8) << 8) |
        readBits(8)) >>>
      0;

    if (checksum !== Erlang_Zlib["_adler32/1"](output)) fail("wrong checksum");

    return output;
  },
  // End _inflate/2
  // Deps: [:zlib._adler32/1]
};

export default Erlang_Zlib;
