"use strict";

import Bitstring from "./bitstring.mjs";
import Interpreter from "./interpreter.mjs";
import Type from "./type.mjs";

// The modes of an entry of format() and #fits(). FLAT prints breaks as their texts, BREAK as new
// lines. Only #fits() has the next two: FLAT_NO_BREAK is flat with nothing in it allowed to break,
// and BREAK_NO_FLAT breaks with nothing in it allowed to be flat. The others stand for what isn't a
// document: GROUP_OVER is the end of a group in format(), TAIL the end of a group in #fits(), with
// the flag to go back to in place of a document, and WIDTH the end of a document without a limit,
// with the width to go back to. The modes of documents come first, so that one comparison tells
// them from the others.
const FLAT = 0;
const BREAK = 1;
const FLAT_NO_BREAK = 2;
const BREAK_NO_FLAT = 3;
const GROUP_OVER = 4;
const TAIL = 5;
const WIDTH = 6;

// The tags is_doc/1 takes. There is no document with the tag :doc_cons, as Elixir makes list cells.
const TUPLE_TAGS = new Set([
  "doc_break",
  "doc_collapse",
  "doc_color",
  "doc_cons",
  "doc_fits",
  "doc_force",
  "doc_group",
  "doc_limit",
  "doc_nest",
  "doc_string",
]);

// Builds and prints the documents of Inspect.Algebra. The documents are the same terms as Elixir's:
//
// - the empty document is an empty list
// - a text is a binary
// - a text with a length of its own is {:doc_string, text, length}
// - two documents after each other are an improper list cell
// - a new line is :doc_line
// - a break is {:doc_break, text, :flex | :strict}
// - a nested document is {:doc_nest, doc, indent | :cursor | :reset, :always | :break}
// - a group is {:doc_group, doc, :normal | :optimistic | :pessimistic | :inherit}
// - a document whose next break fits is {:doc_fits, doc, :enabled | :disabled}
// - a document that never fits is {:doc_force, doc}
// - a document with a width of its own is {:doc_limit, doc, width}
// - a colored document is {:doc_color, doc, color}
// - {:doc_collapse, max} collapses the new lines and spaces after it
//
// A tuple made by hand can have a field of a wrong type, like {:doc_break, 42, :flex}. What it gives
// is undefined here, as no function of Inspect.Algebra makes one and the server's errors for them
// come from many places.
//
// Documents nest as deep as the terms they print, so nothing here recurses into them.
export default class InspectAlgebra {
  // The mode is "flex" or "strict".
  static breakDoc(text, mode) {
    return Type.tuple([
      Type.atom("doc_break"),
      Type.bitstring(text),
      Type.atom(mode),
    ]);
  }

  // Returns the document in the color the options give for the key, or the document itself when they
  // give none. The key and the syntax_colors option are boxed.
  // Based on color_doc/3
  static colorDoc(doc, colorKey, syntaxColors) {
    const color = Interpreter.keywordGet(syntaxColors, colorKey, Type.nil());

    if (Type.isFalsy(color)) return doc;

    const reset = Type.atom("reset");
    const colorAfter = Interpreter.keywordGet(syntaxColors, reset, reset);

    return InspectAlgebra.concat(
      escapedDoc(doc, color),
      escapedDoc(InspectAlgebra.empty(), colorAfter),
    );
  }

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
  // Unlike in formatToIodata(), the document isn't checked: it comes from the runtime's own code, and
  // the check is a measurable part of inspecting a small term.
  static format(doc, width) {
    const pieces = InspectAlgebra.#formatToPieces(doc, width);

    return pieces.length === 1 ? pieces[0] : pieces.join("");
  }

  // Returns what Inspect.Algebra.format/2 does: a binary, or a list of binaries for a document with
  // collapses.
  static formatToIodata(doc, width) {
    if (!InspectAlgebra.isDoc(doc)) raiseNoFormatClause(doc, width);

    const binaries = InspectAlgebra.#formatToPieces(doc, width).map(
      pieceToBinary,
    );

