"use strict";

import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// OTP writes keyfind/3, keymember/3, keysearch/3, member/2 and reverse/2 in C. The other functions of the module are
// compiled from bytecode, except sort/1, which OTP writes in Erlang: the browser's array sort is faster than the
// compiled version.

const Erlang_Lists = {
  // Start keyfind/3
  "keyfind/3": (value, index, tuples) => {
    const raiseBadarg = () =>
      Interpreter.raiseBifError("badarg", "lists", "keyfind", [
        value,
        index,
        tuples,
      ]);

    // The BEAM accepts only a small integer index (below 2^59).
    if (
      !Type.isInteger(index) ||
      Type.integerToBigInt(index) < 1n ||
      Type.integerToBigInt(index) >= 2n ** 59n ||
      !Type.isList(tuples)
    ) {
      raiseBadarg();
    }

    const indexNum = Type.integerToNumber(index);
    const isProper = Type.isProperList(tuples);
    let headsLeft = Type.listLength(tuples) - (isProper ? 0 : 1);

    // The BEAM returns a match found before an improper tail and raises only
    // when the walk reaches the tail.
    for (const tuple of Type.listItems(tuples)) {
      if (headsLeft-- === 0) {
        raiseBadarg();
      }

      if (Type.isTuple(tuple)) {
        if (
          Type.tupleSize(tuple) >= indexNum &&
          Interpreter.isEqual(Type.tupleGet(tuple, indexNum - 1), value)
        ) {
          return tuple;
        }
      }
    }

    return Type.boolean(false);
  },
  // End keyfind/3
  // Deps: []

  // Start keymember/3
  "keymember/3": (value, index, tuples) => {
    let result;

    try {
      result = Erlang_Lists["keyfind/3"](value, index, tuples);
    } catch (error) {
      if (HologramBoxedError.isError(error)) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "lists", "keymember", [
          value,
          index,
          tuples,
        ]);
      }

      throw error;
    }

    return Type.boolean(Type.isTuple(result));
  },
  // End keymember/3
  // Deps: [:lists.keyfind/3]

  // Start keysearch/3
  "keysearch/3": (value, index, tuples) => {
    let result;

    try {
      result = Erlang_Lists["keyfind/3"](value, index, tuples);
    } catch (error) {
      if (HologramBoxedError.isError(error)) {
        // Re-raise with this function's own identity - the BEAM reports the
        // called function's frame, not the delegate's.
        Interpreter.raiseBifError("badarg", "lists", "keysearch", [
          value,
          index,
          tuples,
        ]);
      }

      throw error;
    }

    return Type.isTuple(result)
      ? Type.tuple([Type.atom("value"), result])
      : Type.boolean(false);
  },
  // End keysearch/3
  // Deps: [:lists.keyfind/3]

  // Start member/2
  "member/2": (elem, list) => {
    const raiseBadarg = () => {
      Interpreter.raiseBifError("badarg", "lists", "member", [elem, list]);
    };

    if (!Type.isList(list)) {
      raiseBadarg();
    }

    const isProper = Type.isProperList(list);
    let headsLeft = Type.listLength(list) - (isProper ? 0 : 1);

    for (const item of Type.listItems(list)) {
      if (headsLeft-- === 0) {
        raiseBadarg();
      }

      if (Interpreter.isStrictlyEqual(item, elem)) {
        return Type.boolean(true);
      }
    }

    return Type.boolean(false);
  },
  // End member/2
  // Deps: []

  // Start reverse/2
  "reverse/2": (list, tail) => {
    if (!Type.isProperList(list)) {
      Interpreter.raiseBifError("badarg", "lists", "reverse", [list, tail]);
    }

    let result = tail;

    for (const item of Type.listItems(list)) {
      result = Type.cons(item, result);
    }

    return result;
  },
  // End reverse/2
  // Deps: []

  // Start sort/1
  "sort/1": (list) => {
    if (!Type.isList(list)) {
      Interpreter.raiseFunctionClauseError("lists", "sort", 1, [list]);
    }

    const data = Type.listToArray(list);

    if (!Type.isProperList(list)) {
      // Match server behavior for improper lists:
      // - 1 proper element: the sort/1 clause head fails
      // - 2 proper elements: the first comparison picks the split function
      //   that then fails on the tail
      // - longer: the failure happens deep in the split state, which the
      //   client doesn't mirror, so the frame carries the bare arity
      if (data.length === 2) {
        Interpreter.raiseFunctionClauseError("lists", "sort", 1, [list]);
      }

      if (data.length === 3) {
        const x = data[0];
        const y = data[1];

        const splitFun =
          Interpreter.compareTerms(x, y) <= 0 ? "split_1" : "split_2";

        Interpreter.raiseFunctionClauseError("lists", splitFun, 5, [
          x,
          y,
          data.at(-1),
          Type.list(),
          Type.list(),
        ]);
      }

      Interpreter.raiseFunctionClauseError("lists", "split_1", 5);
    }

    return Type.list(data.toSorted(Interpreter.compareTerms));
  },
  // End sort/1
  // Deps: []
};

export default Erlang_Lists;
