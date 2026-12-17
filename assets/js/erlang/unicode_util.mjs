"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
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

  // Start _merge_lcr/2
  "_merge_lcr/2": (binary, restList) => {
    // Combine an invalid binary with a rest list for error reporting
    // If rest list is empty or not a list, return just the binary
    if (!Type.isList(restList) || Type.isEmptyList(restList)) {
      return binary;
    }

    // Prepend binary to rest list elements
    return Type.list([binary, ...Type.listToArray(restList)]);
  },
  // End _merge_lcr/2
  // Deps: []

  // Start cp/1
  "cp/1": (string) => {
    const isCP = Erlang_Unicode_Util["_is_cp/1"];

    let term = string;

    // The most common char data is done before the walk below is set up: a list
    // that already starts with a code point, a binary, or either in lists of one
    // item
    while (Type.isList(term)) {
      if (Type.isEmptyList(term) || isCP(Type.listHead(term))) {
        return term;
      }

      if (!Type.isEmptyList(Type.listTail(term))) {
        break;
      }

      term = Type.listHead(term);
    }

    // Gives null for an empty binary and false for invalid UTF-8
    const splitBinary = (binary) => {
      const text = Bitstring.toText(binary);

      if (text === false) {
        return false;
      }

      if (text.length === 0) {
        return null;
      }

      // Calculate character length in UTF-16 code units (surrogate pairs are 2 units)
      const codePoint = text.codePointAt(0);
      const charLength = codePoint > 0xffff ? 2 : 1;

      return {
        codePoint: Type.integer(codePoint),
        rest: Bitstring.fromText(text.slice(charLength)),
      };
    };

    const readBinary = (binary) => {
      const split = splitBinary(binary);

      if (split === null) {
        return Type.list();
      }

      return split === false
        ? Type.tuple([Type.atom("error"), binary])
        : Type.cons(split.codePoint, split.rest);
    };

    if (Type.isBinary(term)) {
      return readBinary(term);
    }

    const itemsOf = (term) =>
      Type.isList(term) ? Type.listToArray(term) : [term];

    const prepend = (items, tail) => {
      let result = tail;

      for (let i = items.length - 1; i >= 0; --i) {
        result = Type.cons(items[i], result);
      }

      return result;
    };

    const walk = (string) => {
      // What's left to do with the result, the innermost last: code points to put
      // in front of it, or an improper list whose tail goes behind it. The walk
      // doesn't recurse, as char data can nest deeper than the JS stack allows.
      const pending = [];

      // The server's function the walk is in. The cpl and cpl_cont clauses also
      // have a rest, the non-empty proper list that follows the term.
      let clause = "cp";
      let rest = null;
      let term = string;

      while (true) {
        let result;

        if (clause === "cp") {
          if (Type.isList(term)) {
            if (Type.isEmptyList(term) || isCP(Type.listHead(term))) {
              result = term;
            } else {
              const head = Type.listHead(term);
              const tail = Type.listTail(term);

              // [List]
              if (Type.isEmptyList(tail)) {
                term = head;
                continue;
              }

              // [List|R] - proper list
              if (Type.isProperList(term)) {
                clause = "cpl";
                rest = tail;
                term = head;
                continue;
              }

              // [List|R] - improper list
              if (Type.isList(head)) {
                pending.push({codePoints: null, improperList: term});
                term = head;
                continue;
              }

              if (!Type.isBinary(head)) {
                Interpreter.raiseFunctionClauseError("unicode_util", "cpl", 2, [
                  head,
                  tail,
                ]);
              }

              const split = splitBinary(head);

              if (split === null) {
                term = tail;
                continue;
              }

              // The server reports the whole list, not just the binary
              result =
                split === false
                  ? Type.tuple([Type.atom("error"), term])
                  : prepend([split.codePoint, split.rest], tail);
            }
          } else if (Type.isBinary(term)) {
            result = readBinary(term);
          } else {
            Interpreter.raiseFunctionClauseError("unicode_util", "cp", 1, [
              term,
            ]);
          }
        } else if (Type.isList(term)) {
          const isBinaryNext = Type.isBinary(Type.listHead(rest));

          if (Type.isEmptyList(term)) {
            // Only cpl leaves a binary that comes next whole
            if (clause === "cpl" && isBinaryNext) {
              result = rest;
            } else {
              clause = "cp";
              term = rest;
              continue;
            }
          } else {
            const codePoints = [];

            // An improper list's tail is read as its last item
            let items = Type.isProperList(term)
              ? term
              : Type.list(Type.listToArray(term));

            while (!Type.isEmptyList(items) && isCP(Type.listHead(items))) {
              codePoints.push(Type.listHead(items));
              items = Type.listTail(items);
            }

            if (codePoints.length > 0) {
              pending.push({codePoints, improperList: null});
            }

            if (!Type.isEmptyList(items)) {
              const itemsTail = Type.listTail(items);

              if (!Type.isEmptyList(itemsTail)) {
                rest = Type.cons(itemsTail, rest);
              }

              clause = clause === "cpl" ? "cpl_cont" : "cpl";
              term = Type.listHead(items);
              continue;
            }

            if (!isBinaryNext) {
              clause = "cp";
              term = rest;
              continue;
            }

            result = Type.listLength(rest) === 1 ? Type.listHead(rest) : rest;
          }
        } else if (Type.isBinary(term)) {
          const split = splitBinary(term);

          if (split === null) {
            clause = "cp";
            term = rest;
            continue;
          }

          result =
            split === false
              ? Type.tuple([
                  Type.atom("error"),
                  Erlang_Unicode_Util["_merge_lcr/2"](term, rest),
                ])
              : prepend([split.codePoint, split.rest], rest);
        } else {
          // Also a non-byte-aligned bitstring
          Interpreter.raiseFunctionClauseError("unicode_util", clause, 2, [
            term,
            rest,
          ]);
        }

        const improperList = pending.at(-1)?.improperList ?? null;

        if (improperList !== null) {
          // The head held no code points, so the walk goes on with the tail
          if (Type.isList(result) && Type.isEmptyList(result)) {
            pending.pop();
            clause = "cp";
            term = Type.listTail(improperList);
            continue;
          }

          // The head gave an error tuple
          if (!Type.isList(result)) {
            Interpreter.raiseFunctionClauseError("unicode_util", "cp", 1, [
              improperList,
            ]);
          }
        }

        // From here the walk can't go on, so all that's pending is put around the
        // result at once. The tails are joined from the outermost, so that none is
        // copied again for each level around it.
        let tail = null;

        for (const entry of pending) {
          if (entry.improperList !== null) {
            const entryTail = Type.listTail(entry.improperList);
            tail =
              tail === null ? entryTail : prepend(itemsOf(entryTail), tail);
          }
        }

        if (tail !== null) {
          result = prepend(itemsOf(result), tail);
        }

        for (let i = pending.length - 1; i >= 0; --i) {
          if (pending[i].codePoints !== null) {
            result = prepend(pending[i].codePoints, result);
          }
        }

        return result;
      }
    };

    return walk(term);
  },
  // End cp/1
  // Deps: [:unicode_util._is_cp/1, :unicode_util._merge_lcr/2]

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
        const restText = Bitstring.toText(rest);

        // Handle invalid UTF-8: when restText is false, treat as boundary
        if (restText === false) {
          // Return a list [codepointBinary, invalidBinary] to preserve the boundary
          const codepointBinary = Type.bitstring(
            String.fromCodePoint(codepoint),
          );

          return Type.list([codepointBinary, rest]);
        }
        return Type.bitstring(String.fromCodePoint(codepoint) + restText);
      }

      if (!Type.isList(rest)) return rest;

      return Type.cons(Type.integer(codepoint), rest);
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

        const tailStartsWithEmptyBinary =
          tailFirstBinaryText !== null &&
          (tailFirstBinaryText === false || tailFirstBinaryText.length === 0);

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

        // Test if the next character combines with a base character.
        // If "a" + nextChar segments as just "a", then nextChar doesn't combine.
        const nextCharForCombiningCheck = hasValidBinaryText
          ? String.fromCodePoint(tailBinaryText.codePointAt(0))
          : null;

        const tailStartsWithNonCombiningChar =
          nextCharForCombiningCheck !== null &&
          firstSegment("a" + nextCharForCombiningCheck) === "a";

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

        const adjustedTail =
          extraCount > 0
            ? prependCodepointToRest(
                collectedCodepoints[collectedCodepoints.length - 1],
                tail,
              )
            : tail;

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