    return binaries.length === 1 ? binaries[0] : Type.list(binaries);
  }

  // Puts a strict break between the documents: it becomes a new line whenever the group it's in
  // doesn't fit in the line.
  static glue(left, breakText, right) {
    return InspectAlgebra.#join(left, breakText, "strict", right);
  }

  static group(doc) {
    return Type.tuple([Type.atom("doc_group"), doc, Type.atom("normal")]);
  }

  // Whether the term passes for a document at the top.
  // Based on is_doc/1
  static isDoc(term) {
    if (Type.isList(term) || Type.isBinary(term)) return true;

    return Type.isTuple(term)
      ? TUPLE_TAGS.has(tagOf(term))
      : tagOf(term) === "doc_line";
  }

  // Whether the document is made only of texts.
  // Based on simple?/1
  static isSimple(doc) {
    const docs = [doc];

    while (docs.length > 0) {
      const next = docs.pop();

      if (Type.isBinary(next)) continue;

      if (Type.isList(next)) {
        if (!Type.isEmptyList(next)) {
          docs.push(Type.listTail(next), Type.listHead(next));
        }

        continue;
      }

      switch (tagOf(next)) {
        case "doc_color":
          if (Type.tupleSize(next) !== 3) return false;

          docs.push(Type.tupleGet(next, 1));
          break;

        case "doc_string":
          if (Type.tupleSize(next) !== 3) return false;

          break;

        default:
          return false;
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

      if (mode >= GROUP_OVER) {
        // The group didn't fit, so something in it already broke
        if (mode === GROUP_OVER) return hasBreak;

        if (mode === TAIL) {
          hasBreak = doc;
        } else {
          maxColumn = doc;
        }

        continue;
      }

      // Tuples go first, as the other checks are slow for an array
      if (!Type.isTuple(doc)) {
        if (Type.isList(doc)) {
          entries = pushCell(doc, indent, mode, next);
          continue;
        }

        if (Type.isBinary(doc)) {
          column += byteCount(textOf(doc));
          continue;
        }
      }

      const isBreaking = mode === BREAK || mode === BREAK_NO_FLAT;

      switch (tagOf(doc)) {
        case "doc_break":
          checkSize(doc, 3, "fits?");
          if (isBreaking) return true;

          column += byteCount(textOf(Type.tupleGet(doc, 1)));
          hasBreak = true;
          break;

        case "doc_group": {
          checkSize(doc, 3, "fits?");
          const nested = Type.tupleGet(doc, 1);
          const groupMode = Type.atomToString(Type.tupleGet(doc, 2));

          if (mode === FLAT_NO_BREAK || groupMode === "pessimistic") {
            entries = {indent, mode: FLAT_NO_BREAK, doc: nested, next};
          } else if (groupMode === "optimistic") {
            entries = {indent, mode: BREAK_NO_FLAT, doc: nested, next};
          } else {
            entries = {
              indent,
              mode: mode === BREAK ? FLAT : mode,
              doc: nested,
              next: {indent, mode: TAIL, doc: hasBreak, next},
            };
          }

          break;
        }

        // A :break nest is left out in every mode, as in Elixir
        case "doc_nest": {
          checkSize(doc, 4, "fits?");
          const isNested = Type.atomToString(Type.tupleGet(doc, 3)) !== "break";

          entries = {
            indent: isNested
              ? applyNesting(indent, column, Type.tupleGet(doc, 2))
              : indent,
            mode,
            doc: Type.tupleGet(doc, 1),
            next,
          };

          break;
        }

        case "doc_string":
          checkSize(doc, 3, "fits?");
          column += Type.integerToNumber(Type.tupleGet(doc, 2));
          break;

        case "doc_color":
          checkSize(doc, 3, "fits?");
          entries = {indent, mode, doc: Type.tupleGet(doc, 1), next};
          break;

        case "doc_line":
          if (Type.isTuple(doc)) raiseNoClause("fits?");
          if (isBreaking) return true;

          column = indent;
          hasBreak = false;
          break;

        case "doc_collapse":
          checkSize(doc, 2, "fits?");
          column = indent;
          break;

        case "doc_force":
          checkSize(doc, 2, "fits?");
          if (mode !== BREAK_NO_FLAT) return false;

          entries = {indent, mode, doc: Type.tupleGet(doc, 1), next};
          break;

        case "doc_fits": {
          checkSize(doc, 3, "fits?");
          const nested = Type.tupleGet(doc, 1);
          const fitsMode = Type.atomToString(Type.tupleGet(doc, 2));

          if (mode === FLAT_NO_BREAK || fitsMode === "disabled") {
            entries = {indent, mode: FLAT_NO_BREAK, doc: nested, next};
          } else if (fitsMode === "enabled") {
            entries = {indent, mode: BREAK_NO_FLAT, doc: nested, next};
          } else {
            raiseNoClause("fits?");
          }

          break;
        }

        case "doc_limit": {
          checkSize(doc, 3, "fits?");
          const limit = toMaxColumn(Type.tupleGet(doc, 2));

          entries = pushLimited(doc, limit, maxColumn, indent, mode, next);
          maxColumn = limit;
          break;
        }

        default:
          raiseNoClause("fits?");
      }
    }
  }

  static #formatToPieces(doc, width) {
    if (!isWidth(width)) raiseNoFormatClause(doc, width);

    return InspectAlgebra.#layOut(doc, toMaxColumn(width));
  }

  static #join(left, breakText, breakMode, right) {
    const breakDoc = InspectAlgebra.breakDoc(breakText, breakMode);

    return Type.cons(left, Type.cons(breakDoc, right));
  }

  // Returns the text of the document as its pieces, the same ones as in the iodata Elixir returns:
  // one text, or with collapses the text before each of them, its new lines, its spaces and the rest.
  // Based on format/4
  static #layOut(doc, maxColumn) {
    const collapses = [];

    // With no width to compare it with, the column is counted only from the first document that
    // needs it. Until then the text is one line of texts and flat breaks.
    let isCounting = maxColumn !== Infinity;

    let column = 0;
    let entries = {indent: 0, mode: FLAT, doc, next: null};
    let text = "";

    const startCounting = () => {
      if (isCounting) return;

      column = byteCount(text);
      isCounting = true;
    };

    const startLine = (indent) => {
      column = indent;
      text += "\n" + " ".repeat(indent);
    };

    const write = (docText) => {
      if (isCounting) column += byteCount(docText);
      text += docText;
    };

    while (entries !== null) {
      const {indent, mode, doc, next} = entries;
      entries = next;

      if (mode >= GROUP_OVER) {
        if (mode === WIDTH) maxColumn = doc;
        continue;
      }

      // Tuples go first, as the other checks are slow for an array
      if (!Type.isTuple(doc)) {
        if (Type.isList(doc)) {
          entries = pushCell(doc, indent, mode, next);
          continue;
        }

        if (Type.isBinary(doc)) {
          write(textOf(doc));
          continue;
        }
      }

      switch (tagOf(doc)) {
        case "doc_break": {
          checkSize(doc, 3, "format");
          const breakText = textOf(Type.tupleGet(doc, 1));
          const breakMode = Type.atomToString(Type.tupleGet(doc, 2));

          if (breakMode !== "flex" && breakMode !== "strict") {
            raiseNoClause("format");
          }

          const isFlat =
            mode === FLAT ||
            (breakMode === "flex" &&
              (maxColumn === Infinity ||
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
          checkSize(doc, 3, "format");
          const nested = Type.tupleGet(doc, 1);
          const groupMode = Type.atomToString(Type.tupleGet(doc, 2));

          if (mode === BREAK && groupMode === "inherit") {
            entries = {indent, mode, doc: nested, next};
            break;
          }

          // An optimistic group in a flat one has to fit with what comes after it
          const isFlat =
            maxColumn === Infinity ||
            InspectAlgebra.#fits(maxColumn, column, false, {
              indent,
              mode: FLAT,
              doc: nested,
              next: mode === FLAT && groupMode === "optimistic" ? next : null,
            });

          entries = {
            indent,
            mode: isFlat ? FLAT : BREAK,
            doc: nested,
            next: {indent, mode: GROUP_OVER, doc: null, next},
          };

          break;
        }

        case "doc_nest": {
          checkSize(doc, 4, "format");
          const nesting = Type.tupleGet(doc, 2);
          const nestMode = Type.atomToString(Type.tupleGet(doc, 3));

          const isNested =
            nestMode === "always" || (nestMode === "break" && mode === BREAK);

          // Only :cursor reads the column
          if (Type.isAtom(nesting)) startCounting();

          entries = {
            indent: isNested ? applyNesting(indent, column, nesting) : indent,
            mode,
            doc: Type.tupleGet(doc, 1),
            next,
          };

          break;
        }

        case "doc_string":
          checkSize(doc, 3, "format");
          startCounting();
          column += Type.integerToNumber(Type.tupleGet(doc, 2));
          text += textOf(Type.tupleGet(doc, 1));
          break;

        case "doc_color":
          checkSize(doc, 3, "format");
          startCounting();
          text += textOf(Type.tupleGet(doc, 2));
          entries = {indent, mode, doc: Type.tupleGet(doc, 1), next};
          break;

        case "doc_line":
          if (Type.isTuple(doc)) raiseNoClause("format");

          startCounting();
          startLine(indent);
          break;

        case "doc_collapse":
          checkSize(doc, 2, "format");
          startCounting();
          collapses.push({
            indent,
            maxNewLineCount: Type.integerToNumber(Type.tupleGet(doc, 1)),
            textBefore: text,
          });

          column = indent;
          text = "";
          break;

        case "doc_fits":
          checkSize(doc, 3, "format");
          entries = {indent, mode, doc: Type.tupleGet(doc, 1), next};
          break;

        case "doc_force":
          checkSize(doc, 2, "format");
          entries = {indent, mode, doc: Type.tupleGet(doc, 1), next};
          break;

        case "doc_limit": {
          checkSize(doc, 3, "format");
          startCounting();

          const limit = toMaxColumn(Type.tupleGet(doc, 2));

          entries = pushLimited(doc, limit, maxColumn, indent, mode, next);
          maxColumn = limit;
          break;
        }

        default:
          raiseNoClause("format");
      }
    }

    return resolveCollapses(collapses, text);
  }
}

