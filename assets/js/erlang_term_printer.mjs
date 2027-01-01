"use strict";

import Bitstring from "./bitstring.mjs";
import DeepWalk, {MAX_DEPTH} from "./deep_walk.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import Inspector from "./inspector.mjs";
import KeyOrder from "./persistent_map/key_order.mjs";
import NodeTable from "./erts/node_table.mjs";
import Type from "./type.mjs";

// The import cycle erlang_term_printer -> inspector -> erlang_term_printer is safe because no top-level
// code in either file calls the other.

// Prints a term in Erlang syntax the way io_lib:format("~p", [Term]) does with the latin1 encoding,
// which is how Elixir's inspect prints a native record (Inspect.Any) and everything inside it.
//
// The layout is a port of OTP 29's io_lib_pretty as ~p calls it from io_lib:format: from column 1,
// with a line length of 80 and no depth or chars limit. A term that fits in 78 chars prints on one
// line. A longer one breaks into lines and indents the way io_lib_pretty does, which counts every
// length in the chars io_lib writes, so in the bytes before the UTF-8 decode below.
//
// io_lib writes chars, where every char above 255 is escaped, and Elixir turns them into bytes, so a
// char from 128 to 255 becomes a single byte. The writer builds those bytes as a latin1 string and
// decodes it as UTF-8 at the end, so a UTF-8 binary "é" prints as <<"é">>, as it does on the BEAM.
// Where the bytes aren't valid UTF-8, like an atom 'é' or the binary <<255>> printed as text, the
// BEAM's output isn't a valid string, and each such byte prints as the code point of the same number.
//
// Pids, ports, references and funs print the way the BEAM prints them, from the parts the client
// has. The BEAM writes a fun's module name unquoted, and quotes a capture's names by rules of its
// own, which aren't io_lib's (see printNativeAtom()).
//
// A map prints its entries in the order a flat map keeps them on the BEAM (see KeyOrder). A map
// over 32 keys prints in the BEAM's hash order there, which the client doesn't reproduce. Atom keys
// can print in a different order too: the BEAM orders them by when each atom entered its atom
// table, and the client by when it first compared them (see AtomOrder), which can differ for atoms
// created at runtime.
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

  static #LINE_LENGTH = 80;

  // Thrown by the indent checks when a tag indent doesn't work out, like io_lib_pretty's no_good.
  static #NO_GOOD = new Error("no_good");

  static #utf8Decoder = null;

  // Prints a term the way io_lib:format("~p", [Term]) does, with the bytes of the result decoded as
  // UTF-8.
  static print(term) {
    return ErlangTermPrinter.#decodeBytes(ErlangTermPrinter.#print(term, 1));
  }

  // Prints a term the way io_lib:format does for a ~p that follows the given text. The text sets the
  // column the term starts at, so where its lines break and how far they're indented.
  // It must have no tabs, which OTP counts as more than one column.
  static printAfter(text, term) {
    const column = text.length - text.lastIndexOf("\n");

    return ErlangTermPrinter.#print(term, column);
  }

  // Prints an atom the way io_lib:format("~tp", [Atom]) does, which escapes no letters.
  static printAtom(atom) {
    return ErlangTermPrinter.#writeAtomName(Type.atomToString(atom), true);
  }

  // Prints an atom, given by its text, as the BEAM's own atom printer does. Unlike io_lib's rules, a
  // reserved word is bare, "@" needs quotes, and so does a letter past U+00FF, which isn't escaped. \e
  // has no short escape, and U+007F is written as it is.
  static printNativeAtom(name) {
    if (/^[a-zß-öø-ÿ][0-9A-Z_a-zÀ-ÖØ-öø-ÿ]*$/.test(name)) {
      return name;
    }

    // eslint-disable-next-line no-control-regex
    const escapedName = name.replace(/['\\\x00-\x1f\x80-\x9f]/g, (char) => {
      const code = char.charCodeAt(0);

      if (char === "'" || char === "\\") {
        return "\\" + char;
      }

      return code >= 8 && code <= 13
        ? ErlangTermPrinter.#ESCAPES[code]
        : "\\" + code.toString(8).padStart(3, "0");
    });

    return `'${escapedName}'`;
  }

  // Writes a fun the way :erlang.fun_to_list/1 does, which is also how io_lib writes one: as UTF-8
  // bytes, one char for each. The final decode of a printed term turns them back into the names.
  //
  // It isn't a # method, as :erlang.fun_to_list/1 calls it too.
  static writeFun(fun) {
    if (fun.capturedModule !== null) {
      const moduleName = fun.capturedModule.startsWith(":")
        ? fun.capturedModule.slice(1)
        : `Elixir.${fun.capturedModule}`;

      const moduleText = ErlangTermPrinter.#writeCaptureName(moduleName);

      const functionText = ErlangTermPrinter.#writeCaptureName(
        fun.capturedFunction,
      );

      return `fun ${moduleText}:${functionText}/${fun.arity}`;
    }

    const moduleBytes = ErlangTermPrinter.#encodeUtf8(
      Type.atomToString(fun.context.module),
    );

    // A fun decoded with an old index other than its index prints the old one, as on the BEAM.
    return `#Fun<${moduleBytes}.${fun.oldIndex ?? fun.index}.${fun.oldUniq}>`;
  }

  // io_lib_pretty's print_length/7 with no depth or chars limit: the term as a tree of nodes, each
  // with the length it takes on one line. The tree is as deep as the term, so the code that reads it
  // can't recurse over it, except over a node known to fit on one line.
  static _measureStep(term, depth, results) {
    switch (Type.typeOf(term)) {
      case "bitstring":
        return ErlangTermPrinter.#measureBitstring(term);

      case "list":
        if (depth === MAX_DEPTH && !Type.isEmptyList(term)) {
          return DeepWalk.cut(term, results);
        }

        return ErlangTermPrinter.#measureList(term, depth, results);

      case "map":
        if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

        return ErlangTermPrinter.#measureMap(term, depth, results);

      case "native_record":
        if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

        return ErlangTermPrinter.#measureNativeRecord(term, depth, results);

      case "tuple":
        if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

        return ErlangTermPrinter.#measureTuple(term, depth, results);

      // A query term, which the server has as a struct, or no term at all. A walk goes no deeper than
      // the query term, so its struct gets a walk of its own.
      case undefined: {
        const struct = Inspector.boxedTerm(term);

        return struct === term
          ? ErlangTermPrinter.#leaf(ErlangTermPrinter.#writeAtomic(term))
          : DeepWalk.fold(
              struct,
              ErlangTermPrinter._measureStep,
              ErlangTermPrinter.#measuredChildrenOf,
            );
      }

      default:
        return ErlangTermPrinter.#leaf(ErlangTermPrinter.#writeAtomic(term));
    }
  }

  static #binaryNode(parts) {
    const chars = `<<${parts.join(",")}>>`;

    return {kind: "binary", parts, chars, length: chars.length};
  }

  // io_lib_pretty's cind/7, which checks that the tag indent in the layout keeps every line in reach:
  // it throws #NO_GOOD when the indent would go past half the line with no room for the whole term.
  //
  // A check inside another one only ever throws, so it goes on the pending list as its arguments, for
  // #findTagIndent() to run it later, and doesn't use up the JS stack. The order of the checks doesn't
  // matter.
  static #checkIndent({node, column, lastDepth, width}, layout, pending) {
    if (ErlangTermPrinter.#fits(node, column, layout, lastDepth, width)) {
      return;
    }

    switch (node.kind) {
      case "list":
        return ErlangTermPrinter.#checkItemsIndent(
          node.items,
          0,
          node.tail,
          column + 1,
          layout,
          lastDepth,
          width + 1,
          false,
          pending,
        );

      case "map":
        return ErlangTermPrinter.#checkItemsIndent(
          node.items,
          0,
          null,
          column + 2,
          layout,
          lastDepth,
          width + 2,
          false,
          pending,
        );

      case "record":
        return ErlangTermPrinter.#checkRecordIndent(
          node,
          column,
          layout,
          lastDepth,
          width + node.nameLength + 1,
          pending,
        );

      case "tuple":
        if (node.isTagged) {
          return ErlangTermPrinter.#checkTagTupleIndent(
            node,
            column,
            layout,
            lastDepth,
            width + 1,
            pending,
          );
        }

        return ErlangTermPrinter.#checkItemsIndent(
          node.items,
          0,
          null,
          column + 1,
          layout,
          lastDepth,
          width + 1,
          false,
          pending,
        );
    }
  }

  // io_lib_pretty's cind_element/7, cind_pair/7 and cind_field/7.
  static #checkItemIndent(node, column, layout, lastDepth, width, pending) {
    if (ErlangTermPrinter.#fits(node, column, layout, lastDepth, width)) {
      return ErlangTermPrinter.#isAtomicItem(node)
        ? node.length
        : layout.lineLength;
    }

    if (node.kind === "pair") {
      pending.push({node: node.keyNode, column, lastDepth, width});

      pending.push({
        node: node.valueNode,
        column: column + ErlangTermPrinter.#mapValueIndent(layout.tagIndent),
        lastDepth,
        width: 0,
      });
    } else if (node.kind === "field") {
      const [valueColumn, valueWidth] = ErlangTermPrinter.#checkRecordColumn(
        node.nameLength,
        column,
        layout,
        width + node.nameLength,
      );

      pending.push({
        node: node.valueNode,
        column: valueColumn,
        lastDepth,
        width: valueWidth,
      });
    } else {
      pending.push({node, column, lastDepth, width});
    }

    return layout.lineLength;
  }

  // io_lib_pretty's cind_list/7 and cind_tail/8, and the same walk in cind_map/7, cind_pairs_tail/8,
  // cind_record/8 and cind_fields_tail/8. Starts at items[index] as the first item on its line.
  static #checkItemsIndent(
    items,
    index,
    tail,
    column,
    layout,
    lastDepth,
    width,
    isRecord,
    pending,
  ) {
    const itemWidth = ErlangTermPrinter.#checkItemIndent(
      items[index],
      column,
      layout,
      ErlangTermPrinter.#lastDepth(items, index, lastDepth),
      width,
      pending,
    );

    ErlangTermPrinter.#checkTailIndent(
      items,
      index + 1,
      tail,
      column,
      column + itemWidth,
      layout,
      lastDepth,
      width + itemWidth,
      isRecord,
      pending,
    );
  }

  // io_lib_pretty's cind_rec/6.
  static #checkRecordColumn(recordIndent, column, layout, width) {
    const {lineLength, maxChars, tagIndent} = layout;
    const isNewLine = tagIndent > 0 && recordIndent > tagIndent;
    const newColumn = column + (isNewLine ? tagIndent : recordIndent);

    if (
      maxChars + newColumn <= lineLength ||
      newColumn <= Math.trunc(lineLength / 2)
    ) {
      return [newColumn, isNewLine ? 0 : width];
    }

    throw ErlangTermPrinter.#NO_GOOD;
  }

  // io_lib_pretty's cind_record/8.
  static #checkRecordIndent(node, column, layout, lastDepth, width, pending) {
    if (node.items.length === 0) {
      return;
    }

    const [fieldsColumn, fieldsWidth] = ErlangTermPrinter.#checkRecordColumn(
      node.nameLength + 1,
      column,
      layout,
      width,
    );

    ErlangTermPrinter.#checkItemsIndent(
      node.items,
      0,
      null,
      fieldsColumn,
      layout,
      lastDepth,
      fieldsWidth,
      true,
      pending,
    );
  }

  // io_lib_pretty's cind_tag_tuple/7.
  static #checkTagTupleIndent(node, column, layout, lastDepth, width, pending) {
    const {lineLength, maxChars, tagIndent} = layout;
    const tag = node.items[0];
    const tagColumnIndent = tag.length + 2;
    const tagColumn = column + tagColumnIndent;

    if (tagIndent > 0 && tagColumnIndent > tagIndent) {
      const itemsColumn = column + tagIndent;

      if (
        maxChars + itemsColumn <= lineLength ||
        itemsColumn <= Math.trunc(lineLength / 2)
      ) {
        return ErlangTermPrinter.#checkTailIndent(
          node.items,
          1,
          null,
          itemsColumn,
          tagColumn,
          layout,
          lastDepth,
          width + tag.length,
          false,
          pending,
        );
      }
    } else if (
      maxChars + tagColumn < lineLength ||
      tagColumn < Math.trunc(lineLength / 2)
    ) {
      return ErlangTermPrinter.#checkItemsIndent(
        node.items,
        1,
        null,
        tagColumn,
        layout,
        lastDepth,
        width + tag.length + 1,
        false,
        pending,
      );
    }

    throw ErlangTermPrinter.#NO_GOOD;
  }

  // io_lib_pretty's cind_tail/8, cind_pairs_tail/8 and cind_fields_tail/8. cind_fields_tail/8 moves
  // on from the column it was at, not from the start of the line, after a field that breaks.
  static #checkTailIndent(
    items,
    index,
    tail,
    startColumn,
    column,
    layout,
    lastDepth,
    width,
    isRecord,
    pending,
  ) {
    for (let i = index; i < items.length; i++) {
      const item = items[i];
      const itemLastDepth = ErlangTermPrinter.#lastDepth(items, i, lastDepth);

      if (
        ErlangTermPrinter.#fitsAfterComma(
          item,
          column,
          layout,
          itemLastDepth,
          width,
        )
      ) {
        column += 1 + item.length;
        width += 1 + item.length;
      } else {
        const itemWidth = ErlangTermPrinter.#checkItemIndent(
          item,
          startColumn,
          layout,
          itemLastDepth,
          0,
          pending,
        );

        column = (isRecord ? column : startColumn) + itemWidth;
        width = itemWidth;
      }
    }

    if (
      tail !== null &&
      !ErlangTermPrinter.#fitsAsListTail(tail, column, layout, lastDepth, width)
    ) {
      pending.push({node: tail, column, lastDepth: lastDepth + 1, width: 0});
    }
  }

  // Decodes a latin1 string of bytes as UTF-8, taking each byte that doesn't start a valid UTF-8
  // sequence as the code point of the same number. The ASCII text between the other bytes is copied
  // in whole runs, as the text of a deep term can have millions of chars.
  static #decodeBytes(bytes) {
    return bytes.replace(
      /[\x80-\xff]+/g,
      ErlangTermPrinter.#decodeNonAsciiBytes,
    );
  }

  static #decodeNonAsciiBytes(bytes) {
    // Each sequence is decoded on its own, so without ignoreBOM a U+FEFF anywhere would count as a
    // leading byte order mark and be dropped.
    ErlangTermPrinter.#utf8Decoder ??= new TextDecoder("utf-8", {
      fatal: true,
      ignoreBOM: true,
    });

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

  // The UTF-8 bytes of the text, one char for each.
  static #encodeUtf8(text) {
    return String.fromCharCode(...new TextEncoder().encode(text));
  }

  // io_lib's string_char/4 with the latin1 encoding, or the unicode one when isUnicode is true.
  static #escapeChar(codePoint, quote, isUnicode) {
    if (codePoint === quote || codePoint === 92) {
      return "\\" + String.fromCharCode(codePoint);
    }

    if (
      (codePoint >= 32 && codePoint <= 126) ||
      (codePoint >= 160 && (isUnicode || codePoint <= 255))
    ) {
      return String.fromCodePoint(codePoint);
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

  // io_lib_pretty's while_fail([-1, 4], ...) around cind/7: the first tag indent that keeps every
  // line in reach, or 1.
  static #findTagIndent(node, column, layout) {
    for (const tagIndent of [-1, 4]) {
      const indentLayout = {...layout, tagIndent};
      const pending = [{node, column, lastDepth: 0, width: 0}];

      try {
        while (pending.length > 0) {
          ErlangTermPrinter.#checkIndent(pending.pop(), indentLayout, pending);
        }

        return tagIndent;
      } catch (error) {
        if (error !== ErlangTermPrinter.#NO_GOOD) {
          throw error;
        }
      }
    }

    return 1;
  }

  // io_lib_pretty's fits test: the whole node fits on the rest of the line, with room for the
  // lastDepth closing brackets after it, within maxChars.
  static #fits(node, column, layout, lastDepth, width) {
    return (
      node.length < layout.lineLength - column - lastDepth &&
      node.length + width + lastDepth <= layout.maxChars
    );
  }

  // The test pp_tail/10 and its pairs and fields versions run before they write an item after a comma
  // on the same line. With more items after it, there must also be room for the next comma.
  static #fitsAfterComma(node, column, layout, lastDepth, width) {
    const {lineLength, maxChars} = layout;
    const itemLength = 1 + node.length;

    const fits =
      lastDepth === 0
        ? itemLength + 1 < lineLength - column &&
          width + itemLength + 1 <= maxChars
        : itemLength < lineLength - column - lastDepth &&
          width + itemLength + lastDepth <= maxChars;

    return fits && ErlangTermPrinter.#isAtomicItem(node);
  }

  // The test pp_tail/10 runs before it writes an improper list's tail after the bar on the same line.
  static #fitsAsListTail(node, column, layout, lastDepth, width) {
    return (
      node.length + 1 < layout.lineLength - column - (lastDepth + 1) &&
      node.length + 1 + width + (lastDepth + 1) <= layout.maxChars &&
      node.kind === "leaf"
    );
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

  // io_lib_pretty's ?ATM, ?ATM_PAIR and ?ATM_FLD: an item that's written as is, with no parts that
  // could go on lines of their own.
  static #isAtomicItem(node) {
    switch (node.kind) {
      case "field":
        return node.valueNode.kind === "leaf";

      case "leaf":
        return true;

      case "pair":
        return node.keyNode.kind === "leaf" && node.valueNode.kind === "leaf";

      default:
        return false;
    }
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

  // io_lib_pretty's last_depth/2: how many closing brackets follow the item at index, which is 0 when
  // more items come after it.
  static #lastDepth(items, index, lastDepth) {
    return index + 1 < items.length ? 0 : lastDepth + 1;
  }

  // Writes the node over as many lines as it needs. #pp() gives the text in pieces, and the ones that
  // aren't text yet are the arguments of another #pp() call, which runs here and not inside the first
  // one, so a deep node doesn't use up the JS stack.
  static #layOut(node, column, layout) {
    const indent = " ".repeat(column - 1);
    const stack = [{node, column, indent, lastDepth: 0, width: 0}];
    const texts = [];

    while (stack.length > 0) {
      const piece = stack.pop();

      if (typeof piece === "string") {
        texts.push(piece);
        continue;
      }

      const pieces = ErlangTermPrinter.#pp(piece, layout);

      for (let i = pieces.length - 1; i >= 0; i--) {
        stack.push(pieces[i]);
      }
    }

    return texts.join("");
  }

  static #leaf(text) {
    return {kind: "leaf", chars: text, length: text.length};
  }

  // io_lib_pretty's list_length/3.
  static #listLength(items, baseLength) {
    const itemsLength = items.reduce((sum, item) => sum + item.length, 0);

    return baseLength + itemsLength + Math.max(items.length - 1, 0);
  }

  // io_lib_pretty's map_value_indent/1.
  static #mapValueIndent(tagIndent) {
    return tagIndent > 0 ? tagIndent : 4;
  }

  static #measureBitstring(bitstring) {
    const bytes = Bitstring.toBytes(bitstring);
    const leftoverBitCount = Bitstring.leftoverBitCount(bitstring);

    if (leftoverBitCount === 0) {
      if (bytes.length === 0) {
        return ErlangTermPrinter.#leaf("<<>>");
      }

      const codePoints = Array.from(bytes);

      if (codePoints.every(ErlangTermPrinter.#isPrintableLatin1)) {
        return ErlangTermPrinter.#leaf(
          `<<${ErlangTermPrinter.#quote(codePoints, 34)}>>`,
        );
      }

      return ErlangTermPrinter.#binaryNode(codePoints.map(String));
    }

    const leftoverBitsValue = bytes.at(-1) >>> (8 - leftoverBitCount);

    return ErlangTermPrinter.#binaryNode([
      ...Array.from(bytes.slice(0, -1), String),
      `${leftoverBitsValue}:${leftoverBitCount}`,
    ]);
  }

  // Returns the terms _measureStep() goes into from the given term, or null for a term that can't hold
  // any. A fun counts as one, as it prints without its env.
  static #measuredChildrenOf(term) {
    return Type.typeOf(term) === "anonymous_function"
      ? null
      : DeepWalk.childrenOf(term);
  }

  static #measureList(list, depth, results) {
    if (Type.isEmptyList(list)) {
      return ErlangTermPrinter.#leaf("[]");
    }

    const codePoints = ErlangTermPrinter.#printableCodePoints(list);

    if (codePoints !== null) {
      return ErlangTermPrinter.#leaf(ErlangTermPrinter.#quote(codePoints, 34));
    }

    // An improper list's items are its heads followed by its tail.
    const items = Type.listToArray(list).map((item) =>
      ErlangTermPrinter._measureStep(item, depth + 1, results),
    );
    const tail = Type.isProperList(list) ? null : items.pop();

    return {
      kind: "list",
      items,
      tail,
      length:
        ErlangTermPrinter.#listLength(items, 2) +
        (tail === null ? 0 : 1 + tail.length),
    };
  }

  static #measureMap(map, depth, results) {
    const items = Type.mapEntries(map)
      .toSorted(([key1], [key2]) => KeyOrder.compare(key1, key2))
      .map(([key, value]) => {
        const keyNode = ErlangTermPrinter._measureStep(key, depth + 1, results);
        const valueNode = ErlangTermPrinter._measureStep(
          value,
          depth + 1,
          results,
        );

        return {
          kind: "pair",
          keyNode,
          valueNode,
          length: keyNode.length + 4 + valueNode.length,
        };
      });

    if (items.length === 0) {
      return ErlangTermPrinter.#leaf("#{}");
    }

    return {
      kind: "map",
      items,
      length: ErlangTermPrinter.#listLength(items, 3),
    };
  }

  static #measureNativeRecord(record, depth, results) {
    const name =
      "#" +
      ErlangTermPrinter.#writeAtomic(Type.nativeRecordModule(record)) +
      ":" +
      ErlangTermPrinter.#writeAtomic(Type.nativeRecordName(record));

    const values = Type.nativeRecordValues(record);

    const items = Type.nativeRecordFieldNames(record).map(
      (fieldName, index) => {
        const fieldNameText = ErlangTermPrinter.#writeAtomic(fieldName);
        const valueNode = ErlangTermPrinter._measureStep(
          values[index],
          depth + 1,
          results,
        );
        // The name's length counts the " = " after it.
        const nameLength = fieldNameText.length + 3;

        return {
          kind: "field",
          name: fieldNameText,
          nameLength,
          valueNode,
          length: nameLength + valueNode.length,
        };
      },
    );

    return {
      kind: "record",
      name,
      nameLength: name.length,
      items,
      length: ErlangTermPrinter.#listLength(items, name.length + 2),
    };
  }

  static #measureTuple(tuple, depth, results) {
    const terms = Type.tupleToArray(tuple);

    if (terms.length === 0) {
      return ErlangTermPrinter.#leaf("{}");
    }

    const items = terms.map((item) =>
      ErlangTermPrinter._measureStep(item, depth + 1, results),
    );

    return {
      kind: "tuple",
      isTagged: terms.length > 1 && Type.isAtom(terms[0]),
      items,
      length: ErlangTermPrinter.#listLength(items, 2),
    };
  }

  // io_lib_pretty's pp/8: lays the node out from the given column, with indent being the spaces that
  // start each line it breaks onto and width the chars already on the line within maxChars. Returns
  // the pieces of the text in order, see #layOut().
  static #pp({node, column, indent, lastDepth, width}, layout) {
    if (ErlangTermPrinter.#fits(node, column, layout, lastDepth, width)) {
      return [ErlangTermPrinter.#writeNode(node)];
    }

    switch (node.kind) {
      case "binary":
        return [
          ErlangTermPrinter.#ppBinary(
            node,
            column + 2,
            layout,
            indent + "  ",
            lastDepth,
            width,
          ),
        ];

      case "list":
        return [
          "[",
          ...ErlangTermPrinter.#ppItems(
            node.items,
            0,
            node.tail,
            column + 1,
            layout,
            indent + " ",
            lastDepth,
            width + 1,
          ),
          "]",
        ];

      case "map":
        return [
          "#{",
          ...ErlangTermPrinter.#ppMap(
            node.items,
            column + 2,
            layout,
            indent + "  ",
            lastDepth,
            width + 1,
          ),
          "}",
        ];

      case "record":
        return [
          node.name + "{",
          ...ErlangTermPrinter.#ppRecord(
            node,
            column,
            layout,
            indent,
            lastDepth,
            width + node.nameLength + 1,
          ),
          "}",
        ];

      case "tuple":
        return [
          "{",
          ...(node.isTagged
            ? ErlangTermPrinter.#ppTagTuple(
                node,
                column,
                layout,
                indent,
                lastDepth,
                width + 1,
              )
            : ErlangTermPrinter.#ppItems(
                node.items,
                0,
                null,
                column + 1,
                layout,
                indent + " ",
                lastDepth,
                width + 1,
              )),
          "}",
        ];

      default:
        return [node.chars];
    }
  }

  // io_lib_pretty's pp_binary/7 and pp_binary/4: the bytes go on as many lines as they need, each
  // line holding as many as fit in the room left of the line from the column.
  static #ppBinary(node, column, layout, indent, lastDepth, width) {
    const lineRoom = Math.max(
      8,
      Math.min(layout.lineLength - column, layout.maxChars - 4 - width) -
        lastDepth,
    );

    let room = lineRoom;
    let result = "<<";

    for (const part of node.parts.slice(0, -1)) {
      const partLength = part.length + 1;

      if (room - partLength < 0) {
        result += "\n" + indent + part + ",";
        room = lineRoom - partLength;
      } else {
        result += part + ",";
        room -= partLength;
      }
    }

    const lastPart = node.parts.at(-1);

    if (lastPart.length > room) {
      result += "\n" + indent;
    }

    return result + lastPart + ">>";
  }

  // io_lib_pretty's pp_element/8, pp_pair/8 and pp_field/8: returns the pieces of the item's text and
  // the width it takes on its line, which is the line length when the next item has to go on a new
  // line.
  static #ppItem(node, column, layout, indent, lastDepth, width) {
    if (ErlangTermPrinter.#fits(node, column, layout, lastDepth, width)) {
      return [
        [ErlangTermPrinter.#writeNode(node)],
        ErlangTermPrinter.#isAtomicItem(node) ? node.length : layout.lineLength,
      ];
    }

    if (node.kind === "pair") {
      const valueIndent = ErlangTermPrinter.#mapValueIndent(layout.tagIndent);
      const indent2 = indent + " ".repeat(valueIndent);

      const pieces = [
        {node: node.keyNode, column, indent, lastDepth, width},
        " =>\n",
        indent2,
        {
          node: node.valueNode,
          column: column + valueIndent,
          indent: indent2,
          lastDepth,
          width: 0,
        },
      ];

      return [pieces, layout.lineLength];
    }

    if (node.kind === "field") {
      const [valueColumn, valueIndent, separator, valueWidth] =
        ErlangTermPrinter.#recordIndent(
          node.nameLength,
          column,
          layout,
          indent,
          width + node.nameLength,
        );

      const pieces = [
        node.name + (separator === "" ? " = " : " ="),
        separator,
        {
          node: node.valueNode,
          column: valueColumn,
          indent: valueIndent,
          lastDepth,
          width: valueWidth,
        },
      ];

      return [pieces, layout.lineLength];
    }

    return [[{node, column, indent, lastDepth, width}], layout.lineLength];
  }

  // io_lib_pretty's pp_list/9, and the first item of pp_record/9: items[index] goes first on its
  // line, then the rest.
  static #ppItems(
    items,
    index,
    tail,
    column,
    layout,
    indent,
    lastDepth,
    width,
  ) {
    const [pieces, itemWidth] = ErlangTermPrinter.#ppItem(
      items[index],
      column,
      layout,
      indent,
      ErlangTermPrinter.#lastDepth(items, index, lastDepth),
      width,
    );

    return [
      ...pieces,
      ...ErlangTermPrinter.#ppTail(
        items,
        index + 1,
        tail,
        column,
        column + itemWidth,
        layout,
        indent,
        lastDepth,
        width + itemWidth,
      ),
    ];
  }

  // io_lib_pretty's pp_map/8, which unlike pp_list/9 goes on with the width of the first pair alone.
  static #ppMap(items, column, layout, indent, lastDepth, width) {
    const [pieces, itemWidth] = ErlangTermPrinter.#ppItem(
      items[0],
      column,
      layout,
      indent,
      ErlangTermPrinter.#lastDepth(items, 0, lastDepth),
      width,
    );

    return [
      ...pieces,
      ...ErlangTermPrinter.#ppTail(
        items,
        1,
        null,
        column,
        column + itemWidth,
        layout,
        indent,
        lastDepth,
        itemWidth,
      ),
    ];
  }

  // io_lib_pretty's pp_record/9.
  static #ppRecord(node, column, layout, indent, lastDepth, width) {
    if (node.items.length === 0) {
      return [];
    }

    const [fieldsColumn, fieldsIndent, separator, fieldsWidth] =
      ErlangTermPrinter.#recordIndent(
        node.nameLength + 1,
        column,
        layout,
        indent,
        width,
      );

    return [
      separator,
      ...ErlangTermPrinter.#ppItems(
        node.items,
        0,
        null,
        fieldsColumn,
        layout,
        fieldsIndent,
        lastDepth,
        fieldsWidth,
      ),
    ];
  }

  // io_lib_pretty's pp_tag_tuple/8: a tuple tagged with an atom keeps its second item on the tag's
  // line and lines the rest up under it, unless the tag indent asks for less.
  static #ppTagTuple(node, column, layout, indent, lastDepth, width) {
    const {tagIndent} = layout;
    const tag = node.items[0];
    const tagColumnIndent = tag.length + 2;
    const tagColumn = column + tagColumnIndent;

    if (tagIndent > 0 && tagColumnIndent > tagIndent) {
      return [
        tag.chars,
        ...ErlangTermPrinter.#ppTail(
          node.items,
          1,
          null,
          column + tagIndent,
          tagColumn,
          layout,
          indent + " ".repeat(tagIndent),
          lastDepth,
          width + tag.length,
        ),
      ];
    }

    return [
      tag.chars + ",",
      ...ErlangTermPrinter.#ppItems(
        node.items,
        1,
        null,
        tagColumn,
        layout,
        indent + " ".repeat(tagColumnIndent),
        lastDepth,
        width + tag.length + 1,
      ),
    ];
  }

  // io_lib_pretty's pp_tail/10, pp_pairs_tail/9 and pp_fields_tail/9: each item goes after a comma on
  // the same line when it fits there, else on a new line from startColumn.
  static #ppTail(
    items,
    index,
    tail,
    startColumn,
    column,
    layout,
    indent,
    lastDepth,
    width,
  ) {
    const pieces = [];
    // The text since the last piece, kept as one string, as a piece for each item is slower.
    let text = "";

    for (let i = index; i < items.length; i++) {
      const item = items[i];
      const itemLastDepth = ErlangTermPrinter.#lastDepth(items, i, lastDepth);

      if (
        ErlangTermPrinter.#fitsAfterComma(
          item,
          column,
          layout,
          itemLastDepth,
          width,
        )
      ) {
        text += "," + ErlangTermPrinter.#writeNode(item);
        column += 1 + item.length;
        width += 1 + item.length;
      } else {
        const [itemPieces, itemWidth] = ErlangTermPrinter.#ppItem(
          item,
          startColumn,
          layout,
          indent,
          itemLastDepth,
          0,
        );

        pieces.push(text + ",\n" + indent, ...itemPieces);
        text = "";
        column = startColumn + itemWidth;
        width = itemWidth;
      }
    }

    if (tail === null) {
      pieces.push(text);

      return pieces;
    }

    if (
      ErlangTermPrinter.#fitsAsListTail(tail, column, layout, lastDepth, width)
    ) {
      pieces.push(text + "|" + ErlangTermPrinter.#writeNode(tail));
    } else {
      pieces.push(text + "|\n" + indent, {
        node: tail,
        column: startColumn,
        indent,
        lastDepth: lastDepth + 1,
        width: 0,
      });
    }

    return pieces;
  }

  // io_lib_pretty's print/10.
  static #print(term, column) {
    const node = DeepWalk.fold(
      term,
      ErlangTermPrinter._measureStep,
      ErlangTermPrinter.#measuredChildrenOf,
    );

    const layout = {
      lineLength: ErlangTermPrinter.#LINE_LENGTH,
      maxChars: node.length,
      tagIndent: null,
    };

    if (node.length < layout.lineLength - column) {
      return ErlangTermPrinter.#writeNode(node);
    }

    layout.tagIndent = ErlangTermPrinter.#findTagIndent(node, column, layout);

    return ErlangTermPrinter.#layOut(node, column, layout);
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

  static #quote(codePoints, quote, isUnicode = false) {
    const quoteChar = String.fromCharCode(quote);

    return (
      quoteChar +
      codePoints
        .map((codePoint) =>
          ErlangTermPrinter.#escapeChar(codePoint, quote, isUnicode),
        )
        .join("") +
      quoteChar
    );
  }

  // io_lib_pretty's rec_indent/5: a record's fields, or a field's value, go on the next line when
  // their indent would be over the tag indent.
  static #recordIndent(recordIndent, column, layout, indent, width) {
    const {tagIndent} = layout;
    const isNewLine = tagIndent > 0 && recordIndent > tagIndent;
    const columnIndent = isNewLine ? tagIndent : recordIndent;
    const newIndent = indent + " ".repeat(columnIndent);

    return [
      column + columnIndent,
      newIndent,
      isNewLine ? "\n" + newIndent : "",
      isNewLine ? 0 : width,
    ];
  }

  // io_lib's write_possibly_quoted_atom/2 and quote_atom/2.
  static #writeAtomName(name, isUnicode = false) {
    const codePoints = Array.from(name, (char) => char.codePointAt(0));

    const isBare =
      !ErlangTermPrinter.#RESERVED_WORDS.has(name) &&
      codePoints.length > 0 &&
      ErlangTermPrinter.#isAtomStartChar(codePoints[0]) &&
      codePoints.every(ErlangTermPrinter.#isAtomNameChar);

    return isBare
      ? String.fromCharCode(...codePoints)
      : ErlangTermPrinter.#quote(codePoints, 39, isUnicode);
  }

  static #writeAtomic(term) {
    switch (Type.typeOf(term)) {
      case "anonymous_function":
        return ErlangTermPrinter.writeFun(term);

      case "atom":
        return ErlangTermPrinter.#writeAtomName(Type.atomToString(term));

      case "float":
        return ErlangTermPrinter.#writeFloat(term);

      case "integer":
        return Type.integerToBigInt(term).toString();

      case "pid":
        return ErlangTermPrinter.#writePid(term);

      case "port":
        return ErlangTermPrinter.#writePort(term);

      case "reference":
        return ErlangTermPrinter.#writeReference(term);

      default:
        throw new HologramInterpreterError(
          `can't print a value that isn't a term in Erlang syntax: ${String(term)}`,
        );
    }
  }

  // Writes the module or function name of a capture, in UTF-8 bytes.
  static #writeCaptureName(name) {
    return ErlangTermPrinter.#encodeUtf8(
      ErlangTermPrinter.printNativeAtom(name),
    );
  }

  // Deps: [:erlang.float_to_binary/2]
  static #writeFloat(float) {
    const value = Type.floatToNumber(float);

    // No float term holds Infinity or NaN: JS interop boxes them as native
    // values, and arithmetic and float segments refuse them. This only keeps a
    // value from a runtime bug printable.
    if (!Number.isFinite(value)) {
      return String(value);
    }

    return Bitstring.toText(
      Erlang["float_to_binary/2"](float, Type.list([Type.atom("short")])),
    );
  }

  // Only writes nodes that fit on one line, which are at most a line's length of levels deep, so it
  // can recurse.
  static #writeNode(node) {
    switch (node.kind) {
      case "field":
        return node.name + " = " + ErlangTermPrinter.#writeNode(node.valueNode);

      case "list":
        return (
          "[" +
          node.items.map(ErlangTermPrinter.#writeNode).join(",") +
          (node.tail === null
            ? ""
            : "|" + ErlangTermPrinter.#writeNode(node.tail)) +
          "]"
        );

      case "map":
        return `#{${node.items.map(ErlangTermPrinter.#writeNode).join(",")}}`;

      case "pair":
        return (
          ErlangTermPrinter.#writeNode(node.keyNode) +
          " => " +
          ErlangTermPrinter.#writeNode(node.valueNode)
        );

      case "record":
        return `${node.name}{${node.items.map(ErlangTermPrinter.#writeNode).join(",")}}`;

      case "tuple":
        return `{${node.items.map(ErlangTermPrinter.#writeNode).join(",")}}`;

      default:
        return node.chars;
    }
  }

  static #writePid(pid) {
    const [id, serial, creation] = pid.segments;

    const localIncarnationId = NodeTable.getLocalIncarnationId(
      pid.node,
      creation,
    );

    return `<${localIncarnationId}.${id}.${serial}>`;
  }

  static #writePort(port) {
    const [id, creation] = port.segments;

    const localIncarnationId = NodeTable.getLocalIncarnationId(
      port.node,
      creation,
    );

    return `#Port<${localIncarnationId}.${id}>`;
  }

  static #writeReference(ref) {
    const localIncarnationId = NodeTable.getLocalIncarnationId(
      ref.node,
      ref.creation,
    );

    return `#Ref<${localIncarnationId}.${ref.idWords.toReversed().join(".")}>`;
  }
}
