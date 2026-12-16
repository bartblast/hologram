"use strict";

import Erlang from "./erlang.mjs";
import Erlang_Lists from "./lists.mjs";
import Erlang_Maps from "./maps.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Sets = {
  // Start _validate_opts/1
  "_validate_opts/1": (opts) => {
    // The server reads the version option with proplists:get_value/3, so
    // its clause mismatch reports that identity.
    if (!Type.isList(opts)) {
      Interpreter.raiseFunctionClauseError("proplists", "get_value", 3, [
        Type.atom("version"),
        opts,
        Type.integer(2),
      ]);
    }

    // The server reads the pairs one at a time and answers as soon as it finds
    // the option, so an improper list only fails when the read runs past the
    // last pair without having found one - which is where its recursion is
    // handed the tail in place of a list. Options carrying the version are
    // answered before the tail is ever reached.
    const improper = Type.isImproperList(opts);
    const optsItems = improper ? Type.listToArray(opts) : null;
    const pairs = improper ? Type.list(optsItems.slice(0, -1)) : opts;

    const versionOptTuple = Erlang_Lists["keyfind/3"](
      Type.atom("version"),
      Type.integer(1),
      pairs,
    );

    if (improper && Type.isFalse(versionOptTuple)) {
      // The failed call's second arg is the tail the recursion reached.
      Interpreter.raiseFunctionClauseError("proplists", "get_value", 3, [
        Type.atom("version"),
        optsItems.at(-1),
        Type.integer(2),
      ]);
    }

    if (Type.isFalse(versionOptTuple)) {
      throw new HologramInterpreterError(
        "Hologram requires to specify :sets version explicitely",
      );
    }

    const version = Type.tupleGet(versionOptTuple, 1);

    if (Type.isInteger(version)) {
      if (Type.integerToNumber(version) === 2) return;

      if (Type.integerToNumber(version) === 1) {
        throw new HologramInterpreterError(
          "Hologram doesn't support :sets version 1",
        );
      }
    }

    Interpreter.raiseCaseClauseError(version);
  },
  // End _validate_opts/1
  // Deps: [:lists.keyfind/3]

  // Start add_element/2
  "add_element/2": (element, set) => {
    if (!Type.isMap(set)) {
      Interpreter.raiseFunctionClauseError("sets", "add_element", 2, [
        element,
        set,
      ]);
    }

    return Erlang_Maps["put/3"](element, Type.list(), set);
  },
  // End add_element/2
  // Deps: [:maps.put/3]

  // Start del_element/2
  "del_element/2": (element, set) => {
    if (!Type.isMap(set)) {
      Interpreter.raiseFunctionClauseError("sets", "del_element", 2, [
        element,
        set,
      ]);
    }

    return Erlang_Maps["remove/2"](element, set);
  },
  // End del_element/2
  // Deps: [:maps.remove/2]

  // Start filter/2
  "filter/2": (fun, set) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 1 || !Type.isMap(set)) {
      Interpreter.raiseFunctionClauseError("sets", "filter", 2, [fun, set]);
    }

    const predicate = ([key, _value]) => {
      const result = Interpreter.callAnonymousFunctionSync(fun, [key]);

      if (!Type.isBoolean(result)) {
        Erlang["error/1"](Type.tuple([Type.atom("bad_filter"), result]));
      }

      return Type.isTrue(result);
    };

    return Type.map(Type.mapEntries(set).filter(predicate));
  },
  // End filter/2
  // Deps: [:erlang.error/1]

  // Start async filter/2
  "filter@async/2": async (fun, set) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 1 || !Type.isMap(set)) {
      Interpreter.raiseFunctionClauseError("sets", "filter", 2, [fun, set]);
    }

    const entries = [];

    for (const entry of Type.mapEntries(set)) {
      const result = await Interpreter.asyncCallAnonymousFunction(fun, [
        entry[0],
      ]);

      if (!Type.isBoolean(result)) {
        Erlang["error/1"](Type.tuple([Type.atom("bad_filter"), result]));
      }

      if (Type.isTrue(result)) {
        entries.push(entry);
      }
    }

    return Type.map(entries);
  },
  // End async filter/2

  // Start fold/3
  "fold/3": (fun, initialAcc, set) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 2 || !Type.isMap(set)) {
      Interpreter.raiseFunctionClauseError("sets", "fold", 3, [
        fun,
        initialAcc,
        set,
      ]);
    }

    const elements = Erlang_Maps["keys/1"](set);

    return Type.listToArray(elements).reduce((acc, elem) => {
      return Interpreter.callAnonymousFunctionSync(fun, [elem, acc]);
    }, initialAcc);
  },
  // End fold/3
  // Deps: [:maps.keys/1]

  // Start async fold/3
  "fold@async/3": async (fun, initialAcc, set) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 2 || !Type.isMap(set)) {
      Interpreter.raiseFunctionClauseError("sets", "fold", 3, [
        fun,
        initialAcc,
        set,
      ]);
    }

    const elements = Erlang_Maps["keys/1"](set);
    let acc = initialAcc;

    for (const elem of Type.listItems(elements)) {
      acc = await Interpreter.asyncCallAnonymousFunction(fun, [elem, acc]);
    }

    return acc;
  },
  // End async fold/3

  // Start from_list/2
  "from_list/2": (list, opts) => {
    Erlang_Sets["_validate_opts/1"](opts);
    return Erlang_Maps["from_keys/2"](list, Type.list());
  },
  // End from_list/2
  // Deps: [:maps.from_keys/2, :sets._validate_opts/1]

  // Start intersection/2
  "intersection/2": (set1, set2) => {
    if (!Type.isMap(set1) || !Type.isMap(set2)) {
      // The server sizes both sets first, so its clause mismatch reports
      // sets:size/1.
      Interpreter.raiseFunctionClauseError("sets", "size", 1, [
        !Type.isMap(set1) ? set1 : set2,
      ]);
    }

    if (Type.mapSize(set1) <= Type.mapSize(set2)) {
      return Type.map(
        Type.mapEntries(set1).filter(([key]) => Type.mapHas(set2, key)),
      );
    }

    // Keys that share an encoded slot aren't always the same object (a
    // bitstring held as text or as bytes), so the result keeps set1's own
    // entries, in set2's order.
    const set1Entries = new Map(
      Type.mapEntries(set1).map((entry) => [
        Type.encodeMapKey(entry[0]),
        entry,
      ]),
    );

    return Type.map(
      Type.mapKeys(set2)
        .map((key) => set1Entries.get(Type.encodeMapKey(key)))
        .filter((entry) => entry !== undefined),
    );
  },
  // End intersection/2
  // Deps: []

  // Start is_disjoint/2
  "is_disjoint/2": (set1, set2) => {
    if (!Type.isMap(set1) || !Type.isMap(set2)) {
      // The server sizes both sets first, so its clause mismatch reports
      // sets:size/1.
      Interpreter.raiseFunctionClauseError("sets", "size", 1, [
        !Type.isMap(set1) ? set1 : set2,
      ]);
    }

    const [smaller, larger] =
      Type.mapSize(set1) <= Type.mapSize(set2) ? [set1, set2] : [set2, set1];

    for (const key of Type.mapKeys(smaller)) {
      if (Type.mapHas(larger, key)) {
        return Type.boolean(false);
      }
    }

    return Type.boolean(true);
  },
  // End is_disjoint/2
  // Deps: []
  //
  // Start is_element/2
  "is_element/2": (element, set) => {
    if (!Type.isMap(set)) {
      Interpreter.raiseFunctionClauseError("sets", "is_element", 2, [
        element,
        set,
      ]);
    }

    return Erlang_Maps["is_key/2"](element, set);
  },
  // End is_element/2
  // Deps: [:maps.is_key/2]

  // Start is_subset/2
  "is_subset/2": (set1, set2) => {
    if (!Type.isMap(set1)) {
      // The server folds over the first set, so its clause mismatch reports
      // sets:fold/3. The failed call's args contain a sets-internal fun the
      // client cannot mirror, so the frame carries the bare arity.
      Interpreter.raiseFunctionClauseError("sets", "fold", 3);
    }

    if (Type.mapSize(set1) === 0) {
      return Type.boolean(true);
    }

    const set1Items = Type.listToArray(Erlang_Sets["to_list/1"](set1));

    if (!Type.isMap(set2)) {
      // The server checks membership element by element, so its clause
      // mismatch reports sets:is_element/2 with the first element.
      Interpreter.raiseFunctionClauseError("sets", "is_element", 2, [
        set1Items[0],
        set2,
      ]);
    }

    return Type.boolean(
      set1Items.every((item) =>
        Type.isTrue(Erlang_Sets["is_element/2"](item, set2)),
      ),
    );
  },
  // End is_subset/2
  // Deps: [:sets.is_element/2, :sets.to_list/1]

  // Start new/1
  "new/1": (opts) => {
    Erlang_Sets["_validate_opts/1"](opts);
    return Type.map();
  },
  // End new/1
  // Deps: [:sets._validate_opts/1]

  // Start size/1
  "size/1": (set) => {
    if (!Type.isMap(set)) {
      Interpreter.raiseFunctionClauseError("sets", "size", 1, [set]);
    }

    return Erlang["map_size/1"](set);
  },
  // End size/1
  // Deps: [:erlang.map_size/1]

  // Start subtract/2
  "subtract/2": (set1, set2) => {
    if (!Type.isMap(set1)) {
      // The server filters the first set, so its clause mismatch reports
      // sets:filter/2. The failed call's args contain a sets-internal fun
      // the client cannot mirror, so the frame carries the bare arity.
      Interpreter.raiseFunctionClauseError("sets", "filter", 2);
    }

    if (Type.mapSize(set1) === 0) {
      return Type.map();
    }

    if (!Type.isMap(set2)) {
      const firstElement = Type.mapKeys(set1)[0];

      // The server checks membership element by element, so its clause
      // mismatch reports sets:is_element/2 with the first element.
      Interpreter.raiseFunctionClauseError("sets", "is_element", 2, [
        firstElement,
        set2,
      ]);
    }

    return Type.map(
      Type.mapEntries(set1).filter(([key]) => !Type.mapHas(set2, key)),
    );
  },
  // End subtract/2
  // Deps: []

  // Start to_list/1
  "to_list/1": (set) => {
    if (!Type.isMap(set)) {
      Interpreter.raiseFunctionClauseError("sets", "to_list", 1, [set]);
    }

    return Erlang_Maps["keys/1"](set);
  },
  // End to_list/1
  // Deps: [:maps.keys/1]

  // Start union/2
  "union/2": (set1, set2) => {
    if (!Type.isMap(set1) || !Type.isMap(set2)) {
      // The server sizes both sets first, so its clause mismatch reports
      // sets:size/1.
      Interpreter.raiseFunctionClauseError("sets", "size", 1, [
        !Type.isMap(set1) ? set1 : set2,
      ]);
    }

    return Type.map([
      ...Type.mapEntries(set1),
      ...Type.mapEntries(set2).filter(([key]) => !Type.mapHas(set1, key)),
    ]);
  },
  // End union/2
  // Deps: []
};

export default Erlang_Sets;
