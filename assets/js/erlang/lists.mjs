"use strict";

import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// A ported function that calls callbacks may have an async version, keyed "<fun>@async/<arity>" between
// "// Start async <fun>/<arity>" and "// End async <fun>/<arity>" markers (see :lists.foldr/3 for an example).
// It awaits each callback, so a callback that awaits a task is waited for, and otherwise mirrors the port's checks and raises.
// It calls nothing the port doesn't, so it has no "Deps" comment. List it in Hologram.Compiler.CallGraph.async_ported_erlang_mfas/0.

// OTP writes most of the functions ported here in Erlang, all but the C functions keyfind/3, keymember/3, keysearch/3,
// member/2 and reverse/2. The ones that call callbacks are compiled from bytecode, since a callback a port calls can't
// pause. The other ports stay for these reasons:
// - sort/1: the browser's array sort is faster than the compiled version
// - foldr/3: see the TODO above it
// - flatten/1, flatten/2, keydelete/3, keyreplace/4, keysort/2 and keystore/4: they call no callbacks, so they work as
//   ports too
// TODO: in #2602, compile flatten/1, flatten/2, keydelete/3, keyreplace/4, keysort/2 and keystore/4 instead of using
// their ports.

const Erlang_Lists = {
  // Mirrors the server's private do_flatten/2, threading the flattened
  // continuation through the walk the way the Erlang clauses do: nested
  // lists are flattened innermost-first from the right, so the rightmost
  // improper cell fails first, with the continuation built so far as the
  // second arg. The walk doesn't recurse, as a list can nest deeper than
  // the JS stack allows.
  // Start _do_flatten/2
  "_do_flatten/2": (term, tail) => {
    if (!Type.isList(term)) {
      Interpreter.raiseFunctionClauseError("lists", "do_flatten", 2, [
        term,
        tail,
      ]);
    }

    // The lists that are still open around the current one, the innermost last,
    // each with the number of its items that are left.
    const pending = [];

    let items = [term];
    let itemsLeft = 1;
    let result = tail;

    while (true) {
      while (itemsLeft > 0) {
        const item = items[--itemsLeft];

        if (Type.isList(item)) {
          pending.push({items, itemsLeft});

          items = Type.listToArray(item);
          itemsLeft = items.length;

          if (!Type.isProperList(item)) {
            Interpreter.raiseFunctionClauseError("lists", "do_flatten", 2, [
              items.at(-1),
              result,
            ]);
          }
        } else {
          result = Type.cons(item, result);
        }
      }

      if (pending.length === 0) {
        return result;
      }

      ({items, itemsLeft} = pending.pop());
    }
  },
  // End _do_flatten/2
  // Deps: []

  // Start flatten/1
  "flatten/1": (list) => {
    if (!Type.isList(list)) {
      Interpreter.raiseFunctionClauseError("lists", "flatten", 1, [list]);
    }

    return Erlang_Lists["_do_flatten/2"](list, Type.list());
  },
  // End flatten/1
  // Deps: [:lists._do_flatten/2]

  // Start flatten/2
  "flatten/2": (list, tail) => {
    if (!Type.isList(list) || !Type.isList(tail)) {
      Interpreter.raiseFunctionClauseError("lists", "flatten", 2, [list, tail]);
    }

    return Erlang_Lists["_do_flatten/2"](list, tail);
  },
  // End flatten/2
  // Deps: [:lists._do_flatten/2]

  // TODO: in #2996, compile foldr/3 instead of using this port, once waiting code doesn't run on the JS stack. OTP's
  // version recurses to the end of the list before it calls the fun, so its waiting copy would overflow the stack on a
  // long list. Until then a callback of it can't wait for a message in a spawned process.
  // Start foldr/3
  "foldr/3": (fun, initialAcc, list) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 2) {
      Interpreter.raiseFunctionClauseError("lists", "foldr", 3, [
        fun,
        initialAcc,
        list,
      ]);
    }

    // The server recurses to the end of the list before folding, so a bad
    // list fails with the initial accumulator and the offending term, and no
    // fun application happens.
    if (!Type.isList(list)) {
      Interpreter.raiseFunctionClauseError("lists", "foldr_1", 3, [
        fun,
        initialAcc,
        list,
      ]);
    }

    if (!Type.isProperList(list)) {
      Interpreter.raiseFunctionClauseError("lists", "foldr_1", 3, [
        fun,
        initialAcc,
        Type.listToArray(list).at(-1),
      ]);
    }

    return Type.listToArray(list).reduceRight(
      (acc, elem) => Interpreter.callAnonymousFunctionSync(fun, [elem, acc]),
      initialAcc,
    );
  },
  // End foldr/3
  // Deps: []

  // Start async foldr/3
  "foldr@async/3": async (fun, initialAcc, list) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 2) {
      Interpreter.raiseFunctionClauseError("lists", "foldr", 3, [
        fun,
        initialAcc,
        list,
      ]);
    }

    if (!Type.isList(list)) {
      Interpreter.raiseFunctionClauseError("lists", "foldr_1", 3, [
        fun,
        initialAcc,
        list,
      ]);
    }

    if (!Type.isProperList(list)) {
      Interpreter.raiseFunctionClauseError("lists", "foldr_1", 3, [
        fun,
        initialAcc,
        Type.listToArray(list).at(-1),
      ]);
    }

    const data = Type.listToArray(list);
    let acc = initialAcc;

    for (let i = data.length - 1; i >= 0; i--) {
      acc = await Interpreter.asyncCallAnonymousFunction(fun, [data[i], acc]);
    }

    return acc;
  },
  // End async foldr/3

  // Start keydelete/3
  "keydelete/3": (key, index, tuples) => {
    if (!Type.isInteger(index) || Type.integerToBigInt(index) < 1n) {
      Interpreter.raiseFunctionClauseError("lists", "keydelete", 3, [
        key,
        index,
        tuples,
      ]);
    }

    if (!Type.isProperList(tuples)) {
      const thirdArg = Type.isList(tuples)
        ? Type.listToArray(tuples).at(-1)
        : tuples;

      Interpreter.raiseFunctionClauseError("lists", "keydelete3", 3, [
        key,
        index,
        thirdArg,
      ]);
    }

    const data = Type.listToArray(tuples);
    const indexNum = Type.integerToNumber(index);
    let result = data;

    for (let i = 0; i < data.length; i++) {
      const tuple = data[i];

      if (
        Type.isTuple(tuple) &&
        Type.tupleSize(tuple) >= indexNum &&
        Interpreter.isEqual(Type.tupleGet(tuple, indexNum - 1), key)
      ) {
        result = [...data.slice(0, i), ...data.slice(i + 1)];
        break;
      }
    }

    return Type.list(result);
  },
  // End keydelete/3
  // Deps: []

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

  // Start keyreplace/4
  "keyreplace/4": (key, index, tuples, newTuple) => {
    if (
      !Type.isInteger(index) ||
      Type.integerToBigInt(index) < 1n ||
      !Type.isTuple(newTuple)
    ) {
      Interpreter.raiseFunctionClauseError("lists", "keyreplace", 4, [
        key,
        index,
        tuples,
        newTuple,
      ]);
    }

    if (!Type.isProperList(tuples)) {
      const thirdArg = Type.isList(tuples)
        ? Type.listToArray(tuples).at(-1)
        : tuples;

      Interpreter.raiseFunctionClauseError("lists", "keyreplace3", 4, [
        key,
        index,
        thirdArg,
        newTuple,
      ]);
    }

    const data = Type.listToArray(tuples);
    const indexNum = Type.integerToNumber(index);
    let resultData = data;

    for (let i = 0; i < data.length; i++) {
      const tuple = data[i];

      if (
        Type.isTuple(tuple) &&
        Type.tupleSize(tuple) >= indexNum &&
        Interpreter.isEqual(Type.tupleGet(tuple, indexNum - 1), key)
      ) {
        resultData = [...data.slice(0, i), newTuple, ...data.slice(i + 1)];
        break;
      }
    }

    return Type.list(resultData);
  },
  // End keyreplace/4
  // Deps: []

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

  // Start keysort/2
  "keysort/2": (index, tuples) => {
    if (!Type.isInteger(index) || Type.integerToBigInt(index) <= 0n) {
      Interpreter.raiseFunctionClauseError("lists", "keysort", 2, [
        index,
        tuples,
      ]);
    }

    if (!Type.isList(tuples)) {
      Interpreter.raiseCaseClauseError(tuples);
    }

    const data = Type.listToArray(tuples);

    if (Type.isImproperList(tuples)) {
      if (data.length === 2) {
        Interpreter.raiseCaseClauseError(tuples);
      } else if (data.every((item) => Type.isTuple(item))) {
        // The server's keysplit frame args carry the sort's in-progress
        // state, which the client doesn't mirror, so the frame carries the
        // bare arity.
        Interpreter.raiseFunctionClauseError("lists", "keysplit_1", 8);
      } else {
        // The server fails reading the sort key from the first non-tuple
        // element, so its badarg reports :erlang.element/2.
        const badItem = data.find((item) => !Type.isTuple(item));

        Interpreter.raiseBifError("badarg", "erlang", "element", [
          index,
          badItem,
        ]);
      }
    }

    if (data.length < 2) {
      return tuples;
    }

    const sorted = data.toSorted((tuple1, tuple2) =>
      Interpreter.compareTerms(
        Erlang["element/2"](index, tuple1),
        Erlang["element/2"](index, tuple2),
      ),
    );

    return Type.list(sorted);
  },
  // End keysort/2
  // Deps: [:erlang.element/2]

  // Start keystore/4
  "keystore/4": (key, index, tuples, newTuple) => {
    if (
      !Type.isInteger(index) ||
      Type.integerToBigInt(index) < 1n ||
      !Type.isTuple(newTuple)
    ) {
      Interpreter.raiseFunctionClauseError("lists", "keystore", 4, [
        key,
        index,
        tuples,
        newTuple,
      ]);
    }

    if (!Type.isProperList(tuples)) {
      const thirdArg = Type.isList(tuples)
        ? Type.listToArray(tuples).at(-1)
        : tuples;

      Interpreter.raiseFunctionClauseError("lists", "keystore2", 4, [
        key,
        index,
        thirdArg,
        newTuple,
      ]);
    }

    const data = Type.listToArray(tuples);
    const indexNum = Type.integerToNumber(index);

    for (let i = 0; i < data.length; i++) {
      const tuple = data[i];

      if (
        Type.isTuple(tuple) &&
        Type.tupleSize(tuple) >= indexNum &&
        Interpreter.isEqual(Type.tupleGet(tuple, indexNum - 1), key)
      ) {
        const resultData = [
          ...data.slice(0, i),
          newTuple,
          ...data.slice(i + 1),
        ];

        return Type.list(resultData);
      }
    }

    return Type.list([...data, newTuple]);
  },
  // End keystore/4
  // Deps: []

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
