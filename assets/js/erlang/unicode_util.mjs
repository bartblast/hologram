"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Unicode_Util = {
  // Start _cpl/2
  "_cpl/2": (list, restList) => {
    const isCP = Erlang_Unicode_Util["_is_cp/1"];

    // [C] when is_integer(C)
    if (isCP(list)) {
      return Type.improperList([
        list,
        Erlang_Unicode_Util["_cpl_1_cont/1"](restList),
      ]);
    }

    if (Type.isList(list) && !Type.isEmptyList(list)) {
      const items = Type.listToArray(list);

      // Inline optimized index-based logic to avoid O(n²) slicing behavior
      const result = [];
      let idx = 0;

      // Fast path: collect consecutive codepoints iteratively
      while (idx < items.length && isCP(items[idx])) {
        result.push(items[idx]);
        idx++;
      }

      // If we collected all remaining elements as codepoints
      if (idx >= items.length) {
        if (result.length === 0) {
          // When we've exhausted the nested list, check if restList starts with a binary
          if (
            !Type.isEmptyList(restList) &&
            Type.isBinary(Type.listHead(restList))
          ) {
            return restList;
          }

          return Erlang_Unicode_Util["cp/1"](restList);
        }

        // Merge collected codepoints with restList
        if (
          !Type.isEmptyList(restList) &&
          Type.isBinary(Type.listHead(restList))
        ) {
          if (Type.listLength(restList) === 1) {
            return Type.improperList([...result, Type.listHead(restList)]);
          }

          return Type.list([...result, ...Type.listToArray(restList)]);
        }

        const restListResult = Erlang_Unicode_Util["cp/1"](restList);

        if (Type.isProperList(restListResult)) {
          return Type.list([...result, ...Type.listToArray(restListResult)]);
        }

        return Type.improperList([...result, restListResult]);
      }

      // If we collected some codepoints but hit a non-codepoint element
      const firstElement = items[idx];

      if (idx === items.length - 1) {
        const contResult = Erlang_Unicode_Util["_cpl_cont/2"](
          firstElement,
          restList,
        );

        if (result.length === 0) {
          return contResult;
        }

        if (Type.isProperList(contResult)) {
          return Type.list([...result, ...Type.listToArray(contResult)]);
        }

        return Type.improperList([...result, contResult]);
      }

      const newRestList = Type.isEmptyList(restList)
        ? Type.list([Type.list(items.slice(idx + 1))])
        : Type.list([
            Type.list(items.slice(idx + 1)),
            ...Type.listToArray(restList),
          ]);

      const contResult = Erlang_Unicode_Util["_cpl_cont/2"](
        firstElement,
        newRestList,
      );

      if (result.length === 0) {
        return contResult;
      }

      if (Type.isProperList(contResult)) {
        return Type.list([...result, ...Type.listToArray(contResult)]);
      }

      return Type.improperList([...result, contResult]);
    }

    // []
    if (Type.isEmptyList(list)) {
      // When we've exhausted the nested list, check if there's more to process
      // If restList starts with a binary, don't extract from it - just return restList
      // Otherwise, continue processing (e.g., for nested empty lists)
      if (
        !Type.isEmptyList(restList) &&
        Type.isBinary(Type.listHead(restList))
      ) {
        // If next element in restList is binary, return it as-is (don't extract from it)
        return restList;
      }

      // Continue processing restList for non-binary elements or nested structures
      return Erlang_Unicode_Util["cp/1"](restList);
    }

    // Binary handling: <<C/utf8, T/binary>>
    if (Type.isBinary(list)) {
      const text = Bitstring.toText(list);

      // Invalid UTF-8
      if (text === false) {
        const errorPayload = Erlang_Unicode_Util["_merge_lcr/2"](
          list,
          restList,
        );
        return Type.tuple([Type.atom("error"), errorPayload]);
      }

      if (text.length === 0) {
        return Erlang_Unicode_Util["cp/1"](restList);
      }

      const codepoint = text.codePointAt(0);
      const charLength = codepoint > 0xffff ? 2 : 1;
      const restText = text.slice(charLength);
      const restBinary = Bitstring.fromText(restText);

      // If restList is improper with single element (the tail), create improper result
      if (Type.isImproperList(restList) && Type.listLength(restList) === 1) {
        return Type.improperList([
          Type.integer(codepoint),
          restBinary,
          Type.listHead(restList),
        ]);
      }

      return Type.list([
        Type.integer(codepoint),
        restBinary,
        ...Type.listToArray(restList),
      ]);
    }

    // Non-byte-aligned bitstring
    if (Type.isBitstring(list)) {
      Interpreter.raiseFunctionClauseError("unicode_util", "cpl", 2, [
        list,
        restList,
      ]);
    }

    // Should not reach here
    Interpreter.raiseFunctionClauseError("unicode_util", "cpl", 2, [
      list,
      restList,
    ]);
  },
  // End _cpl/2
  // Deps: [:unicode_util._cpl_1_cont/1, :unicode_util._cpl_cont/2, :unicode_util._is_cp/1, :unicode_util._merge_lcr/2, :unicode_util.cp/1]

  // Start _cpl_1_cont/1
  "_cpl_1_cont/1": (restList) => {
    const isCP = Erlang_Unicode_Util["_is_cp/1"];

    if (!Type.isList(restList)) {
      return restList;
    }

    if (Type.isEmptyList(restList)) {
      return restList;
    }

    const firstElement = Type.listHead(restList);
    const tail = Type.list(Type.listToArray(restList).slice(1));

    // [C|T] when is_integer(C)
    if (isCP(firstElement)) {
      return Type.improperList([
        firstElement,
        Erlang_Unicode_Util["_cpl_1_cont2/1"](tail),
      ]);
    }

    // [L|T]
    return Erlang_Unicode_Util["_cpl_cont/2"](firstElement, tail);
  },
  // End _cpl_1_cont/1
  // Deps: [:unicode_util._cpl_1_cont2/1, :unicode_util._cpl_cont/2, :unicode_util._is_cp/1]

  // Start _cpl_1_cont2/1
  "_cpl_1_cont2/1": (restList) => {
    const isCP = Erlang_Unicode_Util["_is_cp/1"];

    if (!Type.isList(restList)) {
      return restList;
    }

    if (Type.isEmptyList(restList)) {
      return restList;
    }

    const firstElement = Type.listHead(restList);
    const tail = Type.list(Type.listToArray(restList).slice(1));

    // [C|T] when is_integer(C)
    if (isCP(firstElement)) {
      return Type.improperList([
        firstElement,
        Erlang_Unicode_Util["_cpl_1_cont3/1"](tail),
      ]);
    }

    // [L]
    if (Type.listLength(restList) === 1) {
      return Erlang_Unicode_Util["_cpl_1_cont2/1"](firstElement);
    }

    // [L|T]
    return Erlang_Unicode_Util["_cpl_cont2/2"](firstElement, tail);
  },
  // End _cpl_1_cont2/1
  // Deps: [:unicode_util._cpl_1_cont3/1, :unicode_util._cpl_cont2/2, :unicode_util._is_cp/1]

  // Start _cpl_1_cont3/1
  "_cpl_1_cont3/1": (restList) => {
    const isCP = Erlang_Unicode_Util["_is_cp/1"];

    if (!Type.isList(restList)) {
      return restList;
    }

    if (Type.isEmptyList(restList)) {
      return restList;
    }

    const firstElement = Type.listHead(restList);

    // [C|_]=T when is_integer(C)
    if (isCP(firstElement)) {
      return restList;
    }

    // [L]
    if (Type.listLength(restList) === 1) {
      return Erlang_Unicode_Util["_cpl_1_cont3/1"](firstElement);
    }

    // [L|T]
    const tail = Type.list(Type.listToArray(restList).slice(1));

    return Erlang_Unicode_Util["_cpl_cont3/2"](firstElement, tail);
  },
  // End _cpl_1_cont3/1
  // Deps: [:unicode_util._cpl_cont3/2, :unicode_util._is_cp/1]

  // Start _cpl_cont/2
  "_cpl_cont/2": (list, restList) => {
    if (Type.isList(list) && !Type.isEmptyList(list)) {
      const items = Type.listToArray(list);

      // Inline optimized index-based logic to avoid O(n²) slicing behavior
      const isCP = Erlang_Unicode_Util["_is_cp/1"];
      const result = [];
      let idx = 0;

      // Fast path: collect consecutive codepoints iteratively
      while (idx < items.length && isCP(items[idx])) {
        result.push(items[idx]);
        idx++;
      }

      // If we collected all remaining elements as codepoints
      if (idx >= items.length) {
        if (result.length === 0) {
          if (
            !Type.isEmptyList(restList) &&
            Type.isBinary(Type.listHead(restList))
          ) {
            return restList;
          }

          return Erlang_Unicode_Util["cp/1"](restList);
        }

        if (
          !Type.isEmptyList(restList) &&
          Type.isBinary(Type.listHead(restList))
        ) {
          if (Type.listLength(restList) === 1) {
            return Type.improperList([...result, Type.listHead(restList)]);
          }

          return Type.list([...result, ...Type.listToArray(restList)]);
        }

        const restListResult = Erlang_Unicode_Util["cp/1"](restList);

        if (Type.isProperList(restListResult)) {
          return Type.list([...result, ...Type.listToArray(restListResult)]);
        }

        return Type.improperList([...result, restListResult]);
      }

      const firstElement = items[idx];

      if (idx === items.length - 1) {
        const cplResult = Erlang_Unicode_Util["_cpl/2"](firstElement, restList);

        if (result.length === 0) {
          return cplResult;
        }

        if (Type.isProperList(cplResult)) {
          return Type.list([...result, ...Type.listToArray(cplResult)]);
        }

        return Type.improperList([...result, cplResult]);
      }

      const newRestList = Type.isEmptyList(restList)
        ? Type.list([Type.list(items.slice(idx + 1))])
        : Type.list([
            Type.list(items.slice(idx + 1)),
            ...Type.listToArray(restList),
          ]);

      const cplResult = Erlang_Unicode_Util["_cpl/2"](
        firstElement,
        newRestList,
      );

      if (result.length === 0) {
        return cplResult;
      }

      if (Type.isProperList(cplResult)) {
        return Type.list([...result, ...Type.listToArray(cplResult)]);
      }

      return Type.improperList([...result, cplResult]);
    }

    // []
    if (Type.isEmptyList(list)) {
      return Erlang_Unicode_Util["cp/1"](restList);
    }

    // Binary handling: <<C/utf8, T/binary>>
    if (Type.isBinary(list)) {
      const text = Bitstring.toText(list);

      // Invalid UTF-8: return error tuple
      if (text === false) {
        const errorPayload = Erlang_Unicode_Util["_merge_lcr/2"](
          list,
          restList,
        );
        return Type.tuple([Type.atom("error"), errorPayload]);
      }

      if (text.length === 0) {
        return Erlang_Unicode_Util["cp/1"](restList);
      }

      // Calculate character length in UTF-16 code units (surrogate pairs are 2 units)
      const codepoint = text.codePointAt(0);
      const charLength = codepoint > 0xffff ? 2 : 1;

      const restText = text.slice(charLength);
      const restBinary = Bitstring.fromText(restText);

      // If restList is improper (has a non-list tail), propagate improper structure
      if (Type.isImproperList(restList) && Type.listLength(restList) === 1) {
        // Append extracted codepoint and remaining binary, then the original tail
        return Type.improperList([
          Type.integer(codepoint),
          restBinary,
          Type.listHead(restList),
        ]);
      }

      // Proper list: prepend extracted codepoint and remaining binary to restList elements
      return Type.list([
        Type.integer(codepoint),
        restBinary,
        ...Type.listToArray(restList),
      ]);
    }

    // Non-byte-aligned bitstring
    if (Type.isBitstring(list)) {
      Interpreter.raiseFunctionClauseError("unicode_util", "cpl_cont", 2, [
        list,
        restList,
      ]);
    }

    // Should not reach here
    Interpreter.raiseFunctionClauseError("unicode_util", "cpl_cont", 2, [
      list,
      restList,
    ]);
  },
  // End _cpl_cont/2
  // Deps: [:unicode_util._cpl/2, :unicode_util._is_cp/1, :unicode_util._merge_lcr/2, :unicode_util.cp/1]

  // Start _cpl_cont2/2
  "_cpl_cont2/2": (list, restList) => {
    if (Type.isList(list) && !Type.isEmptyList(list)) {
      const items = Type.listToArray(list);

      // Inline optimized index-based logic to avoid O(n²) slicing behavior
      const isCP = Erlang_Unicode_Util["_is_cp/1"];
      const result = [];
      let idx = 0;

      // Fast path: collect consecutive codepoints iteratively
      while (idx < items.length && isCP(items[idx])) {
        result.push(items[idx]);
        idx++;
      }

      if (idx >= items.length) {
        if (result.length === 0) {
          return restList;
        }

        // For improper list continuation, chain codepoints
        let current = restList;
        for (let i = result.length - 1; i >= 0; i--) {
          current = Type.improperList([result[i], current]);
        }

        return current;
      }

      const firstElement = items[idx];

      if (idx === items.length - 1) {
        const cont2Result = Erlang_Unicode_Util["_cpl_1_cont2/1"](
          Type.list([firstElement, ...Type.listToArray(restList)]),
        );

        if (result.length === 0) {
          return cont2Result;
        }

        let current = cont2Result;

        for (let i = result.length - 1; i >= 0; i--) {
          current = Type.improperList([result[i], current]);
        }

        return current;
      }

      const newRestList = Type.isEmptyList(restList)
        ? Type.list([Type.list(items.slice(idx + 1))])
        : Type.list([
            Type.list(items.slice(idx + 1)),
            ...Type.listToArray(restList),
          ]);

      const cont2Result = Erlang_Unicode_Util["_cpl_cont2/2"](
        firstElement,
        newRestList,
      );

      if (result.length === 0) {
        return cont2Result;
      }

      let current = cont2Result;

      for (let i = result.length - 1; i >= 0; i--) {
        current = Type.improperList([result[i], current]);
      }

      return current;
    }

    return restList;
  },
  // End _cpl_cont2/2
  // Deps: [:unicode_util._cpl_1_cont2/1, :unicode_util._is_cp/1]

  // Start _cpl_cont3/2
  "_cpl_cont3/2": (list, restList) => {
    if (Type.isList(list) && !Type.isEmptyList(list)) {
      const items = Type.listToArray(list);

      // Inline optimized index-based logic to avoid O(n²) slicing behavior
      const isCP = Erlang_Unicode_Util["_is_cp/1"];
      const result = [];
      let idx = 0;

      // Fast path: collect consecutive codepoints iteratively
      while (idx < items.length && isCP(items[idx])) {
        result.push(items[idx]);
        idx++;
      }

      if (idx >= items.length) {
        if (result.length === 0) {
          return restList;
        }

        // For improper list continuation, chain codepoints
        let current = restList;
        for (let i = result.length - 1; i >= 0; i--) {
          current = Type.improperList([result[i], current]);
        }

        return current;
      }

      const firstElement = items[idx];

      if (idx === items.length - 1) {
        const cont3Result = Erlang_Unicode_Util["_cpl_1_cont3/1"](
          Type.list([firstElement, ...Type.listToArray(restList)]),
        );

        if (result.length === 0) {
          return cont3Result;
        }

        let current = cont3Result;

        for (let i = result.length - 1; i >= 0; i--) {
          current = Type.improperList([result[i], current]);
        }

        return current;
      }

      const newRestList = Type.isEmptyList(restList)
        ? Type.list([Type.list(items.slice(idx + 1))])
        : Type.list([
            Type.list(items.slice(idx + 1)),
            ...Type.listToArray(restList),
          ]);

      const cont3Result = Erlang_Unicode_Util["_cpl_cont3/2"](
        firstElement,
        newRestList,
      );

      if (result.length === 0) {
        return cont3Result;
      }

      let current = cont3Result;

      for (let i = result.length - 1; i >= 0; i--) {
        current = Type.improperList([result[i], current]);
      }

      return current;
    }

    return restList;
  },
  // End _cpl_cont3/2
  // Deps: [:unicode_util._cpl_1_cont3/1, :unicode_util._is_cp/1]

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

    // [C|_] when is_integer(C)
    if (
      Type.isList(string) &&
      !Type.isEmptyList(string) &&
      isCP(Type.listHead(string))
    ) {
      return string;
    }

    // [List]
    if (Type.isList(string) && Type.listLength(string) === 1) {
      return Erlang_Unicode_Util["cp/1"](Type.listHead(string));
    }

    // [List|R] - proper list with multiple elements
    if (Type.isProperList(string) && Type.listLength(string) > 1) {
      const items = Type.listToArray(string);
      const restList = Type.list(items.slice(1));
      return Erlang_Unicode_Util["_cpl/2"](items[0], restList);
    }

    // [List|R] - improper list whose head is neither a code point, a list nor
    // a binary: the server's cpl/2 has no clause for such a head
    if (
      Type.isImproperList(string) &&
      Type.listLength(string) > 1 &&
      !Type.isList(Type.listHead(string)) &&
      !Type.isBinary(Type.listHead(string))
    ) {
      Interpreter.raiseFunctionClauseError("unicode_util", "cpl", 2, [
        Type.listHead(string),
        Type.listTail(string),
      ]);
    }

    // [Head|Tail] - improper list. A list of more than two items is read as
    // its head followed by the improper rest, the way the server sees it.
    if (Type.isImproperList(string) && Type.listLength(string) > 1) {
      const head = Type.listHead(string);
      const tail = Type.listTail(string);

      // Joins items onto the tail without nesting an improper tail list
      const prependToTail = (items) =>
        Type.isList(tail)
          ? Type.improperList([...items, ...Type.listToArray(tail)])
          : Type.improperList([...items, tail]);

      // If head is empty list, continue with tail
      if (Type.isEmptyList(head)) {
        return Erlang_Unicode_Util["cp/1"](tail);
      }

      // If head is empty binary, continue with tail
      if (Type.isBinary(head) && Bitstring.isEmpty(head)) {
        return Erlang_Unicode_Util["cp/1"](tail);
      }

      // If tail is empty list, treat as proper list [head]
      if (Type.isEmptyList(tail)) {
        return Erlang_Unicode_Util["cp/1"](head);
      }

      // For other cases, process head element and combine result with tail
      // Case: head is a binary - extract first codepoint from it
      if (Type.isBinary(head)) {
        const text = Bitstring.toText(head);

        // The server reports the whole list, not just the binary
        if (text === false) {
          return Type.tuple([Type.atom("error"), string]);
        }

        if (text.length === 0) {
          return Erlang_Unicode_Util["cp/1"](tail);
        }

        const codepoint = text.codePointAt(0);
        const charLength = codepoint > 0xffff ? 2 : 1;
        const restText = text.slice(charLength);
        const restBinary = Bitstring.fromText(restText);

        // Create improper list: [codepoint | [restBinary | tail]]
        return prependToTail([Type.integer(codepoint), restBinary]);
      }

      // Case: head is a list - recursively process it, then append tail
      if (Type.isList(head)) {
        const headResult = Erlang_Unicode_Util["cp/1"](head);

        // If head processing yielded empty list, continue with tail
        if (Type.isEmptyList(headResult)) {
          return Erlang_Unicode_Util["cp/1"](tail);
        }

        // If head processing yielded a list (proper or improper), append tail
        if (Type.isList(headResult)) {
          return prependToTail(Type.listToArray(headResult));
        }
      }
    }

    // []
    if (Type.isEmptyList(string)) {
      return Type.list();
    }

    // <<C/utf8, R/binary>>
    if (Type.isBinary(string)) {
      const text = Bitstring.toText(string);

      // Invalid UTF-8
      if (text === false) {
        return Type.tuple([Type.atom("error"), string]);
      }

      if (text.length === 0) {
        return Type.list();
      }

      // Calculate character length in UTF-16 code units (surrogate pairs are 2 units)
      const codepoint = text.codePointAt(0);
      const charLength = codepoint > 0xffff ? 2 : 1;

      const restText = text.slice(charLength);
      const restBinary = Bitstring.fromText(restText);

      // Return improper list: [codepoint | restBinary] - codepoint followed by remaining binary
      return Type.improperList([Type.integer(codepoint), restBinary]);
    }

    // <<>>
    if (Type.isBitstring(string) && Bitstring.isEmpty(string)) {
      return Type.list();
    }

    // All other cases: invalid input type (including non-byte-aligned bitstrings)
    Interpreter.raiseFunctionClauseError("unicode_util", "cp", 1, [string]);
  },

  // End cp/1
  // Deps: [:unicode_util._cpl/2, :unicode_util._is_cp/1]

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

      const data = [Type.integer(codepoint), ...Type.listToArray(rest)];

      return Type.isImproperList(rest)
        ? Type.improperList(data)
        : Type.list(data);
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

      // Recursively collect codepoints until we can determine the grapheme boundary.
      // We may need to look ahead one codepoint to know if the current cluster is complete
      // (e.g., to check if the next character is a combining mark).
      const collectCluster = (
        remaining,
        collectedText,
        collectedCodepoints,
      ) => {
        const {codepoint, tail, error, empty} = extractHead(remaining);

        if (error) return error;

        if (empty) {
          if (collectedCodepoints.length > 0) {
            const cluster = buildCluster(collectedCodepoints);
            return Type.list([cluster]);
          }

          return Type.list();
        }

        const newCollectedText =
          collectedText + String.fromCodePoint(codepoint);

        const newCollectedCodepoints = [...collectedCodepoints, codepoint];
        const segment = firstSegment(newCollectedText);
        const segmentLength = Array.from(segment).length;
        const consumedLength = newCollectedCodepoints.length;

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
          ? Array.from(tailBinaryText)[0]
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
        if (!boundaryKnown)
          return collectCluster(tail, newCollectedText, newCollectedCodepoints);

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

        const clusterCodepoints = newCollectedCodepoints.slice(
          0,
          clusterLength,
        );

        const cluster = buildCluster(clusterCodepoints);

        if (Type.isBitstring(adjustedTail))
          return Type.improperList([cluster, adjustedTail]);

        if (Type.isList(adjustedTail)) {
          const tailData = Type.listToArray(adjustedTail);

          const singleInvalidBinary =
            tailData.length === 1 &&
            Type.isBinary(tailData[0]) &&
            Bitstring.toText(tailData[0]) === false;

          if (singleInvalidBinary)
            return Type.improperList([cluster, tailData[0]]);

          // Preserve improper list structure if adjustedTail is improper
          if (Type.isImproperList(adjustedTail)) {
            return Type.improperList([cluster, ...tailData]);
          }

          return Type.list([cluster, ...tailData]);
        }

        return Type.list([cluster]);
      };

      return collectCluster(arg, "", []);
    }

    return Erlang_Unicode_Util["cp/1"](arg);
  },
  // End gc/1
  // Deps: [:unicode_util.cp/1]
};

export default Erlang_Unicode_Util;
