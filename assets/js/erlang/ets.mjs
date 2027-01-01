"use strict";

import Bitstring from "../bitstring.mjs";
import Erlang from "./erlang.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// The tables live in ERTS.etsTables. The ports check the arguments and raise the errors.

const Erlang_Ets = {
  // Start _info_item/2
  "_info_item/2": (table, itemName) => {
    // Takes an EtsTable and the text of an info item, and returns the item's value, or null when
    // there's no such item.

    // {Time, [{Pid, Count}]} with one of the times of the first fixation, or false. The BEAM gives
    // the processes in no defined order, here they're in the order they fixed the table.
    const fixationInfo = (timeName) => {
      if (table.fixedAt === null) {
        return Type.boolean(false);
      }

      const processes = Array.from(table.fixations, ([pid, count]) =>
        Type.tuple([pid, Type.integer(count)]),
      );

      return Type.tuple([table.fixedAt[timeName], Type.list(processes)]);
    };

    const statsInfo = () => {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      if (table.type === "ordered_set") {
        // The BEAM keeps one with write concurrency in a tree of trees, and gives the numbers of its
        // route nodes and base nodes and its depth. These are the ones of a new table.
        return table.writeConcurrency === false
          ? Type.boolean(false)
          : Type.tuple([Type.integer(0), Type.integer(1), Type.integer(0)]);
      }

      const stats = table.stats();

      return Type.tuple([
        Type.integer(table.slotCount()),
        Type.float(stats.average),
        Type.float(stats.standardDeviation),
        Type.float(stats.expectedStandardDeviation),
        Type.integer(stats.min),
        Type.integer(stats.max),
        Type.integer(stats.keptCount),
        Type.integer(stats.lockCount),
      ]);
    };

    const writeConcurrencyInfo = () => {
      const {writeConcurrency} = table;

      switch (typeof writeConcurrency) {
        case "boolean":
          return Type.boolean(writeConcurrency);

        case "number":
          return Type.tuple([
            Type.atom("debug_hash_fixed_number_of_locks"),
            Type.integer(writeConcurrency),
          ]);

        default:
          return Type.atom(writeConcurrency);
      }
    };

    switch (itemName) {
      // The BEAM's reference counted binaries that the objects hold, which the client doesn't have.
      case "binary":
        return Type.list();

      case "compressed":
        return Type.boolean(table.isCompressed);

      // An undocumented debug item, which prints the table straight to the VM's stdout.
      case "data":
        throw new HologramInterpreterError(
          "the :data ETS info item is not yet implemented in Hologram",
          {isUnported: true},
        );

      case "decentralized_counters":
        return Type.boolean(table.hasDecentralizedCounters);

      case "fixed":
        return Type.boolean(table.fixations.size > 0);

      case "heir":
        return table.heir?.pid ?? Type.atom("none");

      case "id":
        return table.reference;

      case "keypos":
        return Type.integer(table.keypos);

      // In words of 8 bytes, the word size :erlang.system_info/1 gives. It's a rough estimate.
      case "memory":
        return Type.integer(Math.ceil(table.memorySize() / 8));

      case "name":
        return table.name;

      case "named_table":
        return Type.boolean(table.isNamed);

      case "node":
        return Type.atom(ERTS.nodeTable.CLIENT_NODE);

      case "owner":
        return table.owner;

      case "protection":
        return Type.atom(table.protection);

      case "read_concurrency":
        return Type.boolean(table.hasReadConcurrency);

      case "safe_fixed":
        return fixationInfo("timestamp");

      case "safe_fixed_monotonic_time":
        return fixationInfo("monotonic");

      case "size":
        return Type.integer(table.size);

      case "stats":
        return statsInfo();

      case "type":
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        return Type.atom(table.type);

      case "write_concurrency":
        return writeConcurrencyInfo();

      default:
        return null;
    }
  },
  // End _info_item/2
  // Deps: []

  // Start _lookup_element/1
  "_lookup_element/1": (args) => {
    // Takes the args of lookup_element/3 or lookup_element/4.

    // The highest position the BEAM takes, 2^59 - 1
    const MAX_POSITION = 576460752303423487n;

    const [tableId, key, position, defaultValue] = args;

    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "lookup_element",
        args,
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    if (!Type.isInteger(position) || position < 1 || position > MAX_POSITION) {
      raiseBadarg();
    }

    const objects = table.lookup(key);

    if (objects.length === 0) {
      return args.length === 4 ? defaultValue : raiseBadarg("badkey");
    }

    // The BEAM keeps it as a signed 32-bit integer, so it can end up as 0 or negative.
    const index = Number(BigInt.asIntN(32, Type.integerToBigInt(position))) - 1;

    if (
      index < 0 ||
      objects.some((object) => index >= Type.tupleSize(object))
    ) {
      raiseBadarg();
    }

    const elements = objects.map((object) => Type.tupleGet(object, index));

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return table.type === "bag" || table.type === "duplicate_bag"
      ? Type.list(elements)
      : elements[0];
  },
  // End _lookup_element/1
  // Deps: []

  // Start _ms_compile/1
  "_ms_compile/1": (spec) => {
    // Compiles a match specification in the table dialect, the way OTP's db_match_set_lint() and
    // db_match_compile() in erl_db_util.c do. Returns {errors, reason}, each error text as an array
    // of bytes, in the order the BEAM lists them, or {program}, whose run(term) gives the result of
    // the first clause that matches the term, or undefined when none does, and whose
    // candidates(table) gives the objects of the table to run it on. For a walk that reads the
    // objects one by one, the program also has the two functions candidates() is built on:
    // keyBounds(table) and compareRangeEnd(end, objectKey). The spec is checked and compiled once,
    // so running the program only matches against what's compiled here: a head becomes a flat list
    // of steps, and a guard or body expression a flat list of instructions, both run in a loop, so
    // neither compiling nor running recurses.
    // The reason is what ets:select/2 and the other functions that compile a spec raise with. It goes
    // by the first error: "system_limit" when it's the one for excessive nesting, "badarg" when it's
    // any other.

    // The BEAM formats an error with a term in it into a buffer of 100 bytes (DMC_ERR_STR_LEN), the
    // last one a NUL, and cuts what doesn't fit, even in the middle of a UTF-8 sequence.
    const MAX_ERROR_BYTE_COUNT = 99;

    // How deep a part of a guard or body expression can be. The BEAM's limit is in bytes of the C
    // stack, so it depends on the platform, the OTP version, the shape of the term and the +sss flag.
    // By default, the deepest that pass on macOS are 1,297 {{}} tuples, 1,869 list cells and 1,513
    // maps on OTP 29, and 1,324, 1,869 and 1,513 on OTP 27. For Linux the numbers are calculated from
    // the stack frames of the OTP 29.2 builds, not measured: about 4,890 {{}} tuples, 4,240 list
    // cells and 1,800 maps on x86-64, and about 4,540 tuples and 4,000 list cells on arm64. The limit
    // here is well above the highest of them, since refusing a spec that works on the BEAM is worse
    // than building one the BEAM refuses, which is what happens between the two limits. A BEAM with a
    // bigger stack (+sss) can still accept more. A long flat list gives an error on both, but the
    // text can name another element.
    const MAX_NESTING_DEPTH = 8000;

    const isNodeTerm = (term) =>
      Type.isPid(term) || Type.isPort(term) || Type.isReference(term);

    const isNonNegativeInteger = (term) => Type.isInteger(term) && term >= 0;

    // An integer 0 is always the JS number 0, never 0n.
    const isNonzeroInteger = (term) => Type.isInteger(term) && term !== 0;

    const isNonzeroNumber = (term) =>
      Type.isFloat(term)
        ? Type.floatToNumber(term) !== 0
        : isNonzeroInteger(term);

    const isTupleOrBitstring = (term) =>
      Type.isTuple(term) || Type.isBitstring(term);

    // The functions a guard or body can call, the DBIF_ALL rows of guard_tab in erl_db_util.c. Each
    // has the predicates its arguments must pass, null for an argument that can be any term, or null
    // when no argument is checked. A call whose argument fails one fails without calling the port,
    // since a port that raises builds a whole error, which is about 1,000 times slower than the
    // check. A predicate can only refuse what the port raises on. One that lets more through is only
    // slower. They mirror Hologram.Compiler.Bytecode.GuardChecks.
    const FUNCTIONS = {
      "*/2": [Type.isNumber, Type.isNumber],
      "+/1": [Type.isNumber],
      "+/2": [Type.isNumber, Type.isNumber],
      "-/1": [Type.isNumber],
      "-/2": [Type.isNumber, Type.isNumber],
      "//2": [Type.isNumber, isNonzeroNumber],
      "/=/2": null,
      "</2": null,
      "=/=/2": null,
      "=:=/2": null,
      "=</2": null,
      "==/2": null,
      ">/2": null,
      ">=/2": null,
      "abs/1": [Type.isNumber],
      "band/2": [Type.isInteger, Type.isInteger],
      "binary_part/2": [Type.isBinary, Type.isTuple],
      "binary_part/3": [Type.isBinary, Type.isInteger, Type.isInteger],
      "bit_size/1": [Type.isBitstring],
      "bnot/1": [Type.isInteger],
      "bor/2": [Type.isInteger, Type.isInteger],
      "bsl/2": [Type.isInteger, Type.isInteger],
      "bsr/2": [Type.isInteger, Type.isInteger],
      "bxor/2": [Type.isInteger, Type.isInteger],
      "byte_size/1": [Type.isBitstring],
      "ceil/1": [Type.isNumber],
      "div/2": [Type.isInteger, isNonzeroInteger],
      "element/2": [Type.isInteger, Type.isTuple],
      "float/1": [Type.isNumber],
      "floor/1": [Type.isNumber],
      "hd/1": [Type.isNonemptyList],
      "is_atom/1": null,
      "is_binary/1": null,
      "is_bitstring/1": null,
      "is_boolean/1": null,
      "is_float/1": null,
      "is_function/1": null,
      "is_function/2": [null, isNonNegativeInteger],
      "is_integer/1": null,
      "is_integer/3": [null, Type.isInteger, Type.isInteger],
      "is_list/1": null,
      "is_map/1": null,
      "is_map_key/2": [null, Type.isMap],
      "is_number/1": null,
      "is_pid/1": null,
      "is_port/1": null,
      "is_record/3": [null, Type.isAtom, null],
      "is_reference/1": null,
      "is_tuple/1": null,
      "length/1": [Type.isProperList],
      "map_get/2": [null, Type.isMap],
      "map_size/1": [Type.isMap],
      "max/2": null,
      "min/2": null,
      "node/0": null,
      "node/1": [isNodeTerm],
      "not/1": [Type.isBoolean],
      "rem/2": [Type.isInteger, isNonzeroInteger],
      "round/1": [Type.isNumber],
      "size/1": [isTupleOrBitstring],
      "tl/1": [Type.isNonemptyList],
      "trunc/1": [Type.isNumber],
      "tuple_size/1": [Type.isTuple],
      "xor/2": [Type.isBoolean, Type.isBoolean],
    };

    // What must hold between the arguments, once they pass the predicates. Only the functions whose
    // guards commonly fail this way are here, like one that reads a key some objects don't have. A
    // relation can only refuse what the port raises on too.
    const RELATIONS = {
      "element/2": (index, tuple) =>
        index >= 1 && index <= Type.tupleSize(tuple),
      "map_get/2": (key, map) => Type.mapHas(map, key),
    };

    // The functions of guard_tab that only the trace dialect can call
    const TRACE_FUNCTIONS = ["get_tcw/0", "set_tcw/1", "set_tcw_fake/1"];

    // The special forms that only the trace dialect can use, whatever their arity
    const TRACE_FORMS = [
      "caller",
      "caller_line",
      "current_stacktrace",
      "disable_trace",
      "display",
      "enable_trace",
      "exception_trace",
      "get_seq_token",
      "is_seq_trace",
      "message",
      "process_dump",
      "return_trace",
      "set_seq_token",
      "silent",
      "trace",
    ];

    const errors = [];
    let reason = null;

    const addError = (text) => {
      reason ??= "badarg";
      errors.push(Array.from(ERTS.utf8Encoder.encode(text)));
    };

    if (!Type.isList(spec) || Type.isEmptyList(spec)) {
      addError("Match programs are not in a list.");
      return {errors, reason};
    }

    if (!Type.isProperList(spec)) {
      addError("Match programs are not in a proper list.");
      return {errors, reason};
    }

    const clauses = Type.listToArray(spec);

    // The BEAM checks the shape of every clause before it compiles any.
    for (const clause of clauses) {
      if (!Type.isTuple(clause) || Type.tupleSize(clause) !== 3) {
        addError("Match program part is not a tuple of arity 3.");
        return {errors, reason};
      }
    }

    const isComposite = (term) =>
      Type.isTuple(term) ||
      Type.isMap(term) ||
      (Type.isList(term) && !Type.isEmptyList(term));

    // The terms nested directly in a term, or null for one that holds none. A native record holds its
    // module, name and field names too, since the BEAM renumbers the variable-shaped atoms in them.
    // A fun holds none, since the BEAM leaves the ones in its env as they are.
    const childrenOf = (term) => {
      if (Type.isTuple(term)) {
        return Type.tupleToArray(term);
      }

      if (Type.isMap(term)) {
        return Type.mapEntries(term).flat();
      }

      if (Type.isList(term) && !Type.isEmptyList(term)) {
        return Type.listToArray(term);
      }

      if (Type.isNativeRecord(term)) {
        return [
          Type.nativeRecordModule(term),
          Type.nativeRecordName(term),
          ...Type.nativeRecordFieldNames(term),
          ...Type.nativeRecordValues(term),
        ];
      }

      return null;
    };

    // The number of a variable, or -1 for a term that isn't one, as db_is_variable() gives it: a
    // '$' followed by decimal digits with no leading zero, read into a signed 32-bit number that
    // wraps, so '$4294967297' is '$1' and '$2147483648' is a plain atom.
    const variableNumber = (term) => {
      if (!Type.isAtom(term)) {
        return -1;
      }

      const name = Type.atomToString(term);

      if (name.length < 2 || name[0] !== "$") {
        return -1;
      }

      if (name[1] === "0") {
        return name.length === 2 ? 0 : -1;
      }

      let number = 0;

      for (let i = 1; i < name.length; ++i) {
        if (name[i] < "0" || name[i] > "9") {
          return -1;
        }

        number = (Math.imul(number, 10) + (name.charCodeAt(i) - 48)) | 0;
      }

      return number;
    };

    const isAtomNamed = (term, name) =>
      Type.isAtom(term) && Type.atomToString(term) === name;

    // When a head holds a variable numbered 25 or more, the BEAM numbers every variable-shaped atom
    // in the whole spec again from '$0', in the order of their numbers, and compiles the spec again
    // (match_compact()). That keeps the order of the variables, so the client binds them by their
    // own numbers, and only the variable-shaped atoms taken as they are, those in a head's map
    // keys, in native records, in {const, T} and in the terms the errors print, change. An atom that
    // is the whole guards or body of a clause isn't counted, since dmc_one_term() never puts it in
    // the buffer that match_compact() scans. Gives each variable number in the spec its new atom.
    const renumberVariables = () => {
      const numbers = new Set();

      const stack = clauses.flatMap((clause) => {
        const [head, guards, body] = Type.tupleToArray(clause);
        return [head, ...[guards, body].filter((term) => !Type.isAtom(term))];
      });

      while (stack.length > 0) {
        const term = stack.pop();
        const children = childrenOf(term);

        if (children !== null) {
          for (const child of children) {
            stack.push(child);
          }
        } else if (variableNumber(term) >= 0) {
          numbers.add(variableNumber(term));
        }
      }

      const sorted = [...numbers].sort((number1, number2) => number1 - number2);

      return new Map(
        sorted.map((number, rank) => [number, Type.atom("$" + rank)]),
      );
    };

    // Gives a term that holds no others, renamed when it's a variable-shaped atom.
    const renameLeaf = (term, renamed) =>
      renamed.get(variableNumber(term)) ?? term;

    // Rebuilds the term with its variable-shaped atoms renamed, those in a native record's module,
    // name and field names included. Gives the term as it is when renamed is null.
    const renameVariables = (root, renamed) => {
      if (renamed === null) {
        return root;
      }

      // The BEAM renames the module, name and field names of a native record in place, which leaves a
      // record that is == to a new one with the same parts but not =:=, so the two don't match in a
      // head. The one built here is =:= to the new one, and matches it.
      const build = (term, items) => {
        if (Type.isTuple(term)) {
          return Type.tuple(items);
        }

        if (Type.isMap(term)) {
          const pairs = [];

          for (let i = 0; i < items.length; i += 2) {
            pairs.push([items[i], items[i + 1]]);
          }

          return Type.map(pairs);
        }

        if (Type.isNativeRecord(term)) {
          const [module, name, ...fields] = items;
          const fieldCount = fields.length / 2;

          const definition = Type.sharedNativeRecordDefinition(
            module,
            name,
            Type.nativeRecordIsExported(term),
            fields.slice(0, fieldCount),
          );

          return Type.nativeRecord(definition, fields.slice(fieldCount));
        }

        return Type.isProperList(term)
          ? Type.list(items)
          : Type.improperList(items);
      };

      const rootChildren = childrenOf(root);

      if (rootChildren === null) {
        return renameLeaf(root, renamed);
      }

      const stack = [{term: root, children: rootChildren, index: 0, items: []}];

      for (;;) {
        const frame = stack.at(-1);

        if (frame.index === frame.children.length) {
          const built = build(frame.term, frame.items);
          stack.pop();

          if (stack.length === 0) {
            return built;
          }

          stack.at(-1).items.push(built);
          continue;
        }

        const child = frame.children[frame.index++];
        const children = childrenOf(child);

        if (children === null) {
          frame.items.push(renameLeaf(child, renamed));
        } else {
          stack.push({term: child, children, index: 0, items: []});
        }
      }
    };

    // compileHead() gives it when the spec has to be compiled again with its variables renumbered.
    const RESTART = Symbol("restart");

    // Compiles a head into steps, in the order the BEAM's head walk takes the parts: a container's
    // nested terms first to last, those that are containers themselves put aside on a stack and
    // taken last first once the container is done, and a list's tail right after its head. Each
    // step takes the state of a match, {current, stack, bindings}, and returns false when the term
    // doesn't match. Gives {steps}, {error} or RESTART, and adds the head's variables to the given
    // set.
    const compileHead = (head, renamed, boundNumbers) => {
      const steps = [];
      const pending = [];

      // Gives what to do with a nested term that a step reads, or null when there's nothing to do.
      const compileNested = (term) => {
        if (isComposite(term)) {
          pending.push(term);

          return (value, state) => {
            state.stack.push(value);
            return true;
          };
        }

        if (isAtomNamed(term, "_")) {
          return null;
        }

        const number = variableNumber(term);

        if (number < 0) {
          // Only a native record has anything to rename here. It's compared as a whole.
          const matchedTerm = renameVariables(term, renamed);

          return (value) => Interpreter.isStrictlyEqual(value, matchedTerm);
        }

        if (number >= 25 && renamed === null) {
          return RESTART;
        }

        if (boundNumbers.has(number)) {
          return (value, state) =>
            Interpreter.isStrictlyEqual(value, state.bindings.get(number));
        }

        boundNumbers.add(number);

        return (value, state) => {
          state.bindings.set(number, value);
          return true;
        };
      };

      let term = head;

      for (;;) {
        if (Type.isTuple(term)) {
          const size = Type.tupleSize(term);

          steps.push(
            (state) =>
              Type.isTuple(state.current) &&
              Type.tupleSize(state.current) === size,
          );

          for (let index = 0; index < size; ++index) {
            const action = compileNested(Type.tupleGet(term, index));

            if (action === RESTART) {
              return RESTART;
            }

            if (action !== null) {
              steps.push((state) =>
                action(Type.tupleGet(state.current, index), state),
              );
            }
          }
        } else if (Type.isMap(term)) {
          // The term needs at least as many keys as the head, as on the BEAM, even when two keys
          // of the head turn into the same key once the variables are renumbered.
          const size = Type.mapSize(term);

          steps.push(
            (state) =>
              Type.isMap(state.current) && Type.mapSize(state.current) >= size,
          );

          for (const [key, value] of Type.mapEntries(term)) {
            if (variableNumber(key) >= 0) {
              return {error: "Variable found in map key."};
            }

            if (isAtomNamed(key, "_")) {
              return {error: "Underscore found in map key."};
            }

            const action = compileNested(value);

            if (action === RESTART) {
              return RESTART;
            }

            // Keys match exactly, as map keys do: 1.0 doesn't find 1.
            const matchedKey = renameVariables(key, renamed);

            steps.push((state) => {
              const found = Type.mapGet(state.current, matchedKey);

              return (
                found !== undefined && (action === null || action(found, state))
              );
            });
          }
        } else if (Type.isList(term) && !Type.isEmptyList(term)) {
          steps.push(
            (state) =>
              Type.isList(state.current) && !Type.isEmptyList(state.current),
          );

          const action = compileNested(Type.listHead(term));

          if (action === RESTART) {
            return RESTART;
          }

          if (action !== null) {
            steps.push((state) => action(Type.listHead(state.current), state));
          }

          steps.push((state) => {
            state.current = Type.listTail(state.current);
            return true;
          });

          term = Type.listTail(term);
          continue;
        } else {
          const action = compileNested(term);

          if (action === RESTART) {
            return RESTART;
          }

          if (action !== null) {
            steps.push((state) => action(state.current, state));
          }
        }

        if (pending.length === 0) {
          return {steps};
        }

        term = pending.pop();

        steps.push((state) => {
          state.current = state.stack.pop();
          return true;
        });
      }
    };

    // The BEAM keeps a map with up to this many keys as a flat map, and a bigger one as a hash trie,
    // whose parts it compiles in another order.
    const FLAT_MAP_MAX_SIZE = 32;

    // Takes a container's parts off the stack of values and pushes the container.
    const buildContainer = ({op, partCount}, values) => {
      if (op === "cons") {
        const tail = values.pop();
        const head = values.pop();
        values.push(Type.cons(head, tail));

        return;
      }

      // The parts were pushed last to first, except those of a big map.
      const parts = [];

      for (let i = 0; i < partCount; ++i) {
        parts.push(values.pop());
      }

      if (op === "tuple") {
        values.push(Type.tuple(parts));
        return;
      }

      // A big map's parts were pushed entry by entry, each key before its value.
      if (op === "bigMap") {
        const entries = [];

        for (let i = partCount - 1; i > 0; i -= 2) {
          entries.push([parts[i], parts[i - 1]]);
        }

        values.push(Type.map(entries));
        return;
      }

      // A flat map's parts are its keys and then its values.
      const size = partCount / 2;

      values.push(
        Type.map(parts.slice(0, size).map((key, i) => [key, parts[size + i]])),
      );
    };

    // Adds the instruction that builds a container, or builds the container right away when all of
    // its parts are constants, as the BEAM does.
    const addBuildInstruction = (instructions, instruction) => {
      const partsStart = instructions.length - instruction.partCount;

      for (let i = partsStart; i < instructions.length; ++i) {
        if (instructions[i].op !== "constant") {
          instructions.push(instruction);
          return;
        }
      }

      const values = instructions
        .splice(partsStart)
        .map((part) => part.constant);
      buildContainer(instruction, values);
      instructions.push({op: "constant", constant: values[0]});
    };

    // Gives the value of a function call, or undefined when the call fails.
    const callFunction = (key, args) => {
      const predicates = FUNCTIONS[key];

      if (
        predicates !== null &&
        !predicates.every(
          (predicate, i) => predicate === null || predicate(args[i]),
        )
      ) {
        return undefined;
      }

      if (RELATIONS[key]?.(...args) === false) {
        return undefined;
      }

      try {
        return Erlang[key](...args);
      } catch (error) {
        if (error instanceof HologramBoxedError) {
          return undefined;
        }

        throw error;
      }
    };

    // Gives the value of an and or an or, or undefined when any operand isn't a boolean, also when
    // another one decides the result.
    const combineBooleans = (op, operands) => {
      if (!operands.every((operand) => Type.isBoolean(operand))) {
        return undefined;
      }

      return Type.boolean(
        op === "and"
          ? operands.every((operand) => Type.isTrue(operand))
          : operands.some((operand) => Type.isTrue(operand)),
      );
    };

    // A function call or a special form that fails gives 'EXIT' in a body, and the rest of the
    // expression goes on. In a guard it ends the evaluation, which then gives undefined.
    const evaluate = (instructions, term, bindings, isGuard) => {
      const values = [];

      for (let index = 0; index < instructions.length; ++index) {
        const instruction = instructions[index];

        switch (instruction.op) {
          case "constant":
            values.push(instruction.constant);
            break;

          case "variable":
            values.push(bindings.get(instruction.number));
            break;

          case "wholeTerm":
            values.push(term);
            break;

          case "allBindings":
            values.push(
              Type.list(
                instruction.numbers.map((number) => bindings.get(number)),
              ),
            );
            break;

          case "self":
            values.push(Erlang["self/0"]());
            break;

          case "and":
          case "call":
          case "or": {
            const args = [];

            // The arguments were pushed last to first.
            for (let i = 0; i < instruction.arity; ++i) {
              args.push(values.pop());
            }

            const value =
              instruction.op === "call"
                ? callFunction(instruction.key, args)
                : combineBooleans(instruction.op, args);

            if (value === undefined && isGuard) {
              return undefined;
            }

            values.push(value ?? Type.atom("EXIT"));
            break;
          }

          // Comes after each operand of an andalso or an orelse but the last. The operand that
          // decides the result stays as the form's value, and the operands after it are skipped.
          case "jump": {
            const operand = values.at(-1);

            if (!Type.isBoolean(operand)) {
              if (isGuard) {
                return undefined;
              }

              values[values.length - 1] = Type.atom("EXIT");
              index = instruction.end.index;
            } else if (Type.isTrue(operand) === instruction.decidingValue) {
              index = instruction.end.index;
            } else {
              values.pop();
            }

            break;
          }

          // Only marks where the jumps of an andalso or an orelse go.
          case "end":
            break;

          default:
            buildContainer(instruction, values);
        }
      }

      return values[0];
    };

    // Compiles the clauses, or gives RESTART to compile them again with the variables renumbered.
    const compileClauses = (renamed) => {
      const compiledClauses = [];

      // Adds an error whose text has a term in it, printed with its variables renumbered. They're
      // renamed while printing, since the BEAM renames them in place, so a map keeps the order of
      // its keys, and the keys that became equal.
      const addTermError = (prefix, term, suffix, errorReason = "badarg") => {
        const printedTerm = Erlang_Ets["_ms_print_term/3"](
          term,
          MAX_ERROR_BYTE_COUNT,
          (atom) => (renamed === null ? atom : renameLeaf(atom, renamed)),
        );

        const bytes = [
          ...ERTS.utf8Encoder.encode(prefix),
          ...printedTerm,
          ...ERTS.utf8Encoder.encode(suffix),
        ];

        reason ??= errorReason;
        errors.push(bytes.slice(0, MAX_ERROR_BYTE_COUNT));
      };

      for (const clause of clauses) {
        const [head, guards, body] = Type.tupleToArray(clause);

        const boundNumbers = new Set();
        const compiledHead = compileHead(head, renamed, boundNumbers);

        if (compiledHead === RESTART) {
          return RESTART;
        }

        // A head error ends the clause, and the BEAM compiles no clause after it.
        if (compiledHead.error) {
          addError(compiledHead.error);
          return {errors, reason};
        }

        // The head's variables in the order of their numbers, the order '$$' lists their values in.
        const sortedNumbers = [...boundNumbers].sort(
          (number1, number2) => number1 - number2,
        );

        // The instruction that gives the value of an expression with no parts.
        const compileLeaf = (expression) => {
          const number = variableNumber(expression);

          if (number >= 0) {
            if (!boundNumbers.has(number)) {
              addError(`Variable $${number} is unbound.`);
            }

            return {op: "variable", number};
          }

          if (isAtomNamed(expression, "$_")) {
            return {op: "wholeTerm"};
          }

          if (isAtomNamed(expression, "$$")) {
            return {op: "allBindings", numbers: sortedNumbers};
          }

          // Only a native record has anything to rename here.
          return {
            op: "constant",
            constant: renameVariables(expression, renamed),
          };
        };

        // Compiles an expression into instructions that push values on a stack, and build containers
        // and call functions from the values on it. The parts are visited in the order dmc_expr()
        // takes them, which is the order the BEAM lists the errors in: a tuple's elements, a
        // function call's arguments and the operands of an and or an or last to first, the operands
        // of an andalso or an orelse first to last, a list cell's head and then its tail, a flat
        // map's values last to first and then its keys last to first, a big map's entries first to
        // last, each key before its value. The client can keep the entries of a map with more than 32
        // keys, or with several atom keys, in another order than the BEAM, so the errors of different
        // entries can be listed in another order.
        const compileExpression = (root) => {
          const instructions = [];

          // What's left to do, the next one last: an expression to visit, with its depth, or an
          // instruction to add once the parts before it are visited, like the one that builds a
          // container or calls a function. A part is one level deeper than what it's a part of, and
          // so is a list's tail, as in dmc_expr().
          const pending = [{expression: root, depth: 0}];

          // The placeholder stands for a part that can't be compiled, so a container still finds one
          // instruction for it, and isn't a constant, so the container isn't built from it. It never
          // runs, since its clause gives an error.
          const addPlaceholder = () => instructions.push({op: "placeholder"});

          while (pending.length > 0) {
            const {expression, depth, instruction} = pending.pop();
            const partDepth = depth + 1;

            if (instruction?.partCount !== undefined) {
              addBuildInstruction(instructions, instruction);
            } else if (instruction !== undefined) {
              // Only a container can be a constant. A call or a special form never is, even when all
              // of its arguments are. An andalso or an orelse ends with a marker, so a container
              // around it isn't built from its last operand. Building a container right away only
              // removes the constants at the end, so a marker keeps its index.
              if (instruction.op === "end") {
                instruction.index = instructions.length;
              }

              instructions.push(instruction);
            } else if (depth > MAX_NESTING_DEPTH) {
              addTermError(
                "Excessive nesting; system limit reached near: ",
                expression,
                "",
                "system_limit",
              );

              addPlaceholder();
            } else if (Type.isTuple(expression)) {
              const first =
                Type.tupleSize(expression) > 0
                  ? Type.tupleGet(expression, 0)
                  : null;

              if (Type.tupleSize(expression) === 1 && Type.isTuple(first)) {
                pending.push({
                  instruction: {op: "tuple", partCount: Type.tupleSize(first)},
                });

                for (const element of Type.tupleToArray(first)) {
                  pending.push({expression: element, depth: partDepth});
                }
              } else if (
                first !== null &&
                isAtomNamed(first, "const") &&
                Type.tupleSize(expression) === 2
              ) {
                const constant = Type.tupleGet(expression, 1);

                // The BEAM renumbers the variable-shaped atoms in a constant too.
                instructions.push({
                  op: "constant",
                  constant: renameVariables(constant, renamed),
                });
              } else if (
                first !== null &&
                Type.isAtom(first) &&
                !isAtomNamed(first, "const") &&
                variableNumber(first) < 0
              ) {
                const name = Type.atomToString(first);
                const arity = Type.tupleSize(expression) - 1;
                const key = `${name}/${arity}`;
                const isBooleanForm = name === "and" || name === "or";

                // An andthen is another name for an andalso.
                const isShortCircuitForm =
                  name === "andalso" || name === "andthen" || name === "orelse";

                if (TRACE_FORMS.includes(name)) {
                  // The arguments aren't compiled, so they give no errors.
                  const printedName =
                    name === "set_seq_token" ? "set_seq_trace" : name;

                  addError(
                    `Special form '${printedName}' used in wrong dialect.`,
                  );

                  addPlaceholder();
                } else if (name === "self" && arity === 0) {
                  instructions.push({op: "self"});
                } else if (name === "self") {
                  // The arguments aren't compiled here either.
                  addTermError(
                    "Special form 'self' called with arguments in ",
                    expression,
                    ".",
                  );

                  addPlaceholder();
                } else if (
                  (isBooleanForm || isShortCircuitForm) &&
                  arity === 0
                ) {
                  const printedName = name === "andthen" ? "andalso" : name;

                  addTermError(
                    `Special form '${printedName}' called without arguments in `,
                    expression,
                    ".",
                  );

                  addPlaceholder();
                } else if (isShortCircuitForm) {
                  const end = {op: "end", index: null};
                  const jump = {
                    op: "jump",
                    decidingValue: name === "orelse",
                    end,
                  };

                  pending.push({instruction: end});

                  for (let i = arity; i > 0; --i) {
                    if (i < arity) {
                      pending.push({instruction: jump});
                    }

                    pending.push({
                      expression: Type.tupleGet(expression, i),
                      depth: partDepth,
                    });
                  }
                } else if (isBooleanForm || FUNCTIONS[key] !== undefined) {
                  pending.push({
                    instruction: isBooleanForm
                      ? {op: name, arity}
                      : {op: "call", key, arity},
                  });

                  for (const arg of Type.tupleToArray(expression).slice(1)) {
                    pending.push({expression: arg, depth: partDepth});
                  }
                } else {
                  // The arguments aren't compiled, so they give no errors.
                  addTermError(
                    "Function ",
                    first,
                    TRACE_FUNCTIONS.includes(key)
                      ? `/${arity} cannot be called in this context.`
                      : `/${arity} does_not_exist.`,
                  );

                  addPlaceholder();
                }
              } else if (first !== null && isAtomNamed(first, "const")) {
                addTermError(
                  "Special form 'const' called with more than one argument in ",
                  expression,
                  ".",
                );

                addPlaceholder();
              } else {
                addTermError(
                  "",
                  expression,
                  " is neither a function call, nor a tuple (tuples are written {{ ... }}).",
                );

                addPlaceholder();
              }
            } else if (Type.isMap(expression)) {
              const entries = Type.mapEntries(expression);
              const partCount = entries.length * 2;

              if (entries.length > FLAT_MAP_MAX_SIZE) {
                pending.push({instruction: {op: "bigMap", partCount}});

                for (const [key, value] of entries.reverse()) {
                  pending.push(
                    {expression: value, depth: partDepth},
                    {expression: key, depth: partDepth},
                  );
                }
              } else {
                pending.push({instruction: {op: "map", partCount}});

                for (const [key] of entries) {
                  pending.push({expression: key, depth: partDepth});
                }

                for (const [, value] of entries) {
                  pending.push({expression: value, depth: partDepth});
                }
              }
            } else if (
              Type.isList(expression) &&
              !Type.isEmptyList(expression)
            ) {
              pending.push(
                {instruction: {op: "cons", partCount: 2}},
                {expression: Type.listTail(expression), depth: partDepth},
                {expression: Type.listHead(expression), depth: partDepth},
              );
            } else {
              instructions.push(compileLeaf(expression));
            }
          }

          return instructions;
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

        const compiledGuards = compileExpressions(guards);

        let compiledBody = null;

        if (!Type.isList(body) || Type.isEmptyList(body)) {
          addError("Body clause does not return anything.");
        } else {
          compiledBody = compileExpressions(body);
        }

        // The BEAM compiles no clause after one with errors.
        if (errors.length > 0) {
          return {errors, reason};
        }

        compiledClauses.push({
          headSteps: compiledHead.steps,
          compiledGuards,
          compiledBody,
        });
      }

      return compiledClauses;
    };

    let compiledClauses = compileClauses(null);
    let renamed = null;

    if (compiledClauses === RESTART) {
      renamed = renumberVariables();
      compiledClauses = compileClauses(renamed);
    }

    if (compiledClauses.errors) {
      return compiledClauses;
    }

    const matchesHead = (headSteps, term, bindings) => {
      const state = {current: term, stack: [], bindings};

      for (const step of headSteps) {
        if (!step(state)) {
          return false;
        }
      }

      return true;
    };

    const run = (term) => {
      for (const {headSteps, compiledGuards, compiledBody} of compiledClauses) {
        const bindings = new Map();

        if (
          !matchesHead(headSteps, term, bindings) ||
          !compiledGuards.every((guard) =>
            Type.isTrue(evaluate(guard, term, bindings, true)),
          )
        ) {
          continue;
        }

        let result;

        for (const expression of compiledBody) {
          result = evaluate(expression, term, bindings, false);
        }

        return result;
      }

      return undefined;
    };

    const isWildcard = (term) =>
      isAtomNamed(term, "_") || variableNumber(term) >= 0;

    // Returns whether the predicate holds for the key or any term nested in it. Like db_has_map() and
    // db_is_fully_bound(), it doesn't look into native records.
    const holdsTerm = (key, predicate) => {
      const stack = [key];

      while (stack.length > 0) {
        const term = stack.pop();

        if (predicate(term)) {
          return true;
        }

        if (!Type.isNativeRecord(term)) {
          for (const child of childrenOf(term) ?? []) {
            stack.push(child);
          }
        }
      }

      return false;
    };

    const hasWildcardTail = (term) =>
      Type.isImproperList(term) && isWildcard(Type.listToArray(term).at(-1));

    // Puts the pairs of parts of two tuples of the same size, or of two list cells, on the stack, the
    // first pair on top. Returns false for any other two terms, which are compared as a whole. The
    // BEAM takes two tails that are the same wildcard as equal, before it looks for wildcards, so
    // their pair is left out, unless skipsSameTails is false.
    const pushPartPairs = (term1, term2, stack, skipsSameTails = true) => {
      if (Type.isTuple(term1) && Type.isTuple(term2)) {
        const size = Type.tupleSize(term1);

        if (size !== Type.tupleSize(term2)) {
          return false;
        }

        for (let i = size - 1; i >= 0; --i) {
          stack.push([Type.tupleGet(term1, i), Type.tupleGet(term2, i)]);
        }

        return true;
      }

      if (Type.isNonemptyList(term1) && Type.isNonemptyList(term2)) {
        const tail1 = Type.listTail(term1);
        const tail2 = Type.listTail(term2);

        if (
          !skipsSameTails ||
          !isWildcard(tail1) ||
          !Interpreter.isStrictlyEqual(tail1, tail2)
        ) {
          stack.push([tail1, tail2]);
        }

        stack.push([Type.listHead(term1), Type.listHead(term2)]);

        return true;
      }

      return false;
    };

    // Returns whether the key of a head replaces the given end of the key range: the lower end when
    // the sign is -1, the upper one when it's 1. Mirrors partly_bound_can_match_lesser() and
    // partly_bound_can_match_greater().
    const replacesRangeEnd = (key, end, sign) => {
      const stack = [[key, end]];

      while (stack.length > 0) {
        const [term1, term2] = stack.pop();

        if (isWildcard(term1)) {
          return !isWildcard(term2);
        }

        if (isWildcard(term2)) {
          return false;
        }

        if (pushPartPairs(term1, term2, stack)) {
          continue;
        }

        const order = Interpreter.compareTerms(term1, term2);

        if (order === sign) {
          return true;
        }

        // The BEAM should go on after an equal integer and float, and stop after two tuples of
        // different sizes, but it does the opposite.
        const isSettled =
          order === 0
            ? Type.isInteger(term1) !== Type.isInteger(term2)
            : !(Type.isTuple(term1) && Type.isTuple(term2));

        if (isSettled) {
          return false;
        }
      }

      return false;
    };

    // Compares an end of the key range with the key of an object, up to the first wildcard in the
    // end. Mirrors cmp_partly_bound(), which goes on past a wildcard that is a list tail when the
    // object's key has the same one there. Then the result can change direction along the sorted keys,
    // so a binary search must turn that off with skipsSameTails.
    const compareRangeEnd = (end, objectKey, skipsSameTails = true) => {
      const stack = [[end, objectKey]];

      while (stack.length > 0) {
        const [term1, term2] = stack.pop();

        if (isWildcard(term1)) {
          return 0;
        }

        if (!pushPartPairs(term1, term2, stack, skipsSameTails)) {
          const order = Interpreter.compareTerms(term1, term2);

          if (order !== 0) {
            return order;
          }
        }
      }

      return 0;
    };

    // Returns what the heads tell about the keys of the objects that can match, or null when all
    // objects of the table must be read. Otherwise it's {keys, isLookup, isSingleKey, least, most}:
    // - keys: a JS array of the keys of the heads that can match, empty when none can.
    // - isLookup: whether the objects are looked up by the keys, since each of them is an exact one.
    //   It's false only in an ordered set, which then reads the range of the keys.
    // - isSingleKey: whether the BEAM looks up a single key, least, when it reads an ordered set in
    //   batches. It walks the range of the keys otherwise, also when isLookup is true. It can be true
    //   when isLookup is false, since the BEAM doesn't care about renumbered variables.
    // - least, most: the ends of that range, for compareRangeEnd().
    // The last three are set only for an ordered set with keys, also for a lookup.
    const keyBounds = (table) => {
      const keys = [];
      let areKeysBound = true;

      for (const clause of clauses) {
        const head = Type.tupleGet(clause, 0);

        // The BEAM also scans for an atom whose number wraps to a negative one other than -1, which
        // isn't a variable.
        if (isAtomNamed(head, "_") || variableNumber(head) !== -1) {
          return null;
        }

        // A head that no object of the table can match names no key.
        if (!table.isStorable(head)) {
          continue;
        }

        const key = table.keyOf(head);

        // A map matches any map with its entries, so a key with one in it can match many keys.
        if (isWildcard(key) || holdsTerm(key, Type.isMap)) {
          return null;
        }

        areKeysBound &&= !holdsTerm(key, isWildcard);
        keys.push(key);
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const isOrdered = table.type === "ordered_set";

      // The BEAM looks for the keys as they were before the variables in their native records were
      // renumbered, so it can miss objects that match. In an ordered set it finds the ones in the
      // range of the keys.
      const needsRange =
        isOrdered &&
        renamed !== null &&
        keys.some(
          (key) =>
            !Interpreter.isStrictlyEqual(key, renameVariables(key, renamed)),
        );

      const isLookup = areKeysBound && !needsRange;

      if (!isOrdered || keys.length === 0) {
        return isLookup ? {keys, isLookup} : null;
      }

      // In an ordered set the BEAM only visits the keys between the lowest and the highest key of
      // the heads, and so does the client, which keeps it from reading the whole table. In OTP 29
      // analyze_pattern() picks the wrong ends when two keys have an equal integer and float, or
      // nested tuples of different sizes, in the same place, so a select can miss objects that match.
      // The client copies that on purpose, but not the misses that depend on how the BEAM shares terms
      // in memory or on the shape of its tree, and not that the BEAM checks the end of its walk on
      // each object only for the first 1,000, and then once per 1,000, so in a bigger range it finds
      // some of the objects past a wrong end.
      // TODO: drop the copied wrong ends (isSettled in replacesRangeEnd), but not the range, once OTP
      // fixes this bug (see: https://github.com/erlang/otp/issues/12489).
      //
      // The BEAM stops its walk at the first object past the end. A stored key with the same literal
      // wildcard as a list tail as the end can be past it in the middle of the range, and then the BEAM
      // misses the matching objects behind it, while candidates() drops only that one object. This isn't
      // part of the bug above, and it's not copied, since what the BEAM gives also depends on the
      // direction of the walk, on every 1,000th object and on the order of the inserts.
      let least = keys[0];
      let most = keys[0];

      for (const key of keys.slice(1)) {
        if (replacesRangeEnd(key, least, -1)) {
          least = key;
        }

        if (replacesRangeEnd(key, most, 1)) {
          most = key;
        }
      }

      const isSingleKey =
        areKeysBound && Interpreter.compareTerms(least, most) === 0;

      return {keys, isLookup, isSingleKey, least, most};
    };

    // Returns a JS array of the objects of the table to run the program on, in key order for an
    // ordered set. When each head that can match names one exact key, only the objects with those
    // keys are looked up. Otherwise all objects are read, but an ordered set reads only the range of
    // the keys when each of them is known at least in part and has no map in it. An object given here
    // can still not match, and each clause must be tried on it, so it goes through run().
    const candidates = (table) => {
      const bounds = keyBounds(table);

      if (bounds === null) {
        return table.allObjects();
      }

      const {keys, isLookup, least, most} = bounds;

      const objects = isLookup
        ? table.lookupAll(keys)
        : table.objectsInRange(
            (key) => compareRangeEnd(least, key, false) > 0,
            (key) => compareRangeEnd(most, key, false) < 0,
          );

      if (least === undefined) {
        return objects;
      }

      // The search compares the keys the way the BEAM does, except at a wildcard that is a list tail,
      // see compareRangeEnd(). With no such tail in either end, it finds the exact range.
      if (
        !isLookup &&
        !holdsTerm(least, hasWildcardTail) &&
        !holdsTerm(most, hasWildcardTail)
      ) {
        return objects;
      }

      // The lookup doesn't go by the range, and the search stops at the first wildcard in an end, so
      // both can give objects that the BEAM doesn't visit. The BEAM stops at such an object instead of
      // dropping it, see keyBounds().
      return objects.filter((object) => {
        const key = table.keyOf(object);

        return (
          compareRangeEnd(least, key) <= 0 && compareRangeEnd(most, key) >= 0
        );
      });
    };

    return {program: {run, candidates, keyBounds, compareRangeEnd}};
  },
  // End _ms_compile/1
  // Deps: [:erlang.*/2, :erlang.+/1, :erlang.+/2, :erlang.-/1, :erlang.-/2, :erlang.//2, :erlang./=/2, :erlang.</2, :erlang.=/=/2, :erlang.=:=/2, :erlang.=</2, :erlang.==/2, :erlang.>/2, :erlang.>=/2, :erlang.abs/1, :erlang.band/2, :erlang.binary_part/2, :erlang.binary_part/3, :erlang.bit_size/1, :erlang.bnot/1, :erlang.bor/2, :erlang.bsl/2, :erlang.bsr/2, :erlang.bxor/2, :erlang.byte_size/1, :erlang.ceil/1, :erlang.div/2, :erlang.element/2, :erlang.float/1, :erlang.floor/1, :erlang.hd/1, :erlang.is_atom/1, :erlang.is_binary/1, :erlang.is_bitstring/1, :erlang.is_boolean/1, :erlang.is_float/1, :erlang.is_function/1, :erlang.is_function/2, :erlang.is_integer/1, :erlang.is_integer/3, :erlang.is_list/1, :erlang.is_map/1, :erlang.is_map_key/2, :erlang.is_number/1, :erlang.is_pid/1, :erlang.is_port/1, :erlang.is_record/3, :erlang.is_reference/1, :erlang.is_tuple/1, :erlang.length/1, :erlang.map_get/2, :erlang.map_size/1, :erlang.max/2, :erlang.min/2, :erlang.node/0, :erlang.node/1, :erlang.not/1, :erlang.rem/2, :erlang.round/1, :erlang.self/0, :erlang.size/1, :erlang.tl/1, :erlang.trunc/1, :erlang.tuple_size/1, :erlang.xor/2, :ets._ms_print_term/3]

  // Start _ms_keeps_key/2
  "_ms_keeps_key/2": (spec, table) => {
    // Returns whether each clause of the match spec surely gives an object with the same key as the
    // one it matched, as db_match_keeps_key() tells it. It goes only by how the terms look, so it
    // refuses some clauses that would keep the key. The rest of the spec isn't checked, but a list or
    // a clause of the wrong shape is refused too.

    // The same as in _ms_compile/1.
    const variableNumber = (term) => {
      if (!Type.isAtom(term)) {
        return -1;
      }

      const name = Type.atomToString(term);

      if (name.length < 2 || name[0] !== "$") {
        return -1;
      }

      if (name[1] === "0") {
        return name.length === 2 ? 0 : -1;
      }

      let number = 0;

      for (let i = 1; i < name.length; ++i) {
        if (name[i] < "0" || name[i] > "9") {
          return -1;
        }

        number = (Math.imul(number, 10) + (name.charCodeAt(i) - 48)) | 0;
      }

      return number;
    };

    const isAtomNamed = (term, name) =>
      Type.isAtom(term) && Type.atomToString(term) === name;

    // {const, T}
    const isConst = (term) =>
      Type.isTupleOfSize(term, 2) &&
      isAtomNamed(Type.tupleGet(term, 0), "const");

    // Compares a body part that isn't a tuple, a map or a nonempty list.
    const isSameLeaf = (headPart, bodyPart, isConstMode) =>
      Interpreter.isStrictlyEqual(headPart, bodyPart) &&
      !["_", "$$", "$_"].some((name) => isAtomNamed(headPart, name)) &&
      !(isConstMode && variableNumber(headPart) >= 0);

    // Returns whether the body part surely builds the term that the head part matched, as
    // db_match_eq_body() tells it. In const mode the body part is taken as it is, and otherwise it's an
    // expression. It keeps a stack of its own, since a spec can be nested too deep for recursion.
    const buildsMatchedTerm = (rootHeadPart, rootBodyPart, isRootConstMode) => {
      const stack = [[rootHeadPart, rootBodyPart, isRootConstMode]];

      while (stack.length > 0) {
        const [headPart, bodyPart, isConstMode] = stack.pop();

        if (Type.isNonemptyList(bodyPart)) {
          if (!Type.isNonemptyList(headPart)) {
            return false;
          }

          stack.push(
            [Type.listTail(headPart), Type.listTail(bodyPart), isConstMode],
            [Type.listHead(headPart), Type.listHead(bodyPart), isConstMode],
          );
        } else if (Type.isTuple(bodyPart)) {
          let built = bodyPart;

          if (!isConstMode) {
            if (isConst(bodyPart)) {
              stack.push([headPart, Type.tupleGet(bodyPart, 1), true]);
              continue;
            }

            // Only {T} with a tuple T builds a tuple. Any other one is a call or a bad expression.
            if (
              !Type.isTupleOfSize(bodyPart, 1) ||
              !Type.isTuple(Type.tupleGet(bodyPart, 0))
            ) {
              return false;
            }

            built = Type.tupleGet(bodyPart, 0);
          }

          const size = Type.tupleSize(built);

          if (!Type.isTupleOfSize(headPart, size)) {
            return false;
          }

          for (let i = 0; i < size; ++i) {
            stack.push([
              Type.tupleGet(headPart, i),
              Type.tupleGet(built, i),
              isConstMode,
            ]);
          }
        } else if (
          // A map in a head can match one with more pairs.
          Type.isMap(bodyPart) ||
          !isSameLeaf(headPart, bodyPart, isConstMode)
        ) {
          return false;
        }
      }

      return true;
    };

    // {element, KeyPos, '$_'}
    const isKeyOfMatchedObject = (term) =>
      Type.isTupleOfSize(term, 3) &&
      isAtomNamed(Type.tupleGet(term, 0), "element") &&
      Interpreter.isStrictlyEqual(
        Type.tupleGet(term, 1),
        Type.integer(table.keypos),
      ) &&
      isAtomNamed(Type.tupleGet(term, 2), "$_");

    const isKeyKept = (clause) => {
      if (!Type.isTupleOfSize(clause, 3)) {
        return false;
      }

      const head = Type.tupleGet(clause, 0);
      const body = Type.tupleGet(clause, 2);

      if (!Type.isProperList(body) || Type.listLength(body) !== 1) {
        return false;
      }

      const expression = Type.listHead(body);

      if (isAtomNamed(expression, "$_")) {
        return true;
      }

      const isConstMode = isConst(expression);

      if (!isConstMode && !Type.isTupleOfSize(expression, 1)) {
        return false;
      }

      const built = Type.tupleGet(expression, isConstMode ? 1 : 0);

      if (!table.isStorable(head) || !table.isStorable(built)) {
        return false;
      }

      const builtKey = table.keyOf(built);

      return (
        buildsMatchedTerm(table.keyOf(head), builtKey, isConstMode) ||
        (!isConstMode && isKeyOfMatchedObject(builtKey))
      );
    };

    return Type.isProperList(spec) && Type.listToArray(spec).every(isKeyKept);
  },
  // End _ms_keeps_key/2
  // Deps: []

  // Start _ms_print_term/3
  "_ms_print_term/3": (term, maxByteCount, renameAtom) => {
    // Prints a term the way %T does in the BEAM's error texts, as print_term() in
    // erl_printf_term.c, and returns the text's first maxByteCount bytes as an array. The term is
    // walked with a stack, so its depth doesn't matter. Every atom prints as the one renameAtom
    // gives for it. PIDs, ports, references and funs have the server's form, but the client's own
    // numbers.

    const ESCAPES = {
      "'": "\\'",
      "\\": "\\\\",
      "\n": "\\n",
      "\f": "\\f",
      "\t": "\\t",
      "\r": "\\r",
      "\b": "\\b",
      "\v": "\\v",
    };

    // Mirrors print_atom_name(). An atom needs no quotes when it starts with a lowercase Latin-1
    // letter and goes on with Latin-1 letters, digits and underscores. A reserved word like "if" is
    // not quoted, and "@" is.
    const printAtom = (name) => {
      if (/^[a-zß-öø-ÿ][0-9A-Za-zÀ-ÖØ-öø-ÿ_]*$/.test(name)) {
        return name;
      }

      // The control characters with no escape of their own print as octal numbers.
      const escaped = name.replace(
        // eslint-disable-next-line no-control-regex
        /['\\\u0000-\u001f\u0080-\u009f]/g,
        (char) =>
          ESCAPES[char] ??
          "\\" + char.charCodeAt(0).toString(8).padStart(3, "0"),
      );

      return `'${escaped}'`;
    };

    // Mirrors C's %e, which has at least 2 digits in the exponent and rounds a tie to an even digit.
    const printFloat = (float) => {
      const number = Type.floatToNumber(float);

      // The digits of a tie, cut after the last one that is printed, when that one is even.
      // toExponential() rounds a tie up. Only a tie has zeros alone after the 5: no other double
      // has that many of them there.
      const cutTie = number
        .toExponential(100)
        .match(/^(-?\d\.\d{5}[02468])50*(e.+)$/);

      const text = cutTie ? cutTie[1] + cutTie[2] : number.toExponential(6);
      const sign = Object.is(number, -0) ? "-" : "";

      return sign + text.replace(/(?<=e[+-])\d$/, "0$&");
    };

    // A binary prints as a string when all its bytes, the ones past the cut included, are printable
    // ASCII characters. Only quotes are escaped in it.
    const printBitstring = (bitstring) => {
      const allBytes = Bitstring.toBytes(bitstring);
      const leftoverBitCount = Bitstring.leftoverBitCount(bitstring);

      // Every byte prints at least one byte, so the rest is never reached.
      const reachedBytes = Array.from(allBytes.subarray(0, maxByteCount));

      const isPrintable =
        allBytes.length > 0 &&
        leftoverBitCount === 0 &&
        allBytes.every((byte) => byte >= 32 && byte <= 126);

      if (isPrintable) {
        const text = String.fromCharCode(...reachedBytes);

        return `<<"${text.replaceAll('"', '\\"')}">>`;
      }

      const segments = reachedBytes.map((byte, index) =>
        leftoverBitCount > 0 && index === allBytes.length - 1
          ? `${byte >>> (8 - leftoverBitCount)}:${leftoverBitCount}`
          : byte,
      );

      return `<<${segments.join(",")}>>`;
    };

    const printPid = (pid) => {
      const [id, serial, creation] = pid.segments;

      const localIncarnationId = ERTS.nodeTable.getLocalIncarnationId(
        pid.node,
        creation,
      );

      return `<${localIncarnationId}.${id}.${serial}>`;
    };

    const printPort = (port) => {
      const [id, creation] = port.segments;

      const localIncarnationId = ERTS.nodeTable.getLocalIncarnationId(
        port.node,
        creation,
      );

      return `#Port<${localIncarnationId}.${id}>`;
    };

    const printReference = (reference) => {
      const localIncarnationId = ERTS.nodeTable.getLocalIncarnationId(
        reference.node,
        reference.creation,
      );

      return `#Ref<${localIncarnationId}.${reference.idWords.toReversed().join(".")}>`;
    };

    // The atoms in a fun aren't renamed. A capture of a local function, like &my_fun/1, prints as an
    // external fun too, since the client doesn't tell the two apart.
    const printFun = (fun) => {
      if (fun.capturedModule !== null) {
        // Erlang modules are prefixed with ":" (e.g. ":erlang"), Elixir modules are not.
        const moduleName = fun.capturedModule.startsWith(":")
          ? fun.capturedModule.slice(1)
          : Type.atomToString(Type.alias(fun.capturedModule));

        return `fun ${printAtom(moduleName)}:${printAtom(fun.capturedFunction)}/${fun.arity}`;
      }

      // The same module and numbers as :erlang._fun_identity/1 gives.
      const moduleName = Type.atomToString(fun.context.module);
      const oldIndex = fun.oldIndex ?? fun.index;

      // The module name is never quoted here.
      return `#Fun<${moduleName}.${oldIndex}.${fun.oldUniq}>`;
    };

    // Mirrors is_printable_string(). A list prints as a string when all its items, the ones past
    // the cut included, are tabs, newlines, carriage returns or printable Latin-1 characters.
    const isPrintableString = (list) => {
      if (!Type.isProperList(list) || Type.listLength(list) === 0) {
        return false;
      }

      for (const item of Type.listItems(list)) {
        const isPrintable =
          typeof item === "number" &&
          ((item >= 32 && item <= 126) ||
            (item >= 160 && item <= 255) ||
            item === 9 ||
            item === 10 ||
            item === 13);

        if (!isPrintable) {
          return false;
        }
      }

      return true;
    };

    const bytes = [];

    // What's left to print, the next one last: a term, or a string that is printed as it is.
    const pending = [term];

    // Every part of a container prints at least one byte, so the parts after the first
    // maxByteCount are never reached, and the functions below leave them out.

    const pushParts = (parts) => {
      for (let i = parts.length - 1; i >= 0; --i) {
        pending.push(parts[i]);
      }
    };

    const pushList = (list) => {
      const parts = ["["];
      let rest = list;

      while (
        Type.isList(rest) &&
        Type.listLength(rest) > 0 &&
        parts.length < maxByteCount
      ) {
        if (rest !== list) {
          parts.push(",");
        }

        parts.push(Type.listHead(rest));
        rest = Type.listTail(rest);
      }

      if (!Type.isList(rest)) {
        parts.push("|", rest);
      }

      parts.push("]");
      pushParts(parts);
    };

    // The entries of a map with more than 32 keys, or with several atom or fun keys, can print in
    // another order than on the server.
    const pushMap = (map) => {
      const parts = Type.mapEntries(map)
        .slice(0, maxByteCount)
        .flatMap(([key, value], index) =>
          index === 0 ? [key, "=>", value] : [",", key, "=>", value],
        );

      pushParts(["#{", ...parts, "}"]);
    };

    // The fields print in declaration order. The server prints them in the order of its atom table,
    // which the client can't see.
    const pushNativeRecord = (record) => {
      const values = Type.nativeRecordValues(record);

      const parts = Type.nativeRecordFieldNames(record)
        .slice(0, maxByteCount)
        .flatMap((fieldName, index) =>
          index === 0
            ? [fieldName, "=", values[index]]
            : [",", fieldName, "=", values[index]],
        );

      pushParts([
        "#",
        Type.nativeRecordModule(record),
        ":",
        Type.nativeRecordName(record),
        "{",
        ...parts,
        "}",
      ]);
    };

    const pushTuple = (tuple) => {
      const parts = Type.tupleToArray(tuple)
        .slice(0, maxByteCount)
        .flatMap((element, index) =>
          index === 0 ? [element] : [",", element],
        );

      pushParts(["{", ...parts, "}"]);
    };

    // A string prints one byte per character, not UTF-8, and escapes only quotes and newlines.
    const printString = (list) => {
      bytes.push(34);

      for (const char of Type.listItems(list)) {
        if (bytes.length >= maxByteCount) {
          break;
        }

        if (char === 34) {
          bytes.push(92, 34);
        } else if (char === 10) {
          bytes.push(92, 110);
        } else {
          bytes.push(char);
        }
      }

      bytes.push(34);
    };

    while (pending.length > 0 && bytes.length < maxByteCount) {
      const item = pending.pop();

      if (Type.isTuple(item)) {
        pushTuple(item);
        continue;
      }

      if (Type.isMap(item)) {
        pushMap(item);
        continue;
      }

      if (Type.isNativeRecord(item)) {
        pushNativeRecord(item);
        continue;
      }

      if (Type.isList(item)) {
        if (isPrintableString(item)) {
          printString(item);
        } else {
          pushList(item);
        }

        continue;
      }

      let text;

      if (typeof item === "string") {
        text = item;
      } else if (Type.isAtom(item)) {
        text = printAtom(Type.atomToString(renameAtom(item)));
      } else if (Type.isInteger(item)) {
        text = item.toString();
      } else if (Type.isFloat(item)) {
        text = printFloat(item);
      } else if (Type.isBitstring(item)) {
        text = printBitstring(item);
      } else if (Type.isPid(item)) {
        text = printPid(item);
      } else if (Type.isPort(item)) {
        text = printPort(item);
      } else if (Type.isReference(item)) {
        text = printReference(item);
      } else {
        // Funs are the only kind left.
        text = printFun(item);
      }

      bytes.push(
        ...ERTS.utf8Encoder
          .encode(text)
          .subarray(0, maxByteCount - bytes.length),
      );
    }

    return bytes.slice(0, maxByteCount);
  },
  // End _ms_print_term/3
  // Deps: []

  // Start _select/4
  "_select/4": (functionName, args, spec, access) => {
    // Takes the name and the args of the function it runs for, which gets a bad table or spec
    // reported as its own, the spec to run, and the access it needs, "read" or "write". The table is
    // the first of the args. Returns {table, objects, results}, with a JS array of the objects that
    // match, the same JS objects the table has, and one of their results, in the same order.

    const raise = (reason, cause) =>
      Interpreter.raiseBifError(
        reason,
        "ets",
        functionName,
        args,
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(args[0], access);

    if (typeof table === "string") {
      raise("badarg", table);
    }

    const objects = [];
    const results = [];

    if (Type.isEmptyList(spec)) {
      return {table, objects, results};
    }

    const {errors, program, reason} = Erlang_Ets["_ms_compile/1"](spec);

    if (errors) {
      raise(reason);
    }

    for (const object of program.candidates(table)) {
      const result = program.run(object);

      if (result !== undefined) {
        objects.push(object);
        results.push(result);
      }
    }

    return {table, objects, results};
  },
  // End _select/4
  // Deps: [:ets._ms_compile/1]

  // Start _select_batch_hashed/3
  "_select_batch_hashed/3": (table, program, state) => {
    // Gives a batch of a select with a limit on a table of any type but ordered_set, the way
    // match_traverse_continue() and the two functions for a loop's end, select_chunk_on_loop_ended()
    // and select_chunk_continue_on_loop_ended(), do in erl_db_hash.c. The state has isFirst, whether
    // it's the first batch, and:
    // - in the first batch: limit, as a term.
    // - in a later one: the elements of the continuation, as terms: tableId, slotIndex, limit,
    //   compiledSpec, rest and restSize.
    // Returns {batch, continuation}, {batch, :"$end_of_table"} or :"$end_of_table", or null when the
    // continuation is a bad one. For the limit 0, which only a hand-made continuation can have, it's
    // the list of all results that are left.
    //
    // A slot is always read in full, so there can be more results than the limit. The ones left over
    // go to the continuation: {table_ref, slot_index, limit, compiled_spec, rest, rest_size}. The
    // slot_index is the next slot to read, or -1 after the last one.
    //
    // The order of the objects is documented as not to rely on in these types, and three things
    // differ here on purpose:
    // - The table keeps its 256 slots when it grows, so with many objects there are more in a slot.
    // - The results of several bound keys are in the order of the heads, as select/2 gives them, and
    //   on the BEAM the ones of later heads come first.
    // - The BEAM orders the rest in another way when the first call pauses, which it does after 1,000
    //   objects without enough results.

    const {isFirst, limit} = state;
    const limitNumber = Type.integerToNumber(limit);

    // How many more results are needed, 0 or less when there are enough. The limit and the size of the
    // rest can both be too big for an exact JS number, so only their difference becomes one.
    const missing = Number(
      Type.integerToBigInt(limit) -
        (isFirst ? 0n : Type.integerToBigInt(state.restSize)),
    );

    let matches = isFirst ? Type.list() : state.rest;
    let found = 0;

    const addMatches = (objects) => {
      for (const object of objects.toReversed()) {
        const result = program.run(object);

        if (result !== undefined) {
          matches = Type.cons(result, matches);
          ++found;
        }
      }
    };

    // The limit 0 is no limit.
    const hasEnough = () => limitNumber > 0 && found >= missing;

    // A later batch goes on by the slot index alone, which is -1 once bound keys were looked up.
    const bounds = isFirst ? program.keyBounds(table) : null;

    // When nothing is read, the next continuation gets the slot index as it was given.
    let nextSlotIndex = isFirst ? Type.integer(0) : state.slotIndex;
    let slotIndex = Type.integerToNumber(nextSlotIndex);

    if (bounds !== null) {
      addMatches(table.lookupAll(bounds.keys));
      slotIndex = -1;
      nextSlotIndex = Type.integer(slotIndex);
    } else if (slotIndex >= 0 && !hasEnough()) {
      const slotCount = table.slotCount();

      if (slotIndex >= slotCount) {
        return null;
      }

      do {
        addMatches(table.slot(slotIndex));
        slotIndex = slotIndex + 1 < slotCount ? slotIndex + 1 : -1;
      } while (slotIndex !== -1 && !hasEnough());

      nextSlotIndex = Type.integer(slotIndex);
    }

    if (limitNumber === 0) {
      return matches;
    }

    const endOfTable = Type.atom("$end_of_table");
    const restSize = Math.max(found - missing, 0);
    const restItems = [];

    for (let i = 0; i < restSize; ++i) {
      // The rest size of a hand-made continuation can be more than the rest has.
      if (!Type.isList(matches) || Type.isEmptyList(matches)) {
        return null;
      }

      restItems.push(Type.listHead(matches));
      matches = Type.listTail(matches);
    }

    if (restSize === 0 && slotIndex < 0) {
      return Type.isEmptyList(matches)
        ? endOfTable
        : Type.tuple([matches, endOfTable]);
    }

    // The BEAM keeps the order of the rest only in the first batch.
    if (!isFirst) {
      restItems.reverse();
    }

    let tableId = table.reference;
    let compiledSpec;

    if (isFirst) {
      compiledSpec = Erlang["make_ref/0"]();
      ERTS.matchSpecRegistry.put(compiledSpec, program);
    } else {
      ({compiledSpec, tableId} = state);
    }

    return Type.tuple([
      matches,
      Type.tuple([
        tableId,
        nextSlotIndex,
        limit,
        compiledSpec,
        Type.list(restItems),
        Type.integer(restSize),
      ]),
    ]);
  },
  // End _select_batch_hashed/3
  // Deps: [:erlang.make_ref/0]

  // Start _select_batch_ordered/3
  "_select_batch_ordered/3": (table, program, state) => {
    // Gives a batch of a select with a limit on an ordered_set, the way
    // db_select_chunk_tree_common() and db_select_continue_tree_common() in erl_db_tree.c do. The
    // state has:
    // - isFirst: whether it's the first batch.
    // - tableId: the table as the caller gave it, a name or a reference.
    // - limit: the limit, as a term.
    // - reverse: an integer term, 0 to walk from the first key to the last and any other to walk
    //   from the last one to the first.
    // - in a later batch, also the other elements of the continuation, as terms: lastKey, end,
    //   compiledSpec, accum and got.
    // Returns {batch, continuation}, {batch, :"$end_of_table"} or :"$end_of_table". For the limit 0,
    // which only a hand-made continuation can have, it's the list of all results, last one first.
    //
    // The continuation is {table_id, last_key, end, limit, compiled_spec, accum, reverse, got}. The
    // end is the end of the range of keys to walk, or [] when there's none. The accum and got are for
    // the BEAM's own pauses, so they're always [] and 0 in the ones given here.

    const {isFirst, limit, reverse, tableId} = state;

    const endOfTable = Type.atom("$end_of_table");
    const limitNumber = Type.integerToNumber(limit);
    const isReverse = Type.integerToNumber(reverse) !== 0;

    // The BEAM walks the other way when the limit is 0.
    const isBackwards = isReverse !== (limitNumber === 0);

    // A later batch goes on from the last key, whatever the heads are.
    const bounds = isFirst ? program.keyBounds(table) : null;

    // No head can match.
    if (bounds?.keys.length === 0) {
      return endOfTable;
    }

    if (bounds?.isSingleKey) {
      const results = table
        .lookup(bounds.least)
        .map((object) => program.run(object))
        .filter((result) => result !== undefined);

      return results.length === 0
        ? endOfTable
        : Type.tuple([Type.list(results), endOfTable]);
    }

    let end = isFirst ? Type.list() : state.end;
    let objects;

    // The searches for the start of a range turn the tail skip off, as compareRangeEnd() asks for.
    if (!isFirst) {
      objects = isBackwards
        ? table.objectsBefore(
            (key) => Interpreter.compareTerms(key, state.lastKey) < 0,
          )
        : table.objectsFrom(
            (key) => Interpreter.compareTerms(key, state.lastKey) <= 0,
          );
    } else if (isBackwards) {
      end = bounds?.least ?? end;

      objects = table.objectsBefore(
        (key) =>
          bounds === null ||
          program.compareRangeEnd(bounds.most, key, false) >= 0,
      );
    } else {
      end = bounds?.most ?? end;

      objects = table.objectsFrom(
        (key) =>
          bounds !== null &&
          program.compareRangeEnd(bounds.least, key, false) > 0,
      );
    }

    // As on the BEAM, a range that ends with the key [] has no end.
    const hasEnd = !Type.isEmptyList(end);

    const isPastEnd = (key) => {
      if (!hasEnd) {
        return false;
      }

      const order = program.compareRangeEnd(end, key);

      return isBackwards ? order > 0 : order < 0;
    };

    // The search for the start can land on objects that are before it with the tail skip on. The BEAM
    // never starts its walk on one, but once it's started, it doesn't look at the start again.
    const isBeforeStart = (key) => {
      if (bounds === null) {
        return false;
      }

      return isBackwards
        ? program.compareRangeEnd(bounds.most, key) < 0
        : program.compareRangeEnd(bounds.least, key) > 0;
    };

    // The limit and the count a later batch starts with can both be too big for an exact JS number, so
    // only their difference becomes one, and the walk counts just what it finds itself.
    const startCount = isFirst ? 0n : Type.integerToBigInt(state.got);
    const missing = Number(Type.integerToBigInt(limit) - startCount);

    let accum = isFirst ? Type.list() : state.accum;
    let found = 0;
    let lastKey = null;
    let visitedCount = 0;

    for (const object of objects) {
      const key = table.keyOf(object);

      if (isFirst) {
        if (lastKey === null && isBeforeStart(key)) {
          continue;
        }

        // The BEAM checks this on each object only for the first 1,000, and then once per 1,000.
        // That's left out on purpose, as in the candidates() of _ms_compile/1.
        if (isPastEnd(key)) {
          break;
        }
      }

      lastKey = key;

      const result = program.run(object);

      if (result !== undefined) {
        accum = Type.cons(result, accum);
        ++found;
      }

      // A hand-made continuation can start with more than the limit, and then nothing stops the walk.
      if (limitNumber !== 0 && found === missing) {
        break;
      }

      ++visitedCount;

      // In a later batch the BEAM looks at the end only when it pauses, after each 1,000 objects. The
      // pause also makes it forget the last object, so a walk that ends right there has no
      // continuation.
      if (!isFirst && visitedCount % 1000 === 0) {
        lastKey = null;

        if (isPastEnd(key)) {
          break;
        }
      }
    }

    if (limitNumber === 0) {
      return accum;
    }

    // Gives the batch in the order of the walk. The BEAM turns the list around in a function of its
    // own, which raises for an improper list from a hand-made continuation. After 40,000 items it
    // pauses, and then its error has the args of the call it goes on with. Here they're always the
    // first ones.
    const batchWith = (next) => {
      if (Type.isImproperList(accum)) {
        Interpreter.raiseBifError("badarg", "ets", "reverse", [
          accum,
          Type.list(),
          next,
        ]);
      }

      return Type.tuple([Type.list(Type.listToArray(accum).reverse()), next]);
    };

    if (found < missing || lastKey === null) {
      // A hand-made continuation can start with a count below 0, which can come to 0 here.
      return found === -Number(startCount) ? endOfTable : batchWith(endOfTable);
    }

    let compiledSpec;

    if (isFirst) {
      compiledSpec = Erlang["make_ref/0"]();
      ERTS.matchSpecRegistry.put(compiledSpec, program);
    } else {
      ({compiledSpec} = state);
    }

    // A full batch has a continuation also when nothing is left in the table.
    return batchWith(
      Type.tuple([
        tableId,
        lastKey,
        end,
        limit,
        compiledSpec,
        Type.list(),
        reverse,
        Type.integer(0),
      ]),
    );
  },
  // End _select_batch_ordered/3
  // Deps: [:erlang.make_ref/0]

  // Start _select_continue/2
  "_select_continue/2": (functionName, continuation) => {
    // Gives the next batch of a select with a limit. Takes the name of the function it runs for, which
    // gets the errors reported as its own, and the continuation that came with the last batch. A
    // continuation can also be made by hand, so it's checked as on the BEAM.

    const raise = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        functionName,
        [continuation],
        undefined,
        cause,
      );

    const endOfTable = Type.atom("$end_of_table");

    if (Interpreter.isStrictlyEqual(continuation, endOfTable)) {
      return endOfTable;
    }

    if (!Type.isTuple(continuation) || Type.tupleSize(continuation) === 0) {
      raise();
    }

    const table = ERTS.etsTables.find(Type.tupleGet(continuation, 0), "read");

    if (typeof table === "string") {
      raise(table);
    }

    // A small integer on the BEAM (60-bit on 64-bit hosts).
    const isSmall = (term) => {
      if (!Type.isInteger(term)) {
        return false;
      }

      const value = Type.integerToBigInt(term);

      return value >= -(2n ** 59n) && value <= 2n ** 59n - 1n;
    };

    const isSmallFromZero = (term) =>
      isSmall(term) && Type.integerToNumber(term) >= 0;

    // Returns null when the term isn't a compiled match spec.
    const programOf = (term) =>
      Type.isReference(term) ? ERTS.matchSpecRegistry.get(term) : null;

    const size = Type.tupleSize(continuation);

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    if (table.type === "ordered_set") {
      if (size !== 8) {
        raise();
      }

      const [tableId, lastKey, end, limit, compiledSpec, accum, reverse, got] =
        Type.tupleToArray(continuation);

      const program = programOf(compiledSpec);

      if (
        program === null ||
        !isSmall(limit) ||
        !Type.isList(accum) ||
        !isSmall(reverse) ||
        !isSmall(got)
      ) {
        raise();
      }

      return Erlang_Ets["_select_batch_ordered/3"](table, program, {
        isFirst: false,
        tableId,
        lastKey,
        end,
        limit,
        compiledSpec,
        accum,
        reverse,
        got,
      });
    }

    // The seventh element is for the BEAM's own pauses, but it's taken from anyone.
    if (
      size !== 6 &&
      !(size === 7 && isSmall(Type.tupleGet(continuation, 6)))
    ) {
      raise();
    }

    const [tableId, slotIndex, limit, compiledSpec, rest, restSize] =
      Type.tupleToArray(continuation);

    const program = programOf(compiledSpec);

    if (
      program === null ||
      !isSmall(slotIndex) ||
      !isSmallFromZero(limit) ||
      !Type.isList(rest) ||
      !isSmallFromZero(restSize)
    ) {
      raise();
    }

    const result = Erlang_Ets["_select_batch_hashed/3"](table, program, {
      isFirst: false,
      tableId,
      slotIndex,
      limit,
      compiledSpec,
      rest,
      restSize,
    });

    if (result === null) {
      raise();
    }

    return result;
  },
  // End _select_continue/2
  // Deps: [:ets._select_batch_hashed/3, :ets._select_batch_ordered/3]

  // Start _select_limit/4
  "_select_limit/4": (functionName, args, spec, isReverse) => {
    // Runs a select with a limit and gives its first batch. Takes the name and the args of the
    // function it runs for, which gets the errors reported as its own, the spec to run and whether to
    // walk an ordered set backwards. The table is the first of the args and the limit the third.

    const raise = (reason, cause) =>
      Interpreter.raiseBifError(
        reason,
        "ets",
        functionName,
        args,
        undefined,
        cause,
      );

    const [tableId, , limit] = args;
    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      raise("badarg", table);
    }

    // The BEAM takes only a small integer (60-bit on 64-bit hosts).
    if (
      !Type.isInteger(limit) ||
      Type.integerToBigInt(limit) < 1n ||
      Type.integerToBigInt(limit) > 2n ** 59n - 1n
    ) {
      raise("badarg");
    }

    if (Type.isEmptyList(spec)) {
      return Type.atom("$end_of_table");
    }

    const {errors, program, reason} = Erlang_Ets["_ms_compile/1"](spec);

    if (errors) {
      raise(reason);
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return table.type === "ordered_set"
      ? Erlang_Ets["_select_batch_ordered/3"](table, program, {
          isFirst: true,
          tableId,
          limit,
          reverse: Type.integer(isReverse ? 1 : 0),
        })
      : Erlang_Ets["_select_batch_hashed/3"](table, program, {
          isFirst: true,
          limit,
        });
  },
  // End _select_limit/4
  // Deps: [:ets._ms_compile/1, :ets._select_batch_hashed/3, :ets._select_batch_ordered/3]

  // Start _update_counter/1
  "_update_counter/1": (args) => {
    // Takes the args of update_counter/3 or update_counter/4.

    // The integers the BEAM keeps in one word, the only ones it takes as positions
    const MIN_SMALL_INTEGER = -576460752303423488n;
    const MAX_SMALL_INTEGER = 576460752303423487n;

    const [tableId, key, updateOp, defaultObject] = args;
    const hasDefault = args.length === 4;

    const raiseError = (reason, cause) =>
      Interpreter.raiseBifError(
        reason,
        "ets",
        "update_counter",
        args,
        undefined,
        cause,
      );

    const raiseBadarg = (cause) => raiseError("badarg", cause);

    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    // A bad default raises even when the key is there.
    if (hasDefault && !table.isStorable(defaultObject)) {
      raiseBadarg("default");
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    if (table.type === "bag" || table.type === "duplicate_bag") {
      raiseBadarg("table_type");
    }

    const [object] = table.lookup(key);

    if (object === undefined && !hasDefault) {
      raiseBadarg("badkey");
    }

    // A copy, so the stored object and the default stay as they were. An object that is there keeps
    // its own key, which in an ordered_set can be only == to the given one.
    const elements = Type.tupleToArray(object ?? defaultObject).slice();

    if (object === undefined) {
      elements[table.keypos - 1] = key;
    }

    const parseOperation = (operation) => {
      if (
        !Type.isTuple(operation) ||
        ![2, 4].includes(Type.tupleSize(operation))
      ) {
        raiseBadarg();
      }

      const [position, ...integers] = Type.tupleToArray(operation);

      if (
        !integers.every((term) => Type.isInteger(term)) ||
        !Type.isInteger(position) ||
        position < MIN_SMALL_INTEGER ||
        position > MAX_SMALL_INTEGER
      ) {
        raiseBadarg();
      }

      const index = Number(position) - 1;

      if (index === table.keypos - 1) {
        raiseBadarg("keypos");
      }

      if (index < 0 || index >= elements.length) {
        raiseBadarg("position");
      }

      if (!Type.isInteger(elements[index])) {
        raiseBadarg();
      }

      const [increment, threshold, resetValue] = integers;

      return {index, increment, threshold, resetValue};
    };

    const runOperation = ({index, increment, threshold, resetValue}) => {
      let value = Type.integerAdd(elements[index], increment);

      if (value === null) {
        // The BEAM changes a stored object in place, so the operations before this one stay.
        if (object !== undefined) {
          table.insert(Type.tuple(elements));
        }

        raiseError("system_limit");
      }

      if (
        threshold !== undefined &&
        (increment < 0 ? value < threshold : value > threshold)
      ) {
        value = resetValue;
      }

      elements[index] = value;

      return value;
    };

    const isList = Type.isList(updateOp);
    let operations;

    if (isList) {
      operations = Type.listToArray(updateOp);
    } else if (Type.isInteger(updateOp)) {
      operations = [Type.tuple([Type.integer(table.keypos + 1), updateOp])];
    } else {
      operations = [updateOp];
    }

    const isImproper = isList && !Type.isProperList(updateOp);

    // The BEAM checks all the operations before it runs any, and gets to an improper tail last.
    const parsedOperations = (
      isImproper ? operations.slice(0, -1) : operations
    ).map(parseOperation);

    if (isImproper) {
      raiseBadarg();
    }

    const values = parsedOperations.map(runOperation);

    table.insert(Type.tuple(elements));

    return isList ? Type.list(values) : values[0];
  },
  // End _update_counter/1
  // Deps: []

  // Start _update_element/1
  "_update_element/1": (args) => {
    // Takes the args of update_element/3 or update_element/4.

    // The integers the BEAM keeps in one word, the only ones it takes as positions
    const MIN_SMALL_INTEGER = -576460752303423488n;
    const MAX_SMALL_INTEGER = 576460752303423487n;

    const [tableId, key, elementSpec, defaultObject] = args;
    const hasDefault = args.length === 4;

    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "update_element",
        args,
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    // A bad default raises even when the key is there.
    if (hasDefault && !table.isStorable(defaultObject)) {
      raiseBadarg("default");
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    if (table.type === "bag" || table.type === "duplicate_bag") {
      raiseBadarg();
    }

    const [object] = table.lookup(key);

    if (object === undefined && !hasDefault) {
      return Type.boolean(false);
    }

    // A copy, so an error in a later pair leaves the stored object as it was. An object that is there
    // keeps its own key, which in an ordered_set can be only == to the given one.
    const elements = Type.tupleToArray(object ?? defaultObject).slice();

    if (object === undefined) {
      elements[table.keypos - 1] = key;
    }

    const update = (pair) => {
      if (!Type.isTuple(pair) || Type.tupleSize(pair) !== 2) {
        raiseBadarg();
      }

      const position = Type.tupleGet(pair, 0);

      if (
        !Type.isInteger(position) ||
        position < MIN_SMALL_INTEGER ||
        position > MAX_SMALL_INTEGER
      ) {
        raiseBadarg();
      }

      const index = Number(position) - 1;

      if (index === table.keypos - 1) {
        raiseBadarg("keypos");
      }

      if (index < 0 || index >= elements.length) {
        raiseBadarg("position");
      }

      elements[index] = Type.tupleGet(pair, 1);
    };

    if (Type.isList(elementSpec)) {
      const pairs = Type.listToArray(elementSpec);
      const isProper = Type.isProperList(elementSpec);

      // The BEAM gets to the improper tail last, so an error in a pair comes first.
      (isProper ? pairs : pairs.slice(0, -1)).forEach(update);

      if (!isProper) {
        raiseBadarg();
      }
    } else {
      update(elementSpec);
    }

    table.insert(Type.tuple(elements));

    return Type.boolean(true);
  },
  // End _update_element/1
  // Deps: []

  // Start all/0
  "all/0": () => {
    // OTP writes it in Erlang, but waits there for a message from each scheduler thread, which would
    // make every caller pausable.
    return Type.list(ERTS.etsTables.all());
  },
  // End all/0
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

  // Start delete_object/2
  "delete_object/2": (tableId, object) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "delete_object",
        [tableId, object],
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    if (!table.isStorable(object)) {
      raiseBadarg();
    }

    table.deleteObject(object);

    return Type.boolean(true);
  },
  // End delete_object/2
  // Deps: []

  // Start first/1
  "first/1": (tableId) => {
    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "first",
        [tableId],
        undefined,
        table,
      );
    }

    return table.first()?.key ?? Type.atom("$end_of_table");
  },
  // End first/1
  // Deps: []

  // Start first_lookup/1
  "first_lookup/1": (tableId) => {
    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "first_lookup",
        [tableId],
        undefined,
        table,
      );
    }

    const step = table.first();

    return step
      ? Type.tuple([step.key, Type.list(step.objects)])
      : Type.atom("$end_of_table");
  },
  // End first_lookup/1
  // Deps: []

  // Start give_away/3
  "give_away/3": (tableId, pid, giftData) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "give_away",
        [tableId, pid, giftData],
        undefined,
        cause,
      );

    // Returns the table and the PID of its new owner, or raises when the table can't be given away.
    const check = () => {
      const table = ERTS.etsTables.find(tableId, "write");

      if (typeof table === "string") {
        raiseBadarg(table);
      }

      const newOwner = ERTS.etsTables.livePid(pid);

      if (newOwner === null) {
        raiseBadarg();
      }

      // Another process gets here with a public table.
      if (!ERTS.etsTables.isOwned(table)) {
        raiseBadarg("not_owner");
      }

      if (newOwner === table.owner) {
        raiseBadarg("owner");
      }

      return [table, newOwner];
    };

    const [table, newOwner] = check();

    // The root process can't give a table to itself, so without the scheduler nothing gets here.
    const isGiven = ERTS.etsTables.giveAway(
      table,
      ERTS.scheduler.lookup(newOwner),
      giftData,
    );

    // Code of the app that ran while the data was written changed what was checked. The data isn't written
    // again, since that code could go on changing it forever.
    if (!isGiven) {
      check();

      // Another table has the name now.
      raiseBadarg("id");
    }

    return Type.boolean(true);
  },
  // End give_away/3
  // Deps: []

  // Start info/1
  "info/1": (tableId) => {
    // In the BEAM's order
    const ITEM_NAMES = [
      "id",
      "decentralized_counters",
      "read_concurrency",
      "write_concurrency",
      "compressed",
      "memory",
      "owner",
      "heir",
      "name",
      "size",
      "node",
      "named_table",
      "type",
      "keypos",
      "protection",
    ];

    const table = ERTS.etsTables.find(tableId, "info");

    if (table === "id") {
      return Type.atom("undefined");
    }

    if (typeof table === "string") {
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "info",
        [tableId],
        undefined,
        table,
      );
    }

    return Type.keywordList(
      ITEM_NAMES.map((itemName) => [
        Type.atom(itemName),
        Erlang_Ets["_info_item/2"](table, itemName),
      ]),
    );
  },
  // End info/1
  // Deps: [:ets._info_item/2]

  // Start info/2
  "info/2": (tableId, item) => {
    const table = ERTS.etsTables.find(tableId, "info");
    const itemName = Type.isAtom(item) ? Type.atomToString(item) : null;

    if (typeof table === "string") {
      // On the BEAM erts_internal:ets_info_binary/1 takes over for this item, and fixing the table is
      // what fails there.
      if (itemName === "binary") {
        Interpreter.raiseBifError(
          "badarg",
          "ets",
          "safe_fixtable",
          [tableId, Type.boolean(false)],
          undefined,
          table,
          {
            module: "erts_internal",
            function: "ets_info_binary",
            arityOrArgs: 1,
          },
        );
      }

      if (table === "id") {
        return Type.atom("undefined");
      }

      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "info",
        [tableId, item],
        undefined,
        table,
      );
    }

    return (
      Erlang_Ets["_info_item/2"](table, itemName) ??
      Interpreter.raiseBifError("badarg", "ets", "info", [tableId, item])
    );
  },
  // End info/2
  // Deps: [:ets._info_item/2]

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

    if (!Type.isList(objectOrObjects)) {
      if (!table.isStorable(objectOrObjects)) {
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
    if (!objects.every((object) => table.isStorable(object))) {
      raiseBadarg();
    }

    for (const object of objects) {
      table.insert(object);
    }

    return Type.boolean(true);
  },
  // End insert/2
  // Deps: []

  // Start insert_new/2
  "insert_new/2": (tableId, objectOrObjects) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "insert_new",
        [tableId, objectOrObjects],
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    if (Type.isList(objectOrObjects) && !Type.isProperList(objectOrObjects)) {
      raiseBadarg();
    }

    const objects = Type.isList(objectOrObjects)
      ? Type.listToArray(objectOrObjects)
      : [objectOrObjects];

    // A bad object raises even when the key of another one is taken.
    if (!objects.every((object) => table.isStorable(object))) {
      raiseBadarg();
    }

    // All keys are checked before any object is stored, because either all of them are inserted or
    // none, and because a key repeated in the list isn't a taken one.
    if (objects.some((object) => table.has(table.keyOf(object)))) {
      return Type.boolean(false);
    }

    for (const object of objects) {
      table.insert(object);
    }

    return Type.boolean(true);
  },
  // End insert_new/2
  // Deps: []

  // Start internal_delete_all/2
  "internal_delete_all/2": (tableId, count) => {
    // The BEAM keeps the number of deleted objects in the second argument when it pauses in the middle
    // of a large table. OTP's own code only ever passes :undefined, and nothing pauses here, so the
    // argument is used only in the error.

    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "internal_delete_all",
        [tableId, count],
        undefined,
        table,
      );
    }

    const {size} = table;
    table.deleteAllObjects();

    return Type.integer(size);
  },
  // End internal_delete_all/2
  // Deps: []

  // Start internal_select_delete/2
  "internal_select_delete/2": (tableId, spec) => {
    const {table, objects, results} = Erlang_Ets["_select/4"](
      "internal_select_delete",
      [tableId, spec],
      spec,
      "write",
    );

    const deleted = objects.filter((_object, i) => Type.isTrue(results[i]));
    table.deleteObjects(deleted);

    return Type.integer(deleted.length);
  },
  // End internal_select_delete/2
  // Deps: [:ets._select/4]

  // Start is_compiled_ms/1
  "is_compiled_ms/1": (term) =>
    Type.boolean(
      Type.isReference(term) && ERTS.matchSpecRegistry.get(term) !== null,
    ),
  // End is_compiled_ms/1
  // Deps: []

  // Start last/1
  "last/1": (tableId) => {
    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "last",
        [tableId],
        undefined,
        table,
      );
    }

    return table.last()?.key ?? Type.atom("$end_of_table");
  },
  // End last/1
  // Deps: []

  // Start last_lookup/1
  "last_lookup/1": (tableId) => {
    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "last_lookup",
        [tableId],
        undefined,
        table,
      );
    }

    const step = table.last();

    return step
      ? Type.tuple([step.key, Type.list(step.objects)])
      : Type.atom("$end_of_table");
  },
  // End last_lookup/1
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

  // Start lookup_element/3
  "lookup_element/3": (tableId, key, position) =>
    Erlang_Ets["_lookup_element/1"]([tableId, key, position]),
  // End lookup_element/3
  // Deps: [:ets._lookup_element/1]

  // Start lookup_element/4
  "lookup_element/4": (tableId, key, position, defaultValue) =>
    Erlang_Ets["_lookup_element/1"]([tableId, key, position, defaultValue]),
  // End lookup_element/4
  // Deps: [:ets._lookup_element/1]

  // Start match/1
  "match/1": (continuation) =>
    Erlang_Ets["_select_continue/2"]("match", continuation),
  // End match/1
  // Deps: [:ets._select_continue/2]

  // Start match/2
  "match/2": (tableId, pattern) => {
    const spec = Type.list([
      Type.tuple([pattern, Type.list(), Type.list([Type.atom("$$")])]),
    ]);

    return Type.list(
      Erlang_Ets["_select/4"]("match", [tableId, pattern], spec, "read")
        .results,
    );
  },
  // End match/2
  // Deps: [:ets._select/4]

  // Start match/3
  "match/3": (tableId, pattern, limit) => {
    const spec = Type.list([
      Type.tuple([pattern, Type.list(), Type.list([Type.atom("$$")])]),
    ]);

    return Erlang_Ets["_select_limit/4"](
      "match",
      [tableId, pattern, limit],
      spec,
      false,
    );
  },
  // End match/3
  // Deps: [:ets._select_limit/4]

  // Start match_object/1
  "match_object/1": (continuation) =>
    Erlang_Ets["_select_continue/2"]("match_object", continuation),
  // End match_object/1
  // Deps: [:ets._select_continue/2]

  // Start match_object/2
  "match_object/2": (tableId, pattern) => {
    const spec = Type.list([
      Type.tuple([pattern, Type.list(), Type.list([Type.atom("$_")])]),
    ]);

    return Type.list(
      Erlang_Ets["_select/4"]("match_object", [tableId, pattern], spec, "read")
        .results,
    );
  },
  // End match_object/2
  // Deps: [:ets._select/4]

  // Start match_object/3
  "match_object/3": (tableId, pattern, limit) => {
    const spec = Type.list([
      Type.tuple([pattern, Type.list(), Type.list([Type.atom("$_")])]),
    ]);

    return Erlang_Ets["_select_limit/4"](
      "match_object",
      [tableId, pattern, limit],
      spec,
      false,
    );
  },
  // End match_object/3
  // Deps: [:ets._select_limit/4]

  // Start match_spec_compile/1
  "match_spec_compile/1": (spec) => {
    const {errors, program, reason} = Erlang_Ets["_ms_compile/1"](spec);

    if (errors) {
      Interpreter.raiseBifError(reason, "ets", "match_spec_compile", [spec]);
    }

    const ref = Erlang["make_ref/0"]();
    ERTS.matchSpecRegistry.put(ref, program);

    return ref;
  },
  // End match_spec_compile/1
  // Deps: [:erlang.make_ref/0, :ets._ms_compile/1]

  // Start match_spec_run_r/3
  "match_spec_run_r/3": (list, compiledSpec, acc) => {
    const program = Type.isReference(compiledSpec)
      ? ERTS.matchSpecRegistry.get(compiledSpec)
      : null;

    // The BEAM pauses after every 4,000 elements, so for an improper list longer than that its error
    // has the rest of the list and the results so far as the args. The client always gives the args
    // of the call.
    if (program === null || !Type.isProperList(list)) {
      Interpreter.raiseBifError("badarg", "ets", "match_spec_run_r", [
        list,
        compiledSpec,
        acc,
      ]);
    }

    let results = acc;

    for (const term of Type.listItems(list)) {
      const result = program.run(term);

      if (result !== undefined) {
        results = Type.cons(result, results);
      }
    }

    return results;
  },
  // End match_spec_run_r/3
  // Deps: []

  // Start member/2
  "member/2": (tableId, key) => {
    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "member",
        [tableId, key],
        undefined,
        table,
      );
    }

    return Type.boolean(table.has(key));
  },
  // End member/2
  // Deps: []

  // Start new/2
  "new/2": (name, options) => {
    // The highest keypos the BEAM takes, 2^59 - 1
    const MAX_KEYPOS = 576460752303423487n;

    const MIN_LOCK_COUNT = 64;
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
      Type.isPid(term) && ERTS.nodeTable.isLocal(term.node, term.segments[2]);

    if (!Type.isAtom(name) || !Type.isProperList(options)) {
      raiseBadarg();
    }

    const settings = {
      hasDecentralizedCounters: false,
      hasReadConcurrency: false,
      heir: null,
      isCompressed: false,
      isNamed: false,
      keypos: 1,
      name,
      protection: "protected",
      type: "set",
      writeConcurrency: false,
    };

    // The value of the last decentralized_counters option, null when there's none
    let decentralizedCountersOption = null;

    const isAtomNamed = (term, text) =>
      Type.isAtom(term) && Type.atomToString(term) === text;

    // Returns the number of locks the BEAM would use for an undocumented debug option, or null when
    // the term isn't that option.
    const fixedLockCount = (term) => {
      if (
        !Type.isTuple(term) ||
        Type.tupleSize(term) !== 2 ||
        !isAtomNamed(Type.tupleGet(term, 0), "debug_hash_fixed_number_of_locks")
      ) {
        return null;
      }

      const count = Type.tupleGet(term, 1);

      if (!Type.isInteger(count) || count < 1 || count > MAX_LOCK_COUNT) {
        return null;
      }

      // Rounded down to a power of two
      return Math.max(1 << (31 - Math.clz32(Number(count))), MIN_LOCK_COUNT);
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

          // On the BEAM an ordered set turns them on, and a later type leaves them so.
          if (optionName === "ordered_set") {
            settings.hasDecentralizedCounters = true;
          }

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

        case "compressed":
          settings.isCompressed = true;
          return true;

        default:
          return false;
      }
    };

    const applyWriteConcurrency = (value) => {
      if (Type.isBoolean(value)) {
        settings.writeConcurrency = Type.isTrue(value);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        if (settings.writeConcurrency && settings.type !== "ordered_set") {
          settings.hasDecentralizedCounters = false;
        }

        return true;
      }

      const mode = isAtomNamed(value, "auto") ? "auto" : fixedLockCount(value);

      if (mode === null) {
        return false;
      }

      settings.writeConcurrency = mode;
      settings.hasDecentralizedCounters = true;

      return true;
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

        case "decentralized_counters":
          decentralizedCountersOption = Type.isTrue(value);
          return Type.isBoolean(value);

        case "read_concurrency":
          settings.hasReadConcurrency = Type.isTrue(value);
          return Type.isBoolean(value);

        case "write_concurrency":
          return applyWriteConcurrency(value);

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
    if (
      typeof settings.writeConcurrency === "number" &&
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      settings.type === "ordered_set"
    ) {
      raiseBadarg();
    }

    // Only the owner uses a private table, so the BEAM ignores these settings for it.
    if (settings.protection === "private") {
      settings.hasReadConcurrency = false;
      settings.writeConcurrency = false;
    }

    settings.hasDecentralizedCounters =
      settings.writeConcurrency !== false &&
      (decentralizedCountersOption ?? settings.hasDecentralizedCounters);

    const table = ERTS.etsTables.create(settings);

    if (table === null) {
      raiseBadarg("already_exists");
    }

    return table.id;
  },
  // End new/2
  // Deps: []

  // Start next/2
  "next/2": (tableId, key) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "next",
        [tableId, key],
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    if (!table.hasPlace(key)) {
      raiseBadarg();
    }

    return table.next(key)?.key ?? Type.atom("$end_of_table");
  },
  // End next/2
  // Deps: []

  // Start next_lookup/2
  "next_lookup/2": (tableId, key) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "next_lookup",
        [tableId, key],
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    if (!table.hasPlace(key)) {
      raiseBadarg();
    }

    const step = table.next(key);

    return step
      ? Type.tuple([step.key, Type.list(step.objects)])
      : Type.atom("$end_of_table");
  },
  // End next_lookup/2
  // Deps: []

  // Start prev/2
  "prev/2": (tableId, key) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "prev",
        [tableId, key],
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    if (!table.hasPlace(key)) {
      raiseBadarg();
    }

    return table.prev(key)?.key ?? Type.atom("$end_of_table");
  },
  // End prev/2
  // Deps: []

  // Start prev_lookup/2
  "prev_lookup/2": (tableId, key) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "prev_lookup",
        [tableId, key],
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    if (!table.hasPlace(key)) {
      raiseBadarg();
    }

    const step = table.prev(key);

    return step
      ? Type.tuple([step.key, Type.list(step.objects)])
      : Type.atom("$end_of_table");
  },
  // End prev_lookup/2
  // Deps: []

  // Start rename/2
  "rename/2": (tableId, name) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "rename",
        [tableId, name],
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    if (!Type.isAtom(name) || !ERTS.etsTables.rename(table, name)) {
      raiseBadarg();
    }

    return table.id;
  },
  // End rename/2
  // Deps: []

  // Start safe_fixtable/2
  "safe_fixtable/2": (tableId, isFixed) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "safe_fixtable",
        [tableId, isFixed],
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    if (!Type.isBoolean(isFixed)) {
      raiseBadarg();
    }

    if (Type.isTrue(isFixed)) {
      ERTS.etsTables.fix(table, {
        monotonic: Erlang["monotonic_time/0"](),
        timestamp: Erlang["timestamp/0"](),
      });
    } else {
      ERTS.etsTables.unfix(table);
    }

    return Type.boolean(true);
  },
  // End safe_fixtable/2
  // Deps: [:erlang.monotonic_time/0, :erlang.timestamp/0]

  // Start select/1
  "select/1": (continuation) =>
    Erlang_Ets["_select_continue/2"]("select", continuation),
  // End select/1
  // Deps: [:ets._select_continue/2]

  // Start select/2
  "select/2": (tableId, spec) =>
    Type.list(
      Erlang_Ets["_select/4"]("select", [tableId, spec], spec, "read").results,
    ),
  // End select/2
  // Deps: [:ets._select/4]

  // Start select/3
  "select/3": (tableId, spec, limit) =>
    Erlang_Ets["_select_limit/4"](
      "select",
      [tableId, spec, limit],
      spec,
      false,
    ),
  // End select/3
  // Deps: [:ets._select_limit/4]

  // Start select_count/2
  "select_count/2": (tableId, spec) => {
    const {results} = Erlang_Ets["_select/4"](
      "select_count",
      [tableId, spec],
      spec,
      "read",
    );

    return Type.integer(results.filter((result) => Type.isTrue(result)).length);
  },
  // End select_count/2
  // Deps: [:ets._select/4]

  // Start select_replace/2
  "select_replace/2": (tableId, spec) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "select_replace",
        [tableId, spec],
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    if (table.type === "bag") {
      raiseBadarg("table_type");
    }

    // The BEAM checks the keys before it compiles the spec, so this error comes before a system_limit.
    if (!Erlang_Ets["_ms_keeps_key/2"](spec, table)) {
      raiseBadarg();
    }

    const {objects, results} = Erlang_Ets["_select/4"](
      "select_replace",
      [tableId, spec],
      spec,
      "write",
    );

    table.replaceObjects(
      new Map(objects.map((object, i) => [object, results[i]])),
    );

    return Type.integer(objects.length);
  },
  // End select_replace/2
  // Deps: [:ets._ms_keeps_key/2, :ets._select/4]

  // Start select_reverse/1
  "select_reverse/1": (continuation) =>
    Erlang_Ets["_select_continue/2"]("select_reverse", continuation),
  // End select_reverse/1
  // Deps: [:ets._select_continue/2]

  // Start select_reverse/2
  "select_reverse/2": (tableId, spec) => {
    const {table, results} = Erlang_Ets["_select/4"](
      "select_reverse",
      [tableId, spec],
      spec,
      "read",
    );

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const isOrdered = table.type === "ordered_set";

    // Only an ordered set has an order to reverse. The other types give what select/2 does.
    return Type.list(isOrdered ? results.reverse() : results);
  },
  // End select_reverse/2
  // Deps: [:ets._select/4]

  // Start select_reverse/3
  "select_reverse/3": (tableId, spec, limit) =>
    Erlang_Ets["_select_limit/4"](
      "select_reverse",
      [tableId, spec, limit],
      spec,
      true,
    ),
  // End select_reverse/3
  // Deps: [:ets._select_limit/4]

  // Start setopts/2
  "setopts/2": (tableId, optionOrOptions) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "setopts",
        [tableId, optionOrOptions],
        undefined,
        cause,
      );

    const isAtomNamed = (term, text) =>
      Type.isAtom(term) && Type.atomToString(term) === text;

    const isLocalPid = (term) =>
      Type.isPid(term) && ERTS.nodeTable.isLocal(term.node, term.segments[2]);

    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    const options = Type.isTuple(optionOrOptions)
      ? Type.list([optionOrOptions])
      : optionOrOptions;

    if (!Type.isProperList(options)) {
      raiseBadarg();
    }

    // The new settings, undefined when there's no option for them. A null heir is none.
    let heir;
    let protection;

    // These return false for an option that isn't valid.

    const applyHeir = (option) => {
      const pid = Type.tupleGet(option, 1);
      const size = Type.tupleSize(option);

      if (heir !== undefined || size > 3) {
        return false;
      }

      if (isLocalPid(pid)) {
        heir = {pid, data: size === 3 ? Type.tupleGet(option, 2) : null};
        return true;
      }

      heir = null;
      return size === 2 && isAtomNamed(pid, "none");
    };

    const applyProtection = (option) => {
      const mode = Type.tupleGet(option, 1);

      if (
        protection !== undefined ||
        Type.tupleSize(option) !== 2 ||
        !["private", "protected", "public"].some((name) =>
          isAtomNamed(mode, name),
        )
      ) {
        return false;
      }

      protection = Type.atomToString(mode);
      return true;
    };

    const applyOption = (option) => {
      if (!Type.isTuple(option) || Type.tupleSize(option) < 2) {
        return false;
      }

      const key = Type.tupleGet(option, 0);

      if (isAtomNamed(key, "heir")) {
        return applyHeir(option);
      }

      return isAtomNamed(key, "protection") && applyProtection(option);
    };

    // All are checked before the table changes, because either all of them are set or none.
    for (const option of Type.listItems(options)) {
      if (!applyOption(option)) {
        raiseBadarg();
      }
    }

    // Another process gets here with a public table.
    if (!ERTS.etsTables.isOwned(table)) {
      raiseBadarg();
    }

    if (heir !== undefined) {
      ERTS.etsTables.setHeir(table, heir);
    }

    if (protection !== undefined) {
      table.protection = protection;
    }

    return Type.boolean(true);
  },
  // End setopts/2
  // Deps: []

  // Start slot/2
  "slot/2": (tableId, index) => {
    const raiseBadarg = (cause) =>
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "slot",
        [tableId, index],
        undefined,
        cause,
      );

    const table = ERTS.etsTables.find(tableId, "read");

    if (typeof table === "string") {
      raiseBadarg(table);
    }

    const slotCount = table.slotCount();
    const slotIndex = Type.isInteger(index) ? Type.integerToNumber(index) : -1;

    if (slotIndex < 0 || slotIndex > slotCount) {
      raiseBadarg();
    }

    return slotIndex === slotCount
      ? Type.atom("$end_of_table")
      : Type.list(table.slot(slotIndex));
  },
  // End slot/2
  // Deps: []

  // Start take/2
  "take/2": (tableId, key) => {
    const table = ERTS.etsTables.find(tableId, "write");

    if (typeof table === "string") {
      Interpreter.raiseBifError(
        "badarg",
        "ets",
        "take",
        [tableId, key],
        undefined,
        table,
      );
    }

    const objects = table.lookup(key);
    table.delete(key);

    return Type.list(objects);
  },
  // End take/2
  // Deps: []

  // Start update_counter/3
  "update_counter/3": (tableId, key, updateOp) =>
    Erlang_Ets["_update_counter/1"]([tableId, key, updateOp]),
  // End update_counter/3
  // Deps: [:ets._update_counter/1]

  // Start update_counter/4
  "update_counter/4": (tableId, key, updateOp, defaultObject) =>
    Erlang_Ets["_update_counter/1"]([tableId, key, updateOp, defaultObject]),
  // End update_counter/4
  // Deps: [:ets._update_counter/1]

  // Start update_element/3
  "update_element/3": (tableId, key, elementSpec) =>
    Erlang_Ets["_update_element/1"]([tableId, key, elementSpec]),
  // End update_element/3
  // Deps: [:ets._update_element/1]

  // Start update_element/4
  "update_element/4": (tableId, key, elementSpec, defaultObject) =>
    Erlang_Ets["_update_element/1"]([tableId, key, elementSpec, defaultObject]),
  // End update_element/4
  // Deps: [:ets._update_element/1]

  // Start whereis/1
  "whereis/1": (name) => {
    if (!Type.isAtom(name)) {
      Interpreter.raiseBifError("badarg", "ets", "whereis", [name]);
    }

    return ERTS.etsTables.whereis(name)?.reference ?? Type.atom("undefined");
  },
  // End whereis/1
  // Deps: []
};

export default Erlang_Ets;