// Returns the indent of a nested document.
// Based on apply_nesting/3
function applyNesting(indent, column, nesting) {
  if (!Type.isAtom(nesting)) return indent + Type.integerToNumber(nesting);

  return Type.atomToString(nesting) === "cursor" ? column : 0;
}

// Widths are counted in UTF-8 bytes, as in Elixir. They're counted from the UTF-16 units, so that
// no text is encoded only to know its length: each half of a surrogate pair stands for 2 bytes of 4,
// and an escaped byte (see escapedTextOf()) for 1.
function byteCount(text) {
  let count = text.length;

  for (let i = 0; i < text.length; ++i) {
    const unit = text.charCodeAt(i);

    if (unit >= 0x80 && !isEscapedByte(text, i)) {
      count += unit < 0x800 || (unit >= 0xd800 && unit <= 0xdfff) ? 1 : 2;
    }
  }

  return count;
}

// Raises when a term has the tag of a document but not its size: a tuple with other elements, or the
// tag alone, as an atom.
function checkSize(doc, size, functionName) {
  if (Type.tupleSize(doc) !== size) raiseNoClause(functionName);
}

// Returns the document with the escape codes of the color, which is ANSI data, before it. Their port
// is only in bundles with code that can pass syntax_colors (see Hologram.Compiler.FixedOptions). A
// missing function reads as one that isn't ported yet, hence the check for an own property.
// Based on ansi/1 and doc_color/2
// Deps: [:io._format_ansi_fragment/1]
function escapedDoc(doc, color) {
  const ioModule = globalThis.Erlang_Io ?? {};
  const port = "_format_ansi_fragment/1";

  if (!Object.hasOwn(ioModule, port)) {
    Interpreter.raiseMissingFunctionError(
      Type.atom("io"),
      "_format_ansi_fragment",
      1,
      "inspect got the :syntax_colors option, but the code that makes the colors isn't in the browser, " +
        "because the compiler found no client code that passes the option. " +
        "Name the option in the code that runs in the browser, like in inspect(term, syntax_colors: colors).",
    );
  }

  return Type.tuple([Type.atom("doc_color"), doc, ioModule[port](color)]);
}

