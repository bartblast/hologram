"use strict";

import Bitstring from "./bitstring.mjs";
import Interpreter from "./interpreter.mjs";
import Type from "./type.mjs";

// The modes of an entry of format() and #fits(). FLAT prints breaks as their texts, BREAK as new
// lines. The other two stand for what isn't a document: GROUP_OVER is the end of a group in
// format(), and TAIL the end of a group in #fits(), with the flag to go back to in place of a
// document.
const FLAT = 0;
const BREAK = 1;
const GROUP_OVER = 2;
const TAIL = 3;

// Builds and prints the documents of Inspect.Algebra that the terms with no Inspect implementation
// of their own need. The documents are the same terms as Elixir's:
//
// - the empty document is an empty list
// - a text is a binary
// - two documents after each other are an improper list cell
// - a break is {:doc_break, text, :flex | :strict}
// - a nested document is {:doc_nest, doc, indent, :always}
// - a group is {:doc_group, doc, :normal}
//
// Documents nest as deep as the terms they print, so nothing here recurses into them.
export default class InspectAlgebra {
  static concat(left, right) {
    return Type.cons(left, right);
  }

  static empty() {
    return Type.list();
  }

  // Like glue(), but the break becomes a new line only when what follows doesn't fit in the line.
  static flexGlue(left, breakText, right) {
    return InspectAlgebra.#join(left, breakText, "flex", right);
  }

  // Returns the text of the document. The width is boxed: :infinity or a non-negative integer.
  static format(doc, width) {
    const isInfinity =
      Type.isAtom(width) && Type.atomToString(width) === "infinity";

    if (
      !isInfinity &&
      !(Type.isInteger(width) && Type.integerToBigInt(width) >= 0n)
    ) {
      Interpreter.raiseFunctionClauseError("Inspect.Algebra", "format", 2, [
        doc,
        width,
      ]);
    }

    const maxColumn = isInfinity ? Infinity : Number(width);

    let column = 0;
    let entries = {indent: 0, mode: FLAT, doc, next: null};
    let text = "";

    const startLine = (indent) => {
      column = indent;
      text += "\n" + " ".repeat(indent);
    };

    const write = (docText) => {
      // The column matters only when there's a width to compare it with
      if (!isInfinity) column += byteCount(docText);
      text += docText;
    };

    while (entries !== null) {
      const {indent, mode, doc, next} = entries;
      entries = next;

      if (mode === GROUP_OVER) continue;

      if (Type.isBitstring(doc)) {
        write(Bitstring.toText(doc));
        continue;
      }

      if (Type.isList(doc)) {
        entries = pushCell(doc, indent, mode, next);
        continue;
      }

      switch (Type.atomToString(Type.tupleGet(doc, 0))) {
        case "doc_break": {
          const breakText = Bitstring.toText(Type.tupleGet(doc, 1));

          const isFlat =
            mode === FLAT ||
            (Type.atomToString(Type.tupleGet(doc, 2)) === "flex" &&
              (isInfinity ||
                InspectAlgebra.#fits(
                  maxColumn,
                  column + byteCount(breakText),
                  true,
                  next,
                )));

          if (isFlat) {
            write(breakText);
          } else {
            startLine(indent);
          }

          break;
        }

        case "doc_group": {
          const nested = Type.tupleGet(doc, 1);

          const isFlat =
            isInfinity ||
            InspectAlgebra.#fits(maxColumn, column, false, {
              indent,
              mode: FLAT,
              doc: nested,
              next: null,
            });

          entries = {
            indent,
            mode: isFlat ? FLAT : BREAK,
            doc: nested,
            next: {indent, mode: GROUP_OVER, doc: null, next},
          };

          break;
        }

        case "doc_nest":
          entries = {
            indent: indent + Number(Type.tupleGet(doc, 2)),
            mode,
            doc: Type.tupleGet(doc, 1),
            next,
          };
      }
    }

    return text;
  }

  // Puts a strict break between the documents: it becomes a new line whenever the group it's in
  // doesn't fit in the line.
  static glue(left, breakText, right) {
    return InspectAlgebra.#join(left, breakText, "strict", right);
  }

  static group(doc) {
    return Type.tuple([Type.atom("doc_group"), doc, Type.atom("normal")]);
  }

  // Whether the document is made only of texts.
  // Based on simple?/1
  static isSimple(doc) {
    const docs = [doc];

    while (docs.length > 0) {
      const next = docs.pop();

      if (Type.isTuple(next)) return false;

      if (Type.isList(next) && !Type.isEmptyList(next)) {
        docs.push(Type.listTail(next), Type.listHead(next));
      }
    }

    return true;
  }

  static nest(doc, indent) {
    return Type.tuple([
      Type.atom("doc_nest"),
      doc,
      Type.integer(indent),
      Type.atom("always"),
    ]);
  }

  // Whether the entries fit in the line. A line without breaks has no other way to print, so it
  // fits whatever its length: hasBreak says whether there was one.
  // Based on fits?/4
  static #fits(maxColumn, column, hasBreak, entries) {
    while (true) {
      if (column > maxColumn && hasBreak) return false;
      if (entries === null) return true;

      const {indent, mode, doc, next} = entries;
      entries = next;

      if (mode === TAIL) {
        hasBreak = doc;
        continue;
      }

      // The group didn't fit, so something in it already broke
      if (mode === GROUP_OVER) return hasBreak;

      if (Type.isBitstring(doc)) {
        column += byteCount(Bitstring.toText(doc));
        continue;
      }

      if (Type.isList(doc)) {
        entries = pushCell(doc, indent, mode, next);
        continue;
      }

      switch (Type.atomToString(Type.tupleGet(doc, 0))) {
        case "doc_break":
          if (mode === BREAK) return true;

          column += byteCount(Bitstring.toText(Type.tupleGet(doc, 1)));
          hasBreak = true;
          break;

        case "doc_group":
          entries = {
            indent,
            mode: FLAT,
            doc: Type.tupleGet(doc, 1),
            next: {indent, mode: TAIL, doc: hasBreak, next},
          };

          break;

        // The indent is left alone, as only a new line reads it and none is printed here
        case "doc_nest":
          entries = {indent, mode, doc: Type.tupleGet(doc, 1), next};
      }
    }
  }

  static #join(left, breakText, breakMode, right) {
    const breakDoc = Type.tuple([
      Type.atom("doc_break"),
      Type.bitstring(breakText),
      Type.atom(breakMode),
    ]);

    return Type.cons(left, Type.cons(breakDoc, right));
  }
}

// Widths are counted in UTF-8 bytes, as in Elixir. They're counted from the UTF-16 units, so that
// no text is encoded only to know its length: each half of a surrogate pair stands for 2 bytes of 4.
function byteCount(text) {
  let count = text.length;

  for (let i = 0; i < text.length; ++i) {
    const unit = text.charCodeAt(i);

    if (unit >= 0x80) {
      count += unit < 0x800 || (unit >= 0xd800 && unit <= 0xdfff) ? 1 : 2;
    }
  }

  return count;
}

// Puts the two documents of a cell before the entries, or nothing for the empty document.
function pushCell(doc, indent, mode, next) {
  if (Type.isEmptyList(doc)) return next;

  return {
    indent,
    mode,
    doc: Type.listHead(doc),
    next: {indent, mode, doc: Type.listTail(doc), next},
  };
}
