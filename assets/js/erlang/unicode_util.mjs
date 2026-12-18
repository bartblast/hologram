"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Unicode_Util = {
  // Start _is_cp/1
  "_is_cp/1": (value) => {
    if (!Type.isInteger(value)) {
      return false;
    }

    const codepoint = Type.integerToNumber(value);

    return codepoint >= 0 && codepoint <= 0x10ffff;
  },
  // End _is_cp/1
  // Deps: []

  // Start cp/1
  "cp/1": (string) => {
    const isCP = Erlang_Unicode_Util["_is_cp/1"];

    // The server's first clause: a list that starts with a code point is returned as it is
    if (
      Type.isList(string) &&
      !Type.isEmptyList(string) &&
      isCP(Type.listHead(string))
    ) {
      return string;
    }

    // A port of the server's cp/1 and its helpers, clause for clause, as one loop that doesn't
    // recurse, since char data can nest deeper than the JS stack allows. fun is the server's
    // function the loop is in: cp, cpl, cpl_cont (cpl_cont2 and cpl_cont3 at levels 2 and 3) or
    // cpl_1_cont (likewise), and rest is its second argument, the char data that follows the term.
    // The server puts at most three code points in front of the result of a tail call, kept in
    // codePoints until the loop ends.
    const codePoints = [];
    let fun = "cp";
    let level = 1;
    let rest = null;
    let term = string;
    let result = null;

    while (result === null) {
      const isList = Type.isList(term);

      if (isList && !Type.isEmptyList(term)) {
        const head = Type.listHead(term);
        const tail = Type.listTail(term);
        const isLast = Type.isEmptyList(tail);

        if (fun === "cp" || fun === "cpl") {
          if (isCP(head)) {
            if (fun === "cp") {
              result = term;
            } else {
              codePoints.push(head);
              fun = isLast ? "cpl_1_cont" : "cpl_cont";
              term = isLast ? rest : tail;
            }
          } else if (isLast) {
            term = head;
          } else {
            rest = fun === "cp" ? tail : Type.cons(tail, rest);
            fun = "cpl";
            term = head;
          }
        } else if (Type.isInteger(head)) {
          if (level < 3) {
            codePoints.push(head);
            ++level;
            term = tail;
          } else if (fun === "cpl_1_cont") {
            result = term;
          } else {
            result = Type.cons(head, isLast ? rest : Type.cons(tail, rest));
          }
        } else if (isLast) {
          term = head;
        } else {
          rest = fun === "cpl_cont" ? Type.cons(tail, rest) : tail;
          fun = "cpl_cont";
          term = head;
        }
      } else if (isList) {
        if (fun === "cp") {
          result = term;
        } else if (fun === "cpl") {
          fun = "cp";
          term = rest;
        } else if (fun === "cpl_cont") {
          fun = "cpl_1_cont";
          term = rest;
        } else {
          result = term;
        }
      } else if (fun === "cpl_cont") {
        result = Type.cons(term, rest);
      } else if (fun === "cpl_1_cont") {
        result = term;
      } else if (Type.isBinary(term)) {
        // The text is cached on the binary, so reading it is quicker than a match. A binary
        // that isn't valid UTF-8 as a whole is matched, as it may still start with a code point,
        // and so is text that starts with a lone surrogate, which its bytes hold as U+FFFD.
        const text = Bitstring.toText(term);
        const textCodePoint =
          text === false || text === "" ? null : text.codePointAt(0);

        let codePoint = null;
        let binaryRest = null;

        if (
          textCodePoint === null ||
          (textCodePoint >= 0xd800 && textCodePoint <= 0xdfff)
        ) {
          const context = Bitstring.startMatch(term);
          codePoint = Bitstring.matchUtf8(context);

          if (codePoint !== null) {
            binaryRest = Bitstring.matchTail(context);

            // The rest still holds the bytes that made the binary invalid, so the next call
            // doesn't decode it all again to find out
            if (text === false) Bitstring.markNotText(binaryRest);
          }
        } else {
          codePoint = Type.integer(textCodePoint);

          binaryRest = Bitstring.fromText(
            text.slice(textCodePoint > 0xffff ? 2 : 1),
          );
        }

        if (codePoint !== null) {
          result =
            fun === "cp"
              ? Type.cons(codePoint, binaryRest)
              : Type.cons(codePoint, Type.cons(binaryRest, rest));
        } else if (text === false) {
          result = Type.tuple([
            Type.atom("error"),
            fun === "cp" ? term : Type.cons(term, rest),
          ]);
        } else if (fun === "cp") {
          result = Type.list();
        } else {
          fun = "cp";
          term = rest;
        }
      } else if (fun === "cp") {
        // Also a bitstring that isn't a binary
        Interpreter.raiseFunctionClauseError("unicode_util", "cp", 1, [term]);
      } else {
        Interpreter.raiseFunctionClauseError("unicode_util", "cpl", 2, [
          term,
          rest,
        ]);
      }
    }

    for (let i = codePoints.length - 1; i >= 0; --i) {
      result = Type.cons(codePoints[i], result);
    }

    return result;
  },
  // End cp/1
  // Deps: [:unicode_util._is_cp/1]

  // Start gc/1
  "gc/1": (arg) => {
    const segmenter = ERTS.graphemeSegmenter;

    const firstSegment = (text) => {
      const iterator = segmenter.segment(text)[Symbol.iterator]();
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const {done, value} = iterator.next();

      return done ? "" : value.segment;
    };

    const buildCluster = (codepoints) => {
      if (codepoints.length === 1) return Type.integer(codepoints[0]);

      return Type.list(codepoints.map((cp) => Type.integer(cp)));
    };

    const prependCodepointToRest = (codepoint, rest) => {
      if (Type.isBitstring(rest)) {
        return Type.improperList([Type.integer(codepoint), rest]);
      }

      if (!Type.isList(rest)) return rest;

      return Type.cons(Type.integer(codepoint), rest);
    };

    // Whether the first code point of the char data joins the grapheme in the text.
    // Char data that holds no more code points or isn't valid ends the grapheme.
    const continuesGrapheme = (text, chardata) => {
      let cpResult;

      try {
        cpResult = Erlang_Unicode_Util["cp/1"](chardata);
      } catch (error) {
        if (error instanceof HologramBoxedError) return false;

        throw error;
      }

      if (!Type.isList(cpResult) || Type.isEmptyList(cpResult)) return false;

      const char = String.fromCodePoint(
        Type.integerToNumber(Type.listHead(cpResult)),
      );

      return firstSegment(text + char).length > text.length;
    };

    // Whether the first item of the chardata that isn't an empty list is a binary.
    const startsWithBinary = (chardata) => {
      const pending = [chardata];

      while (pending.length > 0) {
        const item = pending.pop();

        if (!Type.isList(item)) return Type.isBinary(item);

        if (!Type.isEmptyList(item))
          pending.push(Type.listTail(item), Type.listHead(item));
      }

      return false;
    };

    const extractHead = (input) => {
      const cpResult = Erlang_Unicode_Util["cp/1"](input);

      if (Type.isTuple(cpResult)) return {error: cpResult};

      if (Type.isEmptyList(cpResult)) return {empty: true};

      const headCodepoint = Type.integerToNumber(Type.listHead(cpResult));
      const tail = Type.listTail(cpResult);

      return {codepoint: headCodepoint, tail};
    };

    if (Type.isBinary(arg)) {
      const text = Bitstring.toText(arg);

      if (text === false) return Type.tuple([Type.atom("error"), arg]);
      if (text.length === 0) return Type.list();

      const segment = firstSegment(text);

      const clusterCodepoints = Array.from(segment).map((char) =>
        char.codePointAt(0),
      );

      const cluster = buildCluster(clusterCodepoints);
      const restText = text.slice(segment.length);

      return Type.improperList([cluster, Type.bitstring(restText)]);
    }

    if (Type.isList(arg)) {
      if (Type.isEmptyList(arg)) return Type.list();

      // Collect codepoints until we can determine the grapheme boundary.
      // We may need to look ahead one codepoint to know if the current cluster is complete
      // (e.g., to check if the next character is a combining mark).
      const collectedCodepoints = [];
      let collectedText = "";
      let remaining = arg;

      while (true) {
        const {codepoint, tail, error, empty} = extractHead(remaining);

        if (error) return error;

        if (empty) {
          if (collectedCodepoints.length > 0) {
            const cluster = buildCluster(collectedCodepoints);
            return Type.list([cluster]);
          }

          return Type.list();
        }

        collectedText += String.fromCodePoint(codepoint);
        collectedCodepoints.push(codepoint);

        const segment = firstSegment(collectedText);
        const segmentLength = Array.from(segment).length;
        const consumedLength = collectedCodepoints.length;

        // Check if we've reached a definitive boundary
        const tailIsEmptyList = Type.isEmptyList(tail);

        const tailBinaryTextForEmptyCheck = Type.isBinary(tail)
          ? Bitstring.toText(tail)
          : null;

        const tailIsEmptyBinary =
          Type.isBinary(tail) &&
          (tailBinaryTextForEmptyCheck === null ||
            tailBinaryTextForEmptyCheck === false ||
            tailBinaryTextForEmptyCheck.length === 0);

        const tailFirstBinaryText =
          Type.isList(tail) &&
          !Type.isEmptyList(tail) &&
          Type.isBinary(Type.listHead(tail))
            ? Bitstring.toText(Type.listHead(tail))
            : null;

        // An empty binary in front hides the code point that decides whether the
        // grapheme goes on
        const tailStartsWithEmptyBinary =
          tailFirstBinaryText === false ||
          (tailFirstBinaryText === "" &&
            !continuesGrapheme(collectedText, tail));

        // When we've consumed exactly one grapheme and the tail starts with a binary,
        // check if that binary starts with a combining character. If it starts with a
        // non-combining character (base character), we've found a boundary.
        const shouldCheckCombining =
          segmentLength === consumedLength &&
          Type.isList(tail) &&
          !Type.isEmptyList(tail) &&
          Type.isBinary(Type.listHead(tail));

        const tailBinaryTextRaw = shouldCheckCombining
          ? Bitstring.toText(Type.listHead(tail))
          : null;

        const tailBinaryText =
          tailBinaryTextRaw === false ? null : tailBinaryTextRaw;

        const hasValidBinaryText =
          typeof tailBinaryText === "string" && tailBinaryText.length > 0;

        // Test if the next character joins the collected grapheme: if the collected text
        // followed by it segments as just the collected text, it doesn't.
        const nextCharForCombiningCheck = hasValidBinaryText
          ? String.fromCodePoint(tailBinaryText.codePointAt(0))
          : null;

        const tailStartsWithNonCombiningChar =
          nextCharForCombiningCheck !== null &&
          firstSegment(collectedText + nextCharForCombiningCheck) ===
            collectedText;

        const boundaryKnown =
          segmentLength < consumedLength ||
          tailIsEmptyList ||
          tailIsEmptyBinary ||
          tailStartsWithEmptyBinary ||
          tailStartsWithNonCombiningChar;

        // Keep collecting codepoints if boundary not yet determined
        if (!boundaryKnown) {
          remaining = tail;
          continue;
        }

        // We've found the boundary. Check if we overshot (consumed too many codepoints).

        const clusterLength = segmentLength;
        const extraCount = consumedLength - clusterLength;

        let adjustedTail = tail;

        if (extraCount > 0) {
          // A code point read from a binary stays in that binary. One read from a list
          // goes back as an integer, so that a surrogate is kept.
          adjustedTail = startsWithBinary(remaining)
            ? remaining
            : prependCodepointToRest(codepoint, tail);
        }

        const clusterCodepoints = collectedCodepoints.slice(0, clusterLength);

        const cluster = buildCluster(clusterCodepoints);

        if (Type.isBitstring(adjustedTail))
          return Type.improperList([cluster, adjustedTail]);

        if (Type.isList(adjustedTail)) {
          const singleInvalidBinary =
            Type.listLength(adjustedTail) === 1 &&
            Type.isBinary(Type.listHead(adjustedTail)) &&
            Bitstring.toText(Type.listHead(adjustedTail)) === false;

          if (singleInvalidBinary)
            return Type.cons(cluster, Type.listHead(adjustedTail));

          return Type.cons(cluster, adjustedTail);
        }

        return Type.list([cluster]);
      }
    }

    return Erlang_Unicode_Util["cp/1"](arg);
  },
  // End gc/1
  // Deps: [:unicode_util.cp/1]
};

export default Erlang_Unicode_Util;