// Returns the text of a binary that isn't valid UTF-8, with each of its bytes from 0x80 up escaped as
// a lone high surrogate, which no valid text has.
function escapedTextOf(binary) {
  return Array.from(Bitstring.toBytes(binary), (byte) =>
    String.fromCharCode(byte < 0x80 ? byte : 0xd800 + byte),
  ).join("");
}

// Whether the unit at the index is a byte escaped by escapedTextOf().
function isEscapedByte(text, index) {
  const unit = text.charCodeAt(index);
  if (unit < 0xd880 || unit > 0xd8ff) return false;

  const nextUnit = text.charCodeAt(index + 1);

  // Any other high surrogate is followed by a low one. NaN at the end of the text.
  return !(nextUnit >= 0xdc00 && nextUnit <= 0xdfff);
}

// Based on is_width/1
function isWidth(term) {
  return Type.isAtom(term)
    ? Type.atomToString(term) === "infinity"
    : Type.isInteger(term) && term >= 0;
}

// Returns the binary of a piece of the text, with the bytes escaped by escapedTextOf() put back.
function pieceToBinary(piece) {
  if (piece.isWellFormed()) return Bitstring.fromWellFormedText(piece);

  const runs = [];
  let start = 0;

  for (let i = 0; i < piece.length; ++i) {
    if (!isEscapedByte(piece, i)) continue;

    if (start < i) runs.push(piece.slice(start, i));
    runs.push([piece.charCodeAt(i) - 0xd800]);
    start = i + 1;
  }

  if (start < piece.length) runs.push(piece.slice(start));

  return Bitstring.fromUtf8Runs(runs);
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

// Puts the document of a limit before the entries. A document without a limit is flat, and the width
// comes back after it.
function pushLimited(doc, limit, maxColumn, indent, mode, next) {
  const nested = Type.tupleGet(doc, 1);

  return limit === Infinity && maxColumn !== Infinity
    ? {
        indent,
        mode: FLAT,
        doc: nested,
        next: {indent, mode: WIDTH, doc: maxColumn, next},
      }
    : {indent, mode, doc: nested, next};
}

// Raises the error of format/4 or fits?/4 for what isn't a document. It has no args, as they would be
// the server's internal state.
function raiseNoClause(functionName) {
  Interpreter.raiseFunctionClauseError("Inspect.Algebra", functionName, 4);
}

// Raises the error of format/2 for what isn't a document or a width.
function raiseNoFormatClause(doc, width) {
  Interpreter.raiseFunctionClauseError("Inspect.Algebra", "format", 2, [
    doc,
    width,
  ]);
}

// Returns the pieces of the text, where text is what comes after the last collapse. A collapse takes
// the new lines, and the spaces after each of them, up to the first piece that starts with something
// else. The new lines and spaces of a later collapse are pieces of their own, so the collapses are
// resolved from the last one.
// Based on collapse/4
function resolveCollapses(collapses, text) {
  if (collapses.length === 0) return [text];

  // From the last piece to the first
  const pieces = [text];

  for (let i = collapses.length - 1; i >= 0; --i) {
    const {indent, maxNewLineCount, textBefore} = collapses[i];
    let newLineCount = 0;

    while (pieces.length > 0) {
      const piece = pieces.pop();
      let start = 0;

      while (piece[start] === "\n") {
        ++newLineCount;
        ++start;
        while (piece[start] === " ") ++start;
      }

      if (start < piece.length) {
        pieces.push(piece.slice(start));
        break;
      }
    }

    pieces.push(
      " ".repeat(indent),
      "\n".repeat(Math.min(maxNewLineCount, newLineCount)),
      textBefore,
    );
  }

  return pieces.reverse();
}

// Returns the tag of a tuple or the text of an atom, or undefined when there is none. The first
// element isn't checked, as only an atom gives a text and this runs for each tuple. It's undefined in
// an empty tuple, and reading it is faster than asking for the size first.
function tagOf(term) {
  if (!Type.isTuple(term)) {
    return Type.isAtom(term) ? Type.atomToString(term) : undefined;
  }

  const tag = Type.tupleGet(term, 0);

  return tag === undefined ? undefined : Type.atomToString(tag);
}

// Returns the text of a binary. Only a document made by hand has one that isn't valid UTF-8. That
// case has a function of its own, as it makes this one, which runs for each text, faster.
function textOf(binary) {
  const text = Bitstring.toText(binary);

  return text === false ? escapedTextOf(binary) : text;
}

// Returns the width as a JS number, where only the boxed :infinity is Infinity. A larger integer than
// a JS number can hold is capped, as it would become Infinity too.
function toMaxColumn(width) {
  return Type.isAtom(width)
    ? Infinity
    : Math.min(Type.integerToNumber(width), Number.MAX_VALUE);
}
