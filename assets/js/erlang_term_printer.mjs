"use strict";

import Bitstring from "./bitstring.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import KeyOrder from "./persistent_map/key_order.mjs";
import NodeTable from "./erts/node_table.mjs";
import Type from "./type.mjs";

// Prints a term in Erlang syntax the way io_lib:format("~p", [Term]) does with the latin1 encoding,
// which is how Elixir's inspect prints a native record (Inspect.Any) and everything inside it.
// The output is on one line.
//
// io_lib writes chars, where every char above 255 is escaped, and Elixir turns them into bytes, so a
// char from 128 to 255 becomes a single byte. The writer builds those bytes as a latin1 string and
// decodes it as UTF-8 at the end, so a UTF-8 binary "é" prints as <<"é">>, as it does on the BEAM.
// Where the bytes aren't valid UTF-8, like an atom 'é' or the binary <<255>> printed as text, the
// BEAM's output isn't a valid string, and each such byte prints as the code point of the same number.
//
// Pids, ports, references and funs print the way the BEAM prints them, from the parts the client
// has: a fun carries no index of its own, so it prints its uniq number in that place too, and a fun
// built by the runtime, which has no module, prints as one the Erlang shell built (erl_eval). The
// BEAM writes a fun's module name unquoted, the way fun_to_list does, and quotes a capture's.
//
// A map prints its entries in the order a flat map keeps them on the BEAM (see KeyOrder). A map
// over 32 keys prints in the BEAM's hash order there, which the client doesn't reproduce.
export default class ErlangTermPrinter {
  static #ESCAPES = {
    8: "\\b",
    9: "\\t",
    10: "\\n",
    11: "\\v",
    12: "\\f",
    13: "\\r",
    27: "\\e",
    127: "\\d",
  };

  static #RESERVED_WORDS = new Set([
    "after",
    "and",
    "andalso",
    "band",
    "begin",
    "bnot",
    "bor",
    "bsl",
    "bsr",
    "bxor",
    "case",
    "catch",
    "cond",
    "div",
    "else",
    "end",
    "fun",
    "if",
    "let",
    "maybe",
    "not",
    "of",
    "or",
    "orelse",
    "receive",
    "rem",
    "try",
    "when",
    "xor",
  ]);

  static #utf8Decoder = null;

  static print(term) {
    return ErlangTermPrinter.#decodeBytes(ErlangTermPrinter.#write(term));
  }

  // Decodes a latin1 string of bytes as UTF-8, taking each byte that doesn't start a valid UTF-8
  // sequence as the code point of the same number.
  static #decodeBytes(bytes) {
    // eslint-disable-next-line no-control-regex
    if (/^[\x00-\x7f]*$/.test(bytes)) {
      return bytes;
    }

    ErlangTermPrinter.#utf8Decoder ??= new TextDecoder("utf-8", {fatal: true});

    let result = "";
    let index = 0;

    while (index < bytes.length) {
      const length = Bitstring.getUtf8SequenceLength(bytes.charCodeAt(index));
      const sequence = ErlangTermPrinter.#decodeUtf8Sequence(
        bytes.slice(index, index + (length || 1)),
      );

      if (length > 1 && sequence !== null) {
        result += sequence;
        index += length;
      } else {
        result += bytes[index];
        index += 1;
      }
    }

    return result;
  }

  static #decodeUtf8Sequence(bytes) {
    const array = Uint8Array.from(bytes, (char) => char.charCodeAt(0));

    try {
      return ErlangTermPrinter.#utf8Decoder.decode(array);
    } catch {
      return null;
    }
  }

  // io_lib's string_char/4 with the latin1 encoding.
  static #escapeChar(codePoint, quote) {
    if (codePoint === quote || codePoint === 92) {
      return "\\" + String.fromCharCode(codePoint);
    }

    if (
      (codePoint >= 32 && codePoint <= 126) ||
      (codePoint >= 160 && codePoint <= 255)
    ) {
      return String.fromCharCode(codePoint);
    }

    const escape = ErlangTermPrinter.#ESCAPES[codePoint];

    if (escape) {
      return escape;
    }

    if (codePoint < 160) {
      return "\\" + codePoint.toString(8).padStart(3, "0");
    }

    return `\\x{${codePoint.toString(16).toUpperCase()}}`;
  }

  // io_lib's name_char/1.
  static #isAtomNameChar(codePoint) {
    return (
      ErlangTermPrinter.#isAtomStartChar(codePoint) ||
      (codePoint >= 65 && codePoint <= 90) ||
      (codePoint >= 192 && codePoint <= 222 && codePoint !== 215) ||
      (codePoint >= 48 && codePoint <= 57) ||
      codePoint === 95 ||
      codePoint === 64
    );
  }

  static #isAtomStartChar(codePoint) {
    return (
      (codePoint >= 97 && codePoint <= 122) ||
      (codePoint >= 223 && codePoint <= 255 && codePoint !== 247)
    );
  }

  // io_lib:printable_latin1_list/1.
  static #isPrintableLatin1(codePoint) {
    return (
      (codePoint >= 32 && codePoint <= 126) ||
      (codePoint >= 160 && codePoint <= 255) ||
      (codePoint >= 8 && codePoint <= 13) ||
      codePoint === 27
    );
  }

  static #printableCodePoints(list) {
    if (Type.isEmptyList(list) || !Type.isProperList(list)) {
      return null;
    }

    const codePoints = [];

    for (const item of Type.listItems(list)) {
      if (!Type.isInteger(item)) {
        return null;
      }

      const codePoint = Type.integerToNumber(item);

      if (!ErlangTermPrinter.#isPrintableLatin1(codePoint)) {
        return null;
      }

      codePoints.push(codePoint);
    }

    return codePoints;
  }

  static #quote(codePoints, quote) {
    const quoteChar = String.fromCharCode(quote);

    return (
      quoteChar +
      codePoints
        .map((codePoint) => ErlangTermPrinter.#escapeChar(codePoint, quote))
        .join("") +
      quoteChar
    );
  }

  static #write(term) {
    switch (Type.typeOf(term)) {
      case "anonymous_function":
        return ErlangTermPrinter.#writeFun(term);

      case "atom":
        return ErlangTermPrinter.#writeAtomName(Type.atomToString(term));

      case "bitstring":
        return ErlangTermPrinter.#writeBitstring(term);

      case "float":
        return ErlangTermPrinter.#writeFloat(term);

      case "integer":
        return Type.integerToBigInt(term).toString();

      case "list":
        return ErlangTermPrinter.#writeList(term);

      case "map":
        return ErlangTermPrinter.#writeMap(term);

      case "native_record":
        return ErlangTermPrinter.#writeNativeRecord(term);

      case "pid":
        return `<${term.segments.join(".")}>`;

      case "port":
        return `#Port<${term.segments.join(".")}>`;

      case "reference":
        return ErlangTermPrinter.#writeReference(term);

      case "tuple":
        return `{${Type.tupleToArray(term).map(ErlangTermPrinter.#write).join(",")}}`;

      default:
        throw new HologramInterpreterError(
          `can't print a value that isn't a term in Erlang syntax: ${String(term)}`,
        );
    }
  }

  // io_lib's write_possibly_quoted_atom/2 and quote_atom/2.
  static #writeAtomName(name) {
    const codePoints = Array.from(name, (char) => char.codePointAt(0));

    const isBare =
      !ErlangTermPrinter.#RESERVED_WORDS.has(name) &&
      codePoints.length > 0 &&
      ErlangTermPrinter.#isAtomStartChar(codePoints[0]) &&
      codePoints.every(ErlangTermPrinter.#isAtomNameChar);

    return isBare
      ? String.fromCharCode(...codePoints)
      : ErlangTermPrinter.#quote(codePoints, 39);
  }

  static #writeBitstring(bitstring) {
    const bytes = Bitstring.toBytes(bitstring);
    const leftoverBitCount = Bitstring.leftoverBitCount(bitstring);

    if (leftoverBitCount !== 0) {
      const leftoverBitsValue = bytes.at(-1) >>> (8 - leftoverBitCount);
      const items = [
        ...bytes.slice(0, -1),
        `${leftoverBitsValue}:${leftoverBitCount}`,
      ];

      return `<<${items.join(",")}>>`;
    }

    if (bytes.length === 0) {
      return "<<>>";
    }

    const codePoints = Array.from(bytes);

    if (codePoints.every(ErlangTermPrinter.#isPrintableLatin1)) {
      return `<<${ErlangTermPrinter.#quote(codePoints, 34)}>>`;
    }

    return `<<${codePoints.join(",")}>>`;
  }

  // Deps: [:erlang.float_to_binary/2]
  static #writeFloat(float) {
    const value = Type.floatToNumber(float);

    // The BEAM has no Infinity or NaN, which reach this only from JavaScript.
    if (!Number.isFinite(value)) {
      return String(value);
    }

    return Bitstring.toText(
      Erlang["float_to_binary/2"](float, Type.list([Type.atom("short")])),
    );
  }

  static #writeFun(fun) {
    if (fun.capturedModule !== null) {
      const moduleName = fun.capturedModule.startsWith(":")
        ? fun.capturedModule.slice(1)
        : `Elixir.${fun.capturedModule}`;

      return (
        "fun " +
        ErlangTermPrinter.#writeAtomName(moduleName) +
        ":" +
        ErlangTermPrinter.#writeAtomName(fun.capturedFunction) +
        `/${fun.arity}`
      );
    }

    const moduleName =
      fun.context.module === null
        ? "erl_eval"
        : Type.atomToString(fun.context.module);

    // fun_to_list writes the name as UTF-8 bytes, which the final decode turns back into the name.
    const moduleBytes = String.fromCharCode(
      ...new TextEncoder().encode(moduleName),
    );

    return `#Fun<${moduleBytes}.${fun.uniq}.${fun.uniq}>`;
  }

  static #writeList(list) {
    const codePoints = ErlangTermPrinter.#printableCodePoints(list);

    if (codePoints !== null) {
      return ErlangTermPrinter.#quote(codePoints, 34);
    }

    // An improper list's items are its heads followed by its tail.
    const items = Type.listToArray(list).map(ErlangTermPrinter.#write);

    if (Type.isProperList(list)) {
      return `[${items.join(",")}]`;
    }

    return `[${items.slice(0, -1).join(",")}|${items.at(-1)}]`;
  }

  static #writeMap(map) {
    const entries = Type.mapEntries(map)
      .toSorted(([key1], [key2]) => KeyOrder.compare(key1, key2))
      .map(
        ([key, value]) =>
          `${ErlangTermPrinter.#write(key)} => ${ErlangTermPrinter.#write(value)}`,
      );

    return `#{${entries.join(",")}}`;
  }

  static #writeNativeRecord(record) {
    const values = Type.nativeRecordValues(record);

    const fields = Type.nativeRecordFieldNames(record).map(
      (fieldName, index) =>
        ErlangTermPrinter.#writeAtomName(Type.atomToString(fieldName)) +
        " = " +
        ErlangTermPrinter.#write(values[index]),
    );

    return (
      "#" +
      ErlangTermPrinter.#write(Type.nativeRecordModule(record)) +
      ":" +
      ErlangTermPrinter.#write(Type.nativeRecordName(record)) +
      `{${fields.join(",")}}`
    );
  }

  static #writeReference(ref) {
    const localIncarnationId = NodeTable.getLocalIncarnationId(
      ref.node,
      ref.creation,
    );

    return `#Ref<${localIncarnationId}.${ref.idWords.toReversed().join(".")}>`;
  }
}
