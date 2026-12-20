"use strict";

import ERTS from "../erts.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// The tables live in ERTS.etsTables. The ports check the arguments and raise the errors.

const Erlang_Ets = {
  // Start _ms_compile/1
  "_ms_compile/1": (spec) => {
    // Compiles a match specification in the table dialect, the way OTP's db_match_set_lint() and
    // db_match_compile() in erl_db_util.c do. Returns {errors}, each error text as an array of
    // bytes, in the order the BEAM lists them, or {program}, whose run(term) gives the result of
    // the first clause that matches the term, or undefined when none does. The spec is checked and
    // compiled once, so running the program only matches against what's compiled here. Throws
    // HologramInterpreterError for a clause that holds what Hologram can't compile yet.

    const errors = [];

    const addError = (text) =>
      errors.push(Array.from(ERTS.utf8Encoder.encode(text)));

    if (!Type.isList(spec) || Type.isEmptyList(spec)) {
      addError("Match programs are not in a list.");
      return {errors};
    }

    if (!Type.isProperList(spec)) {
      addError("Match programs are not in a proper list.");
      return {errors};
    }

    const clauses = Type.listToArray(spec);

    // The BEAM checks the shape of every clause before it compiles any.
    for (const clause of clauses) {
      if (!Type.isTuple(clause) || Type.tupleSize(clause) !== 3) {
        addError("Match program part is not a tuple of arity 3.");
        return {errors};
      }
    }

    const isComposite = (term) =>
      Type.isTuple(term) ||
      Type.isMap(term) ||
      (Type.isList(term) && !Type.isEmptyList(term));

    // A '$' followed by decimal digits with no leading zero.
    const isVariableShaped = (term) => {
      if (!Type.isAtom(term)) {
        return false;
      }

      const name = Type.atomToString(term);

      if (name.length < 2 || name[0] !== "$") {
        return false;
      }

      if (name[1] === "0") {
        return name.length === 2;
      }

      for (let i = 1; i < name.length; ++i) {
        if (name[i] < "0" || name[i] > "9") {
          return false;
        }
      }

      return true;
    };

    const isSpecialExpressionAtom = (term) =>
      Type.isAtom(term) &&
      (Type.atomToString(term) === "$_" || Type.atomToString(term) === "$$");

    const compiledClauses = [];

    for (const clause of clauses) {
      const [head, guards, body] = Type.tupleToArray(clause);

      // What the clause holds that Hologram can't compile yet. It's thrown after the clause
      // compiled, even when the clause has errors, since the part Hologram can't read can hold
      // errors of its own, or end the clause before the errors found here.
      let unsupported = null;

      const compileHead = () => {
        if (Type.isAtom(head) && Type.atomToString(head) === "_") {
          return () => true;
        }

        if (isComposite(head)) {
          unsupported ??=
            "tuple, list and map heads in match specifications are not yet implemented in Hologram";
        } else if (isVariableShaped(head)) {
          unsupported ??=
            "variables in match specifications are not yet implemented in Hologram";
        }

        return (term) => Interpreter.isStrictlyEqual(term, head);
      };

      const compileExpression = (expression) => {
        if (isComposite(expression)) {
          unsupported ??=
            "tuples, lists and maps in match specification guards and bodies are not yet implemented in Hologram";
        } else if (
          isVariableShaped(expression) ||
          isSpecialExpressionAtom(expression)
        ) {
          unsupported ??=
            "variables in match specifications are not yet implemented in Hologram";
        }

        return () => expression;
      };

      // Mirrors compile_guard_expr(): an error doesn't end the clause.
      const compileExpressions = (expressions) => {
        if (Type.isEmptyList(expressions)) {
          return [];
        }

        if (!Type.isList(expressions)) {
          addError("Match expression is not a list.");
          return [];
        }

        const compiled = [];

        let headsLeft =
          Type.listLength(expressions) -
          (Type.isProperList(expressions) ? 0 : 1);

        for (const item of Type.listItems(expressions)) {
          if (headsLeft-- === 0) {
            addError("Match expression is not a proper list.");
            break;
          }

          compiled.push(compileExpression(item));
        }

        return compiled;
      };

      const matchesHead = compileHead();
      const compiledGuards = compileExpressions(guards);

      let compiledBody = null;

      if (!Type.isList(body) || Type.isEmptyList(body)) {
        addError("Body clause does not return anything.");
      } else {
        compiledBody = compileExpressions(body);
      }

      if (unsupported !== null) {
        throw new HologramInterpreterError(unsupported);
      }

      // The BEAM compiles no clause after one with errors.
      if (errors.length > 0) {
        return {errors};
      }

      compiledClauses.push({matchesHead, compiledGuards, compiledBody});
    }

    const run = (term) => {
      for (const {
        matchesHead,
        compiledGuards,
        compiledBody,
      } of compiledClauses) {
        if (
          !matchesHead(term) ||
          !compiledGuards.every((guard) => Type.isTrue(guard(term)))
        ) {
          continue;
        }

        let result;

        for (const expression of compiledBody) {
          result = expression(term);
        }

        return result;
      }

      return undefined;
    };

    return {program: {run}};
  },
  // End _ms_compile/1
  // Deps: []

  // Start delete/1
  "delete/1": (tableId) => {
    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "delete",
        [tableId],
        undefined,
        table,
      );
    }

    ERTS.etsTables.delete(table);

    return Type.boolean(true);
  },
  // End delete/1
  // Deps: []

  // Start delete/2
  "delete/2": (tableId, key) => {
    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "delete",
        [tableId, key],
        undefined,
        table,
      );
    }

    table.delete(key);

    return Type.boolean(true);
  },
  // End delete/2
  // Deps: []

  // Start insert/2
  "insert/2": (tableId, objectOrObjects) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "insert",
        [tableId, objectOrObjects],
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    // A keypos below 1, which a very high one is cut to, is in no tuple. On the BEAM a keypos of 0
    // crashes the VM here, so there's nothing to match.
    const isStorable = (term) =>
      Type.isTuple(term) &&
      table.keypos >= 1 &&
      Type.tupleSize(term) >= table.keypos;

    if (!Type.isList(objectOrObjects)) {
      if (!isStorable(objectOrObjects)) {
        raiseBadarg();
      }

      table.insert(objectOrObjects);

      return Type.boolean(true);
    }

    if (!Type.isProperList(objectOrObjects)) {
      raiseBadarg();
    }

    const objects = Type.listToArray(objectOrObjects);

    // All are checked before any is stored, because either all of them are inserted or none.
    if (!objects.every(isStorable)) {
      raiseBadarg();
    }

    for (const object of objects) {
      table.insert(object);
    }

    return Type.boolean(true);
  },
  // End insert/2
  // Deps: []

  // Start lookup/2
  "lookup/2": (tableId, key) => {
    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "lookup",
        [tableId, key],
        undefined,
        table,
      );
    }

    return Type.list(table.lookup(key));
  },
  // End lookup/2
  // Deps: []

  // Start new/2
  "new/2": (name, options) => {
    // The highest keypos the BEAM takes, 2^59 - 1
    const MAX_KEYPOS = 576460752303423487n;

    const MAX_LOCK_COUNT = 32768;

    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "new",
        [name, options],
        undefined,
        cause,
      );

    const isLocalPid = (term) =>
      Type.isPid(term) &&
      term.node === ERTS.nodeTable.CLIENT_NODE &&
      term.segments[2] === 0;

    if (!Type.isAtom(name) || !Type.isProperList(options)) {
      raiseBadarg();
    }

    const settings = {
      heir: null,
      isNamed: false,
      keypos: 1,
      name,
      protection: "protected",
      type: "set",
    };

    // Whether the last write_concurrency option gives a number of locks
    let hasFixedLocks = false;

    const isAtomNamed = (term, text) =>
      Type.isAtom(term) && Type.atomToString(term) === text;

    // An undocumented debug option
    const isFixedLocks = (term) => {
      if (
        !Type.isTuple(term) ||
        Type.tupleSize(term) !== 2 ||
        !isAtomNamed(Type.tupleGet(term, 0), "debug_hash_fixed_number_of_locks")
      ) {
        return false;
      }

      const count = Type.tupleGet(term, 1);

      return Type.isInteger(count) && count >= 1 && count <= MAX_LOCK_COUNT;
    };

    // These return false for an option that isn't valid.

    const applyAtom = (option) => {
      const optionName = Type.atomToString(option);

      switch (optionName) {
        case "bag":
        case "duplicate_bag":
        case "ordered_set":
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          settings.type = optionName;
          return true;

        case "private":
        case "public":
          settings.protection = optionName;
          return true;

        case "named_table":
          settings.isNamed = true;
          return true;

        // The BEAM ignores the names of the defaults, so they don't undo an earlier option.
        case "protected":
        case "set":
          return true;

        // Only saves memory on the BEAM
        case "compressed":
          return true;

        default:
          return false;
      }
    };

    const applyPair = (key, value) => {
      switch (Type.atomToString(key)) {
        case "heir":
          if (isLocalPid(value)) {
            settings.heir = {pid: value, data: null};
            return true;
          }

          settings.heir = null;
          return isAtomNamed(value, "none");

        case "keypos":
          if (!Type.isInteger(value) || value < 1 || value > MAX_KEYPOS) {
            return false;
          }

          // The BEAM keeps it as a signed 32-bit integer, so it can end up as 0 or negative.
          settings.keypos = Number(
            BigInt.asIntN(32, Type.integerToBigInt(value)),
          );
          return true;

        // These only tune the speed on the BEAM

        case "decentralized_counters":
        case "read_concurrency":
          return Type.isBoolean(value);

        case "write_concurrency":
          hasFixedLocks = isFixedLocks(value);

          return (
            hasFixedLocks || Type.isBoolean(value) || isAtomNamed(value, "auto")
          );

        default:
          return false;
      }
    };

    const applyOption = (option) => {
      if (Type.isAtom(option)) {
        return applyAtom(option);
      }

      if (!Type.isTuple(option) || Type.tupleSize(option) < 2) {
        return false;
      }

      const key = Type.tupleGet(option, 0);

      if (!Type.isAtom(key)) {
        return false;
      }

      const value = Type.tupleGet(option, 1);

      if (Type.tupleSize(option) === 2) {
        return applyPair(key, value);
      }

      if (
        Type.tupleSize(option) === 3 &&
        Type.atomToString(key) === "heir" &&
        isLocalPid(value)
      ) {
        settings.heir = {pid: value, data: Type.tupleGet(option, 2)};
        return true;
      }

      return false;
    };

    for (const option of Type.listItems(options)) {
      if (!applyOption(option)) {
        raiseBadarg();
      }
    }

    // An ordered set has no hash table to lock.
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    if (hasFixedLocks && settings.type === "ordered_set") {
      raiseBadarg();
    }

    const table = ERTS.etsTables.create(settings);

    if (table === null) {
      raiseBadarg("already_exists");
    }

    return table.id;
  },
  // End new/2
  // Deps: []
};

export default Erlang_Ets;
