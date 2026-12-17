"use strict";

import Bitstring from "../bitstring.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Unicode = {
  // Mirrors erl_unicode.c's do_build_utf8() and the shared part of
  // build_utf8_return() and build_list_return(), for chardata _utf8_need/1
  // accepted. It walks the input in order and answers a plain object, not a
  // term: the UTF-8 bytes it wrote, the reason it stopped (null when it read
  // everything, else "error" or "incomplete") and the rest it didn't read.
  // The rest keeps the input's structure: each list it was inside is re-consed
  // around it, and a binary that broke leaves the bytes from the one that
  // broke. A UTF-8 sequence a binary ends in the middle of carries over to the
  // next binary. The BEAM traps to continue a long input; this reads it all in
  // one go. A valid input ends the same way, but the BEAM can split an
  // invalid one of about 40,000 or more characters at a sequence that turns
  // out broken, and then its rest starts with that sequence's bytes in a
  // binary of their own.
  // Start _build_utf8/2
  "_build_utf8/2": (data, isLatin1) => {
    const encoded = [];

    // Bytes of a UTF-8 sequence the last binary ended in the middle of.
    let leftover = [];

    const isContinuation = (byte) => (byte & 0xc0) === 0x80;

    // Mirrors utf8_len(): the length of the sequence a lead byte starts, or
    // -1 when it can't start one.
    const leadLength = (lead) => {
      if (lead < 0x80) {
        return 1;
      } else if ((lead & 0xe0) === 0xc0) {
        return 2;
      } else if ((lead & 0xf0) === 0xe0) {
        return 3;
      } else if ((lead & 0xf8) === 0xf0) {
        return 4;
      }

      return -1;
    };

    // Answers the length of the UTF-8 sequence at index, 0 when the bytes end
    // before it does and leftovers are allowed, or -1 when it's invalid.
    const sequenceLength = (bytes, index, allowsLeftover) => {
      const lead = bytes[index];
      const length = leadLength(lead);

      if (length < 2) {
        return length;
      }

      if (bytes.length - index < length) {
        return allowsLeftover ? 0 : -1;
      }

      const second = bytes[index + 1];

      for (let i = 1; i < length; ++i) {
        if (!isContinuation(bytes[index + i])) {
          return -1;
        }
      }

      if (length === 2) {
        // Overlong.
        return lead < 0xc2 ? -1 : 2;
      }

      if (length === 3) {
        const isOverlong = lead === 0xe0 && second < 0xa0;
        const isSurrogate = (lead & 0x0f) === 0x0d && (second & 0x20) !== 0;

        return isOverlong || isSurrogate ? -1 : 3;
      }

      const isOverlong = lead === 0xf0 && second < 0x90;

      const isTooBig =
        (lead & 0x07) > 0x04 ||
        ((lead & 0x07) === 0x04 && (second & 0x3f) > 0x0f);

      return isOverlong || isTooBig ? -1 : 4;
    };

    // Answers null when the whole binary went in, else the rest of it from
    // the sequence that broke.
    const buildBinary = (binary) => {
      const bytes = Bitstring.toBytes(binary);

      if (isLatin1) {
        for (const byte of bytes) {
          if (byte < 0x80) {
            encoded.push(byte);
          } else {
            encoded.push((byte >> 6) | 0xc0, (byte & 0x3f) | 0x80);
          }
        }

        return null;
      }

      let index = 0;

      if (leftover.length > 0) {
        const fromBinary = leadLength(leftover[0]) - leftover.length;

        if (bytes.length < fromBinary) {
          leftover.push(...bytes);
          return null;
        }

        const joined = [...leftover, ...bytes.subarray(0, fromBinary)];

        // The BEAM points the error at the start of this binary, so all of
        // it is the rest, and the leftover bytes stay leftovers.
        if (sequenceLength(joined, 0, false) === -1) {
          return binary;
        }

        encoded.push(...joined);
        leftover = [];
        index = fromBinary;
      }

      while (index < bytes.length) {
        const length = sequenceLength(bytes, index, true);

        if (length === 0) {
          leftover = Array.from(bytes.subarray(index));
          return null;
        }

        if (length === -1) {
          return Bitstring.fromBytes(bytes.slice(index));
        }

        for (let i = 0; i < length; ++i) {
          encoded.push(bytes[index + i]);
        }

        index += length;
      }

      return null;
    };

    // Answers whether the integer went in. Integers outside the small range,
    // which _utf8_need/1 lets through, end up here as errors too.
    const buildInteger = (integer) => {
      if (leftover.length > 0) {
        return false;
      }

      const codePoint = Type.integerToBigInt(integer);

      if (codePoint < 0n || codePoint >= 0x110000n) {
        return false;
      }

      if (isLatin1 && codePoint > 255n) {
        return false;
      }

      const x = Number(codePoint);

      if (x < 0x80) {
        encoded.push(x);
      } else if (x < 0x800) {
        encoded.push((x >> 6) | 0xc0, (x & 0x3f) | 0x80);
      } else if (x < 0x10000) {
        if (x >= 0xd800 && x <= 0xdfff) {
          return false;
        }

        encoded.push(
          (x >> 12) | 0xe0,
          ((x >> 6) & 0x3f) | 0x80,
          (x & 0x3f) | 0x80,
        );
      } else {
        encoded.push(
          (x >> 18) | 0xf0,
          ((x >> 12) & 0x3f) | 0x80,
          ((x >> 6) & 0x3f) | 0x80,
          (x & 0x3f) | 0x80,
        );
      }

      return true;
    };

    // Answers null when the whole list went in, else the rest: the cells from
    // the element that broke, with a broken sublist's or binary's own rest
    // consed onto the cells after it, up through every list it was inside.
    // Nested lists go on a stack, like the BEAM's, so deep nesting can't
    // overflow the JS call stack.
    const buildList = (list) => {
      const frames = [];

      const pushFrame = (list) => {
        const items = Type.listToArray(list);
        const headCount = items.length - (Type.isProperList(list) ? 0 : 1);

        frames.push({list, items, headCount, index: 0});
      };

      pushFrame(list);

      while (frames.length > 0) {
        const frame = frames[frames.length - 1];

        if (frame.index === frame.items.length) {
          frames.pop();
          continue;
        }

        const index = frame.index++;
        const item = frame.items[index];

        let rest = null;

        if (index === frame.headCount) {
          // The improper tail, a binary since _utf8_need/1 accepted the input.
          rest = buildBinary(item);
        } else if (Type.isInteger(item)) {
          if (!buildInteger(item)) {
            rest = Type.listDrop(frame.list, index);
          }
        } else if (Type.isList(item)) {
          pushFrame(item);
        } else if (Type.isBitstring(item)) {
          const binaryRest = buildBinary(item);

          if (binaryRest !== null) {
            rest = Type.cons(binaryRest, Type.listDrop(frame.list, index + 1));
          }
        } else {
          rest = Type.listDrop(frame.list, index);
        }

        if (rest !== null) {
          frames.pop();

          // Each outer frame's index is already past the sublist that broke.
          while (frames.length > 0) {
            const outer = frames.pop();
            rest = Type.cons(rest, Type.listDrop(outer.list, outer.index));
          }

          return rest;
        }
      }

      return null;
    };

    // Mirrors check_leftovers(): true when the leftover bytes could still
    // start a valid sequence, so the input is incomplete, not broken.
    const isIncomplete = (bytes) => {
      const [lead, second, third] = bytes;
      const size = bytes.length;

      if ((lead & 0xe0) === 0xc0) {
        return true;
      }

      if ((lead & 0xf0) === 0xe0) {
        return size < 2 || (size < 3 && isContinuation(second));
      }

      return (
        size < 2 ||
        (size < 3 && isContinuation(second)) ||
        (size < 4 && isContinuation(second) && isContinuation(third))
      );
    };

    let rest = Type.isBitstring(data) ? buildBinary(data) : buildList(data);
    let reason = null;

    if (rest !== null) {
      reason = "error";

      if (leftover.length > 0) {
        rest = Type.list([Bitstring.fromBytes(leftover), rest]);
      }
    } else if (leftover.length > 0) {
      reason = isIncomplete(leftover) ? "incomplete" : "error";
      rest = Bitstring.fromBytes(leftover);
    }

    return {encoded: new Uint8Array(encoded), reason, rest};
  },
  // End _build_utf8/2
  // Deps: []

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

    // Nested lists go on a stack, not JS recursion, so deeply nested
    // chardata can't overflow the call stack.
    const frames = [];

    const pushFrame = (list) => {
      frames.push({items: Type.listToArray(list), list, index: 0});
    };

    pushFrame(chardata);

    while (frames.length > 0) {
      const frame = frames[frames.length - 1];

      if (frame.index === frame.items.length) {
        // The tail of an improper list is its last item, so it has already
        // been collected by the time its type decides the answer.
        if (
          !Type.isProperList(frame.list) &&
          !Type.isBinary(frame.items[frame.items.length - 1])
        ) {
          return null;
        }

        frames.pop();
        continue;
      }

      const item = frame.items[frame.index++];

      if (Type.isList(item)) {
        pushFrame(item);
      } else {
        elems.push(item);
      }
    }

    return Type.list(elems);
  },
  // End _flatten_chardata/1
  // Deps: []

  // Reads chardata the way unicode_util's cp/1 and cpl/2 do for the
  // normalization functions. Answers JS null when it reaches something that
  // isn't chardata, else a plain object, not a term: the parts it read and the
  // rest it didn't (null when it read everything). The parts are JS strings,
  // with each surrogate given as an integer kept as an integer term of its own
  // between them, since JS would join two halves in a string. It stops at the
  // first binary with invalid UTF-8, and nothing after the bad byte is checked.
  // A UTF-8 sequence never carries over to the next binary.
  // Start _read_normalization_input/1
  "_read_normalization_input/1": (data) => {
    const parts = [];

    // Text read since the last surrogate.
    let text = "";

    // Terms still to read, outermost first. Nested lists go on it, not on the
    // JS call stack, so deep nesting can't overflow.
    const stack = [data];

    // Scans forward once to find the longest valid UTF-8 prefix.
    const findValidUtf8Length = (bytes) => {
      const isValidContinuation = (byte) => (byte & 0xc0) === 0x80;

      const isValidCodePoint = (codePoint, encodingLength) => {
        // Reject overlong encodings
        const minValueForLength = [0, 0, 0x80, 0x800, 0x10000];
        if (codePoint < minValueForLength[encodingLength]) return false;

        // Reject UTF-16 surrogates (U+D800–U+DFFF)
        if (codePoint >= 0xd800 && codePoint <= 0xdfff) return false;

        return codePoint <= 0x10ffff;
      };

      const isValidSequence = (start, length) => {
        if (start + length > bytes.length) return false;

        for (let i = 1; i < length; i++) {
          if (!isValidContinuation(bytes[start + i])) return false;
        }

        const codePoint = Bitstring.decodeUtf8CodePoint(bytes, start, length);

        return isValidCodePoint(codePoint, length);
      };

      let pos = 0;

      while (pos < bytes.length) {
        const seqLength = Bitstring.getUtf8SequenceLength(bytes[pos]);
        if (seqLength === false || !isValidSequence(pos, seqLength)) break;
        pos += seqLength;
      }

      return pos;
    };

    const flushText = () => {
      if (text !== "") {
        parts.push(text);
        text = "";
      }
    };

    // Answers whether the integer is a code point, surrogates included.
    const readInteger = (integer) => {
      if (!Bitstring.validateCodePoint(Type.integerToBigInt(integer))) {
        return false;
      }

      const codePoint = Type.integerToNumber(integer);

      if (codePoint >= 0xd800 && codePoint <= 0xdfff) {
        flushText();
        parts.push(integer);
      } else {
        text += String.fromCodePoint(codePoint);
      }

      return true;
    };

    // Answers null when the whole binary was read, else the rest of the input:
    // the bytes from the bad one on, consed onto the terms still to read.
    const readBinary = (binary) => {
      const binaryText = Bitstring.toText(binary);

      if (binaryText !== false) {
        text += binaryText;
        return null;
      }

      const bytes = Bitstring.toBytes(binary);
      const validLength = findValidUtf8Length(bytes);

      let binaryRest = binary;

      if (validLength > 0) {
        text += Bitstring.toText(
          Bitstring.fromBytes(bytes.slice(0, validLength)),
        );

        binaryRest = Bitstring.fromBytes(bytes.slice(validLength));
      }

      if (stack.length === 0) {
        return binaryRest;
      }

      const remainder = stack.reduce((outer, inner) => Type.cons(inner, outer));

      return Type.cons(binaryRest, remainder);
    };

    while (stack.length > 0) {
      const term = stack.pop();

      if (Type.isEmptyList(term)) {
        continue;
      }

      if (Type.isList(term)) {
        const head = Type.listHead(term);
        const tail = Type.listTail(term);

        if (!Type.isEmptyList(tail)) {
          stack.push(tail);
        }

        if (Type.isInteger(head)) {
          if (!readInteger(head)) {
            return null;
          }
        } else if (Type.isList(head) || Type.isBinary(head)) {
          stack.push(head);
        } else {
          return null;
        }
      } else if (Type.isBinary(term)) {
        const rest = readBinary(term);

        if (rest !== null) {
          flushText();
          return {parts, rest};
        }
      } else if (
        // An integer here is an improper tail or the data itself. The BEAM
        // reads such a tail only when something is left to read after it.
        !Type.isInteger(term) ||
        stack.length === 0 ||
        !readInteger(term)
      ) {
        return null;
      }
    }

    flushText();

    return {parts, rest: null};
  },
  // End _read_normalization_input/1
  // Deps: []

  // Mirrors erl_unicode.c's utf8_need() for what it decides here: whether the
  // input is chardata the conversion can walk, or a badarg. It checks the
  // shape only, in order: binaries, integers, nested lists and binary improper
  // tails. Any small integer (-2^59 to 2^59 - 1 on a 64-bit BEAM) passes, and
  // the first integer outside that range ends the check with true, since the
  // BEAM leaves it for the build to answer as an error tuple.
  // Start _utf8_need/1
  "_utf8_need/1": (data) => {
    if (Type.isBitstring(data)) {
      return Type.isBinary(data);
    }

    if (!Type.isList(data)) {
      return false;
    }

    const smallMin = -(2n ** 59n);
    const smallMax = 2n ** 59n - 1n;

    // Nested lists go on a stack, like the BEAM's, so deep nesting can't
    // overflow the JS call stack.
    const frames = [];

    const pushFrame = (list) => {
      const items = Type.listToArray(list);
      const headCount = items.length - (Type.isProperList(list) ? 0 : 1);

      frames.push({items, headCount, index: 0});
    };

    pushFrame(data);

    while (frames.length > 0) {
      const frame = frames[frames.length - 1];

      if (frame.index === frame.items.length) {
        frames.pop();
        continue;
      }

      const index = frame.index++;
      const item = frame.items[index];

      if (index === frame.headCount) {
        // The improper tail.
        if (!Type.isBinary(item)) {
          return false;
        }
      } else if (Type.isInteger(item)) {
        const value = Type.integerToBigInt(item);

        if (value < smallMin || value > smallMax) {
          return true;
        }
      } else if (Type.isList(item)) {
        pushFrame(item);
      } else if (!Type.isBinary(item)) {
        return false;
      }
    }

    return true;
  },
  // End _utf8_need/1
  // Deps: []

  // Start bin_is_7bit/1
  "bin_is_7bit/1": (term) => {
    if (!Type.isBinary(term)) {
      return Type.boolean(false);
    }

    for (const byte of Bitstring.toBytes(term)) {
      if (byte >= 0x80) {
        return Type.boolean(false);
      }
    }

    return Type.boolean(true);
  },
  // End bin_is_7bit/1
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

  // Mirrors erl_unicode.c's unicode_characters_to_binary_2(). Encodings other
  // than latin1, unicode and utf8, invalid ones included, go to the Erlang
  // function the BEAM traps to.
  // Start characters_to_binary/2
  "characters_to_binary/2": (data, encoding) => {
    const encodingName = Type.isAtom(encoding)
      ? Type.atomToString(encoding)
      : null;

    let isLatin1;

    if (encodingName === "latin1") {
      isLatin1 = true;
    } else if (encodingName === "unicode" || encodingName === "utf8") {
      isLatin1 = false;
    } else {
      return Erlang_Unicode["characters_to_binary_int/2"](data, encoding);
    }

    // A list holding exactly one binary is read as that binary, so a rest
    // inside it isn't wrapped in a list.
    const subject =
      Type.isProperList(data) &&
      Type.listLength(data) === 1 &&
      Type.isBitstring(Type.listHead(data))
        ? Type.listHead(data)
        : data;

    if (!Erlang_Unicode["_utf8_need/1"](subject)) {
      Interpreter.raiseBifError("badarg", "unicode", "characters_to_binary", [
        data,
        encoding,
      ]);
    }

    if (
      !isLatin1 &&
      Type.isBinary(subject) &&
      Bitstring.toText(subject) !== false
    ) {
      return subject;
    }

    const {encoded, reason, rest} = Erlang_Unicode["_build_utf8/2"](
      subject,
      isLatin1,
    );

    const binary = Bitstring.fromBytes(encoded);

    return reason === null
      ? binary
      : Type.tuple([Type.atom(reason), binary, rest]);
  },
  // End characters_to_binary/2
  // Deps: [:unicode._build_utf8/2, :unicode._utf8_need/1, :unicode.characters_to_binary_int/2]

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

  // Mirrors erl_unicode.c's unicode_characters_to_list_2(). Encodings other
  // than latin1, unicode and utf8, invalid ones included, go to the Erlang
  // function the BEAM traps to. Unlike characters_to_binary/2, a list holding
  // exactly one binary stays a list, so a rest inside it is wrapped in one.
  // Start characters_to_list/2
  "characters_to_list/2": (data, encoding) => {
    const encodingName = Type.isAtom(encoding)
      ? Type.atomToString(encoding)
      : null;

    let isLatin1;

    if (encodingName === "latin1") {
      isLatin1 = true;
    } else if (encodingName === "unicode" || encodingName === "utf8") {
      isLatin1 = false;
    } else {
      return Erlang_Unicode["characters_to_list_int/2"](data, encoding);
    }

    if (!Erlang_Unicode["_utf8_need/1"](data)) {
      Interpreter.raiseBifError("badarg", "unicode", "characters_to_list", [
        data,
        encoding,
      ]);
    }

    const {encoded, reason, rest} = Erlang_Unicode["_build_utf8/2"](
      data,
      isLatin1,
    );

    // The bytes are valid UTF-8, since _build_utf8/2 wrote them.
    const codePoints = [];
    let i = 0;

    while (i < encoded.length) {
      const lead = encoded[i];
      const length = lead < 0x80 ? 1 : lead < 0xe0 ? 2 : lead < 0xf0 ? 3 : 4;

      codePoints.push(
        Type.integer(Bitstring.decodeUtf8CodePoint(encoded, i, length)),
      );

      i += length;
    }

    const list = Type.list(codePoints);

    return reason === null ? list : Type.tuple([Type.atom(reason), list, rest]);
  },
  // End characters_to_list/2
  // Deps: [:unicode._build_utf8/2, :unicode._utf8_need/1, :unicode.characters_to_list_int/2]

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
    const input = Erlang_Unicode["_read_normalization_input/1"](chardata);

    if (input === null) {
      Interpreter.raiseBifError("badarg", "unicode", "characters_to_nfc_list", [
        chardata,
      ]);
    }

    const codePoints = [];

    // The BEAM keeps surrogates given as integers. They never compose or
    // reorder with their neighbours, so the text is normalized between them.
    for (const part of input.parts) {
      if (typeof part === "string") {
        for (const char of part.normalize("NFC")) {
          codePoints.push(Type.integer(char.codePointAt(0)));
        }
      } else {
        codePoints.push(part);
      }
    }

    const list = Type.list(codePoints);

    return input.rest === null
      ? list
      : Type.tuple([Type.atom("error"), list, input.rest]);
  },
  // End characters_to_nfc_list/1
  // Deps: [:unicode._read_normalization_input/1]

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
