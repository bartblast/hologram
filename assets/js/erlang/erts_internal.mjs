"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Erts_Internal = {
  // Start binary_to_integer/2
  "binary_to_integer/2": (binary, base) => {
    // Never returns big: the client parses integers of any size exactly.
    const badarg = Type.atom("badarg");

    if (!Type.isBinary(binary) || !Type.isInteger(base)) {
      return badarg;
    }

    const baseValue = Type.integerToBigInt(base);

    if (baseValue < 2n || baseValue > 36n) {
      return badarg;
    }

    const baseNum = Number(baseValue);
    const bytes = Bitstring.toBytes(binary);

    const digitValue = (byte) => {
      if (byte >= 48 && byte <= 57) {
        return byte - 48;
      }

      if (byte >= 97 && byte <= 122) {
        return byte - 87;
      }

      if (byte >= 65 && byte <= 90) {
        return byte - 55;
      }

      return 36;
    };

    const isNegative = bytes[0] === 45;
    const digitsStart = isNegative || bytes[0] === 43 ? 1 : 0;

    if (digitsStart === bytes.length) {
      return badarg;
    }

    let digits = "";

    for (let i = digitsStart; i < bytes.length; ++i) {
      if (digitValue(bytes[i]) >= baseNum) {
        return badarg;
      }

      digits += String.fromCharCode(bytes[i]);
    }

    let value;

    if (baseNum === 10) {
      value = BigInt(digits);
    } else if (baseNum === 2 || baseNum === 8 || baseNum === 16) {
      const prefix = {2: "0b", 8: "0o", 16: "0x"}[baseNum];
      value = BigInt(prefix + digits);
    } else {
      // The largest chunk whose value still fits in a safe integer.
      let chunkLength = 1;

      while (baseNum ** (chunkLength + 1) <= Number.MAX_SAFE_INTEGER) {
        ++chunkLength;
      }

      value = 0n;

      for (let i = 0; i < digits.length; i += chunkLength) {
        const chunk = digits.slice(i, i + chunkLength);

        value =
          value * baseValue ** BigInt(chunk.length) +
          BigInt(
            [...chunk].reduce(
              (acc, digit) => acc * baseNum + parseInt(digit, 36),
              0,
            ),
          );
      }
    }

    return Type.integer(isNegative ? -value : value);
  },
  // End binary_to_integer/2
  // Deps: []

  // Start cmp_term/2
  "cmp_term/2": (term1, term2) => {
    return Type.integer(Interpreter.compareTermsExactly(term1, term2));
  },
  // End cmp_term/2
  // Deps: []

  // The client never has distribution started, so there's no node to create a channel from.
  // Start create_dist_channel/3
  "create_dist_channel/3": (_node, _controller, _opts) => {
    return Type.atom("badarg");
  },
  // End create_dist_channel/3
  // Deps: []

  // The client never has distribution started, so the node has no creation.
  // Start get_creation/0
  "get_creation/0": () => {
    return Type.atom("undefined");
  },
  // End get_creation/0
  // Deps: []

  // Start list_to_integer/2
  "list_to_integer/2": (list, base) => {
    // Never returns big: the client parses integers of any size exactly.
    if (!Type.isList(list)) {
      return Type.atom("not_a_list");
    }

    const noInteger = Type.atom("no_integer");
    const length = Type.listLength(list);

    if (length === 0) {
      return noInteger;
    }

    if (!Type.isInteger(base)) {
      return Type.atom("badarg");
    }

    const baseValue = Type.integerToBigInt(base);

    if (baseValue < 2n || baseValue > 36n) {
      return Type.atom("badarg");
    }

    const baseNum = Number(baseValue);

    // Returns 36, which no base accepts, for anything that isn't a digit.
    const digitValue = (term) => {
      if (!Type.isInteger(term)) {
        return 36;
      }

      const code = Type.integerToBigInt(term);

      if (code >= 48n && code <= 57n) {
        return Number(code) - 48;
      }

      if (code >= 97n && code <= 122n) {
        return Number(code) - 87;
      }

      if (code >= 65n && code <= 90n) {
        return Number(code) - 55;
      }

      return 36;
    };

    const isSign = (term, code) =>
      Type.isInteger(term) && Type.integerToBigInt(term) === code;

    // The tail of an improper list is not an element, so only the heads are walked.
    const headCount = Type.isImproperList(list) ? length - 1 : length;

    let consumedCount = 0;
    let isNegative = false;
    let digits = "";

    for (const item of Type.listItems(list)) {
      if (consumedCount === headCount) {
        break;
      }

      if (consumedCount === 0 && (isSign(item, 43n) || isSign(item, 45n))) {
        isNegative = isSign(item, 45n);
        ++consumedCount;
        continue;
      }

      const digit = digitValue(item);

      if (digit >= baseNum) {
        break;
      }

      digits += digit.toString(36);
      ++consumedCount;
    }

    if (digits === "") {
      return noInteger;
    }

    let value;

    if (baseNum === 10) {
      value = BigInt(digits);
    } else if (baseNum === 2 || baseNum === 8 || baseNum === 16) {
      const prefix = {2: "0b", 8: "0o", 16: "0x"}[baseNum];
      value = BigInt(prefix + digits);
    } else {
      // The largest chunk whose value still fits in a safe integer.
      let chunkLength = 1;

      while (baseNum ** (chunkLength + 1) <= Number.MAX_SAFE_INTEGER) {
        ++chunkLength;
      }

      value = 0n;

      for (let i = 0; i < digits.length; i += chunkLength) {
        const chunk = digits.slice(i, i + chunkLength);

        value =
          value * baseValue ** BigInt(chunk.length) +
          BigInt(
            [...chunk].reduce(
              (acc, digit) => acc * baseNum + parseInt(digit, 36),
              0,
            ),
          );
      }
    }

    return Type.tuple([
      Type.integer(isNegative ? -value : value),
      Type.listDrop(list, consumedCount),
    ]);
  },
  // End list_to_integer/2
  // Deps: []

  // Start map_next/3
  "map_next/3": (path, map, acc) => {
    // Returns every remaining entry at once, never a continuation:
    // the client has no reductions to yield on.
    const raiseBadarg = () =>
      Interpreter.raiseBifError("badarg", "erts_internal", "map_next", [
        path,
        map,
        acc,
      ]);

    if (!Type.isMap(map)) {
      raiseBadarg();
    }

    const isIteratorMode =
      Type.isAtom(acc) && Type.atomToString(acc) === "iterator";

    if (!isIteratorMode && !Type.isList(acc)) {
      raiseBadarg();
    }

    let entries;

    if (Type.isInteger(path)) {
      const pathValue = Type.integerToBigInt(path);

      if (pathValue < 0n || pathValue > BigInt(Type.mapSize(map))) {
        raiseBadarg();
      }

      entries = Type.mapEntries(map);
    } else if (Type.isList(path)) {
      if (!isIteratorMode || !Type.isProperList(path)) {
        raiseBadarg();
      }

      const keys = Type.listToArray(path);

      if (!keys.every((key) => Type.mapHas(map, key))) {
        raiseBadarg();
      }

      entries = keys.map((key) => [key, Type.mapGet(map, key)]);
    } else {
      raiseBadarg();
    }

    if (isIteratorMode) {
      return entries.reduceRight(
        (next, [key, value]) => Type.tuple([key, value, next]),
        Type.atom("none"),
      );
    }

    if (entries.length === 0) {
      return acc;
    }

    const items = entries
      .map(([key, value]) => Type.tuple([key, value]))
      .concat(Type.listToArray(acc));

    return Type.isImproperList(acc)
      ? Type.improperList(items)
      : Type.list(items);
  },
  // End map_next/3
  // Deps: []

  // Start perf_counter_unit/0
  "perf_counter_unit/0": () => {
    return Type.integer(1_000_000_000n);
  },
  // End perf_counter_unit/0
  // Deps: []

  // The client never has an open port, so the functions below that take one answer as for a closed port.
  // Start port_call/3
  "port_call/3": (_port, _operation, _data) => {
    return Type.atom("badarg");
  },
  // End port_call/3
  // Deps: []

  // Start port_close/1
  "port_close/1": (_port) => {
    return Type.atom("badarg");
  },
  // End port_close/1
  // Deps: []

  // Start port_command/3
  "port_command/3": (_port, _data, opts) => {
    const areOptsValid =
      Type.isProperList(opts) &&
      Type.listToArray(opts).every(
        (opt) =>
          Type.isAtom(opt) &&
          ["force", "nosuspend"].includes(Type.atomToString(opt)),
      );

    return Type.atom(areOptsValid ? "badarg" : "badopt");
  },
  // End port_command/3
  // Deps: []

  // Start port_connect/2
  "port_connect/2": (_port, _pid) => {
    return Type.atom("badarg");
  },
  // End port_connect/2
  // Deps: []

  // Start port_control/3
  "port_control/3": (_port, _operation, _data) => {
    return Type.atom("badarg");
  },
  // End port_control/3
  // Deps: []

  // Start port_info/1
  "port_info/1": (port) => {
    const isLocalPort =
      Type.isPort(port) &&
      port.node === ERTS.nodeTable.CLIENT_NODE &&
      port.segments[1] === 0;

    return Type.atom(isLocalPort || Type.isAtom(port) ? "undefined" : "badarg");
  },
  // End port_info/1
  // Deps: []

  // Start port_info/2
  "port_info/2": (port, _item) => {
    const isLocalPort =
      Type.isPort(port) &&
      port.node === ERTS.nodeTable.CLIENT_NODE &&
      port.segments[1] === 0;

    return Type.atom(
      isLocalPort || Type.isAtom(port) ? "undefined" : "badtype",
    );
  },
  // End port_info/2
  // Deps: []

  // Start time_unit/0
  "time_unit/0": () => {
    return Type.integer(1_000_000_000n);
  },
  // End time_unit/0
  // Deps: []
};

export default Erlang_Erts_Internal;
